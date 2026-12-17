#!/bin/bash
# Check a measured operator size set before it replaces catalogs/sizes.
#
# Confirms sizes.txt and the blob index agree, compares the new blobs to
# the previous file, and runs estimate-isc-size.sh on the new blobs.
# A size change is reported. It is not a failure. A broken index is.
#
# Usage:
#   tools/check-operator-sizes.sh --version 4.22 \
#       --sizes DIR/sizes.txt --blobs DIR/blobs.tsv
#
# --previous defaults to catalogs/sizes/<catalog>-v<version>-<arch>.blobs.
# A missing previous file skips the comparison.
# --min-change is a percent. Operators in both files are listed only when
# their private size moved by more than that. Default is 10.

set -u

catalog=redhat-operator
version=4.22
arch=
sizes=
blobs=
previous=
min_change=10

usage() {
	echo "Usage: check-operator-sizes.sh --sizes FILE --blobs FILE [--version VER] [--catalog NAME] [--arch ARCH] [--previous FILE] [--min-change PERCENT]" >&2
	echo "  --arch defaults to this machine (amd64, arm64, ppc64le, or s390x)." >&2
}

while [ $# -gt 0 ]; do
	case "$1" in
		--sizes) sizes=$2; shift 2 ;;
		--blobs) blobs=$2; shift 2 ;;
		--version) version=$2; shift 2 ;;
		--catalog) catalog=$2; shift 2 ;;
		--arch) arch=$2; shift 2 ;;
		--previous) previous=$2; shift 2 ;;
		--min-change) min_change=$2; shift 2 ;;
		-h|--help) usage; exit 0 ;;
		*) echo "Unknown option: $1" >&2; usage; exit 1 ;;
	esac
done

if [ -z "$sizes" ] || [ -z "$blobs" ]; then
	usage
	exit 1
fi
if [ ! -f "$sizes" ]; then
	echo "sizes.txt not found: $sizes" >&2
	exit 1
fi
if [ ! -f "$blobs" ]; then
	echo "Blob index not found: $blobs" >&2
	echo "The measure script writes it after every operator in the run has finished." >&2
	exit 2
fi

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd -P)
ROOT=$(cd "$SCRIPT_DIR/.." && pwd -P)
# shellcheck source=size-arch.sh
. "$SCRIPT_DIR/size-arch.sh"
_raw=$arch
arch=$(size_resolve_arch "$_raw") || {
	echo "--arch ${_raw:-$(uname -m)} is not amd64, arm64, ppc64le, or s390x." >&2
	exit 1
}
if [ -z "$previous" ]; then
	previous="$ROOT/catalogs/sizes/${catalog}-v${version}-${arch}.blobs"
fi
if ! printf '%s\n' "$min_change" | grep -Eq '^[0-9]+([.][0-9]+)?$'; then
	echo "--min-change must be a non-negative number" >&2
	exit 1
fi

export CHK_SIZES="$sizes"
export CHK_BLOBS="$blobs"
export CHK_PREV="$previous"
export CHK_CATALOG="$catalog"
export CHK_VERSION="$version"
export CHK_ARCH="$arch"
export CHK_EST="$ROOT/scripts/estimate-isc-size.sh"
export CHK_MIN_CHANGE="$min_change"

python3 - << 'PY'
import os
import re
import subprocess
import sys
import tempfile

sizes_path = os.environ["CHK_SIZES"]
blobs_path = os.environ["CHK_BLOBS"]
prev_path = os.environ["CHK_PREV"]
catalog = os.environ["CHK_CATALOG"]
version = os.environ["CHK_VERSION"]
arch = os.environ["CHK_ARCH"]
estimator = os.environ["CHK_EST"]
min_change = float(os.environ["CHK_MIN_CHANGE"])

fail = 0
digest_re = re.compile(r"^[0-9a-f]{64}$")

def bad(msg):
	global fail
	fail += 1
	print(f"  FAIL: {msg}")

def ok(msg):
	print(f"  PASS: {msg}")

def size_s(n):
	sign = "-" if n < 0 else ""
	n = abs(n)
	if n >= 1024 ** 3:
		return f"{sign}{n / 1024 ** 3:.2f} GiB"
	if n >= 1024 ** 2:
		return f"{sign}{n / 1024 ** 2:.1f} MiB"
	return f"{sign}{n} B"

def signed_size(n):
	if n > 0:
		return "+" + size_s(n)
	return size_s(n)

def signed_pct(was, now):
	if was <= 0:
		return "n/a"
	pct = (now - was) * 100 / was
	return f"{pct:+.1f}%"

def over_threshold(was, now):
	# No previous size: the whole amount is a change.
	if was <= 0:
		return now != 0
	return abs(now - was) * 100 / was > min_change

def load_blobs(path):
	per = {}
	rows = 0
	for raw in open(path, encoding="utf-8"):
		line = raw.strip()
		if not line or line.startswith("#"):
			continue
		parts = line.split("\t") if "\t" in line else line.split()
		if len(parts) < 3:
			bad(f"{path}: short row {line[:80]!r}")
			continue
		op, digest, size_s = parts[0], parts[1], parts[2]
		try:
			size = int(size_s)
		except ValueError:
			bad(f"{op}: size is not an integer ({size_s})")
			continue
		if not digest_re.fullmatch(digest):
			bad(f"{op}: digest is not 64 hex chars")
			continue
		if size <= 0:
			bad(f"{op}: blob {digest[:12]} has size {size}")
			continue
		bucket = per.setdefault(op, {})
		if digest in bucket and bucket[digest] != size:
			bad(f"{op}: digest {digest[:12]} listed twice with different sizes")
		bucket[digest] = size
		rows += 1
	return per, rows

def latest_status(path):
	latest = {}
	archives = {}
	for raw in open(path, encoding="utf-8"):
		parts = raw.rstrip("\n").split("\t")
		if len(parts) < 3 or not parts[0]:
			bad(f"sizes.txt short row: {raw.rstrip()[:80]!r}")
			continue
		op, nbytes, status = parts[0], parts[1], parts[2]
		try:
			archives[op] = int(nbytes)
		except ValueError:
			bad(f"{op}: archive size is not an integer")
			continue
		if status not in ("ok", "fail"):
			bad(f"{op}: status {status!r} is not ok or fail")
			continue
		latest[op] = status
	return latest, archives

def union_bytes(per, names):
	merged = {}
	for name in names:
		merged.update(per[name])
	return sum(merged.values())

def private_bytes(per):
	if not per:
		return {}
	sets = [set(blobs) for blobs in per.values()]
	shared = set.intersection(*sets) if sets else set()
	out = {}
	for op, blobs in per.items():
		out[op] = sum(size for digest, size in blobs.items() if digest not in shared)
	return out

print("=== validate ===")
latest, archives = latest_status(sizes_path)
ok_ops = sorted(op for op, st in latest.items() if st == "ok")
fail_ops = sorted(op for op, st in latest.items() if st == "fail")
print(f"  sizes.txt operators: {len(ok_ops)} ok, {len(fail_ops)} fail")
zero_archives = [op for op in ok_ops if archives.get(op, 0) <= 0]
for op in zero_archives:
	bad(f"{op}: ok with archive size {archives.get(op, 0)}")
if ok_ops and not zero_archives:
	ok("every ok operator has a non-zero archive")

per, rows = load_blobs(blobs_path)
print(f"  blob index: {len(per)} operators, {rows} rows")
blob_ops = set(per)
if blob_ops - set(ok_ops):
	bad("blob index contains operators that are not ok: " + ", ".join(sorted(blob_ops - set(ok_ops))[:8]))
else:
	ok("blob index has no failed operators")
missing = [op for op in ok_ops if op not in per]
if missing:
	bad("ok operators with no blobs (" + str(len(missing)) + "): " + ", ".join(missing[:5]))
else:
	ok("every ok operator has blob rows")

over = []
for op in ok_ops:
	if op not in per:
		continue
	total = sum(per[op].values())
	if total > archives.get(op, 0):
		over.append(op)
if over:
	bad("blob bytes exceed the archive for: " + ", ".join(over[:8]))
else:
	ok("blob bytes fit inside each archive")

# One digest must be one size. The estimator keeps the last operator's size.
conflicts = 0
seen_size = {}
for blobs in per.values():
	for digest, size in blobs.items():
		prev = seen_size.get(digest)
		if prev is not None and prev != size:
			conflicts += 1
		seen_size[digest] = size
if conflicts:
	bad(f"{conflicts} digests have different sizes in different operators")
else:
	ok("each digest has one size")

def print_changes():
	# Printed last so this is what is on screen at the yes/no prompt.
	# Private size excludes layers shared by every operator in that set.
	print()
	print("=== changes ===")
	threshold = int(min_change) if min_change == int(min_change) else min_change
	if not (prev_path and os.path.isfile(prev_path)):
		if prev_path:
			whole = union_bytes(per, sorted(per))
			print(f"  no previous file at {prev_path}")
			print(f"  operators: {len(per)}")
			print(f"  union: {size_s(whole)}")
		else:
			print("  comparison skipped")
		if fail_ops:
			print("  failed, omitted: " + ", ".join(fail_ops))
		return

	old, _old_rows = load_blobs(prev_path)
	old_names = set(old)
	new_names = set(per)
	both = sorted(old_names & new_names)
	only_old = sorted(old_names - new_names)
	only_new = sorted(new_names - old_names)
	deltas = []
	if both:
		old_u = union_bytes(old, both)
		new_u = union_bytes(per, both)
		pct = (new_u - old_u) * 100 / old_u if old_u else 0
		print(f"  union of shared operators: {size_s(old_u)} -> {size_s(new_u)} ({pct:+.1f}%)")
	print(f"  in both: {len(both)}  only previous: {len(only_old)}  only new: {len(only_new)}")
	if both:
		old_p = private_bytes({op: old[op] for op in both})
		new_p = private_bytes({op: per[op] for op in both})
		for op in both:
			deltas.append((new_p[op] - old_p[op], op, old_p[op], new_p[op]))
		grown = [d for d in deltas if d[0] > 0]
		shrunk = [d for d in deltas if d[0] < 0]
		same = len(both) - len(grown) - len(shrunk)
		print(f"  private bytes: {len(grown)} grew, {len(shrunk)} shrank, {same} unchanged")
	if fail_ops:
		print("  failed, omitted: " + ", ".join(fail_ops))

	old_priv_all = private_bytes(old)
	new_priv_all = private_bytes(per)
	rows = []
	hidden_n = 0
	hidden_sum = 0
	for delta, op, was, now in deltas:
		if over_threshold(was, now):
			label = f"{signed_size(delta)}, {signed_pct(was, now)}"
			rows.append((abs(delta), op, size_s(was), size_s(now), label))
		else:
			hidden_n += 1
			hidden_sum += delta
	for op in only_new:
		sz = new_priv_all.get(op, 0)
		rows.append((abs(sz), op, "-", size_s(sz), "added"))
	for op in only_old:
		sz = old_priv_all.get(op, 0)
		rows.append((abs(sz), op, size_s(sz), "-", "dropped"))
	rows.sort(key=lambda row: (-row[0], row[1]))
	print(f"  private size changes over {threshold}% (shared layers excluded):")
	if not rows:
		print("    no operator over the threshold")
	for _abs, op, was, now, label in rows:
		print(f"    {op}  {was} -> {now}  ({label})")
	hidden_word = "operator" if hidden_n == 1 else "operators"
	print(f"  hidden: {hidden_n} {hidden_word} under {threshold}%, combined {signed_size(hidden_sum)}")

print("=== calculator ===")
if len(per) < 2:
	bad("need at least two measured operators to exercise the calculator")
else:
	names = sorted(per)
	left, right = names[0], names[1]
	best = 0
	for i, a in enumerate(names):
		for b in names[i + 1:]:
			shared = set(per[a]) & set(per[b])
			score = sum(per[a][d] for d in shared)
			if score > best:
				best = score
				left, right = a, b
	expected = union_bytes(per, [left, right])
	with tempfile.TemporaryDirectory() as tmp:
		sizes_dir = os.path.join(tmp, "sizes")
		os.makedirs(sizes_dir)
		dest = os.path.join(sizes_dir, f"{catalog}-v{version}-{arch}.blobs")
		with open(dest, "w", encoding="utf-8") as out:
			out.write("# operator\tdigest\tbytes\n")
			for op in (left, right):
				for digest in sorted(per[op]):
					out.write(f"{op}\t{digest}\t{per[op][digest]}\n")
		isc = os.path.join(tmp, "two.yaml")
		with open(isc, "w", encoding="utf-8") as out:
			out.write(
				"kind: ImageSetConfiguration\n"
				"apiVersion: mirror.openshift.io/v2alpha1\n"
				"mirror:\n"
				"  operators:\n"
				f"  - catalog: registry.redhat.io/redhat/{catalog}-index:v{version}\n"
				"    packages:\n"
				f"    - name: {left}\n"
				f"    - name: {right}\n"
			)
		proc = subprocess.run(
			[estimator, "--shell", "--sizes-dir", sizes_dir, "--arch", arch, "--isc", isc],
			check=False,
			text=True,
			capture_output=True,
		)
		if proc.returncode != 0:
			bad(f"estimator exit {proc.returncode}: {proc.stderr.strip()[:200]}")
		else:
			vals = {}
			for line in proc.stdout.splitlines():
				if "=" in line:
					k, v = line.split("=", 1)
					vals[k] = v
			got = int(vals.get("estimate_bytes", "-1"))
			if got != expected:
				bad(f"two-operator union is {got}, blob index says {expected}")
			else:
				ok(f"two operators ({left}, {right}) match the blob union ({size_s(expected)})")
			if vals.get("known") != "2" or vals.get("estimated") != "0":
				bad(f"known={vals.get('known')} estimated={vals.get('estimated')}")
			else:
				ok("both operators are known and nothing is guessed")
			if vals.get("pad_percent") != "0":
				bad(f"pad_percent is {vals.get('pad_percent')}")
			else:
				ok("no pad on a complete blob index")

			# One name the index does not have. The guess path must still run.
			isc2 = os.path.join(tmp, "guess.yaml")
			with open(isc2, "w", encoding="utf-8") as out:
				out.write(
					"kind: ImageSetConfiguration\n"
					"apiVersion: mirror.openshift.io/v2alpha1\n"
					"mirror:\n"
					"  platform:\n"
					"    channels:\n"
					f"    - name: stable-{version}\n"
					"  operators:\n"
					f"  - catalog: registry.redhat.io/redhat/{catalog}-index:v{version}\n"
					"    packages:\n"
					f"    - name: {left}\n"
					"    - name: not-measured-check\n"
				)
			# The guess uses the median of every operator in the file, so
			# give it the full new index, not just the pair.
			with open(dest, "w", encoding="utf-8") as out:
				out.write("# operator\tdigest\tbytes\n")
				for op in sorted(per):
					for digest in sorted(per[op]):
						out.write(f"{op}\t{digest}\t{per[op][digest]}\n")
			proc = subprocess.run(
				[estimator, "--shell", "--sizes-dir", sizes_dir, "--arch", arch, "--isc", isc2],
				check=False,
				text=True,
				capture_output=True,
			)
			if proc.returncode != 0:
				bad(f"guess estimator exit {proc.returncode}: {proc.stderr.strip()[:200]}")
			else:
				vals = {}
				for line in proc.stdout.splitlines():
					if "=" in line:
						k, v = line.split("=", 1)
						vals[k] = v
				if vals.get("known") != "1" or vals.get("estimated") != "1":
					bad(f"guess known={vals.get('known')} estimated={vals.get('estimated')}")
				elif int(vals.get("estimate_bytes", "0")) <= 0:
					bad("guess estimate is not positive")
				elif vals.get("estimated_operators") != "not-measured-check":
					bad(f"guess name is {vals.get('estimated_operators')!r}")
				else:
					ok("a missing operator is estimated and the total stays positive")
				platform = 22 * 1024 ** 3
				if vals.get("platform_bytes") != str(platform):
					bad(f"platform_bytes is {vals.get('platform_bytes')}")
				else:
					ok("platform figure is still 22 GiB")

print_changes()

print()
if fail:
	print(f"{fail} FAILED")
	sys.exit(1)
print("ALL PASSED")
PY
