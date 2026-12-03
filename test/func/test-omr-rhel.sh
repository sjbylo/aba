#!/bin/bash
# OMR 3 runs only on RHEL 9 and RHEL 10.
# save and aba bundle still download every registry installer. The host
# that builds the bundle is not the host that will run it.

set -u
cd "$(dirname "$0")/../.." || exit 1
export ABA_ROOT=$PWD

pass=0
fail=0
_ok() { pass=$(( pass + 1 )); printf '  PASS  %s\n' "$*"; }
_fail() { fail=$(( fail + 1 )); printf '  FAIL  %s\n' "$*"; }

# shellcheck source=scripts/reg-common.sh
source scripts/reg-common.sh

if reg_omr_os_supported rhel 9 && reg_omr_os_supported rhel 9.6 && reg_omr_os_supported rhel 10 && reg_omr_os_supported rhel 10.0; then
	_ok "RHEL 9 and RHEL 10 are supported"
else
	_fail "RHEL 9 or RHEL 10 was rejected"
fi

if ! reg_omr_os_supported rhel 8.10 \
	&& ! reg_omr_os_supported rhel 8 \
	&& ! reg_omr_os_supported rhel 7.9 \
	&& ! reg_omr_os_supported fedora 40 \
	&& ! reg_omr_os_supported centos 9 \
	&& ! reg_omr_os_supported "" ""; then
	_ok "anything other than RHEL 9 or 10 is refused"
else
	_fail "an unsupported OS was accepted"
fi

err=$(reg_omr_require_os dis1.example.com rhel 8.10 2>&1) && rc=0 || rc=$?
if [ "$rc" -ne 0 ] && printf '%s\n' "$err" | grep -F -q 'OMR 3 runs only on RHEL 9 or RHEL 10.' \
	&& printf '%s\n' "$err" | grep -F -q 'dis1.example.com is RHEL 8.10.'; then
	_ok "refusal names the host and exits non-zero"
else
	_fail "refusal rc=$rc err=[${err:-empty}]"
fi

if reg_omr_require_os con2.example.com rhel 9.4; then
	_ok "a supported host is not refused"
else
	_fail "RHEL 9.4 was refused"
fi

if grep -q 'reg_omr_require_local' scripts/reg-install-omr.sh \
	&& grep -q 'reg_omr_require_remote' scripts/reg-common.sh; then
	_ok "local and remote install both check the target host"
else
	_fail "an install path does not check the target host"
fi

# The download targets must not grow an OS check. DISCO's RHEL is unknown.
save=$(awk '/^save:/{p=1; next} p && /^[^#[:space:]]/ {exit} p' templates/Makefile.mirror)
if printf '%s\n' "$save" | grep -q 'download-quay-tarball' \
	&& printf '%s\n' "$save" | grep -q 'download-docker-image' \
	&& printf '%s\n' "$save" | grep -q 'download-omr-image' \
	&& ! printf '%s\n' "$save" | grep -q 'reg_omr_require'; then
	_ok "save downloads quay, docker, and omr with no OS gate"
else
	_fail "save no longer downloads every installer unconditionally"
fi

if grep -q 'make -s -C mirror save' scripts/make-bundle.sh \
	&& ! grep -q 'reg_omr_require' scripts/make-bundle.sh templates/Makefile.mirror; then
	_ok "aba bundle goes through save and does not ask which RHEL will run the installer"
else
	_fail "bundle creation is tied to this host's RHEL"
fi

echo "Results: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
