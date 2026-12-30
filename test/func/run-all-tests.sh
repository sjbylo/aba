#!/bin/bash
# Test runner - runs all functional tests and reports results
#
# Usage: test/func/run-all-tests.sh [--unit|--integration|--all|--env]
#
#   --unit          Fast tests, no downloads, no side effects
#   --integration   Slower tests, may download files, still safe
#   --all           Unit + integration (default) -- safe to run anytime
#   --env           Tests requiring special environment (E2E pools, remote
#                   hosts, root/sudo, tmux, s390x). NEVER run automatically
#                   -- these touch real infrastructure.

cd "$(dirname "$0")/../.."

# These tests are OpenShift. A checkout aba.conf may say okd, or omit the
# key, and ocp_version may be an OKD string. Write distribution=ocp for the
# run. An OKD version fails OpenShift verification and is not on the
# OpenShift CDN, so replace it with the published stable version for that
# major.minor. Put the original file back on exit.
_ABA_CONF="$PWD/aba.conf"
_ABA_CONF_BAK=
_aba_ocp_version_ok() {
	[[ "${1:-}" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[a-z]+\.[0-9]+)?$ ]]
}
_restore_aba_conf() {
	if [ -n "${_ABA_CONF_BAK:-}" ] && [ -f "$_ABA_CONF_BAK" ]; then
		cp -a "$_ABA_CONF_BAK" "$_ABA_CONF"
		rm -f "$_ABA_CONF_BAK"
	fi
}
trap _restore_aba_conf EXIT
if [ -f "$_ABA_CONF" ]; then
	_dist=$(grep '^distribution=' "$_ABA_CONF" | tail -1 | cut -d= -f2 | awk '{print $1}')
	_ver=$(grep '^ocp_version=' "$_ABA_CONF" | tail -1 | cut -d= -f2 | awk '{print $1}')
	_fix_dist=0
	_fix_ver=0
	[ "$_dist" = "ocp" ] || _fix_dist=1
	_aba_ocp_version_ok "$_ver" || _fix_ver=1
	if [ "$_fix_dist" = 1 ] || [ "$_fix_ver" = 1 ]; then
		_ABA_CONF_BAK=$(mktemp)
		cp -a "$_ABA_CONF" "$_ABA_CONF_BAK"
		if [ "$_fix_dist" = 1 ]; then
			if grep -q '^distribution=' "$_ABA_CONF"; then
				sed -i 's/^distribution=.*/distribution=ocp/' "$_ABA_CONF"
			else
				printf 'distribution=ocp\n' >> "$_ABA_CONF"
			fi
		fi
		if [ "$_fix_ver" = 1 ]; then
			_mm=$(printf '%s\n' "$_ver" | cut -d. -f1,2)
			case "$_mm" in
				[0-9]*.[0-9]*) ;;
				*) _mm=4.21 ;;
			esac
			_rel=$(mktemp)
			if ! curl -fsSL --connect-timeout 15 --max-time 30 -o "$_rel" \
				"https://mirror.openshift.com/pub/openshift-v4/clients/ocp/stable-${_mm}/release.txt"; then
				rm -f "$_rel"
				echo "Error: could not read the OpenShift stable-${_mm} release" >&2
				exit 1
			fi
			_stable=$(awk '/^Name:/ { print $2; exit }' "$_rel")
			rm -f "$_rel"
			if ! _aba_ocp_version_ok "$_stable"; then
				echo "Error: could not resolve an OpenShift version from stable-${_mm}" >&2
				exit 1
			fi
			if grep -q '^ocp_version=' "$_ABA_CONF"; then
				sed -i -E "s/^(ocp_version=)[^[:space:]]*/\\1${_stable}/" "$_ABA_CONF"
			else
				printf 'ocp_version=%s\n' "$_stable" >> "$_ABA_CONF"
			fi
			echo "Func suite: ocp_version ${_ver:-<unset>} is not an OpenShift version; using ${_stable} for this run"
		fi
	fi
fi

mode="${1:---all}"

# Acquire lock to prevent multiple test runs
TEST_LOCK_FILE="$HOME/.aba/test-runner.lock"
mkdir -p "$HOME/.aba"

exec 200>"$TEST_LOCK_FILE"
if ! flock -n 200; then
	echo "Error: Another test run is already in progress." >&2
	echo "Wait for it to complete, or remove: $TEST_LOCK_FILE" >&2
	exit 1
fi
# Lock automatically released when script exits

# Color output helpers
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

run_test() {
	local test_file="$1"
	local test_name=$(basename "$test_file" .sh)
	
	echo ""
	echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
	echo "Running: $test_name"
	echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
	
	if "$test_file"; then
		echo -e "${GREEN}✓ PASSED${NC}: $test_name"
		return 0
	else
		echo -e "${RED}✗ FAILED${NC}: $test_name"
		return 1
	fi
}

# ─────────────────────────────────────────────────────────────────────────────
# UNIT TESTS — fast, no downloads, no network, no side effects
# ─────────────────────────────────────────────────────────────────────────────
unit_tests=(
	# Architecture / lint
	test/func/test-shipped-file-hygiene.sh
	test/func/test-no-aba-root-in-registry-scripts.sh
	test/func/test-aba-root-only-in-aba-sh.sh
	test/func/test-aba-root-walk.sh
	test/func/test-symlinks-exist.sh
	test/func/test-hv-conf-resolve.sh
	test/func/test-hv-conf-make.sh
	test/func/test-preflight-check.sh
	test/func/test-externalized-targets.sh

	# Core functions
	test/func/test-aba-wait-show.sh
	test/func/test-ask-function.sh
	test/func/test-try-cmd.sh
	test/func/test-replace-value-conf.sh
	test/func/test-password-handling.sh
	test/func/test-check-pull-secret.sh

	# run_once subsystem
	test/func/test-run-once-task-consistency.sh
	test/func/test-run-once-failed-cleanup.sh
	test/func/test-run-once-reliability.sh
	test/func/test-run-once-ttl.sh
	test/func/test-run-once-ttl-race.sh
	test/func/test-run-once-parallel-validation.sh
	test/func/test-run-once-validation-cwd-mismatch.sh
	test/func/test-run-once-validation-reread-race.sh
	test/func/test-run-once-waiting-message.sh
	test/func/test-run-once-wait-start-race.sh
	test/func/test-run-once-concurrency-history.sh
	test/func/test-run-once-output-path.sh
	test/func/test-install-runner-wipe-orphan-race.sh
	test/func/test-e2e-code-coverage.sh
	test/func/test-e2e-deploy-delete.sh
	test/func/test-self-heal-validation.sh

	# Config / normalize
	test/func/test-normalize-conf-pipeline.sh
	test/func/test-normalize-ipv4.sh
	test/func/test-starting-ip-list.sh
	test/func/test-pick-install-iface.sh
	test/func/test-input-validation-all.sh
	test/func/test-distribution-helpers.sh
	test/func/test-arch-lines.sh
	test/func/test-rpm-list.sh
	test/func/test-ensure-htpasswd.sh
	test/func/test-tui-sudo.sh
	test/func/test-ocp-major-render.sh
	test/func/test-config-value-downstream.sh
	test/func/test-cluster-flag-forwarding.sh
	test/func/test-cluster-cwd-guard.sh
	test/func/test-resource-pool-resolution.sh

	# Cluster / VM
	test/func/test-cluster-readiness.sh
	test/func/test-vip-collision.sh
	test/func/test-vip-dig-line.sh
	test/func/test-cluster-config-counts.sh
	test/func/test-vlan-bond-prefix.sh
	test/func/test-disk-hint-bond-mode.sh
	test/func/test-cli-disk-hint-bond-mode-image-set.sh
	test/func/test-write-usb-override.sh
	test/func/test-auth-backup.sh
	test/func/test-cluster-auth.sh
	test/func/test-install-stamp.sh
	test/func/test-refresh-install-started.sh
	test/func/test-console-hosts.sh
	test/func/test-cluster-info-card.sh
	test/func/test-set-password.sh
	test/func/test-install-guard-stale-vms.sh
	test/func/test-cluster-clean-gate.sh
	test/func/test-oc-mirror-url.sh
	test/func/test-ocp-version-tips.sh
	test/func/test-container-auth-merge.sh
	test/func/test-image-digest.sh
	test/func/test-reg-port.sh
	test/func/test-day2-ntp-order.sh
	test/func/test-day2-ntp-stratum.sh
	test/func/test-setup-ntp-stratum-warn.sh
	test/func/test-catalog-source-naming.sh
	test/func/test-catalog-container-sweep.sh
	test/func/test-agent-wait-skip.sh
	test/func/test-bm-continuous-install.sh
	test/func/test-bm-prompt-dialog.sh
	test/func/test-macs-helpers.sh
	test/func/test-agent-config-summary.sh

	test/func/test-make-regen-install-config.sh
	test/func/test-ssh-pub-key-only.sh
	test/func/test-vm-power-helpers.sh
	test/func/test-vm-provider.sh
	test/func/test-cluster-shutdown.sh
	test/func/test-uncordon-schedulable.sh
	test/func/test-vmw-kvm-verify.sh
	test/func/test-preflight-check-vsphere.sh
	test/func/test-vmware-required-privileges.sh

	# Mirror / registry
	test/func/test-mirror-payload-warnings.sh
	test/func/test-mirror-status-shell-keys.sh
	test/func/test-mirror-status-derived-flags.sh
	test/func/test-byo-imageset.sh
	test/func/test-mirror-self-link-removed.sh
	test/func/test-quay-tarball-pin.sh
	test/func/test-sigstore-registries.sh
	test/func/test-omr-image.sh
	test/func/test-mirror-save-best-effort.sh
	test/func/test-omr-rhel.sh
	test/func/test-reg-stale-report.sh
	test/func/test-reg-generate-password.sh
	test/func/test-reg-check-v2-auth.sh
	test/func/test-reg-idempotent-install.sh
	test/func/test-reg-upgrade.sh
	test/func/test-reg-leaf-reissue.sh
	test/func/test-state-management.sh

	# Bundle / backup
	test/func/test-primed-bundle-scenarios.sh
	test/func/test-backup-repo-dir-name.sh
	test/func/test-backup-isc-mtime.sh
	test/func/test-installer-bundle.sh
	test/func/test-bundle-sort-order.sh
	test/func/test-transfer-primed.sh
	test/func/test-deploy-primed.sh
	test/func/test-load-skip-marker.sh

	# Day2 / operators
	test/func/test-day2-connected-cluster.sh
	test/func/test-day2-waves.sh
	test/func/test-day2-wait-gate-abort.sh
	test/func/test-day2-catalog-retry-wait.sh
	test/func/test-day2-osus-skip.sh
	test/func/test-upgrade-cv-reread.sh
	test/func/test-upgrade-mcp-gate.sh
	test/func/test-operator-sets.sh
	test/func/test-catalog-index-format.sh
	test/func/test-index-symlink.sh
	test/func/test-estimate-isc-size.sh
	test/func/test-refresh-release-sizes.sh
	test/func/test-mirror-eta.sh
	test/func/test-catalog-pin-gone.sh
	test/func/test-oc-mirror-incomplete-release.sh
	test/func/test-mirror-disk-space.sh
	test/func/test-additional-image-sizes.sh

	# Status / CLI
	test/func/test-cli-help-contract.sh
	test/func/test-status-shell-keys.sh

	# Progress events
	test/func/test-progress-events.sh

	# CLI tools
	test/func/test-extra-clis.sh
)

# ─────────────────────────────────────────────────────────────────────────────
# INTEGRATION TESTS — may download files, use podman, take minutes; still safe
# ─────────────────────────────────────────────────────────────────────────────
integration_tests=(
	# Flag effects. Sandbox repo, so bastion aba.conf is not written.
	test/func/test-cli-flag-effects.sh

	# CLI download pipeline
	test/func/test-cli-download-urls.sh
	test/func/test-arch-binaries.sh
	test/func/test-cli-download-wait.sh
	test/func/test-cli-download-pipeline.sh
	test/func/test-download-before-install-race.sh
	test/func/test-download-install-race.sh
	test/func/test-registry-download-per-vendor.sh

	# Catalog / ISC
	test/func/test-catalog-canary.sh
	test/func/test-catalog-temp-cleanup.sh
	test/func/test-catalog-container-sweep-live.sh
	test/func/test-download-catalog-simple.sh
	test/func/test-isc-generation.sh
	test/func/test-show-ops.sh

	# OCP version tips (live Cincinnati/CDN invariants)
	test/func/test-ocp-version-tips-live.sh

	# BMC (offline; uses test/func/lib/bmc-redfish-stub.sh)
	test/func/test-preflight-check-bm.sh
	test/func/test-bmc-mac-discovery.sh
	test/func/test-bmc-boot.sh
	test/func/test-bmc-poweroff.sh
	test/func/test-bm-startup-bmc.sh
	test/func/test-vm-startup.sh

	# Bundle
	test/func/test-bundle-tar-output.sh
)

# ─────────────────────────────────────────────────────────────────────────────
# ENVIRONMENT TESTS — require special infrastructure, NEVER run in --all
# These touch real VMs, remote hosts, or need root/sudo/tmux/s390x.
# Run only with explicit: run-all-tests.sh --env
# ─────────────────────────────────────────────────────────────────────────────
env_tests=(
	# Destructive: deletes real ~/bin tools, run_once state, or modifies core scripts
	test/func/test-bundle-mode-background-extraction.sh  # Deletes ~/bin/{oc,oc-mirror,...}, .bundle
	test/func/test-bg-download-fg-make-race.sh           # Deletes ~/bin/govc, cli tarballs
	test/func/test-mirror-save-workflow.sh                # Deletes ~/bin/oc-mirror, mirror data
	test/func/test-aba-root-cleanup.sh                    # Clears .index/ and catalog state
	test/func/test-connectivity-checks.sh                 # sed -i on real scripts/include_all.sh

	# Requires special infrastructure (real VMs, remote hosts, root, tmux, s390x)
	test/func/test-e2e-framework.sh        # Deploys/stops real E2E pool VMs
	test/func/test-e2e-cleanup.sh          # Installs registry on conN, cleans clusters
	test/func/test-reg-uninstall-idempotent.sh  # Must run ON conno.example.com
	test/func/test-govc-error-handling.sh  # Needs real govc + vCenter + VM
	test/func/test-infra-auto.sh           # Needs root/sudo, dnsmasq, chrony
	test/func/test-linuxone.sh             # Must run on s390x LinuxONE host
	test/func/test-mirror-arch-archive.sh  # mirror_arch archive, then load on LinuxONE
	test/func/test-mirror-stop-start.sh    # Needs running mirror registry
	test/func/test-catalog-helpers.sh      # Downloads real catalogs from registry.redhat.io
	test/func/test-tui-version-tips-spot.sh  # TUI version menu vs fetch_* tips (tmux)
)

passed=0
failed=0
skipped=0

echo "╔════════════════════════════════════════════════════════════╗"
echo "║          ABA Functional Test Suite                        ║"
echo "╚════════════════════════════════════════════════════════════╝"
echo ""
echo "Working directory: $PWD"
echo "Test mode: $mode"

run_category() {
	local label="$1"
	shift
	local -n tests_ref=$1

	echo ""
	echo "┌────────────────────────────────────────────────────────┐"
	printf "│  %-55s│\n" "$label"
	echo "└────────────────────────────────────────────────────────┘"

	for test in "${tests_ref[@]}"; do
		if [ -f "$test" ]; then
			if run_test "$test"; then
				passed=$(( passed + 1 ))
			else
				failed=$(( failed + 1 ))
			fi
		else
			echo -e "${YELLOW}⊘ SKIPPED${NC}: $test (not found)"
			skipped=$(( skipped + 1 ))
		fi
	done
}

# Run unit tests
if [ "$mode" = "--unit" ] || [ "$mode" = "--all" ]; then
	run_category "UNIT TESTS (fast, no side effects)" unit_tests
fi

# Run integration tests
if [ "$mode" = "--integration" ] || [ "$mode" = "--all" ]; then
	run_category "INTEGRATION TESTS (may take several minutes)" integration_tests
fi

# Run environment-specific tests (only when explicitly requested)
if [ "$mode" = "--env" ]; then
	echo ""
	echo -e "${YELLOW}⚠  WARNING: Environment tests touch real infrastructure (E2E pools, remote hosts).${NC}"
	echo -e "${YELLOW}   Only run these when no E2E tests are active and the target hosts are available.${NC}"
	run_category "ENVIRONMENT TESTS (real infrastructure)" env_tests
fi

# Summary
echo ""
echo "╔════════════════════════════════════════════════════════════╗"
echo "║                    TEST SUMMARY                            ║"
echo "╚════════════════════════════════════════════════════════════╝"
echo ""
echo -e "  ${GREEN}Passed${NC}:  $passed"
echo -e "  ${RED}Failed${NC}:  $failed"
echo -e "  ${YELLOW}Skipped${NC}: $skipped"
echo ""

if [ $failed -eq 0 ]; then
	echo -e "${GREEN}╔════════════════════════════════════════════════════════════╗${NC}"
	echo -e "${GREEN}║          ✓ ALL TESTS PASSED                                ║${NC}"
	echo -e "${GREEN}╚════════════════════════════════════════════════════════════╝${NC}"
	exit 0
else
	echo -e "${RED}╔════════════════════════════════════════════════════════════╗${NC}"
	echo -e "${RED}║          ✗ SOME TESTS FAILED                               ║${NC}"
	echo -e "${RED}╚════════════════════════════════════════════════════════════╝${NC}"
	exit 1
fi
