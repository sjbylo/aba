# Platform name used in catalogs/sizes filenames.
# Same mapping as ARCH in scripts/include_all.sh.
# An empty argument is this machine. Prints amd64, arm64, ppc64le, or s390x.
size_resolve_arch() {
	local raw=${1-}
	if [ -z "$raw" ]; then
		raw=$(uname -m)
	fi
	case "$raw" in
		x86_64|amd64) printf '%s\n' amd64 ;;
		aarch64|arm64) printf '%s\n' arm64 ;;
		ppc64le|s390x) printf '%s\n' "$raw" ;;
		*) return 1 ;;
	esac
}
