#!/bin/bash
# Test runner - runs all functional tests and reports results
#
# Usage: test/func/run-all-tests.sh [--unit|--integration|--all|--env]
#        [--host HOST]... [--hosts H1,H2] [--dry-run] [--force]
#
#   --unit          Fast tests, no downloads, no side effects
#   --integration   Slower tests, may download files, still safe
#   --all           Unit + integration (default) -- safe to run anytime
#   --env           Tests requiring special environment (E2E pools, remote
#                   hosts, root/sudo, tmux, s390x). NEVER run automatically
#                   -- these touch real infrastructure.
#   --host HOST     Run the suite on HOST. Repeat for each machine.
#                   A name with no dot gets .example.com. user@host is kept.
#                   This machine is the dispatcher and is not a worker.
#                   A host with an e2e-suite tmux session is refused.
#   --hosts H1,H2   Same as repeating --host.
#   --dry-run       Print which host would run which test. No SSH.
#   --force         Run even when a named host has an e2e suite session.
#
# With no host, every test runs on this machine, as before.

cd "$(dirname "$0")/../.."

FUNC_MODE="--all"
FUNC_HOSTS=()
FUNC_SHARD=
FUNC_FORCE=0
FUNC_DRY=0
while [ $# -gt 0 ]; do
	case "$1" in
		--unit|--integration|--all|--env)
			FUNC_MODE="$1"
			;;
		--host)
			if [ -z "${2:-}" ]; then
				echo "Error: --host needs a name" >&2
				exit 1
			fi
			FUNC_HOSTS+=("$2")
			shift
			;;
		--hosts)
			if [ -z "${2:-}" ]; then
				echo "Error: --hosts needs a comma-separated list" >&2
				exit 1
			fi
			IFS=',' read -r -a _func_host_list <<< "$2"
			for _func_host in "${_func_host_list[@]}"; do
				_func_host="${_func_host// /}"
				[ -n "$_func_host" ] && FUNC_HOSTS+=("$_func_host")
			done
			shift
			;;
		--shard)
			if [ -z "${2:-}" ]; then
				echo "Error: --shard needs a file" >&2
				exit 1
			fi
			FUNC_SHARD="$2"
			shift
			;;
		--force)
			FUNC_FORCE=1
			;;
		--dry-run)
			FUNC_DRY=1
			;;
		-h|--help)
			sed -n '3,21p' "$0"
			exit 0
			;;
		--*)
			echo "Error: unknown option $1" >&2
			exit 1
			;;
		*)
			FUNC_HOSTS+=("$1")
			;;
	esac
	shift
done

if [ -n "$FUNC_SHARD" ] && [ ${#FUNC_HOSTS[@]} -gt 0 ]; then
	echo "Error: --shard is the list a worker runs. Do not combine it with --host." >&2
	exit 1
fi

# A dispatch does not rewrite this checkout. Each worker rewrites its own copy.
if [ ${#FUNC_HOSTS[@]} -eq 0 ]; then
# aba in this checkout. ~/bin/aba is another tree, and a remote shell may
# not have ~/bin on PATH. Do not put the repo root on PATH: ./install
# would shadow /usr/bin/install.
_aba_bin=$(mktemp -d "${TMPDIR:-/tmp}/aba-func-bin.XXXXXX")
ln -s "$PWD/aba" "$_aba_bin/aba"
export PATH="$_aba_bin:$PATH"

# These tests are OpenShift. A checkout aba.conf may say okd, or omit the
# key, and ocp_version may be an OKD string. A remote copy has no aba.conf
# until the sync includes it: the file is gitignored. Write distribution=ocp
# for the run. An OKD version fails OpenShift verification and is not on the
# OpenShift CDN, so replace it with the published stable version for that
# major.minor. Put the original file back on exit. A file this run created
# is removed.
_ABA_CONF="$PWD/aba.conf"
_ABA_CONF_BAK=
_ABA_CONF_CREATED=
_IMAGES_CONF_CREATED=
_aba_ocp_version_ok() {
	[[ "${1:-}" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[a-z]+\.[0-9]+)?$ ]]
}
_restore_aba_conf() {
	if [ "${_ABA_CONF_CREATED:-}" = 1 ]; then
		rm -f "$_ABA_CONF"
	elif [ -n "${_ABA_CONF_BAK:-}" ] && [ -f "$_ABA_CONF_BAK" ]; then
		cp -a "$_ABA_CONF_BAK" "$_ABA_CONF"
	fi
	if [ -n "${_ABA_CONF_BAK:-}" ]; then
		rm -f "$_ABA_CONF_BAK"
	fi
	if [ "${_IMAGES_CONF_CREATED:-}" = 1 ]; then
		rm -f "$PWD/images.conf"
	fi
	rm -rf "${_aba_bin:-}"
}
trap _restore_aba_conf EXIT
if [ ! -f "$_ABA_CONF" ]; then
	_ABA_CONF_CREATED=1
	# example.com is the lab domain. The template leaves it as a marker.
	if ! domain=example.com "$PWD/scripts/j2" "$PWD/templates/aba.conf.j2" > "$_ABA_CONF"; then
		echo "Error: could not create aba.conf" >&2
		exit 1
	fi
	# The suite does not sit at a prompt. The template asks first.
	if grep -q '^ask=' "$_ABA_CONF"; then
		sed -i 's/^ask=.*/ask=false/' "$_ABA_CONF"
	else
		printf 'ask=false\n' >> "$_ABA_CONF"
	fi
fi
if [ ! -f "$PWD/images.conf" ] && [ -f "$PWD/templates/images.conf" ]; then
	cp "$PWD/templates/images.conf" "$PWD/images.conf"
	_IMAGES_CONF_CREATED=1
fi
if [ -f "$_ABA_CONF" ]; then
	_dist=$(grep '^distribution=' "$_ABA_CONF" | tail -1 | cut -d= -f2 | awk '{print $1}')
	_ver=$(grep '^ocp_version=' "$_ABA_CONF" | tail -1 | cut -d= -f2 | awk '{print $1}')
	_ch=$(grep '^ocp_channel=' "$_ABA_CONF" | tail -1 | cut -d= -f2 | awk '{print $1}')
	_fix_dist=0
	_fix_ver=0
	_fix_ch=0
	[ "$_dist" = "ocp" ] || _fix_dist=1
	_aba_ocp_version_ok "$_ver" || _fix_ver=1
	[ -n "$_ch" ] || _fix_ch=1
	if [ "$_fix_dist" = 1 ] || [ "$_fix_ver" = 1 ] || [ "$_fix_ch" = 1 ]; then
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
		if [ "$_fix_ch" = 1 ]; then
			if grep -q '^ocp_channel=' "$_ABA_CONF"; then
				sed -i -E 's/^(ocp_channel=)[^[:space:]]*/\1stable/' "$_ABA_CONF"
			else
				printf 'ocp_channel=stable\n' >> "$_ABA_CONF"
			fi
			echo "Func suite: ocp_channel was empty; using stable for this run"
		fi
	fi
fi
fi

mode="$FUNC_MODE"

# A dry run only prints the split. A worker on another machine takes
# its own lock when it starts.
if [ "$FUNC_DRY" != 1 ]; then
	TEST_LOCK_FILE="$HOME/.aba/test-runner.lock"
	mkdir -p "$HOME/.aba"

	exec 200>"$TEST_LOCK_FILE"
	if ! flock -n 200; then
		echo "Error: Another test run is already in progress." >&2
		echo "Wait for it to complete, or remove: $TEST_LOCK_FILE" >&2
		exit 1
	fi
fi
# Lock automatically released when script exits

# Each test gets a private temp directory. mktemp with no path uses it.
# The directory is removed when that test exits. A crashed run leaves the
# previous tree; this process holds the lock, so nothing else is using it.
# A dry run must not remove a suite that is already using this directory.
if [ "$FUNC_DRY" != 1 ]; then
	rm -rf /tmp/aba-func
	mkdir -p /tmp/aba-func
fi

# Color output helpers
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

run_test() {
	local test_file="$1"
	local _meta="${2:-}"
	local test_name
	local _test_tmp
	local _rc
	local _t0 _secs _snap1 _snap2 _wrote _sha _isolated _tools
	test_name=$(basename "$test_file" .sh)

	echo ""
	echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
	echo "Running: $test_name"
	echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

	_snap1=$(func_snap)
	_t0=$(date +%s)
	_test_tmp=$(mktemp -d "/tmp/aba-func/${test_name}.XXXXXX") || return 1
	_rc=0
	TMPDIR="$_test_tmp" "$test_file" || _rc=$?
	rm -rf "$_test_tmp"
	_secs=$(( $(date +%s) - _t0 ))
	_snap2=$(func_snap)
	_wrote=0
	[ "$_snap1" = "$_snap2" ] || _wrote=1
	_tools=0
	func_shared_tool "$test_file" && _tools=1
	_isolated=0
	if [ "$_wrote" = 0 ] && [ "$_tools" = 0 ]; then
		_isolated=1
	fi
	if [ "${FUNC_LANE:-}" = parallel ] && [ "$_wrote" = 1 ] && [ "$_rc" -eq 0 ]; then
		echo -e "${RED}✗ FAILED${NC}: $test_name wrote shared files while running beside other tests (${_secs}s)"
		_rc=1
		_isolated=0
	elif [ "$_rc" -eq 0 ]; then
		echo -e "${GREEN}✓ PASSED${NC}: $test_name (${_secs}s)"
	else
		echo -e "${RED}✗ FAILED${NC}: $test_name (${_secs}s)"
	fi
	_sha=$(func_sha "$test_file")
	if [ -n "$_meta" ]; then
		printf '%s %s %s %s %s\n' "$_rc" "$_wrote" "$_secs" "$_sha" "$_isolated" > "$_meta"
	else
		func_ledger_record "$test_file" "$_sha" "$_secs" "$_isolated"
	fi
	return "$_rc"
}

# ─────────────────────────────────────────────────────────────────────────────
# UNIT TESTS — fast, no downloads, no network, no side effects
# ─────────────────────────────────────────────────────────────────────────────
unit_tests=(
	# Architecture / lint
	test/func/test-shipped-file-hygiene.sh
	test/func/test-func-lane.sh
	test/func/test-func-remote-shard.sh
	test/func/test-e2e-stop-hold.sh
	test/func/test-no-aba-root-in-registry-scripts.sh
	test/func/test-aba-root-only-in-aba-sh.sh
	test/func/test-aba-root-walk.sh
	test/func/test-symlinks-exist.sh
	test/func/test-hv-conf-resolve.sh
	test/func/test-hv-conf-make.sh
	test/func/test-cluster-flag-origin.sh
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
	test/func/test-bundle-download-abort.sh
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
	test/func/test-tui-progress.sh

	# CLI tools
	test/func/test-extra-clis.sh
	test/func/test-sweep-dead-temps.sh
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

# shellcheck source=test/func/lib/func-remote.sh
source test/func/lib/func-remote.sh
if [ ${#FUNC_HOSTS[@]} -gt 0 ]; then
	func_remote_dispatch
	exit $?
fi

passed=0
failed=0
skipped=0

echo "╔════════════════════════════════════════════════════════════╗"
echo "║          ABA Functional Test Suite                        ║"
echo "╚════════════════════════════════════════════════════════════╝"
echo ""
echo "Working directory: $PWD"
echo "Test mode: $mode"

# shellcheck source=test/func/lib/func-lane.sh
source test/func/lib/func-lane.sh

run_category() {
	local label="$1"
	shift
	local -n tests_ref=$1
	local _parallel="${2:-0}"
	local -a _batch=()

	echo ""
	echo "┌────────────────────────────────────────────────────────┐"
	printf "│  %-55s│\n" "$label"
	echo "└────────────────────────────────────────────────────────┘"

	_flush_lane() {
		[ "${#_batch[@]}" -eq 0 ] && return 0
		func_run_parallel "${_batch[@]}"
		_batch=()
	}

	for test in "${tests_ref[@]}"; do
		if [ ! -f "$test" ]; then
			echo -e "${YELLOW}⊘ SKIPPED${NC}: $test (not found)"
			skipped=$(( skipped + 1 ))
			continue
		fi
		if [ "$_parallel" = 1 ] && func_ledger_isolated "$test"; then
			_batch+=("$test")
			if [ "${#_batch[@]}" -eq 4 ]; then
				_flush_lane
			fi
			continue
		fi
		if [ "$_parallel" = 1 ]; then
			_flush_lane
		fi
		if run_test "$test"; then
			passed=$(( passed + 1 ))
		else
			failed=$(( failed + 1 ))
		fi
	done
	if [ "$_parallel" = 1 ]; then
		_flush_lane
	fi
}

if [ -n "$FUNC_SHARD" ]; then
	shard_tests=()
	while IFS= read -r _shard_line || [ -n "$_shard_line" ]; do
		case "$_shard_line" in
			''|\#*) continue ;;
		esac
		shard_tests+=("$_shard_line")
	done < "$FUNC_SHARD"
	run_category "SHARD" shard_tests
else
	# Run unit tests
	if [ "$mode" = "--unit" ] || [ "$mode" = "--all" ]; then
		run_category "UNIT TESTS (fast, no side effects)" unit_tests 1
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
