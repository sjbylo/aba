#!/bin/bash
# Test: TUI cluster upgrade — reuses the already-installed cluster
# Target is a fast GA, the same rule as the e2e upgrade suite: the z-stream
# when one exists, otherwise the next fast GA. Candidate releases are not
# targets. Syncs that version via TUI, runs day2 via TUI, then upgrades.
#
# DESTRUCTIVE: modifies mirror.conf (ocp_upgrade_to), re-syncs mirror,
# runs day2, and upgrades the cluster to a newer version.
#
# Prereqs: installed cluster (from test-tui-cluster.sh), synced mirror.

cd "$(dirname "$0")/../.."
export ABA_ROOT=$PWD
source test/func/tui-test-lib.sh

_CLUSTER="${TUI_CLUSTER_NAME:-sno}"

echo "=== TUI Upgrade Workflow Test ==="
echo "  Host: $_TUI_HOST"
echo "  Cluster: $_CLUSTER"
echo ""

tui_deploy_code
tui_pre_cleanup
echo ""

# Mirror A-record must stay on the lab NIC. Sync/day2 can re-run add-mirror;
# without this, dual-homed hosts rewrite bastion → mgmt IP and upgrade pulls fail.
tui_ensure_bastion_mirror_dns || true
if tui_assert_mirror_dns_reachable; then
	# Count only. The check already printed this PASS and saved its frame.
	_TUI_PASS=$(( _TUI_PASS + 1 ))
else
	_TUI_FAIL=$(( _TUI_FAIL + 1 ))
	tui_summary; exit 1
fi
echo ""

# ============================================================================
# 0. Verify cluster is installed and get current version
# ============================================================================
echo "--- 0. Verify cluster and resolve upgrade target ---"

# A candidate left in mirror.conf makes the next save or bundle abort.
# Drop it before the cluster check, so a missing cluster still clears it.
$_TUI_SSH "cd ~/aba && sed -i '/^ocp_upgrade_to=/d' mirror/mirror.conf" 2>/dev/null || true

_inst=$($_TUI_SSH "test -f ~/aba/$_CLUSTER/.install-complete && echo yes || echo no")
if [[ "$_inst" != "yes" ]]; then
	echo "  ✗ FAIL: Cluster '$_CLUSTER' is not installed. This test only upgrades an existing cluster."
	echo "  Install it first (about 45 min; it leaves $_CLUSTER running):"
	echo "    test/func/test-tui-cluster.sh"
	_TUI_FAIL=1; tui_summary; exit 1
fi

_current_ver=$($_TUI_SSH "
	export KUBECONFIG=~/aba/$_CLUSTER/iso-agent-based/auth/kubeconfig
	oc get clusterversion version -o jsonpath='{.status.history[?(@.state==\"Completed\")].version}' 2>/dev/null | awk '{print \$1}'
" 2>/dev/null || true)

if [[ -z "$_current_ver" ]]; then
	echo "  ✗ FAIL: Cannot get cluster version — cluster may not be reachable"
	_TUI_FAIL=1; tui_summary; exit 1
fi
echo "  Cluster running: $_current_ver"
tui_pass "Cluster is installed and reachable"

# ============================================================================
# 1. Resolve upgrade target on fast
# ============================================================================
echo ""
echo "--- 1. Resolve upgrade target ---"

_target_ver=""

# Same channel as the e2e upgrade suite. fetch_upgrade_targets on fast
# prints the same-minor z-stream first, then the next minor's latest GA.
# From the e2e install version that next line is the e2e upgrade target.
# A version with -rc or -ec is not a target.
echo "  Querying fast for a GA upgrade from $_current_ver..."
_target_ver=$($_TUI_SSH "
	cd ~/aba && ABA_ROOT=\$HOME/aba source scripts/include_all.sh
	_out=\$(fetch_upgrade_targets '$_current_ver' fast 2>/dev/null) || true
	_pick=\$(printf '%s\n' \"\$_out\" | awk -F'\t' '\$1==\"zstream\" && \$2 ~ /^[0-9]+\\.[0-9]+\\.[0-9]+\$/ { print \$2; exit }')
	if [ -z \"\$_pick\" ]; then
		_pick=\$(printf '%s\n' \"\$_out\" | awk -F'\t' '\$2 ~ /^[0-9]+\\.[0-9]+\\.[0-9]+\$/ { print \$2; exit }')
	fi
	printf '%s\n' \"\$_pick\"
" 2>/dev/null || true)
_target_ver=$(printf '%s' "$_target_ver" | tr -d '[:space:]')

if [[ -z "$_target_ver" ]]; then
	echo "  Fast has no GA version newer than $_current_ver."
	tui_pass "No newer fast GA than $_current_ver"
	tui_summary
	exit 0
fi
echo "  Upgrade target: $_target_ver on fast"

echo "  Upgrade plan: $_current_ver → $_target_ver"
tui_pass "Valid upgrade target resolved"

# ============================================================================
# 2. Set upgrade target and sync upgrade images via TUI
# ============================================================================
echo ""
echo "--- 2. Sync upgrade images ($_target_ver) ---"

# OSUS refuses to install when no redhat-operators catalog is mirrored.
# Pin cincinnati-operator into this sync, and put the previous ops value back
# in cleanup. imagesetconf below reads aba.conf.
_upg_ops=$(tui_get_aba_conf ops)
_upg_ops_saved=yes
_upg_channel_from=""
_upg_restore_ops() {
	if [ "${_upg_ops_saved:-no}" = yes ]; then
		tui_set_aba_conf ops "${_upg_ops}"
		_upg_ops_saved=no
		echo "  Restored ops=${_upg_ops:-<empty>}"
	fi
	if [ -n "${_upg_channel_from:-}" ]; then
		tui_set_aba_conf ocp_channel "$_upg_channel_from"
		echo "  Restored ocp_channel=${_upg_channel_from}"
		_upg_channel_from=""
	fi
	$_TUI_SSH "cd ~/aba && sed -i '/^ocp_upgrade_to=/d' mirror/mirror.conf" 2>/dev/null || true
	echo "  Cleared ocp_upgrade_to"
}
tui_set_aba_conf ops cincinnati-operator
echo "  Set ops=cincinnati-operator so the sync mirrors the OSUS catalog"

# The picker checks the path from aba.conf. That base has to be the cluster.
_upg_channel_now=$(tui_get_aba_conf ocp_channel)
if [[ "$_upg_channel_now" != "fast" ]]; then
	_upg_channel_from="$_upg_channel_now"
	tui_set_aba_conf ocp_channel fast
	echo "  Channel set to fast (was ${_upg_channel_now:-<empty>})"
fi
_base_ver=$(tui_get_aba_conf ocp_version)
if [[ -n "$_current_ver" && "$_base_ver" != "$_current_ver" ]]; then
	tui_set_aba_conf ocp_version "$_current_ver"
	echo "  Base version set to $_current_ver (was ${_base_ver:-<empty>})"
fi

# Set ocp_upgrade_to and force-regenerate imageset-config so sync includes the target
$_TUI_SSH "cd ~/aba && aba -d mirror --upgrade-to $_target_ver && aba --force -d mirror imagesetconf" 2>&1 | tail -5
_upgrade_to=$($_TUI_SSH "grep '^ocp_upgrade_to=' ~/aba/mirror/mirror.conf | cut -d= -f2 | awk '{print \$1}'" 2>/dev/null)
if [[ "$_upgrade_to" == "$_target_ver" ]]; then
	tui_pass "ocp_upgrade_to=$_target_ver set in mirror.conf"
else
	echo "  ✗ FAIL: Failed to set ocp_upgrade_to (got: $_upgrade_to)"
	_TUI_FAIL=$(( _TUI_FAIL + 1 ))
	_upg_restore_ops || true
	tui_summary
	exit 1
fi

# Sync upgrade images via TUI: Mirror Payload → Prepare Upgrade
tui_start_to_menu || { _upg_restore_ops || true; tui_summary; exit 1; }

_nav_prepare_upgrade() {
	tui_back_to "Actions" 5
	tui_select_item "Mirror Payload\|Payload"
	sleep 1
	# The first look often hits "One moment please..." and misses the item.
	# The loop below selects it once the payload menu is actually up.
	tui_select_item "Prepare Upgrade\|Upgrade" || true
	sleep 1
	tui_wait_isc_done 180

	# Multiple dialogs may appear — handle each one
	local _s _i
	for _i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
		sleep 2
		_s=$(tui_capture)
		tui_screenshot "upg-02-nav-step${_i}"

		# Own channel is current. OK, then the picker is underneath.
		if echo "$_s" | grep -qi "No upgrades available\|No Upgrades on"; then
			tui_keys Enter
			sleep 2
			continue
		fi

		# Payload menu. "Prepare Upgrade" is the sync entry. Selecting it
		# only while this menu is showing avoids pressing U on a later dialog.
		if echo "$_s" | grep -q "Mirror Payload" && echo "$_s" | grep -q "Prepare Upgrade"; then
			tui_select_item "Prepare Upgrade"
			sleep 2
			continue
		fi

		# The target is already in mirror.conf, so it is the default row.
		# Next accepts that row. This screen also contains "Current target",
		# so it must be handled before the bare list shortcut below.
		if echo "$_s" | grep -qi "Manual entry\|Change base\|Change channel"; then
			tui_press_button "Next" 2>/dev/null || tui_keys Enter
			sleep 2
			continue
		fi

		# Version list with no Next/Change-base row. Item 2 is the target.
		if echo "$_s" | grep -qi "Select target upgrade version\|Current target"; then
			tui_keys 2
			sleep 0.3
			tui_keys Enter
			sleep 2
			continue
		fi

		# "How to mirror" dialog: select "Sync to registry" (option 1)
		if echo "$_s" | grep -qi "Sync to registry\|Save to tar\|Set target only\|How.*mirror"; then
			tui_keys Enter
			sleep 2
			continue
		fi

		# Sync confirmation: press Continue
		if echo "$_s" | grep -qi "Continue.*sync\|Continue.*OCP\|DISK SPACE"; then
			tui_press_button "Continue" 2>/dev/null || tui_keys Enter
			sleep 3
			continue
		fi

		# Already running or at progress dialog — done navigating
		if echo "$_s" | grep -qi "Executing\|Syncing\|Progress\|steps"; then
			break
		fi

		# Generic confirmation
		if echo "$_s" | grep -qi "Continue\|Proceed\|Yes"; then
			tui_keys Enter
			sleep 2
			continue
		fi
	done
}

if tui_run_operation "upg-sync" _nav_prepare_upgrade 2 2700; then
	tui_pass "Upgrade images synced"
	tui_dismiss_result
else
	echo "  ✗ FAIL: Upgrade image sync failed"
	_TUI_FAIL=$(( _TUI_FAIL + 1 ))
	_upg_restore_ops || true
	tui_cleanup; tui_summary; exit 1
fi

# Sync may refresh mirror/.available → infra-dns add-mirror; re-pin lab A-record.
tui_ensure_bastion_mirror_dns || true
if ! tui_assert_mirror_dns_reachable; then
	_TUI_FAIL=$(( _TUI_FAIL + 1 ))
	_upg_restore_ops || true
	tui_cleanup; tui_summary; exit 1
fi
# Count only. The check already printed this PASS and saved its frame.
_TUI_PASS=$(( _TUI_PASS + 1 ))

# ============================================================================
# 3. Day-2 configuration (OSUS + IDMS) via TUI
# ============================================================================
echo ""
echo "--- 3. Day-2 configuration via TUI ---"

_nav_to_day2_menu() {
	if ! tui_session_alive; then
		tui_start_to_menu || return 1
	fi
	tui_back_to "Actions" 5
	tui_select_item "Day-2"
	# Wait until we see the Day-2 menu items (not a stale dialog)
	local _w
	for _w in 1 2 3 4 5; do
		sleep 2
		_scr=$(tui_capture)
		# Day-2 menu has these section headers
		if echo "$_scr" | grep -q "── Configuration ──\|── Status ──\|── Lifecycle ──\|── Cleanup ──"; then
			return 0
		fi
		# Dismiss any stale result/progress dialogs
		if echo "$_scr" | grep -qi "Quit.*Q\|Q.*ESC"; then
			tui_keys q; sleep 1; continue
		fi
		if echo "$_scr" | grep -qi "Press.*ENTER\|ENTER to return\|── Success ──\|── FAILED ──"; then
			tui_keys Enter; sleep 1; continue
		fi
	done
	# Last resort: try again
	tui_back_to "Actions" 3
	tui_select_item "Day-2"
	sleep 2
	return 0
}

# --- 3a. OperatorHub (IDMS/ITMS) ---
echo "  --- 3a. OperatorHub config ---"
_nav_to_day2_menu

tui_select_item "OperatorHub\|Configure.*OperatorHub\|Registry"
sleep 2
tui_screenshot "upg-03-day2-opshub"

# Wait out "Detecting…" and pick our cluster (BM leftovers can show first).
tui_pick_cluster "$_CLUSTER" || true
tui_dismiss_exec_mode

if tui_wait_for_progress "upg-day2" 600; then
	tui_pass "Day-2 OperatorHub config completed via TUI"
else
	echo "  ✗ FAIL: Day-2 OperatorHub config failed"
	_TUI_FAIL=$(( _TUI_FAIL + 1 ))
fi
tui_dismiss_result

# --- 3b. OSUS ---
echo "  --- 3b. OSUS config ---"

# Check if OSUS is already running on the cluster
_osus_running=$($_TUI_SSH "
	export KUBECONFIG=~/aba/$_CLUSTER/iso-agent-based/auth/kubeconfig
	oc get pods -n openshift-update-service --no-headers 2>/dev/null | grep -c Running 2>/dev/null || echo 0
" 2>/dev/null | tail -1 || echo 0)
_osus_running=${_osus_running//[^0-9]/}
: "${_osus_running:=0}"

echo "  Configuring OSUS via TUI (running pods before: ${_osus_running})"
		_nav_to_day2_menu
		tui_screenshot "upg-03-day2-menu-for-osus"

		_scr=$(tui_capture)
		if echo "$_scr" | grep -qi "OSUS\|Update Service"; then
			tui_select_item "OSUS\|Update Service"
			sleep 2
			tui_screenshot "upg-03-osus-after-select"

			tui_pick_cluster "$_CLUSTER" || true
			tui_dismiss_exec_mode

			# Wait for OSUS to actually start running before checking progress
			echo "  Waiting for OSUS execution to begin..."
			for _ow in 1 2 3 4 5; do
				sleep 3
				_scr=$(tui_capture)
				if echo "$_scr" | grep -qi "Executing\|Progress.*step\|Running.*step\|steps\|── Success ──\|── FAILED ──"; then
					break
				fi
				if echo "$_scr" | grep -qi "Choose execution mode\|Run in Terminal\|Run in TUI"; then
					tui_keys Enter; sleep 2; continue
				fi
				if echo "$_scr" | grep -qi "Continue anyway\|Warning.*Continue"; then
					tui_keys Enter; sleep 2; continue
				fi
				if echo "$_scr" | grep -qiE "Select cluster|select.*cluster"; then
					tui_pick_cluster "$_CLUSTER" || true
					tui_dismiss_exec_mode
					continue
				fi
			done

			# "Wait for cluster stable" stays In Progress after the pods are
			# already Running. 600s timed out at 55% and the next Escape
			# left the upgrade menu walk on the wrong screen.
			if tui_wait_for_progress "upg-osus" 2400; then
				tui_pass "OSUS configured via TUI"
			else
				echo "  ✗ FAIL: OSUS configuration failed"
				_TUI_FAIL=$(( _TUI_FAIL + 1 ))
			fi
			tui_dismiss_result
		else
			echo "  ✗ FAIL: OSUS not found on Day-2 menu"
			_TUI_FAIL=$(( _TUI_FAIL + 1 ))
			tui_screenshot "upg-03-osus-not-found"
		fi

		# Verify OSUS is actually running after TUI config
		sleep 5
		_osus_running=$($_TUI_SSH "
			export KUBECONFIG=~/aba/$_CLUSTER/iso-agent-based/auth/kubeconfig
			oc get pods -n openshift-update-service --no-headers 2>/dev/null | grep -c Running 2>/dev/null || echo 0
		" 2>/dev/null | tail -1 || echo 0)
		_osus_running=${_osus_running//[^0-9]/}
		: "${_osus_running:=0}"
		if [[ "$_osus_running" -gt 0 ]]; then
			tui_pass "OSUS running ($_osus_running pod(s))"
		else
			echo "  ✗ FAIL: OSUS pods are not running after configuration"
			_TUI_FAIL=$(( _TUI_FAIL + 1 ))
		fi

# ============================================================================
# 4. Upgrade via TUI
# ============================================================================
echo ""
echo "--- 4. Upgrade $_current_ver → $_target_ver ---"

# Day-2 may touch mirror markers; pin DNS again before payload pull.
tui_ensure_bastion_mirror_dns || true
if ! tui_assert_mirror_dns_reachable; then
	_TUI_FAIL=$(( _TUI_FAIL + 1 ))
	_upg_restore_ops || true
	tui_cleanup; tui_summary; exit 1
fi
# Count only. The check already printed this PASS and saved its frame.
_TUI_PASS=$(( _TUI_PASS + 1 ))

if ! tui_session_alive; then
	tui_start_to_menu || { _upg_restore_ops || true; tui_summary; exit 1; }
fi
_scr=$(tui_capture)
if echo "$_scr" | grep -qi "In Progress\|day2-osus"; then
	echo "  OSUS gauge still up — waiting before the upgrade menu"
	tui_wait_for_progress "upg-osus-tail" 1200 || true
fi
tui_back_to "Actions" 5

tui_select_item "Day-2"
tui_assert_title "Day-2\|Cluster Management" "Day-2 dialog title"
tui_assert_appears "Day-2\|Cluster Management" "Day-2 menu" 10
tui_select_item "Upgrade"
sleep 2
tui_screenshot "upg-04-upgrade-menu"

tui_pick_cluster "$_CLUSTER" || true
tui_dismiss_exec_mode

# Wait for the real version list (not the "Fetching…" splash). Default
# highlight is the first z-stream — not our minor target.
echo "  Waiting for version list (not Fetching splash)..."
_ver_ready=0
for _vw in $(seq 1 40); do
	_scr=$(tui_capture)
	if echo "$_scr" | grep -qi "Fetching available upgrade versions"; then
		sleep 2
		continue
	fi
	if echo "$_scr" | grep -qi "Select target version" && echo "$_scr" | grep -qF "$_target_ver"; then
		_ver_ready=1
		break
	fi
	if echo "$_scr" | grep -qi "No available.*upgrade\|No.*versions\|Upgrade Check Failed"; then
		break
	fi
	sleep 2
done
tui_screenshot "upg-04b-versions"

_scr=$(tui_capture)
if echo "$_scr" | grep -qi "No available.*upgrade\|No.*versions"; then
	echo "  ✗ FAIL: No upgrade versions available (expected $_target_ver)"
	echo "  Sync or day-2 may not have made the version visible yet."
	_TUI_FAIL=$(( _TUI_FAIL + 1 ))
	tui_keys Enter; sleep 1
elif [[ "$_ver_ready" -ne 1 ]]; then
	echo "  ✗ FAIL: Version list with $_target_ver never appeared"
	tui_screenshot "upg-04-no-target"
	_TUI_FAIL=$(( _TUI_FAIL + 1 ))
elif echo "$_scr" | grep -qi "Select target version"; then
	tui_pass "Upgrade version list displayed" "$_scr"

	# Default highlight is the first z-stream — not our target. Use Manual
	# entry (hotkey M) so we always upgrade to $_target_ver exactly.
	echo "  Selecting $_target_ver via Manual entry..."
	tui_keys M
	sleep 0.5
	tui_keys Enter
	sleep 1
	tui_screenshot "upg-04c-manual-prompt"
	if ! tui_wait_for "Enter target version\|Format:.*X\.Y\.Z" 15; then
		echo "  ✗ FAIL: Manual version inputbox did not appear"
		_TUI_FAIL=$(( _TUI_FAIL + 1 ))
	else
		# Literal type the version into the empty inputbox
		_tui_ssh_retry "tmux send-keys -t $_TUI_SESSION -l '$_target_ver'"
		sleep 0.5
		tui_screenshot "upg-04c-manual-typed"
		tui_keys Enter
		sleep 3
		tui_screenshot "upg-04c-after-enter"

		tui_dismiss_exec_mode

		# Wait for real execution — match progress UI, not bare "upgrade".
		echo "  Waiting for upgrade execution to start..."
		_exec_started=0
		for _exec_wait in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
			sleep 3
			_scr=$(tui_capture)
			tui_screenshot "upg-04d-exec-wait-${_exec_wait}"
			if echo "$_scr" | grep -qiE "In Progress|Overall Progress|Trigger upgrade|Check upgrade progressing|Executing|Running.*step|Progress.*step|── Success ──|── FAILED ──|All steps completed"; then
				echo "  Execution dialog detected (attempt $_exec_wait)"
				_exec_started=1
				break
			fi
			if echo "$_scr" | grep -qi "Choose execution mode\|Run in Terminal\|Run in TUI"; then
				echo "  Dismissing execution mode dialog (retry)..."
				tui_keys Enter; sleep 2
				continue
			fi
			if echo "$_scr" | grep -qi "Upgrade Gate\|Continue anyway\|Warning.*Continue\|Continue.*Cancel\|Proceed"; then
				echo "  Dismissing warning/confirm dialog (Left+Enter for --defaultno)..."
				tui_confirm_yes 2>/dev/null || { tui_keys Left; sleep 0.3; tui_keys Enter; }
				sleep 2
				continue
			fi
			if echo "$_scr" | grep -qi "Enter target version"; then
				echo "  Re-typing $_target_ver into inputbox..."
				# Clear any partial text before re-type (avoid 4.22.224.22.22)
				tui_keys C-u; sleep 0.2
				_tui_ssh_retry "tmux send-keys -t $_TUI_SESSION -l '$_target_ver'"
				sleep 0.3
				tui_keys Enter; sleep 2
				continue
			fi
			if echo "$_scr" | grep -qi "Select target version"; then
				echo "  Back on version picker — Manual entry again"
				tui_keys M; sleep 0.5; tui_keys Enter; sleep 1
				if tui_wait_for "Enter target version\|Format:.*X\.Y\.Z" 8; then
					tui_keys C-u; sleep 0.2
					_tui_ssh_retry "tmux send-keys -t $_TUI_SESSION -l '$_target_ver'"
					sleep 0.3
					tui_keys Enter; sleep 2
				fi
				continue
			fi
		done

		if [[ "$_exec_started" -ne 1 ]]; then
			echo "  ✗ FAIL: Upgrade execution never started"
			_TUI_FAIL=$(( _TUI_FAIL + 1 ))
		else
			# Wait for upgrade (up to 90 min)
			echo "  Waiting for upgrade to complete (up to 90 min)..."
			if tui_wait_for_progress "upg-upgrade" 5400; then
				tui_pass "Upgrade completed via TUI"
			else
				echo "  ✗ FAIL: Upgrade failed or timed out"
				_TUI_FAIL=$(( _TUI_FAIL + 1 ))
			fi
			tui_dismiss_result
		fi
	fi
elif echo "$_scr" | grep -qi "Upgrade Check Failed\|failed.*query"; then
	echo "  ✗ FAIL: Upgrade check failed"
	_TUI_FAIL=$(( _TUI_FAIL + 1 ))
	tui_keys Enter; sleep 1
else
	echo "  ✗ FAIL: Unexpected upgrade screen"
	tui_screenshot "upg-04-unexpected"
	_TUI_FAIL=$(( _TUI_FAIL + 1 ))
fi

# ============================================================================
# 5. Verify cluster version after upgrade (server-side)
# ============================================================================
echo ""
echo "--- 5. Verify cluster version ---"

# Poll for the desired version to change (upgrade may take a moment to be accepted)
_new_ver=""
for _poll in 1 2 3 4 5 6; do
	sleep 10
	_new_ver=$($_TUI_SSH "
		export KUBECONFIG=~/aba/$_CLUSTER/iso-agent-based/auth/kubeconfig
		oc get clusterversion version -o jsonpath='{.status.desired.version}' 2>/dev/null
	" 2>/dev/null || true)
	[[ "$_new_ver" == "$_target_ver" ]] && break
	echo "  Waiting for upgrade to be accepted... (desired=${_new_ver:-none}, ${_poll})"
done

if [[ -n "$_new_ver" ]]; then
	echo "  Cluster desired version: $_new_ver"
	if [[ "$_new_ver" == "$_target_ver" ]]; then
		tui_pass "Cluster upgrading to $_target_ver"
	else
		echo "  ✗ FAIL: desired=$_new_ver (expected $_target_ver, was $_current_ver)"
		_TUI_FAIL=$(( _TUI_FAIL + 1 ))
	fi
else
	echo "  ✗ FAIL: Could not retrieve cluster version"
	_TUI_FAIL=$(( _TUI_FAIL + 1 ))
fi

# Verify cluster health
_nodes=$($_TUI_SSH "
	export KUBECONFIG=~/aba/$_CLUSTER/iso-agent-based/auth/kubeconfig
	oc get nodes --no-headers 2>/dev/null | grep -c Ready
" 2>/dev/null || echo 0)
if [[ "$_nodes" -gt 0 ]]; then
	tui_pass "Cluster has $_nodes Ready node(s) post-upgrade"
else
	echo "  ✗ FAIL: No Ready nodes after upgrade"
	_TUI_FAIL=$(( _TUI_FAIL + 1 ))
fi

# ============================================================================
# 6. Cleanup
# ============================================================================
echo ""
echo "--- 6. Cleanup ---"

# Drops ocp_upgrade_to as well, so a later save or bundle does not
# inherit this run's target.
_upg_restore_ops || true

tui_cleanup
tui_summary
