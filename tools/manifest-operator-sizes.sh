#!/bin/bash
# Compare manifest blob sizes to a measured blobs.tsv.
#
# Blob bodies are not downloaded. The walk lives in tools/manifest_size.py.
# A manifest list is expanded to every architecture, because oc-mirror
# stores each member.
#
# Image refs come from the channel head of the catalog index (the bundle
# image and its relatedImages). --from-logs reads the refs oc-mirror
# actually copied, from each operator's oc-mirror.log, and skips the
# catalog index image.
#
# Blobs present in every operator of --blobs are the catalog index.
# They are left out of the per-operator comparison. The catalog digest
# recorded in an older archive may no longer be on the registry.
#
# The tar file is larger than the registry blobs. oc-mirror also packs
# a copy of the catalog files beside the blob store.
#
# To record sizes without a measured file, use
# tools/size-operators-from-manifests.sh.
#
#   tools/manifest-operator-sizes.sh --self-test
#   tools/manifest-operator-sizes.sh --version 4.22 --blobs blobs.tsv \
#       cincinnati-operator
#   tools/manifest-operator-sizes.sh --from-logs DIR --blobs blobs.tsv \
#       --sizes sizes.txt --ops cincinnati-operator web-terminal

set -u

catalog=redhat-operator
version=4.22
configs=
blobs=
sizes=
logs=
auth=$HOME/.docker/config.json
arch=
parallel=8
self_test=
ops=()

usage() {
	cat <<'EOF'
Usage: manifest-operator-sizes.sh [options] [operator ...]

  Sum each operator's blob sizes from registry manifests and, when
  --blobs is set, compare that sum to the measured archive.

Options:
  --catalog NAME   Catalog index prefix (default: redhat-operator)
  --version VER    OpenShift minor version (default: 4.22)
  --configs DIR    Extracted catalog configs (DIR/<operator>/catalog.json).
                   Without this, the image
                   registry.redhat.io/redhat/<catalog>-index:v<version>
                   is used. It is pulled when it is not already local.
  --from-logs DIR  Read copied image refs from DIR/<operator>/oc-mirror.log
                   instead of the catalog index.
  --blobs FILE     Measured blobs.tsv (operator, digest, bytes).
  --sizes FILE     Measured sizes.txt, for the tar file size column.
  --arch ARCH      Also sum this one architecture (default: this machine).
  --parallel N     Manifest fetches at once (default: 8).
  --authfile FILE  Registry auth (default: ~/.docker/config.json)
  --ops, -O        Operator names.
  --self-test      Check the manifest walk without contacting a registry.
  -h, --help       Show this help
EOF
}

while [ $# -gt 0 ]; do
	case "$1" in
		--catalog) catalog=$2; shift 2 ;;
		--version) version=$2; shift 2 ;;
		--configs) configs=$2; shift 2 ;;
		--from-logs) logs=$2; shift 2 ;;
		--blobs) blobs=$2; shift 2 ;;
		--sizes) sizes=$2; shift 2 ;;
		--arch) arch=$2; shift 2 ;;
		--parallel) parallel=$2; shift 2 ;;
		--authfile) auth=$2; shift 2 ;;
		--self-test) self_test=1; shift ;;
		--ops|-O)
			shift
			if [[ -z "${1:-}" || "$1" == -* ]]; then
				echo "missing argument after --ops" >&2
				exit 1
			fi
			while [[ -n "${1:-}" && "$1" != -* ]]; do
				ops+=("$1")
				shift
			done
			;;
		-h|--help) usage; exit 0 ;;
		--) shift; break ;;
		-*) echo "Unknown option: $1" >&2; usage >&2; exit 1 ;;
		*) ops+=("$1"); shift ;;
	esac
done
while [ $# -gt 0 ]; do
	ops+=("$1")
	shift
done

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd -P)
ROOT=$(cd "$SCRIPT_DIR/.." && pwd -P)
index="$ROOT/catalogs/${catalog}-index-v${version}"
# shellcheck source=manifest-size-mount.sh
. "$SCRIPT_DIR/manifest-size-mount.sh"

if [ "$self_test" = 1 ]; then
	python3 "$SCRIPT_DIR/manifest_size.py" self-test
	exit $?
fi

if [ ${#ops[@]} -eq 0 ]; then
	echo "Name at least one operator." >&2
	usage >&2
	exit 1
fi
if [ -n "$blobs" ] && [ ! -f "$blobs" ]; then
	echo "Blob index not found: $blobs" >&2
	exit 1
fi
if [ -n "$sizes" ] && [ ! -f "$sizes" ]; then
	echo "sizes.txt not found: $sizes" >&2
	exit 1
fi
if [ -n "$logs" ] && [ ! -d "$logs" ]; then
	echo "Log directory not found: $logs" >&2
	exit 1
fi
if [ -z "$logs" ] && [ ! -f "$index" ]; then
	echo "Catalog index not found: $index" >&2
	exit 1
fi
if [ -n "$configs" ] && [ ! -d "$configs" ]; then
	echo "Configs directory not found: $configs" >&2
	exit 1
fi
# shellcheck source=size-arch.sh
. "$SCRIPT_DIR/size-arch.sh"
_raw=$arch
arch=$(size_resolve_arch "$_raw") || {
	echo "--arch ${_raw:-$(uname -m)} is not amd64, arm64, ppc64le, or s390x." >&2
	exit 1
}
case "$arch" in
	""|*[!a-z0-9]*) echo "--arch must be an architecture name" >&2; exit 1 ;;
esac
case "$parallel" in
	""|*[!0-9]*) echo "--parallel must be a positive number" >&2; exit 1 ;;
esac
if [ "$parallel" -lt 1 ]; then
	echo "--parallel must be a positive number" >&2
	exit 1
fi

name=
configs_tmp=
cleanup() {
	if [ -n "$name" ]; then
		podman rm -f "$name" >/dev/null 2>&1 || true
	fi
	if [ -n "$configs_tmp" ]; then
		rm -rf "$configs_tmp"
	fi
}
trap cleanup EXIT

if [ -z "$logs" ] && [ -z "$configs" ]; then
	manifest_size_materialize_configs || exit 1
fi

ops_list=$(mktemp)
for op in "${ops[@]}"; do
	printf '%s\n' "$op" >> "$ops_list"
done

export MAN_CATALOG="$catalog"
export MAN_VERSION="$version"
export MAN_CONFIGS="$configs"
export MAN_BLOBS="$blobs"
export MAN_SIZES="$sizes"
export MAN_LOGS="$logs"
export MAN_INDEX="$index"
export MAN_ARCH="$arch"
export MAN_PARALLEL="$parallel"
export MAN_AUTH="$auth"
export MAN_OPS_FILE="$ops_list"

python3 "$SCRIPT_DIR/manifest_size.py" compare
rc=$?
rm -f "$ops_list"
exit $rc
