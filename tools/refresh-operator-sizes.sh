#!/bin/bash
# Copy a finished operator size measurement into catalogs/sizes.
#
# Runs check-operator-sizes.sh first. That report is the diff between
# the previous file (then) and this measurement (now). The copy happens
# only after an explicit yes on the terminal. A new version, with no
# previous file, is added the same way.
#
# Usage:
#   tools/refresh-operator-sizes.sh --version 4.22 \
#       --from ~/aba-operator-mirror-sizes/redhat-operator-v4.22
#
# --from is a directory on this machine that contains sizes.txt and
# blobs.tsv. That is the measure output, or a copy of those two files
# from the machine where you measured. --dest defaults to catalogs/sizes
# in this checkout.
# --min-change is a percent (default 10). The report lists operators
# whose private size moved by more than that.

set -u

catalog=redhat-operator
version=
arch=
from=
dest=
min_change=10

usage() {
	echo "Usage: refresh-operator-sizes.sh --version VER [--catalog NAME] [--arch ARCH] [--from DIR] [--dest DIR] [--min-change PERCENT]" >&2
	echo "  --arch defaults to this machine (amd64, arm64, ppc64le, or s390x)." >&2
}

while [ $# -gt 0 ]; do
	case "$1" in
		--version) version=$2; shift 2 ;;
		--catalog) catalog=$2; shift 2 ;;
		--arch) arch=$2; shift 2 ;;
		--from) from=$2; shift 2 ;;
		--dest) dest=$2; shift 2 ;;
		--min-change) min_change=$2; shift 2 ;;
		-h|--help) usage; exit 0 ;;
		*) echo "Unknown option: $1" >&2; usage; exit 1 ;;
	esac
done

if [ -z "$version" ]; then
	usage
	exit 1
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
if [ -z "$from" ]; then
	from="$HOME/aba-operator-mirror-sizes/${catalog}-v${version}"
fi
if [ -z "$dest" ]; then
	dest="$ROOT/catalogs/sizes"
fi

sizes="$from/sizes.txt"
blobs="$from/blobs.tsv"
base="${catalog}-v${version}-${arch}"
blob_dest="$dest/${base}.blobs"
sum_dest="$dest/${base}"

if [ ! -d "$dest" ]; then
	echo "Size directory not found: $dest" >&2
	exit 1
fi

"$SCRIPT_DIR/check-operator-sizes.sh" \
	--version "$version" \
	--catalog "$catalog" \
	--arch "$arch" \
	--sizes "$sizes" \
	--blobs "$blobs" \
	--previous "$blob_dest" \
	--min-change "$min_change"
rc=$?
if [ "$rc" -ne 0 ]; then
	echo "Not copied." >&2
	exit "$rc"
fi

echo
if [ -f "$blob_dest" ]; then
	echo "Replace $blob_dest"
else
	echo "Add $blob_dest"
fi
echo "and $sum_dest"
printf 'Proceed? [y/N] '

if [ ! -r /dev/tty ]; then
	echo
	echo "No terminal, so nothing was copied." >&2
	exit 0
fi
ans=
if ! read -r ans </dev/tty; then
	echo
	echo "Not copied."
	exit 0
fi
case "$ans" in
	y|Y|yes|YES) ;;
	*)
		echo "Not copied."
		exit 0
		;;
esac

set -e
set -o pipefail
blob_tmp=$(mktemp "$dest/.${base}.blobs.XXXXXX")
sum_tmp=$(mktemp "$dest/.${base}.XXXXXX")
cp "$blobs" "$blob_tmp"
{
	echo "# Single-operator oc-mirror archive sizes, bytes."
	echo "# ${catalog} v${version} ${arch}. Each archive includes the operator catalog."
	echo "# Prefer the sibling .blobs file, which lets the estimator count shared"
	echo "# layers once. This file is the fallback when that index is absent."
	awk -F '\t' '
		NF >= 3 && $1 != "" { status[$1] = $3; bytes[$1] = $2 }
		END {
			for (op in status)
				if (status[op] == "ok")
					print op, bytes[op]
		}
	' "$sizes" | sort
} > "$sum_tmp"
mv "$blob_tmp" "$blob_dest"
mv "$sum_tmp" "$sum_dest"
echo "Updated $blob_dest"
echo "Updated $sum_dest"
