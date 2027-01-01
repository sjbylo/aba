#!/bin/bash
# make save and a failed registry image download.
# An image that the selected registry does not need warns and save continues.
# The Quay tarball, and the OMR image with reg_vendor=omr, stop save.
# The reason for the failure is always on the screen.
# Runs the real save target and run-once.sh. No network, no podman.

set -u
cd "$(dirname "$0")/../.." || exit 1

pass=0
fail=0
_ok() { pass=$(( pass + 1 )); printf '  PASS  %s\n' "$*"; }
_fail() { fail=$(( fail + 1 )); printf '  FAIL  %s\n' "$*"; }

tmp=$(mktemp -d) || exit 1
trap 'rm -rf "$tmp"' EXIT

mkdir -p "$tmp/aba/mirror/data" "$tmp/bin" "$tmp/home"
cp -r scripts "$tmp/aba/"
cp templates/Makefile.mirror "$tmp/aba/mirror/Makefile"
touch "$tmp/aba/aba.conf"

_stub() { printf '#!/bin/bash\n%s\n' "$2" > "$1"; chmod +x "$1"; }
for s in progress-plan install-rpms quay-tarball-pin create-containers-auth; do
	_stub "$tmp/aba/scripts/$s.sh" 'exit 0'
done
_stub "$tmp/aba/scripts/reg-save.sh" 'echo STUB-SAVE-RAN'
_stub "$tmp/bin/sleep" 'exit 0'
_stub "$tmp/bin/podman" '
case "${FAIL:-} $*" in
	"docker pull "*library/registry*|"omr pull "*omr.example*) echo "stub podman error" >&2; exit 125 ;;
	*" save -o "*) touch "$3" ;;
esac'
# Like curl: -s without -S hides the error, and a TLS error has 6 lines.
# The checksum file never downloads.
_stub "$tmp/bin/curl" '
quiet= out= prev=
for a in "$@"; do
	case "$a" in -s|-sL) quiet=1 ;; esac
	[ "$prev" != -o ] || out=$a
	prev=$a
done
if [ "$FAIL" = checksum ] && [[ $out == *.tar.gz ]]; then gzip < /dev/null > "$out"; exit 0; fi
[ -n "$quiet" ] || printf "%s\n" "stub curl error for ${out##*/}" 2 3 4 5 6 >&2
exit 22'

# $1 reg_vendor, $2 failing download (quay, checksum, docker, omr or none), $3 --arch, $4 bundle strict
_save() {
	rm -rf "$tmp/home/.aba" "$tmp"/aba/mirror/{quay,docker,omr}
	echo "reg_vendor=$1" > "$tmp/aba/mirror/mirror.conf"
	if [ "$2" != quay ] && [ "$2" != checksum ]; then
		mkdir -p "$tmp/aba/mirror/quay"
		touch "$tmp/aba/mirror/quay/mirror-registry-amd64.tar.gz"
	fi
	out=$(HOME="$tmp/home" RUN_ONCE_DIR="$tmp/home/.aba/runner" PATH="$tmp/bin:$PATH" \
		ABA_CLI_ARCH='' ABA_BUNDLE_STRICT="${4:-}" ABA_ARCH="${3:-}" OMR_IMAGE=omr.example/image:v3 FAIL="$2" make -s -C "$tmp/aba/mirror" arch=x86_64 \
		-o status-preflight -o data/imageset-config.yaml save 2>&1)
	rc=$?
}
_has() { grep -qF -- "$1" <<< "$out"; }

_save quay omr
if [ "$rc" -eq 0 ] && _has 'stub podman error' && _has 'Warning: OMR registry image' && _has STUB-SAVE-RAN; then
	_ok "vendor quay: failed OMR pull shows its error, warns, and save continues"
else
	_fail "vendor quay: failed OMR pull rc=$rc out=[$out]"
fi

_save omr omr
if [ "$rc" -ne 0 ] && _has 'stub podman error' \
	&& _has 'Error: OMR registry image omr.example/image:v3' && ! _has STUB-SAVE-RAN; then
	_ok "vendor omr: failed OMR pull stops save and names the image"
else
	_fail "vendor omr: failed OMR pull rc=$rc out=[$out]"
fi

_save omr none
if [ "$rc" -eq 0 ] && _has STUB-SAVE-RAN && ! _has 'OMR registry image not available'; then
	_ok "vendor omr: save continues when the image is there"
else
	_fail "vendor omr: good OMR pull rc=$rc out=[$out]"
fi

_save omr omr s390x
if [ "$rc" -eq 0 ] && _has 'stub podman error' && _has 'Warning: OMR registry image' && _has STUB-SAVE-RAN; then
	_ok "vendor omr: another --arch does not need the image of this host"
else
	_fail "vendor omr with --arch s390x rc=$rc out=[$out]"
fi

_save omr omr s390x 1
if [ "$rc" -ne 0 ] && _has 'stub podman error' && _has 'Error: OMR registry image' && ! _has STUB-SAVE-RAN; then
	_ok "bundle: another --arch stops when the OMR image failed"
else
	_fail "bundle with --arch s390x rc=$rc out=[$out]"
fi

_save quay docker '' 1
if [ "$rc" -ne 0 ] && _has 'stub podman error' && _has 'Error: Docker registry image' && ! _has STUB-SAVE-RAN; then
	_ok "bundle: a failed Docker download stops save"
else
	_fail "bundle docker rc=$rc out=[$out]"
fi

_save quay omr '' 1
if [ "$rc" -ne 0 ] && _has 'stub podman error' && _has 'Error: OMR registry image' && ! _has STUB-SAVE-RAN; then
	_ok "bundle: a failed OMR download stops save when the vendor is quay"
else
	_fail "bundle omr with vendor quay rc=$rc out=[$out]"
fi

_save quay docker
if [ "$rc" -eq 0 ] && _has 'stub podman error' && _has 'Warning: Docker registry image' && _has STUB-SAVE-RAN; then
	_ok "failed Docker download shows its error, warns, and save continues"
else
	_fail "failed Docker download rc=$rc out=[$out]"
fi

for plain in '' 1; do
	PLAIN_OUTPUT=$plain _save quay quay
	if [ "$rc" -ne 0 ] && _has 'stub curl error for mirror-registry-amd64.tar.gz' && ! _has STUB-SAVE-RAN; then
		_ok "failed Quay download shows its error and stops save (PLAIN_OUTPUT=$plain)"
	else
		_fail "failed Quay download (PLAIN_OUTPUT=$plain) rc=$rc out=[$out]"
	fi
done

_save quay checksum
if [ "$rc" -ne 0 ] && _has 'stub curl error for mirror-registry-amd64.tar.gz.sha256' \
	&& _has 'INVALID or checksum unavailable' && ! _has STUB-SAVE-RAN; then
	_ok "failed Quay checksum shows its error and stops save"
else
	_fail "failed Quay checksum rc=$rc out=[$out]"
fi

echo "Results: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
