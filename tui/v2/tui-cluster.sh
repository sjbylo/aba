#!/usr/bin/env bash
# =============================================================================
# TUI v2 — Cluster Operations (configure, install, monitor, day2)
# =============================================================================
# NEW code — not in v1. Implements the 4-page cluster configuration wizard.
#
# Design decisions:
#   - All 4 pages use MENU-STYLE (not --form). In dialog --form, the Tab key
#     moves to buttons instead of the next field, causing users to accidentally
#     advance pages. Menu-style: user selects a row, edits in a focused inputbox,
#     then returns to the menu. Consistent with Basics and Interfaces pages.
#   - Button layout: Select | Next | Back | Help (page 1).
#     Page 1 Help shows comprehensive wizard help. ESC exits wizard to main menu.
#     Tab order from menu area: Tab→Extra(Next), Tab Tab→Cancel(Back).
#     Empirically verified on dialog 1.3 (RHEL 9). See plan appendix A.25.
#   - Fixed menu dimensions (width + menu-height) on pages where items appear/
#     disappear (e.g. Basics: "Worker count" shows only for standard). Prevents
#     dialog resize flicker when toggling cluster type.
#   - Base domain pre-filled from aba.conf but editable per-cluster. Passed as
#     --base-domain flag to "aba cluster" command.
#   - VM Resources page (page 4) only shown for vmw/kvm platforms, skipped for bm.
#   - Values pre-filled from aba.conf vars, then get_*() auto-detect functions,
#     then smart guesses (e.g. VIPs from DNS, starting IP from machine network).
#
# Usage: source tui/v2/tui-cluster.sh

# --- BASH_SOURCE guard ---
if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
	echo "This file should be sourced, not executed directly."
	exit 1
fi

# =============================================================================
# Persistent cluster wizard state (survives Back → re-entry)
# =============================================================================
_CL_STATE_INIT=false
_cl_name=""
_cl_domain=""
_cl_type=""
_cl_workers=""
_cl_network=""
_cl_starting_ip=""
_cl_api_vip=""
_cl_ingress_vip=""
_cl_dns=""
_cl_gateway=""
_cl_ntp=""
_cl_ports=""
_cl_vlan=""
_cl_connection=""
_cl_ssh_key="~/.ssh/id_rsa"
_cl_macs=""
_cl_master_cpu=""
_cl_master_mem=""
_cl_worker_cpu=""
_cl_worker_mem=""
_cl_disk=""
_cl_mac_template=""
_cl_platform=""

# =============================================================================
# Cluster config persistence helpers
# =============================================================================

# Load wizard variables from an existing cluster.conf
_cluster_load_conf() {
	local conf="$1"
	[[ ! -f "$conf" ]] && return 1

	local key val _nm="" _nw=""

	# Parse key=value pairs (strip comments and whitespace)
	while IFS= read -r line; do
		# Skip comments and empty lines
		[[ "$line" =~ ^[[:space:]]*# ]] && continue
		[[ -z "${line// /}" ]] && continue            # skip blank lines (spaces only)
		# Extract key=value (strip inline comments)
		key="${line%%=*}"                             # everything before first '='
		val="${line#*=}"                              # everything after first '='
		val="${val%%#*}"                              # strip inline comment
		# Trim whitespace
		key="${key#"${key%%[![:space:]]*}"}"; key="${key%"${key##*[![:space:]]}"}"  # trim key
		val="${val#"${val%%[![:space:]]*}"}"; val="${val%"${val##*[![:space:]]}"}"  # trim val
		[[ -z "$key" ]] && continue

		case "$key" in
			cluster_name)     cl_name="$val" ;;
			base_domain)      cl_domain="$val" ;;
			machine_network)  cl_network="$val" ;;
			prefix_length)    [[ -n "$val" && "$cl_network" != */* ]] && cl_network="${cl_network}/${val}" ;;
			starting_ip)      cl_starting_ip="$val" ;;
			api_vip)          cl_api_vip="$val" ;;
			ingress_vip)      cl_ingress_vip="$val" ;;
			dns_servers)      cl_dns="$val" ;;
			next_hop_address) cl_gateway="$val" ;;
			ntp_servers)      cl_ntp="$val" ;;
			ports)            cl_ports="$val" ;;
			vlan)             cl_vlan="$val" ;;
			image_source)     cl_connection="$val" ;;
			mac_prefix)       cl_mac_template="$val" ;;
			num_masters)      _nm="$val" ;;
			num_workers)      _nw="$val" ;;
			master_cpu_count) cl_master_cpu="$val" ;;
			master_mem)       cl_master_mem="$val" ;;
			worker_cpu_count) cl_worker_cpu="$val" ;;
			worker_mem)       cl_worker_mem="$val" ;;
			data_disk)        cl_disk="$val" ;;
			ssh_key_file)     cl_ssh_key="$val" ;;
		esac
	done < "$conf"

	# Derive cluster type from num_masters/num_workers
	_nm="${_nm:-1}"; _nw="${_nw:-0}"
	if [[ "$_nm" -eq 1 && "$_nw" -eq 0 ]]; then
		cl_type="sno"
	elif [[ "$_nm" -ge 3 && "$_nw" -eq 0 ]]; then
		cl_type="compact"
	elif [[ "$_nm" -ge 3 && "$_nw" -gt 0 ]]; then
		cl_type="standard"
		cl_workers="$_nw"
	fi

	# Load macs.conf if it exists alongside cluster.conf
	local _macs_file="${conf%/*}/macs.conf"        # dir of cluster.conf + /macs.conf
	if [[ -f "$_macs_file" ]]; then
		cl_macs="$(< "$_macs_file")"
	fi

	return 0
}

# Replace macs.conf with the list the user just confirmed.
# An empty list truncates the file: Save anyway on a blank editor means
# "this file should now be empty", not "leave the previous lines alone".
_write_cluster_macs() {
	local _f="$ABA_ROOT/$cl_name/macs.conf"
	mkdir -p "${_f%/*}"
	if [[ -n "${cl_macs:-}" ]]; then
		printf '%s\n' "$cl_macs" > "$_f"
	else
		: > "$_f"
	fi
	tui_log "Wrote $_f"
}

# Write current wizard values back to cluster.conf (the single source of truth).
# Called after every page transition so changes persist across re-entries and crashes.
_persist_cluster_draft() {
	local _conf="$ABA_ROOT/$cl_name/cluster.conf"
	[[ ! -f "$_conf" ]] && return 0

	replace-value-conf -q -n cluster_name     -v "$cl_name"        -f "$_conf"
	replace-value-conf -q -n base_domain      -v "$cl_domain"      -f "$_conf"
	replace-value-conf -q -n machine_network  -v "$cl_network"     -f "$_conf"
	replace-value-conf -q -n starting_ip      -v "$cl_starting_ip" -f "$_conf"
	# SNO doesn't use VIPs — clear them to avoid warnings
	if [[ "$cl_type" == "sno" ]]; then
		cl_api_vip=""
		cl_ingress_vip=""
	fi
	replace-value-conf -q -n api_vip          -v "$cl_api_vip"     -f "$_conf"
	replace-value-conf -q -n ingress_vip      -v "$cl_ingress_vip" -f "$_conf"
	replace-value-conf -q -n dns_servers      -v "$cl_dns"         -f "$_conf"
	replace-value-conf -q -n next_hop_address -v "$cl_gateway"     -f "$_conf"
	replace-value-conf -q -n ntp_servers      -v "$cl_ntp"         -f "$_conf"
	replace-value-conf -q -n ports            -v "$cl_ports"       -f "$_conf"
	replace-value-conf -q -n vlan             -v "$cl_vlan"        -f "$_conf"
	replace-value-conf -q -n ssh_key_file     -v "$cl_ssh_key"     -f "$_conf"
	replace-value-conf -q -n mac_prefix       -v "$cl_mac_template" -f "$_conf"
	replace-value-conf -q -n master_cpu_count -v "$cl_master_cpu"  -f "$_conf"
	replace-value-conf -q -n master_mem       -v "$cl_master_mem"  -f "$_conf"
	replace-value-conf -q -n worker_cpu_count -v "$cl_worker_cpu"  -f "$_conf"
	replace-value-conf -q -n worker_mem       -v "$cl_worker_mem"  -f "$_conf"
	replace-value-conf -q -n data_disk        -v "$cl_disk"        -f "$_conf"

	replace-value-conf -q -n image_source     -v "${cl_connection:-mirror}" -f "$_conf"

	# Derive num_masters/num_workers from type
	case "$cl_type" in
		sno)      replace-value-conf -q -n num_masters -v 1 -f "$_conf"
		          replace-value-conf -q -n num_workers -v 0 -f "$_conf" ;;
		compact)  replace-value-conf -q -n num_masters -v 3 -f "$_conf"
		          replace-value-conf -q -n num_workers -v 0 -f "$_conf" ;;
		standard) replace-value-conf -q -n num_masters -v 3 -f "$_conf"
		          replace-value-conf -q -n num_workers -v "$cl_workers" -f "$_conf" ;;
	esac

	tui_log "Persisted wizard values to $_conf"

	# Persist macs.conf for bare-metal (not stored in cluster.conf)
	if [[ "${cl_platform:-}" == "bm" && -n "${cl_macs:-}" ]]; then
		echo "$cl_macs" > "$ABA_ROOT/$cl_name/macs.conf"
		tui_log "Persisted macs.conf for '$cl_name'"
	fi
}

# Generate a preliminary cluster.conf via aba core to get real defaults.
# Called after page 1 (Basics) completes. If the config already exists,
# just loads it. The file is the single source of truth — _persist_cluster_draft
# writes user changes back after every page.
_cluster_generate_defaults() {
	local _conf="$ABA_ROOT/$cl_name/cluster.conf"
	local _was_new=false
	[[ ! -f "$_conf" ]] && _was_new=true

	# Always call core -- handles both new and existing cluster.conf.
	# For new: renders from template with auto-detected values.
	# For existing: fills empty network fields from aba.conf.
	local _cmd="aba cluster --name $cl_name --type $cl_type --platform $cl_platform --step cluster.conf --yes"
	[[ -n "$cl_domain" ]] && _cmd+=" --domain $cl_domain"
	tui_log "Generating/refreshing defaults: $_cmd"

	# Run it (fast ~2s) — fully detached from TUI's terminal/dialog
	local _gen_rc=0
	(cd "$ABA_ROOT" && eval "$_cmd") </dev/null >>"$_TUI_LOG_FILE" 2>&1 || _gen_rc=$?
	if [[ $_gen_rc -ne 0 ]]; then
		tui_log "ERROR: Failed to generate cluster.conf (rc=$_gen_rc)"
		dlg --backtitle "$(ui_backtitle)" --msgbox \
			"Failed to generate cluster configuration (exit code $_gen_rc).\n\nCheck the TUI log for details:\n  $_TUI_LOG_FILE\n\nYou may need to fix aba.conf or platform configuration." 0 0 || true
		return 1
	fi

	# Only reload for newly created files — for existing files, user's
	# in-memory values are authoritative (avoids discarding page-1 edits)
	if [[ "$_was_new" == "true" && -f "$_conf" ]]; then
		_cluster_load_conf "$_conf"
		tui_log "Loaded newly-created cluster.conf for '$cl_name'"
	fi
}

# Gate: check platform config when leaving Basics page (vmw/kvm only)
_gate_platform_config() {
	[[ "$cl_platform" == "bm" ]] && return 0

	local conf_name conf_path cached_path plat_label
	case "$cl_platform" in
		vmw)
			conf_name="vmware.conf"
			plat_label="VMware/ESXi"
			;;
		kvm)
			conf_name="kvm.conf"
			plat_label="KVM/libvirt"
			;;
		*) return 0 ;;
	esac

	conf_path="$ABA_ROOT/$conf_name"
	cached_path="$HOME/.$conf_name"

	# Already configured? (check ABA root, then cached in home)
	if [[ -s "$conf_path" ]]; then
		return 0
	fi

	# Try to reuse cached config from ~/.vmware.conf or ~/.kvm.conf
	if [[ -s "$cached_path" ]]; then
		local cached_info=""
		if [[ "$cl_platform" == "vmw" ]]; then
			cached_info=$(source "$cached_path" 2>/dev/null && echo "$GOVC_URL")
		else
			cached_info=$(source "$cached_path" 2>/dev/null && echo "$LIBVIRT_URI")
		fi

		dlg --backtitle "$(ui_backtitle)" --title "$plat_label Configuration" \
			--yes-label "Use Existing" \
			--no-label "Configure New" \
			--extra-button --extra-label "$TUI2_BTN_SKIP" \
			--yesno "\nA previous $plat_label configuration was found:\n\n  ${cached_info:-$cached_path}\n\nUse this configuration or create a new one?" 0 0
		local rc=$?
		case "$rc" in
			0)
				cp "$cached_path" "$conf_path"
				tui_log "Reused cached $conf_name from $cached_path"
				return 0
				;;
			1)
				_configure_platform_file "$conf_name" "$plat_label" || return 1
				return 0
				;;
			3)
				tui_log "Skipped $conf_name configuration (will be required at install time)"
				return 0
				;;
			255)
				return 1
				;;
		esac
	fi

	# No cached config — prompt to configure or skip
	dlg --backtitle "$(ui_backtitle)" --title "$plat_label Configuration" \
		--yes-label "Configure Now" \
		--no-label "$TUI2_BTN_SKIP" \
		--yesno "\nPlatform is set to $cl_platform but $conf_name is not configured.\n\nConfigure now or skip? (Required before install.)" 0 0
	local rc=$?
	case "$rc" in
		0)
			# If user cancels inside config form, return 1 to stay on page 1
			_configure_platform_file "$conf_name" "$plat_label" || return 1
			return 0
			;;
		*)
			tui_log "Skipped $conf_name configuration"
			return 0
			;;
	esac
}

# Route to the appropriate platform config form
_configure_platform_file() {
	local conf_name="$1" plat_label="$2"

	case "$conf_name" in
		vmware.conf) _configure_vmw_form ;;
		kvm.conf)    _configure_kvm_form ;;
	esac
}

# VMware config form — menu with one row per GOVC_* field
_configure_vmw_form() {
	local conf_path="$ABA_ROOT/vmware.conf"

	# Populate from home cache or template if missing
	if [[ ! -s "$conf_path" ]]; then
		if [[ -s "$HOME/.vmware.conf" ]]; then
			cp "$HOME/.vmware.conf" "$conf_path"
		else
			cp "$ABA_ROOT/templates/vmware.conf" "$conf_path"
		fi
	fi

	# Load current values
	local v_url="" v_user="" v_pass="" v_datastore="" v_network=""
	local v_datacenter="" v_cluster="" v_folder="" v_insecure=""
	source <(normalize-vmware-conf) 2>/dev/null || true
	v_url="${GOVC_URL:-}"
	v_user="${GOVC_USERNAME:-}"
	v_pass="${GOVC_PASSWORD:-}"
	[[ "$v_pass" == "<"*">" ]] && v_pass=""
	v_datastore="${GOVC_DATASTORE:-}"
	v_network="${GOVC_NETWORK:-}"
	v_datacenter="${GOVC_DATACENTER:-}"
	v_cluster="${GOVC_CLUSTER:-}"
	v_folder="${VC_FOLDER:-}"
	v_insecure="${GOVC_INSECURE:-true}"

	local default_item="U"
	while :; do
		dlg --backtitle "$(ui_backtitle)" --title "VMware/ESXi Configuration" \
			--default-item "$default_item" \
			--ok-label "$TUI2_BTN_SELECT" \
			--extra-button --extra-label "Continue" \
			--cancel-label "$TUI2_BTN_BACK" \
			--menu "Configure vSphere/ESXi connection — select a row to edit:" 0 0 0 \
			"U"  "vCenter/ESXi URL:  $v_url" \
			"N"  "Username:          $v_user" \
			"P"  "Password:          ${v_pass:+(set)}" \
			"D"  "Datastore:         $v_datastore" \
			"W"  "Network:           $v_network" \
			"C"  "Datacenter:        $v_datacenter" \
			"L"  "Cluster:           $v_cluster" \
			"F"  "VM Folder:         $v_folder" \
			"I"  "Skip TLS verify:   $v_insecure" \
			"T"  "── Test Connection ──" \
			2>"$_TUI_TMP"
		local rc=$?

		case "$rc" in
			3) break ;;        # Continue → done
			1|255) return 1 ;; # Back/Cancel
			0) ;;              # Select → edit field
		esac

		local field
		field=$(<"$_TUI_TMP")
		[[ -n "$field" ]] && default_item="$field"

		case "$field" in
			U)
				dlg --backtitle "$(ui_backtitle)" --inputbox "vCenter or ESXi hostname/IP:" 10 70 "$v_url" 2>"$_TUI_TMP"
				if [[ $? -eq 0 ]]; then
					v_url=$(<"$_TUI_TMP")
					_tui_reject_squote "$v_url" || continue
					# Strip protocol prefix for validation; govc accepts host, host:port, or https://host forms
					local _url_host="${v_url#https://}"     # strip protocol prefix
					_url_host="${_url_host%%/*}"        # strip path  (host:port/path → host:port)
					_url_host="${_url_host%%:*}"        # strip port  (host:port → host)
					if [[ -n "$_url_host" ]] && ! _valid_fqdn "$_url_host" && ! _valid_ip "$_url_host" && ! _valid_domain "$_url_host"; then
						dlg --backtitle "$(ui_backtitle)" --msgbox \
							"Invalid hostname/IP.\n\nExpected: hostname, FQDN, or IP (e.g. vcenter, vcenter.lab.com, 10.0.1.5)." 0 0
						continue
					fi
					replace-value-conf -q -n GOVC_URL -v "'$v_url'" -f "$conf_path"
				fi
				;;
			N)
				dlg --backtitle "$(ui_backtitle)" --inputbox "Username:" 10 50 "$v_user" 2>"$_TUI_TMP"
				if [[ $? -eq 0 ]]; then
					v_user=$(<"$_TUI_TMP")
					_tui_reject_squote "$v_user" || continue
					replace-value-conf -q -n GOVC_USERNAME -v "'$v_user'" -f "$conf_path"
				fi
				;;
			P)
				_tui_prompt_password "Enter vSphere/ESXi password:" || continue
				v_pass=$(<"$_TUI_TMP")
				replace-value-conf -q -n GOVC_PASSWORD -v "'$v_pass'" -f "$conf_path"
				;;
			D)
				dlg --backtitle "$(ui_backtitle)" --inputbox "Datastore name:" 10 50 "$v_datastore" 2>"$_TUI_TMP"
				if [[ $? -eq 0 ]]; then
					v_datastore=$(<"$_TUI_TMP")
					_tui_reject_squote "$v_datastore" || continue
					replace-value-conf -q -n GOVC_DATASTORE -v "'$v_datastore'" -f "$conf_path"
				fi
				;;
			W)
				dlg --backtitle "$(ui_backtitle)" --inputbox "Network (port group name):" 10 70 "$v_network" 2>"$_TUI_TMP"
				if [[ $? -eq 0 ]]; then
					v_network=$(<"$_TUI_TMP")
					_tui_reject_squote "$v_network" || continue
					replace-value-conf -q -n GOVC_NETWORK -v "'$v_network'" -f "$conf_path"
				fi
				;;
			C)
				dlg --backtitle "$(ui_backtitle)" --inputbox "Datacenter name:" 10 50 "$v_datacenter" 2>"$_TUI_TMP"
				if [[ $? -eq 0 ]]; then
					v_datacenter=$(<"$_TUI_TMP")
					_tui_reject_squote "$v_datacenter" || continue
					replace-value-conf -q -n GOVC_DATACENTER -v "'$v_datacenter'" -f "$conf_path"
				fi
				;;
			L)
				dlg --backtitle "$(ui_backtitle)" --inputbox "Cluster name:" 10 50 "$v_cluster" 2>"$_TUI_TMP"
				if [[ $? -eq 0 ]]; then
					v_cluster=$(<"$_TUI_TMP")
					_tui_reject_squote "$v_cluster" || continue
					replace-value-conf -q -n GOVC_CLUSTER -v "'$v_cluster'" -f "$conf_path"
				fi
				;;
			F)
				dlg --backtitle "$(ui_backtitle)" --inputbox "VM folder path (e.g. /Datacenter/vm):" 10 70 "$v_folder" 2>"$_TUI_TMP"
				if [[ $? -eq 0 ]]; then
					v_folder=$(<"$_TUI_TMP")
					_tui_reject_squote "$v_folder" || continue
					replace-value-conf -q -n VC_FOLDER -v "'$v_folder'" -f "$conf_path"
				fi
				;;
			I)
				# Toggle true/false
				if [[ "$v_insecure" == "true" ]]; then
					v_insecure="false"
				else
					v_insecure="true"
				fi
				replace-value-conf -q -n GOVC_INSECURE -v "$v_insecure" -f "$conf_path"
				;;
			T)
				_test_vmw_connection
				;;
		esac
	done

	# Save to home cache
	[[ -s "$conf_path" ]] && cp "$conf_path" "$HOME/.vmware.conf" 2>/dev/null || true
	tui_log "VMware config saved"
	return 0
}

# Test vSphere/ESXi connection using current vmware.conf
_test_vmw_connection() {
	dlg --backtitle "$(ui_backtitle)" --infobox "\nTesting vSphere/ESXi connection..." 0 0
	source <(normalize-vmware-conf) 2>/dev/null || true
	ensure_govc >>"$_TUI_LOG_FILE" 2>&1 || true

	if ! command -v govc >/dev/null 2>&1; then
		dlg --backtitle "$(ui_backtitle)" --msgbox "\n'govc' could not be installed.\n\nCannot verify vSphere connection." 0 0
		return 1
	fi

	local _out
	if _out=$(govc about 2>&1); then
		dlg --backtitle "$(ui_backtitle)" --title "Connection Successful" \
			--no-collapse --cr-wrap \
			--msgbox "\nvSphere connection verified!\n\n$_out" 0 0
		return 0
	else
		dlg --backtitle "$(ui_backtitle)" --title "Connection Failed" \
			--msgbox "\nCannot connect to vSphere at ${GOVC_URL:-?}\n\n$_out\n\nCheck URL, username, and password." 0 0
		return 1
	fi
}

# KVM/libvirt config form — menu with one row per field
_configure_kvm_form() {
	local conf_path="$ABA_ROOT/kvm.conf"

	# Populate from home cache or template if missing
	if [[ ! -s "$conf_path" ]]; then
		if [[ -s "$HOME/.kvm.conf" ]]; then
			cp "$HOME/.kvm.conf" "$conf_path"
		else
			cp "$ABA_ROOT/templates/kvm.conf" "$conf_path"
		fi
	fi

	# Load current values
	local k_uri="" k_pool="" k_network="" k_net_type="" k_boot="" k_graphics=""
	source <(normalize-kvm-conf) 2>/dev/null || true
	k_uri="${LIBVIRT_URI:-}"
	k_pool="${KVM_STORAGE_POOL:-}"
	k_network="${KVM_NETWORK:-}"
	k_net_type="${KVM_NETWORK_TYPE:-}"
	k_boot="${KVM_BOOT_ARGS:-}"
	k_graphics="${KVM_GRAPHICS_ARGS:-}"

	local default_item="U"
	while :; do
		dlg --backtitle "$(ui_backtitle)" --title "KVM/Libvirt Configuration" \
			--default-item "$default_item" \
			--ok-label "$TUI2_BTN_SELECT" \
			--extra-button --extra-label "Continue" \
			--cancel-label "$TUI2_BTN_BACK" \
			--menu "Configure KVM/libvirt connection — select a row to edit:" 0 0 0 \
			"U"  "Libvirt URI:    $k_uri" \
			"S"  "Storage pool:   $k_pool" \
			"N"  "Network:       $k_network" \
			"Y"  "Network type:  ${k_net_type:-auto}" \
			"B"  "Boot args:      $k_boot" \
			"G"  "Graphics args:  $k_graphics" \
			"T"  "── Test Connection ──" \
			2>"$_TUI_TMP"
		local rc=$?

		case "$rc" in
			3) break ;;        # Continue → done
			1|255) return 1 ;; # Back/Cancel
			0) ;;              # Select → edit field
		esac

		local field
		field=$(<"$_TUI_TMP")
		[[ -n "$field" ]] && default_item="$field"

		case "$field" in
			U)
				dlg --backtitle "$(ui_backtitle)" --inputbox "Libvirt connection URI\n(e.g. qemu+ssh://user@host/system):" 10 70 "$k_uri" 2>"$_TUI_TMP"
				if [[ $? -eq 0 ]]; then
					k_uri=$(<"$_TUI_TMP")
					_tui_reject_squote "$k_uri" || continue
					replace-value-conf -q -n LIBVIRT_URI -v "'$k_uri'" -f "$conf_path"
				fi
				;;
			S)
				dlg --backtitle "$(ui_backtitle)" --inputbox "Storage pool path on KVM host:" 10 70 "$k_pool" 2>"$_TUI_TMP"
				if [[ $? -eq 0 ]]; then
					k_pool=$(<"$_TUI_TMP")
					_tui_reject_squote "$k_pool" || continue
					replace-value-conf -q -n KVM_STORAGE_POOL -v "'$k_pool'" -f "$conf_path"
				fi
				;;
			N)
				dlg --backtitle "$(ui_backtitle)" --inputbox "Bridge or libvirt network name:" 10 60 "$k_network" 2>"$_TUI_TMP"
				if [[ $? -eq 0 ]]; then
					k_network=$(<"$_TUI_TMP")
					_tui_reject_squote "$k_network" || continue
					replace-value-conf -q -n KVM_NETWORK -v "'$k_network'" -f "$conf_path"
				fi
				;;
			Y)
				dlg --backtitle "$(ui_backtitle)" --inputbox "bridge, network, or empty to detect:" 10 60 "$k_net_type" 2>"$_TUI_TMP"
				if [[ $? -eq 0 ]]; then
					k_net_type=$(<"$_TUI_TMP")
					_tui_reject_squote "$k_net_type" || continue
					case "$k_net_type" in
						bridge|network|"") ;;
						*)
							dlg --backtitle "$(ui_backtitle)" --msgbox "\nUse bridge, network, or leave the field empty." 0 0
							continue
							;;
					esac
					if [[ -n "$k_net_type" ]]; then
						replace-value-conf -q -n KVM_NETWORK_TYPE -v "'$k_net_type'" -f "$conf_path"
					else
						replace-value-conf -q -n KVM_NETWORK_TYPE -v "" -f "$conf_path"
					fi
				fi
				;;
			B)
				dlg --backtitle "$(ui_backtitle)" --inputbox "Boot firmware/order (e.g. uefi,hd,cdrom):" 10 50 "$k_boot" 2>"$_TUI_TMP"
				if [[ $? -eq 0 ]]; then
					k_boot=$(<"$_TUI_TMP")
					_tui_reject_squote "$k_boot" || continue
					replace-value-conf -q -n KVM_BOOT_ARGS -v "'$k_boot'" -f "$conf_path"
				fi
				;;
			G)
				dlg --backtitle "$(ui_backtitle)" --inputbox "Graphics args (e.g. vnc,listen=0.0.0.0 --video virtio):" 10 70 "$k_graphics" 2>"$_TUI_TMP"
				if [[ $? -eq 0 ]]; then
					k_graphics=$(<"$_TUI_TMP")
					_tui_reject_squote "$k_graphics" || continue
					replace-value-conf -q -n KVM_GRAPHICS_ARGS -v "'$k_graphics'" -f "$conf_path"
				fi
				;;
			T)
				_test_kvm_connection
				;;
		esac
	done

	# Save to home cache
	[[ -s "$conf_path" ]] && cp "$conf_path" "$HOME/.kvm.conf" 2>/dev/null || true
	tui_log "KVM config saved"
	return 0
}

# Test libvirt connection and verify KVM host objects from kvm.conf
_test_kvm_connection() {
	dlg --backtitle "$(ui_backtitle)" --infobox "\nTesting libvirt connection..." 0 0
	source <(normalize-kvm-conf) 2>/dev/null || true
	ensure_virsh >>"$_TUI_LOG_FILE" 2>&1 || true

	if ! command -v virsh >/dev/null 2>&1; then
		dlg --backtitle "$(ui_backtitle)" --msgbox "\n'virsh' could not be installed.\n\nCannot verify libvirt connection." 0 0
		return 1
	fi

	# Prevent SSH host-key prompt from deadlocking behind the TUI dialog
	local _saved_ssh_opts="${LIBVIRT_SSH_OPTS:-}"
	export LIBVIRT_SSH_OPTS="-o StrictHostKeyChecking=accept-new -o BatchMode=yes -o ConnectTimeout=10 $_saved_ssh_opts"

	local _out _rc=0
	if ! _out=$(virsh -c "${LIBVIRT_URI:-}" version 2>&1); then
		dlg --backtitle "$(ui_backtitle)" --title "Connection Failed" \
			--msgbox "\nCannot connect to libvirt at:\n${LIBVIRT_URI:-?}\n\n$_out\n\nCheck URI and SSH access." 0 0
		export LIBVIRT_SSH_OPTS="$_saved_ssh_opts"
		return 1
	fi

	# Connection OK -- now verify KVM host objects via SSH
	local _kvm_host
	_kvm_host=$(echo "$LIBVIRT_URI" | sed -E 's|^[^:]+://([^/]+)/.*|\1|')
	local _ssh="ssh -F $HOME/.aba/ssh.conf ${_kvm_host}"
	local _results="" _errors=""

	dlg --backtitle "$(ui_backtitle)" --infobox "\nVerifying KVM host configuration..." 0 0

	# Check storage pool path exists and is writable
	if [ -n "${KVM_STORAGE_POOL:-}" ]; then
		if $_ssh "test -d '$KVM_STORAGE_POOL' && test -w '$KVM_STORAGE_POOL'" 2>/dev/null; then
			local _disk_avail
			_disk_avail=$($_ssh "df -h '$KVM_STORAGE_POOL' | tail -1 | awk '{print \$4}'" 2>/dev/null)
			_results="${_results}\n  ✓ Storage pool: ${KVM_STORAGE_POOL} (${_disk_avail:-?} free)"
		elif $_ssh "test -d '$KVM_STORAGE_POOL'" 2>/dev/null; then
			_errors="${_errors}\n  ✗ Storage pool: ${KVM_STORAGE_POOL} exists but is NOT writable"
		else
			_errors="${_errors}\n  ✗ Storage pool: ${KVM_STORAGE_POOL} does NOT exist on ${_kvm_host}"
		fi
	fi

	# Bridge or libvirt network. Same decision as VM creation.
	if [ -n "${KVM_NETWORK:-}" ]; then
		local _kind="" _nk=0
		_kind=$(kvm_network_kind) || _nk=$?
		if [ "$_nk" -eq 0 ] && [ "$_kind" = bridge ]; then
			local _bridge_state
			_bridge_state=$($_ssh "cat /sys/class/net/$KVM_NETWORK/operstate" 2>/dev/null)
			_results="${_results}\n  ✓ Network bridge: ${KVM_NETWORK} (${_bridge_state:-unknown})"
		elif [ "$_nk" -eq 0 ]; then
			_results="${_results}\n  ✓ Libvirt network: ${KVM_NETWORK}"
		elif [ "$_nk" -eq 2 ]; then
			_errors="${_errors}\n  ✗ KVM_NETWORK_TYPE in kvm.conf must be bridge or network"
		else
			_errors="${_errors}\n  ✗ ${KVM_NETWORK} is not a bridge or a libvirt network on ${_kvm_host}"
		fi
	fi

	local _summary="\nLibvirt connection verified!\n\n$_out"
	[ -n "$_results" ] && _summary="${_summary}\n\nKVM host checks:${_results}"
	if [ -n "$_errors" ]; then
		_summary="${_summary}\n${_errors}\n\nFix kvm.conf and re-test."
		_rc=1
		dlg --backtitle "$(ui_backtitle)" --title "Connection OK — Problems Found" \
			--msgbox "$_summary" 0 0
	else
		dlg --backtitle "$(ui_backtitle)" --title "Connection Successful" \
			--msgbox "$_summary" 0 0
	fi

	export LIBVIRT_SSH_OPTS="$_saved_ssh_opts"
	return $_rc
}

# =============================================================================
# Cluster Configure — 4-page form
# =============================================================================

cluster_install_flow() {
	tui_log "Action: Install Cluster (unified configure + install)"

	# Initialize state once per session; subsequent calls reuse previous values
	if [[ "$_CL_STATE_INIT" != "true" ]]; then
		# Default cluster name: most recently modified cluster.conf, or "ocp"
		local _latest_conf
		_latest_conf=$(ls -t "$ABA_ROOT"/*/cluster.conf 2>/dev/null | head -1)
		if [[ -n "$_latest_conf" ]]; then
			_cl_name="$(basename "$(dirname "$_latest_conf")")"
			tui_log "Auto-detected latest cluster: $_cl_name"
		else
			_cl_name="ocp"
		fi
		_cl_domain="${domain:-}"
		_cl_type="sno"
		_cl_workers="2"
		_cl_network=""
		_cl_starting_ip=""
		_cl_api_vip=""
		_cl_ingress_vip=""
		_cl_dns=""
		_cl_gateway=""
		_cl_ntp=""
		_cl_ports=""
		_cl_vlan=""
		_cl_connection="mirror"
		_cl_macs=""
		_cl_master_cpu=""
		_cl_master_mem=""
		_cl_worker_cpu=""
		_cl_worker_mem=""
		_cl_disk=""
		_cl_mac_template=""
		_cl_platform="${platform:-bm}"
		_CL_STATE_INIT=true
	fi

	# Warn if the auto-detected cluster is already installed
	if [ -f "$ABA_ROOT/$_cl_name/.install-complete" ]; then
		local _inst_msg="Cluster '$_cl_name' is already installed"
		[ -f "$ABA_ROOT/$_cl_name/.shutdown.log" ] && _inst_msg="$_inst_msg (shut down)"
		if ! dlg --backtitle "$(ui_backtitle)" --title "Cluster Already Installed" \
			--yes-label "New Cluster" --no-label "$TUI2_BTN_CANCEL" \
			--yesno "$_inst_msg.\n\nDo you want to create a new cluster instead?" 0 0; then
			return 0
		fi
		_cl_name="ocp"
		_CL_STATE_INIT=false
	fi

	# Always refresh platform from aba.conf (may have changed via Advanced menu)
	_cl_platform="${platform:-bm}"

	# Local aliases for readability (reference the globals)
	local cl_name="$_cl_name"
	local cl_domain="$_cl_domain"
	local cl_type="$_cl_type"
	local cl_workers="$_cl_workers"
	local cl_network="$_cl_network" cl_starting_ip="$_cl_starting_ip"
	local cl_api_vip="$_cl_api_vip" cl_ingress_vip="$_cl_ingress_vip"
	local cl_dns="$_cl_dns" cl_gateway="$_cl_gateway" cl_ntp="$_cl_ntp"
	local cl_ports="$_cl_ports" cl_vlan="$_cl_vlan"
	local cl_connection="$_cl_connection" cl_ssh_key="$_cl_ssh_key"
	local cl_macs="$_cl_macs"
	local cl_master_cpu="$_cl_master_cpu" cl_master_mem="$_cl_master_mem"
	local cl_worker_cpu="$_cl_worker_cpu" cl_worker_mem="$_cl_worker_mem"
	local cl_disk="$_cl_disk" cl_mac_template="$_cl_mac_template"
	local cl_platform="$_cl_platform"

	# --- Always load from cluster.conf (the single source of truth) ---
	# _persist_cluster_draft writes changes after every page, so the file
	# always has the user's latest values, even across re-entries.
	local _draft_loaded=false
	if [[ -n "$cl_name" && -f "$ABA_ROOT/$cl_name/cluster.conf" ]]; then
		_cluster_load_conf "$ABA_ROOT/$cl_name/cluster.conf"
		_draft_loaded=true
		tui_log "Loaded cluster.conf for '$cl_name'"
		# Load macs.conf for bare-metal (separate file, not in cluster.conf)
		if [[ -f "$ABA_ROOT/$cl_name/macs.conf" ]]; then
			cl_macs=$(<"$ABA_ROOT/$cl_name/macs.conf")
		fi
	fi

	# Pre-fill from aba.conf when no cluster.conf exists yet (core will auto-detect
	# network values when _cluster_generate_defaults calls aba cluster --step cluster.conf)
	if [[ "$_draft_loaded" == "false" ]]; then
		cl_network="${machine_network:-}"
		# Recombine prefix_length (normalize-aba-conf splits "10.0.0.0/24" into two vars)
		[[ -n "${prefix_length:-}" && -n "$cl_network" && "$cl_network" != */* ]] && cl_network="${cl_network}/${prefix_length}"
		cl_dns="${dns_servers:-}"
		cl_gateway="${next_hop_address:-}"
		cl_ntp="${ntp_servers:-}"

		# Smart guess VIPs from DNS (if base domain available)
		if [[ -n "$cl_domain" ]]; then
			local api_dns ingress_dns
			api_dns=$(dig +short "api.${cl_name}.${cl_domain}" A 2>/dev/null | grep -E '^[0-9]+\.' | head -1)
			[[ -n "$api_dns" ]] && cl_api_vip="$api_dns"
			ingress_dns=$(dig +short "*.apps.${cl_name}.${cl_domain}" A 2>/dev/null | grep -E '^[0-9]+\.' | head -1)
			[[ -z "$ingress_dns" ]] && ingress_dns=$(dig +short "apps.${cl_name}.${cl_domain}" A 2>/dev/null | grep -E '^[0-9]+\.' | head -1)
			[[ -n "$ingress_dns" ]] && cl_ingress_vip="$ingress_dns"
		fi

	fi

	# Fill empty ports with platform-aware default (config is king, but never show blank)
	if [[ -z "$cl_ports" ]]; then
		case "$cl_platform" in
			vmw) cl_ports="ens160" ;;
			kvm) cl_ports="enp1s0" ;;
			bm)  cl_ports="eno1" ;;
		esac
	fi

	# Sanitize cl_connection for the current TUI mode.
	# DIRECT: only "direct" and "proxy" are valid.
	# DISCO: only "mirror" is valid (no internet).
	_apply_mode_connection() {
		if [[ "$_TUI_MODE" == "DIRECT" ]]; then
			[[ "$cl_connection" != "proxy" ]] && cl_connection="direct"
		elif [[ "$_TUI_MODE" == "DISCO" ]]; then
			[[ "$cl_connection" != "mirror" ]] && cl_connection="mirror"
		elif [[ "$_TUI_MODE" == "CONNO" ]]; then
			# Default to mirror when available, but never override an explicit user choice
			if [[ -z "$cl_connection" ]] && mirror_available && _mirror_has_release_image; then
				cl_connection="mirror"
			fi
		fi
	}
	_apply_mode_connection

	# Save locals back to globals (called before every return)
	_cl_save_state() {
		_cl_name="$cl_name"; _cl_domain="$cl_domain"
		_cl_type="$cl_type"; _cl_workers="$cl_workers"
		_cl_network="$cl_network"; _cl_starting_ip="$cl_starting_ip"
		_cl_api_vip="$cl_api_vip"; _cl_ingress_vip="$cl_ingress_vip"
		_cl_dns="$cl_dns"; _cl_gateway="$cl_gateway"; _cl_ntp="$cl_ntp"
		_cl_ports="$cl_ports"; _cl_vlan="$cl_vlan"
		_cl_connection="$cl_connection"; _cl_ssh_key="$cl_ssh_key"
		_cl_macs="$cl_macs"
		_cl_master_cpu="$cl_master_cpu"; _cl_master_mem="$cl_master_mem"
		_cl_worker_cpu="$cl_worker_cpu"; _cl_worker_mem="$cl_worker_mem"
		_cl_disk="$cl_disk"; _cl_mac_template="$cl_mac_template"
		_cl_platform="$cl_platform"
	}

	# Page navigation: 0=advance, 1=back one page, 255=ESC (exit wizard).
	# Page 1 Back breaks the loop (returns to action menu).
	local page=1
	while :; do
		case $page in
			1)
				_cluster_page_basics
				local _rc=$?
				if [[ $_rc -eq 255 ]]; then _cl_save_state; return 1; fi
				if [[ $_rc -ne 0 ]]; then page=0; break; fi
				_gate_platform_config || continue
				# Generate preliminary cluster.conf to get real defaults from aba core
				_cluster_generate_defaults || continue
				_apply_mode_connection
				_persist_cluster_draft
				;;
			2)
				_cluster_page_network
				local _rc=$?
				if [[ $_rc -eq 255 ]]; then _cl_save_state; return 1; fi
				if [[ $_rc -eq 1 ]]; then page=$((page - 1)); continue; fi
				_persist_cluster_draft
				;;
			3)
				_cluster_page_iface
				local _rc=$?
				if [[ $_rc -eq 255 ]]; then _cl_save_state; return 1; fi
				if [[ $_rc -eq 1 ]]; then page=$((page - 1)); continue; fi
				_persist_cluster_draft
				;;
			4)
				if [[ "$cl_platform" != "bm" ]]; then
					_cluster_page_vm
					local _rc=$?
					if [[ $_rc -eq 255 ]]; then _cl_save_state; return 1; fi
					if [[ $_rc -eq 1 ]]; then page=$((page - 1)); continue; fi
					_persist_cluster_draft
				else
					page=5
					continue
				fi
				;;
			5)
				_cluster_execute
				local _rc=$?
				case "$_rc" in
					0)
						# Command ran (success or failure) — exit wizard to main menu
						_cl_save_state; return 0
						;;
					1)
						# "Back" pressed on the review page — return to last edit page
						if [[ "$cl_platform" != "bm" ]]; then
							page=4
						else
							page=3
						fi
						continue
						;;
					*)
						# ESC or anything else — exit wizard
						_cl_save_state; return 1
						;;
				esac
				;;
			0)
				_persist_cluster_draft
				_cl_save_state
				return 1
				;;
		esac
		page=$((page + 1))
	done

	# If cancelled from page 1, return to action menu
	_cl_save_state
	[[ $page -eq 0 ]] && return 1
}

# --- Page 1: Basics (menu-style with toggle) ---
_cluster_page_basics() {
	local default_item="N"
	while :; do
		# Build menu items (hide worker row for sno)
		local items=()
		local _plat_desc="" _plat_status=""
		case "$cl_platform" in
			bm)  _plat_desc="bm (bare-metal)" ;;
			vmw) _plat_desc="vmw (VMware/ESXi)" ;;
			kvm) _plat_desc="kvm (libvirt/KVM)" ;;
			*)   _plat_desc="$cl_platform" ;;
		esac
		if [[ "$cl_platform" == "vmw" || "$cl_platform" == "kvm" ]]; then
			local _conf_ok=false
			[[ "$cl_platform" == "vmw" ]] && [[ -s "$ABA_ROOT/vmware.conf" || -s "$HOME/.vmware.conf" ]] && _conf_ok=true
			[[ "$cl_platform" == "kvm" ]] && [[ -s "$ABA_ROOT/kvm.conf" || -s "$HOME/.kvm.conf" ]] && _conf_ok=true
			if $_conf_ok; then
				_plat_status=" \Z2\Zb✓\Zn"
			else
				_plat_status=" \Z1⚠\Zn"
			fi
		fi
		# Pad to fixed raw byte width so dialog column sizing stays stable.
		# Color-coded status (" \Z2\Zb✓\Zn") adds ~10 raw bytes; compensate
		# with trailing spaces when there's no status indicator.
		local _plat_full
		if [[ -n "$_plat_status" ]]; then
			printf -v _plat_full "%-18s" "$_plat_desc"
		else
			printf -v _plat_full "%-28s" "$_plat_desc"
		fi
		# Show OCP version and image source so the user knows what will be installed
		local _src_desc
		case "$_TUI_MODE" in
			DIRECT) _src_desc="internet" ;;
			*)      _src_desc="mirror registry" ;;
		esac

		items+=("P" "Platform:       ${_plat_full}${_plat_status}")
		items+=("N" "Cluster name:   $cl_name")
		items+=("D" "Base domain:    ${cl_domain:-(not set)}")
		items+=("T" "Type:           $cl_type")
		if [[ "$cl_type" == "standard" ]]; then
			items+=("W" "Worker count:   $cl_workers")
		fi

		local _basics_msg
		_basics_msg="OpenShift ${ocp_version:-?} (${ocp_channel:-?}) — source: ${_src_desc}\n\n$TUI2_MSG_CLUSTER_BASICS"

		dlg --backtitle "$(ui_backtitle)" --title "$TUI2_TITLE_CLUSTER_BASICS" \
			--cancel-label "$TUI2_BTN_BACK" \
			--ok-label "$TUI2_BTN_SELECT" \
			--extra-button --extra-label "$TUI2_BTN_NEXT" \
			--default-button ok \
			--help-button \
			--default-item "$default_item" \
			--menu "$_basics_msg" 0 0 0 \
			"${items[@]}" \
			2>"$_TUI_TMP"
		local rc=$?

		case "$rc" in
			2)
				show_help "Cluster Wizard Help" \
"--- Page 1: Basics ---
• Cluster name: short name (lowercase, numbers, hyphens)
• Type: sno (single node), compact (3 masters), standard (3+N)
• Worker count: number of workers (standard only)
• Platform: bm (bare metal), vmw (VMware), kvm (KVM/libvirt)
Toggle 'Type' or 'Platform' to cycle options.

--- Page 2: Network ---
• Machine network: cluster subnet CIDR (e.g. 10.0.0.0/24)
• Starting IP: IPs are assigned sequentially from this address
  (masters first, then workers)
• API VIP / Ingress VIP: virtual IPs (compact/standard)
• DNS / Gateway / NTP: network services

--- Page 3: Interfaces ---
• Ports: interface name(s) (e.g. ens1f0) — labels only, MAC decides the NIC
• VLAN: optional VLAN tag
• Image source: mirror | proxy | direct

--- Page 4: VM Resources (vmw/kvm only) ---
• CPUs / Memory: per-VM allocation
• Data disk: additional disk in GB
• MAC template: prefix for generated VM MACs (VMs only)

--- Navigation ---
Select: edit a field   Next: advance page   Back: previous page
Press ESC on any page to return to the main menu.

OpenShift version: ${ocp_version:-?} (channel: ${ocp_channel:-?})"
				continue
				;;
			3)
				tui_log "Page 1: Next (Extra button)"
				return 0
				;;
			1)
				tui_log "Page 1: Back (Cancel button)"
				return 1
				;;
			255) return 255 ;;
			0) ;;
		esac

		local choice
		choice=$(<"$_TUI_TMP")
		[[ -n "$choice" ]] && default_item="$choice"

		case "$choice" in
		N)
			while :; do
				dlg --backtitle "$(ui_backtitle)" --title "$TUI2_TITLE_CLUSTER_NAME" \
					--inputbox "$TUI2_MSG_CLUSTER_NAME_PROMPT" 0 0 "$cl_name" \
					2>"$_TUI_TMP"
				[[ $? -ne 0 ]] && break
				local input
				input=$(<"$_TUI_TMP")
				if [[ -z "$input" ]]; then
					dlg --backtitle "$(ui_backtitle)" --msgbox \
						"Cluster name cannot be empty." 0 0 || true
					continue
				fi
				local _name_err
				if ! _name_err=$(aba cluster --name "$input" --validate 2>&1); then
					dlg --backtitle "$(ui_backtitle)" --msgbox \
						"${_name_err:-$TUI2_MSG_INVALID_CLUSTER_NAME}" 0 0 || true
					continue
				fi
				cl_name="$input"
				# Warn if cluster is already installed
				if [[ -f "$ABA_ROOT/$cl_name/.install-complete" ]]; then
					dlg --backtitle "$(ui_backtitle)" --title "Cluster Already Installed" \
						--defaultno \
						--yes-label "Continue" --no-label "Back" \
						--yesno "Cluster '$cl_name' is already installed.\n\nUse Day-2 menu for operations on installed clusters.\nContinuing will overwrite the cluster configuration.\n\nContinue anyway?" 0 0
					[[ $? -ne 0 ]] && continue
				fi
				# Silently load existing cluster.conf if present
				if [[ -f "$ABA_ROOT/$cl_name/cluster.conf" ]]; then
					_cluster_load_conf "$ABA_ROOT/$cl_name/cluster.conf"
					_apply_mode_connection
					tui_log "Loaded existing cluster.conf for '$cl_name'"
				fi
				break
			done
			;;
		D)
			while :; do
				dlg --backtitle "$(ui_backtitle)" --title "$TUI2_TITLE_CLUSTER_BASE_DOMAIN" \
					--inputbox "$TUI2_MSG_BASE_DOMAIN_PROMPT" 0 0 "$cl_domain" \
					2>"$_TUI_TMP"
				[[ $? -ne 0 ]] && break
				local dom_input
				dom_input=$(<"$_TUI_TMP")
				if [[ -n "$dom_input" ]]; then
					# Reject IPv4 addresses (all-numeric labels separated by dots)
					if [[ "$dom_input" =~ ^[0-9]+(\.[0-9]+)+$ ]]; then
						dlg --backtitle "$(ui_backtitle)" --msgbox \
							"Invalid base domain: '$dom_input' looks like an IP address.\n\nThe base domain must be a DNS name (e.g. lab, example.com, lab.internal),\nnot an IP address." 0 0 || true
						continue
					fi
					if ! _valid_domain "$dom_input"; then
						dlg --backtitle "$(ui_backtitle)" --msgbox \
							"Invalid base domain.\n\nMust be a valid domain name (e.g. lab, example.com, lab.internal)." 0 0 || true
						continue
					fi
				fi
				[[ -n "$dom_input" ]] && cl_domain="${dom_input,,}"  # lowercase the domain
				break
			done
			;;
		T)
			# Toggle: sno → compact → standard → sno
			case "$cl_type" in
				sno) cl_type="compact" ;;
				compact) cl_type="standard"; [[ "$cl_workers" == "0" || -z "$cl_workers" ]] && cl_workers="2" ;;
				standard) cl_type="sno" ;;
			esac
			tui_log "Toggled type to: $cl_type"
			;;
		P)
			# Toggle: bm → vmw → kvm → bm
			# Only update port default if user hasn't manually edited it
			local _prev_default=""
			case "$cl_platform" in
				bm)  _prev_default="eno1" ;;
				vmw) _prev_default="ens160" ;;
				kvm) _prev_default="enp1s0" ;;
			esac
			case "$cl_platform" in
				bm)  cl_platform="vmw" ;;
				vmw) cl_platform="kvm" ;;
				kvm) cl_platform="bm" ;;
			esac
			# Update ports only if still at the previous platform's default
			if [[ "$cl_ports" == "$_prev_default" ]]; then
				case "$cl_platform" in
					vmw) cl_ports="ens160" ;;
					kvm) cl_ports="enp1s0" ;;
					bm)  cl_ports="eno1" ;;
				esac
			fi
			replace-value-conf -q -n platform -v "$cl_platform" -f "$ABA_ROOT/aba.conf"
			platform="$cl_platform"
			tui_log "Toggled platform to: $cl_platform (ports: ${cl_ports:-(empty)})"
			;;
		W)
				while :; do
					dlg --backtitle "$(ui_backtitle)" --title "$TUI2_TITLE_CLUSTER_WORKER_COUNT" \
						--inputbox "$TUI2_MSG_CLUSTER_WORKER_PROMPT" 0 0 "$cl_workers" \
						2>"$_TUI_TMP"
					[[ $? -ne 0 ]] && break
					local wrk_input
					wrk_input=$(<"$_TUI_TMP")
					if ! wrk_input=$(_normalize_uint "$wrk_input"); then
						dlg --backtitle "$(ui_backtitle)" --msgbox \
							"Invalid worker count.\n\nMust be a number (e.g. 0, 2, 3, 5).\nStandard clusters require at least 1 worker." 0 0 || true
						continue
					fi
					if [[ -n "$wrk_input" ]] && [[ "$wrk_input" -eq 0 && "$cl_type" == "standard" ]]; then
						dlg --backtitle "$(ui_backtitle)" --msgbox \
							"Invalid worker count.\n\nMust be a number (e.g. 0, 2, 3, 5).\nStandard clusters require at least 1 worker." 0 0 || true
						continue
					fi
					[[ -n "$wrk_input" ]] && cl_workers="$wrk_input"
					break
				done
				;;
		esac
	done
}

# --- Page 2: Networking (menu-style) ---
_cluster_page_network() {
	local default_item="M"
	while :; do
		local items=()
		items+=("M"  "Machine network: ${cl_network:-(auto)}")
		items+=("S"  "Starting IP:     ${cl_starting_ip:-(auto)}")
		if [[ "$cl_type" != "sno" ]]; then
			items+=("A"  "API VIP:         ${cl_api_vip:-(auto: fetch from DNS)}")
			items+=("I"  "Ingress VIP:     ${cl_ingress_vip:-(auto: fetch from DNS)}")
		fi
		items+=("D"  "DNS servers:     ${cl_dns:-(auto)}")
		items+=("G"  "Gateway:         ${cl_gateway:-(auto)}")
		items+=("N"  "NTP servers:     ${cl_ntp:-(none)}")

		dlg --backtitle "$(ui_backtitle)" --title "$TUI2_TITLE_CLUSTER_NETWORK" \
			--cancel-label "$TUI2_BTN_BACK" \
			--ok-label "$TUI2_BTN_SELECT" \
			--extra-button --extra-label "$TUI2_BTN_NEXT" \
			--default-button ok \
			--help-button \
			--default-item "$default_item" \
			--menu "$TUI2_MSG_CLUSTER_NETWORK" 0 0 0 \
			"${items[@]}" \
			2>"$_TUI_TMP"
		local rc=$?

		case "$rc" in
			3) return 0 ;;  # Next
			2) show_help "$TUI2_TITLE_CLUSTER_NETWORK" \
"• Machine network: cluster subnet in CIDR (e.g. 10.0.0.0/24)

• Starting IP: IPs are assigned sequentially from this address
  (masters first, then workers; auto-calculated if blank)

• API VIP: virtual IP for Kubernetes API (compact/standard only)

• Ingress VIP: virtual IP for ingress routes (compact/standard only)
  VIPs are auto-fetched from DNS if not set.

• DNS servers: comma-separated DNS server IPs

• Gateway: default gateway IP

• NTP servers: comma-separated NTP server addresses (recommended)"
			   continue ;;
			1) return 1 ;;  # Back
			255) return 255 ;;
			0) ;;
		esac

		local choice
		choice=$(<"$_TUI_TMP")
		[[ -n "$choice" ]] && default_item="$choice"

		case "$choice" in
			M)
				while :; do
					dlg --backtitle "$(ui_backtitle)" --title "$TUI2_TITLE_CLUSTER_MACHINE_NET" \
						--inputbox "$TUI2_MSG_NET_CIDR_PROMPT" 0 0 "$cl_network" \
						2>"$_TUI_TMP"
					[[ $? -ne 0 ]] && break
					local net_val
					net_val=$(<"$_TUI_TMP")
					if ! net_val=$(_normalize_cidr "$net_val"); then
						dlg --backtitle "$(ui_backtitle)" --msgbox \
							"Invalid CIDR format.\n\nExpected: IP/prefix (e.g. 10.0.0.0/24)" 0 0 || true
						continue
					fi
				cl_network="$net_val"
				break
			done
			;;
		S)
				while :; do
					dlg --backtitle "$(ui_backtitle)" --title "$TUI2_TITLE_CLUSTER_STARTING_IP" \
						--inputbox "$TUI2_MSG_NET_STARTING_IP_PROMPT" 0 0 "$cl_starting_ip" \
						2>"$_TUI_TMP"
					[[ $? -ne 0 ]] && break
					local sip_val
					sip_val=$(<"$_TUI_TMP")
					if [[ "$sip_val" == *,* ]]; then
						# Syntax only: the list length is checked when cluster.conf is verified
						if ! sip_val=$(normalize_starting_ip "$sip_val"); then
							dlg --backtitle "$(ui_backtitle)" --msgbox \
								"Invalid IP address.\n\nExpected one IP per node, the first one in full\n(e.g. 10.0.0.10,11,12,10.0.1.60)" 0 0 || true
							continue
						fi
					elif ! sip_val=$(_normalize_ip "$sip_val"); then
						dlg --backtitle "$(ui_backtitle)" --msgbox \
							"Invalid IP address.\n\nExpected format: N.N.N.N (e.g. 10.0.0.100)" 0 0 || true
						continue
					fi
				cl_starting_ip="$sip_val"
				break
			done
			;;
		A)
				while :; do
					dlg --backtitle "$(ui_backtitle)" --title "$TUI2_TITLE_CLUSTER_API_VIP" \
						--inputbox "$TUI2_MSG_NET_API_VIP_PROMPT" 0 0 "$cl_api_vip" \
						2>"$_TUI_TMP"
					[[ $? -ne 0 ]] && break
					local api_val
					api_val=$(<"$_TUI_TMP")
					# Strip leading zeros immediately (10.0.0.08 → 10.0.0.8)
					if ! api_val=$(_normalize_ip "$api_val"); then
						dlg --backtitle "$(ui_backtitle)" --msgbox \
							"Invalid IP address.\n\nExpected format: N.N.N.N (e.g. 10.0.0.200)" 0 0 || true
						continue
					fi
				cl_api_vip="$api_val"
				break
			done
			;;
		I)
				while :; do
					dlg --backtitle "$(ui_backtitle)" --title "$TUI2_TITLE_CLUSTER_INGRESS_VIP" \
						--inputbox "$TUI2_MSG_NET_INGRESS_VIP_PROMPT" 0 0 "$cl_ingress_vip" \
						2>"$_TUI_TMP"
					[[ $? -ne 0 ]] && break
					local ing_val
					ing_val=$(<"$_TUI_TMP")
					if ! ing_val=$(_normalize_ip "$ing_val"); then
						dlg --backtitle "$(ui_backtitle)" --msgbox \
							"Invalid IP address.\n\nExpected format: N.N.N.N (e.g. 10.0.0.201)" 0 0 || true
						continue
					fi
				cl_ingress_vip="$ing_val"
				break
			done
			;;
		D)
				while :; do
					dlg --backtitle "$(ui_backtitle)" --title "$TUI2_TITLE_CLUSTER_DNS" \
						--inputbox "$TUI2_MSG_NET_DNS_PROMPT" 0 0 "$cl_dns" \
						2>"$_TUI_TMP"
					[[ $? -ne 0 ]] && break
					local dns_val
					dns_val=$(<"$_TUI_TMP")
					dns_val=$(echo "$dns_val" | tr -s ' \t,' ',' | sed 's/^,//; s/,$//')
					if ! dns_val=$(_normalize_ip_list "$dns_val"); then
						dlg --backtitle "$(ui_backtitle)" --msgbox \
							"Invalid DNS entry.\n\nExpected: comma-separated IP addresses (e.g. 10.0.1.8,10.0.1.9)." 0 0 || true
						continue
					fi
				cl_dns="$dns_val"
				break
			done
			;;
		G)
				while :; do
					dlg --backtitle "$(ui_backtitle)" --title "$TUI2_TITLE_CLUSTER_GATEWAY" \
						--inputbox "$TUI2_MSG_NET_GATEWAY_PROMPT" 0 0 "$cl_gateway" \
						2>"$_TUI_TMP"
					[[ $? -ne 0 ]] && break
					local gw_val
					gw_val=$(<"$_TUI_TMP")
					if ! gw_val=$(_normalize_ip "$gw_val"); then
						dlg --backtitle "$(ui_backtitle)" --msgbox \
							"Invalid IP address.\n\nExpected format: N.N.N.N (e.g. 10.0.1.1)" 0 0 || true
						continue
					fi
				cl_gateway="$gw_val"
				break
			done
			;;
		N)
				while :; do
					dlg --backtitle "$(ui_backtitle)" --title "$TUI2_TITLE_CLUSTER_NTP" \
						--inputbox "$TUI2_MSG_NET_NTP_PROMPT" 0 0 "$cl_ntp" \
						2>"$_TUI_TMP"
					[[ $? -ne 0 ]] && break
					local ntp_val
					ntp_val=$(<"$_TUI_TMP")
					ntp_val=$(echo "$ntp_val" | tr -s ' \t,' ',' | sed 's/^,//; s/,$//')
					if ! ntp_val=$(_normalize_ip_or_host_list "$ntp_val"); then
						dlg --backtitle "$(ui_backtitle)" --msgbox \
							"Invalid NTP entry.\n\nExpected: comma-separated IPs or hostnames\n(e.g. 10.0.1.8,ntp.lab.local)" 0 0 || true
						continue
					fi
				cl_ntp="$ntp_val"
				break
			done
			;;
	esac
	done
}

# --- Page 3: Interfaces (menu-style with toggle) ---
_cluster_page_iface() {
	local default_item="P"
	# Normalize empty connection: "direct" in DIRECT mode, "mirror" otherwise
	if [[ -z "$cl_connection" ]]; then
		[[ "$_TUI_MODE" == "DIRECT" ]] && cl_connection="direct" || cl_connection="mirror"
	fi
	# Build connection help text based on available options in this mode
	local _conn_help
	case "$_TUI_MODE" in
		DIRECT) _conn_help="  - proxy: from public registries via HTTP proxy
  - direct: from public registries with direct internet" ;;
		DISCO)  _conn_help="  - mirror: from the local mirror registry" ;;
		*)      _conn_help="  - mirror: from the local mirror registry (default)
  - proxy: from public registries via HTTP proxy
  - direct: from public registries with direct internet" ;;
	esac
	while :; do
		local conn_display=""
		case "$cl_connection" in
			mirror|"")
				local _rh="" _rp=""
				if [[ -f "$ABA_ROOT/mirror/mirror.conf" ]]; then
					source <(cd "$ABA_ROOT/mirror" && normalize-mirror-conf) 2>/dev/null || true
					_rh="${reg_host:-}" _rp="${reg_port:-}"
				fi
				if [[ -n "$_rh" ]]; then
					conn_display="mirror (${_rh}${_rp:+:$_rp})"
				else
					conn_display="mirror"
				fi
				;;
			proxy)  conn_display="proxy (public registries)" ;;
			direct) conn_display="direct (public registries)" ;;
			*)      conn_display="$cl_connection" ;;
		esac

		# Build items — add MAC row for bare-metal
		local iface_items=(
			"P" "Ports:        $cl_ports"
			"V" "VLAN:         ${cl_vlan:-(none)}"
			"C" "Image source: $conn_display"
			"K" "SSH key:      ${cl_ssh_key:-~/.ssh/id_rsa}"
		)
		if [[ "$cl_platform" == "bm" ]]; then
			local mac_count=0
			[[ -n "$cl_macs" ]] && mac_count=$(macs_list_from_text "$cl_macs" | wc -l)
			mac_count=${mac_count// /}
			if [[ ${mac_count:-0} -gt 0 ]]; then
				iface_items+=("M" "MACs:        $mac_count entered")
			else
				iface_items+=("M" "MACs:        (none — paste to add)")
			fi
		fi
		# Width 62: prevents narrow dialog when "Image source" has short values (proxy/direct)
		# while still expanding for long FQDNs (mirror with registry host:port)
		dlg --backtitle "$(ui_backtitle)" --title "$TUI2_TITLE_CLUSTER_IFACE" \
			--cancel-label "$TUI2_BTN_BACK" \
			--ok-label "$TUI2_BTN_SELECT" \
			--extra-button --extra-label "$TUI2_BTN_NEXT" \
			--default-button ok \
			--help-button \
			--default-item "$default_item" \
			--menu "$TUI2_MSG_CLUSTER_IFACE" 0 62 0 \
			"${iface_items[@]}" \
			2>"$_TUI_TMP"
		local rc=$?

		case "$rc" in
			3)	# Next — require at least one port name
				if [[ -z "$cl_ports" ]]; then
					dlg --backtitle "$(ui_backtitle)" --msgbox \
						"Ports cannot be empty.\n\nEnter at least one interface name (e.g. ens160, ens1f0)." 0 0 || true
					continue
				fi
				return 0 ;;
			2) show_help "$TUI2_TITLE_CLUSTER_IFACE" \
"• Ports: network interface names (e.g. ens160, ens1f0)
  Multiple ports create a bond (e.g. ens1f0,ens1f1)
  Names are labels only — the MAC address determines the actual NIC.

• VLAN: optional 802.1Q VLAN tag

• Image source: where the cluster pulls container images from
${_conn_help}

• MACs (bare-metal only): paste one or more MAC addresses per node
  Ensures each node gets the correct IP via mac address mapping."
			   continue ;;
			1) return 1 ;;  # Back (Cancel button)
			255) return 255 ;;
			0) ;;  # Select (OK button)
		esac

		local choice
		choice=$(<"$_TUI_TMP")
		[[ -n "$choice" ]] && default_item="$choice"

		case "$choice" in
		P)
			while :; do
				dlg --backtitle "$(ui_backtitle)" --title "$TUI2_TITLE_CLUSTER_PORT_NAMES" \
					--inputbox "$TUI2_MSG_IFACE_PORT_PROMPT" 0 0 "$cl_ports" \
					2>"$_TUI_TMP"
				[[ $? -ne 0 ]] && break
				local ports_val
				ports_val=$(<"$_TUI_TMP")
				if [[ -n "$ports_val" ]] && ! _valid_port_names "$ports_val"; then
					dlg --backtitle "$(ui_backtitle)" --msgbox \
						"Invalid port name(s).\n\nOnly letters, digits, dots, dashes, underscores allowed.\nComma-separated for multiple (e.g. ens1f0,ens1f1)." 0 0 || true
					continue
				fi
				cl_ports="$ports_val"
				break
			done
			;;
		V)
			while :; do
				dlg --backtitle "$(ui_backtitle)" --title "$TUI2_TITLE_CLUSTER_VLAN" \
					--inputbox "$TUI2_MSG_IFACE_VLAN_PROMPT" 0 0 "$cl_vlan" \
					2>"$_TUI_TMP"
				[[ $? -ne 0 ]] && break
				local vlan_val
				vlan_val=$(<"$_TUI_TMP")
				if ! vlan_val=$(_normalize_uint "$vlan_val"); then
					dlg --backtitle "$(ui_backtitle)" --msgbox \
						"Invalid VLAN tag.\n\nMust be a number between 1 and 4094." 0 0 || true
					continue
				fi
				if [[ -n "$vlan_val" ]] && { [[ "$vlan_val" -lt 1 || "$vlan_val" -gt 4094 ]]; }; then
					dlg --backtitle "$(ui_backtitle)" --msgbox \
						"Invalid VLAN tag.\n\nMust be a number between 1 and 4094." 0 0 || true
					continue
				fi
				cl_vlan="$vlan_val"
				break
			done
			;;
		C)
			if [[ "$_TUI_MODE" == "DIRECT" ]]; then
				# Toggle: direct ↔ proxy (no "mirror" in DIRECT mode)
				case "$cl_connection" in
					direct) cl_connection="proxy" ;;
					*) cl_connection="direct" ;;
				esac
		elif [[ "$_TUI_MODE" == "DISCO" ]]; then
			# DISCO: only "mirror" is valid (no internet)
			if [[ "$cl_connection" != "mirror" ]]; then
				cl_connection="mirror"
				dlg --backtitle "$(ui_backtitle)" --msgbox \
					"In disconnected mode only \"mirror\" is available as an image source." 0 0 || true
			fi
		else
			# CONNO: Toggle mirror → proxy → direct → mirror
			case "$cl_connection" in
				mirror|"") cl_connection="proxy" ;;
				proxy) cl_connection="direct" ;;
				direct) cl_connection="mirror" ;;
			esac
		fi
			tui_log "Toggled connection to: $cl_connection"
			;;
		M)
			# Use --editbox (multi-line) instead of --inputbox (single-line) so users
			# can paste or type multiple MACs — one per line, as required for bare-metal
			local _mac_edit="${_TUI_TMP}.macs"
			echo "$cl_macs" > "$_mac_edit"
			dlg --backtitle "$(ui_backtitle)" --title "$TUI2_TITLE_CLUSTER_MAC_ADDRS" \
				--ok-label "$TUI2_BTN_SAVE" --cancel-label "$TUI2_BTN_CANCEL" \
				--editbox "$_mac_edit" 18 70 \
				2>"$_TUI_TMP"
			if [[ $? -eq 0 ]]; then
				local raw=$(<"$_TUI_TMP")
				# Checks live in macs_report (too few, duplicate, empty, not hex, not a MAC).
				# macs_canonicalize_text strips blank lines and surrounding whitespace.
				local _new_macs _rpt
				_new_macs=$(macs_canonicalize_text "$raw")
				_rpt=$(macs_report --text "$raw" --type "$cl_type" --workers "${cl_workers:-2}" --ports "$cl_ports")
				if printf '%s\n' "$_rpt" | grep -qE 'ERROR:|WARN:|NOT READY'; then
					# dialog turns real newlines into spaces unless --cr-wrap.
					if ! dlg --backtitle "$(ui_backtitle)" --title "$TUI2_TITLE_CLUSTER_MAC_ADDRS" \
						--yes-label "$TUI2_BTN_SAVE_ANYWAY" --no-label "$TUI2_BTN_CANCEL" \
						--cr-wrap \
						--yesno "$(printf '%s\n\nSave this list anyway?' "$_rpt")" 0 0; then
						rm -f "$_mac_edit"
						continue
					fi
				fi
				cl_macs="$_new_macs"
				tui_log "MAC addresses entered: $(printf '%s\n' "$cl_macs" | grep -c . || true)"
				_write_cluster_macs
			fi
			rm -f "$_mac_edit"
			;;
		K)
			dlg --backtitle "$(ui_backtitle)" --title "SSH Key" \
				--inputbox "Path to SSH private key:" 10 70 "$cl_ssh_key" \
				2>"$_TUI_TMP"
			if [[ $? -eq 0 ]]; then
				local key_val=$(<"$_TUI_TMP")
				_tui_reject_squote "$key_val" || continue
				# A bundle may set a relative key (ssh-key, next to ssh-key.pub in the
				# cluster dir). Keep it when OK is pressed on the unchanged value.
				if [[ -n "$key_val" && "$key_val" != "$cl_ssh_key" ]] && ! _valid_abs_path "$key_val"; then
					dlg --backtitle "$(ui_backtitle)" --msgbox \
						"Invalid path.\n\nMust start with / or ~ (e.g. ~/.ssh/id_rsa)." 0 0
					continue
				fi
				cl_ssh_key="$key_val"
			fi
			;;
	esac
	done
}

# --- Page 4: VM Resources (menu-style, only for vmw/kvm) ---
_cluster_page_vm() {
	local default_item="C"

	while :; do
		local items=()
		local _mem_disp="${cl_master_mem:+${cl_master_mem} GB}"; _mem_disp="${_mem_disp:-(not set)}"
		local _disk_disp="${cl_disk:+${cl_disk} GB}"; _disk_disp="${_disk_disp:-(not set)}"
		items+=("C" "Master CPUs:    ${cl_master_cpu:-(not set)}")
		items+=("R" "Master Memory:  $_mem_disp")
		if [[ "$cl_type" == "standard" ]]; then
			local _wmem_disp="${cl_worker_mem:+${cl_worker_mem} GB}"; _wmem_disp="${_wmem_disp:-(not set)}"
			items+=("W" "Worker CPUs:    ${cl_worker_cpu:-(not set)}")
			items+=("E" "Worker Memory:  $_wmem_disp")
		fi
		items+=("D" "Data disk:      $_disk_disp")
		items+=("A" "MAC template:   ${cl_mac_template:-(auto)}")

		dlg --backtitle "$(ui_backtitle)" --title "$TUI2_TITLE_CLUSTER_VM" \
			--cancel-label "$TUI2_BTN_BACK" \
			--ok-label "$TUI2_BTN_SELECT" \
			--extra-button --extra-label "$TUI2_BTN_NEXT" \
			--default-button ok \
			--help-button \
			--default-item "$default_item" \
			--menu "$(printf "$TUI2_MSG_CLUSTER_VM" "$cl_platform")" 0 0 0 \
			"${items[@]}" \
			2>"$_TUI_TMP"
		local rc=$?

		case "$rc" in
			3) return 0 ;;  # Next
			2) show_help "$TUI2_TITLE_CLUSTER_VM" \
"• Master CPUs: vCPU count per control-plane VM (min 4)

• Master Memory: RAM in GB per control-plane VM (min 16)

• Worker CPUs: vCPU count per worker VM (standard only, min 2)

• Worker Memory: RAM in GB per worker VM (standard only, min 8)

• Data disk: additional disk in GB (0 = no extra disk)

• MAC template: prefix for auto-generated VM MAC addresses (VMs only)
  (e.g. 00:50:56:xx — last 3 octets auto-filled)"
			   continue ;;
			1) return 1 ;;  # Back
			255) return 255 ;;
			0) ;;
		esac

		local choice
		choice=$(<"$_TUI_TMP")
		[[ -n "$choice" ]] && default_item="$choice"

		case "$choice" in
		C)
			while :; do
				dlg --backtitle "$(ui_backtitle)" --title "$TUI2_TITLE_CLUSTER_MASTER_CPU" \
					--inputbox "$TUI2_MSG_VM_MASTER_CPU_PROMPT" 0 0 "$cl_master_cpu" \
					2>"$_TUI_TMP"
				[[ $? -ne 0 ]] && break
				local val
				val=$(<"$_TUI_TMP")
				if ! val=$(_normalize_uint "$val"); then
					dlg --backtitle "$(ui_backtitle)" --msgbox "Must be at least 4." 0 0 || true
					continue
				fi
				if [[ -n "$val" ]] && [[ "$val" -lt 4 ]]; then
					dlg --backtitle "$(ui_backtitle)" --msgbox "Must be at least 4." 0 0 || true
					continue
				fi
			cl_master_cpu="$val"
			break
		done
		;;
	R)
			while :; do
				dlg --backtitle "$(ui_backtitle)" --title "$TUI2_TITLE_CLUSTER_MASTER_MEM" \
					--inputbox "$TUI2_MSG_VM_MASTER_MEM_PROMPT" 0 0 "$cl_master_mem" \
					2>"$_TUI_TMP"
				[[ $? -ne 0 ]] && break
				local val
				val=$(<"$_TUI_TMP")
				if ! val=$(_normalize_uint "$val"); then
					dlg --backtitle "$(ui_backtitle)" --msgbox "Must be at least 16 GB." 0 0 || true
					continue
				fi
				if [[ -n "$val" ]] && [[ "$val" -lt 16 ]]; then
					dlg --backtitle "$(ui_backtitle)" --msgbox "Must be at least 16 GB." 0 0 || true
					continue
				fi
			cl_master_mem="$val"
			break
		done
			;;
	W)
			while :; do
				dlg --backtitle "$(ui_backtitle)" --title "$TUI2_TITLE_CLUSTER_WORKER_CPU" \
					--inputbox "$TUI2_MSG_VM_WORKER_CPU_PROMPT" 0 0 "$cl_worker_cpu" \
					2>"$_TUI_TMP"
				[[ $? -ne 0 ]] && break
				local val
				val=$(<"$_TUI_TMP")
				if ! val=$(_normalize_uint "$val"); then
					dlg --backtitle "$(ui_backtitle)" --msgbox "Must be at least 2." 0 0 || true
					continue
				fi
				if [[ -n "$val" ]] && [[ "$val" -lt 2 ]]; then
					dlg --backtitle "$(ui_backtitle)" --msgbox "Must be at least 2." 0 0 || true
					continue
				fi
			cl_worker_cpu="$val"
			break
		done
		;;
	E)
			while :; do
				dlg --backtitle "$(ui_backtitle)" --title "$TUI2_TITLE_CLUSTER_WORKER_MEM" \
					--inputbox "$TUI2_MSG_VM_WORKER_MEM_PROMPT" 0 0 "$cl_worker_mem" \
					2>"$_TUI_TMP"
				[[ $? -ne 0 ]] && break
				local val
				val=$(<"$_TUI_TMP")
				if ! val=$(_normalize_uint "$val"); then
					dlg --backtitle "$(ui_backtitle)" --msgbox "Must be at least 8 GB." 0 0 || true
					continue
				fi
				if [[ -n "$val" ]] && [[ "$val" -lt 8 ]]; then
					dlg --backtitle "$(ui_backtitle)" --msgbox "Must be at least 8 GB." 0 0 || true
					continue
				fi
			cl_worker_mem="$val"
			break
		done
			;;
		D)
			while :; do
				dlg --backtitle "$(ui_backtitle)" --title "$TUI2_TITLE_CLUSTER_DATA_DISK" \
						--inputbox "$TUI2_MSG_VM_DISK_PROMPT" 0 0 "$cl_disk" \
						2>"$_TUI_TMP"
					[[ $? -ne 0 ]] && break
					local val
					val=$(<"$_TUI_TMP")
					if ! val=$(_normalize_uint "$val"); then
						dlg --backtitle "$(ui_backtitle)" --msgbox "Must be a non-negative number (0 = no extra disk)." 0 0 || true
						continue
					fi
				cl_disk="$val"
				break
			done
			;;
		A)
			dlg --backtitle "$(ui_backtitle)" --title "$TUI2_TITLE_CLUSTER_MAC_TEMPLATE" \
					--inputbox "$TUI2_MSG_VM_MAC_PROMPT" 0 0 "$cl_mac_template" \
					2>"$_TUI_TMP"
				if [[ $? -eq 0 ]]; then
					local _mac_val=$(<"$_TUI_TMP")
					if [[ -n "$_mac_val" ]] && ! _valid_mac_prefix "$_mac_val"; then
						dlg --backtitle "$(ui_backtitle)" --msgbox \
							"Invalid MAC prefix.\n\nExpected: 5 hex octets with trailing colon\ne.g. 00:50:56:1a:2b: or 00:50:56:xx:xx:\n\nUse 'x' for random hex (auto-generated per VM)." 0 0 || true
						continue
					fi
					cl_mac_template="$_mac_val"
				fi
				;;
		esac
	done
}

# --- Assemble command, show review page, execute install ---
_cluster_execute() {
	# cluster.conf is already up to date (_persist_cluster_draft writes after every page).
	# Just tell aba to use the existing config — no flags needed.
	local cmd="aba cluster --name $cl_name"

	# Step will be determined after review (bm gets ISO vs Install choice)
	local install_step="install"

	# Review page showing ALL values
	local fqdn="${cl_name}.${cl_domain:-${domain:-example.com}}"

	# Derive node counts
	local _nm=1 _nw=0
	case "$cl_type" in
		sno)      _nm=1; _nw=0 ;;
		compact)  _nm=3; _nw=0 ;;
		standard) _nm=3; _nw="${cl_workers:-2}" ;;
	esac
	local total_nodes=$(( _nm + _nw ))

	# Platform display
	local _plat_disp="$cl_platform"
	case "$cl_platform" in
		bm)  _plat_disp="Bare-metal (ISO only — you boot servers)" ;;
		vmw) _plat_disp="VMware/ESXi" ;;
		kvm) _plat_disp="Libvirt/KVM" ;;
	esac

	# Mirror registry name — source mirror.conf for reg_host/reg_port
	local _mirror_disp="(none — direct install)"
	if [[ "$cl_connection" != "direct" && "$_TUI_MODE" != "DIRECT" ]]; then
		local reg_host="${reg_host:-}" reg_port="${reg_port:-}"
		if [[ -f "$ABA_ROOT/mirror/mirror.conf" ]]; then
			source <(cd "$ABA_ROOT/mirror" && normalize-mirror-conf) 2>/dev/null || true
		fi
		_mirror_disp="${reg_host:-}${reg_host:+:}${reg_port:-}"
		[[ -z "$_mirror_disp" || "$_mirror_disp" == ":" ]] && _mirror_disp="(local mirror)"
	fi

	# Image source display (enrich with details)
	local _conn_disp="$cl_connection"
	if [[ -z "$_conn_disp" ]]; then
		[[ "$_TUI_MODE" == "DIRECT" ]] && _conn_disp="direct" || _conn_disp="mirror"
	fi
	case "$_conn_disp" in
		mirror)
			local _srh="${reg_host:-}" _srp="${reg_port:-}"
			[[ -n "$_srh" ]] && _conn_disp="mirror (${_srh}${_srp:+:$_srp})"
			;;
		proxy)  _conn_disp="proxy (public registries)" ;;
		direct) _conn_disp="direct (public registries)" ;;
	esac

	local summary="Review — Confirm before installing:\n\n"
	summary+="  Cluster:      $fqdn\n"
	summary+="  Type:         $cl_type$( [[ "$cl_type" == "sno" ]] && echo " (single node)" || echo " ($_nm $( (( _nm == 1 )) && echo master || echo masters), $_nw $( (( _nw == 1 )) && echo worker || echo workers) = $total_nodes nodes)")\n"
	summary+="  Platform:     $_plat_disp\n"
	summary+="  OpenShift:    ${ocp_version:-?} (${ocp_channel:-?})\n"
	local _mode_display
	case "$_TUI_MODE" in
		DISCO)  _mode_display="Fully Disconnected" ;;
		CONNO)  _mode_display="Partially Disconnected" ;;
		DIRECT) _mode_display="Fully Connected" ;;
		*)      _mode_display="$_TUI_MODE" ;;
	esac
	summary+="  Mode:         $_mode_display\n"
	summary+="  Mirror:       $_mirror_disp\n"
	summary+="\n"
	summary+="  Network:      ${cl_network:-(auto)}\n"
	summary+="  Starting IP:  ${cl_starting_ip:-(auto)}\n"
	if [[ "$cl_type" != "sno" ]]; then
		summary+="  API VIP:      ${cl_api_vip:-(auto: DNS)}\n"
		summary+="  Ingress VIP:  ${cl_ingress_vip:-(auto: DNS)}\n"
	fi
	summary+="  DNS:          ${cl_dns:-(auto)}\n"
	summary+="  Gateway:      ${cl_gateway:-(auto)}\n"
	summary+="  NTP:          ${cl_ntp:-(none)}\n"
	summary+="\n"
	summary+="  Ports:        ${cl_ports:-(default)}\n"
	[[ -n "$cl_vlan" ]] && summary+="  VLAN:         $cl_vlan\n"
	summary+="  Image source: $_conn_disp\n"
	summary+="  SSH key:      ${cl_ssh_key:-~/.ssh/id_rsa}\n"
	summary+="\n"
	if [[ "$cl_platform" != "bm" ]]; then
		local _r_mcpu="${cl_master_cpu:-(not set)}"
		local _r_mmem="${cl_master_mem:+${cl_master_mem} GB}"; _r_mmem="${_r_mmem:-(not set)}"
		summary+="  Master CPU:   $_r_mcpu\n"
		summary+="  Master Mem:   $_r_mmem\n"
		if [[ "$cl_type" == "standard" ]]; then
			local _r_wcpu="${cl_worker_cpu:-(not set)}"
			local _r_wmem="${cl_worker_mem:+${cl_worker_mem} GB}"; _r_wmem="${_r_wmem:-(not set)}"
			summary+="  Worker CPU:   $_r_wcpu\n"
			summary+="  Worker Mem:   $_r_wmem\n"
		fi
		local _r_disk="${cl_disk:+${cl_disk} GB}"; _r_disk="${_r_disk:-(not set)}"
		summary+="  Data disk:    $_r_disk\n"
		summary+="  MAC template: ${cl_mac_template:-(auto)}\n"
	fi
	if [[ -n "$cl_macs" && "$cl_platform" == "bm" ]]; then
		local mac_cnt _mac_line _mac_idx=0
		mac_cnt=$(echo "$cl_macs" | wc -l)
		while IFS= read -r _mac_line; do
			[ -z "$_mac_line" ] && continue
			_mac_idx=$(( _mac_idx + 1 ))
			if [[ $_mac_idx -eq 1 ]]; then
				summary+="  MACs:         $_mac_line\n"
			elif [[ $_mac_idx -le 6 ]]; then
				summary+="                $_mac_line\n"
			elif [[ $_mac_idx -eq 7 ]]; then
				summary+="                ... ($mac_cnt total)\n"
				break
			fi
		done <<< "$cl_macs"
	fi
	# Direct and proxy installs download the release. Mirror installs use images already stored.
	if [[ "${cl_connection:-}" == "direct" || "${cl_connection:-}" == "proxy" || ( -z "${cl_connection:-}" && "$_TUI_MODE" == "DIRECT" ) ]]; then
		local _isc="$ABA_ROOT/mirror/data/imageset-config.yaml"
		local platform_bytes=0 _est=""
		if [[ -s "$_isc" ]]; then
			_est=$("$ABA_ROOT/scripts/estimate-isc-size.sh" --shell --isc "$_isc" --arch "${ABA_ARCH:-amd64}" 2>/dev/null) || _est=""
			if [[ -n "$_est" ]]; then
				eval "$_est"
			fi
			if [[ "${platform_bytes:-0}" -gt 0 ]]; then
				local _gb=$((1024 * 1024 * 1024))
				local _n=$(( (platform_bytes + _gb - 1) / _gb ))
				summary+="\n  Estimated size: ~${_n} GB\n"
			fi
		fi
	fi
	while :; do
		dlg --backtitle "$(ui_backtitle)" --title "$TUI2_TITLE_CLUSTER_INSTALL" \
			--yes-label "$TUI2_BTN_INSTALL" \
			--no-label "$TUI2_BTN_BACK" \
			--yesno "$summary" 0 0
		local rc=$?
		case "$rc" in
			0) break ;;  # Install
			1) return 1 ;;  # Back to edit
			255) return 255 ;;
		esac
	done

	# Full continuous install for all platforms (BM asks appear via ask()/PROMPT).
	# Do not force --step iso on bare-metal — that was the old three-stop Make flow.
	cmd="$cmd --step $install_step"

	tui_log "Installing cluster ($install_step): $cmd"

	local cluster_dir="$ABA_ROOT/$cl_name"

	# Write macs.conf if MACs were entered (bare-metal)
	if [[ -n "$cl_macs" && "$cl_platform" == "bm" ]]; then
		mkdir -p "$cluster_dir"
		echo "$cl_macs" > "$cluster_dir/macs.conf"
		tui_log "Wrote ${cluster_dir}/macs.conf with $(echo "$cl_macs" | wc -l) entries"
	fi

	# Platform config check before executing
	_check_platform_config "$cl_name" "$cl_platform" || return 1

	# Long operation — same progress UI for bm/vmw/kvm (unified PLAN path).
	# Do NOT inject --yes: BM edit/boot ask() gates must surface as PROMPT;
	# vmw/kvm have no ask gates so the dialog just runs through.
	local rc=0
	_exec_with_progress "$cmd" "Install Cluster: $fqdn"
	rc=$?
	if [[ $rc -eq 2 ]]; then
		# No PLAN events — interactive terminal so BM asks still work
		_exec_in_terminal "$cmd" "Install Cluster: $fqdn"
		rc=$?
	fi

	# After successful install in mirror mode, offer to configure OperatorHub
	if [[ $rc -eq 0 && "$_TUI_MODE" != "DIRECT" && -f "$ABA_ROOT/$cl_name/.install-complete" ]]; then
		dlg --backtitle "$(ui_backtitle)" --title "Configure OperatorHub" \
			--yes-label "Yes, apply now" \
			--no-label "No, later" \
			--yesno "Cluster $fqdn installed successfully!\n\n\
Run 'Configure OperatorHub' (aba day2) to set up:\n\
  • OperatorHub catalog sources\n\
  • Image content source policies\n\
  • Release signature verification\n\n\
This is needed for operators and upgrades to work\n\
from your mirror registry." 0 0
		if [[ $? -eq 0 ]]; then
			_exec_with_progress "aba --dir $cl_name day2 --yes" "Configure OperatorHub: $fqdn"
			[[ $? -eq 2 ]] && confirm_and_execute "aba --dir $cl_name day2" "Configure OperatorHub: $fqdn"
		fi
	fi

	return 0
}

# =============================================================================
# Cluster Install (with platform config check + auto-monitor)
# =============================================================================




# --- Platform config check ---
_check_platform_config() {
	local dir="$1"
	local plat="${2:-$platform}"

	case "$plat" in
		vmw)
			if [[ ! -s "$dir/vmware.conf" && ! -s vmware.conf && ! -s "$HOME/.vmware.conf" ]]; then
				_platform_config_missing "VMware" "vmware.conf" \
					"vcenter_fqdn, vcenter_user, vcenter_pass, datacenter, datastore, network, folder, cluster"
				return $?
			fi
			;;
		kvm)
			if [[ ! -s "$dir/kvm.conf" && ! -s kvm.conf && ! -s "$HOME/.kvm.conf" ]]; then
				_platform_config_missing "KVM" "kvm.conf" \
					"libvirt_uri, storage_pool, network"
				return $?
			fi
			;;
	esac
	return 0
}

_platform_config_missing() {
	local name="$1" path="$2" fields="$3"

	dlg --backtitle "$(ui_backtitle)" --title "$name Configuration Required" \
		--yes-label "Configure Now" \
		--no-label "$TUI2_BTN_CANCEL" \
		--yesno "\n$name configuration ($path) is required but not found.\n\nFields needed: $fields\n\nConfigure now?" 0 0
	local rc=$?
	[[ $rc -ne 0 ]] && return 1

	case "$path" in
		vmware.conf) _configure_vmw_form ;;
		kvm.conf)    _configure_kvm_form ;;
	esac
}

# =============================================================================
# Monitor Cluster Installation (re-attach to wait-for install-complete)
# =============================================================================

cluster_monitor() {
	tui_log "Action: Monitor Cluster Installation"

	if ! select_cluster "$TUI2_TITLE_CLUSTER_MONITOR" "Select installing cluster to monitor:" "installing"; then
		return 1
	fi

	local _cl="$SELECTED_CLUSTER"
	# monitor-install declares its own step, so the progress dialog can show it.
	_exec_with_progress "aba --dir $_cl mon --yes" "$TUI2_TITLE_CLUSTER_MONITOR"
	local rc=$?
	[[ $rc -eq 2 ]] && confirm_and_execute "aba --dir $_cl mon" "$TUI2_TITLE_CLUSTER_MONITOR" && rc=$?

	# After successful monitor completion in mirror mode, offer to configure OperatorHub
	if [[ $rc -eq 0 && "$_TUI_MODE" != "DIRECT" && -f "$ABA_ROOT/$_cl/.install-complete" ]]; then
		local _fqdn
		_fqdn=$(cluster_display_name "$_cl")
		dlg --backtitle "$(ui_backtitle)" --title "Configure OperatorHub" \
			--yes-label "Yes, apply now" \
			--no-label "No, later" \
			--yesno "Cluster $_fqdn is ready!\n\n\
Run 'Configure OperatorHub' (aba day2) to set up:\n\
  • OperatorHub catalog sources\n\
  • Image content source policies\n\
  • Release signature verification\n\n\
This is needed for operators and upgrades to work\n\
from your mirror registry." 0 0
		if [[ $? -eq 0 ]]; then
			_exec_with_progress "aba --dir $_cl day2 --yes" "Configure OperatorHub: $_fqdn"
			[[ $? -eq 2 ]] && confirm_and_execute "aba --dir $_cl day2" "Configure OperatorHub: $_fqdn"
		fi
	fi
}

# =============================================================================
# Delete Cluster
# =============================================================================

cluster_delete() {
	tui_log "Action: Delete Cluster"

	if ! select_cluster "$TUI2_TITLE_CLUSTER_DELETE" "Select cluster to delete:"; then
		return 1
	fi

	local cl_display="$SELECTED_CLUSTER_DISPLAY"

	# Installed platform is state.sh. Do not source cluster.conf here:
	# normalize-cluster-conf prints export lines, and those values leak
	# into the next aba cluster (Make forwards them as if they were flags).
	local _plat
	_plat=$(cluster_installed_platform "$ABA_ROOT/$SELECTED_CLUSTER" 2>/dev/null) || _plat=""
	if [[ -z "$_plat" ]]; then
		source <(normalize-aba-conf) 2>/dev/null || true
		_plat="${platform:-bm}"
	fi

	local _del_msg _del_help
	if [[ "$_plat" == "bm" ]]; then
		_del_msg="Delete cluster '$cl_display'?\n\nThis removes cluster state files only.\nThe physical servers are left running — decommission them manually."
		_del_help="Delete removes cluster state and generated resources\n\
(kubeconfig, manifests, ISOs, state markers).\n\
The cluster directory and cluster.conf are kept.\n\n\
On bare-metal, nodes are left powered — decommission them manually.\n\
To fully decommission, reinstall or wipe the servers yourself."
	else
		_del_msg="Delete cluster '$cl_display'?\n\nThis removes all cluster state and destroys the VMs.\nThis action cannot be undone."
		_del_help="Delete removes cluster state and generated resources\n\
(kubeconfig, manifests, ISOs, state markers) and destroys the VMs.\n\
The cluster directory and cluster.conf are kept.\n\n\
On virtualized platforms (VMware, KVM), the VMs are also destroyed."
	fi

	while true; do
		dlg --backtitle "$(ui_backtitle)" --title "$TUI2_TITLE_CLUSTER_DELETE" \
			--yes-label "Delete" --no-label "$TUI2_BTN_CANCEL" \
			--help-button --help-label "Help" \
			--defaultno --yesno "$_del_msg" 0 0
		local rc=$?
		case $rc in
			0) break ;;
			2)
				dlg --backtitle "$(ui_backtitle)" --title "Delete Cluster – Help" \
					--msgbox "$_del_help" 0 0
				continue
				;;
			*) return 1 ;;
		esac
	done

	confirm_and_execute "aba --dir $SELECTED_CLUSTER delete" "$TUI2_TITLE_CLUSTER_DELETE: $cl_display"
}

# =============================================================================
# Advanced Menu
# =============================================================================

tui_advanced_menu() {
	tui_log "Action: Advanced Menu"
	local default_item="P"

	while :; do
		local adv_items=()
		# Platform config (view/edit vmware.conf or kvm.conf)
		local _plat_label="Platform Settings"
		source <(normalize-aba-conf) 2>/dev/null || true
		_plat_label="Platform Settings (${platform:-bm})"
		adv_items+=("P" "$_plat_label")
		if [[ "${_TUI_MODE:-}" != "DIRECT" ]] && mirror_available; then
			adv_items+=("S" "Stop Mirror Registry")
			adv_items+=("T" "Start Mirror Registry")
			adv_items+=("U" "Uninstall Mirror Registry (destructive)")
		fi
		if [[ "${_CLUSTER_MON_AVAIL}" == "true" ]]; then
			adv_items+=("F" "Monitor Cluster Installation (re-attach)")
		fi
		# Mode switches (normally auto-detected; here for manual override)
		adv_items+=("" "──── Switch Mode ───────────────────")
		case "$_TUI_MODE" in
			CONNO)
				adv_items+=("X" "Switch to Fully Connected (direct)")
				adv_items+=("Z" "Switch to Fully Disconnected")
				;;
			DIRECT)
				adv_items+=("X" "Switch to Partially Disconnected (mirror)")
				;;
			DISCO)
				adv_items+=("X" "Switch to Partially Disconnected (mirror)")
				adv_items+=("Y" "Switch to Fully Connected (direct)")
				;;
		esac
		adv_items+=("" "──── Danger Zone ───────────────────")
		# Always listed when a cluster exists. On bare metal, _day2_refresh
		# explains and returns; it does not offer to destroy VMs.
		if [[ "${_CLUSTER_DAY2_AVAIL}" == "true" ]]; then
			adv_items+=("W" "Refresh Cluster (recreate VMs, new install)")
		fi
		if [[ "$_TUI_MODE" != "DISCO" ]]; then
			adv_items+=("R" "Clean ABA (remove config and state)")
		fi

		dlg --backtitle "$(ui_backtitle)" --title "$TUI2_TITLE_ADVANCED" \
			--default-item "$default_item" \
			--cancel-label "$TUI2_BTN_BACK" \
			--help-button \
			--menu "Advanced operations (use with care):" 0 0 0 \
			"${adv_items[@]}" \
			2>"$_TUI_TMP"
		local rc=$?

		[[ $rc -eq 1 || $rc -eq 255 ]] && return 0

		if [[ $rc -eq 2 ]]; then
			dlg --backtitle "$(ui_backtitle)" --title "Advanced Menu Help" \
				--msgbox "\
P - Platform Settings: View or edit your hypervisor configuration\n\
    (vmware.conf for vSphere, kvm.conf for KVM/libvirt).\n\n\
U - Uninstall Mirror Registry: Removes the mirror registry container\n\
    and ALL mirrored data. You will need to re-sync images after reinstall.\n\n\
S - Stop Mirror Registry: Stops the registry service without removing\n\
    data or configuration. Use before copying the data directory.\n\n\
T - Start Mirror Registry: Starts a previously stopped registry.\n\n\
F - Monitor Cluster Installation: Re-attach to a running install\n\
    and wait for completion. Rarely needed since ABA auto-detects.\n\n\
X/Y/Z - Switch Mode: Manually switch between Connected, Partially\n\
    Disconnected, and Fully Disconnected workflows.\n\n\
W - Refresh Cluster: Destroys existing VMs and triggers a fresh\n\
    installation from scratch. All current cluster data is lost.\n\
    On bare metal this explains that there are no VMs to recreate.\n\n\
R - Clean ABA: Removes configuration and state files so you can\n\
    reconfigure from scratch. Keeps downloaded CLI tools, mirror\n\
    installers, and saved image archives. Use 'aba reset --force'\n\
    from the command line for a full factory reset." 0 0
			continue
		fi

		local choice
		choice=$(<"$_TUI_TMP")
		[[ -n "$choice" ]] && default_item="$choice"

		case "$choice" in
		"W")
			_day2_refresh
			;;
		"R")
			dlg --backtitle "$(ui_backtitle)" --title "$TUI2_TITLE_ADVANCED" \
				--yes-label "Clean" --no-label "$TUI2_BTN_CANCEL" \
				--defaultno --yesno "Clean ABA configuration?\n\nThis will remove configuration, state files, and mirror installers.\nImage archives (mirror_*.tar) and CLI tools are kept.\n\nEquivalent to: aba clean\n\nFor a full factory reset, use: aba reset --force (CLI)" 0 0
			[[ $? -ne 0 ]] && continue
			confirm_and_execute "aba clean" "Clean ABA"
			return 0
			;;
			"P")
				source <(normalize-aba-conf) 2>/dev/null || true
				local _default_ptag="M"
				case "${platform:-bm}" in
					vmw) _default_ptag="V" ;;
					kvm) _default_ptag="K" ;;
				esac
				dlg --backtitle "$(ui_backtitle)" --title "Platform Settings" \
					--default-item "$_default_ptag" \
					--cancel-label "$TUI2_BTN_BACK" \
					--menu "Select platform to configure:" 0 0 0 \
					"M"  "Bare Metal" \
					"V"  "VMware vSphere" \
					"K"  "KVM/libvirt" \
					2>"$_TUI_TMP"
				[[ $? -ne 0 ]] && continue
				local _ptag
				_ptag=$(<"$_TUI_TMP")
				case "$_ptag" in
					V)
						replace-value-conf -q -n platform -v vmw -f "$ABA_ROOT/aba.conf"
						platform=vmw
						_configure_platform_file "vmware.conf" "VMware/ESXi"
						;;
					K)
						replace-value-conf -q -n platform -v kvm -f "$ABA_ROOT/aba.conf"
						platform=kvm
						_configure_platform_file "kvm.conf" "KVM/libvirt"
						;;
					M)
						replace-value-conf -q -n platform -v bm -f "$ABA_ROOT/aba.conf"
						platform=bm
						tui_log "Platform set to bare metal"
						;;
				esac
				;;
			"S")
				_exec_with_progress "aba --dir mirror stop --yes" "Stop Mirror Registry" _invalidate_mirror_cache
				[[ $? -eq 2 ]] && confirm_and_execute "aba --dir mirror stop" "Stop Mirror Registry" _invalidate_mirror_cache
				;;
			"T")
				_exec_with_progress "aba --dir mirror start --yes" "Start Mirror Registry" _invalidate_mirror_cache
				[[ $? -eq 2 ]] && confirm_and_execute "aba --dir mirror start" "Start Mirror Registry" _invalidate_mirror_cache
				;;
			"U")
				source <(cd "$ABA_ROOT/mirror" && normalize-mirror-conf) 2>/dev/null || true
				local _unreg_host="${reg_host:-localhost}"
				local _delete_data=""
				dlg --backtitle "$(ui_backtitle)" --title "$TUI2_TITLE_UNINSTALL_MIRROR" \
					--ok-label "Uninstall" --cancel-label "$TUI2_BTN_CANCEL" \
					--separate-output \
					--checklist "Uninstall the mirror registry on: ${_unreg_host}\n\nThe registry service will be stopped and removed.\nThe data directory is preserved by default (images survive for reinstall).\n\nOptional:" 0 0 1 \
					"delete-data" "Also delete the data directory (images will be lost)" off \
					2>"$_TUI_TMP"
				[[ $? -ne 0 ]] && continue
				grep -q 'delete-data' "$_TUI_TMP" && _delete_data="--delete-data"
				_exec_with_progress "aba --dir mirror uninstall --yes${_delete_data:+ $_delete_data}" "Uninstall Mirror Registry" _invalidate_mirror_cache
				if [ $? -eq 2 ]; then
					confirm_and_execute "aba --dir mirror uninstall${_delete_data:+ $_delete_data}" "Uninstall Mirror Registry" _invalidate_mirror_cache
				fi
				;;
			"F")
				cluster_monitor
				;;
			"X")
				case "$_TUI_MODE" in
					CONNO)
						_TUI_MODE="DIRECT"
						aba_podman_check_start
						tui_log "Advanced: switching to DIRECT mode"
						return 0
						;;
					DIRECT)
						_TUI_MODE="CONNO"
						aba_podman_check_start
						tui_log "Advanced: switching to CONNO mode"
						return 0
						;;
					DISCO)
						disco_reset "CONNO"
						return $?
						;;
				esac
				;;
			"Y")
				if [[ "$_TUI_MODE" == "DISCO" ]]; then
					disco_reset "DIRECT"
					return $?
				fi
				;;
			"Z")
				if [[ "$_TUI_MODE" == "CONNO" ]]; then
					dlg --backtitle "$(ui_backtitle)" \
						--title "Warning: Switching to Fully Disconnected Mode" \
						--defaultno \
						--yesno "\
Switching to Fully Disconnected mode on the same host is not\n\
the standard workflow.\n\n\
Fully Disconnected mode is designed for air-gapped environments.\n\
The recommended workflow is:\n\n\
  1. Create an Install Bundle in Partially Disconnected (this) mode\n\
     (aba bundle, or aba save + aba tar)\n\
  2. Transfer the bundle to the disconnected environment\n\
  3. Unpack the bundle, install aba and run aba/TUI there\n\n\
Continue only if you know what you are doing." 0 0 || continue
					_ensure_offline_prereqs || continue
					_TUI_MODE="DISCO"
					_TUI_DISCO_FROM_CONNO=true
					tui_log "Advanced: switching to DISCO mode (user confirmed warning)"
					return 0
				fi
				;;
		esac
	done
}

# =============================================================================
# Day-2 Operations
# =============================================================================

cluster_day2_menu() {
	tui_log "Action: Day-2 / Cluster Management menu"
	local default_item="R"

	while :; do
		dlg --backtitle "$(ui_backtitle)" --title "$TUI2_TITLE_DAY2_MENU" \
			--cancel-label "$TUI2_BTN_BACK" \
			--help-button \
			--default-item "$default_item" \
			--menu "$TUI2_MSG_DAY2_MENU" 0 0 0 \
			"" "──── Configuration ────────────────" \
			"R" "Configure OperatorHub$( [[ "$_TUI_MODE" != "DIRECT" ]] && echo ' (after mirror load/sync)')" \
			"N" "Network Time Protocol (NTP)" \
			"O" "OpenShift Update Service (OSUS)" \
			"V" "Virtualization Boot Sources" \
			"" "──── Status ───────────────────────" \
			"S" "Cluster status" \
			"L" "Cluster Login Terminal" \
			"H" "SSH into Rendezvous Server" \
			"" "──── Lifecycle ────────────────────" \
			"U" "Upgrade cluster" \
			"G" "Graceful cluster shutdown" \
			"T" "Graceful cluster startup" \
			"" "──── Cleanup ──────────────────────" \
			"C" "Clean (remove artifacts, retry install)" \
			"D" "Delete cluster" \
			2>"$_TUI_TMP"
		local rc=$?

		case "$rc" in
			2)
				show_help "$TUI2_HELP_TITLE_DAY2" \
"Configuration:
• Configure OperatorHub: applies Day-2 config (IDMS, CatalogSources, OperatorHub, etc.)
• NTP: configures Network Time Protocol on all cluster nodes
• OSUS: installs the OpenShift Update Service operator for upgrades
• Virtualization Boot Sources: configures VM boot source images for disconnected OCP Virt

Status:
• Cluster status: shows cluster operators and node status
• Cluster Login Terminal: opens a shell logged into the cluster (oc ready)
• SSH: opens an interactive SSH session on the Rendezvous Server

Lifecycle:
• Upgrade: upgrade cluster to a newer OpenShift version
• Shutdown: graceful cluster shutdown (waits for completion)
• Startup: graceful cluster startup (powers on VMs)

Cleanup:
• Clean: remove generated artifacts to retry a failed install (refused if installed)
• Delete: destroy VMs and remove cluster state (required before re-install)

Navigation:
• Arrow keys / Tab — move between items and buttons
• Enter — select highlighted item
• ESC — go back to the main menu"
				continue
				;;
			0) ;;
			1|255) return 0 ;;
		esac

		local choice
		choice=$(<"$_TUI_TMP")
		[[ -n "$choice" ]] && default_item="$choice"

		case "$choice" in
			R) _day2_run "day2" ;;
			N) _day2_run "day2-ntp" ;;
			O) _day2_run_osus ;;
			V) _day2_run_virt ;;
			S) _day2_status ;;
			L) _day2_login ;;
			H) _day2_ssh ;;
			U) _day2_upgrade ;;
			G) _day2_shutdown ;;
			T) _day2_startup ;;
			C) _day2_clean ;;
			D) _day2_delete ;;
		esac
	done
}

_day2_run() {
	local target="$1"

	if ! select_installed_cluster "$TUI2_TITLE_DAY2_MENU" "Select cluster for Day-2:"; then
		return 1
	fi

	local _cmd="aba --dir $SELECTED_CLUSTER $target"
	local _title="Day-2: $target"

	# Try progress dialog first; falls back to confirm_and_execute if the
	# script doesn't emit PLAN events (returns 2).
	_exec_with_progress "$_cmd --yes" "$_title"
	local rc=$?
	[[ $rc -eq 2 ]] && confirm_and_execute "$_cmd" "$_title" && rc=$?
	return $rc
}

_day2_run_osus() {
	if ! select_installed_cluster "$TUI2_TITLE_DAY2_MENU" "Select cluster for Day-2:"; then
		return 1
	fi

	# Pre-check: warn if Cincinnati operator is not available on the cluster.
	# No kubeconfig: nothing to check. oc runs against a private copy.
	if ! (
		cd "$ABA_ROOT/$SELECTED_CLUSTER" || exit 0
		source <(normalize-cluster-conf) 2>/dev/null || true
		use_cluster_auth || exit 0
		timeout 5 oc get packagemanifest cincinnati-operator >/dev/null 2>&1
	); then
		dlg --backtitle "$(ui_backtitle)" --title "$TUI2_TITLE_CLUSTER_OSUS_WARN" \
			--yes-label "$TUI2_BTN_CONTINUE" \
			--no-label "$TUI2_BTN_CANCEL" \
			--yesno "$TUI2_MSG_OSUS_WARNING" 0 0
		[[ $? -ne 0 ]] && return 0
	fi

	local _cmd="aba --dir $SELECTED_CLUSTER day2-osus"
	local _title="Day-2: day2-osus"
	_exec_with_progress "$_cmd --yes" "$_title"
	local rc=$?
	[[ $rc -eq 2 ]] && confirm_and_execute "$_cmd" "$_title" && rc=$?
	return $rc
}

_day2_run_virt() {
	if ! select_installed_cluster "$TUI2_TITLE_DAY2_MENU" "Select cluster for Day-2:"; then
		return 1
	fi

	# Pre-check: warn if kubevirt-hyperconverged is not available on the cluster.
	# No kubeconfig: nothing to check. oc runs against a private copy.
	if ! (
		cd "$ABA_ROOT/$SELECTED_CLUSTER" || exit 0
		source <(normalize-cluster-conf) 2>/dev/null || true
		use_cluster_auth || exit 0
		timeout 5 oc get packagemanifest kubevirt-hyperconverged >/dev/null 2>&1
	); then
		dlg --backtitle "$(ui_backtitle)" --title "$TUI2_TITLE_DAY2_VIRT" \
			--yes-label "$TUI2_BTN_CONTINUE" \
			--no-label "$TUI2_BTN_CANCEL" \
			--yesno "The 'kubevirt-hyperconverged' operator is not available on the cluster.\n\nOpenShift Virtualization must be mirrored and available before configuring boot sources.\n\nContinue anyway?" 0 0
		[[ $? -ne 0 ]] && return 0
	fi

	local _cmd="aba --dir $SELECTED_CLUSTER day2-virt"
	local _title="Day-2: day2-virt"
	_exec_with_progress "$_cmd --yes" "$_title"
	local rc=$?
	[[ $rc -eq 2 ]] && confirm_and_execute "$_cmd" "$_title" && rc=$?
	return $rc
}

# --- Status: oc get co + oc get nodes ---
_day2_status() {
	if ! select_installed_cluster "$TUI2_TITLE_DAY2_STATUS" "Select cluster for status:"; then
		return 1
	fi

	local cl_display="$SELECTED_CLUSTER_DISPLAY"
	local cl_dir="$SELECTED_CLUSTER"
	tui_log "Running status check on $cl_display"

	dlg --backtitle "$(ui_backtitle)" --title "$TUI2_TITLE_DAY2_STATUS" \
		--infobox "Fetching status for $cl_display ...\n\nThis may take a moment if the cluster is slow to respond." 0 0

	local output_file
	output_file=$(mktemp)

	local kc
	kc=$(
		cd "$ABA_ROOT/$cl_dir" || exit 0
		source <(normalize-cluster-conf) 2>/dev/null || true
		# Hidden copy. --keep is the cluster file aba shell shows; do not
		# take that file and delete it when this dialog closes.
		# The private file is removed here: this subshell may already have
		# an EXIT trap, and use_cluster_auth will not replace that trap.
		use_cluster_auth >/dev/null || exit 0
		_handoff=$(mktemp "$HOME/.aba/tmp/kubeconfig.XXXXXX")
		cp -p "$KUBECONFIG" "$_handoff"
		chmod 600 "$_handoff"
		rm -f "$KUBECONFIG"
		printf '%s\n' "$_handoff"
	)

	# No file: do not fall through to the shell's default kubeconfig.
	# The host is only for the unreachable message. Reachability is the shared probe.
	local _api_host="" _api_port="" _api_up=true
	if [[ ! -s "$kc" ]]; then
		_api_up=false
	else
		_api_host=$(KUBECONFIG="$kc" oc config view --minify -o jsonpath='{.clusters[0].cluster.server}' 2>/dev/null \
			| sed 's|https\?://||; s|/.*||')
		if [[ "$_api_host" == *:* ]]; then
			_api_port="${_api_host##*:}"               # extract port (host:6443 → 6443)
			_api_host="${_api_host%%:*}"               # extract host (host:6443 → host)
		else
			_api_port="6443"                           # default API port
		fi
		cluster_api_reachable "$kc" || _api_up=false
	fi

	trap : INT
	{
	if [[ "$_api_up" == "false" ]]; then
		echo "═══ Cluster API Unreachable ($cl_display) ═══"
		echo ""
		if [[ ! -s "$kc" ]]; then
			echo "No kubeconfig for this cluster."
		else
			echo "Cannot connect to API server at ${_api_host}:${_api_port:-6443}"
			echo "The cluster may be shut down or the network is unreachable."
		fi
		echo ""
	else
		echo "═══ Cluster Operators ($cl_display) ═══"
		echo ""
		cd "$ABA_ROOT"
		KUBECONFIG="$kc" oc get co --request-timeout=5s 2>&1 || echo "(Cluster API unreachable)"
		echo ""
		echo "═══ Nodes ($cl_display) ═══"
		echo ""
		KUBECONFIG="$kc" oc get nodes --request-timeout=5s 2>&1 || echo "(Cluster API unreachable)"
		echo ""
		echo "═══ Non-Ready Pods ($cl_display) ═══"
		echo ""
		KUBECONFIG="$kc" oc get po -A --sort-by=.status.conditions[-1].lastTransitionTime --request-timeout=5s 2>&1 \
			| awk '{split($3, arr, "/"); if (arr[1] != arr[2] && $4 != "Completed") print}' \
			|| echo "(Cluster API unreachable)"
		echo ""
		echo "═══ Upgrade Status ($cl_display) ═══"
		echo ""
		KUBECONFIG="$kc" oc adm upgrade --request-timeout=5s 2>&1 || echo "(Cluster API unreachable)"
		echo ""
	fi
	echo "═══ Cluster Info ($cl_display) ═══"
	echo ""
	aba --dir "$cl_dir" info 2>&1 || echo "(Unable to retrieve cluster info)"
} > "$output_file" 2>&1
	# Restore global TUI INT handler (trap - INT would reset to SIG_DFL)
	trap 'exit 0' HUP TERM INT

	sed -i -r 's/\x1B\[[0-9;]*[mK]//g; s/\x1B\(B//g' "$output_file"

	dlg --backtitle "$(ui_backtitle)" --title "$TUI2_TITLE_DAY2_STATUS: $cl_display" \
		--exit-label "$TUI2_BTN_BACK" \
		--textbox "$output_file" 0 0
	rm -f "$output_file"
	[[ -n "$kc" && -f "$kc" ]] && rm -f "$kc"
}

# --- Cluster Login Terminal ---
_day2_login() {
	if ! select_installed_cluster "$TUI2_TITLE_DAY2_LOGIN" "Select cluster to log into:"; then
		return 1
	fi

	tui_log "Cluster Login Terminal: $SELECTED_CLUSTER_DISPLAY"

	_tui_redirect_restore
	clear

	cd "$ABA_ROOT"
	# Close flock fd so the subshell doesn't hold the TUI lock.
	(aba --dir "$SELECTED_CLUSTER" terminal) {ABA_TUI_FLOCK_FD}>&-
	local _login_rc=$?

	# Only show "Press ENTER" if the shell exited normally (login failure already handled)
	if [[ $_login_rc -eq 0 ]]; then
		echo
		read -rp "Press ENTER to return to TUI..."
	fi
	_tui_redirect_activate
}

# --- SSH into Rendezvous Server ---
_day2_ssh() {
	# Find clusters that have a rendezvousIP (no install-complete probe needed)
	local -a _ssh_candidates=()
	local dir
	for dir in $(list_cluster_dirs); do
		[[ -f "$ABA_ROOT/$dir/iso-agent-based/rendezvousIP" ]] && _ssh_candidates+=("$dir")
	done

	if [[ ${#_ssh_candidates[@]} -eq 0 ]]; then
		dlg --backtitle "$(ui_backtitle)" --msgbox "No clusters with a rendezvous IP found.\nCreate an ISO first." 0 0
		return 1
	elif [[ ${#_ssh_candidates[@]} -eq 1 ]]; then
		SELECTED_CLUSTER="${_ssh_candidates[0]}"
	else
		# Multiple candidates — let user choose (no install probe)
		if ! select_cluster "$TUI2_TITLE_DAY2_SSH" "Select cluster for SSH:"; then
			return 1
		fi
	fi

	local cl_display
	cl_display=$(cluster_display_name "$SELECTED_CLUSTER")
	tui_log "SSH into Rendezvous Server of $cl_display"

	_tui_redirect_restore
	clear
	echo "═══════════════════════════════════════════════════════════════"
	echo "  SSH into Rendezvous Server of: $cl_display"
	echo "  Type 'exit' to return to TUI"
	echo "═══════════════════════════════════════════════════════════════"
	echo

	cd "$ABA_ROOT/$SELECTED_CLUSTER"

	# Subshell: normalize-cluster-conf exports every key. Sourcing it in
	# this shell would leak that cluster into the next aba cluster run.
	local _ssh_key
	_ssh_key=$(
		source <(normalize-cluster-conf) 2>/dev/null || true
		echo "${ssh_key_file:-~/.ssh/id_rsa}"
	)
	local _ssh_ip
	_ssh_ip=$(cat iso-agent-based/rendezvousIP 2>/dev/null)

	if [[ -z "$_ssh_ip" ]]; then
		echo "Error: rendezvous IP not found for $cl_display"
		cd "$ABA_ROOT" || true
		read -rp "Press ENTER to return to TUI..."
		_tui_redirect_activate
		return 1
	fi

	# local: cluster_ssh_id_opts sets ssh_id_opts in the caller's scope.
	# The TUI does not set INFO_ABA, so the notice is printed with echo.
	local ssh_id_opts=()
	if ! cluster_ssh_id_opts "$_ssh_key"; then
		echo "No private SSH key at $_ssh_key: ssh tries ssh-agent and the ~/.ssh default keys."
		echo "If that fails, set SSH Key on the cluster page to your private key outside the aba dir (e.g. ~/.ssh/<key>)."
		echo
	fi

	aba_info "Running: ssh ${ssh_id_opts[*]} core@$_ssh_ip"

	# SSH with session-only KUBECONFIG and oc completion (no changes to core user's env)
	# Close flock fd so SSH session doesn't inherit and hold the TUI lock
	ssh -t -F ~/.aba/ssh.conf "${ssh_id_opts[@]}" core@"$_ssh_ip" \
		"bash --rcfile <(echo '
source /etc/bashrc 2>/dev/null
_kc=\$(sudo find /etc/kubernetes -name lb-ext.kubeconfig 2>/dev/null | head -1)
if [ -n \"\$_kc\" ]; then
	_tmp=\$(mktemp)
	if sudo cp \"\$_kc\" \"\$_tmp\" && chmod 600 \"\$_tmp\"; then
		export KUBECONFIG=\"\$_tmp\"
		trap \"rm -f \$_tmp\" EXIT
	else
		rm -f \"\$_tmp\"
	fi
fi
source <(oc completion bash 2>/dev/null) 2>/dev/null
unset _kc _tmp
') -i" {ABA_TUI_FLOCK_FD}>&-
	local _ssh_rc=$?
	[[ $_ssh_rc -ne 0 ]] && echo -e "\n\e[31mSSH failed (exit code $_ssh_rc)\e[0m"

	cd "$ABA_ROOT"
	echo
	read -rp "Press ENTER to return to TUI..."
	_tui_redirect_activate
}

# Pre-flight: show Upgradeable=False so the user can fix it, then retry a
# normal upgrade. Continue does not pass --force. Force stays a separate,
# explicit bypass. Returns 0=proceed, 1=cancel.
_upgrade_preflight_check() {
	local cluster_dir="$1"
	local _adm_out _kc

	dlg --backtitle "$(ui_backtitle)" --infobox "\nChecking upgrade prerequisites..." 0 0
	_adm_out=$(
		cd "$ABA_ROOT/$cluster_dir" || exit 0
		source <(normalize-cluster-conf) 2>/dev/null || true
		use_cluster_auth || exit 0
		oc adm upgrade 2>&1
	) || true

	if echo "$_adm_out" | grep -q "Upgradeable=False"; then
		local _wrapped _header _text
		_wrapped=$(echo "$_adm_out" | fold -s -w 72 | sed 's/$/\\n/' | tr -d '\n')
		_header="The cluster reports Upgradeable=False.\nA normal upgrade will not start while this gate is in place.\n\nRead the details below and fix what they ask for,\nthen click Continue.\nContinue starts a normal upgrade. It does not bypass the gate.\nIf the issues are still present, the upgrade stops.\n\nForce on the upgrade menu is the only bypass,\nand only when you turn it on yourself.\n\n"
		_text="${_header}${_wrapped}"
		dlg --backtitle "$(ui_backtitle)" --title "Upgrade Gate Detected" \
			--yes-label "Continue" --no-label "Cancel" \
			--defaultno \
			--yesno "$_text" 0 0
		return $?
	fi
	return 0
}

# --- Upgrade cluster ---
_day2_upgrade() {
	if ! select_installed_cluster "$TUI2_TITLE_DAY2_UPGRADE" "Select cluster to upgrade:"; then
		return 1
	fi

	# Fetch available versions via machine-readable output
	dlg --backtitle "$(ui_backtitle)" --infobox "\nFetching available upgrade versions for $SELECTED_CLUSTER_DISPLAY...\n\n(If OSUS is installed, may need to wait for the update graph to refresh)" 0 0
	local _shell_out _shell_err _dry_rc=0
	_shell_err=$(mktemp)
	_shell_out=$(aba --dir "$SELECTED_CLUSTER" upgrade --dry-run --shell 2>"$_shell_err") || _dry_rc=$?
	eval "$_shell_out"

	local _sorted=() _conditional=()
	read -ra _sorted <<< "${upgrade_versions:-}"
	read -ra _conditional <<< "${upgrade_conditional:-}"

	if [[ $_dry_rc -ne 0 && ${#_sorted[@]} -eq 0 ]]; then
		local _err_msg
		_err_msg=$(<"$_shell_err")
		rm -f "$_shell_err"
		_err_msg=$(echo "$_err_msg" | grep -v '^\[ABA\] Warning:' | sed 's/\[ABA\] //')
		local _err_escaped="${_err_msg//$'\n'/\\n}"
		dlg --backtitle "$(ui_backtitle)" --title "Upgrade Check Failed" \
			--msgbox "Failed to query available versions (exit $_dry_rc).\n\n${_err_escaped:-(unknown error)}" 0 0
		return 1
	fi
	rm -f "$_shell_err"

	if [[ ${#_sorted[@]} -eq 0 && ${#_conditional[@]} -eq 0 ]]; then
		local _upgrade_hint=""
		case "$_TUI_MODE" in
			CONNO)
				_upgrade_hint="To add newer versions to the mirror:\n  1. Mirror Payload (P) → Prepare Upgrade (U)\n  2. Day-2 → Configure OperatorHub (D → R)\n  3. Then retry Upgrade here"
				;;
			DISCO)
				_upgrade_hint="To upgrade in a disconnected environment:\n\n  On the connected host:\n    1. Prepare Upgrade for Transfer (U)\n    2. Copy mirror/data/*.tar to this host's mirror/data/\n\n  On this host:\n    3. Load images (L) — unpacks upgrade bundle automatically\n    4. Day-2 → Configure OperatorHub (D → R)\n    5. Then retry Upgrade here\n\nIf you already copied new archives, have you loaded them (L)?"
				;;
			*)
				_upgrade_hint="Ensure newer OpenShift versions are available in the mirror,\nthen retry Upgrade here."
				;;
		esac
		dlg --backtitle "$(ui_backtitle)" --title "$TUI2_TITLE_DAY2_UPGRADE" \
			--msgbox "No available upgrade versions found for $SELECTED_CLUSTER_DISPLAY.\n\n$_upgrade_hint" 0 0
		return 1
	fi

	local opt_force="OFF"
	local _cur_minor="${upgrade_current_ver%.*}"

	# Build a lookup set for conditional versions
	local -A _cond_set=()
	local _cv
	for _cv in "${_conditional[@]}"; do _cond_set[$_cv]=1; done

	# Default to the safest choice: z-stream first, then minor, then conditional
	local default_item="M"
	for v in "${_sorted[@]}"; do
		[[ "${v%.*}" == "$_cur_minor" ]] && default_item="$v" && break
	done
	[[ "$default_item" == "M" ]] && default_item="${_sorted[0]:-${_conditional[0]:-M}}"

	while :; do
		# Build menu header
		local _header="Current: ${upgrade_current_ver:-?}"
		[[ -n "${upgrade_channel:-}" ]] && _header="$_header (${upgrade_channel})"
		if [[ "${upgrade_osus:-}" == "true" ]]; then
			_header="$_header \\Z2[OSUS]\\Zn"
		else
			_header="$_header \\Z1[no OSUS]\\Zn"
			_header="$_header\n\\Z1⚠ Upgrade paths cannot be validated without OSUS.\\Zn"
			_header="$_header\n\\Z1  Install OSUS first: Day-2 → OSUS (recommended).\\Zn"
		fi
		_header="$_header\nNote: The update channel will be switched automatically if needed."

		# Classify versions into z-stream and minor upgrade groups
		local _zstream=() _minor=()
		for v in "${_sorted[@]}"; do
			if [[ "${v%.*}" == "$_cur_minor" ]]; then
				_zstream+=("$v")
			else
				_minor+=("$v")
			fi
		done

		# Build version items: z-stream first (safest), then minor
		local items=() _first=1
		if [[ ${#_zstream[@]} -gt 0 ]]; then
			items+=("" "──── Z-stream (${_cur_minor}) ─────────────")
			for v in "${_zstream[@]}"; do
				items+=("$v" "")
			done
		fi
		if [[ ${#_minor[@]} -gt 0 ]]; then
			local _minor_ver="${_minor[0]%.*}"
			items+=("" "──── Minor upgrade (${_cur_minor} → ${_minor_ver}) ──")
			for v in "${_minor[@]}"; do
				if [[ $_first -eq 1 ]]; then
					items+=("$v" "(newest)")
					_first=0
				else
					items+=("$v" "")
				fi
			done
		fi

		# Always show conditional versions inline (annotated)
		if [[ ${#_conditional[@]} -gt 0 ]]; then
			items+=("" "──── Conditional (not recommended) ───")
			for v in "${_conditional[@]}"; do
				items+=("$v" "\\Z1(conditional)\\Zn known issues")
			done
		fi

		items+=("M" "Manual entry...")
		items+=("" "──── Options ────────────────────")
		items+=("F" "Force (bypass safety checks):  $opt_force")

		dlg --backtitle "$(ui_backtitle)" --title "$TUI2_TITLE_DAY2_UPGRADE" \
			--ok-label "Upgrade" \
			--cancel-label "$TUI2_BTN_BACK" \
			--help-button \
			--default-item "$default_item" \
			--menu "$_header\nSelect target version for $SELECTED_CLUSTER_DISPLAY:" 0 0 0 \
			"${items[@]}" \
			2>"$_TUI_TMP"
		local rc=$?

		case $rc in
			2)
				dlg --backtitle "$(ui_backtitle)" --title "Upgrade Help" \
					--msgbox "\
Select a target version to upgrade the cluster.\n\n\
Z-stream upgrades (e.g. 4.21.20 → 4.21.26) are patch updates\n\
within the same minor version.\n\n\
Minor upgrades (e.g. 4.21 → 4.22) move to a new feature release.\n\n\
Versions marked (conditional) have known issues — selecting one\n\
will show the details before proceeding.\n\n\
The Force option bypasses cluster-side safety checks.\n\
Only use Force in test/lab environments.\n\n\
Tip: Install OSUS (Day-2 → OSUS) for validated upgrade paths\n\
(recommended). Enforces admin acknowledgment gates." 0 0
				continue
				;;
			1|255) return 1 ;;
			0) ;;
		esac

		local choice
		choice=$(<"$_TUI_TMP")
		[[ -n "$choice" ]] && default_item="$choice"

		# Handle toggles and selections
		if [[ "$choice" == "F" ]]; then
			[[ "$opt_force" == "OFF" ]] && opt_force="ON" || opt_force="OFF"
			continue
		elif [[ "$choice" == "M" ]]; then
			:
		elif _is_version_string "$choice"; then
			# Confirm if conditional version selected
			if [[ -n "${_cond_set[$choice]:-}" ]]; then
				dlg --backtitle "$(ui_backtitle)" --title "Conditional Version" \
					--defaultno \
					--yes-label "Proceed" --no-label "$TUI2_BTN_BACK" \
					--yesno "Version $choice is \\Z1conditional (not recommended)\\Zn.\n\nThis version has known issues. Red Hat does not\nrecommend upgrading to it unless specifically advised.\n\nProceed with upgrade to $choice?" 0 0
				[[ $? -ne 0 ]] && continue
			fi
			_upgrade_preflight_check "$SELECTED_CLUSTER" || continue
			local _cmd="aba --dir $SELECTED_CLUSTER upgrade --to $choice"
			[[ -n "${_cond_set[$choice]:-}" ]] && _cmd="$_cmd --allow-not-recommended"
			[[ "$opt_force" == "ON" ]] && _cmd="$_cmd --force"
			_exec_with_progress "$_cmd --yes" \
				"$TUI2_TITLE_DAY2_UPGRADE: $SELECTED_CLUSTER_DISPLAY → $choice"
			local _rc=$?
			[[ $_rc -eq 2 ]] && confirm_and_execute "$_cmd" \
				"$TUI2_TITLE_DAY2_UPGRADE: $SELECTED_CLUSTER_DISPLAY → $choice"
			return
		else
			continue
		fi

		# Manual entry
		dlg --backtitle "$(ui_backtitle)" --title "$TUI2_TITLE_DAY2_UPGRADE" \
			--ok-label "Upgrade" \
			--cancel-label "$TUI2_BTN_BACK" \
			--inputbox "Enter target version for $SELECTED_CLUSTER_DISPLAY:\n\n(Format: X.Y.Z or X.Y.Z-rc.N, e.g. 4.21.15 or 4.22.0-rc.1)" 0 0 "" \
			2>"$_TUI_TMP"
		[[ $? -ne 0 ]] && return 1

		local target_ver
		target_ver=$(<"$_TUI_TMP")
		if [[ -z "$target_ver" ]]; then
			dlg --backtitle "$(ui_backtitle)" --msgbox "No version entered." 0 0
			continue
		fi
		if ! _is_version_string "$target_ver"; then
			dlg --backtitle "$(ui_backtitle)" --msgbox "Invalid version format: '$target_ver'\n\nExpected format: X.Y.Z or X.Y.Z-rc.N (e.g. 4.21.15 or 4.22.0-rc.1)" 0 0
			continue
		fi
		if [[ -n "${upgrade_current_ver:-}" ]] && ! is_version_greater "$target_ver" "$upgrade_current_ver"; then
			dlg --backtitle "$(ui_backtitle)" --msgbox \
				"Cannot upgrade: version '$target_ver' is not higher than current '$upgrade_current_ver'." 0 0
			continue
		fi
		_upgrade_preflight_check "$SELECTED_CLUSTER" || continue
		local _cmd="aba --dir $SELECTED_CLUSTER upgrade --to $target_ver"
		[[ "$opt_force" == "ON" ]] && _cmd="$_cmd --force"
		_exec_with_progress "$_cmd --yes" \
			"$TUI2_TITLE_DAY2_UPGRADE: $SELECTED_CLUSTER_DISPLAY → $target_ver"
		local _rc=$?
		[[ $_rc -eq 2 ]] && confirm_and_execute "$_cmd" \
			"$TUI2_TITLE_DAY2_UPGRADE: $SELECTED_CLUSTER_DISPLAY → $target_ver"
		return
	done
}


# --- Graceful Cluster Shutdown ---
_day2_shutdown() {
	if ! select_installed_cluster "$TUI2_TITLE_DAY2_SHUTDOWN" "Select cluster to shut down:"; then
		return 1
	fi

	local cl_display="$SELECTED_CLUSTER_DISPLAY"

	dlg --backtitle "$(ui_backtitle)" --title "$TUI2_TITLE_DAY2_SHUTDOWN" \
		--yes-label "Shutdown" --no-label "$TUI2_BTN_CANCEL" \
		--defaultno --yesno "Gracefully shut down cluster '$cl_display'?\n\nThis will cordon, drain and shutdown all nodes.\nThe operation will wait until shutdown is complete." 0 0
	[[ $? -ne 0 ]] && return 0

	local _cmd="aba --dir $SELECTED_CLUSTER shutdown --wait"
	_exec_with_progress "$_cmd --yes" "$TUI2_TITLE_DAY2_SHUTDOWN: $cl_display"
	local rc=$?
	[[ $rc -eq 2 ]] && confirm_and_execute "$_cmd" "$TUI2_TITLE_DAY2_SHUTDOWN: $cl_display" && rc=$?
	return $rc
}

# --- Graceful Cluster Startup ---
_day2_startup() {
	if ! select_installed_cluster "$TUI2_TITLE_DAY2_STARTUP" "Select cluster to start:"; then
		return 1
	fi

	local cl_display="$SELECTED_CLUSTER_DISPLAY"
	local _start_msg="This will power on the cluster VMs."
	# Installed platform is this cluster's state.sh. aba.conf can change
	# after install, and sourcing cluster.conf would leak into later runs.
	local _plat
	_plat=$(cluster_installed_platform "$ABA_ROOT/$SELECTED_CLUSTER" 2>/dev/null) || _plat=""
	if [[ -z "$_plat" ]]; then
		source <(normalize-aba-conf) 2>/dev/null || true
		_plat="${platform:-bm}"
	fi
	[[ "$_plat" == "bm" ]] && _start_msg="This will wait for bare-metal servers to come online."

	dlg --backtitle "$(ui_backtitle)" --title "$TUI2_TITLE_DAY2_STARTUP" \
		--yes-label "Start" --no-label "$TUI2_BTN_CANCEL" \
		--yesno "Start cluster '$cl_display'?\n\n$_start_msg" 0 0
	[[ $? -ne 0 ]] && return 0

	# Do not pass --yes on bare metal: the power-on ask() must surface as a
	# progress PROMPT. vmw/kvm have no such gate, so --yes keeps VM start quiet.
	local _startup_cmd="aba --dir $SELECTED_CLUSTER startup"
	[[ "$_plat" != "bm" ]] && _startup_cmd+=" --yes"
	_exec_with_progress "$_startup_cmd" "$TUI2_TITLE_DAY2_STARTUP: $cl_display"
	local rc=$?
	[[ $rc -eq 2 ]] && confirm_and_execute "aba --dir $SELECTED_CLUSTER startup" "$TUI2_TITLE_DAY2_STARTUP: $cl_display" && rc=$?
	return $rc
}

# --- Refresh (recreate VMs, trigger new install) ---
_day2_refresh() {
	if ! select_cluster "$TUI2_TITLE_DAY2_REFRESH" "Select cluster to refresh:"; then
		return 1
	fi

	local cl_display="$SELECTED_CLUSTER_DISPLAY"
	local _plat
	_plat=$(cluster_installed_platform "$ABA_ROOT/$SELECTED_CLUSTER" 2>/dev/null) || _plat=""
	if [[ -z "$_plat" ]]; then
		source <(normalize-aba-conf) 2>/dev/null || true
		_plat="${platform:-bm}"
	fi
	if [[ "$_plat" == "bm" ]]; then
		dlg --backtitle "$(ui_backtitle)" --title "$TUI2_TITLE_DAY2_REFRESH" \
			--msgbox "Refresh recreates virtual machines.\n\n'$cl_display' was installed on bare metal, so there are no VMs to recreate." 0 0 || true
		return 0
	fi

	dlg --backtitle "$(ui_backtitle)" --title "$TUI2_TITLE_DAY2_REFRESH" \
		--yes-label "Refresh" --no-label "$TUI2_BTN_CANCEL" \
		--defaultno --yesno "Refresh cluster '$cl_display'?\n\nThis will destroy existing VMs and trigger a fresh installation.\nAll current cluster data will be lost.\n\nThis action cannot be undone!" 0 0
	[[ $? -ne 0 ]] && return 0

	confirm_and_execute "aba --dir $SELECTED_CLUSTER refresh" "$TUI2_TITLE_DAY2_REFRESH: $cl_display"
}

# --- Clean cluster dir (retry install) ---
_day2_clean() {
	if ! select_cluster "$TUI2_TITLE_DAY2_CLEAN" "Select cluster to clean:"; then
		return 1
	fi

	local cl_display="$SELECTED_CLUSTER_DISPLAY"
	local _cl_path="$ABA_ROOT/$SELECTED_CLUSTER"

	# Installed clusters must be deleted — clean would strip agent-config and orphan VMs.
	if [ -f "$_cl_path/.install-complete" ]; then
		dlg --backtitle "$(ui_backtitle)" --title "$TUI2_TITLE_DAY2_CLEAN" \
			--msgbox "Cluster '$cl_display' is installed.\n\nClean is refused while .install-complete exists — it would remove install/agent config and leave VMs running.\n\nUse Day-2 → Delete cluster first, then install again." 0 0 || true
		return 0
	fi

	dlg --backtitle "$(ui_backtitle)" --title "$TUI2_TITLE_DAY2_CLEAN" \
		--yes-label "Clean" --no-label "$TUI2_BTN_CANCEL" \
		--defaultno --yesno "Clean cluster '$cl_display'?\n\nThis removes generated artifacts (ISO, install-config, etc.)\nso you can retry a failed/incomplete installation.\n\nCluster configuration (cluster.conf) is preserved.\nVMs are not destroyed (use Delete for that)." 0 0
	[[ $? -ne 0 ]] && return 0

	confirm_and_execute "aba --dir $SELECTED_CLUSTER clean" "$TUI2_TITLE_DAY2_CLEAN: $cl_display"
}

# --- Delete cluster (reuses existing cluster_delete, now accessed from Day-2 menu) ---
_day2_delete() {
	cluster_delete
}
