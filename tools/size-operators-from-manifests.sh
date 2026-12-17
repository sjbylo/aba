#!/bin/bash
# Size operators from registry manifests. Blob bodies are not downloaded.
#
# This is the replacement for tools/measure-operator-mirror-sizes.sh when
# the number you need is the registry blob total. Each operator's channel
# head is read from the catalog index. Every image manifest is fetched,
# and every architecture in a manifest list is included, because oc-mirror
# stores each member. A blob shared by two images counts once.
#
# The total matches the unique blobs inside an oc-mirror archive, apart
# from signature blobs and the catalog rebuild (about 0.1% on the measured
# sample). It is not the tar file size. The tar also stores a copy of the
# catalog files. The catalog index itself is one shared image, not part of
# these per-operator totals. Up to --parallel manifest fetches run at
# once (default 8). Each fetch is a read. The manifest JSON is kept
# under ~/.abatest/manifests, one file per digest, and a later run
# reads that file instead of asking the registry again. Those files
# do not expire.
#
#   tools/size-operators-from-manifests.sh
#   tools/size-operators-from-manifests.sh --self-test
#   tools/size-operators-from-manifests.sh cincinnati-operator
#   tools/size-operators-from-manifests.sh --measured blobs.tsv lightspeed-operator

set -u

catalog=redhat-operator
version=4.22
configs=
measured=
out=
auth=$HOME/.docker/config.json
arch=
parallel=8
self_test=
ops=()

usage() {
	cat <<'EOF'
Usage: size-operators-from-manifests.sh [options] [operator ...]

  Size each operator from image and blob manifests. Nothing but the
  manifests is downloaded.

  With no operator names, every operator in the catalog index is sized.
  The redhat-operators catalog is the default (index prefix
  redhat-operator). The size files use this machine's architecture
  unless --arch is set. x86_64 means amd64. Results are written under
  ./operator-sizes/.
  Fetched manifests are stored in ~/.abatest/manifests, one file
  per digest, and reused on a later run. The files do not expire.

Options:
  --catalog NAME   Catalog index prefix (default: redhat-operator).
                   redhat-operators is that same catalog.
  --version VER    OpenShift minor version (default: 4.22)
  --configs DIR    Extracted catalog configs (DIR/<operator>/...).
                   Without this, the image
                   registry.redhat.io/redhat/<catalog>-index:v<version>
                   is used. It is pulled when it is not already local.
  --out DIR        Write operators.tsv, images.tsv, and blobs.tsv
                   (default: ./operator-sizes/<catalog>-v<version>).
  --measured FILE  Compare against a blobs.tsv already built from
                   mirror archives. Use this only to check the manifest
                   total against a download you already have.
                   Omit it to size without that check.
  --arch ARCH      Also sum this one architecture.
                   x86_64 means amd64 (default: this machine).
  --parallel N     Manifest fetches at once (default: 8).
  --authfile FILE  Registry auth (default: ~/.docker/config.json)
  --ops, -O        Operator names. With none, the whole catalog index.
  --self-test      Check the size math on built-in sample manifests.
                   No registry, no catalog image, no output files.
  -h, --help       Show this help
EOF
}

while [ $# -gt 0 ]; do
	case "$1" in
		--catalog) catalog=$2; shift 2 ;;
		--version) version=$2; shift 2 ;;
		--configs) configs=$2; shift 2 ;;
		--out) out=$2; shift 2 ;;
		--measured) measured=$2; shift 2 ;;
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

# The OperatorHub source is named redhat-operators. The index file and
# the image use the prefix redhat-operator.
case "$catalog" in
	redhat-operators) catalog=redhat-operator ;;
esac
SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd -P)
# shellcheck source=size-arch.sh
. "$SCRIPT_DIR/size-arch.sh"
_raw=$arch
arch=$(size_resolve_arch "$_raw") || {
	echo "--arch ${_raw:-$(uname -m)} is not amd64, arm64, ppc64le, or s390x." >&2
	exit 1
}

ROOT=$(cd "$SCRIPT_DIR/.." && pwd -P)
index="$ROOT/catalogs/${catalog}-index-v${version}"
# shellcheck source=manifest-size-mount.sh
. "$SCRIPT_DIR/manifest-size-mount.sh"

if [ "$self_test" = 1 ]; then
	python3 "$SCRIPT_DIR/manifest_size.py" self-test
	exit $?
fi

if [ ! -f "$index" ]; then
	echo "Catalog index not found: $index" >&2
	exit 1
fi
if [ ${#ops[@]} -eq 0 ]; then
	while read -r op _; do
		case "$op" in
			""|\#*) continue ;;
		esac
		ops+=("$op")
	done < "$index"
fi
if [ ${#ops[@]} -eq 0 ]; then
	echo "No operators in $index" >&2
	exit 1
fi
if [ -n "$measured" ] && [ ! -f "$measured" ]; then
	echo "Measured blob index not found: $measured" >&2
	exit 1
fi
if [ -n "$configs" ] && [ ! -d "$configs" ]; then
	echo "Configs directory not found: $configs" >&2
	exit 1
fi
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
if [ -z "$out" ]; then
	out="./operator-sizes/${catalog}-v${version}"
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

if [ -z "$configs" ]; then
	manifest_size_materialize_configs || exit 1
fi

ops_list=$(mktemp)
for op in "${ops[@]}"; do
	printf '%s\n' "$op" >> "$ops_list"
done

export MAN_CATALOG="$catalog"
export MAN_VERSION="$version"
export MAN_CONFIGS="$configs"
export MAN_BLOBS="$measured"
export MAN_INDEX="$index"
export MAN_ARCH="$arch"
export MAN_PARALLEL="$parallel"
export MAN_AUTH="$auth"
export MAN_OUT="$out"
export MAN_OPS_FILE="$ops_list"
export MAN_LOGS=""

python3 "$SCRIPT_DIR/manifest_size.py" size
rc=$?
rm -f "$ops_list"
exit $rc
