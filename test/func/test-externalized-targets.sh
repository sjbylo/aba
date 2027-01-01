#!/bin/bash
# Test: Verify Phase 1 externalized targets dispatch correctly
# Validates guard checks, dispatch routing, script existence, and HV readiness.
# No running cluster or network access required.

cd "$(dirname "$0")/../.."

GREEN='\033[0;32m'
RED='\033[0;31m'
NC='\033[0m'

pass=0
fail=0

test_pass() { echo -e "${GREEN}✓ PASS${NC}: $1"; ((pass++)); }
test_fail() { echo -e "${RED}✗ FAIL${NC}: $1"; ((fail++)); FAILURES=1; }

echo
echo "=== Testing: Phase 1 Externalized Targets ==="
echo

# All externalized targets (must match the guard in aba.sh)
ALL_TARGETS="info login shell terminal term getco unstick day2 day2-ntp day2-osus day2-virt upgrade upgrade-mon shutdown startup rescue create ls kill poweroff delete refresh upload write-usb deploy-primed deploy"

# ─────────────────────────────────────────────────────────────────────────────
# Group 1: Cluster directory guard (static + runtime)
# ─────────────────────────────────────────────────────────────────────────────
echo "--- Group 1: Cluster directory guard ---"

# 1a. Static: Verify all 19 targets appear in the guard case block.
# The guard has the target list on a line preceding the cluster.conf check.
guard_block=$(awk '/case \$cur_target in/{found=1} found && /cluster\.conf/{print prev; print; found=0} {prev=$0}' scripts/aba.sh)
missing_guard=""
for t in $ALL_TARGETS; do
	if ! echo "$guard_block" | grep -qw "$t"; then
		missing_guard="$missing_guard $t"
	fi
done
if [ -z "$missing_guard" ]; then
	test_pass "Guard case covers all 26 targets"
else
	test_fail "Guard case missing targets:$missing_guard"
fi

# 1b. Static: Verify all 19 targets appear in the dispatch bypass list.
# The bypass comment is on the line after the target list.
bypass_block=$(grep -B1 'bypassing Make' scripts/aba.sh)
missing_bypass=""
for t in $ALL_TARGETS; do
	if ! echo "$bypass_block" | grep -qw "$t"; then
		missing_bypass="$missing_bypass $t"
	fi
done
if [ -z "$missing_bypass" ]; then
	test_pass "Dispatch bypass covers all 26 targets"
else
	test_fail "Dispatch bypass missing targets:$missing_bypass"
fi

# 1c. Runtime: Test representative targets from repo root (no cluster.conf here).
for target in info day2 create ls; do
	out=$(aba "$target" 2>&1 || true)
	if echo "$out" | grep -q "Not in a cluster directory"; then
		test_pass "Guard rejects 'aba $target' from repo root"
	else
		test_fail "Guard did NOT reject 'aba $target' from repo root. Output: $(echo "$out" | tail -3)"
	fi
done

# ─────────────────────────────────────────────────────────────────────────────
# Group 2: Safe dispatch from cluster dir
# ─────────────────────────────────────────────────────────────────────────────
echo "--- Group 2: Dispatch from cluster dir (sno/) ---"

# sno/ is a local cluster and is not in git. A clean checkout gets the
# files this test reads, and only those, and they are removed at the end.
_SNO_MADE=0
if [ ! -d sno ]; then
	_SNO_MADE=1
	mkdir -p sno/iso-agent-based/auth
	cat > sno/cluster.conf <<'EOF'
cluster_name=sno
base_domain=example.com
platform=vmw
EOF
	printf '%s\n' 'apiVersion: v1alpha1' 'kind: AgentConfig' 'metadata:' '  name: sno' > sno/agent-config.yaml
	ln -sfn ../templates/Makefile.cluster sno/Makefile
	cat > sno/iso-agent-based/auth/kubeconfig <<'EOF'
apiVersion: v1
kind: Config
current-context: admin
contexts:
- name: admin
  context: {cluster: c, user: admin}
clusters:
- name: c
  cluster: {server: https://127.0.0.1:6443}
users:
- name: admin
  user: {token: unused}
EOF
	trap '[ "${_SNO_MADE:-0}" = 1 ] && rm -rf sno' EXIT
fi

# 2a. 'aba shell' outputs the KUBECONFIG export
out=$(aba --dir sno shell 2>&1 || true)
# The path aba shell prints is the working file in the cluster directory.
# The stored install kubeconfig stays out of that export.
if echo "$out" | grep -q "export KUBECONFIG=.*iso-agent-based/kubeconfig" \
	&& ! echo "$out" | grep -q "iso-agent-based/auth/kubeconfig"; then
	test_pass "'aba --dir sno shell' outputs KUBECONFIG path"
else
	test_fail "'aba --dir sno shell' unexpected output: $(echo "$out" | tail -3)"
fi

# 2b. 'aba info' from sno/ should NOT say "Not in a cluster directory"
out=$(aba --dir sno info 2>&1 || true)
if echo "$out" | grep -q "Not in a cluster directory"; then
	test_fail "'aba --dir sno info' wrongly rejected as not in cluster dir"
else
	test_pass "'aba --dir sno info' dispatched correctly (no guard rejection)"
fi

# 2c. 'aba ls' from sno/ should reach vmw-ls.sh (may fail at govc, but should
#     NOT fail with guard or dispatch errors)
out=$(aba --dir sno ls 2>&1 || true)
if echo "$out" | grep -q "Not in a cluster directory"; then
	test_fail "'aba --dir sno ls' wrongly rejected as not in cluster dir"
elif echo "$out" | grep -q "vmware.conf not found"; then
	# Past the cluster-dir guard. A checkout without a lab vmware.conf stops here.
	test_pass "'aba --dir sno ls' reached the VMware config check"
else
	# Reaching vmw-ls.sh is success — runtime errors (agent-config.yaml missing,
	# govc unreachable, etc.) are expected without a live cluster/vCenter.
	test_pass "'aba --dir sno ls' dispatched to vmw-ls.sh (no guard/dispatch errors)"
fi

# ─────────────────────────────────────────────────────────────────────────────
# Group 3: Script existence
# ─────────────────────────────────────────────────────────────────────────────
echo "--- Group 3: Script existence ---"

REQUIRED_SCRIPTS="
scripts/cluster-info.sh
scripts/show-cluster-login.sh
scripts/day2.sh
scripts/day2-config-ntp.sh
scripts/day2-config-osus.sh
scripts/cluster-graceful-shutdown.sh
scripts/cluster-startup.sh
scripts/cluster-rescue.sh
scripts/vmw-exists.sh
scripts/vmw-create.sh
scripts/vmw-ls.sh
scripts/vmw-start.sh
scripts/vmw-stop.sh
scripts/vmw-kill.sh
scripts/vmw-delete.sh
scripts/vmw-refresh.sh
scripts/vmw-upload.sh
"

for script in $REQUIRED_SCRIPTS; do
	if [ -f "$script" ] && [ -x "$script" ]; then
		test_pass "Exists and executable: $script"
	elif [ -f "$script" ]; then
		test_fail "Exists but NOT executable: $script"
	else
		test_fail "MISSING: $script"
	fi
done

# ─────────────────────────────────────────────────────────────────────────────
# Group 4: _ensure_hv_ready validation
# ─────────────────────────────────────────────────────────────────────────────
echo "--- Group 4: _ensure_hv_ready validation ---"

# 4a. From sno/ (platform=vmw, vmware.conf present): no platform error
out=$(aba --dir sno ls 2>&1 || true)
if echo "$out" | grep -q "Unknown platform"; then
	test_fail "_ensure_hv_ready rejects platform=vmw in sno/"
else
	test_pass "_ensure_hv_ready accepts platform=vmw in sno/"
fi

# 4b. Nested temp cluster: repo/tmp.extXXX/cluster so
#   - ../../Makefile → ABA_ROOT (top-level)
#   - ../vmware.conf does NOT resolve to the repo file (would auto-ln and skip the error)
#   - Makefile.cluster only (top-level Makefile in the cluster dir breaks ABA_ROOT)
# platform comes from ABA_ROOT/aba.conf — briefly force vmw for this check.
_EXT_BASE=$(mktemp -d "$PWD/tmp.extXXXXXX")
TMPDIR_TEST="$_EXT_BASE/cluster"
mkdir -p "$TMPDIR_TEST"
_ABA_CONF_BAK=
_VMW_BAK=
cleanup() {
	[ -n "$_ABA_CONF_BAK" ] && [ -f "$_ABA_CONF_BAK" ] && mv -f "$_ABA_CONF_BAK" aba.conf
	[ -n "$_VMW_BAK" ] && [ -e "$_VMW_BAK" ] && mv -f "$_VMW_BAK" vmware.conf
	rm -rf "$_EXT_BASE"
	[ "${_SNO_MADE:-0}" = 1 ] && rm -rf sno
}
trap cleanup EXIT

cp sno/cluster.conf "$TMPDIR_TEST/"
cp sno/agent-config.yaml "$TMPDIR_TEST/"
# Cluster aba.conf → repo (unused for platform; normalize reads ABA_ROOT)
ln -sf "$(pwd)/aba.conf" "$TMPDIR_TEST/aba.conf"
ln -sfn "$(pwd)/scripts" "$TMPDIR_TEST/scripts"
ln -sf "$(pwd)/templates" "$TMPDIR_TEST/templates"
ln -sfn "$(pwd)/cli" "$TMPDIR_TEST/cli"
ln -sf "$(pwd)/templates/Makefile.cluster" "$TMPDIR_TEST/Makefile"
# Intentionally no vmware.conf anywhere under _EXT_BASE

_ABA_CONF_BAK=$(mktemp "$PWD/tmp.abaconfXXXXXX")
cp -a aba.conf "$_ABA_CONF_BAK"
sed -i 's/^platform=.*/platform=vmw/' aba.conf

# aba ls resolves vmware.conf from the repo. Hide it so the missing-file
# check is the one under test. The cluster dir has no copy of its own.
_VMW_BAK=
if [ -e vmware.conf ] || [ -L vmware.conf ]; then
	_VMW_BAK=$(mktemp "$PWD/tmp.vmwXXXXXX")
	mv vmware.conf "$_VMW_BAK"
fi

out=$(aba --dir "$TMPDIR_TEST" ls 2>&1 || true)

if [ -n "$_VMW_BAK" ]; then
	mv -f "$_VMW_BAK" vmware.conf
	_VMW_BAK=
fi
mv -f "$_ABA_CONF_BAK" aba.conf
_ABA_CONF_BAK=

if echo "$out" | grep -q "vmware.conf not found"; then
	test_pass "_ensure_hv_ready rejects missing vmware.conf"
else
	test_fail "_ensure_hv_ready did NOT reject missing vmware.conf. Output: $(echo "$out" | tail -5)"
fi

# ─────────────────────────────────────────────────────────────────────────────
# Summary
# ─────────────────────────────────────────────────────────────────────────────
echo
echo "=== Results: $pass passed, $fail failed ==="

if [ "$FAILURES" ]; then
	echo -e "${RED}SOME TESTS FAILED${NC}"
	exit 1
fi

echo -e "${GREEN}=== All Tests Passed ===${NC}"
echo
