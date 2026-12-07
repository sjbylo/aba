#!/bin/bash
# Test: TUI cluster install wizard page navigation
# Exercises all 4 wizard pages (Basics, Network, Interfaces, VM Resources)
# plus the review page — without executing the install.
# Non-destructive: always cancels before executing.

cd "$(dirname "$0")/../.."
source test/func/tui-test-lib.sh

echo "=== TUI Cluster Wizard Page Test ==="
echo "  Host: $_TUI_HOST"
echo ""

# One Next, then wait. A second Next is sent only if the title never
# changes. An extra Next queued early skips the page we are waiting for.
_tui_next_until() {
	local pattern="$1"
	local attempt=0
	local before scr title i
	while [ "$attempt" -lt 3 ]; do
		before=$(tui_dialog_title)
		tui_press_button "Next" 2>/dev/null || { tui_keys Tab; sleep 0.3; tui_keys Enter; }
		i=0
		while [ "$i" -lt 12 ]; do
			sleep 1
			scr=$(tui_capture)
			if echo "$scr" | grep -qi "Ports cannot be empty"; then
				tui_keys Enter
				sleep 1
				return 1
			fi
			if echo "$scr" | grep -qi "$pattern"; then
				return 0
			fi
			title=$(tui_dialog_title)
			if [ -n "$before" ] && [ -n "$title" ] && [ "$title" != "$before" ]; then
				return 1
			fi
			i=$(( i + 1 ))
		done
		attempt=$(( attempt + 1 ))
	done
	return 1
}

tui_deploy_code
echo ""

# Fresh wipe leaves no registry — install before opening the wizard.
tui_ensure_mirror_installed || { tui_summary; exit 1; }
echo ""

# ============================================================================
tui_start_to_menu || { tui_summary; exit 1; }

# ============================================================================
# 1. Enter cluster install flow
# ============================================================================
echo ""
echo "--- 1. Enter cluster install ---"
tui_select_item "Install Cluster"
sleep 3
tui_screenshot "cp-01-entry"

# Handle gates: "Mirror Required", "Mirror Stopped", "Cluster Already Installed"
_scr=$(tui_capture)

# Mirror stopped — prefer CLI start (TUI Start can report success while :8443 is still down)
if echo "$_scr" | grep -qi "Mirror Stopped\|mirror.*stopped\|registry.*stopped"; then
	echo "  Mirror is stopped — ensuring via CLI..."
	tui_keys Enter; sleep 1  # dismiss the dialog
	tui_back_to "Actions" 5 || true
	if tui_ensure_mirror_installed; then
		tui_pass "Mirror running after CLI ensure"
	else
		echo "  ✗ FAIL: Mirror start failed — cluster pages need a running mirror"
		_TUI_FAIL=$(( _TUI_FAIL + 1 ))
		tui_cleanup
		tui_summary
		exit 1
	fi
	# Retry Install Cluster
	tui_select_item "Install Cluster"
	sleep 3
	_scr=$(tui_capture)
	if echo "$_scr" | grep -qi "Mirror Stopped\|mirror.*stopped\|registry.*stopped"; then
		echo "  ✗ FAIL: Mirror still stopped after start attempt"
		_TUI_FAIL=$(( _TUI_FAIL + 1 ))
		tui_keys Enter; sleep 1
		tui_cleanup
		tui_summary
		exit 1
	fi
fi

# Release Image Missing — the mirror is installed but empty. Sync Now is
# the Yes button. That opens a second dialog, "Continue?", which is what
# actually starts the sync. The wizard pages below are the test.
if echo "$_scr" | grep -qi "Release Image Missing\|no release images\|release.*missing"; then
	echo "  Mirror has no release images — syncing so the wizard opens"
	tui_keys Enter
	if ! tui_wait_for "Continue?" 30; then
		echo "  ✗ FAIL: sync confirm dialog did not appear"
		_TUI_FAIL=$(( _TUI_FAIL + 1 ))
		tui_cleanup
		tui_summary
		exit 1
	fi
	tui_press_button "Continue" || tui_keys Enter
	if ! tui_wait_for_progress "cp-sync" 3600; then
		echo "  ✗ FAIL: sync did not finish — cluster pages need release images"
		_TUI_FAIL=$(( _TUI_FAIL + 1 ))
		tui_cleanup
		tui_summary
		exit 1
	fi
	tui_dismiss_result 2>/dev/null || true
	# Done closes the gauge. With no cluster, the TUI then shows
	# "Mirror Updated" and only opens the wizard after OK.
	_cp_i=0
	while [ "$_cp_i" -lt 15 ]; do
		_scr=$(tui_capture)
		if echo "$_scr" | grep -qi "Cluster Name\|Base domain\|Cluster – Basics"; then
			break
		fi
		if echo "$_scr" | grep -qi "Run Day-2 now"; then
			tui_press_button "Later" 2>/dev/null || { tui_keys Tab; sleep 0.3; tui_keys Enter; }
		elif echo "$_scr" | grep -qi "Mirror Updated\|updated successfully"; then
			tui_keys Enter
		fi
		sleep 2
		_cp_i=$(( _cp_i + 1 ))
	done
	_scr=$(tui_capture)
fi

if echo "$_scr" | grep -qi "Mirror Required\|No mirror.*installed\|mirror.*required"; then
	echo "  Mirror Required dialog — installing via CLI, then retrying..."
	tui_press_button "Back" 2>/dev/null || tui_keys Escape
	sleep 1
	tui_back_to "Actions" 5 || true
	if tui_ensure_mirror_installed; then
		tui_select_item "Install Cluster"
		sleep 3
		_scr=$(tui_capture)
		tui_screenshot "cp-01-entry-after-mirror"
	else
		echo "  ✗ FAIL: Mirror Required — install a mirror before cluster pages"
		_TUI_FAIL=$(( _TUI_FAIL + 1 ))
		tui_cleanup
		tui_summary
		exit 1
	fi
fi

if echo "$_scr" | grep -qi "already installed\|Cluster Already"; then
	tui_pass "Cluster already installed dialog appeared" "$_scr"
	# Press "New Cluster" to create a new one
	tui_press_button "New Cluster" 2>/dev/null || tui_keys Enter
	sleep 2
fi

# Platform config gate (may ask to configure VMware/KVM)
_scr=$(tui_capture)
if echo "$_scr" | grep -qi "Platform.*not configured\|vmware.conf\|kvm.conf\|Configure.*Platform"; then
	tui_pass "Platform config gate appeared" "$_scr"
	# The platform config form may appear — cancel it
	tui_keys Escape; sleep 1
	tui_keys Escape; sleep 1
fi

# ============================================================================
# 2. Page 1: Basics
# ============================================================================
echo ""
echo "--- 2. Page 1: Basics ---"
# Wait for the basics page to appear
sleep 3
tui_screenshot "cp-02-basics"

_scr=$(tui_capture)
if echo "$_scr" | grep -qi "Cluster Name\|cluster type\|Domain\|Workers"; then
	tui_pass "Basics page appeared" "$_scr"
	tui_assert_title "Basics" "Basics page title"

	# Check basics page fields
	tui_assert_contains "Cluster Name\|Name" "Cluster Name field"
	tui_assert_contains "Domain\|domain" "Domain field"
	tui_assert_contains "Cluster type\|Type\|sno\|compact\|standard" "Cluster type field"

	# Check for platform info
	if echo "$_scr" | grep -qi "vmw\|VMware\|kvm\|Bare Metal"; then
		tui_pass "Platform info visible" "$_scr"
	fi

	# Discover page items
	echo "  Basics page items:"
	tui_menu_items | while IFS=$'\t' read -r key label; do
		echo "    [$key] $label"
	done

	# Check for Next button
	_btns=$(tui_buttons)
	if echo "$_btns" | grep -qi "Next"; then
		tui_pass "Next button present"
	fi

	# Press Next to go to Page 2
	_tui_next_until "Machine network" || true
else
	echo "  ✗ FAIL: Basics page not visible"
	_TUI_FAIL=$(( _TUI_FAIL + 1 ))
	tui_leave_on_menu 2>/dev/null || true; tui_summary; exit 1
fi

# ============================================================================
# 3. Page 2: Network
# ============================================================================
echo ""
echo "--- 3. Page 2: Network ---"
tui_screenshot "cp-03-network"

_scr=$(tui_capture)
if echo "$_scr" | grep -qi "Network\|CIDR\|Subnet\|DNS\|Gateway\|API VIP\|Starting IP"; then
	tui_pass "Network page appeared" "$_scr"
	tui_assert_title "Networking" "Networking page title"

	# Check network page fields
	tui_assert_contains "Subnet\|CIDR\|Machine Network" "Subnet/CIDR field"
	tui_assert_contains "DNS" "DNS field"
	tui_assert_contains "Gateway\|Next hop\|next_hop" "Gateway field"

	# Check for VIP fields (only for compact/standard, not SNO)
	if echo "$_scr" | grep -qi "API VIP\|api_vip"; then
		tui_pass "API VIP field present" "$_scr"
	fi
	if echo "$_scr" | grep -qi "Ingress VIP\|ingress_vip"; then
		tui_pass "Ingress VIP field present" "$_scr"
	fi

	# Discover page items
	echo "  Network page items:"
	tui_menu_items | while IFS=$'\t' read -r key label; do
		echo "    [$key] $label"
	done

	# Press Next to go to Page 3
	_tui_next_until "Cluster – Interfaces" || true
else
	echo "  ✗ FAIL: Network page unclear (may have auto-skipped)"
	_TUI_FAIL=$(( _TUI_FAIL + 1 ))
fi

# ============================================================================
# 4. Page 3: Interfaces
# ============================================================================
echo ""
echo "--- 4. Page 3: Interfaces ---"
tui_screenshot "cp-04-iface"

_scr=$(tui_capture)
if echo "$_scr" | grep -qi "Ports:\|Image source\|Cluster – Interfaces"; then
	tui_pass "Interfaces page appeared" "$_scr"
	tui_assert_title "Interfaces" "Interfaces page title"

	# Check interface fields
	tui_assert_contains "NIC\|Port\|Interface\|ens\|enp" "NIC/Port field"

	# Check for MAC address fields
	if echo "$_scr" | grep -qi "MAC"; then
		tui_pass "MAC address field present" "$_scr"
	fi

	# Discover page items
	echo "  Interfaces page items:"
	tui_menu_items | while IFS=$'\t' read -r key label; do
		echo "    [$key] $label"
	done

	# Next refuses an empty port list. Put a lab port in first.
	tui_apply_lab_ports || true
	_tui_next_until "VM Resources" || true
else
	echo "  ✗ FAIL: Interfaces page unclear"
	_TUI_FAIL=$(( _TUI_FAIL + 1 ))
fi

# ============================================================================
# 5. Page 4: VM Resources (only for VMware/KVM)
# ============================================================================
echo ""
echo "--- 5. Page 4: VM Resources ---"
tui_screenshot "cp-05-vm"

_scr=$(tui_capture)
if echo "$_scr" | grep -qi "VM Resources\|CPU\|Memory\|Disk\|vCPU\|RAM"; then
	tui_pass "VM Resources page appeared" "$_scr"
	tui_assert_title "VM Resources" "VM Resources page title"

	# Check VM resource fields
	tui_assert_contains "CPU\|vCPU" "CPU field"
	tui_assert_contains "Memory\|RAM\|MiB\|GiB" "Memory field"
	tui_assert_contains "Disk\|Storage\|GB" "Disk field"

	# Check for master/worker separation
	if echo "$_scr" | grep -qi "Master\|master\|Control"; then
		tui_pass "Master resources section present" "$_scr"
	fi

	# Discover page items
	echo "  VM Resources page items:"
	tui_menu_items | while IFS=$'\t' read -r key label; do
		echo "    [$key] $label"
	done

	# Press Next to go to review
	_tui_next_until "Install Cluster" || true
elif echo "$_scr" | grep -qi "Review\|Summary\|Install\|Confirm"; then
	tui_pass "VM Resources page skipped (bare metal path)" "$_scr"
fi

# ============================================================================
# 6. Page 5: Review page
# ============================================================================
echo ""
echo "--- 6. Review page ---"
tui_screenshot "cp-06-review"

_scr=$(tui_capture)
if echo "$_scr" | grep -qi "Review\|Summary\|Install\|Confirm\|cluster.conf"; then
	tui_pass "Review page appeared" "$_scr"
	tui_assert_title "Install Cluster" "Review page title"

	# Check review contains key config items
	if echo "$_scr" | grep -qi "cluster_name\|Cluster Name\|Name:"; then
		tui_pass "Review shows cluster name" "$_scr"
	fi
	if echo "$_scr" | grep -qi "domain\|Domain"; then
		tui_pass "Review shows domain" "$_scr"
	fi

	# Check for Back and Install buttons
	_btns=$(tui_buttons)
	echo "  Review buttons: $_btns"

	# Press Back or Cancel — do NOT press Install
	if echo "$_btns" | grep -qi "Back"; then
		tui_pass "Back button available on review"
		tui_press_button "Back"
		sleep 1
	else
		tui_keys Escape; sleep 1
	fi
else
	echo "  ✗ FAIL: Review page not visible (may depend on wizard state)"
	_TUI_FAIL=$(( _TUI_FAIL + 1 ))
fi

# ============================================================================
# 7. Navigate back through pages (test Back button)
# ============================================================================
echo ""
echo "--- 7. Back navigation ---"
_scr=$(tui_capture)
if echo "$_scr" | grep -qi "VM Resources\|Interface\|Network\|Basics\|Cluster"; then
	tui_pass "Back navigation returned to a wizard page" "$_scr"
fi

# ESC on any wizard page returns to the main menu. Read the pane first and
# stop when Actions is already there. Another Escape from that menu opens
# Confirm Exit, and Escape on that dialog quits.
for _i in 1 2 3 4 5 6 7 8; do
	if ! tui_session_alive; then
		break
	fi
	_scr=$(tui_capture)
	if echo "$_scr" | grep -qi "Actions"; then
		break
	fi
	# Dismiss any "Cancel wizard?" confirmation
	if echo "$_scr" | grep -qi "cancel\|discard\|sure\|abort"; then
		tui_keys Enter
		sleep 0.5
		continue
	fi
	tui_keys Escape
	# The menu redraws after the wizard closes. Wait for it so the next
	# pass does not send Escape into a blank pane.
	if tui_wait_for "Actions" 5; then
		break
	fi
done
sleep 1

# ============================================================================
# 8. Verify we're back at main menu
# ============================================================================
echo ""
echo "--- 8. Return to main menu ---"
tui_back_to "Actions" 10
tui_assert_contains "Actions" "Back at main menu after wizard cancel"

# ============================================================================
# 9. Cleanup
# ============================================================================
echo ""
echo "--- 9. Cleanup ---"
tui_cleanup
tui_summary
