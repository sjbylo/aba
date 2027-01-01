#!/bin/bash
# A Docker registry install must not write the password file until htpasswd
# exists. ISO generation must not start until nmstatectl exists.

cd "$(dirname "$0")/../.." || exit 1
ROOT=$PWD
export ABA_ROOT=$ROOT

pass=0
fail=0
_pass() { pass=$(( pass + 1 )); printf '  \033[32mPASS\033[0m  %s\n' "$*"; }
_fail() { fail=$(( fail + 1 )); printf '  \033[31mFAIL\033[0m  %s\n' "$*"; }

WORK=$(mktemp -d "${TMPDIR:-/tmp}/aba-ensure-htpasswd.XXXXXX")
trap 'rm -rf "$WORK"' EXIT

# shellcheck source=scripts/reg-common.sh
source "$ROOT/scripts/reg-common.sh"
# shellcheck source=scripts/generate-image.sh
source "$ROOT/scripts/generate-image.sh"

# The real installers must not run. A missing command aborts inside a subshell.
install_rpms() { printf '%s\n' "$*" >> "$WORK/installed"; return 1; }
aba_abort() { printf 'ABORT:%s\n' "$*"; exit 7; }

mkdir -p "$WORK/bin" "$WORK/empty"
printf '#!/bin/bash\nexit 0\n' > "$WORK/bin/htpasswd"
printf '#!/bin/bash\nexit 0\n' > "$WORK/bin/nmstatectl"
chmod +x "$WORK/bin/htpasswd" "$WORK/bin/nmstatectl"

: > "$WORK/installed"
out=$(
	PATH="$WORK/bin"
	hash -r
	ensure_htpasswd "to install the Docker registry"
	echo OK
)
if [ "$out" = "OK" ] && [ ! -s "$WORK/installed" ]; then
	_pass "htpasswd already on PATH skips the package install"
else
	_fail "htpasswd already on PATH skips the package install"
	printf '%s\n' "$out"
fi

: > "$WORK/installed"
out=$(
	PATH="$WORK/empty"
	hash -r
	ensure_htpasswd "to install the Docker registry"
	echo OK
) && rc=0 || rc=$?
if [ "$rc" -eq 7 ] && printf '%s\n' "$out" | grep -q 'httpd-tools' && grep -qx 'httpd-tools' "$WORK/installed"; then
	_pass "missing htpasswd tries httpd-tools, then stops"
else
	_fail "missing htpasswd tries httpd-tools, then stops (rc=$rc)"
	printf '%s\n' "$out"
fi

# A successful package install puts the command on PATH. Do not abort after that.
install_rpms() {
	# PATH in this call is only the empty bin dir, so use the real chmod.
	printf '#!/bin/bash\nexit 0\n' > "$WORK/late/htpasswd"
	/usr/bin/chmod +x "$WORK/late/htpasswd"
	return 0
}
mkdir -p "$WORK/late"
out=$(
	PATH="$WORK/late"
	hash -r
	ensure_htpasswd "to install the Docker registry"
	echo OK
) && rc=0 || rc=$?
if [ "$rc" -eq 0 ] && [ "$out" = "OK" ]; then
	_pass "htpasswd found after the package install continues"
else
	_fail "htpasswd found after the package install continues (rc=$rc)"
	printf '%s\n' "$out"
fi

install_rpms() { printf '%s\n' "$*" >> "$WORK/installed"; return 1; }

: > "$WORK/installed"
out=$(
	PATH="$WORK/bin"
	hash -r
	ensure_nmstate_for_iso
	echo OK
)
if [ "$out" = "OK" ] && [ ! -s "$WORK/installed" ]; then
	_pass "nmstatectl already on PATH skips the package install"
else
	_fail "nmstatectl already on PATH skips the package install"
	printf '%s\n' "$out"
fi

: > "$WORK/installed"
out=$(
	PATH="$WORK/empty"
	hash -r
	ensure_nmstate_for_iso
	echo OK
) && rc=0 || rc=$?
if [ "$rc" -eq 7 ] && printf '%s\n' "$out" | grep -q 'nmstate' && grep -qx 'nmstate' "$WORK/installed"; then
	_pass "missing nmstatectl tries nmstate, then stops"
else
	_fail "missing nmstatectl tries nmstate, then stops (rc=$rc)"
	printf '%s\n' "$out"
fi

# The live password file is not the redirect target. The check runs first.
docker=$ROOT/scripts/reg-install-docker.sh
check_line=$(grep -n 'ensure_htpasswd' "$docker" | head -1 | cut -d: -f1)
write_line=$(grep -n 'htpasswd.tmp' "$docker" | head -1 | cut -d: -f1)
if [ -n "$check_line" ] && [ -n "$write_line" ] && [ "$check_line" -lt "$write_line" ] \
	&& ! grep -q '> "\$REGISTRY_AUTH_DIR/htpasswd"' "$docker"; then
	_pass "local Docker install checks htpasswd before writing the password file"
else
	_fail "local Docker install checks htpasswd before writing the password file"
fi

remote=$ROOT/scripts/reg-install-docker-remote.sh
check_line=$(grep -n 'command -v htpasswd' "$remote" | head -1 | cut -d: -f1)
write_line=$(grep -n 'htpasswd.tmp' "$remote" | head -1 | cut -d: -f1)
if [ -n "$check_line" ] && [ -n "$write_line" ] && [ "$check_line" -lt "$write_line" ] \
	&& ! grep -q "> '\$REGISTRY_AUTH_DIR/htpasswd'" "$remote"; then
	_pass "remote Docker install checks htpasswd before writing the password file"
else
	_fail "remote Docker install checks htpasswd before writing the password file"
fi

if grep -q 'libnmstate' "$ROOT/templates/rpms-internal.txt" \
	&& grep -q 'nmstatectl' "$ROOT/templates/rpms-internal.txt"; then
	_pass "internal RPM note names nmstatectl and libnmstate"
else
	_fail "internal RPM note names nmstatectl and libnmstate"
fi

# Sourcing generate-image must not build an ISO.
if [ -f "$ROOT/agent.x86_64.iso" ] || [ -f "$ROOT/agent.aarch64.iso" ]; then
	_fail "sourcing generate-image built an ISO"
else
	_pass "sourcing generate-image does not build an ISO"
fi

echo
printf 'PASS: %d  FAIL: %d\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
