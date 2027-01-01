# Walk registry manifests and sum unique blob sizes.
# Blob bodies are not downloaded. skopeo inspect --raw returns each manifest.
# A manifest list is expanded to every architecture, because oc-mirror stores
# each member. A layer shared by two images is counted once in the operator total.

import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import threading
from concurrent.futures import ThreadPoolExecutor

LIST_TYPES = {
	"application/vnd.docker.distribution.manifest.list.v2+json",
	"application/vnd.oci.image.index.v1+json",
}

ANSI = re.compile(r"\x1b\[[0-9;]*m")


def skopeo_retry_delay():
	# RHEL 8 skopeo 1.14 rejects --retry-delay. That flag arrived in 1.18.
	vals = {}
	try:
		with open("/etc/os-release") as fh:
			for line in fh:
				line = line.strip()
				if not line or line.startswith("#") or "=" not in line:
					continue
				key, val = line.split("=", 1)
				vals[key] = val.strip().strip('"')
	except OSError:
		pass
	major = vals.get("VERSION_ID", "").split(".", 1)[0]
	if vals.get("ID") == "rhel" and major == "8":
		return []
	return ["--retry-delay", "5s"]


def channel_heads(entries):
	# The head is a channel entry that no other entry replaces or skips.
	replaced = set()
	names = []
	for entry in entries:
		name = entry.get("name")
		if not name:
			continue
		names.append(name)
		if entry.get("replaces"):
			replaced.add(entry["replaces"])
		for skipped in entry.get("skips") or []:
			replaced.add(skipped)
	return [name for name in names if name not in replaced]


def repo_of(ref):
	base = ref.split("@", 1)[0]
	slash = base.rfind("/")
	colon = base.rfind(":")
	if colon > slash:
		base = base[:colon]
	return base


def add_blob(blobs, digest, size):
	if not digest or not str(digest).startswith("sha256:"):
		return
	digest = digest.split(":", 1)[1]
	try:
		size = int(size or 0)
	except (TypeError, ValueError):
		size = 0
	old = blobs.get(digest)
	if old is None or size > old:
		blobs[digest] = size


def merge_blobs(dst, src):
	# Keys in src are already stripped of the sha256: prefix.
	for digest, size in src.items():
		old = dst.get(digest)
		if old is None or size > old:
			dst[digest] = size


def is_list(doc):
	media = doc.get("mediaType") or ""
	if media in LIST_TYPES:
		return True
	return "manifests" in doc and "layers" not in doc and "fsLayers" not in doc


def host_platform_arch():
	machine = os.uname().machine
	return {
		"x86_64": "amd64",
		"amd64": "amd64",
		"aarch64": "arm64",
		"arm64": "arm64",
		"ppc64le": "ppc64le",
		"s390x": "s390x",
	}.get(machine, "amd64")


def platform_wanted(manifest, arch):
	if not arch:
		return True
	platform = manifest.get("platform") or {}
	architecture = platform.get("architecture") or ""
	os_name = platform.get("os") or ""
	if not architecture:
		return True
	if os_name and os_name != "linux":
		return False
	return architecture == arch


def parallel_workers():
	raw = os.environ.get("MAN_PARALLEL") or "8"
	if not raw.isdigit() or int(raw) < 1:
		print("MAN_PARALLEL must be a positive number: %s" % raw, file=sys.stderr)
		sys.exit(2)
	return int(raw)


def walk_ref(ref, fetch, arch, blobs, seen, workers):
	if ref.startswith("docker://"):
		ref = ref[len("docker://"):]
	if ref in seen:
		return
	seen.add(ref)
	data = fetch(ref)
	if not data:
		return
	if "@sha256:" in ref:
		add_blob(blobs, ref.split("@", 1)[1], len(data))
	try:
		doc = json.loads(data)
	except json.JSONDecodeError:
		return
	if is_list(doc):
		repo = repo_of(ref)
		children = []
		for manifest in doc.get("manifests") or []:
			if not platform_wanted(manifest, arch):
				continue
			digest = manifest.get("digest")
			if manifest.get("size"):
				add_blob(blobs, digest, manifest.get("size"))
			if digest:
				children.append(repo + "@" + digest)
		# Child walks use their own blob maps. Merging them keeps the same
		# digest once. A shared executor would deadlock: this caller is
		# already a pool thread waiting for those children.
		if workers > 1 and len(children) > 1:
			for part in walk_refs(children, fetch, arch, workers):
				merge_blobs(blobs, part)
		else:
			for child in children:
				walk_ref(child, fetch, arch, blobs, seen, workers)
		return
	config = doc.get("config") or {}
	add_blob(blobs, config.get("digest"), config.get("size") or 0)
	for layer in doc.get("layers") or []:
		add_blob(blobs, layer.get("digest"), layer.get("size") or 0)


def walk_refs(refs, fetch, arch, workers):
	def one(ref):
		local = {}
		walk_ref(ref, fetch, arch, local, set(), workers)
		return local

	if workers <= 1 or len(refs) <= 1:
		return [one(ref) for ref in refs]
	with ThreadPoolExecutor(max_workers=min(workers, len(refs))) as pool:
		return list(pool.map(one, refs))


def unique_refs(refs):
	out = []
	seen = set()
	for ref in refs:
		ref = (ref or "").strip()
		if ref.startswith("docker://"):
			ref = ref[len("docker://"):]
		# skopeo rejects name:tag@sha256:digest. The digest is the identity.
		if "@" in ref:
			ref = repo_of(ref) + "@" + ref.split("@", 1)[1]
		name = ref.split("@", 1)[0].split("/")[-1]
		if name.endswith("operator-index") or "operator-index:" in name:
			continue
		if not ref or ref in seen:
			continue
		seen.add(ref)
		out.append(ref)
	return out


def _iter_yaml_docs(raw, path):
	# Some catalog index images ship a package as catalog.yaml. The
	# documents are the same olm.package, olm.channel, and olm.bundle
	# objects the JSON catalogs use.
	try:
		import yaml
	except ImportError:
		raise ValueError("catalog file is YAML and PyYAML is not installed: %s" % path)
	try:
		loaded = yaml.safe_load_all(raw)
	except yaml.YAMLError as exc:
		raise ValueError("catalog YAML could not be read: %s: %s" % (path, exc))
	for obj in loaded:
		if obj is None:
			continue
		if isinstance(obj, list):
			for item in obj:
				if isinstance(item, dict):
					yield item
		elif isinstance(obj, dict):
			yield obj
		else:
			raise ValueError("catalog YAML document is not a mapping: %s" % path)


def iter_docs(path):
	raw = open(path, encoding="utf-8").read()
	stripped = raw.lstrip()
	if stripped.startswith("---") or path.endswith((".yaml", ".yml")):
		yield from _iter_yaml_docs(raw, path)
		return
	if not stripped.startswith("{"):
		raise ValueError("catalog file is not concatenated JSON: %s" % path)
	decoder = json.JSONDecoder()
	index = 0
	length = len(raw)
	while index < length:
		while index < length and raw[index].isspace():
			index += 1
		if index >= length:
			break
		obj, end = decoder.raw_decode(raw, index)
		if isinstance(obj, list):
			for item in obj:
				if isinstance(item, dict):
					yield item
		elif isinstance(obj, dict):
			yield obj
		index = end


def refs_from_docs(docs, channel):
	channels = [
		obj for obj in docs
		if obj.get("schema") == "olm.channel" and obj.get("name") == channel
	]
	if not channels:
		package = next((obj for obj in docs if obj.get("schema") == "olm.package"), None)
		default = package.get("defaultChannel") if package else None
		channels = [
			obj for obj in docs
			if obj.get("schema") == "olm.channel" and obj.get("name") == default
		]
	if not channels:
		return []
	heads = channel_heads(channels[0].get("entries") or [])
	bundles = {
		obj.get("name"): obj
		for obj in docs
		if obj.get("schema") == "olm.bundle"
	}
	refs = []
	for head in heads:
		bundle = bundles.get(head)
		if not bundle:
			continue
		if bundle.get("image"):
			refs.append(bundle["image"])
		for related in bundle.get("relatedImages") or []:
			if related.get("image"):
				refs.append(related["image"])
	return unique_refs(refs)


def refs_from_fbc(path, channel):
	return refs_from_docs(list(iter_docs(path)), channel)


def catalog_json_files(directory):
	# File-based catalogs use one of several layouts. catalog.json and
	# index.json are a stream of documents. Others split the package,
	# channels, and bundles into their own files.
	if not os.path.isdir(directory):
		return []
	paths = []
	for name in ("catalog.json", "index.json", "package.json", "channel.json", "catalog.yaml", "index.yaml"):
		path = os.path.join(directory, name)
		if os.path.isfile(path):
			paths.append(path)
	for sub in ("channels", "bundles"):
		folder = os.path.join(directory, sub)
		if not os.path.isdir(folder):
			continue
		for name in sorted(os.listdir(folder)):
			if name.endswith(".json"):
				paths.append(os.path.join(folder, name))
	for name in sorted(os.listdir(directory)):
		if name.startswith("bundle-") and name.endswith(".json"):
			paths.append(os.path.join(directory, name))
	return paths


def refs_from_dir(directory, channel):
	docs = []
	for path in catalog_json_files(directory):
		try:
			docs.extend(iter_docs(path))
		except (ValueError, OSError):
			continue
	if not docs:
		raise ValueError("no catalog JSON in %s" % directory)
	return refs_from_docs(docs, channel)


def refs_from_log(path):
	refs = []
	for raw in open(path, encoding="utf-8", errors="replace"):
		line = ANSI.sub("", raw)
		if "Success copying docker://" not in line:
			continue
		match = re.search(r"docker://(\S+)", line)
		if match:
			refs.append(match.group(1))
	return unique_refs(refs)


def load_index(path):
	channels = {}
	if not path or not os.path.isfile(path):
		return channels
	for raw in open(path, encoding="utf-8"):
		line = raw.strip()
		if not line or line.startswith("#"):
			continue
		parts = line.split()
		channels[parts[0]] = parts[-1]
	return channels


def load_blobs(path):
	per = {}
	if not path:
		return per, set(), 0
	for raw in open(path, encoding="utf-8"):
		line = raw.strip()
		if not line or line.startswith("#"):
			continue
		parts = line.split("\t") if "\t" in line else line.split()
		if len(parts) < 3:
			continue
		try:
			size = int(parts[2])
		except ValueError:
			continue
		per.setdefault(parts[0], {})[parts[1]] = size
	sets = [set(blobs) for blobs in per.values()]
	shared = set.intersection(*sets) if len(sets) >= 2 else set()
	sample = next(iter(per.values())) if per else {}
	shared_bytes = sum(sample[digest] for digest in shared)
	return per, shared, shared_bytes


def manifest_cache_root():
	# Digest manifests do not change, so this directory has no expiry.
	# It stays outside ~/.aba/cache, which ABA itself may delete.
	return os.environ.get("MAN_CACHE") or os.path.join(
		os.path.expanduser("~"), ".abatest", "manifests"
	)


def manifest_cache_path(ref):
	if "@sha256:" not in ref:
		return None
	digest = ref.split("@sha256:", 1)[1]
	if len(digest) != 64 or any(c not in "0123456789abcdef" for c in digest):
		return None
	return os.path.join(manifest_cache_root(), digest[:2], digest)


def read_manifest_cache(path):
	try:
		with open(path, "rb") as handle:
			data = handle.read()
	except OSError:
		return None
	if not data or not data.lstrip().startswith(b"{"):
		return None
	return data


def write_manifest_cache(path, data):
	if not data or not data.lstrip().startswith(b"{"):
		return
	tmp = "%s.tmp.%d" % (path, threading.get_ident())
	try:
		os.makedirs(os.path.dirname(path), exist_ok=True)
		with open(tmp, "wb") as handle:
			handle.write(data)
		os.replace(tmp, path)
	except OSError:
		try:
			os.remove(tmp)
		except OSError:
			pass


def load_sizes(path):
	latest = {}
	if not path:
		return latest
	for raw in open(path, encoding="utf-8"):
		parts = raw.rstrip("\n").split("\t")
		if len(parts) >= 2 and parts[0]:
			latest[parts[0]] = parts
	return latest


def make_fetch(auth):
	cache = {}
	failed = []
	lock = threading.Lock()
	inflight = {}
	# One skopeo at a time per slot. Cache hits do not take a slot.
	slots = threading.Semaphore(parallel_workers())

	def fetch(ref):
		with lock:
			if ref in cache:
				return cache[ref]
			event = inflight.get(ref)
			if event is None:
				event = threading.Event()
				inflight[ref] = event
				owner = True
			else:
				owner = False
		if not owner:
			event.wait()
			with lock:
				return cache.get(ref)
		data = None
		path = manifest_cache_path(ref)
		try:
			if path:
				data = read_manifest_cache(path)
			if data is None:
				with slots:
					cmd = [
						"timeout", "60",
						"skopeo", "inspect", "--raw",
						"--retry-times", "3",
						*skopeo_retry_delay(),
						"--authfile", auth,
						"docker://" + ref,
					]
					proc = subprocess.run(cmd, capture_output=True)
				if proc.returncode != 0:
					err = proc.stderr.decode("utf-8", "replace").strip().splitlines()
					with lock:
						failed.append((ref, err[-1] if err else "skopeo failed"))
				else:
					data = proc.stdout
					if path:
						write_manifest_cache(path, data)
			with lock:
				cache[ref] = data
			return data
		finally:
			with lock:
				inflight.pop(ref, None)
			event.set()

	return fetch, failed


def sum_refs(refs, fetch, arch, workers=None):
	if workers is None:
		workers = parallel_workers()
	blobs = {}
	for part in walk_refs(refs, fetch, arch, workers):
		merge_blobs(blobs, part)
	return blobs


def read_ops():
	ops = []
	for raw in open(os.environ["MAN_OPS_FILE"], encoding="utf-8"):
		name = raw.strip()
		if name:
			ops.append(name)
	return ops


def resolve_refs(op, configs, channels, logs):
	if logs:
		path = os.path.join(logs, op, "oc-mirror.log")
		if not os.path.isfile(path):
			return [], "", "no-log"
		return refs_from_log(path), channels.get(op, ""), ""
	directory = os.path.join(configs, op)
	channel = channels.get(op, "")
	if not catalog_json_files(directory):
		return [], channel, "no-catalog"
	try:
		return refs_from_dir(directory, channel), channel, ""
	except ValueError as exc:
		print("%s: %s" % (op, exc), file=sys.stderr)
		return [], channel, "bad-catalog"


def write_tsv(path, header, rows):
	tmp = path + ".tmp"
	with open(tmp, "w", encoding="utf-8") as handle:
		handle.write(header)
		for row in rows:
			handle.write("\t".join(str(part) for part in row))
			handle.write("\n")
	os.replace(tmp, path)


def self_test():
	digest = "sha256:" + "a" * 64
	got = unique_refs([
		"registry.redhat.io/ubi9/httpd-24:latest@" + digest,
		"registry.redhat.io/ubi9/httpd-24@" + digest,
	])
	assert got == ["registry.redhat.io/ubi9/httpd-24@" + digest], got

	entries = [
		{"name": "a"},
		{"name": "b", "replaces": "a"},
		{"name": "c", "replaces": "b", "skips": ["a"]},
	]
	assert channel_heads(entries) == ["c"], channel_heads(entries)

	amd = json.dumps({
		"mediaType": "application/vnd.oci.image.manifest.v1+json",
		"config": {"digest": "sha256:" + "d" * 64, "size": 10},
		"layers": [
			{"digest": "sha256:" + "e" * 64, "size": 1000},
			{"digest": "sha256:" + "f" * 64, "size": 5},
		],
	}).encode()
	arm = json.dumps({
		"mediaType": "application/vnd.oci.image.manifest.v1+json",
		"config": {"digest": "sha256:" + "1" * 64, "size": 10},
		"layers": [
			{"digest": "sha256:" + "e" * 64, "size": 1000},
		],
	}).encode()
	index = json.dumps({
		"mediaType": "application/vnd.oci.image.index.v1+json",
		"manifests": [
			{
				"digest": "sha256:" + "b" * 64,
				"size": len(amd),
				"platform": {"os": "linux", "architecture": "amd64"},
			},
			{
				"digest": "sha256:" + "c" * 64,
				"size": len(arm),
				"platform": {"os": "linux", "architecture": "arm64"},
			},
		],
	}).encode()
	docs = {
		"reg/img@sha256:" + "a" * 64: index,
		"reg/img@sha256:" + "b" * 64: amd,
		"reg/img@sha256:" + "c" * 64: arm,
	}

	def fetch(ref):
		return docs[ref]

	top = "reg/img@sha256:" + "a" * 64
	everything = sum_refs([top], fetch, None, workers=1)
	one = sum_refs([top], fetch, "amd64", workers=1)
	second = "reg/img@sha256:" + "b" * 64
	parallel = sum_refs([top, second], fetch, None, workers=4)
	serial = sum_refs([top, second], fetch, None, workers=1)
	assert parallel == serial, (parallel, serial)
	# Shared layer e is counted once. The arm-only config is only in the full sum.
	assert "e" * 64 in everything and everything["e" * 64] == 1000
	assert "1" * 64 in everything
	assert "1" * 64 not in one
	assert "f" * 64 in one
	assert sum(one.values()) < sum(everything.values())
	refs = unique_refs([
		"registry.redhat.io/redhat/redhat-operator-index@sha256:" + "a" * 64,
		"registry.example/op@sha256:" + "b" * 64,
		"docker://registry.example/op@sha256:" + "b" * 64,
	])
	assert refs == ["registry.example/op@sha256:" + "b" * 64], refs
	import tempfile
	split = tempfile.mkdtemp()
	os.makedirs(os.path.join(split, "channels"))
	os.makedirs(os.path.join(split, "bundles"))
	with open(os.path.join(split, "package.json"), "w", encoding="utf-8") as handle:
		json.dump({"schema": "olm.package", "name": "demo", "defaultChannel": "stable"}, handle)
	with open(os.path.join(split, "channels", "channel-stable.json"), "w", encoding="utf-8") as handle:
		json.dump({
			"schema": "olm.channel",
			"name": "stable",
			"package": "demo",
			"entries": [
				{"name": "demo.v1"},
				{"name": "demo.v2", "replaces": "demo.v1"},
			],
		}, handle)
	old = "registry.example/old@sha256:" + "a" * 64
	new = "registry.example/new@sha256:" + "b" * 64
	operand = "registry.example/operand@sha256:" + "c" * 64
	with open(os.path.join(split, "bundles", "bundle-v1.json"), "w", encoding="utf-8") as handle:
		json.dump({
			"schema": "olm.bundle",
			"name": "demo.v1",
			"image": old,
			"relatedImages": [{"image": old}],
		}, handle)
	with open(os.path.join(split, "bundles", "bundle-v2.json"), "w", encoding="utf-8") as handle:
		json.dump({
			"schema": "olm.bundle",
			"name": "demo.v2",
			"image": new,
			"relatedImages": [{"image": new}, {"image": operand}],
		}, handle)
	split_refs = refs_from_dir(split, "stable")
	assert split_refs == [new, operand], split_refs

	yaml_dir = tempfile.mkdtemp()
	try:
		with open(os.path.join(yaml_dir, "catalog.yaml"), "w", encoding="utf-8") as handle:
			handle.write(
				"---\n"
				"schema: olm.package\n"
				"name: demo\n"
				"defaultChannel: stable\n"
				"---\n"
				"schema: olm.channel\n"
				"name: stable\n"
				"package: demo\n"
				"entries:\n"
				"- name: demo.v1\n"
				"---\n"
				"schema: olm.bundle\n"
				"name: demo.v1\n"
				"image: %s\n"
				"relatedImages:\n"
				"- image: %s\n" % (new, operand)
			)
		yaml_refs = refs_from_dir(yaml_dir, "stable")
		assert yaml_refs == [new, operand], yaml_refs
	finally:
		shutil.rmtree(yaml_dir)

	# A stored digest is reused, including under another name. A non-JSON
	# body is not stored over a good one. This does not call skopeo.
	root = tempfile.mkdtemp()
	os.environ["MAN_CACHE"] = root
	try:
		hexdigest = "ab" + "c" * 62
		body = b'{"mediaType":"cached"}'
		ref = "reg/img@sha256:" + hexdigest
		path = manifest_cache_path(ref)
		assert path == os.path.join(root, "ab", hexdigest), path
		write_manifest_cache(path, body)
		assert read_manifest_cache(path) == body
		write_manifest_cache(path, b"not-json")
		assert read_manifest_cache(path) == body
		fetch, failed = make_fetch("")
		assert fetch(ref) == body
		assert fetch("other/img@sha256:" + hexdigest) == body
		assert failed == []
	finally:
		os.environ.pop("MAN_CACHE", None)
		shutil.rmtree(root)
	print("self-test ok")


def compare_main():
	install_line_prefix()
	ops = read_ops()
	channels = load_index(os.environ.get("MAN_INDEX") or "")
	per, shared, shared_bytes = load_blobs(os.environ.get("MAN_BLOBS") or "")
	sizes = load_sizes(os.environ.get("MAN_SIZES") or "")
	logs = os.environ.get("MAN_LOGS") or ""
	configs = os.environ.get("MAN_CONFIGS") or ""
	arch = os.environ.get("MAN_ARCH") or host_platform_arch()
	fetch, failed = make_fetch(os.environ.get("MAN_AUTH") or "")
	workers = parallel_workers()
	print("manifest fetches in parallel: %d" % workers, file=sys.stderr)
	print("manifest cache: %s" % manifest_cache_root(), file=sys.stderr)
	failed_ops = set()
	incomplete = False

	print(
		"# operator\timages\tmanifest_all\tmanifest_%s\tprivate\tmatched_bytes"
		"\textra_bytes\textra_blobs\tmissing_bytes\tmissing_blobs\tarchive\tstatus"
		% arch
	)

	totals = {
		"manifest_all": 0,
		"manifest_arch": 0,
		"private": 0,
		"matched": 0,
		"extra": 0,
		"missing": 0,
		"archive": 0,
	}
	compared = 0

	for op in ops:
		refs, _channel, err = resolve_refs(op, configs, channels, logs)
		if err:
			print("%s: %s" % (op, err), file=sys.stderr)
			print("%s\t0\t-\t-\t-\t-\t-\t-\t-\t-\t-\t%s" % (op, err))
			incomplete = True
			continue
		before = len(failed)
		all_blobs = sum_refs(refs, fetch, None, workers)
		arch_blobs = sum_refs(refs, fetch, arch, workers)
		if len(failed) > before:
			failed_ops.add(op)
		status = "ok"
		archive = "-"
		if op in sizes and len(sizes[op]) >= 2:
			archive = sizes[op][1]
			if len(sizes[op]) >= 3 and sizes[op][2] != "ok":
				status = sizes[op][2]
		manifest_all = sum(all_blobs.values())
		manifest_arch = sum(arch_blobs.values())
		if op not in per:
			print(
				"%s\t%d\t%d\t%d\t-\t-\t-\t-\t-\t-\t%s\t%s"
				% (op, len(refs), manifest_all, manifest_arch, archive, "no-blobs" if status == "ok" else status)
			)
			continue
		private = {
			digest: size
			for digest, size in per[op].items()
			if digest not in shared
		}
		matched = set(all_blobs) & set(private)
		extra = set(private) - set(all_blobs)
		# Catalog blobs are in every archive. A manifest that also names
		# one of them is not a gap. private still leaves those blobs out.
		missing = set(all_blobs) - set(per[op])
		matched_bytes = sum(private[digest] for digest in matched)
		extra_bytes = sum(private[digest] for digest in extra)
		missing_bytes = sum(all_blobs[digest] for digest in missing)
		differ = [digest for digest in matched if all_blobs[digest] != private[digest]]
		if differ:
			print("%s: %d matched digests differ in size" % (op, len(differ)), file=sys.stderr)
		if op in failed_ops:
			status = "fetch-failed"
			incomplete = True
		elif status == "ok":
			compared += 1
			totals["manifest_all"] += manifest_all
			totals["manifest_arch"] += manifest_arch
			totals["private"] += sum(private.values())
			totals["matched"] += matched_bytes
			totals["extra"] += extra_bytes
			totals["missing"] += missing_bytes
			if archive != "-":
				totals["archive"] += int(archive)
		print(
			"%s\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%s\t%s"
			% (
				op, len(refs), manifest_all, manifest_arch, sum(private.values()),
				matched_bytes, extra_bytes, len(extra), missing_bytes, len(missing),
				archive, status,
			)
		)

	for ref, err in failed:
		print("fetch failed: %s: %s" % (ref, err), file=sys.stderr)

	print()
	if os.environ.get("MAN_BLOBS"):
		print(
			"compared=%d manifest_all=%d manifest_%s=%d private=%d matched=%d extra=%d missing=%d archive=%d"
			% (
				compared, totals["manifest_all"], arch, totals["manifest_arch"],
				totals["private"], totals["matched"], totals["extra"], totals["missing"],
				totals["archive"],
			)
		)
		print(
			"catalog blobs in every operator: %d bytes=%d (left out of the columns above)"
			% (len(shared), shared_bytes)
		)
	print("manifest_all sums every architecture. extra_bytes are in the archive and not named by those manifests.")
	print("missing_bytes are named by the manifests and not in the archive. archive is the tar file size.")
	if incomplete or failed:
		sys.exit(1)


class _LinePrefix:
	# Put the catalog and version at the start of every line written
	# to the terminal. The TSV files are written on their own and stay plain.
	def __init__(self, raw, prefix):
		self.raw = raw
		self.prefix = prefix
		self.pending = True

	def write(self, data):
		if not isinstance(data, str):
			data = data.decode()
		out = []
		for chunk in data.splitlines(keepends=True):
			if self.pending:
				out.append(self.prefix)
				self.pending = False
			out.append(chunk)
			if chunk.endswith("\n"):
				self.pending = True
		self.raw.write("".join(out))
		return len(data)

	def flush(self):
		self.raw.flush()

	def __getattr__(self, name):
		return getattr(self.raw, name)


def install_line_prefix():
	prefix = "%s v%s\t" % (
		os.environ.get("MAN_CATALOG") or "?",
		os.environ.get("MAN_VERSION") or "?",
	)
	sys.stdout = _LinePrefix(sys.stdout, prefix)
	sys.stderr = _LinePrefix(sys.stderr, prefix)


def size_main():
	# Operator bytes count each digest once. Image bytes count that image's
	# own blobs, so a shared layer appears in each image and once in the operator.
	install_line_prefix()
	ops = read_ops()
	channels = load_index(os.environ.get("MAN_INDEX") or "")
	logs = os.environ.get("MAN_LOGS") or ""
	configs = os.environ.get("MAN_CONFIGS") or ""
	arch = os.environ.get("MAN_ARCH") or host_platform_arch()
	out_dir = os.environ.get("MAN_OUT") or ""
	measured_path = os.environ.get("MAN_BLOBS") or ""
	per, shared, shared_bytes = load_blobs(measured_path)
	fetch, failed = make_fetch(os.environ.get("MAN_AUTH") or "")
	workers = parallel_workers()
	print("manifest fetches in parallel: %d" % workers, file=sys.stderr)
	print("manifest cache: %s" % manifest_cache_root(), file=sys.stderr)
	incomplete = False
	op_rows = []
	image_rows = []
	blob_rows = []
	compare_rows = []

	print("# operator\tchannel\timages\tblobs\tbytes\t%s_bytes" % arch)
	for op in ops:
		refs, channel, err = resolve_refs(op, configs, channels, logs)
		if err:
			print("%s: %s" % (op, err), file=sys.stderr)
			print("%s\t%s\t0\t0\t-\t-" % (op, channel or "-"))
			incomplete = True
			continue
		print("sizing %s (%d images)" % (op, len(refs)), file=sys.stderr)
		before = len(failed)
		merged = {}
		# One walk per image, all of them at once. Image rows keep that
		# image's own blobs. The operator total counts each digest once.
		for ref, one in zip(refs, walk_refs(refs, fetch, None, workers)):
			image_rows.append((op, sum(one.values()), len(one), ref))
			merge_blobs(merged, one)
		if len(failed) > before:
			incomplete = True
		amd64 = sum(sum_refs(refs, fetch, arch, workers).values())
		total = sum(merged.values())
		print("%s\t%s\t%d\t%d\t%d\t%d" % (op, channel, len(refs), len(merged), total, amd64))
		op_rows.append((op, channel, len(refs), len(merged), total, amd64))
		for digest in sorted(merged):
			blob_rows.append((op, digest, merged[digest]))
		if measured_path and op in per:
			private = {
				digest: size
				for digest, size in per[op].items()
				if digest not in shared
			}
			# Catalog blobs are in every archive. A manifest that also names
			# one of them is not a gap. private still leaves those blobs out.
			missing = set(merged) - set(per[op])
			extra = set(private) - set(merged)
			missing_bytes = sum(merged[digest] for digest in missing)
			extra_bytes = sum(private[digest] for digest in extra)
			compare_rows.append((op, total, sum(private.values()), missing_bytes, len(missing), extra_bytes, len(extra)))
			if missing_bytes:
				incomplete = True

	if out_dir:
		os.makedirs(out_dir, exist_ok=True)
		write_tsv(
			os.path.join(out_dir, "operators.tsv"),
			"# operator\tchannel\timages\tblobs\tbytes\t%s_bytes\n" % arch,
			op_rows,
		)
		write_tsv(
			os.path.join(out_dir, "images.tsv"),
			"# operator\tbytes\tblobs\tref\n",
			image_rows,
		)
		write_tsv(
			os.path.join(out_dir, "blobs.tsv"),
			"# operator\tdigest\tbytes\n",
			blob_rows,
		)
		print("wrote %s" % out_dir, file=sys.stderr)

	if compare_rows:
		print()
		print("# compare\toperator\tmanifest\tprivate\tmissing_bytes\tmissing_blobs\textra_bytes\textra_blobs")
		for row in compare_rows:
			print("compare\t%s\t%d\t%d\t%d\t%d\t%d\t%d" % row)
		print(
			"catalog blobs in the measured file, left out of private: %d bytes=%d"
			% (len(shared), shared_bytes)
		)
	for ref, err in failed:
		print("fetch failed: %s: %s" % (ref, err), file=sys.stderr)
	if incomplete or failed:
		sys.exit(1)


def find_package_dir(root, want):
	# Catalog directories usually match the package name. Return the
	# directory whose olm.package name is want.
	dec = json.JSONDecoder()
	for name in sorted(os.listdir(root)):
		path = os.path.join(root, name, "catalog.json")
		if not os.path.isfile(path):
			continue
		raw = open(path, encoding="utf-8").read()
		index = 0
		while index < len(raw) and raw[index].isspace():
			index += 1
		try:
			obj, _end = dec.raw_decode(raw, index)
		except json.JSONDecodeError:
			continue
		if isinstance(obj, dict) and obj.get("schema") == "olm.package" and obj.get("name") == want:
			sys.stdout.write(os.path.join(root, name))
			return 0
	return 1


def main():
	cmd = sys.argv[1] if len(sys.argv) > 1 else ""
	if cmd == "self-test":
		self_test()
		return
	if cmd == "find-package":
		if len(sys.argv) != 4:
			print("usage: manifest_size.py find-package DIR PACKAGE", file=sys.stderr)
			sys.exit(2)
		sys.exit(find_package_dir(sys.argv[2], sys.argv[3]))
	if cmd == "compare":
		compare_main()
		return
	if cmd == "size":
		size_main()
		return
	print("usage: manifest_size.py self-test|compare|size", file=sys.stderr)
	sys.exit(2)


if __name__ == "__main__":
	try:
		main()
	except AssertionError as exc:
		print("self-test failed: %s" % exc, file=sys.stderr)
		sys.exit(1)
