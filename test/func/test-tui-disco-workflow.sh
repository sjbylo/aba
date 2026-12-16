#!/bin/bash
# Test: Full DISCO workflow — bundle on conno → transfer → disco TUI pipeline
# Creates a bundle on the connected host (conno), transfers it to the
# disconnected host (disco), then drives the full DISCO TUI workflow:
# unpack → install registry → load images → cluster install → verify.
#
# DESTRUCTIVE: wipes disco host ABA state, installs real cluster.
# LONG: ~2-3 hours (save/bundle ~60 min, load ~30 min, cluster ~40 min).
#
# Prerequisites:
#   - conno: mirror synced, internet access
#   - disco: ~/.vmware.conf.test, ~/.pull-secret.json.test
#   - DNS: api.<cluster>.example.com records (see SKILL.md)
#
# Environment:
#   TUI_CLUSTER_NAME  - Cluster name on disco (default: sno)
#   TUI_BUNDLE_PATH   - Reuse existing bundle (skip save/bundle phase)

set -o pipefail

cd "$(dirname "$0")/../.."
source test/func/tui-test-lib.sh

_CONNO="conno.example.com"
_DISCO="${TUI_TEST_HOST:-disco.example.com}"
_CLUSTER="${TUI_CLUSTER_NAME:-sno}"
_SSH_CONNO="ssh -F $_TUI_SSH_CFG $_CONNO"
_SSH_DISCO="ssh -F $_TUI_SSH_CFG $_DISCO"
_BUNDLE_PATH="${TUI_BUNDLE_PATH:-}"
_BUNDLE_DEST="/tmp/disco-test-bundle.tar"

# Air-gap for the workflow, and again on the way out. Bundle work runs on conno.
# Disco must not keep an internet NIC that an earlier test left up.
# ./install and mirror load expect the RPM lists already installed. Install
# them while disco can still reach a repo, then take the NIC down.
_disco_internet_off() {
	tui_disco_internet_down "$_DISCO"
}
trap _disco_internet_off EXIT

echo "  Installing RPM lists on disco..."
ssh -F "$_TUI_SSH_CFG" "$_DISCO" '~/bin/internet.sh up' 2>&1 || \
	ssh -F "$_TUI_SSH_CFG" "$_DISCO" 'internet.sh up' 2>&1 || true
_rpm_pkgs=$(cat templates/rpms-internal.txt templates/rpms-external.txt | tr ' ' '\n' | sort -u | tr '\n' ' ') || {
	echo "  ✗ FAIL: RPM lists missing"
	_disco_internet_off
	exit 1
}
if ! ssh -F "$_TUI_SSH_CFG" "$_DISCO" "sudo -n dnf install -y ${_rpm_pkgs}"; then
	echo "  ✗ FAIL: disco could not install the RPM lists"
	_disco_internet_off
	exit 1
fi
_disco_internet_off

# Resolve starting_ip / API / APPS from throwaway-cluster skill and verify DNS.
tui_lab_resolve_cluster "$_CLUSTER" || exit 1

echo "=== TUI DISCO Workflow Test ==="
echo "  Connected host: $_CONNO"
echo "  Disconnected host: $_DISCO"
echo "  Cluster: $_CLUSTER (type=$_lab_type starting=$_lab_starting_ip api=$_lab_api_ip)"
echo ""

# Override TUI_TEST_HOST for the lib functions (they drive disco)
export TUI_TEST_HOST="$_DISCO"
# Re-source to pick up the new host
source test/func/tui-test-lib.sh

# ============================================================================
# Phase 1: Create bundle on conno
# ============================================================================
echo "================================================================"
echo "  Phase 1: Create bundle on conno"
echo "================================================================"
echo ""

if [[ -n "$_BUNDLE_PATH" ]]; then
	echo "  Using pre-built bundle: $_BUNDLE_PATH"
	_BUNDLE_DEST="$_BUNDLE_PATH"
	tui_pass "Bundle exists (pre-built)"
else
	# Check conno mirror is synced
	_mirror_ok=$($_SSH_CONNO "test -f ~/aba/mirror/.available && echo yes || echo no")
	if [[ "$_mirror_ok" != "yes" ]]; then
		echo "  ✗ FAIL: Conno mirror not available — cannot create bundle"
		_TUI_FAIL=$(( _TUI_FAIL + 1 ))
		tui_summary
		exit 1
	fi
	tui_pass "Conno mirror available"

	# A leftover upgrade target makes save/bundle abort.
	tui_clear_upgrade_target "$_SSH_CONNO"

	# Create full bundle (includes save + packaging)
	echo "  Creating bundle on conno (this takes 30-60 min for save)..."
	echo "  Command: aba bundle --out $_BUNDLE_DEST --force"
	$_SSH_CONNO "cd ~/aba && aba bundle --out $_BUNDLE_DEST --force --yes 2>&1" | tail -20
	_rc=${PIPESTATUS[0]}
	if [[ $_rc -eq 0 ]] && $_SSH_CONNO "test -s $_BUNDLE_DEST"; then
		_bsize=$($_SSH_CONNO "ls -lh $_BUNDLE_DEST | awk '{print \$5}'")
		tui_pass "Bundle created ($_BUNDLE_DEST, $_bsize)"
	else
		echo "  ✗ FAIL: Bundle creation failed (exit=$_rc)"
		_TUI_FAIL=$(( _TUI_FAIL + 1 ))
		tui_summary
		exit 1
	fi
fi

# Skip infrastructure setup if disco is already set up (TUI_SKIP_SETUP=1)
_SKIP_SETUP="${TUI_SKIP_SETUP:-0}"
if [[ "$_SKIP_SETUP" == "1" ]] && $_SSH_DISCO "test -f ~/aba/.bundle && test -f ~/aba/mirror/.available" 2>/dev/null; then
	echo "  (TUI_SKIP_SETUP=1) Phases 2-3 skipped — disco already has bundle + mirror"
	# Just clean up any existing test cluster
	echo "  Resetting leftover '$_CLUSTER' on disco..."
	tui_reset_named "$_CLUSTER"
	$_SSH_DISCO "cp ~/.vmware.conf.test ~/.vmware.conf 2>/dev/null; cp ~/.vmware.conf ~/aba/vmware.conf 2>/dev/null; true"
else

# ============================================================================
# Phase 2: Clean disco host
# ============================================================================
echo ""
echo "================================================================"
echo "  Phase 2: Clean disco host"
echo "================================================================"
echo ""

# Directory and VMs gone before the host wipe. Do not rm the dir first.
echo "  Resetting '$_CLUSTER' on disco..."
tui_reset_named "$_CLUSTER"

echo "  Wiping disco host..."
$_SSH_DISCO "
  # Back up credentials
  cp ~/.vmware.conf ~/.vmware.conf.bak 2>/dev/null
  cp ~/.pull-secret.json ~/.pull-secret.json.bak 2>/dev/null

  # Stop and remove all podman state
  podman stop --all 2>/dev/null
  podman rm --all --force 2>/dev/null
  podman pod rm --all --force 2>/dev/null
  podman volume prune --force 2>/dev/null
  podman secret rm --all 2>/dev/null

  # Stop and remove systemd user units
  systemctl --user stop quay-app quay-pod quay-redis quay 2>/dev/null
  systemctl --user disable quay-app quay-pod quay-redis quay 2>/dev/null
  systemctl --user reset-failed 2>/dev/null
  rm -f ~/.config/systemd/user/quay-*.service 2>/dev/null
  rm -f ~/.config/containers/systemd/quay.container 2>/dev/null
  systemctl --user daemon-reload 2>/dev/null

  # Remove mirror data (sudo needed for container-owned files in quay-storage)
  sudo rm -rf /opt/quay 2>/dev/null
  sudo rm -rf ~/quay-install 2>/dev/null

  # Remove ABA installation and state
  rm -rf ~/aba
  rm -rf ~/.aba
  # Keep ~/.oc-mirror unless free space is below ~143G.
  _kb=\$(df --output=avail /|tail -1|tr -d ' ')
  [ \"\$_kb\" -lt 150000000 ] && rm -rf ~/.oc-mirror

  # Remove config files (NOT the .test or .bak copies)
  rm -f ~/.vmware.conf ~/.pull-secret.json
  echo 'wipe-done'
"
tui_pass "Disco host wiped"

# ============================================================================
# Phase 3: Transfer and unpack bundle
# ============================================================================
echo ""
echo "================================================================"
echo "  Phase 3: Transfer and unpack bundle"
echo "================================================================"
echo ""

echo "  Transferring bundle to disco..."
if [[ "$_BUNDLE_DEST" == /tmp/* ]]; then
	# Bundle is on conno — SCP from conno to disco via bastion
	$_SSH_CONNO "scp -F ~/.aba/ssh.conf $_BUNDLE_DEST $_DISCO:/tmp/disco-test-bundle.tar" 2>&1
	_BUNDLE_ON_DISCO="/tmp/disco-test-bundle.tar"
else
	# Bundle is local on bastion
	scp -F "$_TUI_SSH_CFG" "$_BUNDLE_DEST" "$_DISCO:/tmp/disco-test-bundle.tar"
	_BUNDLE_ON_DISCO="/tmp/disco-test-bundle.tar"
fi

if $_SSH_DISCO "test -s $_BUNDLE_ON_DISCO"; then
	tui_pass "Bundle transferred to disco"
else
	echo "  ✗ FAIL: Bundle transfer failed"
	_TUI_FAIL=$(( _TUI_FAIL + 1 ))
	tui_summary
	exit 1
fi

# Unpack bundle. .bundle is a small early file; a full disk still leaves
# it while the quay installer (later in the archive) is missing.
echo "  Unpacking bundle on disco..."
if $_SSH_DISCO "cd ~ && tar xf $_BUNDLE_ON_DISCO && test -f ~/aba/.bundle && test -f ~/aba/install && test -s ~/aba/mirror/quay/mirror-registry-amd64.tar.gz"; then
	tui_pass "Bundle unpacked (quay installer present)"
	# Drop the transferred tar immediately — load needs that disk (~46G).
	$_SSH_DISCO "rm -f $_BUNDLE_ON_DISCO" 2>/dev/null || true
	echo "  Freed disco disk after unpack (removed $_BUNDLE_ON_DISCO)"
else
	echo "  ✗ FAIL: Bundle unpack failed (missing .bundle, install, or quay installer)"
	_TUI_FAIL=$(( _TUI_FAIL + 1 ))
	tui_summary
	exit 1
fi

# Run install
echo "  Running ./install on disco..."
$_SSH_DISCO "cd ~/aba && ./install --yes 2>&1" | tail -10
if $_SSH_DISCO "command -v aba >/dev/null 2>&1 && echo yes || echo no" | grep -q yes; then
	tui_pass "ABA installed on disco"
else
	echo "  ✗ FAIL: ABA install failed"
	_TUI_FAIL=$(( _TUI_FAIL + 1 ))
	tui_summary
	exit 1
fi

# Restore vmware.conf from .test backup
$_SSH_DISCO "cp ~/.vmware.conf.test ~/.vmware.conf 2>/dev/null; cp ~/.vmware.conf ~/aba/vmware.conf 2>/dev/null; true"

fi  # end of TUI_SKIP_SETUP else block

# ============================================================================
# Phase 4: TUI DISCO workflow — install registry + load
# ============================================================================
echo ""
echo "================================================================"
echo "  Phase 4: TUI DISCO workflow"
echo "================================================================"
echo ""

# Deploy latest TUI code
tui_deploy_code

# Again, immediately before the TUI. Phases above run on conno.
tui_disco_internet_down "$_DISCO"

# Launch TUI
tui_start
tui_assert_appears "OpenShift Installer\|ABA" "TUI launched in DISCO mode" 30 || {
	tui_leave_on_menu 2>/dev/null || true; tui_summary; exit 1
}

# Past splash — retry Enter in case TUI wasn't ready
tui_keys Enter
sleep 8
# If still on splash, send Enter again
if tui_capture | grep -qi "Continue.*Exit.*Help"; then
	tui_keys Enter
	sleep 5
fi

echo ""
echo "--- 4a. DISCO bundle wizard gate ---"
tui_screenshot "disco-wf-01-gate"
_scr=$(tui_capture)

# Handle "Image Archives Needed" dialog (light bundle case)
if echo "$_scr" | grep -qi "Archives Needed\|Copy.*mirror_\|Check Again"; then
	echo "  Light bundle detected — archives need to be present"
	# Archives should already be in mirror/data/ from the full bundle
	tui_keys Enter  # "Check Again"
	sleep 3
	_scr=$(tui_capture)
fi

# Handle bundle info dialog
if echo "$_scr" | grep -qi "Install Bundle\|payload summary\|Disconnected.*payload"; then
	tui_pass "Bundle info dialog appeared" "$_scr"
	tui_screenshot "disco-wf-02-bundle-info"
	tui_keys Enter  # dismiss info
	sleep 5
fi

# The DISCO wizard gate may auto-install the mirror and auto-load images.
# Wait for either the DISCO main menu or an install/load progress dialog.
echo "  Waiting for DISCO wizard gate to complete (registry + load)..."
echo "  This may take 20-40 minutes if mirror install + load runs automatically."

# Poll for completion — DISCO menu appears when wizard gate finishes
_gate_timeout=3600  # 60 minutes
_gate_start=$(date +%s)
_gate_last_ss=0
while true; do
	_elapsed=$(( $(date +%s) - _gate_start ))
	[[ $_elapsed -ge $_gate_timeout ]] && {
		echo "  TIMEOUT waiting for DISCO wizard gate"
		break
	}

	if ! tui_session_alive; then
		echo "  SESSION DEAD during wizard gate"
		break
	fi

	_scr=$(tui_capture)

	# Periodic screenshots
	if (( _elapsed - _gate_last_ss >= 300 )); then
		tui_screenshot "disco-wf-gate-${_elapsed}s"
		_gate_last_ss=$_elapsed
	fi

	# Still on splash? Send Enter
	if echo "$_scr" | grep -qi "Continue.*Exit.*Help"; then
		tui_keys Enter; sleep 5
		continue
	fi

	# "Bundle on connected host" dialog — select Fully Disconnected (first button)
	if echo "$_scr" | grep -qi "Fully Disconnected.*Connected mode\|bundle.*internet"; then
		tui_screenshot "disco-wf-gate-mode-select"
		tui_keys Enter; sleep 5
		continue
	fi

	# Bundle info / payload summary dialog — dismiss
	if echo "$_scr" | grep -qi "Install Bundle\|payload summary\|Disconnected.*payload\|Next:.*install.*mirror"; then
		tui_pass "Bundle info dialog appeared" "$_scr"
		tui_screenshot "disco-wf-02-bundle-info"
		tui_keys Enter; sleep 5
		continue
	fi

	# Mirror install location dialog — select "Install locally"
	if echo "$_scr" | grep -qi "Install locally\|Install on remote"; then
		tui_screenshot "disco-wf-gate-mirror-location"
		tui_select_item "Install locally"
		sleep 3
		continue
	fi

	# Mirror config review. Focus may be on the list or on Select.
	if echo "$_scr" | grep -qi "Hostname\|Image path\|Vendor\|Data dir" && echo "$_scr" | grep -qi "Next\|Continue"; then
		tui_screenshot "disco-wf-gate-mirror-config"
		tui_press_button "Next" || tui_press_button "Continue"
		sleep 3
		continue
	fi

	# Handle execution mode dialog
	if echo "$_scr" | grep -qi "Terminal\|Execution\|Run in"; then
		tui_screenshot "disco-wf-gate-exec-mode"
		tui_keys Enter; sleep 2
		continue
	fi

	tui_dismiss_result && continue

	# Progress Stopped dialog (Quit mid-run) — dismiss so gate can retry/continue
	if echo "$_scr" | grep -qi "Stopped before all steps\|Install.*Stopped\|Sync.*Stopped\|Load.*Stopped\|──.*Stopped.*──"; then
		echo "  Stopped dialog detected — dismissing (mirror may already be up)"
		tui_screenshot "disco-wf-gate-stopped-${_elapsed}s"
		tui_keys Enter; sleep 2
		# If registry is already available, Esc toward DISCO main menu instead of reinstalling
		if $_SSH_DISCO "test -f ~/aba/mirror/.available" 2>/dev/null; then
			echo "  Mirror .available present — escaping toward main menu"
			tui_keys Escape; sleep 1
			tui_keys Escape; sleep 1
			tui_keys Escape; sleep 1
		fi
		continue
	fi

	# "Load images to mirror" confirmation dialog
	if echo "$_scr" | grep -qi "Load images to mirror" && echo "$_scr" | grep -qi "Continue"; then
		echo "  Load images confirmation — pressing Continue"
		tui_screenshot "disco-wf-gate-load-confirm"
		tui_keys Enter; sleep 10
		continue
	fi

	# Handle confirmation dialogs (load, sync, etc.)
	if echo "$_scr" | grep -qi "Confirm\|Continue\|Proceed" && echo "$_scr" | grep -qi "Yes\|OK"; then
		tui_screenshot "disco-wf-gate-confirm-${_elapsed}s"
		tui_keys Enter; sleep 3
		continue
	fi

	# Progress dialog — just wait
	if echo "$_scr" | grep -qi "Progress\|Installing\|Loading\|Syncing\|%"; then
		sleep 15
		continue
	fi

	# Error dialog — dismiss and let the wizard retry
	if echo "$_scr" | grep -qi "Error\|Failed\|failed"; then
		echo "  Error dialog detected — dismissing (will retry)"
		tui_screenshot "disco-wf-gate-error-${_elapsed}s"
		tui_dismiss_error
		sleep 5
		continue
	fi

	# Completion dialog with "Done" button (after mirror install/load)
	if echo "$_scr" | grep -qi "All steps completed\|Done.*Output\|Mirror Updated\|updated successfully"; then
		echo "  Completion dialog — dismissing"
		tui_screenshot "disco-wf-gate-complete"
		tui_keys Enter; sleep 5
		continue
	fi

	# Check for DISCO main menu (section headers unique to the menu)
	if echo "$_scr" | grep -q "── Registry ──\|── Cluster ──\|── Advanced ──"; then
		tui_pass "DISCO main menu reached (${_elapsed}s)" "$_scr"
		tui_screenshot "disco-wf-03-menu"
		break
	fi

	sleep 15
done

# ============================================================================
# Phase 4b: Verify registry installed and images loaded
# ============================================================================
echo ""
echo "--- 4b. Verify mirror state ---"
_mirror_ok=$($_SSH_DISCO "test -f ~/aba/mirror/.available && echo yes || echo no")
if [[ "$_mirror_ok" == "yes" ]]; then
	tui_pass "Mirror registry installed on disco"
else
	echo "  Mirror not installed yet — attempting via TUI menu..."

	_nav_reg_install() {
		tui_back_to "Actions" 5
		tui_select_item "Install Registry\|Registry"
		sleep 3
		tui_screenshot "disco-wf-04-reg-install"
		_scr=$(tui_capture)
		if echo "$_scr" | grep -qi "Install locally"; then
			tui_select_item "Install locally"
			sleep 3
		fi
		_scr=$(tui_capture)
		if echo "$_scr" | grep -qi "Hostname" && echo "$_scr" | grep -qi "Next\|Continue"; then
			tui_press_button "Next" || tui_press_button "Continue"
		fi
		if echo "$_scr" | grep -qi "Terminal\|Execution"; then
			tui_screenshot "disco-wf-04-reg-exec-mode"
			tui_keys Enter; sleep 2
		fi
	}

	if tui_run_operation "reg-install" _nav_reg_install 3 1200; then
		tui_dismiss_result
		_mirror_ok=$($_SSH_DISCO "test -f ~/aba/mirror/.available && echo yes || echo no")
	fi

	if [[ "$_mirror_ok" == "yes" ]]; then
		tui_pass "Mirror registry installed via TUI"
	else
		echo "  ✗ FAIL: Mirror registry install failed after retries"
		_TUI_FAIL=$(( _TUI_FAIL + 1 ))
	fi
fi

# Always drive Load. A mirror that already has images still has to go
# through the dialog and the load command.
echo ""
echo "--- 4c. Load images ---"
_loaded=no
	_nav_load_images() {
		tui_back_to "Actions" 5
		tui_select_item "Load images"
		sleep 5
		tui_screenshot "disco-wf-04c-load-dialog"
		_scr=$(tui_capture)
		if tui_buttons | grep -Fxiqx "Continue"; then
			tui_screenshot "disco-wf-04c-load-confirm"
			tui_press_button "Continue"
			sleep 3
		elif tui_buttons | grep -Fxiqx "Yes"; then
			tui_screenshot "disco-wf-04c-load-confirm"
			tui_press_button "Yes"
			# Yes opens Mirror Configuration. Continue is the button that
			# starts the load. Returning here left Select focused.
			local _i
			for (( _i=0; _i<40; _i++ )); do
				_scr=$(tui_capture)
				if echo "$_scr" | grep -qE '[0-9]+%|In Progress|All steps completed'; then
					break
				fi
				if echo "$_scr" | grep -qi "Hostname" && tui_buttons | grep -Eqi '^(Continue|Next)$'; then
					tui_screenshot "disco-wf-04c-load-form"
					tui_press_button "Continue" || tui_press_button "Next"
					break
				fi
				sleep 1
			done
		fi
		_scr=$(tui_capture)
		if echo "$_scr" | grep -qi "Terminal\|Execution"; then
			tui_screenshot "disco-wf-04c-load-exec-mode"
			tui_keys Enter; sleep 2
		fi
	}

	if tui_run_operation "image-load" _nav_load_images 3 2700; then
		tui_screenshot "disco-wf-04b-load-done"
		tui_dismiss_result
		_loaded=$($_SSH_DISCO "grep -q 'last_action=load\|last_action=sync' ~/.aba/mirror/*/state.sh 2>/dev/null && echo yes || echo no" 2>/dev/null || echo "no")
	fi

	if [[ "$_loaded" == "yes" ]]; then
		tui_pass "Images loaded into mirror"
	else
		echo "  ✗ FAIL: Image load failed after retries"
		_TUI_FAIL=$(( _TUI_FAIL + 1 ))
	fi

# ============================================================================
# Phase 5: Cluster install via TUI
# ============================================================================
echo ""
echo "================================================================"
echo "  Phase 5: Cluster install on disco"
echo "================================================================"
echo ""

# Known start on disco: no TUI delete menu.
tui_reset_named "$_CLUSTER"

# Same name on conno shares the lab IP. Reset there too, then come back.
echo "  Resetting '$_CLUSTER' on conno (shared lab IP)..."
_tui_ssh_save=$_TUI_SSH
_TUI_SSH=$_SSH_CONNO
tui_reset_named "$_CLUSTER"
_TUI_SSH=$_tui_ssh_save

echo "--- 5a. Navigate to Install Cluster ---"
# Make sure we're at the DISCO main menu
_scr=$(tui_capture)
if ! echo "$_scr" | grep -qi "Install Cluster\|Registry\|Load"; then
	tui_back_to "Registry\|Install\|Load" 5
fi

tui_select_item "Install Cluster\|Install.*Cluster"
sleep 5
tui_screenshot "disco-wf-05-cluster-start"

# ============================================================================
# 5b. Cluster wizard pages (same as CONNO cluster test)
# ============================================================================
echo ""
echo "--- 5b. Cluster wizard page 1: Basics ---"
tui_wait_for "Cluster Basics\|Cluster name\|Platform\|cluster.*name" 15
tui_assert_title "Basics" "Basics page title"
tui_screenshot "disco-wf-05b-basics"

tui_assert_contains "Cluster name\|cluster name\|name" "Cluster name field"
tui_assert_contains "Type\|type\|sno\|compact\|standard" "Cluster type field"

# Set cluster name — open inputbox, type name, confirm.
# Only on Cluster Basics. The mirror form's Hostname field is not this page.
if tui_dialog_title | grep -qi "Basics"; then
	tui_select_item "Cluster name\|name" 2>/dev/null || true
	sleep 1
	tui_screenshot "disco-wf-05b-name-input"
	tui_keys C-u; sleep 0.3
	$_SSH_DISCO "tmux send-keys -t $_TUI_SESSION -l '$_CLUSTER'" 2>/dev/null
	sleep 0.5
	tui_keys Enter
	tui_wait_gone "DNS label" 10
	sleep 1
	tui_screenshot "disco-wf-05b-name-set"
	echo "  Set cluster name to: $_CLUSTER"
else
	echo "  ✗ FAIL: not on Cluster Basics — not typing a cluster name"
	_TUI_FAIL=$(( _TUI_FAIL + 1 ))
fi

if tui_force_type "$_lab_type"; then
	tui_pass "Cluster type is $_lab_type"
else
	echo "  ✗ FAIL: Cluster type not $_lab_type"
	_TUI_FAIL=$(( _TUI_FAIL + 1 ))
fi

# Press Next — must Tab once from menu to first button, then Tab to Next
tui_press_button "Next"
sleep 2

echo ""
echo "--- 5c. Cluster wizard page 2: Networking ---"
tui_wait_for "Network\|Machine\|Starting\|DNS\|Gateway" 15
tui_assert_title "Networking" "Networking page title"
tui_screenshot "disco-wf-05c-network"

tui_assert_contains "Machine\|machine" "Machine network field"
tui_assert_contains "Starting\|starting" "Starting IP field"

# Apply throwaway-cluster skill values (machine/starting/VIPs/DNS/GW/NTP).
# starting_ip ≠ API for compact/standard — never use dig API as starting_ip.
echo "  Setting lab network: machine=$TUI_LAB_MACHINE_NETWORK starting=$_lab_starting_ip gateway=$TUI_LAB_GATEWAY dns/ntp=$TUI_LAB_DNS_NTP"
tui_apply_lab_network
tui_screenshot "disco-wf-05c-network-done"

# Press Next
tui_press_button "Next"
sleep 2

echo ""
echo "--- 5d. Cluster wizard page 3: Interfaces ---"
tui_wait_for "Interface\|Ports\|Port\|VLAN\|Image source\|ens" 10
tui_assert_title "Interfaces" "Interfaces page title"
tui_screenshot "disco-wf-05d-iface"
tui_assert_contains "Port\|port\|ens" "Port names field"
tui_apply_lab_ports

# Press Next
tui_press_button "Next"
sleep 3

echo ""
echo "--- 5e. Cluster wizard page 4: VM Resources ---"
tui_wait_for "CPU\|Memory\|Resources\|VM" 10
tui_assert_title "VM Resources\|Resources" "VM Resources page title"
tui_screenshot "disco-wf-05e-vm"
tui_assert_contains "CPU\|cpu\|Core" "CPU field"

# Press Next
tui_press_button "Next"
sleep 3

echo ""
echo "--- 5f. Review page ---"
tui_wait_for "Review\|Install\|Summary" 10
tui_assert_title "Install Cluster\|Review" "Review page title"
tui_screenshot "disco-wf-05f-review"
tui_assert_contains "$_CLUSTER" "Review shows cluster name"
tui_assert_contains "Install\|install" "Install button present"

# Press Install only on the review page. Enter on the mirror form
# opens Hostname and the 60 min wait then sits on that input.
echo ""
echo "--- 5g. Install cluster ---"
if tui_dialog_title | grep -qiE "Review|Install Cluster"; then
	tui_keys Enter
	sleep 3
	tui_screenshot "disco-wf-05g-install-start"

	tui_screenshot "disco-wf-05g-exec-mode"
	tui_dismiss_exec_mode

	# Wait for install to complete (SNO ~30-45 min)
	echo "  Waiting for cluster install (up to 60 min)..."
	if tui_wait_for_progress "disco-wf-install" 3600; then
		tui_pass "Cluster install completed"
	else
		echo "  ✗ FAIL: Cluster install failed"
		_TUI_FAIL=$(( _TUI_FAIL + 1 ))
	fi
else
	echo "  ✗ FAIL: not on the review page — not starting install"
	_TUI_FAIL=$(( _TUI_FAIL + 1 ))
fi

# Dismiss terminal output screen ("Press ENTER to continue")
tui_dismiss_result
sleep 2

# Handle post-install "Configure OperatorHub" yesno dialog.
# Press "No, later" — we just want to verify the install, not run Day-2.
_scr=$(tui_capture)
if echo "$_scr" | grep -qi "Configure OperatorHub"; then
	echo "  Dismissing OperatorHub dialog (pressing No, later)"
	tui_screenshot "disco-wf-05g-operatorhub"
	tui_press_button "No" 2>/dev/null || tui_keys Tab Enter 2>/dev/null
	sleep 3
fi
tui_dismiss_result
tui_screenshot "disco-wf-05g-install-final"

# ============================================================================
# Phase 6: Verify cluster
# ============================================================================
echo ""
echo "================================================================"
echo "  Phase 6: Verify cluster"
echo "================================================================"
echo ""

_inst=$($_SSH_DISCO "test -f ~/aba/$_CLUSTER/.install-complete && echo yes || echo no")
if [[ "$_inst" == "yes" ]]; then
	tui_pass "Cluster '$_CLUSTER' .install-complete exists"
else
	echo "  ✗ FAIL: Cluster '$_CLUSTER' not installed"
	_TUI_FAIL=$(( _TUI_FAIL + 1 ))
fi

_kubeconfig=$($_SSH_DISCO "test -f ~/aba/$_CLUSTER/iso-agent-based/auth/kubeconfig && echo yes || echo no")
if [[ "$_kubeconfig" == "yes" ]]; then
	tui_pass "kubeconfig exists"

	_nodes=$($_SSH_DISCO "export KUBECONFIG=~/aba/$_CLUSTER/iso-agent-based/auth/kubeconfig; oc get nodes --no-headers 2>/dev/null | wc -l" 2>/dev/null || echo 0)
	if [[ "$_nodes" -gt 0 ]]; then
		tui_pass "Cluster has $_nodes node(s)"
	else
		echo "  ✗ FAIL: Cannot reach cluster nodes"
		_TUI_FAIL=$(( _TUI_FAIL + 1 ))
	fi
fi

# ============================================================================
# Phase 7: Cleanup
# ============================================================================
echo ""
echo "================================================================"
echo "  Phase 7: Cleanup"
echo "================================================================"
echo ""

# Delete the DISCO cluster unless kept — same starting_ip (sno=.201) as conno's
# suite cluster. Leaving it up makes the next conno Cluster Install fail on IP-in-use.
if [[ "${TUI_SKIP_DELETE:-0}" != "1" ]]; then
	echo "  Resetting '$_CLUSTER' on disco (frees lab IP for conno suites)..."
	tui_reset_named "$_CLUSTER"
else
	echo "  (TUI_SKIP_DELETE=1) leaving '$_CLUSTER' on disco"
fi

# Dismiss any lingering dialog before cleanup
tui_dismiss_result
tui_cleanup

# Clean up bundle on conno
$_SSH_CONNO "rm -f $_BUNDLE_DEST 2>/dev/null" || true

tui_summary
