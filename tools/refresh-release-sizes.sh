#!/bin/bash
# Refresh redhat operator blob sizes during a release.
#
# The minors are the one in aba.conf plus the two newest minors whose
# redhat-operator-index image exists. Today that is the current line
# (4.22) and the two newest catalogs past it (for example 5.1 and 5.2).
#
# Each minor is sized from registry manifests. The catalog index blobs
# are added onto every operator, which is how the estimator sees the
# catalog. The result is compared with catalogs/sizes. A private-size
# change over 10%, or a union of the shared operators over 10%, stops
# the release and prints the operators. A minor with no file yet is
# added. Nothing is copied when any minor is over the limit.
#
#   tools/refresh-release-sizes.sh
#   tools/refresh-release-sizes.sh --dry-run
#   tools/refresh-release-sizes.sh --arch s390x
#   tools/refresh-release-sizes.sh --detect
#   tools/refresh-release-sizes.sh --check OLD NEW
#
# --arch selects the catalogs/sizes filename (redhat-operator-v<ver>-<arch>.blobs).
# With no --arch, the file is this machine's architecture.
#
# --dry-run prints the three minors and the catalogs/sizes file each one
# would update. It does not size images and it does not copy.
#
# --work DIR skips the registry. DIR/<version>/blobs.tsv is the fresh file.
# --versions V,V,V overrides discovery. Tests use both.

set -u

ROOT=$(cd "$(dirname "$0")/.." && pwd -P)
MAX_CHANGE=10
dest="$ROOT/catalogs/sizes"
work=
versions=
do_detect=0
do_dry=0
do_check=0
check_old=
check_new=
arch=

usage() {
	echo "Usage: refresh-release-sizes.sh [--dry-run] [--detect] [--arch ARCH] [--versions V,V,V] [--work DIR] [--dest DIR] [--max-change N] [--check OLD NEW]" >&2
	echo "  --arch defaults to this machine (amd64, arm64, ppc64le, or s390x)." >&2
}

while [ $# -gt 0 ]; do
	case "$1" in
		--detect) do_detect=1; shift ;;
		--dry-run) do_dry=1; shift ;;
		--versions) versions=$2; shift 2 ;;
		--work) work=$2; shift 2 ;;
		--dest) dest=$2; shift 2 ;;
		--max-change) MAX_CHANGE=$2; shift 2 ;;
		--arch) arch=$2; shift 2 ;;
		--check)
			do_check=1
			check_old=$2
			check_new=$3
			shift 3
			;;
		-h|--help) usage; exit 0 ;;
		*) echo "Unknown option: $1" >&2; usage; exit 1 ;;
	esac
done

if ! printf '%s\n' "$MAX_CHANGE" | grep -Eq '^[0-9]+([.][0-9]+)?$'; then
	echo "--max-change must be a non-negative number" >&2
	exit 1
fi
# shellcheck source=size-arch.sh
. "$ROOT/tools/size-arch.sh"
_raw=$arch
arch=$(size_resolve_arch "$_raw") || {
	echo "--arch ${_raw:-$(uname -m)} is not amd64, arm64, ppc64le, or s390x." >&2
	exit 1
}

# Print the operators that moved and exit 1 when the fresh file is too far
# from the shipped one. Exit 0 when every shared operator, and their union,
# stayed within MAX_CHANGE percent. Shared layers (the catalog) are left
# out of the per-operator number. Added operators are listed and allowed.
gate() {
	CHK_OLD=$1 CHK_NEW=$2 CHK_MAX=$MAX_CHANGE python3 - << 'PY'
import os
import sys

old_path = os.environ["CHK_OLD"]
new_path = os.environ["CHK_NEW"]
limit = float(os.environ["CHK_MAX"])

def load(path):
	per = {}
	for raw in open(path, encoding="utf-8"):
		if not raw.strip() or raw.startswith("#"):
			continue
		parts = raw.rstrip("\n").split("\t") if "\t" in raw else raw.split()
		if len(parts) < 3:
			print("short row in %s" % path, file=sys.stderr)
			sys.exit(2)
		op, digest, size_s = parts[0], parts[1], parts[2]
		try:
			size = int(size_s)
		except ValueError:
			print("%s: size is not an integer" % op, file=sys.stderr)
			sys.exit(2)
		have = per.setdefault(op, {})
		if digest in have and have[digest] != size:
			print("%s %s has two sizes" % (op, digest), file=sys.stderr)
			sys.exit(2)
		have[digest] = size
	return per

def private(per):
	sets = [set(blobs) for blobs in per.values()]
	shared = set.intersection(*sets) if sets else set()
	out = {}
	for op, blobs in per.items():
		out[op] = sum(size for digest, size in blobs.items() if digest not in shared)
	return out

def union(per, names):
	merged = {}
	for name in names:
		merged.update(per[name])
	return sum(merged.values())

def size_s(n):
	sign = "-" if n < 0 else ""
	n = abs(n)
	if n >= 1024 ** 3:
		return "%s%.2f GiB" % (sign, n / 1024 ** 3)
	if n >= 1024 ** 2:
		return "%s%.1f MiB" % (sign, n / 1024 ** 2)
	return "%s%d B" % (sign, n)

def pct(was, now):
	if was <= 0:
		return None if now == 0 else 100.0
	return (now - was) * 100.0 / was

old = load(old_path)
new = load(new_path)
old_p = private(old)
new_p = private(new)
both = sorted(set(old) & set(new))
only_old = sorted(set(old) - set(new))
only_new = sorted(set(new) - set(old))
bad = []
old_u = union(old, both) if both else 0
new_u = union(new, both) if both else 0
union_pct = pct(old_u, new_u)
print("  union of shared operators: %s -> %s (%s)" % (
	size_s(old_u), size_s(new_u),
	"n/a" if union_pct is None else "%+.1f%%" % union_pct,
))
if union_pct is not None and abs(union_pct) > limit:
	bad.append("union moved %+.1f%% (limit %s%%)" % (union_pct, limit))
print("  in both: %d  only previous: %d  only new: %d" % (len(both), len(only_old), len(only_new)))
for op in only_old:
	bad.append("%s dropped (%s)" % (op, size_s(old_p.get(op, 0))))
	print("    %s  %s -> -  (dropped)" % (op, size_s(old_p.get(op, 0))))
for op in only_new:
	print("    %s  - -> %s  (added)" % (op, size_s(new_p.get(op, 0))))
for op in both:
	was = old_p.get(op, 0)
	now = new_p.get(op, 0)
	change = pct(was, now)
	if change is None or abs(change) <= limit:
		continue
	bad.append("%s %+.1f%%" % (op, change))
	print("    %s  %s -> %s  (%+.1f%%)" % (op, size_s(was), size_s(now), change))
if bad:
	print("  over the %s%% limit:" % limit)
	for line in bad:
		print("    %s" % line)
	sys.exit(1)
print("  within %s%%" % limit)
PY
}

# Put the catalog index image's blobs on every operator. The estimator
# treats a digest that is on every operator as the catalog and counts it once.
add_catalog() {
	local ver=$1 path=$2
	REL_VER=$ver REL_BLOBS=$path REL_ROOT=$ROOT python3 - << 'PY'
import importlib.util
import os
import sys

root = os.environ["REL_ROOT"]
ver = os.environ["REL_VER"]
path = os.environ["REL_BLOBS"]
os.environ["MAN_PARALLEL"] = "4"
spec = importlib.util.spec_from_file_location(
	"manifest_size", os.path.join(root, "tools", "manifest_size.py"))
ms = importlib.util.module_from_spec(spec)
spec.loader.exec_module(ms)
auth = os.path.expanduser("~/.docker/config.json")
fetch, failed = ms.make_fetch(auth)
ref = "registry.redhat.io/redhat/redhat-operator-index:v%s" % ver
blobs = ms.sum_refs([ref], fetch, None, 4)
if failed or not blobs:
	print("Could not read catalog index %s" % ref, file=sys.stderr)
	for item in failed:
		print("  %s" % (item,), file=sys.stderr)
	sys.exit(1)
per = {}
order = []
header = "# operator\tdigest\tbytes\n"
with open(path, encoding="utf-8") as handle:
	first = True
	for raw in handle:
		if first and raw.startswith("#"):
			header = raw if raw.endswith("\n") else raw + "\n"
			first = False
			continue
		first = False
		if not raw.strip() or raw.startswith("#"):
			continue
		op, digest, size_s = raw.rstrip("\n").split("\t")[:3]
		if op not in per:
			order.append(op)
			per[op] = {}
		per[op][digest] = int(size_s)
if not order:
	print("No operators in %s" % path, file=sys.stderr)
	sys.exit(1)
added = 0
for op in order:
	for digest, size in blobs.items():
		if size <= 0 or digest in per[op]:
			continue
		per[op][digest] = size
		added += 1
tmp = path + ".tmp"
with open(tmp, "w", encoding="utf-8") as out:
	out.write(header)
	for op in order:
		for digest, size in per[op].items():
			out.write("%s\t%s\t%s\n" % (op, digest, size))
os.replace(tmp, path)
print("  catalog index blobs: %d (%s bytes), %d rows added" % (
	len(blobs), sum(blobs.values()), added), file=sys.stderr)
PY
}

catalog_exists() {
	local ver=$1
	# RHEL 8 skopeo 1.14 rejects --retry-delay. That flag arrived in 1.18.
	local _aba_os opt_skopeo_retry_delay
	_aba_os=$(. /etc/os-release 2>/dev/null || true; printf '%s %s' "${ID:-}" "${VERSION_ID:-}")
	[ "${_aba_os%% *}" = rhel ] && [[ "${_aba_os#* }" == 8* ]] && opt_skopeo_retry_delay="" || opt_skopeo_retry_delay="--retry-delay 1s"
	timeout 40 skopeo inspect --retry-times 1 $opt_skopeo_retry_delay --raw \
		"docker://registry.redhat.io/redhat/redhat-operator-index:v${ver}" >/dev/null 2>&1
}

# aba.conf's minor, plus the two newest minors that have a catalog image.
discover_versions() {
	export ABA_ROOT=$ROOT
	# shellcheck disable=SC1091
	source "$ROOT/scripts/include_all.sh"
	local raw base nxt cur probes
	raw=$(grep '^ocp_version=' "$ROOT/aba.conf" | head -n 1 | cut -d= -f2 | awk '{print $1}')
	base=$(_ver_minor "$raw")
	if [ -z "$base" ]; then
		echo "Could not read ocp_version from aba.conf" >&2
		return 1
	fi
	local -a found=() queue=()
	local -A seen=()
	seen["$base"]=1
	# Walk forward from the configured minor even when that image is gone,
	# so the newest catalogs are still found.
	queue+=("$base")
	if catalog_exists "$base"; then
		found+=("$base")
	fi
	probes=0
	while [ "${#queue[@]}" -gt 0 ] && [ "$probes" -lt 16 ]; do
		cur=${queue[0]}
		if [ "${#queue[@]}" -eq 1 ]; then
			queue=()
		else
			queue=("${queue[@]:1}")
		fi
		for nxt in "$(_next_minor "$cur")" "$(_next_major "$cur")"; do
			[ -n "$nxt" ] || continue
			[ -n "${seen[$nxt]:-}" ] && continue
			seen["$nxt"]=1
			probes=$(( probes + 1 ))
			if catalog_exists "$nxt"; then
				found+=("$nxt")
				queue+=("$nxt")
			fi
		done
	done
	if [ "${#found[@]}" -eq 0 ]; then
		echo "No redhat-operator-index image found" >&2
		return 1
	fi
	local -a sorted highest picked
	mapfile -t sorted < <(printf '%s\n' "${found[@]}" | sort -V | uniq)
	highest=()
	local i
	i=${#sorted[@]}
	while [ "$i" -gt 0 ] && [ "${#highest[@]}" -lt 2 ]; do
		i=$(( i - 1 ))
		[ "${sorted[$i]}" = "$base" ] && continue
		highest+=("${sorted[$i]}")
	done
	picked=()
	local one have
	have=0
	for one in "${sorted[@]}"; do
		if [ "$one" = "$base" ]; then
			have=1
		fi
	done
	if [ "$have" -eq 1 ]; then
		picked+=("$base")
	fi
	for one in "${highest[@]}"; do
		picked+=("$one")
	done
	if [ "$have" -ne 1 ]; then
		mapfile -t picked < <(printf '%s\n' "${sorted[@]}" | sort -V | uniq | tail -n 3)
	fi
	printf '%s\n' "${picked[@]}" | sort -V | uniq
}

if [ "$do_check" -eq 1 ]; then
	if [ -z "$check_old" ] || [ -z "$check_new" ]; then
		usage
		exit 1
	fi
	gate "$check_old" "$check_new"
	exit $?
fi

ver_list=()
if [ -n "$versions" ]; then
	IFS=',' read -r -a ver_list <<< "$versions"
else
	mapfile -t ver_list < <(discover_versions)
fi
if [ "${#ver_list[@]}" -eq 0 ]; then
	echo "No versions to size" >&2
	exit 1
fi
echo "Versions: ${ver_list[*]}"
if [ "$do_detect" -eq 1 ] && [ "$do_dry" -eq 0 ]; then
	exit 0
fi
if [ "$do_dry" -eq 1 ]; then
	if [ ! -d "$dest" ]; then
		echo "Size directory not found: $dest" >&2
		exit 1
	fi
	for ver in "${ver_list[@]}"; do
		[ -n "$ver" ] || continue
		prev="$dest/redhat-operator-v${ver}-${arch}.blobs"
		if [ -f "$prev" ]; then
			echo "  $ver  $prev  compare with the current file"
		else
			echo "  $ver  $prev  add, no current file"
		fi
	done
	echo "Dry run. catalogs/sizes was not changed."
	exit 0
fi

if [ ! -d "$dest" ]; then
	echo "Size directory not found: $dest" >&2
	exit 1
fi

own_work=0
if [ -z "$work" ]; then
	work=$(mktemp -d)
	own_work=1
fi

cleanup() {
	if [ "$own_work" -eq 1 ] && [ -n "${work:-}" ]; then
		rm -rf "$work"
	fi
}

sized=0
for ver in "${ver_list[@]}"; do
	[ -n "$ver" ] || continue
	fresh="$work/$ver/blobs.tsv"
	if [ "$own_work" -eq 1 ]; then
		echo "Sizing redhat-operator $ver"
		if ! PYTHONUNBUFFERED=1 "$ROOT/tools/size-operators-from-manifests.sh" \
			--catalog redhat-operator \
			--version "$ver" \
			--arch "$arch" \
			--out "$work/$ver"; then
			echo "Sizing failed for $ver. catalogs/sizes was not changed." >&2
			echo "Partial output: $work" >&2
			own_work=0
			exit 1
		fi
		if ! add_catalog "$ver" "$fresh"; then
			echo "Catalog index was not added for $ver. catalogs/sizes was not changed." >&2
			echo "Partial output: $work" >&2
			own_work=0
			exit 1
		fi
	fi
	if [ ! -f "$fresh" ]; then
		echo "Fresh blobs not found: $fresh" >&2
		exit 1
	fi
	sized=$(( sized + 1 ))
done

if [ "$sized" -eq 0 ]; then
	echo "No versions to size" >&2
	exit 1
fi

fail=0
for ver in "${ver_list[@]}"; do
	[ -n "$ver" ] || continue
	fresh="$work/$ver/blobs.tsv"
	prev="$dest/redhat-operator-v${ver}-${arch}.blobs"
	echo "=== $ver ==="
	if [ ! -f "$prev" ]; then
		echo "  no previous file, will add redhat-operator-v${ver}-${arch}.blobs"
		continue
	fi
	if ! gate "$prev" "$fresh"; then
		fail=1
	fi
done

if [ "$fail" -ne 0 ]; then
	echo "Operator sizes moved by more than ${MAX_CHANGE}%. catalogs/sizes was not changed." >&2
	echo "Fresh data: $work" >&2
	own_work=0
	exit 1
fi

for ver in "${ver_list[@]}"; do
	[ -n "$ver" ] || continue
	fresh="$work/$ver/blobs.tsv"
	prev="$dest/redhat-operator-v${ver}-${arch}.blobs"
	cp "$fresh" "$prev"
	echo "Copied redhat-operator-v${ver}-${arch}.blobs"
done

cleanup
exit 0
