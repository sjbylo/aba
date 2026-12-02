#!/bin/bash
# A cached mirror-registry tarball from "latest" (3.0.0) is removed only when
# reg_vendor=quay. omr and docker files stay, including a sibling omr image.

set -u
cd "$(dirname "$0")/../.." || exit 1
ROOT=$(pwd)

pass=0
fail=0
_ok() { pass=$((pass + 1)); printf '  PASS  %s\n' "$*"; }
_fail() { fail=$((fail + 1)); printf '  FAIL  %s\n' "$*"; }

script=scripts/quay-tarball-pin.sh
if grep -qx 'mirror_registry_url = https://mirror.openshift.com/pub/cgw/mirror-registry/2.0.13' templates/Makefile.mirror; then
	_ok "Makefile pins Quay mirror-registry to 2.0.13"
else
	_fail "Makefile does not pin Quay mirror-registry to 2.0.13"
fi

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cd "$tmp"

_sums_for() {
	# $1 hash, written as a file:// checksum list
	printf '%s  mirror-registry-amd64.tar.gz\n' "$1" > sums
}

_run() {
	out=$("$ROOT/scripts/quay-tarball-pin.sh" mirror-registry-amd64.tar.gz "file://${tmp}/sums" 2>/dev/null || true)
}

# Wrong vendor: the 3.0-shaped file and the omr image both stay.
echo 'reg_vendor=omr' > mirror.conf
echo 'not-2.0.9' > mirror-registry-amd64.tar.gz
echo 'omr-bytes' > omr-image.tgz
_sums_for 0000000000000000000000000000000000000000000000000000000000000000
_run
if [ -f mirror-registry-amd64.tar.gz ] && [ -f omr-image.tgz ] && [ -z "$out" ]; then
	_ok "omr vendor keeps the cached tarball and omr-image.tgz"
else
	_fail "omr vendor changed a file (out=${out:-empty})"
fi

echo 'reg_vendor=docker' > mirror.conf
_run
if [ -f mirror-registry-amd64.tar.gz ] && [ -f omr-image.tgz ]; then
	_ok "docker vendor keeps the cached tarball"
else
	_fail "docker vendor removed a file"
fi

# Quay + checksum mismatch: tarball and extracted installer files go, omr image stays.
echo 'reg_vendor=quay' > mirror.conf
echo 'extracted-3.0' > mirror-registry
echo 'ee' > execution-environment.tar
_run
if [ ! -f mirror-registry-amd64.tar.gz ] && [ ! -f mirror-registry ] && [ ! -f execution-environment.tar ] \
	&& [ -f omr-image.tgz ] && [ "$out" = replaced ]; then
	_ok "quay vendor replaces a tarball that is not the pin"
else
	_fail "quay mismatch did not replace only the quay files (out=${out:-empty})"
fi

# Quay + matching checksum: file stays.
echo 'hello-2.0.9' > mirror-registry-amd64.tar.gz
hash=$(sha256sum mirror-registry-amd64.tar.gz | awk '{print $1}')
_sums_for "$hash"
_run
if [ -f mirror-registry-amd64.tar.gz ] && [ -z "$out" ]; then
	_ok "quay vendor keeps a tarball that matches the pin"
else
	_fail "quay match removed the tarball (out=${out:-empty})"
fi

# Pinned archive outside the work directory must stay. sha256sum --check
# looks up the basename in the directory it is run from.
mkdir -p "$tmp/repo/mirror/quay" "$tmp/work"
echo 'reg_vendor=quay' > "$tmp/work/mirror.conf"
echo 'pinned' > "$tmp/repo/mirror/quay/mirror-registry-amd64.tar.gz"
hash=$(sha256sum "$tmp/repo/mirror/quay/mirror-registry-amd64.tar.gz" | awk '{print $1}')
printf '%s  mirror-registry-amd64.tar.gz\n' "$hash" > "$tmp/sums-outside"
out=$(cd "$tmp/work" && "$ROOT/scripts/quay-tarball-pin.sh" "$tmp/repo/mirror/quay/mirror-registry-amd64.tar.gz" "file://${tmp}/sums-outside" 2>/dev/null || true)
if [ -f "$tmp/repo/mirror/quay/mirror-registry-amd64.tar.gz" ] && [ -z "$out" ]; then
	_ok "quay vendor keeps a pinned archive that is not in the work directory"
else
	_fail "pinned archive outside the work directory was replaced (out=${out:-empty})"
fi

# No mirror.conf: do not guess.
rm -f mirror.conf
echo 'still-here' > mirror-registry-amd64.tar.gz
_sums_for 0000000000000000000000000000000000000000000000000000000000000000
_run
if [ -f mirror-registry-amd64.tar.gz ] && [ -z "$out" ]; then
	_ok "missing reg_vendor leaves the tarball"
else
	_fail "missing reg_vendor removed the tarball"
fi

# auto without the env var keeps the tarball and the omr image.
echo 'reg_vendor=auto' > mirror.conf
echo 'old-auto' > mirror-registry-amd64.tar.gz
echo 'omr-bytes' > omr-image.tgz
_sums_for 0000000000000000000000000000000000000000000000000000000000000000
_run
if [ -f mirror-registry-amd64.tar.gz ] && [ -f omr-image.tgz ] && [ -z "$out" ]; then
	_ok "auto vendor keeps the cached tarball"
else
	_fail "auto vendor changed a file (out=${out:-empty})"
fi

# Upgrade asks the pin to run even when mirror.conf does not say quay.
echo 'reg_vendor=auto' > mirror.conf
echo 'old-auto' > mirror-registry-amd64.tar.gz
echo 'omr-bytes' > omr-image.tgz
_sums_for 0000000000000000000000000000000000000000000000000000000000000000
out=$(QUAY_PIN_ANY_VENDOR=1 "$ROOT/scripts/quay-tarball-pin.sh" mirror-registry-amd64.tar.gz "file://${tmp}/sums" 2>/dev/null || true)
if [ ! -f mirror-registry-amd64.tar.gz ] && [ -f omr-image.tgz ] && [ "$out" = replaced ]; then
	_ok "QUAY_PIN_ANY_VENDOR replaces a non-quay vendor tarball and keeps omr-image.tgz"
else
	_fail "QUAY_PIN_ANY_VENDOR did not replace only the quay tarball (out=${out:-empty})"
fi

# A checksum download failure leaves the tarball.
echo 'reg_vendor=quay' > mirror.conf
echo 'keep-me' > mirror-registry-amd64.tar.gz
out=$("$ROOT/scripts/quay-tarball-pin.sh" mirror-registry-amd64.tar.gz "file://${tmp}/no-such-sums" 2>/dev/null || true)
if [ -f mirror-registry-amd64.tar.gz ] && [ -z "$out" ]; then
	_ok "a checksum download failure leaves the tarball"
else
	_fail "checksum failure removed the tarball (out=${out:-empty})"
fi

echo "Results: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
