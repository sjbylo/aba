#!/usr/bin/env bash
# =============================================================================
# Suite: Negative / Error Path Tests
# =============================================================================
# Purpose: Verify that invalid inputs, bad state, and error conditions are
#          caught and reported cleanly.  All tests use e2e_run_must_fail.
#          No VMs are created -- suite should complete in under 5 minutes.
#
# What it tests:
#   - aba.conf validation (bad version, channel, domain, dns, ntp, machine_network)
#   - aba clean / mirror clean (state removal)
#   - cluster clean refused while .install-complete (must delete first)
#   - Version mismatch detection
#   - Bundle errors (invalid operator, op-set, permissions)
#   - Registry errors (load without save, sync to unknown host)
#   - Cluster errors (non-existent dir, bad config values)
#
# Prerequisites:
#   - aba must be installed (./install)
#   - aba.conf must exist
# =============================================================================

set -u

_SUITE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$_SUITE_DIR/../lib/framework.sh"
source "$_SUITE_DIR/../lib/config-helpers.sh"
source "$_SUITE_DIR/../lib/suite-helpers.sh"

CON_HOST="con${POOL_NUM}.${VM_BASE_DOMAIN}"
DIS_HOST="dis${POOL_NUM}.${VM_BASE_DOMAIN}"
INTERNAL_BASTION="$(pool_internal_bastion)"

# --- Suite ------------------------------------------------------------------

e2e_setup

plan_tests \
	"Setup: install and configure" \
	"aba.conf validation" \
	"Clean commands" \
	"Version mismatch" \
	"Bundle errors" \
	"Registry errors" \
	"Docker registry install and recovery" \
	"Cluster config errors" \
	"Register negative paths"

suite_begin "negative-paths"

# ============================================================================
# 1. Setup: install and configure
# ============================================================================
test_begin "Setup: install and configure"

e2e_install_aba

e2e_run "Remove oc-mirror caches" \
	"sudo find /root/ /home/ -maxdepth 3 -type d -name .oc-mirror -prune -exec rm -rf {} +; sudo find /root /home -path '*/aba/*' -type d -name .oc-mirror -prune -exec rm -rf {} +"

e2e_run "Verify / available space > ${E2E_MIN_DISK_GB}GB after reset" \
	"avail_gb=\$(df / --output=avail -BG | tail -1 | tr -d ' G'); echo \"[setup] / available: \${avail_gb}GB\"; [ \$avail_gb -gt ${E2E_MIN_DISK_GB} ]"

e2e_run "Install aba" "./install"
e2e_run "Configure aba.conf" \
	"aba --noask --platform vmw --channel $TEST_CHANNEL --version $OCP_VERSION --base-domain $(pool_domain)"
e2e_run "Verify aba.conf: ask=false" "grep ^ask=false aba.conf"
e2e_run "Verify aba.conf: platform=vmw" "grep ^platform=vmw aba.conf"
e2e_run "Verify aba.conf: channel" "grep ^ocp_channel=$TEST_CHANNEL aba.conf"
e2e_run "Verify aba.conf: version format" "grep -E '^ocp_version=[0-9]+(\.[0-9]+){2}' aba.conf"
e2e_run "Backup good aba.conf" "cp aba.conf aba.conf.good"
e2e_run "Ensure mirror dir initialised" "make -sC mirror init"

test_end 0

# ============================================================================
# 2. aba.conf validation
# ============================================================================
test_begin "aba.conf validation"

_ABA_VERIFY="cd mirror && bash -c 'source ~/aba/scripts/include_all.sh && source <(normalize-aba-conf) && verify-aba-conf'"

e2e_run "Set bad ocp_version" "sed -i 's/^ocp_version=.*/ocp_version=NOTAVERSION/' aba.conf"
e2e_run_must_fail "Bad ocp_version rejected" "$_ABA_VERIFY"
e2e_run "Restore aba.conf" "cp aba.conf.good aba.conf"

e2e_run "Set bad ocp_channel" "sed -i 's/^ocp_channel=.*/ocp_channel=boguschannel/' aba.conf"
e2e_run_must_fail "Bad ocp_channel rejected" "$_ABA_VERIFY"
e2e_run "Restore aba.conf" "cp aba.conf.good aba.conf"

e2e_run "Set bad domain" "sed -i 's/^domain=.*/domain=!!!invalid!!!/' aba.conf"
e2e_run_must_fail "Bad domain rejected" "$_ABA_VERIFY"
e2e_run "Restore aba.conf" "cp aba.conf.good aba.conf"

e2e_run "Set bad dns_servers" "sed -i 's/^dns_servers=.*/dns_servers=not.an.ip.addr/' aba.conf"
e2e_run_must_fail "Bad dns_servers rejected" "$_ABA_VERIFY"
e2e_run "Restore aba.conf" "cp aba.conf.good aba.conf"

e2e_run "Set bad ntp_servers" "sed -i 's/^ntp_servers=.*/ntp_servers=@@@invalid/' aba.conf"
e2e_run_must_fail "Bad ntp_servers rejected" "$_ABA_VERIFY"
e2e_run "Restore aba.conf" "cp aba.conf.good aba.conf"

e2e_run "Set bad machine_network CIDR" "sed -i 's/^machine_network=.*/machine_network=NOTACIDR/' aba.conf"
e2e_run_must_fail "Bad machine_network rejected" "$_ABA_VERIFY"
e2e_run "Restore aba.conf" "cp aba.conf.good aba.conf"

e2e_run "Set bad platform" "sed -i 's/^platform=.*/platform=bogus/' aba.conf"
e2e_run_must_fail "Bad platform rejected" "$_ABA_VERIFY"
e2e_run "Restore aba.conf" "cp aba.conf.good aba.conf"

e2e_run "Set empty ocp_version" "sed -i 's/^ocp_version=.*/ocp_version=/' aba.conf"
e2e_run_must_fail "Empty ocp_version rejected" "$_ABA_VERIFY"
e2e_run "Restore aba.conf" "cp aba.conf.good aba.conf"

test_end 0

# ============================================================================
# 3. Clean commands
# ============================================================================
test_begin "Clean commands"

e2e_run "Ensure mirror dir exists" "mkdir -p mirror"
e2e_run "Run aba -d mirror clean" "aba -d mirror clean"
e2e_run "Verify init marker removed" "test ! -f mirror/.init"
e2e_run "Verify imageset configs removed" "! ls mirror/imageset-config-*.yaml"

e2e_run "Run aba clean (top-level)" "aba clean"
e2e_run "Verify aba.conf.seen cleaned" "test ! -f .aba.conf.seen"

e2e_run "Re-install after clean" "./install"
e2e_run "Reconfigure after clean" \
	"aba --noask --platform vmw --channel $TEST_CHANNEL --version $OCP_VERSION --base-domain $(pool_domain)"
e2e_run "Verify aba.conf: version format after clean" "grep -E '^ocp_version=[0-9]+(\.[0-9]+){2}' aba.conf"
e2e_run "Re-init mirror dir" "make -sC mirror init"

# Cluster clean must refuse while installed (would orphan VMs). No real VMs needed.
e2e_run "Create fake installed cluster dir for clean-gate" "
	rm -rf e2e-clean-gate-sno
	mkdir -p e2e-clean-gate-sno
	ln -sfn ../templates/Makefile.cluster e2e-clean-gate-sno/Makefile
	ln -sfn ../scripts e2e-clean-gate-sno/scripts
	ln -sfn ../templates e2e-clean-gate-sno/templates
	touch e2e-clean-gate-sno/cluster.conf e2e-clean-gate-sno/install-config.yaml \
		e2e-clean-gate-sno/agent-config.yaml e2e-clean-gate-sno/.install-complete
"
e2e_run_must_fail "aba -d e2e-clean-gate-sno clean refused while installed" \
	"aba -d e2e-clean-gate-sno clean"
e2e_run "Verify artifacts kept after refused clean" \
	"test -f e2e-clean-gate-sno/.install-complete && test -f e2e-clean-gate-sno/agent-config.yaml"
e2e_run "force=1 clean after simulated delete allowed" \
	"make -sC e2e-clean-gate-sno clean force=1"
e2e_run "Verify force clean removed install marker" \
	"test ! -f e2e-clean-gate-sno/.install-complete"
e2e_run "Remove fake clean-gate cluster dir" "rm -rf e2e-clean-gate-sno"

test_end 0

# ============================================================================
# 4. Version mismatch detection
# ============================================================================
test_begin "Version mismatch"

e2e_run "Ensure CLIs are installed" "make -sC cli install"
e2e_run "Create dummy imageset-config for mismatch check" \
	"mkdir -p mirror/data && touch mirror/data/.created && sleep 1 && cat > mirror/data/imageset-config.yaml <<'ENDYAML'
mirror:
  platform:
    channels:
    - name: stable-4.20
      minVersion: 4.20.0
      maxVersion: 4.20.14
ENDYAML"
e2e_diag "Show dummy imageset-config" "cat mirror/data/imageset-config.yaml"
e2e_run "Save current version" "grep '^ocp_version=' aba.conf > /tmp/e2e-saved-version"
e2e_run "Set mismatched version" "sed -i 's/^ocp_version=.*/ocp_version=4.14.0/' aba.conf"
e2e_run_must_fail "Version mismatch detected" "make -sC mirror checkversion"
e2e_run "Restore version" "source /tmp/e2e-saved-version && sed -i \"s/^ocp_version=.*/ocp_version=\$ocp_version/\" aba.conf"
e2e_run "Remove dummy imageset-config" "rm -f mirror/data/imageset-config.yaml"

test_end 0

# ============================================================================
# 5. Bundle errors
# ============================================================================
test_begin "Bundle errors"

e2e_run "Backup aba.conf for bundle tests" "cp aba.conf aba.conf.good"

e2e_run_must_fail "Invalid op-set name" \
	"aba bundle --op-sets nonexistent-set-xyz"
e2e_run "Restore aba.conf" "cp aba.conf.good aba.conf"

e2e_run_must_fail "Bundle to read-only path" \
	"aba bundle --out /proc/e2e-noperm-test"
e2e_run "Restore aba.conf" "cp aba.conf.good aba.conf"

test_end 0

# ============================================================================
# 6. Registry errors
# ============================================================================
test_begin "Registry errors"

e2e_run_must_fail "Mirror command on non-existent dir" \
	"aba --dir /tmp/e2e-nonexistent-mirror-dir save"

e2e_run_must_fail "Mirror with bad vendor" \
	"aba mirror --vendor bogusvendor"

# "Load without save dir" moved to suite-airgapped-existing-reg (where a
# registry is already registered on disN, avoiding accidental Quay install).

# Registry install negative tests (ported from old test2 lines 176-179)
# These verify reg_detect_existing() and reg_check_fqdn() catch bad installs.
e2e_run_must_fail "Install to unknown host must fail" \
	"aba -d mirror install -H unknown.example.com"
e2e_run "Restore reg_host after unknown-host test" \
	"sed -i 's/^reg_host=.*/reg_host=/' mirror/mirror.conf"

e2e_run_must_fail "Install to localhost with remote key must fail" \
	"mkdir -p ~/tmp && aba -d mirror install -k ~/.ssh/id_rsa -H \$(hostname -f) > ~/tmp/localhost-reg.out 2>&1"
e2e_run "Localhost-as-remote shows actionable error (not rm permission crash)" \
	"grep -qE 'reaches this localhost|Existing .* registry found' ~/tmp/localhost-reg.out"
e2e_run "Restore mirror.conf after localhost test" \
	"sed -i 's/^reg_host=.*/reg_host=/' mirror/mirror.conf && sed -i 's/^reg_ssh_key=.*/reg_ssh_key=/' mirror/mirror.conf"

# Idempotent install is tested in suite-mirror-sync.sh (both Docker and OMR)
# with real running registries. No need to duplicate here.

# Stale state detection: reg_detect_existing() must abort with a clear message
# when the saved registry host is unreachable (e.g. VM reverted, registry wiped).
# state.sh is intentionally preserved so the user can investigate and run aba uninstall.
e2e_run "Create stale state.sh for gone registry" \
	"mkdir -p ~/.aba/mirror/mirror && echo reg_host=gone-registry.example.com > ~/.aba/mirror/mirror/state.sh"
e2e_run "Set reg_host to match stale state" \
	"aba -d mirror -H gone-registry.example.com"
e2e_run "Remove .available to trigger install path" \
	"rm -f mirror/.available"
e2e_run_must_fail "Stale state must be detected (abort with unreachable message)" \
	"cd mirror && bash -c 'source ~/aba/scripts/reg-common.sh && reg_load_config && reg_detect_existing'"
e2e_run "Verify state.sh preserved for investigation" \
	"test -f ~/.aba/mirror/mirror/state.sh"
e2e_run "Cleanup stale state test" \
	"rm -f ~/.aba/mirror/mirror/state.sh && sed -i 's/^reg_host=.*/reg_host=/' mirror/mirror.conf"

# Verify without credentials: must fail with user-friendly message
e2e_run "Set reg_host for verify test" \
	"aba -d mirror -H \$(hostname -f)"
e2e_run "Ensure no credentials exist" \
	"rm -f ~/.aba/mirror/mirror/pull-secret-mirror.json ~/.aba/mirror/mirror/rootCA.pem"
e2e_run_must_fail "Verify without credentials must fail" \
	"aba -d mirror verify"
e2e_run "Restore mirror.conf after verify test" \
	"sed -i 's/^reg_host=.*/reg_host=/' mirror/mirror.conf"

test_end 0

# ============================================================================
# 7. Docker registry install and recovery
# ============================================================================
test_begin "Docker registry install and recovery"

_DOCKER_MIRROR="e2e-mirror-docker-test"
_DOCKER_PORT=5005
_DOCKER_NEG_MIRROR="e2e-mirror-docker-neg"
_DOCKER_NEG_PORT=5002
_DOCKER_FQDN="$DIS_HOST"

# --- Test A: Docker install/verify/uninstall with --network host -----------

e2e_run "Create $_DOCKER_MIRROR dir" "aba mirror --name $_DOCKER_MIRROR"
e2e_add_to_mirror_cleanup "$PWD/$_DOCKER_MIRROR"

e2e_run "Install Docker registry on port $_DOCKER_PORT" \
	"aba -d $_DOCKER_MIRROR install --vendor docker --reg-port $_DOCKER_PORT -H $_DOCKER_FQDN -k ~/.ssh/id_rsa"

e2e_run "Credentials saved: state.sh exists" \
	"test -s ~/.aba/mirror/$_DOCKER_MIRROR/state.sh"

e2e_run "state.sh has reg_vendor=docker" \
	"grep 'reg_vendor=docker' ~/.aba/mirror/$_DOCKER_MIRROR/state.sh"

e2e_run "state.sh has correct port" \
	"grep 'reg_port=$_DOCKER_PORT' ~/.aba/mirror/$_DOCKER_MIRROR/state.sh"

e2e_run "Verify Docker registry accessible" \
	"aba -d $_DOCKER_MIRROR verify"

e2e_run "Registry container is running on disN" \
	"_essh $DIS_HOST 'podman ps --format {{.Names}} | grep registry'"

e2e_run "Registry responds on FQDN" \
	"curl -k -sf -u init:p4ssw0rd https://$_DOCKER_FQDN:$_DOCKER_PORT/v2/"

# --- Test C: Uninstall with missing state (fallback detection) -------------
# (done before Test B so we can reuse the running container from Test A)

e2e_run "Delete all credentials to simulate lost state" \
	"rm -rf ~/.aba/mirror/$_DOCKER_MIRROR"

e2e_run "Verify state.sh is gone" \
	"test ! -f ~/.aba/mirror/$_DOCKER_MIRROR/state.sh"

e2e_run "Uninstall with missing state (fallback path)" \
	"aba -y -d $_DOCKER_MIRROR uninstall --delete-data"
e2e_run "Assert: registry fully removed on disN" "e2e_assert_registry_removed"

e2e_run "Remove local $_DOCKER_MIRROR dir" "rm -rf $_DOCKER_MIRROR"

e2e_run "Registry container gone after stateless uninstall" \
	"! _essh $DIS_HOST \"podman ps -a --format '{{.Names}}'\" | grep -E '^registry(-[0-9]+)?\$'"

e2e_run "Data directory removed" \
	"_essh $DIS_HOST 'test ! -d ~/docker-reg'"

# --- Test B: Credentials saved despite connectivity failure ----------------

e2e_run "Pre-clean: remove stale iptables rules for port $_DOCKER_NEG_PORT on disN" \
	"_essh $DIS_HOST 'while sudo iptables -D INPUT -p tcp --dport $_DOCKER_NEG_PORT -j REJECT; do :; done; true'"

# If a registry container still exists here, the previous test (Test C: uninstall
# with missing state) has a bug -- it should have cleaned it up.  Verify, don't sweep.
e2e_run "Verify no stale registry container on disN before Test B" \
	"! _essh $DIS_HOST \"podman ps -a --format '{{.Names}}'\" | grep -E '^registry(-[0-9]+)?\$'"

e2e_run "Create $_DOCKER_NEG_MIRROR dir" "aba mirror --name $_DOCKER_NEG_MIRROR"
e2e_add_to_mirror_cleanup "$PWD/$_DOCKER_NEG_MIRROR"

e2e_run "Install Docker registry on port $_DOCKER_NEG_PORT" \
	"aba -d $_DOCKER_NEG_MIRROR install --vendor docker --reg-port $_DOCKER_NEG_PORT -H $_DOCKER_FQDN -k ~/.ssh/id_rsa"

e2e_run "Credentials saved: state.sh exists" \
	"test -s ~/.aba/mirror/$_DOCKER_NEG_MIRROR/state.sh"

e2e_run "state.sh has reg_vendor=docker" \
	"grep 'reg_vendor=docker' ~/.aba/mirror/$_DOCKER_NEG_MIRROR/state.sh"

e2e_run "Block port $_DOCKER_NEG_PORT with iptables on disN" \
	"_essh $DIS_HOST 'sudo iptables -I INPUT 1 -p tcp --dport $_DOCKER_NEG_PORT -j REJECT'"

e2e_run_must_fail "Port $_DOCKER_NEG_PORT blocked from conN" \
	"curl -k -sf --connect-timeout 5 https://$_DOCKER_FQDN:$_DOCKER_NEG_PORT/v2/"

e2e_run "Unblock port $_DOCKER_NEG_PORT on disN" \
	"_essh $DIS_HOST 'sudo iptables -D INPUT -p tcp --dport $_DOCKER_NEG_PORT -j REJECT'"

e2e_run "Verify now succeeds after unblocking" \
	"aba -d $_DOCKER_NEG_MIRROR verify"

e2e_run "Uninstall neg-test registry" \
	"aba -y -d $_DOCKER_NEG_MIRROR uninstall --delete-data"
e2e_run "Assert: registry fully removed on disN" "e2e_assert_registry_removed"

e2e_run "Remove local $_DOCKER_NEG_MIRROR dir" "rm -rf $_DOCKER_NEG_MIRROR"

# --- Cleanup ---------------------------------------------------------------

e2e_run "Clean leftover mirror dirs (uninstall + remove if exist)" \
	"for d in $_DOCKER_MIRROR $_DOCKER_NEG_MIRROR; do
		if [ -d \$d ]; then aba -y -d \$d uninstall --delete-data && rm -rf \$d; fi
	done"
e2e_run "Assert: registry fully removed on disN" "e2e_assert_registry_removed"

e2e_run "Verify docker-reg removed on disN" \
	"_essh $DIS_HOST 'test ! -d ~/docker-reg'"

e2e_run "Verify local mirror dirs removed on conN" \
	"test ! -d $_DOCKER_MIRROR && test ! -d $_DOCKER_NEG_MIRROR"

e2e_run "Remove all iptables rules for port $_DOCKER_NEG_PORT on disN" \
	"_essh $DIS_HOST 'while sudo iptables -D INPUT -p tcp --dport $_DOCKER_NEG_PORT -j REJECT; do :; done; true'"

test_end 0

# ============================================================================
# 8. Cluster config errors
# ============================================================================
test_begin "Cluster config errors"

e2e_run_must_fail "Delete non-existent cluster" \
	"aba --dir nonexistent-cluster-xyz delete"

e2e_run_must_fail "Run on non-existent cluster" \
	"aba --dir nonexistent-cluster-xyz run"

e2e_run "Backup aba.conf for cluster tests" "cp aba.conf aba.conf.good"

e2e_run_must_fail "Cluster with bad --api-vip" \
	"aba cluster --api-vip 999.999.999.999"

e2e_run_must_fail "Cluster with bad --dns" \
	"aba cluster --dns not-an-ip"

e2e_run_must_fail "Cluster with bad ingress-vip" \
	"aba cluster --ingress-vip 999.999.999.999"

e2e_run "Restore aba.conf" "cp aba.conf.good aba.conf"

test_end 0

# ============================================================================
# 9. Register negative paths
# ============================================================================
test_begin "Register negative paths"

suite_ensure_pool_registry "${CON_HOST}"

e2e_run "Ensure mirror dir initialised for register tests" "make -sC mirror init"

# Missing --ca-cert: Makefile requires ca_cert= to be non-empty
e2e_run_must_fail "Register without --ca-cert must fail" \
	"aba -d mirror register --pull-secret-mirror $POOL_REG_DIR/pool-reg-creds.json"

# Missing --pull-secret-mirror: Makefile requires pull_secret_mirror= to be non-empty
e2e_run_must_fail "Register without --pull-secret-mirror must fail" \
	"aba -d mirror register --ca-cert $POOL_REG_DIR/certs/ca.crt"

# Non-existent pull secret file: aba.sh validates file existence
e2e_run_must_fail "Register with non-existent pull secret must fail" \
	"aba -d mirror register --pull-secret-mirror /tmp/no-such-file.json --ca-cert $POOL_REG_DIR/certs/ca.crt"

# Non-existent CA cert file: aba.sh validates file existence
e2e_run_must_fail "Register with non-existent CA cert must fail" \
	"aba -d mirror register --pull-secret-mirror $POOL_REG_DIR/pool-reg-creds.json --ca-cert /tmp/no-such-cert.pem"

# Both args missing: Makefile rejects when both pull_secret_mirror and ca_cert are empty
e2e_run_must_fail "Register with no args at all must fail" \
	"aba -d mirror register"

# Register without reg_host set + single-entry pull secret: auto-infers hostname (path 5).
# Previously this aborted, but smart reconciliation now infers from the pull secret.
e2e_run "Clear reg_host in mirror.conf" \
	"sed -i 's/^reg_host=.*/reg_host=/' mirror/mirror.conf"
e2e_run "Register without reg_host (auto-infers from single-entry pull secret)" \
	"aba -d mirror register --pull-secret-mirror $POOL_REG_DIR/pool-reg-creds.json --ca-cert $POOL_REG_DIR/certs/ca.crt"
e2e_run "Verify reg_host was inferred from pull secret" \
	"grep '^reg_host=${CON_HOST}' mirror/mirror.conf"
e2e_run "Unregister after infer test" \
	"aba -d mirror unregister"

# Create a multi-entry pull secret for ambiguity tests below.
e2e_run "Create multi-entry pull secret (for ambiguity tests)" \
	"jq '.auths[\"other.example.com:5000\"] = {\"auth\": \"dGVzdDp0ZXN0\"}' $POOL_REG_DIR/pool-reg-creds.json > /tmp/multi-entry-ps.json"

# Register without reg_host + multi-entry pull secret: must abort (ambiguous, path 6).
e2e_run "Clear reg_host in mirror.conf" \
	"sed -i 's/^reg_host=.*/reg_host=/' mirror/mirror.conf"
e2e_run_must_fail "Register without reg_host and multi-entry pull secret must fail" \
	"aba -d mirror register --pull-secret-mirror /tmp/multi-entry-ps.json --ca-cert $POOL_REG_DIR/certs/ca.crt"
e2e_run "Restore reg_host" \
	"sed -i 's/^reg_host=.*/reg_host=/' mirror/mirror.conf"

# Hostname reconciliation: pull secret hostname doesn't match --reg-host but has 1 entry.
# reg-register.sh should auto-infer the hostname from the pull secret (Bug #396 fix).
e2e_run "Set reg_host to a MISMATCHED hostname" \
	"aba -d mirror --reg-host bogus-host.example.com --reg-port ${POOL_REG_PORT}"
e2e_run "Register with mismatched --reg-host (auto-infer from single-entry pull secret)" \
	"aba -d mirror register --pull-secret-mirror $POOL_REG_DIR/pool-reg-creds.json --ca-cert $POOL_REG_DIR/certs/ca.crt"
e2e_run "Verify reg_host was updated to match pull secret" \
	"grep '^reg_host=${CON_HOST}' mirror/mirror.conf"
e2e_run "Unregister after auto-infer test" \
	"aba -d mirror unregister"

# Hostname reconciliation: pull secret has MULTIPLE entries, none match → must abort (path 4).
e2e_run "Set reg_host to something not in multi-entry pull secret" \
	"aba -d mirror --reg-host nomatch.example.com --reg-port 9999"
e2e_run_must_fail "Register with multi-entry pull secret and no match must fail" \
	"aba -d mirror register --pull-secret-mirror /tmp/multi-entry-ps.json --ca-cert $POOL_REG_DIR/certs/ca.crt"
e2e_run "Restore mirror.conf after multi-entry test" \
	"sed -i 's/^reg_host=.*/reg_host=/' mirror/mirror.conf"
e2e_run "Set reg_host for auto-inject test" \
	"aba -d mirror -H ${DIS_HOST}"
e2e_run "Auto-inject register (no explicit target)" \
	"aba -d mirror --pull-secret-mirror $POOL_REG_DIR/pool-reg-creds.json --ca-cert $POOL_REG_DIR/certs/ca.crt"
e2e_run "Verify state.sh created by auto-inject" \
	"test -f ~/.aba/mirror/mirror/state.sh && grep reg_vendor=existing ~/.aba/mirror/mirror/state.sh"
e2e_run "Unregister after auto-inject test" \
	"aba -d mirror unregister"
e2e_run "Restore mirror.conf after auto-inject test" \
	"sed -i 's/^reg_host=.*/reg_host=/' mirror/mirror.conf"

test_end 0

# ============================================================================

suite_end; _rc=$?

exit $_rc
