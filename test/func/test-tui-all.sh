#!/bin/bash
# Master TUI test runner — executes all TUI tests in pipeline order.
#
# Usage:
#   test/func/test-tui-all.sh              # Full suite (includes cluster install)
#   test/func/test-tui-all.sh --quick      # Quick tests only (smoke, nav, help, wizard)
#   test/func/test-tui-all.sh --no-delete  # Full suite but keep the cluster at the end
#
# Environment variables:
#   TUI_TEST_HOST     - Target host (default: conno.example.com)
#   TUI_CLUSTER_NAME  - Cluster name for install/day2/upgrade tests (default: sno)
#   TUI_SKIP_DELETE   - Set to 1 to skip cluster deletion / throwaway sweeps
#
# Cluster lifetime (full mode): the suite starts with throwaway clusters
# absent (aba delete --force, not the TUI). Cluster Install creates
# $TUI_CLUSTER_NAME; day2/upgrade/lifecycle reuse it; Lifecycle deletes it
# through the TUI. BM uses sno2 / compact / standard and the post-BM sweep
# frees those names. The mirror stays for the quick tests. The mirror
# workflow test removes it (uninstall --delete-data) and then installs
# and syncs. Suite EXIT sweeps throwaways again unless TUI_SKIP_DELETE=1.
#
# Pipeline order:
#   1.  smoke          - splash, menus, buttons, exit
#   2.  help           - help text consistency across all menus
#   3.  nav            - dynamic menu discovery and navigation
#   4.  wizard         - setup wizard pages (non-destructive)
#   5.  operators      - operator workflows: sets, search, view, images
#   6.  mirror-config  - mirror config forms + platform config (non-destructive)
#   7.  payload-deep   - prepare upgrade, version/channel, settings, bundle
#   8.  cluster-pages  - cluster wizard page navigation (non-destructive)
#   9.  day2-deep      - day-2 status, OSUS, upgrade picker, confirmations
#  10.  disco-smoke    - DISCO mode on disco host (non-destructive)
#  11.  operators-deep - operator set add/remove/search/clear permutations
#  12.  settings-deep  - vendor/retry toggles, persistence, config file checks
#  13.  progress-integ - progress dialog lifecycle, output view, error path
#  --- destructive (full mode only) ---
#  14.  mirror         - mirror install + sync (destructive, ~15 min)
#  15.  cluster        - cluster wizard + install (destructive, ~45 min)
#  16.  cluster-select - Detecting/Select-cluster race (after BM leftovers)
#  17.  day2           - OperatorHub, NTP, OSUS (~10 min)
#  18.  upgrade        - version selection + upgrade (~45 min)
#  19.  lifecycle      - shutdown, startup, clean, delete (~30 min)
#  20.  disco-workflow - air-gap bundle→load→cluster (~2-3h; always in full mode)

set -o pipefail

cd "$(dirname "$0")/../.."

_QUICK=false
_NO_DELETE=false
for arg in "$@"; do
	case "$arg" in
		--quick) _QUICK=true ;;
		--no-delete) _NO_DELETE=true ;;
		--with-disco|--all) ;; # accepted; disco is always included in full mode
	esac
done

export TUI_CLUSTER_NAME="${TUI_CLUSTER_NAME:-sno}"
[[ "$_NO_DELETE" == "true" ]] && export TUI_SKIP_DELETE=1

# Acquire per-host lock for the entire suite run.
# Individual tests also lock, but this outer lock prevents a gap between
# child tests from allowing a rogue parallel run to slip in.
_TUI_ALL_HOST="${TUI_TEST_HOST:-conno.example.com}"
_TUI_ALL_LOCK="/tmp/tui-test-${_TUI_ALL_HOST}.lock"
_tui_lock_holder=$(cat "$_TUI_ALL_LOCK" 2>/dev/null || true)
exec 8>"$_TUI_ALL_LOCK"
if ! flock -n 8; then
	echo "FATAL: Another TUI test is already running on $_TUI_ALL_HOST"
	echo "  Lock file: $_TUI_ALL_LOCK"
	echo "  Holder:    ${_tui_lock_holder:-unknown}"
	exit 99
fi
echo "PID=$$ test=test-tui-all started=$(date +%Y%m%d-%H%M%S)" >&8
# Tell child tests that the parent already holds the lock
export _TUI_LOCK_HELD=1

# Cleanup helpers (delete throwaways when no longer needed / on suite EXIT).
# shellcheck disable=SC1091
source test/func/tui-test-lib.sh

# A leftover ocp_upgrade_to makes the first Mirror Payload imageset use a
# candidate this suite did not choose. Drop it before any test launches
# the TUI. The upgrade test sets its own target later.
tui_clear_upgrade_target

_tui_all_exit_sweep() {
	if [[ "${TUI_SKIP_DELETE:-0}" == "1" ]]; then
		echo "Suite EXIT: TUI_SKIP_DELETE=1 — leaving clusters"
		return 0
	fi
	echo ""
	echo "Suite EXIT: sweeping throwaway clusters on ${_TUI_HOST}..."
	tui_sweep_throwaway_clusters || true
}
trap '_tui_all_exit_sweep' EXIT

# Known start: no throwaway directory and no VM for those names. The TUI
# is not asked to click through whatever delete menu was left on screen.
if [[ "${TUI_SKIP_DELETE:-0}" != "1" ]]; then
	echo "Suite start: throwaway clusters on ${_TUI_HOST} go back to absent"
	tui_sweep_throwaway_clusters || true
fi

_total_pass=0
_total_fail=0
_total_skip=0
_results=()

_run_test() {
	local name="$1" script="$2"
	echo ""
	echo "================================================================"
	echo "  RUNNING: $name"
	echo "================================================================"
	echo ""

	local output rc
	output=$(bash "$script" 2>&1)
	rc=$?
	echo "$output"

	# Extract PASS/FAIL counts from output
	local _p _f _soft
	_p=$(echo "$output" | grep 'PASS:' | tail -1 | grep -oE '[0-9]+')
	_f=$(echo "$output" | grep 'FAIL:' | tail -1 | grep -oE '[0-9]+')
	_p=${_p:-0}
	_f=${_f:-0}
	# Soft markers are never allowed — treat each as an extra failure
	_soft=$(echo "$output" | grep -cE '  ~ (NOTE|SKIP):' || true)
	if [[ "$_soft" -gt 0 ]]; then
		echo ""
		echo "  ✗ SOFT-ERROR POLICY: $name emitted $_soft soft NOTE/SKIP line(s):"
		echo "$output" | grep -E '  ~ (NOTE|SKIP):' | sed 's/^/    /'
		_f=$(( _f + _soft ))
		rc=1
	fi
	_total_pass=$(( _total_pass + _p ))
	_total_fail=$(( _total_fail + _f ))

	if [[ $rc -eq 0 && "$_f" -eq 0 ]]; then
		_results+=("  ✓ $name: ${_p} pass, ${_f} fail")
	else
		_results+=("  ✗ $name: ${_p} pass, ${_f} fail (EXIT $rc)")
		rc=1
	fi

	return $rc
}

echo "========================================"
echo "  ABA TUI Full Test Suite"
echo "  Host: ${TUI_TEST_HOST:-conno.example.com}"
echo "  Mode: $( $_QUICK && echo "QUICK" || echo "FULL" )"
echo "  Cluster: $TUI_CLUSTER_NAME"
echo "========================================"

# --- Quick tests (always run — non-destructive, ~10 min total) ---
_run_test "Smoke Test" "test/func/test-tui-smoke.sh" || true
_run_test "Help Consistency" "test/func/test-tui-help.sh" || true
_run_test "Navigation" "test/func/test-tui-nav.sh" || true
_run_test "Wizard" "test/func/test-tui-wizard.sh" || true
_run_test "Operators" "test/func/test-tui-operators.sh" || true
_run_test "Mirror Config" "test/func/test-tui-mirror-config.sh" || true
_run_test "Payload Deep" "test/func/test-tui-payload-deep.sh" || true
_run_test "Cluster Pages" "test/func/test-tui-cluster-pages.sh" || true
# DISCO smoke defaults to disco host — unset TUI_TEST_HOST so it uses its own default
TUI_TEST_HOST= _run_test "DISCO Smoke" "test/func/test-tui-disco-smoke.sh" || true
_run_test "Operators Deep" "test/func/test-tui-operators-deep.sh" || true
_run_test "Settings Deep" "test/func/test-tui-settings-deep.sh" || true
_run_test "Addl Images Deep" "test/func/test-tui-addl-images-deep.sh" || true
_run_test "Platform Config" "test/func/test-tui-platform-config-deep.sh" || true
_run_test "ISC Verify" "test/func/test-tui-isc-verify.sh" || true
# Progress Integration uses tmux session tui-progress, not the live abatui.
_run_test "Progress Integration" "test/func/test-tui-progress-integration.sh" || true

if [[ "$_QUICK" == "true" ]]; then
	echo ""
	echo "  (--quick mode: skipping destructive mirror, cluster, bm-cluster, day2-deep, day2, upgrade, lifecycle, disco-workflow)"
	_total_skip=8
else
	# --- Destructive tests (full mode only, pipeline order) ---
	# Cluster ownership: Cluster Install creates $TUI_CLUSTER_NAME (sno);
	# day2 / upgrade / lifecycle reuse it; Lifecycle deletes it. BM uses
	# sno2/compact/standard and must free them before day2 (below).
	_run_test "Mirror Workflow" "test/func/test-tui-mirror.sh" || true
	_run_test "Cluster Install" "test/func/test-tui-cluster.sh" || true
	_run_test "BM Cluster Install" "test/func/test-tui-bm-cluster.sh" || true
	# Free BM leftovers immediately — keep only the shared sno for day2+.
	if [[ "${TUI_SKIP_DELETE:-0}" != "1" ]]; then
		echo ""
		echo "  Post-BM: freeing sno2/compact/standard (keeping ${TUI_CLUSTER_NAME})"
		tui_sweep_throwaway_clusters "${TUI_CLUSTER_NAME}" || true
	fi
	_run_test "Cluster-Select Race" "test/func/test-tui-cluster-select-race.sh" || true
	_run_test "Day-2 Deep" "test/func/test-tui-day2-deep.sh" || true
	_run_test "Day-2 Operations" "test/func/test-tui-day2.sh" || true
	_run_test "Upgrade" "test/func/test-tui-upgrade.sh" || true
	_run_test "Lifecycle" "test/func/test-tui-lifecycle.sh" || true
	# Lifecycle should have deleted sno; force-sweep if it failed mid-delete.
	if [[ "${TUI_SKIP_DELETE:-0}" != "1" ]]; then
		echo ""
		echo "  Post-Lifecycle: ensuring throwaways are gone"
		tui_sweep_throwaway_clusters || true
	fi
	# Air-gap workflow - always part of full mode (release gate)
	TUI_TEST_HOST= _run_test "DISCO Workflow" "test/func/test-tui-disco-workflow.sh" || true
fi

# --- Summary ---
echo ""
echo ""
echo "========================================"
echo "  TUI FULL SUITE RESULTS"
echo "========================================"
for r in "${_results[@]}"; do
	echo "$r"
done
echo "----------------------------------------"
echo "  Total PASS: $_total_pass"
echo "  Total FAIL: $_total_fail"
[[ $_total_skip -gt 0 ]] && echo "  Skipped:    $_total_skip test(s)"
echo "========================================"

# Successful path already swept; disarm EXIT trap to avoid a second pass.
trap - EXIT
if [[ "${TUI_SKIP_DELETE:-0}" != "1" ]]; then
	tui_sweep_throwaway_clusters || true
	# Lib was sourced before this helper existed. Load that function only.
	if eval "$(sed -n '/^tui_reclaim_test_artifacts()/,/^}$/p' test/func/tui-test-lib.sh)"; then
		tui_reclaim_test_artifacts "${_TUI_HOST}" 40 || true
		tui_reclaim_test_artifacts disco.example.com 40 || true
	fi
fi

[[ $_total_fail -eq 0 ]]
