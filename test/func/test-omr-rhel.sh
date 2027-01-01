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
	&& ! printf '%s\n' "$save" | grep -q 'reg_omr_require' \
	&& ! printf '%s\n' "$save" | grep -q 'os-gate'; then
	_ok "save downloads quay, docker, and omr with no OS gate"
else
	_fail "save no longer downloads every installer unconditionally"
fi

inst=$(awk '/^install:/{p=1; next} p && /^[^#[:space:]]/ {exit} p' templates/Makefile.mirror)
gate_at=$(printf '%s\n' "$inst" | awk '/os-gate/{print NR; exit}')
avail_at=$(printf '%s\n' "$inst" | awk '/\.available/{print NR; exit}')
if [ -n "$gate_at" ] && [ -n "$avail_at" ] && [ "$gate_at" -lt "$avail_at" ]; then
	_ok "aba install asks the OS gate before the image and DNS target"
else
	_fail "install recipe gate=$gate_at available=$avail_at"
fi

if grep -q 'make -s -C mirror save' scripts/make-bundle.sh \
	&& ! grep -q 'reg_omr_require' scripts/make-bundle.sh templates/Makefile.mirror; then
	_ok "aba bundle goes through save and does not ask which RHEL will run the installer"
else
	_fail "bundle creation is tied to this host's RHEL"
fi

# On a host that cannot run OMR, aba install must stop before the image
# download and before DNS. A supported host would go on to a real install,
# so this command runs only where the refusal is the expected result.
if ! reg_omr_local_supported; then
	_gate_name="func-omr-gate-$$"
	_gate_home=$(mktemp -d) || exit 1
	_cleanup_gate() {
		rm -rf "$PWD/$_gate_name" "$_gate_home"
	}
	trap _cleanup_gate EXIT
	case $(uname -m) in
		x86_64) _mr_arch=amd64 ;;
		aarch64) _mr_arch=arm64 ;;
		*) _mr_arch=$(uname -m) ;;
	esac
	_img="$PWD/mirror/omr/omr-image-${_mr_arch}.tgz"
	if [ -f "$_img" ]; then
		_img_stamp=$(stat -c '%Y %s' "$_img")
	else
		_img_stamp=absent
	fi
	_hosts_stamp=$(cksum /etc/hosts | awk '{print $1}')
	rm -rf "$PWD/$_gate_name"
	if ! HOME="$_gate_home" "$PWD/aba" -y mirror --name "$_gate_name" >/dev/null 2>&1; then
		_fail "could not create a mirror directory for aba install"
	else
		_rc=0
		_out=$(HOME="$_gate_home" "$PWD/aba" -y -d "$_gate_name" --vendor omr install 2>&1) || _rc=$?
		if [ "$_rc" -ne 0 ] \
			&& printf '%s\n' "$_out" | grep -F -q 'OMR 3 runs only on RHEL 9 or RHEL 10.' \
			&& printf '%s\n' "$_out" | grep -F -q 'install the Quay mirror registry'; then
			_ok "aba install refuses OMR on this host"
		else
			_fail "aba install rc=$_rc out=[${_out:-empty}]"
		fi
		if [ -f "$_img" ]; then
			_img_now=$(stat -c '%Y %s' "$_img")
		else
			_img_now=absent
		fi
		if [ "$_img_now" = "$_img_stamp" ]; then
			_ok "aba install did not download the OMR image"
		else
			_fail "OMR image changed: was $_img_stamp now $_img_now"
		fi
		_hosts_now=$(cksum /etc/hosts | awk '{print $1}')
		if [ "$_hosts_now" = "$_hosts_stamp" ] && [ ! -f "$PWD/$_gate_name/.available" ]; then
			_ok "aba install did not add DNS or mark the registry installed"
		else
			_fail "hosts $_hosts_stamp -> $_hosts_now available=$([ -f "$PWD/$_gate_name/.available" ] && echo yes || echo no)"
		fi
	fi
	_cleanup_gate
	trap - EXIT
fi

echo "Results: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
