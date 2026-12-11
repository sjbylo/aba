#!/bin/bash
# Refresh on vmw and kvm starts a new install. It records that after the
# VMs power on, and not when create fails.
# Regression: day2 did not record completion because refresh never wrote
# the install-started stamp.

set -eo pipefail

cd "$(dirname "$0")/../.."

pass=0
fail=0
_pass() { pass=$(( pass + 1 )); printf '  PASS  %s\n' "$*"; }
_fail() { fail=$(( fail + 1 )); printf '  FAIL  %s\n' "$*"; }

root=$(mktemp -d)
trap 'rm -rf "$root"' EXIT

# The real refresh script, with stubs for the hypervisor calls it makes.
_setup() {
	local plat=$1
	rm -rf "$root/aba" "$root/cluster"
	mkdir -p "$root/aba/scripts" "$root/cluster"
	cp "$PWD/scripts/${plat}-refresh.sh" "$root/aba/scripts/"
	cat > "$root/aba/scripts/include_all.sh" << 'EOF'
aba_debug() { :; }
aba_abort() { printf '%s\n' "$*" >&2; exit 1; }
aba_progress() { :; }
process_args() { :; }
EOF
	cat > "$root/aba/scripts/${plat}-exists.sh" << 'EOF'
#!/bin/bash
exit 1
EOF
	chmod 755 "$root/aba/scripts/${plat}-exists.sh" "$root/aba/scripts/${plat}-refresh.sh"
}

_run() {
	local plat=$1 create_rc=$2
	_setup "$plat"
	cat > "$root/aba/scripts/${plat}-create.sh" << EOF
#!/bin/bash
printf '%s\n' "\$*" > "$root/cluster/.create-args"
exit $create_rc
EOF
	chmod 755 "$root/aba/scripts/${plat}-create.sh"
	touch "$root/cluster/.install-complete"
	set +e
	( cd "$root/cluster" && ABA_ROOT="$root/aba" "$root/aba/scripts/${plat}-refresh.sh" )
	_rc=$?
	set -e
}

for plat in vmw kvm; do
	_run "$plat" 0
	if [ "$_rc" -eq 0 ] \
		&& [ -f "$root/cluster/.install-started" ] \
		&& [ ! -f "$root/cluster/.install-complete" ] \
		&& grep -q -- '--start' "$root/cluster/.create-args"; then
		_pass "$plat refresh records the install after the VMs start"
	else
		_fail "$plat refresh records the install after the VMs start (rc=$_rc)"
	fi

	_run "$plat" 1
	if [ "$_rc" -ne 0 ] && [ ! -f "$root/cluster/.install-started" ]; then
		_pass "$plat refresh does not record the install when create fails"
	else
		_fail "$plat refresh does not record the install when create fails (rc=$_rc)"
	fi
done

echo
if [ "$fail" -eq 0 ]; then
	echo "PASS  test-refresh-install-started.sh ($pass)"
	exit 0
fi
echo "FAIL  test-refresh-install-started.sh ($fail failed, $pass passed)"
exit 1
