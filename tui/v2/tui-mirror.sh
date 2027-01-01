#!/usr/bin/env bash
# =============================================================================
# TUI v2 — Mirror Operations (save, sync, bundle, operators, ISC)
# =============================================================================
# Mirror-related menu actions for CONNO mode.
#
# Usage: source tui/v2/tui-mirror.sh

# --- BASH_SOURCE guard ---
if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
	echo "This file should be sourced, not executed directly."
	exit 1
fi

# Legacy wrapper — delegates to _tui_prompt_password in tui-lib.sh
_prompt_password() {
	_tui_prompt_password "Enter registry password (min 8 chars, no whitespace or quotes):" 8
}

# =============================================================================
# Shared mirror.conf menu editor (review / local install / remote install)
# -----------------------------------------------------------------------------
# Keeps ONE menu loop implementation; variants differ only in prompts, SSH rows,
# help text, Continue/Next semantics, validation on proceed, and post-loop actions.
# =============================================================================

_mirror_config_menu_loop() {
	local _variant="$1"
	local mcf="$ABA_ROOT/mirror/mirror.conf"
	local dlg_title dlg_prompt dlg_extra dlg_h dlg_w dlg_mh
	local dlg_help_title=""
	local dlg_help_body=""
	local m_host="" m_port="" m_user="" m_pw="" m_path="" m_vendor="" m_datadir=""
	local m_ssh_user="" m_ssh_key=""
	local -a dlg_items=()

	if [[ ! -f "$mcf" ]]; then
		# force=yes: skip edit_file/vi — TUI Mirror Configuration dialog is the editor (#B92)
		make -sC "$ABA_ROOT/mirror" mirror.conf force=yes 2>/dev/null || true
	fi
	if [[ -f "$mcf" ]]; then
		source <(cd "$ABA_ROOT/mirror" && normalize-mirror-conf) 2>/dev/null || true
	fi

	m_port="${reg_port:-8443}"
	m_user="${reg_user:-init}"
	m_pw="${reg_pw:-p4ssw0rd}"
	m_path="${reg_path:-/ocp4/openshift4}"
	m_vendor="${reg_vendor:-auto}"
	m_datadir="${data_dir:-~}"

	case "$_variant" in
		review)
			m_host="${reg_host:-$(hostname -f 2>/dev/null || hostname)}"
			m_ssh_user="${reg_ssh_user:-}"
			m_ssh_key="${reg_ssh_key:-}"
			dlg_title="Mirror Configuration"
			dlg_prompt="Mirror will be installed as part of this operation.\nReview/edit settings, then press Continue:"
			dlg_extra="$TUI2_BTN_CONTINUE"
			dlg_h=18
			dlg_w=70
			dlg_mh=7
			dlg_help_title="Mirror Configuration"
			dlg_help_body="These settings will be used to install the mirror registry:

  • Hostname — FQDN for the registry (must resolve to this host)
  • Port — registry listen port (default 8443)
  • Username — registry login user
  • Password — registry login password
  • Image path — namespace path for mirrored images
  • Vendor — auto (detects arch), Quay, Docker, or OMR
  • Data dir — storage location for images

Press 'Continue' when ready. The mirror will be installed automatically."
			dlg_items=(
				"H"  "Hostname:     $m_host"
				"P"  "Port:         $m_port"
				"U"  "Username:     $m_user"
				"W"  "Password:     ${m_pw:+(set)}"
				"I"  "Image path:   $m_path"
				"V"  "Vendor:       $m_vendor"
				"D"  "Data dir:     $m_datadir"
			)
			;;
		local)
			m_host="${reg_host:-$(hostname -f 2>/dev/null || hostname)}"
			m_ssh_user="${reg_ssh_user:-}"
			m_ssh_key="${reg_ssh_key:-}"
			dlg_title="Mirror Configuration (local)"
			dlg_prompt="Configure local mirror registry — select a row to edit:"
			dlg_extra="$TUI2_BTN_NEXT"
			dlg_h=18
			dlg_w=70
			dlg_mh=7
			dlg_help_title="Mirror Configuration"
			dlg_help_body="Configure settings for the local mirror registry:

  • Hostname — FQDN for the registry (must resolve to this host)
  • Port — registry listen port (default 8443)
  • Username — registry login user
  • Password — registry login password
  • Image path — namespace path for mirrored images
  • Vendor — auto (detects arch), Quay, Docker, or OMR
  • Data dir — storage location for images"
			dlg_items=(
				"H"  "Hostname:     $m_host"
				"P"  "Port:         $m_port"
				"U"  "Username:     $m_user"
				"W"  "Password:     ${m_pw:+(set)}"
				"I"  "Image path:   $m_path"
				"V"  "Vendor:       $m_vendor"
				"D"  "Data dir:     $m_datadir"
			)
			;;
		remote)
			m_host="${reg_host:-}"
			m_ssh_user="${reg_ssh_user:-root}"
			m_ssh_key="${reg_ssh_key:-$HOME/.ssh/id_rsa}"
			dlg_title="Mirror Configuration (remote)"
			dlg_prompt="Configure remote mirror registry — select a row to edit:"
			dlg_extra="$TUI2_BTN_NEXT"
			dlg_h=20
			dlg_w=70
			dlg_mh=9
			dlg_help_title="Mirror Configuration (Remote)"
			dlg_help_body="Configure settings for the remote mirror registry:

  • Hostname — FQDN of the remote registry host
  • SSH user — SSH login user on the remote host
  • SSH key — path to SSH private key for remote access
  • Port — registry listen port (default 8443)
  • Username — registry login user
  • Password — registry login password
  • Image path — namespace path for mirrored images
  • Vendor — auto (detects arch), Quay, Docker, or OMR
  • Data dir — storage location on remote host"
			dlg_items=(
				"H"  "Hostname:     ${m_host:-(enter FQDN)}"
				"S"  "SSH user:     $m_ssh_user"
				"K"  "SSH key:      $m_ssh_key"
				"P"  "Port:         $m_port"
				"U"  "Username:     $m_user"
				"W"  "Password:     ${m_pw:+(set)}"
				"I"  "Image path:   $m_path"
				"V"  "Vendor:       $m_vendor"
				"D"  "Data dir:     $m_datadir"
			)
			;;
		*)
			tui_log "ERROR: unknown mirror menu variant '$_variant'"
			return 1
			;;
	esac

	local default_item="H"

	while :; do
		if [[ "$_variant" != "remote" ]]; then
			dlg_items[1]="Hostname:     ${m_host}"
			dlg_items[3]="Port:         ${m_port}"
			dlg_items[5]="Username:     ${m_user}"
			dlg_items[7]="Password:     ${m_pw:+(set)}"
			dlg_items[9]="Image path:   ${m_path}"
			dlg_items[11]="Vendor:       ${m_vendor}"
			dlg_items[13]="Data dir:     ${m_datadir}"
		else
			dlg_items[1]="Hostname:     ${m_host:-(enter FQDN)}"
			dlg_items[3]="SSH user:     ${m_ssh_user}"
			dlg_items[5]="SSH key:      ${m_ssh_key}"
			dlg_items[7]="Port:         ${m_port}"
			dlg_items[9]="Username:     ${m_user}"
			dlg_items[11]="Password:     ${m_pw:+(set)}"
			dlg_items[13]="Image path:   ${m_path}"
			dlg_items[15]="Vendor:       ${m_vendor}"
			dlg_items[17]="Data dir:     ${m_datadir}"
		fi

		dlg --backtitle "$(ui_backtitle)" --title "$dlg_title" \
			--default-item "$default_item" \
			--ok-label "$TUI2_BTN_SELECT" \
			--extra-button --extra-label "$dlg_extra" \
			--cancel-label "$TUI2_BTN_BACK" \
			--help-button \
			--menu "$dlg_prompt" "$dlg_h" "$dlg_w" "$dlg_mh" \
			"${dlg_items[@]}" \
			2>"$_TUI_TMP"
		local rc=$?

		case "$rc" in
			2)
				show_help "$dlg_help_title" "$dlg_help_body"
				continue
				;;
			3)
				if [[ "$_variant" == "remote" ]]; then
					if [[ -z "$m_host" ]]; then
						dlg --backtitle "$(ui_backtitle)" --msgbox "Hostname is required for remote install." 0 0
						default_item="H"
						continue
					fi
				fi
				break
				;;
			1|255)
				return 1
				;;
			0) ;;
		esac

		local field
		field=$(<"$_TUI_TMP")
		[[ -n "$field" ]] && default_item="$field"

		case "$field" in
			H)
				if [[ "$_variant" == "remote" ]]; then
					dlg --backtitle "$(ui_backtitle)" --inputbox "Remote registry hostname (FQDN):" 10 70 "$m_host" 2>"$_TUI_TMP"
				else
					dlg --backtitle "$(ui_backtitle)" --inputbox "Registry hostname (FQDN):" 10 70 "$m_host" 2>"$_TUI_TMP"
				fi
				if [[ $? -eq 0 ]]; then
					m_host=$(<"$_TUI_TMP")
					_tui_reject_squote "$m_host" || continue
					if [[ -n "$m_host" ]] && ! _valid_fqdn "$m_host"; then
						dlg --backtitle "$(ui_backtitle)" --msgbox \
							"Invalid hostname.\n\nMust be a valid FQDN (e.g. registry.example.com).\nIP addresses are not supported (TLS certificates require hostnames)." 0 0
						continue
					fi
					replace-value-conf -q -n reg_host -v "$m_host" -f "$mcf"
				fi
				;;
			P)
				dlg --backtitle "$(ui_backtitle)" --inputbox "\nRegistry port:" 10 50 "$m_port" 2>"$_TUI_TMP"
				if [[ $? -eq 0 ]]; then
					m_port=$(<"$_TUI_TMP")
					if [[ -n "$m_port" ]] && ! _valid_port "$m_port"; then
						dlg --backtitle "$(ui_backtitle)" --msgbox \
							"Invalid port.\n\nMust be a number between 1 and 65535." 0 0
						continue
					fi
					replace-value-conf -q -n reg_port -v "$m_port" -f "$mcf"
				fi
				;;
			U)
				dlg --backtitle "$(ui_backtitle)" --inputbox "\nRegistry username:" 10 50 "$m_user" 2>"$_TUI_TMP"
				if [[ $? -eq 0 ]]; then
					m_user=$(<"$_TUI_TMP")
					_tui_reject_squote "$m_user" || continue
					if [[ -n "$m_user" ]] && ! _valid_username "$m_user"; then
						dlg --backtitle "$(ui_backtitle)" --msgbox \
							"Invalid username.\n\nMust start with a letter or underscore,\nfollowed by letters, digits, dots, hyphens, or underscores." 0 0
						continue
					fi
					replace-value-conf -q -n reg_user -v "$m_user" -f "$mcf"
				fi
				;;
			W)
				_tui_prompt_password "Enter registry password (min 8 chars, no whitespace or quotes/backtick/dollar):" 8
				if [[ $? -eq 0 ]]; then
					m_pw=$(<"$_TUI_TMP")
					# Pre-quote: passwords may contain $, \, `, " etc. that must stay literal
					replace-value-conf -q -n reg_pw -v "'$m_pw'" -f "$mcf"
				fi
				;;
			I)
				dlg --backtitle "$(ui_backtitle)" --inputbox "Image path (e.g. /ocp4/openshift4):" 10 70 "$m_path" 2>"$_TUI_TMP"
				if [[ $? -eq 0 ]]; then
					m_path=$(<"$_TUI_TMP")
					_tui_reject_squote "$m_path" || continue
					if [[ -n "$m_path" && "$m_path" != /* ]]; then
						dlg --backtitle "$(ui_backtitle)" --msgbox \
							"Invalid image path.\n\nMust start with / (e.g. /ocp4/openshift4)." 0 0
						continue
					fi
					if ! _valid_reg_path "$m_path"; then
						dlg --backtitle "$(ui_backtitle)" --msgbox \
							"Invalid image path.\n\nMust not end with / (e.g. /ocp4/openshift4)." 0 0
						continue
					fi
					replace-value-conf -q -n reg_path -v "$m_path" -f "$mcf"
				fi
				;;
			V)
				case "$m_vendor" in
					auto) m_vendor="quay" ;;
					quay) m_vendor="docker" ;;
					docker) m_vendor="$_OMR_VENDOR" ;;
					"$_OMR_VENDOR") m_vendor="auto" ;;
					*) m_vendor="auto" ;;
				esac
				replace-value-conf -q -n reg_vendor -v "$m_vendor" -f "$mcf"
				if [[ "$_variant" != "review" ]]; then
					tui_log "Toggled vendor to: $m_vendor"
				fi
				;;
			D)
				if [[ "$_variant" == "remote" ]]; then
					dlg --backtitle "$(ui_backtitle)" --inputbox "Data directory on remote host:" 10 70 "$m_datadir" 2>"$_TUI_TMP"
				else
					dlg --backtitle "$(ui_backtitle)" --inputbox "Data directory (absolute path):" 10 70 "$m_datadir" 2>"$_TUI_TMP"
				fi
				if [[ $? -eq 0 ]]; then
					m_datadir=$(<"$_TUI_TMP")
					_tui_reject_squote "$m_datadir" || continue
					if [[ -n "$m_datadir" ]] && ! _valid_abs_path "$m_datadir"; then
						dlg --backtitle "$(ui_backtitle)" --msgbox \
							"Invalid directory path.\n\nMust start with / or ~ (e.g. ~/quay-mirror)." 0 0
						continue
					fi
					# Writability check (local only — remote checked at install time)
					if [[ "$_variant" != "remote" && -n "$m_datadir" ]]; then
						local _exp="${m_datadir/#\~\//$HOME/}"  # ~/foo → /home/user/foo
						[[ "$_exp" == "~" ]] && _exp="$HOME"
						if [[ -d "$_exp" ]]; then
							if [[ ! -w "$_exp" ]]; then
								dlg --backtitle "$(ui_backtitle)" --msgbox \
									"Directory not writable:\n\n  $m_datadir\n\nPlease choose a different path or fix permissions." 0 0
								continue
							fi
						elif mkdir -p "$_exp" 2>/dev/null; then
							rmdir "$_exp" 2>/dev/null || true
						else
							dlg --backtitle "$(ui_backtitle)" --msgbox \
								"Cannot create directory:\n\n  $m_datadir\n\nCheck the path is valid and you have write permission." 0 0
							continue
						fi
					fi
					replace-value-conf -q -n data_dir -v "$m_datadir" -f "$mcf"
				fi
				;;
			S)
				if [[ "$_variant" != "remote" ]]; then
					continue
				fi
				dlg --backtitle "$(ui_backtitle)" --inputbox "\nSSH username:" 10 50 "$m_ssh_user" 2>"$_TUI_TMP"
				if [[ $? -eq 0 ]]; then
					m_ssh_user=$(<"$_TUI_TMP")
					_tui_reject_squote "$m_ssh_user" || continue
					if [[ -n "$m_ssh_user" ]] && ! _valid_username "$m_ssh_user"; then
						dlg --backtitle "$(ui_backtitle)" --msgbox \
							"Invalid SSH username.\n\nMust start with a letter or underscore,\nfollowed by letters, digits, dots, hyphens, or underscores." 0 0
						continue
					fi
					replace-value-conf -q -n reg_ssh_user -v "$m_ssh_user" -f "$mcf"
				fi
				;;
			K)
				if [[ "$_variant" != "remote" ]]; then
					continue
				fi
				dlg --backtitle "$(ui_backtitle)" --inputbox "SSH private key path:" 10 70 "$m_ssh_key" 2>"$_TUI_TMP"
				if [[ $? -eq 0 ]]; then
					m_ssh_key=$(<"$_TUI_TMP")
					_tui_reject_squote "$m_ssh_key" || continue
					if [[ -n "$m_ssh_key" ]] && ! _valid_abs_path "$m_ssh_key"; then
						dlg --backtitle "$(ui_backtitle)" --msgbox \
							"Invalid path.\n\nMust start with / or ~ (e.g. ~/.ssh/id_rsa)." 0 0
						continue
					fi
					replace-value-conf -q -n reg_ssh_key -v "$m_ssh_key" -f "$mcf"
				fi
				;;
		esac
	done

	local _install_title
	_install_title=$(_tui_mirror_install_title "$m_vendor")

	if [[ "$_variant" == "review" ]]; then
		return 0
	elif [[ "$_variant" == "local" ]]; then
		tui_log "Saving mirror config: host=$m_host port=$m_port vendor=$m_vendor"
		replace-value-conf -q -n reg_ssh_user -v "" -f "$mcf"
		replace-value-conf -q -n reg_ssh_key -v "" -f "$mcf"
		_exec_with_progress "aba --dir mirror install --yes" "$_install_title" _invalidate_mirror_cache
		local rc=$?
		[[ $rc -eq 2 ]] && confirm_and_execute "aba --dir mirror install" "$_install_title" _invalidate_mirror_cache && rc=$?
		return $rc
	else
		tui_log "Saving mirror config: host=$m_host ssh=$m_ssh_user key=$m_ssh_key vendor=$m_vendor"
		replace-value-conf -q -n reg_ssh_user -v "$m_ssh_user" -f "$mcf"
		replace-value-conf -q -n reg_ssh_key -v "$m_ssh_key" -f "$mcf"
		_exec_with_progress "aba --dir mirror install --yes" "$_install_title" _invalidate_mirror_cache
		local rc=$?
		[[ $rc -eq 2 ]] && confirm_and_execute "aba --dir mirror install" "$_install_title" _invalidate_mirror_cache && rc=$?
		return $rc
	fi
}

# =============================================================================
# Mirror Config Review (show/edit mirror.conf values before an operation)
# Used when mirror isn't installed yet but an operation (sync/save) will trigger install via deps.
# Returns 0 if user confirms, 1 if user cancels.
# =============================================================================

_mirror_config_review() {
	tui_log "Mirror config review (pre-install)"
	_mirror_config_menu_loop review
}

# =============================================================================
# Install Mirror (local or remote)
# =============================================================================

mirror_install() {
	tui_log "Action: Install Mirror"

	local default_item="1"
	while :; do
		dlg --backtitle "$(ui_backtitle)" --title "$TUI2_TITLE_CONNO_INSTALL_MIRROR" \
			--default-item "$default_item" \
			--cancel-label "$TUI2_BTN_BACK" \
			--help-button \
			--menu "$TUI2_MSG_MIRROR_TARGET" 0 0 0 \
			"1" "Install locally (this host)" \
			"2" "Install on remote host (via SSH)" \
			2>"$_TUI_TMP"
		local rc=$?

		case "$rc" in
			2)
				show_help "$TUI2_HELP_TITLE_MIRROR" \
"A mirror registry stores OpenShift container images locally.

• Local: installs on this host (Docker, Quay, or OMR)

• Remote: installs on another host via SSH

After installation, use 'Save', 'Sync', or 'Load' to populate it with images."
				continue
				;;
			0) ;;
			1|255) return 1 ;;
		esac

		local choice
		choice=$(<"$_TUI_TMP")
		[[ -n "$choice" ]] && default_item="$choice"

		case "$choice" in
			1) _mirror_install_local ;;
			2) _mirror_install_remote ;;
		esac
		local exec_rc=$?
		[[ $exec_rc -eq 0 ]] && return 0
		# Back from sub-dialog → re-show local/remote choice
	done
}

_mirror_install_local() {
	tui_log "Installing mirror locally"
	_mirror_config_menu_loop local
}

_mirror_install_remote() {
	tui_log "Installing mirror on remote host"
	_mirror_config_menu_loop remote
}

# =============================================================================
# Pre-operation confirmation with OCP/operator summary + View ISC
# =============================================================================

# Stdout of mirror-status.sh --shell for the TUI to eval.
# Provides mirror state, upgrade path validation, risks, etc.
# Caller must eval the output to set local variables.
# Optional args (e.g. --skip-release-check) are forwarded to mirror-status.sh.
_tui_mirror_status_shell() {
	(cd "$ABA_ROOT/mirror" && "$ABA_ROOT/scripts/mirror-status.sh" --shell "$@") 2>/dev/null || true
}

# Dialog fragment. Empty when the size is unknown. The \n stays for dialog.
_mirror_size_clause() {
	local estimate_size=""
	eval "$(_tui_mirror_status_shell --skip-release-check)"
	[[ -n "$estimate_size" ]] || return 0
	printf '%s' "\nEstimated size: ${estimate_size}"
}

# Stdout of transfer-info.sh --shell for the TUI to eval.
#
# Default (no extra arg): if mirror/data/aba-transfer.tar exists, parse the ISC
# inside that tar. That is the Load path — "what will aba load apply?"
#
# Pass --local when the operation uses the yaml on this machine (Save, Sync,
# Create Bundle). transfer-info otherwise prefers an old leftover tar over
# imageset-config.yaml, so Sync would summarize the wrong file.
#
# Caller must eval the output so `local transfer_*` in the caller is set.
_tui_transfer_info_shell() {
	(cd "$ABA_ROOT/mirror" && "$ABA_ROOT/scripts/transfer-info.sh" --shell ${1:+"$1"}) 2>/dev/null || true
}

# Shows a summary dialog before save/sync/load/bundle operations.
# Lets the user confirm, go back, or view the ISC file.
#
# OCP line is always the ISC oc-mirror will use (minVersion / maxVersion / channel):
#   pending transfer tar → tar ISC; otherwise local imageset-config.yaml.
# Arrow only if transfer-info reports an upgrade (max strictly newer than min).
# Never mix aba.conf with ISC maxVersion.
#
# Returns 0 if confirmed, 1 if cancelled.
_mirror_op_confirm() {
	local title="$1"
	local _disk_op="${2:-}"
	local _ver _chan _target _op_count _op_preview _isc_for_view
	local _from_transfer=false

	# On DISCO, if a transfer tar is pending, show its contents (not stale local config)
	if [[ "$_TUI_MODE" == "DISCO" && -f "$ABA_ROOT/mirror/data/aba-transfer.tar" ]]; then
		local transfer_pending="" transfer_ocp_version="" transfer_ocp_channel=""
		local transfer_upgrade_to="" transfer_operator_count="" transfer_operators=""
		eval "$(_tui_transfer_info_shell)"
		if [[ "$transfer_pending" == "true" ]]; then
			_ver="$transfer_ocp_version"
			_chan="$transfer_ocp_channel"
			_target="$transfer_upgrade_to"
			_op_count="$transfer_operator_count"
			_op_preview="$(echo "$transfer_operators" | sed 's/,/, /g')"
			if [[ $_op_count -gt 5 ]]; then
				local _first5
				_first5=$(echo "$transfer_operators" | cut -d, -f1-5 | sed 's/,/, /g')
				_op_preview="$_first5, ... (+$(( _op_count - 5 )) more)"
			fi
			_from_transfer=true
			tui_log "Transfer tar found: showing content from aba-transfer.tar"
		fi
	fi

	# Local yaml on this host (Save/Sync). --local: do not read aba-transfer.tar;
	# that tar is only for Load, and a leftover copy would hide this yaml.
	if [[ "$_from_transfer" != "true" ]]; then
		source <(normalize-aba-conf) 2>/dev/null
		source <(cd "$ABA_ROOT/mirror" && normalize-mirror-conf) 2>/dev/null

		# Ensure ISC generation is running (ready by the time user clicks View Config)
		tui_ensure_isconf

		local transfer_pending="" transfer_ocp_version="" transfer_ocp_channel=""
		local transfer_upgrade_to="" transfer_operator_count="" transfer_operators=""
		eval "$(_tui_transfer_info_shell --local)"  # --local: yaml on disk, not aba-transfer.tar
		_ver="${transfer_ocp_version:-${ocp_version:-unknown}}"
		_chan="${transfer_ocp_channel:-${ocp_channel:-stable}}"
		_target="${transfer_upgrade_to:-}"

		# Config check only — ocp_upgrade_to in mirror.conf, not ISC maxVersion.
		# Skip on DISCO — no internet to query Cincinnati, and the bundle already has the images.
		if [[ "$_TUI_MODE" != "DISCO" && -n "${ocp_upgrade_to:-}" && "$ocp_upgrade_to" != "${ocp_version:-}" ]]; then
			if ! verify_release_version_exists "$ocp_upgrade_to" "${ocp_channel:-stable}" 2>/dev/null; then
				dlg --backtitle "$(ui_backtitle)" --title "Upgrade Target Invalid" \
					--yes-label "Clear Target" --no-label "Cancel" \
					--yesno "\nUpgrade target $ocp_upgrade_to is not available in the '${ocp_channel:-}' channel.\n\nThis can happen when the channel is changed after setting a target.\n\nClear the target and continue without upgrade mode?" 0 0
				if [[ $? -eq 0 ]]; then
					replace-value-conf -q -n ocp_upgrade_to -v "" -f "$ABA_ROOT/mirror/mirror.conf"
					ocp_upgrade_to=""
					tui_kick_isconf_regen
					tui_log "Cleared stale upgrade target (not in ${ocp_channel:-} channel)"
				else
					return 1
				fi
			fi
		fi

		if aba_isc_is_user_managed "$ABA_ROOT/mirror/data/imageset-config.yaml"; then
			_op_count=-1
			_op_preview=""
		fi
	fi

	# Mirror status (ISC operator count, disk, upgrade path) — single source of truth.
	# operator_count/operators from ISC override stale OP_BASKET when available.
	# --skip-release-check: confirm dialog doesn't need the live registry probe.
	local disk_save_summary="" disk_sync_summary="" disk_load_summary=""
	local disk_save_short=false disk_sync_short=false disk_load_short=false
	local estimate_size=""
	local upgrade_path_exists="" upgrade_path_conditional="" upgrade_risks=""
	local operator_count="" operators=""
	eval "$(_tui_mirror_status_shell --skip-release-check)"

	if [[ $_op_count -ne -1 ]]; then
		if [[ -n "$operator_count" && "$operator_count" -gt 0 ]]; then
			_op_count=$operator_count
			_op_preview=""
			local _first5
			_first5=$(echo "$operators" | cut -d, -f1-5 | sed 's/,/, /g')
			_op_preview="$_first5"
			if [[ $_op_count -gt 5 ]]; then
				_op_preview="$_first5, ... (+$(( _op_count - 5 )) more)"
			fi
		elif [[ -z "$operator_count" ]]; then
			# ISC not available — fall back to OP_BASKET
		_op_count=${#OP_BASKET[@]}
		_op_preview=""
		if [[ $_op_count -gt 0 ]]; then
			local _shown=() _i=0
			for _op in "${!OP_BASKET[@]}"; do
				_shown+=("$_op")
				_i=$(( _i + 1 ))
				[[ $_i -ge 5 ]] && break
			done
			_op_preview=$(IFS=","; echo "${_shown[*]}" | sed 's/,/, /g')
			if [[ $_op_count -gt 5 ]]; then
				_op_preview="$_op_preview, ... (+$(( _op_count - 5 )) more)"
			fi
			fi
		else
			_op_count=0
			_op_preview=""
		fi
	fi

	# Show upgrade range
	[[ -n "$_target" && "$_target" != "$_ver" ]] && _ver="${_ver} → ${_target}"

	local _summary=""
	_summary+="$(dist_display): $_ver ($_chan)\n"
	if [[ $_op_count -eq -1 ]]; then
		_summary+="Operators: (user-edited config)\n"
	elif [[ $_op_count -gt 0 ]]; then
		_summary+="Operators ($_op_count): $_op_preview\n"
	else
		_summary+="Operators: none\n"
	fi

	# Upgrade path status from aba status (connected mode only, upgrade target set)
	if [[ "$_TUI_MODE" != "DISCO" && -n "${_target:-}" ]]; then
		if [[ "$upgrade_path_conditional" == "true" ]]; then
			_summary+="\n\\Z1Upgrade path has known risks:\\Zn\n"
			local _r
			for _r in $(echo "${upgrade_risks:-}" | tr ',' '\n'); do
				[[ -n "$_r" ]] && _summary+="  - $_r\n"
			done
		elif [[ "$upgrade_path_exists" == "false" ]]; then
			_summary+="\n\\Z1WARNING: No upgrade path available!\\Zn\n"
		fi
	fi

	if [[ -n "$estimate_size" ]]; then
		_summary+="Estimated size: ${estimate_size}\n"
	fi

	local _disk_line="" _disk_short=false
	case "$_disk_op" in
		save) _disk_line=$disk_save_summary; _disk_short=$disk_save_short ;;
		sync) _disk_line=$disk_sync_summary; _disk_short=$disk_sync_short ;;
		load) _disk_line=$disk_load_summary; _disk_short=$disk_load_short ;;
	esac
	if [[ -n "$_disk_line" ]]; then
		if [[ "$_disk_short" == true ]]; then
			_summary+="\n\\Z1${_disk_line}\\Zn\n"
		else
			_summary+="\n${_disk_line}\n"
		fi
	fi

	# Payload contradiction warnings (from mirror-status.sh --shell)
	if [[ "${excl_platform:-}" == "true" ]]; then
		_summary+="\n\\Z1Release images excluded — they won't be mirrored\\Zn"
	fi
	if [[ "${warn_operators_excluded:-}" == "true" ]]; then
		_summary+="\n\\Z1Operators selected but excluded — they won't be mirrored\\Zn"
	fi
	if [[ "${warn_additional_excluded:-}" == "true" ]]; then
		_summary+="\n\\Z1Additional images configured but excluded — they won't be mirrored\\Zn"
	fi

	_summary+="\nContinue?"

	# For "View ISC": show the ISC from the transfer tar if available
	_isc_for_view="$ABA_ROOT/mirror/data/imageset-config.yaml"

	while :; do
		dlg --backtitle "$(ui_backtitle)" --title "$title" \
			--yes-label "$TUI2_BTN_CONTINUE" \
			--no-label "$TUI2_BTN_BACK" \
			--help-button --help-label "View Config" \
			--yesno "$_summary" 0 0
		local rc=$?
		if [[ $rc -eq 2 ]]; then
			if [[ "$_from_transfer" == "true" ]]; then
				# Extract ISC from transfer tar for viewing
				local _tmp_isc
				_tmp_isc=$(mktemp)
				tar xf "$ABA_ROOT/mirror/data/aba-transfer.tar" -O "mirror/data/imageset-config.yaml" > "$_tmp_isc" 2>/dev/null || true
				if [[ -s "$_tmp_isc" ]]; then
					dlg --backtitle "$(ui_backtitle)" --title "ImageSet Configuration" \
						--exit-label "OK" --textbox "$_tmp_isc" 0 0
				else
					dlg --backtitle "$(ui_backtitle)" --msgbox "Could not read the ImageSet Configuration." 0 0
				fi
				rm -f "$_tmp_isc"
			else
				# Wait for ISC generation (triggered when this dialog opened)
				tui_wait_isconf
				if [[ -f "$_isc_for_view" ]]; then
				dlg --backtitle "$(ui_backtitle)" --title "ImageSet Configuration" \
					--exit-label "OK" --textbox "$_isc_for_view" 0 0
			else
					dlg --backtitle "$(ui_backtitle)" --msgbox "ImageSet config could not be generated.\n\nCheck the TUI log for details." 0 0
				fi
			fi
			continue
		fi
		[[ $rc -eq 0 ]] && return 0
		return 1
	done
}

# =============================================================================
# Guard 2 (TUI): notice when upgrade requires release images
# Core auto-fixes excl_platform in reg-save.sh/reg-sync.sh; TUI shows notice.
# =============================================================================

_ensure_platform_for_upgrade() {
	source <(normalize-aba-conf) 2>/dev/null
	source <(cd "$ABA_ROOT/mirror" && normalize-mirror-conf) 2>/dev/null
	local _excl="${excl_platform:-false}"
	local _target="${ocp_upgrade_to:-}"

	[[ "$_excl" != "true" ]] && return 0
	[[ -z "$_target" || "$_target" == "${ocp_version:-}" ]] && return 0

	local _msg="${TUI2_MSG_UPGRADE_NEEDS_RELEASE//%s/$_target}"

	local _rc=0
	dlg --backtitle "$(ui_backtitle)" --title "Release Images Required" \
		--colors \
		--cancel-label "$TUI2_BTN_CANCEL" \
		--menu "$_msg\n\nChoose an action:" 0 0 0 \
		"I" "Include release images (recommended)" \
		"K" "Keep as-is" \
		"D" "Disable upgrade target" \
		2>"$_TUI_TMP" || _rc=$?

	case $_rc in
		0)
			local _choice
			_choice=$(<"$_TUI_TMP")
			case $_choice in
				I)
					replace-value-conf -n excl_platform -v "false" -f "$ABA_ROOT/aba.conf"
					excl_platform=false
					tui_log "Guard: excl_platform switched to false for upgrade to $_target"
					# Background regen. View Config calls tui_wait_isconf and blocks there.
					tui_kick_isconf_regen
					;;
				D)
					replace-value-conf -n ocp_upgrade_to -v "" -f "$ABA_ROOT/mirror/mirror.conf"
					ocp_upgrade_to=""
					tui_log "Guard: ocp_upgrade_to cleared (upgrade disabled)"
					tui_kick_isconf_regen
					;;
				K)
					tui_log "Guard: user chose to keep excl_platform=true for upgrade to $_target"
					;;
			esac
			;;
		*)	# Cancel
			tui_log "Guard: user cancelled release images dialog"
			;;
	esac
}

# =============================================================================
# Guard 1 (TUI): offer to exclude release images when already in mirror
# Only for save (not sync — sync is incremental).
# Returns 0 if user chose to exclude (caller must handle temp toggle).
# Returns 1 if user chose to include all or condition not met.
# =============================================================================

_offer_excl_platform_for_save() {
	source <(normalize-aba-conf) 2>/dev/null
	source <(cd "$ABA_ROOT/mirror" && normalize-mirror-conf) 2>/dev/null

	[[ "${excl_platform:-false}" == "true" ]] && return 1

	# Don't offer if no operators are configured — excluding release images
	# with no operators results in an empty ISC (nothing to mirror).
	[[ -z "${ops:-}${op_sets:-}" ]] && return 1

	local _target="${ocp_upgrade_to:-}"
	[[ -n "$_target" && "$_target" != "${ocp_version:-}" ]] && return 1

	local _mirror_ver="${mirror_ocp_version:-}"
	[[ -z "$_mirror_ver" ]] && return 1
	[[ "$_mirror_ver" != "${ocp_version:-}" ]] && return 1

	# All conditions met: version unchanged, no new upgrade target
	local _msg="${TUI2_MSG_EXCL_PLATFORM_OFFER//%s/${ocp_version:-}}"

	dlg --backtitle "$(ui_backtitle)" --title "Exclude Release Images?" \
		--yes-label "Exclude" --no-label "Include All" \
		--yesno "$_msg" 0 0
	local rc=$?
	if [[ $rc -eq 0 ]]; then
		tui_log "Guard: user chose to exclude release images for this save"
		return 0
	fi
	return 1
}

# =============================================================================
# Save Images (to local archive)
# =============================================================================

mirror_save() {
	tui_log "Action: Save Images"

	_ensure_platform_for_upgrade

	local _tmp_excl=false
	_restore_excl_platform() {
		if [[ "$_tmp_excl" == "true" ]]; then
			replace-value-conf -n excl_platform -v "false" -f "$ABA_ROOT/aba.conf" >>"$_TUI_LOG_FILE" 2>&1
			tui_kick_isconf_regen >>"$_TUI_LOG_FILE" 2>&1
			tui_log "Guard: restored excl_platform=false (trap)"
		fi
	}
	if _offer_excl_platform_for_save; then
		_tmp_excl=true
		trap _restore_excl_platform EXIT
		replace-value-conf -n excl_platform -v "true" -f "$ABA_ROOT/aba.conf" >>"$_TUI_LOG_FILE" 2>&1
		tui_kick_isconf_regen >>"$_TUI_LOG_FILE" 2>&1
		dlg --backtitle "$(ui_backtitle)" --infobox "Regenerating imageset-config.yaml (operators only)..." 0 0
		run_once -q -w -i "aba:isconf:generate" 2>/dev/null || true
	fi

	_mirror_op_confirm "$TUI2_LABEL_SAVE" save || {
		if [[ "$_tmp_excl" == "true" ]]; then
			trap - EXIT
			_restore_excl_platform
		fi
		return 1
	}
	local _cmd="aba --dir mirror save$(_tui_oc_mirror_retry_suffix)"
	_exec_with_progress "$_cmd --yes" "$TUI2_LABEL_SAVE" _invalidate_mirror_cache
	local rc=$?
	[[ $rc -eq 2 ]] && confirm_and_execute "$_cmd" "$TUI2_LABEL_SAVE" _invalidate_mirror_cache && rc=$?

	if [[ "$_tmp_excl" == "true" ]]; then
		trap - EXIT
		_restore_excl_platform
		tui_log "Guard: restored excl_platform=false after save"
	fi

	return $rc
}

# =============================================================================
# Prepare Upgrade for Transfer (set target version + save)
# =============================================================================

mirror_prep_upgrade() {
	tui_log "Action: Prepare Upgrade for Transfer"

	source <(normalize-aba-conf) 2>/dev/null
	source <(cd "$ABA_ROOT/mirror" && normalize-mirror-conf) 2>/dev/null
	local _current_ver="${ocp_version:-unknown}"
	local _target_ver
	local _existing_target="${ocp_upgrade_to:-}"

	# Fetch upgrade targets reachable from the current version
	local _channel="${ocp_channel:-stable}"
	local _zstream="" _next="" _next1=""
	local _task_id="aba:upgrade-targets:${_current_ver}"

	# Ensure upgrade targets are fresh (TTL-based; no-op if cache is current)
	aba_upgrade_targets_start "$_current_ver" "$_channel"
	if ! run_once -p -i "$_task_id" 2>/dev/null; then
		dlg --backtitle "$(ui_backtitle)" --infobox \
			"Checking available upgrade versions for v${_current_ver}..." 0 0
		run_once -q -w -S -i "$_task_id" 2>/dev/null || true
	fi

	# Read combined output: CHANNEL\tLABEL\tVERSION
	# Filter: only lines with tab-separated fields (discard error messages from log)
	local _all_targets
	_all_targets=$(run_once -o -i "$_task_id" 2>/dev/null | grep $'^\t*[a-z].*\t')

	# Parse own-channel targets
	while IFS=$'\t' read -r _ch _label _ver; do
		[[ "$_ch" == "$_channel" ]] || continue
		case "$_label" in
			zstream) _zstream="$_ver" ;;
			next)    _next="$_ver" ;;
			next+1)  _next1="$_ver" ;;
		esac
	done <<< "$_all_targets"

	# Check other channels for additional versions not on user's channel.
	# _fb_items: array of "TAG|VERSION|CHANNEL" entries for fallback versions.
	local _fb_items=() _shown_hint=false
	local _all_seen="|${_zstream}|${_next}|${_next1}|${_current_ver}|"

	_add_fallback_items() {
		local _fb_ch="$1" _fb_tag_prefix="$2"
		local _fb_targets _fb_z="" _fb_n="" _fb_n1=""
		# Filter combined output to this channel
		_fb_targets=$(echo "$_all_targets" | awk -F'\t' -v ch="$_fb_ch" '$1==ch {print $2"\t"$3}')
		[[ -z "$_fb_targets" ]] && return
		while IFS=$'\t' read -r _l _v; do
			case "$_l" in
				zstream) _fb_z="$_v" ;;
				next)    _fb_n="$_v" ;;
				next+1)  _fb_n1="$_v" ;;
			esac
		done <<< "$_fb_targets"
		# Add versions not already shown from the user's own channel
		[[ -n "$_fb_n"  && "$_all_seen" != *"|$_fb_n|"*  ]] && _fb_items+=("${_fb_tag_prefix}n|$_fb_n|$_fb_ch")  && _all_seen="${_all_seen}${_fb_n}|"
		[[ -n "$_fb_z"  && "$_all_seen" != *"|$_fb_z|"*  ]] && _fb_items+=("${_fb_tag_prefix}z|$_fb_z|$_fb_ch")  && _all_seen="${_all_seen}${_fb_z}|"
		[[ -n "$_fb_n1" && "$_all_seen" != *"|$_fb_n1|"* ]] && _fb_items+=("${_fb_tag_prefix}1|$_fb_n1|$_fb_ch") && _all_seen="${_all_seen}${_fb_n1}|"
	}

	[[ "$_channel" != "fast"      ]] && _add_fallback_items "fast" "f"
	[[ "$_channel" != "candidate" ]] && _add_fallback_items "candidate" "c"
	[[ "$_channel" != "stable"    ]] && _add_fallback_items "stable" "s"

	# Show informational hint if there are fallback-channel versions
	if [[ ${#_fb_items[@]} -gt 0 ]]; then
		local _fb_channels=""
		local _item
		for _item in "${_fb_items[@]}"; do
			local _ch="${_item##*|}"
			[[ "$_fb_channels" != *"$_ch"* ]] && _fb_channels="${_fb_channels:+$_fb_channels, }$_ch"
		done
		if [[ -z "$_zstream" && -z "$_next" && -z "$_next1" ]]; then
			dlg --backtitle "$(ui_backtitle)" --title "No Upgrades on ${_channel}" --msgbox \
				"No upgrades available on the ${_channel} channel ... yet.\n\n\
Items marked [switch to ...] will automatically\n\
change your channel when selected." 0 0
		fi
	fi

	# Build unsorted version entries: "version\tlabel\tchannel" lines
	# Then sort by version, assign sequential tag numbers, and build the menu.
	local -A _tag_channel_map=() _tag_version_map=()
	local items=() _default_tag="m" _tag_num=0
	local _ver_entries=()

	# Existing target from mirror.conf — auto-clear if base version caught up
	if [[ -n "$_existing_target" ]]; then
		if is_version_greater "$_existing_target" "$_current_ver"; then
		local _et_label
		if verify_release_version_exists "$_existing_target" "$_channel" 2>/dev/null; then
			_et_label="Current target ($_existing_target)"
		else
			_et_label="Current target ($_existing_target) [NOT IN CHANNEL]"
		fi
		_ver_entries+=("${_existing_target}	${_et_label}	")
		else
			replace-value-conf -q -n ocp_upgrade_to -v "" -f "$ABA_ROOT/mirror/mirror.conf" 2>/dev/null
			_existing_target=""
		fi
	fi
	# Own-channel: next minor
	if [[ -n "$_next" && "$_next" != "$_existing_target" && "$_next" != "$_current_ver" ]]; then
		local _hop="minor"; [[ "${_next%%.*}" != "${_current_ver%%.*}" ]] && _hop="major"
		_ver_entries+=("${_next}	Next $_hop ($(_ver_minor "$_next") latest: $_next)	")
	fi
	# Own-channel: z-stream
	if [[ -n "$_zstream" && "$_zstream" != "$_existing_target" && "$_zstream" != "$_current_ver" && "$_zstream" != "$_next" ]]; then
		_ver_entries+=("${_zstream}	Z-stream   ($(_ver_minor "$_zstream") latest: $_zstream)	")
	fi
	# Own-channel: next+1
	if [[ -n "$_next1" && "$_next1" != "$_existing_target" && "$_next1" != "$_current_ver" ]]; then
		_ver_entries+=("${_next1}	Minor $(_ver_minor "$_next1")  (latest: $_next1)	")
	fi
	# Fallback channel items (from other channels)
	for _item in "${_fb_items[@]}"; do
		local _fb_tag="${_item%%|*}"
		local _rest="${_item#*|}"
		local _ver="${_rest%%|*}"
		local _ch="${_rest##*|}"
		local _minor _label
		_minor="$(_ver_minor "$_ver")"
		if [[ "$_fb_tag" == *n ]]; then
			local _fhop="minor"; [[ "${_ver%%.*}" != "${_current_ver%%.*}" ]] && _fhop="major"
			_label="Next $_fhop ($_minor latest: $_ver) [switch to $_ch]"
		elif [[ "$_fb_tag" == *z ]]; then
			_label="Z-stream   ($_minor latest: $_ver) [switch to $_ch]"
		else
			_label="Minor $_minor  (latest: $_ver) [switch to $_ch]"
		fi
		_ver_entries+=("${_ver}	${_label}	${_ch}")
	done

	# Sort entries by version (ascending) and assign sequential tags
	local _sorted_entries
	_sorted_entries=$(printf '%s\n' "${_ver_entries[@]}" | sort -t$'\t' -k1,1Vr)
	while IFS=$'\t' read -r _sv _sl _sc; do
		[[ -z "$_sv" ]] && continue
		_tag_num=$(( _tag_num + 1 ))
		items+=("$_tag_num" "$_sl")
		_tag_version_map[$_tag_num]="$_sv"
		[[ -n "$_sc" ]] && _tag_channel_map[$_tag_num]="$_sc"
		if [[ "$_sv" == "$_existing_target" ]]; then
			_default_tag="$_tag_num"
		elif [[ "$_default_tag" == "m" ]]; then
			_default_tag="$_tag_num"
		fi
	done <<< "$_sorted_entries"

	# Empty reachable list. The sentence goes in the text above the menu.
	# A menu row looks like a target Next will take, then does nothing.
	local _gap_line=""
	if [[ $_tag_num -eq 0 ]]; then
		local _gap_msg="No upgrade versions available from ${_current_ver}"
		local _gap_minor _gap_ver _gap_ch _try
		_gap_minor="$(_next_minor "$(_ver_minor "$_current_ver")")"
		_gap_ch="$_channel"
		if [[ -n "$_gap_minor" ]]; then
			_gap_ver="$(fetch_all_versions "$_channel" "$_gap_minor" 2>/dev/null | tail -n1)"
			if [[ -z "$_gap_ver" ]]; then
				for _try in candidate fast stable; do
					[[ "$_try" == "$_channel" ]] && continue
					_gap_ver="$(fetch_all_versions "$_try" "$_gap_minor" 2>/dev/null | tail -n1)"
					if [[ -n "$_gap_ver" ]]; then
						_gap_ch="$_try"
						break
					fi
				done
			fi
			if [[ -n "$_gap_ver" ]] && is_version_greater "$_gap_ver" "$_current_ver"; then
				if [[ "$_gap_ch" == "$_channel" ]]; then
					_gap_msg="${_gap_minor} (latest ${_gap_ver}): no path from ${_current_ver}"
				else
					_gap_msg="${_gap_minor} (latest ${_gap_ver} on ${_gap_ch}): no path from ${_current_ver}"
				fi
			fi
		fi
		_gap_line="\\n${_gap_msg}\\n"
		# Status only. The words are not a version, so Next does not take one.
		items+=("!" "No upgrade versions available from ${_current_ver}")
		_default_tag="b"
	fi

	# Separator and utility items
	items+=("-" "─────────────────────────────────")
	items+=("m" "Manual entry (x.y or x.y.z)")
	items+=("b" "Change base version (${_current_ver})")
	items+=("h" "Change channel (${_channel})")
	if [[ -n "$_existing_target" ]]; then
		items+=("c" "Clear target (disable upgrade mode)")
	fi

	# Version picker loop
	while :; do
		local _rc=0
		dlg --backtitle "$(ui_backtitle)" --title "Prepare Upgrade for Transfer" \
			--default-item "$_default_tag" \
			--ok-label "$TUI2_BTN_NEXT" \
			--cancel-label "$TUI2_BTN_CANCEL" \
			--help-button \
			--menu "Select target upgrade version ($_channel channel):\n\n\\ZbBase version (aba.conf): ${_current_ver}\\Zn\n${_gap_line}\nSet the base version (b) to match the current version of\nthe cluster you plan to upgrade. If all clusters have been\nupgraded past the base version, change the base version\nto match." 0 0 0 \
			"${items[@]}" \
			2>"$_TUI_TMP" || _rc=$?
		if [[ $_rc -eq 2 ]]; then
			show_help "Prepare Upgrade" \
"Choose the version to upgrade to. Next downloads it. Cancel changes nothing.

Base version (b) is the version already mirrored. Paths start here.
Set it to the oldest cluster you still upgrade from.
If every cluster is newer, raise it. Saved immediately.

Next minor — the next minor's latest (4.21 → 4.22).
Z-stream — the same minor's latest patch (4.21.17 → 4.21.40).
The same number can appear twice.
No tag: stay on this channel.
[switch to fast] (or stable, or candidate): that channel's copy.
The channel changes only after you confirm the next step.
Same number: prefer the row with no tag.
Candidate rows are pre-release.

m — type a version. x.y becomes that minor's latest z-stream.
h — change the channel now. This list is rebuilt.
c — clear a target already set. Shown only when one is set."
			continue
		fi
		[[ $_rc -ne 0 ]] && return 1

		local _choice
		_choice=$(<"$_TUI_TMP")
		case "$_choice" in
		-|!) continue ;;
		c)
				replace-value-conf -q -n ocp_upgrade_to -v "" -f "$ABA_ROOT/mirror/mirror.conf"
				ocp_upgrade_to=""
				tui_kick_isconf_regen
				dlg --backtitle "$(ui_backtitle)" --msgbox \
					"\nUpgrade target cleared.\n\nMirror will no longer include upgrade images." 0 0
				return 0
				;;
			m)
				while :; do
					dlg --backtitle "$(ui_backtitle)" --title "Prepare Upgrade for Transfer" \
						--inputbox "Enter target version (x.y, x.y.z, or x.y.z-rc.N):" \
						0 0 "${_existing_target}" \
						2>"$_TUI_TMP"
					[[ $? -ne 0 ]] && { _target_ver=""; break; }
					_target_ver=$(<"$_TUI_TMP")
					_target_ver=$(echo "$_target_ver" | tr -d ' ')
					if _is_version_string "$_target_ver"; then
						break
					elif _is_minor_version "$_target_ver"; then
						dlg --backtitle "$(ui_backtitle)" --infobox \
							"Resolving $_target_ver to latest z-stream..." 0 0
						local _resolved=""
						if _resolved=$(_resolve_minor_to_patch "$_target_ver" "$_channel"); then
							_target_ver="$_resolved"
							break
						fi
						dlg --backtitle "$(ui_backtitle)" --msgbox \
							"Could not resolve $_target_ver in $_channel channel." 0 0
					else
						dlg --backtitle "$(ui_backtitle)" --msgbox \
							"Invalid format.\n\nExpected: x.y, x.y.z, or x.y.z-rc.N" 0 0
					fi
				done
			[[ -z "$_target_ver" ]] && continue
			;;
		h)
			local _ch_default="s"
			case "$_channel" in
				stable) _ch_default="s" ;; fast) _ch_default="f" ;;
				candidate) _ch_default="c" ;; eus) _ch_default="e" ;;
			esac
			dlg --backtitle "$(ui_backtitle)" --title "Change $(dist_display) channel" \
				--default-item "$_ch_default" \
				--ok-label "$TUI2_BTN_SELECT" \
				--cancel-label "$TUI2_BTN_BACK" \
				--menu "Current channel: $_channel\n\nSelect new channel:" 0 0 0 \
				"s" "stable    — Recommended" \
				"f" "fast      — Latest GA" \
				"c" "candidate — Preview" \
				"e" "eus       — Extended Update Support" \
				2>"$_TUI_TMP"
			[[ $? -ne 0 ]] && continue
			local _new_channel
			case "$(<"$_TUI_TMP")" in
				s) _new_channel="stable" ;; f) _new_channel="fast" ;;
				c) _new_channel="candidate" ;; e) _new_channel="eus" ;;
				*) continue ;;
			esac
			if [[ "$_new_channel" != "$_channel" ]]; then
				replace-value-conf -q -n ocp_channel -v "$_new_channel" -f "$ABA_ROOT/aba.conf"
				ocp_channel="$_new_channel"
				tui_log "Upgrade dialog: channel changed to $_new_channel"
				# Re-enter with fresh targets for new channel
				mirror_prep_upgrade
				return $?
			fi
			continue
			;;
		b)
			dlg --backtitle "$(ui_backtitle)" --title "Change Base Version" \
				--inputbox "Enter new base version (x.y.z or x.y.z-rc.N):\n\nSet this to the lowest version among your running clusters." \
				0 0 "${_current_ver}" \
				2>"$_TUI_TMP"
			[[ $? -ne 0 ]] && continue
			local _new_base
			_new_base=$(<"$_TUI_TMP")
			_new_base=$(echo "$_new_base" | tr -d ' ')
			if ! _is_version_string "$_new_base"; then
				dlg --backtitle "$(ui_backtitle)" --msgbox "Invalid version format. Use x.y.z or x.y.z-rc.N" 0 0
				continue
			fi
			if ! verify_release_version_exists "$_new_base" "$_channel" 2>/dev/null; then
				dlg --backtitle "$(ui_backtitle)" --msgbox \
					"Version $_new_base not found in the $_channel channel.\n\nCheck the version number and try again." 0 0
				continue
			fi
			replace-value-conf -q -n ocp_version -v "$_new_base" -f "$ABA_ROOT/aba.conf"
			ocp_version="$_new_base"
			_invalidate_mirror_cache
			run_once -r -i "aba:upgrade-targets:${_new_base}" 2>/dev/null || true
			aba_upgrade_targets_start "$_new_base" "$_channel"
			mirror_prep_upgrade
			return $?
			;;
		*)
			# Numbered tags: lookup version (and optional channel switch) from maps
				_target_ver="${_tag_version_map[$_choice]:-}"
				if [[ -n "${_tag_channel_map[$_choice]:-}" ]]; then
					_channel="${_tag_channel_map[$_choice]}"
				fi
				;;
		esac

		# Verify version exists in Cincinnati graph (fast check before long oc-mirror run)
		if ! verify_release_version_exists "$_target_ver" "$_channel"; then
			dlg --backtitle "$(ui_backtitle)" --msgbox \
				"Version $_target_ver not found in '$_channel' channel.\n\nThis version may not have been released yet.\nCheck the channel or try a different version." 0 0
			continue
		fi

		# Validate upgrade path (uses verify_upgrade_path_exists --shell).
		local _path_shell
		_path_shell=$(verify_upgrade_path_exists "$_current_ver" "$_target_ver" "$_channel" --shell 2>/dev/null) || true

		if echo "$_path_shell" | grep -q 'REACHABLE=0'; then
			dlg --backtitle "$(ui_backtitle)" --title "Upgrade Path Not Available" --msgbox \
				"Cannot upgrade from ${_current_ver} to ${_target_ver}\n\
on the ${_channel} channel.\n\n\
Verify upgrade paths at:\nhttps://access.redhat.com/labs/ocpupgradegraph/update_path/" 0 0
			continue
		elif echo "$_path_shell" | grep -q 'CONDITIONAL=1'; then
			local _risks
			_risks=$(echo "$_path_shell" | grep -oP 'RISKS=\K\S+')
			local _risk_text=""
			local _r
			for _r in $(echo "${_risks:-}" | tr ',' '\n'); do
				[[ -n "$_r" ]] && _risk_text+="  - $_r\n"
			done
			dlg --backtitle "$(ui_backtitle)" --title "Upgrade Path Has Known Risks" \
				--yes-label "Continue" --no-label "Cancel" \
				--yesno "The upgrade path from ${_current_ver} to ${_target_ver}\nhas known risks:\n\n${_risk_text}\n\
These are documented conditions that may affect\n\
specific configurations. The upgrade will proceed\n\
but review these risks before upgrading your cluster.\n\n\
Continue with this target?" 0 0
			[[ $? -ne 0 ]] && continue
		fi

		break
	done

	# Choose sync vs save — mention channel switch if applicable
	local _upg_method="" _orig_channel="${ocp_channel:-stable}"
	local _switch_note=""
	if [[ "$_channel" != "$_orig_channel" ]]; then
		_switch_note="  4. Switch channel: ${_orig_channel} → ${_channel}\n"
	fi
	dlg --backtitle "$(ui_backtitle)" --title "Prepare Upgrade" \
		--cancel-label "$TUI2_BTN_CANCEL" \
		--ok-label "$TUI2_BTN_SELECT" \
		--menu "\nThis will:\n\n\
  1. Set target version to ${_target_ver}\n\
  2. Regenerate the ImageSet Config (if not user-edited)\n\
  3. Download upgrade images (optional)\n\
${_switch_note}\n\
How do you want to mirror the upgrade images?" 0 0 0 \
		"1" "Sync to registry (direct)" \
		"2" "Save to tar files (for transfer)" \
		"3" "Set target only (skip download)" \
		2>"$_TUI_TMP"
	[[ $? -ne 0 ]] && return 1
	_upg_method=$(<"$_TUI_TMP")

	# If user selected a version from a different channel, switch now
	if [[ "$_channel" != "$_orig_channel" ]]; then
		replace-value-conf -q -n ocp_channel -v "$_channel" -f "$ABA_ROOT/aba.conf"
		ocp_channel="$_channel"
		tui_log "Switched channel to $_channel (for upgrade to $_target_ver)"
	fi

	# Persist target version and kick off ISC regeneration after user confirmed
	replace-value-conf -q -n ocp_upgrade_to -v "$_target_ver" -f "$ABA_ROOT/mirror/mirror.conf"
	ocp_upgrade_to="$_target_ver"

	tui_kick_isconf_regen
	dlg --backtitle "$(ui_backtitle)" --infobox \
		"Generating ImageSet configuration...\n\n(May need to wait for operator catalog indexes to refresh)" 0 0
	run_once -q -w -i "aba:isconf:generate" 2>/dev/null || true

	local rc=0
	case "$_upg_method" in
		1)
			_ensure_platform_for_upgrade
			if ! mirror_available; then
				local _sz
				_sz=$(_mirror_size_clause)
				dlg --backtitle "$(ui_backtitle)" --title "$TUI2_TITLE_MIRROR_REQUIRED" \
					--yesno "Mirror registry is not installed.\n\nA mirror will be installed first, then upgrade images will be synced.${_sz}\n\nContinue?" 0 0
				[[ $? -ne 0 ]] && return 1
				_mirror_config_review || return 1
				_tui_install_mirror "Install Mirror" || return 1
			fi
			# Same sync the Mirror menu already runs in the progress dialog.
			local _cmd="aba --dir mirror --upgrade-to $_target_ver sync$(_tui_oc_mirror_retry_suffix)"
			local _title="Prepare Upgrade: ${_current_ver} → ${_target_ver}"
			_exec_with_progress "$_cmd --yes" "$_title" _invalidate_mirror_cache
			rc=$?
			[[ $rc -eq 2 ]] && confirm_and_execute "$_cmd" "$_title" _invalidate_mirror_cache && rc=$?
			if [[ $rc -eq 0 ]]; then
			dlg --backtitle "$(ui_backtitle)" --title "Upgrade Images Ready" \
				--msgbox "\nUpgrade images synced to registry.\n\n\
Next steps:\n\n\
  1. Day-2 / Cluster Management → Configure OperatorHub (D → R)\n\
  2. Day-2 / Cluster Management → Upgrade cluster (D → U)\n" 0 0
			fi
			;;
		2)
			_ensure_platform_for_upgrade
			# Same save the Mirror menu already runs in the progress dialog.
			local _cmd="aba --dir mirror --upgrade-to $_target_ver save$(_tui_oc_mirror_retry_suffix)"
			local _title="Prepare Upgrade: ${_current_ver} → ${_target_ver}"
			_exec_with_progress "$_cmd --yes" "$_title" _invalidate_mirror_cache
			rc=$?
			[[ $rc -eq 2 ]] && confirm_and_execute "$_cmd" "$_title" _invalidate_mirror_cache && rc=$?
			if [[ $rc -eq 0 ]]; then
				dlg --backtitle "$(ui_backtitle)" --title "Upgrade Images Ready" \
					--msgbox "\nUpgrade images saved successfully.\n\n\
To upgrade a disconnected cluster:\n\n\
  1. Copy all tar files to the internal host:\n\
     • mirror/data/*.tar  (images + upgrade bundle with ISC, CLIs, metadata)\n\n\
  2. On the internal host, place the files in mirror/data/:\n\
     • cp /transfer-media/*.tar ~/aba/mirror/data/\n\n\
  3. On the internal host TUI:\n\
     • Load images (L)\n\
     • Day-2 → Configure OperatorHub (D → R)\n\
     • Day-2 → Upgrade (D → U)\n" 0 0
			fi
			;;
		3)
			dlg --backtitle "$(ui_backtitle)" --title "Target Version Set" \
				--msgbox "\nUpgrade target set to ${_target_ver}.\n\nImageSet Config has been regenerated.\n\nWhen ready, mirror the upgrade images using:\n  • Sync to registry (Y), or\n  • Save to tar files (S)\n\nfrom the main menu." 0 0
			;;
	esac

	return $rc
}

# =============================================================================
# Sync Images (directly to registry)
# =============================================================================

mirror_sync() {
	tui_log "Action: Sync Images"
	_ensure_platform_for_upgrade
	_mirror_op_confirm "$TUI2_LABEL_SYNC" sync || return 1
	local _cmd="aba --dir mirror sync$(_tui_oc_mirror_retry_suffix)"
	# Try progress dialog first; falls back to confirm_and_execute if the
	# script doesn't emit PLAN events (returns 2).
	_exec_with_progress "$_cmd --yes" "$TUI2_LABEL_SYNC" _invalidate_mirror_cache
	local rc=$?
	[[ $rc -eq 2 ]] && confirm_and_execute "$_cmd" "$TUI2_LABEL_SYNC" _invalidate_mirror_cache && rc=$?
	[[ $rc -eq 0 ]] && _offer_day2_after_mirror_update
	return $rc
}

# =============================================================================
# Persist operator selection to aba.conf (so `aba isconf` picks it up)
# =============================================================================

# Tracks whether selection changed since last persist (avoids unnecessary ISC regen)
# Starts false: selection loaded from aba.conf matches what ISC was generated from
_OP_BASKET_DIRTY=false

_persist_operator_basket() {
	# If basket hasn't changed, just ensure ISC generation is running/done
	if [[ "$_OP_BASKET_DIRTY" != "true" ]]; then
		tui_ensure_isconf
		return
	fi

	if [[ ${#OP_BASKET[@]} -eq 0 ]]; then
		replace-value-conf -q -n ops     -v "" -f "$ABA_ROOT/aba.conf"
		replace-value-conf -q -n op_sets -v "" -f "$ABA_ROOT/aba.conf"
		tui_log "Persisted empty operator selection to aba.conf"
	else
		# Generate sorted operator list for dedup comparison
		local new_op_list
		new_op_list=$(printf "%s\n" "${!OP_BASKET[@]}" | sort | paste -sd, -)

		# Check if an identical custom set already exists
		local found_duplicate="" existing_file existing_op_list
		for existing_file in "$ABA_ROOT"/templates/operator-set-custom-*; do
			[[ -f "$existing_file" ]] || continue
			existing_op_list=$(tail -n +2 "$existing_file" | sort | paste -sd, -)
			if [[ "$new_op_list" == "$existing_op_list" ]]; then
				found_duplicate=$(basename "$existing_file")
				found_duplicate=${found_duplicate#operator-set-}  # strip prefix → "custom-20260701-005753"
				break
			fi
		done

		local custom_set_name
		if [[ -n "$found_duplicate" ]]; then
			custom_set_name="$found_duplicate"
		else
			local timestamp
			timestamp=$(date +%Y%m%d-%H%M%S)
			custom_set_name="custom-${timestamp}"
			local custom_set_file="$ABA_ROOT/templates/operator-set-${custom_set_name}"

			# Delete old custom sets
			for existing_file in "$ABA_ROOT"/templates/operator-set-custom-*; do
				[[ -f "$existing_file" ]] && rm -f "$existing_file"
			done

			{
				echo "# Name: Custom Operator Set $(date '+%Y-%m-%d %H:%M')"
				printf "%s\n" "${!OP_BASKET[@]}" | sort
			} > "$custom_set_file"
		fi

		replace-value-conf -q -n ops     -v ""               -f "$ABA_ROOT/aba.conf"
		replace-value-conf -q -n op_sets -v "$custom_set_name" -f "$ABA_ROOT/aba.conf"
		tui_log "Persisted ${#OP_BASKET[@]} operators as op_sets=$custom_set_name"
	fi

	# Kick off ISC regeneration in background (non-blocking)
	tui_kick_isconf_regen

	_OP_BASKET_DIRTY=false
}

# Run a basket sub-menu and auto-persist if the basket changed
_with_basket_dirty_check() {
	local _pre_hash _post_hash
	_pre_hash=$(printf '%s\n' "${!OP_BASKET[@]}" | sort | md5sum)
	"$@"
	_post_hash=$(printf '%s\n' "${!OP_BASKET[@]}" | sort | md5sum)
	if [[ "$_pre_hash" != "$_post_hash" ]]; then
		_OP_BASKET_DIRTY=true
		_persist_operator_basket
	fi
}

# =============================================================================
# View ImageSet Config (read-only or editable)
# =============================================================================

# =============================================================================
# Mirror Payload Menu (was: View ImageSet Config)
# =============================================================================

mirror_payload_menu() {
	local readonly="${1:-false}"
	[[ "$readonly" != "true" ]] && { _require_podman || return 0; }
	local isconf_file="$ABA_ROOT/mirror/data/imageset-config.yaml"
	tui_log "Action: Mirror Payload (readonly=$readonly)"

	# Ensure selection is persisted and ISC gen is running (skip in DISCO readonly mode)
	[[ "$readonly" != "true" ]] && _persist_operator_basket

	# Wait for background ISC generation (kicked off at startup or after config change)
	# Skip in DISCO mode (readonly) — ISC is already baked into the bundle
	if [[ "$readonly" != "true" ]]; then
	if ! run_once -p -i "aba:isconf:generate" 2>/dev/null; then
		dlg --backtitle "$(ui_backtitle)" --infobox \
			"$TUI2_MSG_ISC_GENERATING" 0 0
		local _gen_out _gen_rc=0
		_gen_out=$(run_once -q -w -i "aba:isconf:generate" -- \
			make -sC "$ABA_ROOT/mirror" isconf 2>&1) || _gen_rc=$?
	else
		# Task completed previously — check if it failed
		local _gen_out="" _gen_rc
		_gen_rc=$(run_once -E -i "aba:isconf:generate" 2>/dev/null) || _gen_rc=""
		_gen_rc="${_gen_rc:-0}"
	fi
	if [[ "${_gen_rc:-0}" -ne 0 ]]; then
			tui_log "ERROR: ISC generation failed (rc=$_gen_rc): $_gen_out"
		local _isconf_err="${_gen_out}"
		if [[ -z "$_isconf_err" ]]; then
			_isconf_err=$(run_once -o -i "aba:isconf:generate" 2>/dev/null | tail -12 | tail -c 800)
		fi
		if [[ -z "$_isconf_err" ]]; then
			_isconf_err=$(run_once -e -i "aba:isconf:generate" 2>/dev/null | tail -8 | tail -c 600)
		fi
		if [[ -z "$_isconf_err" && -n "$CATALOG_ERROR" ]]; then
			_isconf_err="$CATALOG_ERROR"
		fi
		_isconf_err="${_isconf_err//$'\n'/\\n}"

		# Check structured error tag written by aba_abort --tag
		local _abort_tag=""
		[[ -f "$HOME/.aba/.abort-tag" ]] && _abort_tag=$(<"$HOME/.aba/.abort-tag")
		rm -f "$HOME/.aba/.abort-tag"

		local _dlg_title _dlg_msg
		if [[ "$_abort_tag" == "upgrade-path" ]]; then
			_dlg_title="Upgrade Path Error"
			_dlg_msg="The upgrade target cannot be reached.\n\n"
			_dlg_msg="${_dlg_msg}${_isconf_err:-Unknown error}"
			_dlg_msg="${_dlg_msg}\n\nTo fix in the TUI:"
			_dlg_msg="${_dlg_msg}\n  • Prepare Upgrade (U) → clear or change target"
			_dlg_msg="${_dlg_msg}\n  • Rerun Wizard (W) → change channel/version"
		else
			_dlg_title="ImageSet Generation Failed"
			_dlg_msg="ImageSet configuration generation failed."
			_dlg_msg="${_dlg_msg}\n\n${_isconf_err:-Unknown error}"
			_dlg_msg="${_dlg_msg}\n\n$(_tui_catalog_error_hints)"
		fi
		dlg --backtitle "$(ui_backtitle)" --title "$_dlg_title" \
			--msgbox "$_dlg_msg" 0 0
		# Clear the failed task so a retry re-runs generation
		run_once -c -i "aba:isconf:generate" 2>/dev/null || true
		return 0
	fi
	fi  # readonly guard

	if [[ "$readonly" == "true" ]]; then
		dlg --backtitle "$(ui_backtitle)" --title "$TUI2_TITLE_DISCO_VIEW_ISC" \
			--exit-label "OK" \
			--textbox "$isconf_file" 0 0
	else
		local default_item="O"
		while :; do
		# Read current exclusion states from aba.conf
		source <(normalize-aba-conf) 2>/dev/null
		local _excl_plat="${excl_platform:-false}"
		local _excl_addl="${excl_additional:-false}"
		local _excl_ops="${excl_operators:-false}"

		# Build context summary
		local _op_count=0
		if declare -p OP_BASKET &>/dev/null; then
			_op_count=${#OP_BASKET[@]}
		else
			local _isc_file="$ABA_ROOT/mirror/data/imageset-config.yaml"
			if [[ -f "$_isc_file" ]]; then
				_op_count=$(_isc_operator_count "$_isc_file")
			fi
		fi

		# Toggle labels: release images
		local _excl_plat_label
		if [[ "$_excl_plat" == "true" ]]; then
			_excl_plat_label="Release Images: \Z1excluded\Zn"
		else
			_excl_plat_label="Release Images: \Z2included\Zn"
		fi

		# Toggle labels: additional images
		local _excl_addl_label
		if [[ "$_excl_addl" == "true" ]]; then
			_excl_addl_label="Additional Images: \Z1excluded\Zn"
		else
			_excl_addl_label="Additional Images: \Z2included\Zn"
		fi

		# Toggle labels: operator images
		local _excl_ops_label
		if [[ "$_excl_ops" == "true" ]]; then
			_excl_ops_label="Operator Images: \Z1excluded\Zn"
		else
			_excl_ops_label="Operator Images: \Z2included\Zn"
		fi

		# Prepare Upgrade label
		local _upg_label="Prepare Upgrade"
		local _upg_target=""
		if [[ -f "$ABA_ROOT/mirror/mirror.conf" ]]; then
			_upg_target=$(grep '^ocp_upgrade_to=' "$ABA_ROOT/mirror/mirror.conf" 2>/dev/null | head -1 | cut -d= -f2- | sed 's/[[:space:]]*#.*//')
		fi
		if [[ -n "$_upg_target" && "$_upg_target" != "${ocp_version:-}" ]]; then
			_upg_label="Prepare Upgrade [→ ${_upg_target}]"
		fi

		local _payload_summary="$(dist_display) ${ocp_version:-?} ${ocp_channel:-}"
		[[ $_op_count -gt 0 ]] && _payload_summary+=" · ${_op_count} $( (( _op_count == 1 )) && echo operator || echo operators)"

		# Count additional images
		local _img_count=0
		if [[ -f "$ABA_ROOT/images.conf" ]]; then
			_img_count=$(_read_images_conf "$ABA_ROOT/images.conf" | wc -l)
		fi

		# Exclusion info + contradiction warnings:
		# Summary bullets (non-contradiction) go on the OCP line.
		# Contradiction warnings go on separate lines below.
		if [[ "$_excl_ops" == "true" ]] && ! [[ -n "${op_sets:-}" || -n "${ops:-}" ]]; then
			_payload_summary+=" · operators: excluded"
		fi
		if [[ "$_excl_addl" == "true" && $_img_count -eq 0 ]]; then
			_payload_summary+=" · additional: excluded"
		fi
		if [[ "$_excl_plat" == "true" ]]; then
			_payload_summary+="\n\\Z1WARNING: Release images excluded — they won't be mirrored\\Zn"
		fi
		if [[ ( -n "${op_sets:-}" || -n "${ops:-}" ) && "$_excl_ops" == "true" ]]; then
			_payload_summary+="\n\\Z1WARNING: Operators selected but excluded — they won't be mirrored\\Zn"
		fi
		if [[ $_img_count -gt 0 && "$_excl_addl" == "true" ]]; then
			_payload_summary+="\n\\Z1WARNING: Additional images configured but excluded — they won't be mirrored\\Zn"
		fi

		local _op_suffix="" _img_suffix=""
		[[ $_op_count -gt 0 ]] && _op_suffix=" (${_op_count})"
		[[ $_img_count -gt 0 ]] && _img_suffix=" (${_img_count})"

		local _payload_items=()
		_payload_items+=("W" "$(dist_display) version / channel (${ocp_version:-?} ${ocp_channel:-})")
		_payload_items+=("O" "Select Operators${_op_suffix}")
		_payload_items+=("G" "$TUI2_LABEL_IMAGES${_img_suffix}")
		_payload_items+=("U" "$_upg_label")
		_payload_items+=("" "──── Include / Exclude ─────────────")
		_payload_items+=("P" "$_excl_plat_label")
		_payload_items+=("K" "$_excl_ops_label")
		_payload_items+=("T" "$_excl_addl_label")
		_payload_items+=("" "────────────────────────────────────")
		_payload_items+=("A" "Advanced (View/Edit/Reset Config)")

		dlg --backtitle "$(ui_backtitle)" --title "$TUI2_TITLE_CONNO_PAYLOAD" \
			--cancel-label "$TUI2_BTN_BACK" \
			--ok-label "Select" \
			--help-button \
			--default-item "$default_item" \
			--menu "${_payload_summary}" 0 0 0 \
				"${_payload_items[@]}" \
				2>"$_TUI_TMP"
			local rc=$?
			case "$rc" in
				2)
					show_help "Mirror Payload" \
"Configure what gets mirrored — and transferred in air-gapped environments.

The mirror payload defines which images ($(dist_display) release, operators, extras) will
be synced to your mirror registry (connected) or saved to a tar for transfer
across the air gap (disconnected).

The imageset-config.yaml (ISC) is built automatically from these settings.

• $(dist_display) version / channel — change the $(dist_display) version or update channel
• Select Operators — choose which operators to include
• Additional Images — add extra container images (UBI, support-tools, etc.)
• Prepare Upgrade — set an upgrade target version

Include / Exclude toggles:
• Release Images — toggle platform/release images on or off.
  When excluded, only operators are mirrored — useful when release
  images are already in the mirror.
• Operator Images — toggle operator images on or off.
  When excluded, operators are skipped entirely.
• Additional Images — toggle additional images on or off.
  The images.conf file is kept intact — toggle back on to re-include.

• Advanced — view, edit, or reset the raw imageset-config.yaml"
					continue
					;;
				0) ;;
				*) return 0 ;;
			esac

			local choice
			choice=$(<"$_TUI_TMP")
			[[ -z "$choice" ]] && continue
			default_item="$choice"

			case "$choice" in
			W)
				tui_change_version
				;;
			O)
				mirror_select_operators
				;;
			G)
				mirror_manage_images
				;;
			U)
				mirror_prep_upgrade
				;;
			P)
				if [[ "$_excl_plat" == "true" ]]; then
					replace-value-conf -n excl_platform -v "false" -f "$ABA_ROOT/aba.conf" >>"$_TUI_LOG_FILE" 2>&1
					tui_log "Settings: excl_platform=false (all images)"
				else
					replace-value-conf -n excl_platform -v "true" -f "$ABA_ROOT/aba.conf" >>"$_TUI_LOG_FILE" 2>&1
					tui_log "Settings: excl_platform=true (operators only)"
				fi
				tui_kick_isconf_regen >>"$_TUI_LOG_FILE" 2>&1
				;;
			K)
				if [[ "$_excl_ops" == "true" ]]; then
					replace-value-conf -n excl_operators -v "false" -f "$ABA_ROOT/aba.conf" >>"$_TUI_LOG_FILE" 2>&1
					tui_log "Settings: excl_operators=false (operators included)"
				else
					replace-value-conf -n excl_operators -v "true" -f "$ABA_ROOT/aba.conf" >>"$_TUI_LOG_FILE" 2>&1
					tui_log "Settings: excl_operators=true (operators excluded)"
				fi
				tui_kick_isconf_regen >>"$_TUI_LOG_FILE" 2>&1
				;;
			T)
				if [[ "$_excl_addl" == "true" ]]; then
					replace-value-conf -n excl_additional -v "false" -f "$ABA_ROOT/aba.conf" >>"$_TUI_LOG_FILE" 2>&1
					tui_log "Settings: excl_additional=false (additional images included)"
				else
					replace-value-conf -n excl_additional -v "true" -f "$ABA_ROOT/aba.conf" >>"$_TUI_LOG_FILE" 2>&1
					tui_log "Settings: excl_additional=true (additional images excluded)"
				fi
				tui_kick_isconf_regen >>"$_TUI_LOG_FILE" 2>&1
				;;
			A)
				_mirror_isc_advanced
				;;
		esac
		done
	fi
	return 0
}

# =============================================================================
# Advanced ISC Options (View / Edit / Reset)
# =============================================================================

_mirror_isc_advanced() {
	local isconf_file="$ABA_ROOT/mirror/data/imageset-config.yaml"
	local default_item="V"
	while :; do
		local _adv_items=()
		_adv_items+=("V" "View imageset-config.yaml")
		_adv_items+=("E" "Edit imageset-config.yaml")
		_adv_items+=("R" "Reset Config (regenerate from aba.conf + mirror.conf)")

		dlg --backtitle "$(ui_backtitle)" --title "$TUI2_TITLE_CONNO_ISC_ADVANCED" \
			--cancel-label "$TUI2_BTN_BACK" \
			--ok-label "Select" \
			--help-button \
			--default-item "$default_item" \
			--menu "View, edit, or reset the generated ImageSet configuration." 0 0 0 \
				"${_adv_items[@]}" \
				2>"$_TUI_TMP"
		local rc=$?
		case "$rc" in
			2)
				show_help "$TUI2_TITLE_CONNO_ISC_ADVANCED" \
"The imageset-config.yaml (ISC) controls which container images
are mirrored — $(dist_display) release images, operators, and additional images.

ABA generates and manages this file automatically based on your
settings in aba.conf and mirror.conf. In most cases you should
use the Mirror Payload menu to change what gets mirrored.

• View — inspect the current ISC (read-only)

• Edit — open the ISC in an editor. ABA preserves your manual
  edits on subsequent regenerations. Only edit if you need
  fine-grained control not available through the menu
  (e.g. pinning a specific operator channel or version).

• Reset — discard all manual edits and regenerate the ISC
  based on aba.conf + mirror.conf settings.
  Use this if the file is corrupted or you want a clean start."
				continue
				;;
			0) ;;
			*) return 0 ;;
		esac

		local choice
		choice=$(<"$_TUI_TMP")
		[[ -z "$choice" ]] && continue
		default_item="$choice"

			case "$choice" in
				V|E)
					# Wait for any in-flight ISC regeneration to finish
				tui_wait_isconf
					;;&
				V)
					dlg --backtitle "$(ui_backtitle)" --title "$TUI2_TITLE_CONNO_VIEW_ISC" \
						--exit-label "OK" --textbox "$isconf_file" 0 0
					;;
				E)
					dlg --backtitle "$(ui_backtitle)" --title "$TUI2_TITLE_CONNO_EDIT_ISC" \
						--ok-label "$TUI2_BTN_SAVE" --cancel-label "$TUI2_BTN_CANCEL" \
						--editbox "$isconf_file" 0 0 2>"$_TUI_TMP"
					if [[ $? -eq 0 ]]; then
						if ! diff -q "$_TUI_TMP" "$isconf_file" >/dev/null 2>&1; then
							cp "$_TUI_TMP" "$isconf_file"
						tui_kick_isconf_regen
							tui_log "ISC saved by user"
							dlg --backtitle "$(ui_backtitle)" --msgbox \
								"$TUI2_MSG_ISC_SAVED" 0 0 || true
						fi
					fi
					;;
				R)
				dlg --backtitle "$(ui_backtitle)" --title "Confirm Reset" \
					--yes-label "Reset" --no-label "Cancel" \
					--defaultno --yesno "\nThis will discard any manual edits and regenerate\nimageset-config.yaml from aba.conf + mirror.conf\n(version, channel, operators).\n\nAre you sure?" 0 0
					if [[ $? -eq 0 ]]; then
						touch "$ABA_ROOT/mirror/data/.created" 2>/dev/null
						rm -f "$ABA_ROOT/mirror/imageset-config-save.yaml" 2>/dev/null
						run_once -r -i "aba:isconf:generate" 2>/dev/null || true
						dlg --backtitle "$(ui_backtitle)" --infobox "Regenerating..." 0 0
						local _regen_out _regen_rc=0
						_regen_out=$(run_once -q -w -i "aba:isconf:generate" -- \
							make -sC "$ABA_ROOT/mirror" isconf 2>&1) || _regen_rc=$?
						tui_log "ISC regeneration output (rc=$_regen_rc): $_regen_out"
						if [[ $_regen_rc -ne 0 ]]; then
						dlg --backtitle "$(ui_backtitle)" --title "Reset Failed" \
								--msgbox "$_regen_out" 0 0
						else
							dlg --backtitle "$(ui_backtitle)" --title "Regenerated imageset-config.yaml" \
								--exit-label "OK" --textbox "$isconf_file" 0 0
						fi
					fi
				;;
		esac
		done
}

# =============================================================================
# Select Operators (adapted from v1)
# =============================================================================

mirror_select_operators() {
	_require_podman || return 0
	local wizard_mode="${1:-}"

	tui_log "Action: Select Operators"

	# Use the upgrade target's catalog when in upgrade mode (matches ISC generator logic)
	local version_short
	if [[ -n "${ocp_upgrade_to:-}" && "$ocp_upgrade_to" != "${ocp_version:-}" ]]; then
		version_short=$(_ver_minor "$ocp_upgrade_to")
	else
	version_short=$(_ver_minor "$ocp_version")
	fi

	# Ensure catalogs are available
	if ! tui_ensure_catalogs_ready "$version_short"; then
		tui_log "ERROR: Catalog download failed (see log)"
		local _cat_err="${CATALOG_ERROR:-Unknown error}"
		_cat_err="${_cat_err//$'\n'/\\n}"
		local _dlg_msg="Operator catalog download failed."
		_dlg_msg="${_dlg_msg}\n\n${_cat_err}"
		_dlg_msg="${_dlg_msg}\n\n$(_tui_catalog_error_hints)"
		dlg --backtitle "$(ui_backtitle)" --title "Catalog Download Failed" \
			--msgbox "$_dlg_msg" 0 0
		return 1
	fi

	# Delegate to the operator selection menu (same as v1 structure)
	_operator_menu "$version_short" "${wizard_mode:-}"
	return $?
}

_operator_menu() {
	local version_short="$1"
	local wizard_mode="${2:-}"

	# Capture operator sets at entry for companion image prompt
	local _entry_op_sets=""
	local _k
	for _k in "${!OP_SET_ADDED[@]}"; do
		_entry_op_sets+="$_k "
	done

	local default_item="1"
	while :; do
		local basket_count="${#OP_BASKET[@]}"

		# Build catalog operator counts for menu text (aligned columns)
		local _cat_stats="" _cat _count _idx _line
		for _cat in redhat-operator certified-operator community-operator; do
			_idx="$ABA_ROOT/.index/${_cat}-index-v${version_short}"
			if [[ -s "$_idx" ]]; then
				_count=$(wc -l < "$_idx")
				printf -v _line "  %-22s %s" "${_cat}s:" "$_count"
			else
				printf -v _line "  %-22s %s" "${_cat}s:" "(downloading)"
			fi
			[[ -n "$_cat_stats" ]] && _cat_stats="${_cat_stats}\n"
			_cat_stats="${_cat_stats}${_line}"
		done

		dlg --backtitle "$(ui_backtitle)" --title "$TUI2_TITLE_OPERATORS" \
			--default-item "$default_item" \
			--cancel-label "$TUI2_BTN_BACK" \
			--help-button \
			--ok-label "$TUI2_BTN_SELECT" \
			--extra-button --extra-label "$TUI2_BTN_DONE" \
			--menu "Available catalogs:\n\n${_cat_stats}" 0 0 0 \
			1 "Select Operator Sets" \
			2 "Search Operator Names" \
			3 "View/Edit Selection ($basket_count operator$( [[ $basket_count -ne 1 ]] && echo s))" \
			4 "Clear Selection" \
			2>"$_TUI_TMP"
		local rc=$?

		case "$rc" in
			2)
				show_help "$TUI2_HELP_TITLE_OPERATORS" \
"Choose operators to include in your mirror/bundle.

• Operator Sets: pre-defined groups (ocp, odf, virt, acm, quay...)

• Search: find operators by name in the catalog

• View/Edit Selection: see and modify your current selection

• Clear: remove all operators from the selection

Selected operators will be included in the ImageSet config."
				continue
				;;
			3)
				# Done
				if [[ ${#OP_BASKET[@]} -eq 0 ]]; then
					dlg --backtitle "$(ui_backtitle)" \
						--title "Warning: No Operators Selected" \
						--yes-label "Continue" \
						--no-label "Go Back" \
						--yesno \
						"\nNo operators are selected.\n\nContinue without any operators?" \
						9 50
					local _nb_rc=$?
					[[ $_nb_rc -ne 0 ]] && continue
					# Persist the empty selection if it changed
					if [[ "$_OP_BASKET_DIRTY" == "true" ]]; then
						_persist_operator_basket
					fi
				fi
				tui_log "Operator selection done with $basket_count operators"
				# Check for companion image sets for newly added operator sets
				_tui_offer_companion_images "$_entry_op_sets"
				return 0
				;;
			1|255)
				# Wizard: Back returns to platform; action menu treats Back same as Done
				if [[ "$wizard_mode" == "wizard" ]]; then
					return 2
				fi
				return 0
				;;
			0) ;;
		esac

		local choice
		choice=$(<"$_TUI_TMP")
		[[ -n "$choice" ]] && default_item="$choice"

		case "$choice" in
			1) _with_basket_dirty_check _operator_sets "$version_short"
			   [[ ${#OP_BASKET[@]} -gt 0 ]] && default_item=3
			   ;;
			2) _with_basket_dirty_check _operator_search "$version_short"
			   [[ ${#OP_BASKET[@]} -gt 0 ]] && default_item=3
			   ;;
			3) _with_basket_dirty_check _operator_view_basket
			   ;;
			4)
				if [[ ${#OP_BASKET[@]} -eq 0 ]]; then
					dlg --backtitle "$(ui_backtitle)" --msgbox "Selection is already empty." 0 0
				else
					dlg --backtitle "$(ui_backtitle)" --title "$TUI2_TITLE_CLEAR_BASKET" \
						--defaultno \
						--yes-label "Clear" --no-label "$TUI2_BTN_CANCEL" \
						--yesno "Remove all ${#OP_BASKET[@]} $( (( ${#OP_BASKET[@]} == 1 )) && echo operator || echo operators) from selection?" 0 0
					if [[ $? -eq 0 ]]; then
						OP_BASKET=()
						OP_SET_ADDED=()
						_OP_BASKET_DIRTY=true
						_persist_operator_basket
						tui_log "Selection cleared"
						dlg --backtitle "$(ui_backtitle)" --msgbox "Selection cleared." 0 0
					fi
				fi
				;;
		esac
	done
}

_operator_sets() {
	local version_short="$1"

	# Build checklist items (tag=set_key, description=display_name, state=on/off)
	local items=()
	local set_file set_key display state
	for set_file in "$ABA_ROOT"/templates/operator-set-*; do
		[[ -f "$set_file" ]] || continue
		set_key="${set_file##*operator-set-}"          # extract set name from full path
		display=$(head -n1 "$set_file" 2>/dev/null | sed 's/^# *//' | sed 's/^Name: *//')
		[[ -z "$display" ]] && display="$set_key"
		state="off"
		[[ "${OP_SET_ADDED[$set_key]:-}" == "1" ]] && state="on"
		items+=("$set_key" " $display" "$state")
	done

	if [[ ${#items[@]} -eq 0 ]]; then
		dlg --backtitle "$(ui_backtitle)" --msgbox "$TUI2_MSG_NO_OPERATOR_SETS" 0 0
		return
	fi

	local num_sets=$((${#items[@]} / 3))
	local list_h=$((num_sets < 18 ? num_sets + 2 : 18))

	dlg --backtitle "$(ui_backtitle)" --title "$TUI2_TITLE_OPERATOR_SETS" \
		--cancel-label "$TUI2_BTN_BACK" \
		--ok-label "Apply" \
		--separate-output \
		--checklist "$TUI2_MSG_OPERATOR_SET_MENU" 0 70 $list_h \
		"${items[@]}" \
		2>"$_TUI_TMP"
	local rc=$?
	[[ $rc -ne 0 ]] && return

	# Build set of what user selected
	declare -A _newly_selected=()
	local k
	while IFS= read -r k; do
		k="${k#"${k%%[![:space:]]*}"}"          # trim all leading whitespace
		k="${k%"${k##*[![:space:]]}"}"          # trim all trailing whitespace
		[[ -n "$k" ]] && _newly_selected["$k"]=1
	done < "$_TUI_TMP"

	# Remove operators from sets that were unchecked
	local prev_set
	for prev_set in "${!OP_SET_ADDED[@]}"; do
		if [[ -z "${_newly_selected[$prev_set]:-}" ]]; then
			local sf="$ABA_ROOT/templates/operator-set-$prev_set"
			if [[ -f "$sf" ]]; then
				local line
				while IFS= read -r line; do
					[[ "$line" =~ ^[[:space:]]*# ]] && continue
					[[ -z "$line" ]] && continue
					line="${line%%#*}"                          # strip inline comment
					line="${line#"${line%%[![:space:]]*}"}"     # trim leading whitespace
					line="${line%"${line##*[![:space:]]}"}"     # trim trailing whitespace
					[[ -z "$line" ]] && continue
					unset 'OP_BASKET[$line]'
				done < "$sf"
			fi
			unset 'OP_SET_ADDED[$prev_set]'
			tui_log "Removed operator set: $prev_set"
		fi
	done

	# Add operators from all checked sets (always, even if previously added).
	# A set that was just turned on may name packages this version's catalogs
	# do not have. Those stay out of the selection. Say so once, here.
	local new_set _set_is_new _miss_text=""
	local -a _set_miss=()
	for new_set in "${!_newly_selected[@]}"; do
		_set_is_new=1
		[[ "${OP_SET_ADDED[$new_set]:-}" == "1" ]] && _set_is_new=0
		_set_miss=()
		local sf="$ABA_ROOT/templates/operator-set-$new_set"
		if [[ -f "$sf" ]]; then
			local line
			while IFS= read -r line; do
				[[ "$line" =~ ^[[:space:]]*# ]] && continue
				[[ -z "$line" ]] && continue
				line="${line%%#*}"                          # strip inline comment
				line="${line#"${line%%[![:space:]]*}"}"     # trim leading whitespace
				line="${line%"${line##*[![:space:]]}"}"     # trim trailing whitespace
				[[ -z "$line" ]] && continue
				if awk -v name="${line%%:*}" '$1 == name {found=1; exit} END {exit !found}' "$ABA_ROOT"/.index/*-index-v${version_short} 2>/dev/null; then
					OP_BASKET["$line"]=1
				elif [[ "$_set_is_new" -eq 1 ]]; then
					_set_miss+=("$line")
				fi
			done < "$sf"
		fi
		if [[ "$_set_is_new" -eq 1 && ${#_set_miss[@]} -gt 0 ]]; then
			_miss_text+="$new_set:\n"
			local _m
			for _m in "${_set_miss[@]}"; do
				_miss_text+="  ${_m}\n"
			done
		fi
		OP_SET_ADDED["$new_set"]=1
		tui_log "Added operator set: $new_set"
	done
	if [[ -n "$_miss_text" ]]; then
		dlg --backtitle "$(ui_backtitle)" --title "Operators Not in Catalog" \
			--msgbox "These operators were not found in any ${version_short} catalog.\nThey will not be included in the image set for version ${version_short}.\n\n${_miss_text}" 0 0
	fi
	tui_log "After set selection — selection: ${#OP_BASKET[@]}, sets: ${!OP_SET_ADDED[*]}"
}

_operator_search() {
	local version_short="$1"

	dlg --backtitle "$(ui_backtitle)" --title "$TUI2_TITLE_OPERATOR_SEARCH" \
		--cancel-label "$TUI2_BTN_BACK" \
		--inputbox "$TUI2_MSG_OPERATOR_SEARCH_PROMPT" 0 0 "" \
		2>"$_TUI_TMP"
	local rc=$?
	[[ $rc -ne 0 ]] && return

	local query
	query=$(<"$_TUI_TMP")
	[[ -z "$query" ]] && return
	if [[ ${#query} -lt 2 ]]; then
		dlg --backtitle "$(ui_backtitle)" --msgbox "Please enter at least 2 characters." 0 0
		return
	fi

	# Search across all catalog indexes (format: "op-name  Display Name  channel")
	# Priority order: redhat, certified, community — first match per operator wins
	local items=()
	local line op_name display_name state catalog_label
	declare -A _seen_ops=()
	while IFS= read -r line; do
		line="${line#"${line%%[![:space:]]*}"}"  # trim all leading whitespace
		line="${line%"${line##*[![:space:]]}"}"  # trim all trailing whitespace
		[[ -z "$line" ]] && continue
		# Multi-file grep prepends "filename:line" — extract catalog from the filename
		catalog_label=""
		case "${line%%:*}" in
			*redhat-operator*)    catalog_label="redhat" ;;
			*certified-operator*) catalog_label="certified" ;;
			*community-operator*) catalog_label="community" ;;
		esac
		line="${line#*:}"                        # strip filename prefix
		op_name="${line%%[[:space:]]*}"          # first word = operator name
		[[ -z "$op_name" ]] && continue
		[[ -n "${_seen_ops[$op_name]:-}" ]] && continue
		_seen_ops["$op_name"]=1
		display_name=$(echo "$line" | awk '{$1=""; $NF=""; gsub(/^ +| +$/, ""); print}')
		state="off"
		[[ -n "${OP_BASKET[$op_name]:-}" ]] && state="on"
		items+=("$op_name" "$(printf '%-48s %s' "${display_name:--}" "${catalog_label:+($catalog_label)}")" "$state")
	# -H includes filename prefix for catalog detection
	done < <(grep -HiF "$query" \
		"$ABA_ROOT"/.index/redhat-operator-index-v${version_short} \
		"$ABA_ROOT"/.index/certified-operator-index-v${version_short} \
		"$ABA_ROOT"/.index/community-operator-index-v${version_short} \
		2>/dev/null | head -100)

	if [[ ${#items[@]} -eq 0 ]]; then
		dlg --backtitle "$(ui_backtitle)" --msgbox "$(printf "$TUI2_MSG_NO_SEARCH_RESULTS" "$query")" 0 0
		return
	fi

	local num_ops=$((${#items[@]} / 3))
	local list_h=$((num_ops < 18 ? num_ops + 2 : 18))

	dlg --backtitle "$(ui_backtitle)" --title "Search Results: $query" \
		--cancel-label "$TUI2_BTN_BACK" \
		--ok-label "Add to Selection" \
		--separate-output \
		--checklist "$TUI2_MSG_OPERATOR_SEARCH_MENU" 0 0 $list_h \
		"${items[@]}" \
		2>"$_TUI_TMP"
	rc=$?
	[[ $rc -ne 0 ]] && return

	# Build set of what user selected
	declare -A _SEL=()
	while IFS= read -r line; do
		line="${line#"${line%%[![:space:]]*}"}"  # trim all leading whitespace
		line="${line%"${line##*[![:space:]]}"}"  # trim all trailing whitespace
		[[ -n "$line" ]] && _SEL["$line"]=1
	done < "$_TUI_TMP"

	# Add newly selected, remove unchecked
	local op
	for ((i=0; i<${#items[@]}; i+=3)); do
		op="${items[$i]}"
		if [[ -n "${_SEL[$op]:-}" ]]; then
			[[ -z "${OP_BASKET[$op]:-}" ]] && OP_BASKET["$op"]=1
		elif [[ -n "${OP_BASKET[$op]:-}" ]]; then
			unset 'OP_BASKET[$op]'
			tui_log "Removed operator: $op"
		fi
	done
	tui_log "Search complete, selection now: ${#OP_BASKET[@]} operators"
}

_operator_view_basket() {
	if [[ ${#OP_BASKET[@]} -eq 0 ]]; then
		dlg --backtitle "$(ui_backtitle)" --msgbox "$TUI2_MSG_BASKET_EMPTY" 0 0
		return
	fi

	local version_short
	if [[ -n "${ocp_upgrade_to:-}" && "$ocp_upgrade_to" != "${ocp_version:-}" ]]; then
		version_short=$(_ver_minor "$ocp_upgrade_to")
	else
	version_short=$(_ver_minor "$ocp_version")
	fi
	local items=()
	local op display_name line catalog_label
	for op in $(echo "${!OP_BASKET[@]}" | tr ' ' '\n' | sort); do
		display_name=""
		catalog_label=""
		# Multi-file grep prepends "filename:line" — extract catalog from the filename
		# -m1 returns one match per file; head -1 ensures a single result
		line=$(grep -m1 "^${op%%:*}[[:space:]]" \
			"$ABA_ROOT"/.index/redhat-operator-index-v${version_short} \
			"$ABA_ROOT"/.index/certified-operator-index-v${version_short} \
			"$ABA_ROOT"/.index/community-operator-index-v${version_short} \
			2>/dev/null | head -1)
		if [[ -n "$line" ]]; then
			case "${line%%:*}" in
				*redhat-operator*)    catalog_label="redhat" ;;
				*certified-operator*) catalog_label="certified" ;;
				*community-operator*) catalog_label="community" ;;
			esac
			line="${line#*:}"
			display_name=$(echo "$line" | awk '{$1=""; $NF=""; gsub(/^ +| +$/, ""); print}')
		fi
		items+=("$op" "$(printf '%-48s %s' "${display_name:--}" "${catalog_label:+($catalog_label)}")" "on")
	done

	local num_ops=$((${#items[@]} / 3))
	local list_h=$((num_ops < 18 ? num_ops + 2 : 18))

	dlg --backtitle "$(ui_backtitle)" --title "Operator Selection (${#OP_BASKET[@]})" \
		--cancel-label "$TUI2_BTN_BACK" \
		--ok-label "Apply" \
		--separate-output \
		--checklist "Uncheck to remove. Use spacebar to toggle:" 0 0 $list_h \
		"${items[@]}" \
		2>"$_TUI_TMP"
	local rc=$?
	[[ $rc -ne 0 ]] && return

	# Rebuild selection from what remains checked
	declare -A _KEPT=()
	local line
	while IFS= read -r line; do
		line="${line##[[:space:]]}"              # trim leading whitespace
		line="${line%%[[:space:]]}"              # trim trailing whitespace
		[[ -n "$line" ]] && _KEPT["$line"]=1
	done < "$_TUI_TMP"

	# Remove operators that were unchecked
	for op in "${!OP_BASKET[@]}"; do
		if [[ -z "${_KEPT[$op]:-}" ]]; then
			unset 'OP_BASKET[$op]'
			tui_log "Removed from selection: $op"
		fi
	done

	tui_log "Selection after edit: ${#OP_BASKET[@]} operators"
}

# =============================================================================
# Image Set Checklist (TUI wrapper for image_set_* core functions)
# =============================================================================
# Dumb consumer: calls core functions, renders dialog, passes choices back.

# OpenShift AI published an image-set document with no additional images.
# At most once per TUI session: selecting the operator and later opening
# Recommended Images must not repeat the same warning.
_tui_note_rhoai_no_images() {
	local _ver="$1"
	[[ "${_TUI_RHOAI_EMPTY_WARNED:-}" == "1" ]] && return 0
	_TUI_RHOAI_EMPTY_WARNED=1
	dlg --backtitle "$(ui_backtitle)" --title "OpenShift AI" \
		--msgbox "OpenShift AI ${_ver} does not list any additional images,\nso there is nothing to add." 0 0
}

_tui_image_set_checklist() {
	tui_log "Action: Recommended Images"

	# Resolve the dynamic AI list once, so an intentional empty list is not
	# shown as "~50 images" and is not offered as something to add.
	# A set already written to images.conf stays on the menu so it can be removed.
	local _ai_ver="" _ai_count="" _ai_resolved=false
	if _image_set_is_dynamic ai 2>/dev/null; then
		dlg --backtitle "$(ui_backtitle)" --infobox \
			"Checking OpenShift AI image list..." 0 0
		local _ai_res
		if _ai_res=$(image_set_dynamic_resolve ai 2>/dev/null); then
			_ai_resolved=true
			_ai_ver="${_ai_res%%$'\t'*}"
			_ai_count="${_ai_res##*$'\t'}"
		fi
	fi

	# Read available sets from core
	local _sets_raw _items=() _set_name _display _status _count _detail _state
	while IFS=$'\t' read -r _set_name _display _status _count _detail; do
		[[ -z "$_set_name" ]] && continue
		if [[ "$_set_name" == "ai" && "$_ai_resolved" == true && "$_ai_count" -eq 0 && "$_status" != "added" ]]; then
			continue
		fi
		if [[ "$_set_name" == "ai" && "$_ai_resolved" == true && "$_ai_count" -gt 0 && "$_status" != "added" ]]; then
			_count="$_ai_count"
		fi
		_state="off"
		[[ "$_status" == "added" ]] && _state="on"
		local _label="$_display"
		if [[ -n "$_detail" ]]; then
			_label+=" ($_detail)"
		fi
		_label+=" — $_count $( (( _count == 1 )) && echo image || echo images)"
		_items+=("$_set_name" "$_label" "$_state")
	done < <(image_set_list)

	# The AI operator is selected and this version publishes no extra images.
	if [[ "$_ai_resolved" == true && "$_ai_count" -eq 0 && "${OP_SET_ADDED[ai]:-}" == "1" ]]; then
		_tui_note_rhoai_no_images "$_ai_ver"
	fi

	if [[ ${#_items[@]} -eq 0 ]]; then
		[[ "$_ai_resolved" == true && "$_ai_count" -eq 0 ]] && return
		dlg --backtitle "$(ui_backtitle)" --msgbox "No image sets available." 0 0
		return
	fi

	local _list_h=$(( ${#_items[@]} / 3 + 2 ))
	[[ $_list_h -gt 12 ]] && _list_h=12

	dlg --backtitle "$(ui_backtitle)" --title "Recommended Image Sets" \
		--cancel-label "$TUI2_BTN_BACK" \
		--ok-label "Apply" \
		--separate-output \
		--checklist "Select image sets to include in the mirror payload.\nChecked sets will be added; unchecked sets will be removed.\n" \
		0 0 $_list_h \
		"${_items[@]}" \
		2>"$_TUI_TMP"
	local rc=$?
	[[ $rc -ne 0 ]] && return

	# Parse selected sets
	declare -A _selected=()
	while IFS= read -r _set_name; do
		_set_name="${_set_name#"${_set_name%%[![:space:]]*}"}"
		_set_name="${_set_name%"${_set_name##*[![:space:]]}"}"
		[[ -n "$_set_name" ]] && _selected["$_set_name"]=1
	done < "$_TUI_TMP"

	# Determine adds and removes
	local _to_add=() _to_remove=()
	while IFS=$'\t' read -r _set_name _display _status _count _detail; do
		[[ -z "$_set_name" ]] && continue
		if [[ -n "${_selected[$_set_name]:-}" ]]; then
			# Selected: add if not already present
			if [[ "$_status" != "added" ]]; then
				_to_add+=("$_set_name")
			fi
		else
			# Not selected: remove if currently present
			if [[ "$_status" == "added" ]]; then
				_to_remove+=("$_set_name")
			fi
		fi
	done < <(image_set_list)

	# Nothing to do?
	if [[ ${#_to_add[@]} -eq 0 && ${#_to_remove[@]} -eq 0 ]]; then
		return
	fi

	# Process removes
	local _rm_name
	for _rm_name in "${_to_remove[@]}"; do
		image_set_remove "$_rm_name"
		tui_log "Removed image set: $_rm_name"
	done

	# Process adds
	local _add_name _add_count _add_msg="" _failed=false
	for _add_name in "${_to_add[@]}"; do
		if _image_set_is_dynamic "$_add_name"; then
			# Dynamic set (AI): auto-detect version, confirm
			local _ver _ocp_short
			_ocp_short=$(_ver_minor "${ocp_version:-}")
			dlg --backtitle "$(ui_backtitle)" --infobox \
				"Detecting RHOAI version..." 0 0
			_ver=$(detect_rhoai_version 2>/dev/null) || _ver=""
			if [[ -z "$_ver" ]]; then
				dlg --backtitle "$(ui_backtitle)" --msgbox \
					"Could not detect RHOAI version.\n\nThe rhods-operator was not found in the\nOCP ${_ocp_short} operator catalog." 0 0
				tui_log "Failed to detect RHOAI version for image set: $_add_name ($(dist_display) $_ocp_short)"
				_failed=true
				continue
			fi
			# Fetch images for preview
			local _preview_images _preview_count
			dlg --backtitle "$(ui_backtitle)" --infobox \
				"Fetching RHOAI $_ver image list from GitHub..." 0 0
			_preview_images=$(fetch_rhoai_images "$_ver" 2>/dev/null)
			local _fetch_rc=$?
			if [[ $_fetch_rc -ne 0 ]]; then
				dlg --backtitle "$(ui_backtitle)" --msgbox \
					"Could not fetch RHOAI $_ver images from GitHub.\n\nCheck internet connectivity and try again." 0 0
				tui_log "Failed to fetch RHOAI $_ver images"
				_failed=true
				continue
			fi
			_preview_count=$(echo "$_preview_images" | grep -c . 2>/dev/null) || _preview_count=0
			if [[ $_preview_count -eq 0 ]]; then
				_tui_note_rhoai_no_images "$_ver"
				tui_log "RHOAI $_ver has no additional images"
				continue
			fi
			# Confirm with image list
			local _preview_msg="RHOAI $_ver — $_preview_count $( (( _preview_count == 1 )) && echo image || echo images):"
			local _img_line _shown=0
			while IFS= read -r _img_line; do
				[[ -n "$_img_line" ]] || continue
				_shown=$(( _shown + 1 ))
				[[ $_shown -le 20 ]] && _preview_msg+="\\n  ${_img_line}"
			done <<< "$_preview_images"
			[[ $_preview_count -gt 20 ]] && _preview_msg+="\\n  ... and $(( _preview_count - 20 )) more"
			_preview_msg+="\\n\\nAdd these images?"
			dlg --backtitle "$(ui_backtitle)" --title "Add RHOAI Images" \
				--yes-label "Add" --no-label "Skip" \
				--yesno "$_preview_msg" 0 0
			if [[ $? -ne 0 ]]; then
				tui_log "User skipped RHOAI image set"
				continue
			fi
			_add_count=$(image_set_add "$_add_name" "$_ver" 2>/dev/null) || _add_count=0
		else
			# Static set: preview images before adding
			local _preview_images _preview_count _display
			_preview_images=$(_image_set_static_images "$_add_name") || _preview_images=""
			_preview_count=$(echo "$_preview_images" | grep -c . 2>/dev/null) || _preview_count=0
			_display=$(_image_set_display_name "$_add_name")
			if [[ $_preview_count -gt 0 ]]; then
				local _preview_msg="${_display} — $_preview_count $( (( _preview_count == 1 )) && echo image || echo images):\\n"
				local _img_line
				while IFS= read -r _img_line; do
					[[ -n "$_img_line" ]] && _preview_msg+="\\n  ${_img_line}"
				done <<< "$_preview_images"
				_preview_msg+="\\n\\nAdd these images?"
				dlg --backtitle "$(ui_backtitle)" --title "Add Image Set" \
					--yes-label "Add" --no-label "Skip" \
					--yesno "$_preview_msg" 0 0
				if [[ $? -ne 0 ]]; then
					tui_log "User skipped image set: $_add_name"
					continue
				fi
			fi
			_add_count=$(image_set_add "$_add_name" 2>/dev/null) || _add_count=0
		fi
		if [[ $_add_count -gt 0 ]]; then
			_add_msg+="  $_add_name: $_add_count $( (( _add_count == 1 )) && echo image || echo images) added\n"
			tui_log "Added image set: $_add_name ($_add_count $( (( _add_count == 1 )) && echo image || echo images))"
		fi
	done

	# Summary
	local _summary=""
	[[ ${#_to_remove[@]} -gt 0 ]] && _summary+="Removed: ${_to_remove[*]}\n"
	[[ -n "$_add_msg" ]] && _summary+="Added:\n$_add_msg"
	if [[ -n "$_summary" ]]; then
		tui_kick_isconf_regen >>"$_TUI_LOG_FILE" 2>&1
	fi
}

# Post-operator companion image prompt.
# Called when user finishes operator selection. Shows a pre-checked checklist
# of companion image sets for any newly added operator sets.
_tui_offer_companion_images() {
	local _entry_op_sets="$1"

	# Find newly added operator sets (in OP_SET_ADDED but not in _entry_op_sets)
	local _new_sets=() _k
	for _k in "${!OP_SET_ADDED[@]}"; do
		if [[ ! " $_entry_op_sets " == *" $_k "* ]]; then
			_new_sets+=("$_k")
		fi
	done

	# Nothing new? Skip.
	[[ ${#_new_sets[@]} -eq 0 ]] && return

	# Ask core which companion image sets are needed
	local _needed
	_needed=$(image_set_companions_needed "${_new_sets[@]}" 2>/dev/null) || return
	[[ -z "$_needed" ]] && return

	# An empty OpenShift AI list is a normal result: say so once, and do not offer it.
	if echo "$_needed" | grep -qx 'ai'; then
		dlg --backtitle "$(ui_backtitle)" --infobox \
			"Checking OpenShift AI image list..." 0 0
		local _ai_res _ai_ver _ai_count
		if _ai_res=$(image_set_dynamic_resolve ai 2>/dev/null); then
			_ai_ver="${_ai_res%%$'\t'*}"
			_ai_count="${_ai_res##*$'\t'}"
			if [[ "$_ai_count" -eq 0 ]]; then
				_tui_note_rhoai_no_images "$_ai_ver"
				_needed=$(echo "$_needed" | grep -vx 'ai' || true)
				[[ -z "$_needed" ]] && return
			fi
		fi
	fi

	# Build checklist: all companions pre-checked
	local _items=() _set_name _display _status _count _detail
	while IFS= read -r _set_name; do
		[[ -z "$_set_name" ]] && continue
		local _found=false
		while IFS=$'\t' read -r _sn _display _status _count _detail; do
			if [[ "$_sn" == "$_set_name" ]]; then
				local _label="$_display"
				[[ -n "$_detail" ]] && _label+=" ($_detail)"
				_label+=" — $_count $( (( _count == 1 )) && echo image || echo images)"
				_items+=("$_set_name" "$_label" "on")
				_found=true
				break
			fi
		done < <(image_set_list)
		# If not in list (shouldn't happen), still offer it
		$_found || _items+=("$_set_name" "$_set_name" "on")
	done <<< "$_needed"

	[[ ${#_items[@]} -eq 0 ]] && return

	local _list_h=$(( ${#_items[@]} / 3 + 2 ))
	[[ $_list_h -gt 10 ]] && _list_h=10

	dlg --backtitle "$(ui_backtitle)" \
		--title "Recommended Additional Images" \
		--cancel-label "Skip" \
		--ok-label "Add" \
		--separate-output \
		--checklist "The selected operator sets have recommended companion images.\nThese are additional container images needed in disconnected environments.\n\nTo manage these later: Mirror Payload (P) → Additional Images (G) → Recommended Images (S)\n" \
		0 0 $_list_h \
		"${_items[@]}" \
		2>"$_TUI_TMP"
	local rc=$?
	[[ $rc -ne 0 ]] && { tui_log "User skipped companion image sets"; return; }

	# Process selections
	local _added_any=false
	while IFS= read -r _set_name; do
		_set_name="${_set_name#"${_set_name%%[![:space:]]*}"}"
		_set_name="${_set_name%"${_set_name##*[![:space:]]}"}"
		[[ -z "$_set_name" ]] && continue

		if _image_set_is_dynamic "$_set_name"; then
			local _ver _ocp_short
			_ocp_short=$(_ver_minor "${ocp_version:-}")
			dlg --backtitle "$(ui_backtitle)" --infobox \
				"Detecting RHOAI version..." 0 0
			_ver=$(detect_rhoai_version 2>/dev/null) || _ver=""
			if [[ -z "$_ver" ]]; then
				dlg --backtitle "$(ui_backtitle)" --msgbox \
					"Could not detect RHOAI version.\n\nThe rhods-operator was not found in the\nOCP ${_ocp_short} operator catalog.\n\nYou can add AI images later via:\nMirror Payload (P) → Additional Images (G) → Recommended Images (S)" 0 0
				tui_log "Failed to detect RHOAI version ($(dist_display) $_ocp_short)"
				continue
			fi
			dlg --backtitle "$(ui_backtitle)" --infobox \
				"Fetching RHOAI $_ver images..." 0 0
			image_set_add "$_set_name" "$_ver" >/dev/null 2>&1 && _added_any=true
			tui_log "Added companion image set: $_set_name (RHOAI $_ver)"
		else
			image_set_add "$_set_name" >/dev/null 2>&1 && _added_any=true
			tui_log "Added companion image set: $_set_name"
		fi
	done < "$_TUI_TMP"

	if $_added_any; then
		tui_kick_isconf_regen >>"$_TUI_LOG_FILE" 2>&1
	fi
}

# =============================================================================
# Additional Images (images.conf management — dumb consumer of core commands)
# =============================================================================

mirror_manage_images() {
	tui_log "Action: Additional Images"
	local _img_file="$ABA_ROOT/images.conf"
	local default_item="L"

	while :; do
		# Count current images and read exclusion state
		local _count=0
		if [[ -f "$_img_file" ]]; then
			_count=$(_read_images_conf "$_img_file" | wc -l)
		fi
		local _excl_addl="false"
		source <(normalize-aba-conf) 2>/dev/null
		_excl_addl="${excl_additional:-false}"

		local _incl_label
		if [[ "$_excl_addl" == "true" ]]; then
			_incl_label="Additional Images: \Z1excluded\Zn"
		else
			_incl_label="Additional Images: \Z2included\Zn"
		fi

		# Build menu dynamically: hide list/remove/delete/toggle/edit when empty
		local _menu_items=()
		if [[ $_count -gt 0 ]]; then
			_menu_items+=("L" "List images")
		fi
		_menu_items+=("A" "Add image")
		if [[ $_count -gt 0 ]]; then
			_menu_items+=("R" "Remove image")
			_menu_items+=("D" "Clear all images")
		fi
		_menu_items+=("S" "Recommended Images")
		if [[ $_count -gt 0 ]]; then
			_menu_items+=("X" "$_incl_label")
		fi
		_menu_items+=("E" "Edit images.conf")

		dlg --backtitle "$(ui_backtitle)" --title "Additional Images" \
			--cancel-label "$TUI2_BTN_BACK" \
			--ok-label "$TUI2_BTN_SELECT" \
			--help-button \
			--default-item "$default_item" \
			--menu "Extra container images included in the mirror payload.\nCurrently: $_count $( (( _count == 1 )) && echo image || echo images) in images.conf" 0 0 0 \
			"${_menu_items[@]}" \
			2>"$_TUI_TMP"
		local rc=$?

		case "$rc" in
			2)
				show_help "Additional Images" \
"Manage extra container images to include in your ImageSet configuration.

These images are added to the 'additionalImages' section of the ImageSet config
and will be mirrored alongside OpenShift platform and operator images.

• List: show all configured additional images
• Add: add a container image reference (e.g. registry.redhat.io/ubi9/ubi:latest)
• Remove: remove a previously added image
• Delete all: clear all additional images from images.conf

• Recommended Images: add or remove curated image sets (AI, Virt, OCP)
  that complement selected operator sets

• Additional Images: toggle whether additional images are included in the
  ImageSet configuration. When excluded, images.conf is kept intact but
  the images are not mirrored. Toggle back on to re-include them.

• Edit: open images.conf directly in the editor

Images are stored in images.conf (next to aba.conf).
Use 'aba image add/remove/list' on the CLI for the same functionality."
				continue
				;;
			1|255) return 0 ;;
			0) ;;
		esac

		local choice
		choice=$(<"$_TUI_TMP")
		[[ -n "$choice" ]] && default_item="$choice"

		case "$choice" in
			L)
				local _list_msg="No additional images configured."
				if [[ $_count -gt 0 ]]; then
					_list_msg="Additional images:\n"
					while IFS= read -r _line; do
						[[ -n "$_line" ]] && _list_msg+="\n  ${_line}"
					done < <(_read_images_conf "$_img_file")
				fi
				dlg --backtitle "$(ui_backtitle)" --title "Additional Images" \
					--exit-label "OK" --msgbox "$_list_msg" 0 0
				;;
			A)
				dlg --backtitle "$(ui_backtitle)" --title "Add Image" \
					--inputbox "Enter container image reference:\n\n(e.g. registry.redhat.io/ubi9/ubi:latest)" \
					0 0 "" 2>"$_TUI_TMP"
				if [[ $? -eq 0 ]]; then
					local _new_img
					_new_img=$(<"$_TUI_TMP")
					_new_img=$(echo "$_new_img" | tr -d ' ')
					if [[ -n "$_new_img" ]]; then
						local _add_out _add_rc=0
						_add_out=$(cd "$ABA_ROOT" && aba image add "$_new_img" 2>&1) || _add_rc=$?
						if [[ $_add_rc -eq 0 ]]; then
							dlg --backtitle "$(ui_backtitle)" --msgbox "Added:\n$_new_img" 0 0
							tui_kick_isconf_regen
							tui_log "Added image: $_new_img"
						else
							dlg --backtitle "$(ui_backtitle)" --msgbox "${_add_out:-Failed to add image.}" 0 0
							tui_log "Add image failed: $_new_img"
						fi
					fi
				fi
				;;
			R)
				if [[ $_count -eq 0 ]]; then
					dlg --backtitle "$(ui_backtitle)" --msgbox "No images to remove." 0 0
					continue
				fi
				# Build checklist from current images
				local _rm_items=()
				while IFS= read -r _line; do
					[[ -n "$_line" ]] && _rm_items+=("$_line" "" "off")
				done < <(_read_images_conf "$_img_file")
				local _rm_h=$(( ${#_rm_items[@]} / 3 ))
				[[ $_rm_h -gt 18 ]] && _rm_h=18
				dlg --backtitle "$(ui_backtitle)" --title "Remove Images" \
					--cancel-label "$TUI2_BTN_BACK" \
					--ok-label "Remove" \
					--separate-output \
					--checklist "Select images to remove:" 0 0 $_rm_h \
					"${_rm_items[@]}" \
					2>"$_TUI_TMP"
				if [[ $? -eq 0 ]]; then
					local _rm_names=() _rm_fail=""
					while IFS= read -r _line; do
						_line="${_line##[[:space:]]}"
						_line="${_line%%[[:space:]]}"
						[[ -z "$_line" ]] && continue
						if (cd "$ABA_ROOT" && aba image remove "$_line" >>"$_TUI_LOG_FILE" 2>&1); then
							_rm_names+=("$_line")
						else
							_rm_fail+="\n  ${_line}"
						fi
					done < "$_TUI_TMP"
					local _rm_msg=""
					if [[ ${#_rm_names[@]} -gt 0 ]]; then
						_rm_msg="Removed:\n"
						local _n
						for _n in "${_rm_names[@]}"; do
							_rm_msg+="\n  ${_n}"
						done
					fi
					[[ -n "$_rm_fail" ]] && _rm_msg+="${_rm_msg:+\n\n}Could not remove:${_rm_fail}"
					[[ -n "$_rm_msg" ]] && dlg --backtitle "$(ui_backtitle)" --msgbox "$_rm_msg" 0 0
					tui_kick_isconf_regen
					tui_log "Removed images from images.conf"
				fi
				;;
			D)
				if [[ $_count -eq 0 ]]; then
					dlg --backtitle "$(ui_backtitle)" --msgbox "No images to delete." 0 0
					continue
				fi
				dlg --backtitle "$(ui_backtitle)" --title "Clear All Images" \
					--defaultno \
					--yes-label "Clear All" \
					--no-label "Cancel" \
					--yesno "Remove all $_count $( (( _count == 1 )) && echo image || echo images) from images.conf?\n\nThis cannot be undone." 0 0
				if [[ $? -eq 0 ]]; then
					> "$_img_file"
					tui_kick_isconf_regen
					tui_log "Deleted all images from images.conf"
				fi
				;;
			S)
				_tui_image_set_checklist
				;;
			X)
				if [[ "$_excl_addl" == "true" ]]; then
					replace-value-conf -n excl_additional -v "false" -f "$ABA_ROOT/aba.conf" >>"$_TUI_LOG_FILE" 2>&1
					tui_log "Settings: excl_additional=false (additional images included)"
				else
					replace-value-conf -n excl_additional -v "true" -f "$ABA_ROOT/aba.conf" >>"$_TUI_LOG_FILE" 2>&1
					tui_log "Settings: excl_additional=true (additional images excluded)"
				fi
				tui_kick_isconf_regen >>"$_TUI_LOG_FILE" 2>&1
				;;
			E)
				[[ ! -f "$_img_file" ]] && touch "$_img_file"
				dlg --backtitle "$(ui_backtitle)" --title "Edit images.conf" \
					--ok-label "$TUI2_BTN_SAVE" --cancel-label "$TUI2_BTN_CANCEL" \
					--editbox "$_img_file" 0 0 2>"$_TUI_TMP"
				if [[ $? -eq 0 ]]; then
					if ! diff -q "$_TUI_TMP" "$_img_file" >/dev/null 2>&1; then
						# Validate: each non-blank, non-comment line must be a valid image ref
						local _bad_lines=""
						while IFS= read -r _line; do
							_line="${_line#"${_line%%[![:space:]]*}"}"
							_line="${_line%"${_line##*[![:space:]]}"}"
							[[ -z "$_line" || "$_line" == \#* ]] && continue
							if ! echo "$_line" | grep -qE '^[a-zA-Z0-9][-a-zA-Z0-9.]*(/[-a-zA-Z0-9._]+)+(:[a-zA-Z0-9][-a-zA-Z0-9._]*|@sha256:[0-9a-fA-F]+)?$'; then
								_bad_lines+="  $_line\n"
							fi
						done < "$_TUI_TMP"
						if [[ -n "$_bad_lines" ]]; then
							dlg --backtitle "$(ui_backtitle)" --msgbox \
								"Invalid image reference(s) — not saved:\n\n${_bad_lines}\nExpected format: registry/repo/image:tag" 0 0
						else
							cp "$_TUI_TMP" "$_img_file"
							tui_kick_isconf_regen
							tui_log "images.conf saved by user"
							dlg --backtitle "$(ui_backtitle)" --msgbox "images.conf saved. Config will be regenerated." 0 0
						fi
					fi
				fi
				;;
		esac
	done
}

# =============================================================================
# Ensure offline prerequisites (CLI tools + registry installers)
# Used by the DISCO-switch path — downloads everything needed before
# the host goes "offline".  NOT used by bundle (aba bundle handles its own).
# =============================================================================

_ensure_offline_prereqs() {
	tui_log "Ensuring offline prerequisites are downloaded..."

	source <(normalize-aba-conf) 2>/dev/null

	local need_download=false
	run_once -p -i "cli:download:openshift-install:${ocp_version}" 2>/dev/null || need_download=true
	registry_downloads_ready || need_download=true

	if [[ "$need_download" == "false" ]]; then
		tui_log "Offline prerequisites already ready (peek passed)."
		return 0
	fi

	dlg --backtitle "$(ui_backtitle)" --title "Preparing" \
		--infobox "Downloading offline files (CLI tools + registry installers)...\n\nPlease wait." 0 0

	if ! bash -lc "'$ABA_ROOT/scripts/cli-download-all.sh' --wait" {ABA_TUI_FLOCK_FD}>&- >>"$_TUI_LOG_FILE" 2>&1; then
		dlg --backtitle "$(ui_backtitle)" --title "Download Failed" \
			--msgbox "Failed to download CLI tools.\n\nCheck internet connectivity and try again." 0 0
		return 1
	fi

	if ! wait_all_registry_downloads >>"$_TUI_LOG_FILE" 2>&1; then
		dlg --backtitle "$(ui_backtitle)" --title "Download Failed" \
			--msgbox "Failed to download registry installers.\n\nCheck internet connectivity and try again." 0 0
		return 1
	fi

	tui_log "Offline prerequisites ready."
	return 0
}

# =============================================================================
# Create Bundle
# =============================================================================

mirror_create_bundle() {
	tui_log "Action: Create Install Bundle"

	# Ensure ISC generation is running early (ready by View Config)
	tui_ensure_isconf

	# OCP line from local yaml (Save/Sync/bundle), not from a leftover transfer tar.
	source <(normalize-aba-conf) 2>/dev/null
	local transfer_pending="" transfer_ocp_version="" transfer_ocp_channel=""
	local transfer_upgrade_to=""
	eval "$(_tui_transfer_info_shell --local)"  # --local: yaml on disk, not aba-transfer.tar
	local _ver="${transfer_ocp_version:-${ocp_version:-unknown}}"
	local _chan="${transfer_ocp_channel:-${ocp_channel:-stable}}"
	if [[ -n "${transfer_upgrade_to:-}" && "$transfer_upgrade_to" != "$_ver" ]]; then
		_ver="${_ver} → ${transfer_upgrade_to}"
	fi
	# Operator count and transfer warnings from aba core (mirror-status.sh)
	# --skip-release-check: bundle dialog doesn't need the live registry probe.
	local transfer_excl_release="" operator_count="" operators="" isc_user_managed=""
	eval "$(_tui_mirror_status_shell --skip-release-check)"

	local _op_count _op_preview=""
	if [[ "$isc_user_managed" == "true" ]]; then
		_op_count=-1
	elif [[ -n "$operator_count" ]]; then
		_op_count=$operator_count
		_op_preview=""
	if [[ $_op_count -gt 0 ]]; then
			local _first5
			_first5=$(echo "$operators" | cut -d, -f1-5 | sed 's/,/, /g')
			_op_preview="$_first5"
			[[ $_op_count -gt 5 ]] && _op_preview="$_first5, ... (+$(( _op_count - 5 )) more)"
		fi
	else
		_op_count=${#OP_BASKET[@]}
	fi

	local _summary="$(dist_display): $_ver ($_chan)\n"
	if [[ $_op_count -eq -1 ]]; then
		_summary+="Operators: (user-edited config)\n"
	elif [[ $_op_count -gt 0 ]]; then
		_summary+="Operators ($_op_count): $_op_preview\n"
	else
		_summary+="Operators: none\n"
	fi
	if [[ "$transfer_excl_release" == "true" ]]; then
		_summary+="\\Z1Release images: EXCLUDED\\Zn\n"
		dlg --backtitle "$(ui_backtitle)" --title "Warning: No Release Images" \
			--yes-label "Continue" --no-label "$TUI2_BTN_BACK" \
			--yesno "Release images are EXCLUDED (excl_platform=true).\n\nThis bundle cannot be used to install a new cluster —\nit only contains operator images.\n\nTo include release images:\n  Mirror Payload (P) → Release Images toggle\n\nContinue WITHOUT release images?" 0 0
		[[ $? -ne 0 ]] && return 1
	fi

	_summary+="\nEnter output path (version suffix added automatically):\n"
	_summary+="\nTip: For best results, use a USB drive or a separate"
	_summary+="\nfilesystem with plenty of free space."

	local default_bundle
	default_bundle=$(cat "$HOME/.aba/.bundle-path" 2>/dev/null) || default_bundle="/tmp/ocp-bundle"

	while :; do
		dlg --backtitle "$(ui_backtitle)" --title "$TUI2_TITLE_CONNO_BUNDLE" \
			--cancel-label "$TUI2_BTN_BACK" \
			--ok-label "$TUI2_BTN_NEXT" \
			--help-button --help-label "View Config" \
			--inputbox "$_summary" 0 0 "$default_bundle" \
			2>"$_TUI_TMP"
		local rc=$?
		if [[ $rc -eq 2 ]]; then
			# Help button = View ISC
			local _isc="$ABA_ROOT/mirror/data/imageset-config.yaml"
			tui_wait_isconf
			if [[ -f "$_isc" ]]; then
				dlg --backtitle "$(ui_backtitle)" --title "ImageSet Configuration" \
					--exit-label "OK" --textbox "$_isc" 0 0
			else
				dlg --backtitle "$(ui_backtitle)" --msgbox "ImageSet config could not be generated.\n\nCheck the TUI log for details." 0 0
			fi
			continue
		fi
		[[ $rc -ne 0 ]] && return 1
		break
	done

	local bundle_path
	bundle_path=$(<"$_TUI_TMP")
	_tui_reject_squote "$bundle_path" || return 1
	bundle_path="${bundle_path/#\~/$HOME}"         # ~/foo → /home/user/foo
	[[ -z "$bundle_path" ]] && bundle_path="$default_bundle"
	bundle_path="${bundle_path%.tar}"              # strip .tar suffix if present

	mkdir -p "$HOME/.aba" 2>/dev/null
	echo "$bundle_path" > "$HOME/.aba/.bundle-path"

	# Check same-device for --light option
	local output_dir
	output_dir=$(dirname "$bundle_path")
	mkdir -p "$output_dir" 2>/dev/null

	local output_dev mirror_dev light_flag=""
	output_dev=$(stat -c %d "$output_dir" 2>/dev/null)
	mirror_dev=$(stat -c %d "$ABA_ROOT/mirror/data" 2>/dev/null)

	if [[ -n "$output_dev" && -n "$mirror_dev" && "$output_dev" == "$mirror_dev" ]]; then
		local _mount_point
		_mount_point=$(df --output=target "$output_dir" 2>/dev/null | tail -1)

		dlg --backtitle "$(ui_backtitle)" --title "$TUI2_TITLE_CONNO_BUNDLE" \
			--cancel-label "$TUI2_BTN_BACK" \
			--no-tags \
			--menu "Bundle output and mirror data are on the same disk.\nA full bundle duplicates image archives, requiring\nroughly double the space.\n\n  Light  — excludes image archives (transfer separately)\n  Full   — everything in one file (needs more disk space)\n\nChoose bundle type:" 0 0 0 \
			"light" "Light" \
			"full"  "Full" \
			2>"$_TUI_TMP"
		local _bundle_rc=$?
		if [[ $_bundle_rc -ne 0 ]]; then
			return 1
		fi
		local _bundle_type
		_bundle_type=$(<"$_TUI_TMP")
		if [[ "$_bundle_type" == "light" ]]; then
			light_flag="--light"
		else
			# Full bundle on same device — warn only if free space is low
			local _free_gb=999
			_free_gb=$(df --output=avail -BG "$output_dir" 2>/dev/null | tail -1 | tr -d ' G')
			if [[ "${_free_gb:-999}" -lt 50 ]]; then
				dlg --backtitle "$(ui_backtitle)" --title "Low Disk Space Warning" \
				--yes-label "$TUI2_BTN_CONTINUE" \
				--no-label "$TUI2_BTN_CANCEL" \
					--yesno "\n\
Only ${_free_gb}G free on this filesystem.\n\n\
A full bundle duplicates the image archives\ninto: $bundle_path\n\n\
You may run out of disk space.\n\n\
Continue with full bundle?" 0 0
			[[ $? -ne 0 ]] && return 1
			fi
		fi
	fi

	# If images already exist, offer reuse vs clean rebuild
	local force_flag=""
	if ls "$ABA_ROOT"/mirror/data/mirror_*.tar >/dev/null 2>&1; then
		local _bundle_data_choice=""
		dlg --backtitle "$(ui_backtitle)" --title "$TUI2_TITLE_CONNO_BUNDLE" \
			--cancel-label "$TUI2_BTN_BACK" \
			--no-tags \
			--menu "Previous image data found.\n\n  Start Fresh    — delete existing data and re-download everything\n  Incremental  — only download what changed since last time\n\nChoose how to proceed:" 0 0 0 \
			"fresh"       "Start Fresh (recommended)" \
			"incremental" "Incremental (faster)" \
			2>"$_TUI_TMP"
		local choice_rc=$?
		[[ $choice_rc -ne 0 ]] && return 1
		_bundle_data_choice=$(<"$_TUI_TMP")
		case $_bundle_data_choice in
			fresh) force_flag="--force"
			       tui_log "Bundle: starting fresh (--force)" ;;
			incremental) tui_log "Bundle: incremental update (reusing existing data)" ;;
			*) return 1 ;;
		esac
	fi

	local cmd="aba bundle --out \"$bundle_path\""
	[[ -n "$light_flag" ]] && cmd="$cmd $light_flag"
	[[ -n "$force_flag" ]] && cmd="$cmd $force_flag"

	_exec_with_progress "$cmd --yes" "Create Install Bundle"
	local rc=$?
	[[ $rc -eq 2 ]] && confirm_and_execute "$cmd" "Create Install Bundle" && rc=$?
	return $rc
}
