#!/usr/bin/env bash
# =============================================================================
# E2E Test Framework v2 -- One-shot Subcommands
# =============================================================================
# Each public function implements a subcommand (stop, start, status, verify,
# list, destroy, reschedule).  Called from the main run.sh dispatcher.
#
# Dependencies: remote.sh, cli.sh, deploy.sh, constants.sh
# =============================================================================

# Read a PID file, kill the process if alive, remove the PID file and extra files.
# Usage: _stop_pid_file <pid_file> <label> [extra_files_to_rm...]
_stop_pid_file() {
	local _pidfile="$1" _label="$2"; shift 2
	[ -f "$_pidfile" ] || return 0
	local _pid
	_pid=$(cat "$_pidfile") || return 0
	if [ -n "$_pid" ] && kill -0 "$_pid"; then
		kill "$_pid" && echo "$_label (pid $_pid) stopped."
	fi
	rm -f "$_pidfile" "$@"
}

# --- kill --------------------------------------------------------------------
# Unconditionally kill daemon + dispatcher + clean all locks.

cmd_kill() {
	_stop_pid_file "$E2E_DISPATCHER_PID" "Dispatcher" "$E2E_DISPATCH_STATE"
	if [ -f "$E2E_DAEMON_PID" ]; then
		local _dmpid
		_dmpid=$(cat "$E2E_DAEMON_PID")
		if [ -n "$_dmpid" ] && kill -0 "$_dmpid"; then
			kill -- -"$_dmpid" || kill "$_dmpid"
			echo "Daemon (pid $_dmpid) killed."
		fi
		rm -f "$E2E_DAEMON_PID" "$E2E_DAEMON_META" "$E2E_ACTIVE_POOLS"
	fi
	pkill -f 'run\.sh.*(run|daemon)' || true
	rm -f ${E2E_POOL_LOCK_PREFIX}-*.lock "$E2E_GLOBAL_LOCK" "$E2E_ACTIVE_POOLS"
	echo "All locks cleaned."
}

# --- Pool service set --------------------------------------------------------
# The daemon writes this at start. stop drops pools; start puts them back.
# The dispatcher re-reads the file on every search, including after it is
# relaunched with the original -p list.

_e2e_normalize_pools() {
	local raw="$1"
	printf '%s\n' $raw | sed '/^$/d' | sort -n | uniq | paste -sd' ' -
}

_e2e_read_active_pools() {
	[ -f "$E2E_ACTIVE_POOLS" ] || return 1
	local raw
	raw=$(tr '\n' ' ' < "$E2E_ACTIVE_POOLS")
	_e2e_normalize_pools "$raw"
}

_e2e_write_active_pools() {
	local list="$1"
	: > "$E2E_ACTIVE_POOLS"
	local p
	for p in $list; do
		printf '%s\n' "$p" >> "$E2E_ACTIVE_POOLS"
	done
}

# Active file when it exists, otherwise the daemon meta line.
_e2e_managed_pool_list() {
	local cur=""
	if [ -f "$E2E_ACTIVE_POOLS" ]; then
		cur=$(_e2e_read_active_pools) || cur=""
		printf '%s\n' "$cur"
		return 0
	fi
	if [ -f "${E2E_DAEMON_META:-}" ]; then
		cur=$(grep '^pools=' "$E2E_DAEMON_META" | cut -d= -f2-)
		cur=$(_e2e_normalize_pools "$cur")
		[ -n "$cur" ] || return 1
		printf '%s\n' "$cur"
		return 0
	fi
	return 1
}

_e2e_set_meta_pools() {
	local list="$1"
	[ -f "${E2E_DAEMON_META:-}" ] || return 0
	local tmp
	tmp=$(mktemp)
	awk -v pools="$list" '
		BEGIN { done = 0 }
		/^pools=/ { print "pools=" pools; done = 1; next }
		{ print }
		END { if (!done) print "pools=" pools }
	' "$E2E_DAEMON_META" > "$tmp"
	mv "$tmp" "$E2E_DAEMON_META"
}

# Missing file means every pool in the dispatcher's own list is eligible.
_e2e_pool_in_service() {
	local p="$1" cur x
	if ! cur=$(_e2e_read_active_pools); then
		return 0
	fi
	for x in $cur; do
		[ "$x" = "$p" ] && return 0
	done
	return 1
}

# Drop $1 from the managed set. Prints what remains. Fails if nothing is managing pools.
_e2e_retire_pools() {
	local drop="$1"
	local cur="" p d skip keep=""
	cur=$(_e2e_managed_pool_list) || return 1
	for p in $cur; do
		skip=""
		for d in $drop; do
			[ "$d" = "$p" ] && skip=1 && break
		done
		[ -n "$skip" ] && continue
		keep="$keep $p"
	done
	keep=$(_e2e_normalize_pools "$keep")
	_e2e_write_active_pools "$keep"
	_e2e_set_meta_pools "$keep"
	printf '%s\n' "$keep"
}

# Add $1 back into the managed set. Prints the new set.
_e2e_return_pools() {
	local add="$1"
	local cur="" keep="" p c seen
	cur=$(_e2e_managed_pool_list) || return 1
	keep="$cur"
	for p in $add; do
		seen=""
		for c in $keep; do
			[ "$c" = "$p" ] && seen=1 && break
		done
		[ -n "$seen" ] && continue
		keep="$keep $p"
	done
	keep=$(_e2e_normalize_pools "$keep")
	_e2e_write_active_pools "$keep"
	_e2e_set_meta_pools "$keep"
	printf '%s\n' "$keep"
}

_e2e_vm_power_state() {
	local vm="$1" state=""
	state=$(govc vm.info "$vm" 2>/dev/null | awk -F': ' '/Power state/{print $2; exit}') || state=""
	state="${state//$'\r'/}"
	state="${state// /}"
	printf '%s\n' "$state"
}

# Guest halt, then wait until vSphere reports poweredOff. A hard power-off
# skips the guest shutdown and is only the fallback when halt does not finish.
_e2e_guest_shutdown() {
	local vm="$1"
	local target="$2"
	local polls="${_E2E_HALT_POLLS:-30}"
	local _tries=0 _state=""

	echo "    ${vm}: sudo halt -p"
	_essh "$target" "sudo halt -p" || true
	while [ "$_tries" -lt "$polls" ]; do
		_state=$(_e2e_vm_power_state "$vm")
		[ "$_state" = "poweredOff" ] && break
		sleep "${_E2E_HALT_POLL_SECS:-2}"
		_tries=$(( _tries + 1 ))
	done
	if [ "$_state" = "poweredOff" ]; then
		echo "    ${vm}: halted"
		return 0
	fi
	echo "    ${vm}: halt did not finish, powering off" >&2
	if govc vm.power -off "$vm"; then
		echo "    ${vm}: powered off"
	else
		echo "    ${vm}: power off failed" >&2
	fi
}

# action is "on" or "off". Each pool uses its own VMWARE_CONF when pools.conf sets one.
# "off" halts the guest. "on" is a vSphere power-on.
_e2e_power_pool_vms() {
	local action="$1"
	local pool_list="$2"
	local pools_file="${_RUN_DIR:-}/pools.conf"
	local _verb
	if [ "$action" = "on" ]; then
		_verb="Powering on"
	else
		action="off"
		_verb="Shutting down"
	fi

	_ensure_govc
	echo ""
	echo "  ${_verb} pool VMs (pool(s) ${pool_list}) ..."
	local p
	for p in $pool_list; do
		local _vmconf=""
		if [ -f "$pools_file" ]; then
			_vmconf=$(_pool_vmware_conf "$pools_file" "$p") || _vmconf=""
		fi
		_vmconf="${_vmconf/#\~/$HOME}"
		if [ -n "$_vmconf" ] && [ -f "$_vmconf" ]; then
			set -a
			source "$_vmconf"
			set +a
		elif [ -f "$HOME/.vmware.conf" ]; then
			set -a
			source "$HOME/.vmware.conf"
			set +a
		fi
		local prefix
		for prefix in con dis; do
			local vm="${prefix}${p}"
			local _info _state
			_info=$(govc vm.info "$vm" 2>/dev/null) || _info=""
			if [ -z "$_info" ]; then
				echo "    ${vm}: not found (skipped)"
				continue
			fi
			_state=$(printf '%s\n' "$_info" | awk -F': ' '/Power state/{print $2; exit}')
			_state="${_state//$'\r'/}"
			_state="${_state// /}"
			if [ "$action" = "on" ]; then
				if [ "$_state" = "poweredOn" ]; then
					echo "    ${vm}: already on"
				elif govc vm.power -on "$vm"; then
					echo "    ${vm}: powered on"
				else
					echo "    ${vm}: power on failed" >&2
				fi
			elif [ "$_state" = "poweredOff" ]; then
				echo "    ${vm}: already off"
			else
				local _target=""
				if [ "$prefix" = "con" ]; then
					_target=$(_con_target "$p")
				else
					_target=$(_dis_target "$p")
				fi
				_e2e_guest_shutdown "$vm" "$_target"
			fi
		done
	done
	echo ""
}

# --- stop --------------------------------------------------------------------
# Stop runners on the named pools. A partial stop also halts those VMs
# and leaves the daemon assigning new suites only to the pools that remain.
# stop of every configured pool still stops the daemon and leaves the VMs on.

cmd_stop() {
	local pool_list="$1"
	local all_pools="${2:-$pool_list}"
	local do_clean="${CLI_CLEAN:-}"

	local _sorted_req _sorted_all _full_stop="" _remaining=""
	_sorted_req=$(_e2e_normalize_pools "$pool_list")
	_sorted_all=$(_e2e_normalize_pools "$all_pools")
	if [ "$_sorted_req" = "$_sorted_all" ]; then
		_full_stop=1
	fi

	# Shrink the set before killing runners, so the dispatcher cannot
	# hand a new suite to a pool that is about to go away.
	if [ -z "$_full_stop" ] && _e2e_pid_alive "$E2E_DAEMON_PID"; then
		if _remaining=$(_e2e_retire_pools "$pool_list"); then
			if [ -z "$_remaining" ]; then
				_full_stop=1
			fi
		fi
	fi

	if [ -n "$_full_stop" ]; then
		_stop_pid_file "$E2E_DISPATCHER_PID" "Dispatcher" "$E2E_DISPATCH_STATE"
		_stop_pid_file "$E2E_DAEMON_PID" "Daemon" "$E2E_DAEMON_META"
		rm -f "$E2E_ACTIVE_POOLS"
		# The keep-alive cron starts a dead daemon. A full stop stays
		# stopped until ./run.sh run removes this file.
		mkdir -p "$HOME/tmp"
		: > "$HOME/tmp/e2e-keep-alive.hold"
	fi

	# Kill orphaned setup-infra.sh processes on bastion
	local _orphan_pids
	_orphan_pids=$(pgrep -f "setup-infra.sh") || true
	if [ -n "$_orphan_pids" ]; then
		echo "Killing orphaned setup-infra.sh processes: $_orphan_pids"
		kill $_orphan_pids || true
	fi

	local _rc_glob="${E2E_RC_PREFIX}-*.rc ${E2E_RC_PREFIX}-*.lock /tmp/e2e-runner.rc /tmp/e2e-runner.lock /tmp/e2e-paused-*"

	echo "Stopping runners on pool(s) ${pool_list} ..."
	local p
	for p in $pool_list; do
		local target
		target=$(_con_target "$p")
		printf "  con${p}: "
		if _essh "$target" "
			_suite_user=\$(cat /tmp/e2e-suite-user) || _suite_user=\"\"
			_sudo=\"\"; [ \"\$_suite_user\" = root ] && _sudo=sudo
			\$_sudo tmux kill-session -t '$E2E_TMUX_SESSION'
			sudo rm -f $_rc_glob
			echo stopped
		"; then
			:
		else
			echo "unreachable"
		fi
	done
	echo "Done."

	# Clean per-pool lock files so a new run.sh can acquire them
	for p in $pool_list; do
		rm -f "${E2E_POOL_LOCK_PREFIX}-${p}.lock"
	done

	# --clean: process .cleanup and .mirror-cleanup files while the VMs are still up
	if [ -n "$do_clean" ]; then
		_process_cleanup_on_pools "$pool_list"
	fi

	# stop -p all leaves the VMs running. Any smaller set is shut down.
	if [ "$_sorted_req" != "$_sorted_all" ]; then
		_e2e_power_pool_vms off "$pool_list"
		echo "  Pool(s) ${_sorted_req} stopped. Their VMs are shut down."
		if _e2e_pid_alive "$E2E_DAEMON_PID"; then
			_remaining=$(_e2e_read_active_pools) || _remaining=""
			echo "  New suites will use pool(s): ${_remaining}"
			echo "  Bring a pool back with: ./run.sh start -p N"
		fi
	fi
}

# --- start -------------------------------------------------------------------
# Power on conN + disN and, when a daemon is managing pools, let it use them again.

cmd_start() {
	local pool_list="$1"
	local _back=""

	_e2e_power_pool_vms on "$pool_list"
	if _e2e_pid_alive "$E2E_DAEMON_PID" || [ -f "$E2E_ACTIVE_POOLS" ]; then
		if _back=$(_e2e_return_pools "$pool_list"); then
			echo "  Pool(s) ${pool_list} are in service: ${_back}"
			if _e2e_pid_alive "$E2E_DAEMON_PID"; then
				echo "  The running dispatcher will send them the next queued suite."
			else
				echo "  No dispatcher is running. Start one with: ./run.sh run --all -p ${_back// /,}"
			fi
		fi
	fi
	echo "  Done."
}

# --- status ------------------------------------------------------------------
# Show what's running on each pool.

# True if pidfile exists and its PID is alive.
_e2e_pid_alive() {
	local _f="${1:-}" _p
	[ -n "$_f" ] && [ -f "$_f" ] || return 1
	_p=$(cat "$_f" 2>/dev/null) || return 1
	[ -n "$_p" ] || return 1
	kill -0 "$_p" 2>/dev/null
}

# Daemon/dispatcher phase for status + inject UX.
# Prints: infra | dispatcher | daemon-only | none
_e2e_run_phase() {
	if pgrep -f 'setup-infra\.sh' >/dev/null 2>&1; then
		echo infra
		return
	fi
	if _e2e_pid_alive "$E2E_DISPATCHER_PID"; then
		echo dispatcher
		return
	fi
	if _e2e_pid_alive "$E2E_DAEMON_PID"; then
		echo daemon-only
		return
	fi
	echo none
}

# Last useful infra/daemon log line (best-effort).
_e2e_daemon_log_tail() {
	local _log="${1:-}"
	[ -n "$_log" ] && [ -f "$_log" ] || return 0
	# Prefer human INFRA/FATAL lines over set -x noise
	grep -E 'INFRA:|FATAL:|FAILED:|DISPATCH:|Waiting for SSH|No route to host|ERROR:' "$_log" 2>/dev/null \
		| sed 's/\x1b\[[0-9;]*m//g' | tail -1
}

# Post-queue messaging for inject/reschedule. Args: count [daemon_log]
_e2e_print_queue_dispatch_hint() {
	local _n="$1"
	local _log="${2:-}"
	local _phase _tail
	_phase=$(_e2e_run_phase)

	case "$_phase" in
		dispatcher)
			echo "  ${_n} suite(s) injected. Dispatcher will pick them up shortly."
			;;
		infra)
			echo "  ${_n} suite(s) queued in $E2E_INJECT_QUEUE"
			echo "  WARNING: Daemon is still in INFRA (setup-infra). Dispatcher is NOT running yet."
			echo "           Suites will not start until infrastructure finishes."
			_tail=$(_e2e_daemon_log_tail "$_log")
			[ -n "${_tail:-}" ] && echo "           Last: $_tail"
			;;
		*)
			echo "  ${_n} suite(s) queued in $E2E_INJECT_QUEUE"
			echo "  WARNING: Dispatcher is NOT running — queued suites will sit idle."
			echo "           Check: ./run.sh status   and   tail -F ${_log:-logs/daemon.log}"
			;;
	esac
}

cmd_status() {
	local pool_list="$1"
	local run_dir="${2:-}"
	local _daemon_log=""
	[ -n "$run_dir" ] && _daemon_log="${run_dir}/logs/daemon.log"

	printf "  %-6s  %-10s  %-40s  %-8s  %s\n" "POOL" "STATE" "SUITE" "SINCE" "LAST OUTPUT"
	printf "  %-6s  %-10s  %-40s  %-8s  %s\n" "------" "----------" "----------------------------------------" "--------" "--------------------"

	local p
	for p in $pool_list; do
		local target
		target=$(_con_target "$p")
		local _info=""
		# Quiet probes: missing /tmp/e2e-* and tmux on idle pools must not spam stderr
		_info=$(_essh "$target" "
			_suite_user=\$(cat /tmp/e2e-suite-user 2>/dev/null) || _suite_user=\"\"
			_sudo=\"\"; [ \"\$_suite_user\" = root ] && _sudo=sudo
			_uhome=~; [ \"\$_suite_user\" = root ] && _uhome=/root
			_slog=\"\${_uhome}/.e2e-harness/logs/summary.log\"
			\$_sudo test -f \"\$_slog\" 2>/dev/null || _slog=\$(\$_sudo ls -t \${_uhome}/.e2e-harness/logs/*-summary.log 2>/dev/null | head -1)
			suite=\$(cat /tmp/e2e-last-suites 2>/dev/null) || suite=\"\"
			_ts() { stat -c %Y \"\$1\" 2>/dev/null | xargs -I{} date -d @{} +%H:%M; }
			if \$_sudo tmux has-session -t '$E2E_TMUX_SESSION' 2>/dev/null; then
				suite=\${suite:-unknown}
				rc_file=\"${E2E_RC_PREFIX}-\${suite}.rc\"
				last=\$(\$_sudo tail -1 \"\$_slog\" 2>/dev/null | sed 's/\x1b\[[0-9;]*m//g')
				if [ -f \"\$rc_file\" ]; then
					rc=\$(cat \"\$rc_file\" 2>/dev/null)
					_since=\$(_ts \"\$rc_file\")
					echo \"DONE|\${suite}|exit=\${rc}|\${_since}\"
				elif [ -f \"/tmp/e2e-paused-\${suite}\" ]; then
					_since=\$(_ts \"/tmp/e2e-paused-\${suite}\")
					echo \"PAUSED|\${suite}|\${last}|\${_since}\"
				else
					_since=\$(_ts /tmp/e2e-last-suites)
					echo \"RUNNING|\${suite}|\${last}|\${_since}\"
				fi
			else
				if [ -n \"\$suite\" ]; then
					rc_file=\"${E2E_RC_PREFIX}-\${suite}.rc\"
					if [ -f \"\$rc_file\" ]; then
						rc=\$(cat \"\$rc_file\" 2>/dev/null)
						_since=\$(_ts \"\$rc_file\")
						echo \"FINISHED|\${suite}|exit=\${rc}|\${_since}\"
					else
						echo \"IDLE|\${suite}|(no result)|\"
					fi
				else
					echo \"IDLE|-|-|\"
				fi
			fi
			echo '|||TABLE|||'
			if [ -n \"\$_slog\" ] && \$_sudo test -f \"\$_slog\" 2>/dev/null; then
				\$_sudo tac \"\$_slog\" 2>/dev/null \\
					| awk 'BEGIN{p=0} /====/{if(p)exit; p=1; next} p{print}' \\
					| tac \\
					| sed 's/\x1b\[[0-9;]*m//g' \\
					| grep -E 'PASS|FAIL|SKIP|RUNNING|PENDING|  --' \\
					| sed 's/^[0-9: ]*//'
			fi
		" 2>/dev/null || echo "UNREACHABLE|-|-|")

		local _status_line="${_info%%|||TABLE|||*}"
		local _table_data="${_info#*|||TABLE|||}"
		_table_data="$(echo "$_table_data" | sed '/^[[:space:]]*$/d')"

		local _state _suite _detail _since
		IFS='|' read -r _state _suite _detail _since <<< "$_status_line"
		local _sc
		case "$_state" in
			RUNNING)     _sc="\033[1;32m" ;;
			PAUSED)      _sc="\033[1;33m" ;;
			DONE)        if [[ "$_detail" == *"exit=0"* ]]; then _sc="\033[1;32m"; else _sc="\033[1;31m"; fi ;;
			FINISHED)    if [[ "$_detail" == *"exit=0"* ]]; then _sc="\033[32m";   else _sc="\033[1;31m"; fi ;;
			IDLE)        _sc="\033[0m" ;;
			UNREACHABLE) _sc="\033[90m" ;;
			*)           _sc="\033[0m" ;;
		esac

		if [[ "$_state" == "UNREACHABLE" ]]; then
			printf "  con%-3s  ${_sc}%-10s\033[0m\n" "$p" "$_state"
			continue
		elif [[ "$_state" == "RUNNING" || "$_state" == "PAUSED" ]]; then
			printf "  con%-3s  ${_sc}%-10s\033[0m  %-40s  %s\033[0m\n" "$p" "$_state" "$_suite" "$_since"
		else
			printf "  con%-3s  ${_sc}%-10s\033[0m  %-40s  %-8s  %s\033[0m\n" "$p" "$_state" "$_suite" "$_since" "$_detail"
		fi

		if [ -n "$_table_data" ]; then
			if [[ "$_state" == "FINISHED" && "$_detail" != *"exit=0"* ]]; then
				_table_data="${_table_data//RUNNING.../FAIL}"
			fi
			if [[ "$_state" == "IDLE" ]]; then
				_table_data="${_table_data//RUNNING.../INT}"
			fi
			while IFS= read -r _tline; do
				[[ "$_tline" == *---* ]] && continue
				if [[ "$_tline" == *PASS* ]]; then
					_tline="${_tline/PASS/$'\033[32mPASS\033[0m'}"
				elif [[ "$_tline" == *FAIL* ]]; then
					_tline="${_tline/FAIL/$'\033[1;31mFAIL\033[0m'}"
				elif [[ "$_tline" == *RUNNING* ]]; then
					if [[ "$_state" == "PAUSED" ]]; then
						_tline="${_tline/RUNNING.../$'\033[1;33mPAUSED...\033[0m'}"
					else
						_tline="${_tline/RUNNING.../$'\033[1;36mRUNNING...\033[0m'}"
					fi
					if [[ ( "$_state" == "RUNNING" || "$_state" == "PAUSED" ) && -n "$_detail" ]]; then
						_tline+="  $_detail"
						_detail=""
					fi
				elif [[ "$_tline" == *SKIP* ]]; then
					_tline="${_tline/SKIP/$'\033[33mSKIP\033[0m'}"
				elif [[ "$_tline" == *INT* ]]; then
					_tline="${_tline/INT/$'\033[90mINT\033[0m'}"
				fi
				printf "           %s\n" "$_tline"
			done <<< "$_table_data"
		fi
	done

	# Dispatcher / daemon / phase section
	_show_dispatcher_status "$_daemon_log"
}

_show_dispatcher_status() {
	local _daemon_log="${1:-}"
	local _phase _tail _disp_pid _daemon_pid
	_phase=$(_e2e_run_phase)

	case "$_phase" in
		infra)
			printf "  Phase:      \033[1;36mINFRA\033[0m (setup-infra in progress — suites will not start yet)\n"
			;;
		daemon-only)
			printf "  Phase:      \033[1;33mWAITING\033[0m (daemon up, dispatcher not started yet)\n"
			;;
		dispatcher)
			printf "  Phase:      \033[1;32mDISPATCH\033[0m\n"
			;;
	esac
	if [ "$_phase" = "infra" ] || [ "$_phase" = "daemon-only" ]; then
		_tail=$(_e2e_daemon_log_tail "$_daemon_log")
		[ -n "$_tail" ] && printf "    Last:      %s\n" "$_tail"
	fi

	if [ "$_phase" = "dispatcher" ]; then
		_disp_pid=$(cat "$E2E_DISPATCHER_PID" 2>/dev/null)
		printf "  Dispatcher: \033[1;32mRUNNING\033[0m (pid %s)" "$_disp_pid"
		if [ -f "$E2E_DISPATCH_STATE" ]; then
			local _ds_pending _ds_running _ds_done _ds_done_list
			_ds_pending=$(grep '^PENDING=' "$E2E_DISPATCH_STATE" | cut -d= -f2-)
			_ds_running=$(grep '^RUNNING=' "$E2E_DISPATCH_STATE" | cut -d= -f2-)
			_ds_done=$(grep '^DONE=' "$E2E_DISPATCH_STATE" | cut -d= -f2-)
			_ds_done_list=$(grep '^DONE_LIST=' "$E2E_DISPATCH_STATE" | cut -d= -f2-)
			echo ""

			if [ -n "$_ds_running" ]; then
				# shellcheck disable=SC2086
				set -- $_ds_running; local _n_active=$#
				printf "    Active (%d):  %s\n" "$_n_active" "${_ds_running// / |  }"
			fi

			# Merge injected suites into pending display
			local _ds_injected=""
			if [ -f "$E2E_INJECT_QUEUE" ] && [ -s "$E2E_INJECT_QUEUE" ]; then
				_ds_injected=$(tr '\n' ' ' < "$E2E_INJECT_QUEUE" | sed 's/ *$//')
			fi
			if [ -n "$_ds_injected" ] && [ -n "$_ds_pending" ]; then
				_ds_pending="$_ds_injected $_ds_pending"
			elif [ -n "$_ds_injected" ]; then
				_ds_pending="$_ds_injected"
			fi
			if [ -n "$_ds_pending" ]; then
				# shellcheck disable=SC2086
				set -- $_ds_pending; local _n_pending=$#
				printf "    Pending (%d): %s\n" "$_n_pending" "${_ds_pending// / |  }"
			fi

			if [ -n "$_ds_done" ] && [ "$_ds_done" -gt 0 ]; then
				local _done_summary=""
				local _entry
				for _entry in $_ds_done_list; do
					local _s="${_entry%%:*}"
					local _rc_pool="${_entry#*:}"
					local _rc="${_rc_pool%%@*}"
					local _pool="${_rc_pool#*@}"
					if [ "$_rc" = "0" ]; then
						_done_summary+="$_s (\033[32mPASS\033[0m) "
					else
						_done_summary+="$_s (\033[1;31mFAIL\033[0m/exit=$_rc,con$_pool) "
					fi
				done
				printf "    Done (%s):    %b\n" "$_ds_done" "${_done_summary% }"
			fi
		else
			echo ""
		fi
	else
		printf "  Dispatcher: \033[90mnot running\033[0m\n"
		if [ -f "$E2E_INJECT_QUEUE" ] && [ -s "$E2E_INJECT_QUEUE" ]; then
			local _inj_n
			_inj_n=$(grep -c . "$E2E_INJECT_QUEUE" 2>/dev/null || echo 0)
			printf "    Inject queue: %s suite(s) waiting (not consumed until dispatcher starts)\n" "$_inj_n"
		fi
	fi

	if _e2e_pid_alive "$E2E_DAEMON_PID"; then
		local _dmeta=""
		_daemon_pid=$(cat "$E2E_DAEMON_PID" 2>/dev/null)
		if [ -f "$E2E_DAEMON_META" ]; then
			local _dm_pools _dm_started _dm_args
			_dm_pools=$(grep '^pools=' "$E2E_DAEMON_META" | cut -d= -f2-)
			_dm_started=$(grep '^started=' "$E2E_DAEMON_META" | cut -d= -f2-)
			_dm_args=$(grep '^args=' "$E2E_DAEMON_META" | cut -d= -f2-)
			_dmeta=", since ${_dm_started}, pools ${_dm_pools}"
			[ -n "$_dm_args" ] && _dmeta="${_dmeta}, ${_dm_args}"
		fi
		printf "  Daemon:     \033[1;32mRUNNING\033[0m (pid %s%s)\n" "$_daemon_pid" "$_dmeta"
	fi
}

# --- verify ------------------------------------------------------------------
# Run ALL infrastructure checks. Don't stop on first failure.

cmd_verify() {
	local pool_list="$1"
	local run_dir="$2"
	local pools_file="${run_dir}/pools.conf"

	echo ""
	echo "=== Verifying pool VMs (pools ${pool_list}) ==="
	local _p _any_failed=0
	for _p in $pool_list; do
		"$BASH" "${run_dir}/setup-infra.sh" --verify --pool-list "$_p" --pools-file "$pools_file" || {
			echo "FAILED: Verification of pool $_p failed" >&2
			_any_failed=1
		}
	done
	if [ "$_any_failed" -eq 1 ]; then
		echo ""
		echo "ERROR: One or more pool verifications failed (see above)" >&2
		return 1
	fi
}

# --- list --------------------------------------------------------------------
# Show available test suites.

cmd_list() {
	local run_dir="$1"
	local _real=() _dummy=()
	local f name desc

	for f in "${run_dir}/suites/"suite-*.sh; do
		[ -f "$f" ] || continue
		name="$(basename "$f" .sh)"
		name="${name#suite-}"
		desc="$(grep -m1 '^# Suite:' "$f" | sed 's/^# Suite: *//')"
		if [[ "$name" == dummy-* ]]; then
			_dummy+=("$(printf "  %-35s %s" "$name" "$desc")")
		else
			_real+=("$(printf "  %-35s %s" "$name" "$desc")")
		fi
	done

	echo "Test suites:"
	echo ""
	printf '%s\n' "${_real[@]}"
	if [ ${#_dummy[@]} -gt 0 ]; then
		echo ""
		echo "Framework test suites (excluded from --all by default, use -D/--with-dummy):"
		echo ""
		printf '%s\n' "${_dummy[@]}"
	fi
	echo ""
	echo "Run:  run.sh run --suite <name>"
	echo "      run.sh run -a -p all"
	echo "      run.sh run -a -D -p all    (include dummy suites)"
}

# --- destroy -----------------------------------------------------------------
# Destroy pool VMs. Optionally --clean first.

cmd_destroy() {
	local pool_list="$1"

	_ensure_govc
	local _vmconf="$HOME/.vmware.conf"
	[ -f "$_vmconf" ] && { set -a; source "$_vmconf"; set +a; }

	# --clean: delete clusters/mirrors before destroying VMs
	if [ -n "${CLI_CLEAN:-}" ]; then
		echo "=== Cleaning up test clusters and mirrors on pool VMs ==="
		_process_cleanup_on_pools "$pool_list"
		echo ""
	fi

	echo "=== Destroying pool VMs ==="
	local p
	for p in $pool_list; do
		local prefix
		for prefix in con dis; do
			local vm="${prefix}${p}"
			if govc vm.info "$vm" | grep "Name:" >/dev/null; then
				echo "  Destroying $vm ..."
				govc vm.power -off "$vm" || true
				govc vm.destroy "$vm"
			fi
		done
	done

	# Sweep for orphaned cluster VMs in pool folders
	_sweep_orphan_vms "$pool_list"
	echo "=== Done ==="
}

# --- reschedule --------------------------------------------------------------
# Inject suites into the running dispatcher's queue.

cmd_reschedule() {
	local run_dir="$1"
	shift
	local suites_to_run=("$@")

	echo ""
	echo "=== Reschedule: injecting into dispatcher queue ==="
	local suite _line
	for suite in "${suites_to_run[@]}"; do
		# Clear from _results so the dispatcher won't skip it as "already passed"
		echo "$suite" >> "$E2E_FORCE_RERUN"
		# A leading + tells the dispatcher to queue the name even while a copy is running.
		_line="$suite"
		_where="front"
		if [ -n "${CLI_FORCE:-}" ]; then
			_line="+$suite"
			_where="front, even if active"
		fi
		# Inject into the work queue (front of queue)
		if [ -f "$E2E_INJECT_QUEUE" ] && [ -s "$E2E_INJECT_QUEUE" ]; then
			local _existing
			_existing=$(cat "$E2E_INJECT_QUEUE")
			printf '%s\n%s\n' "$_line" "$_existing" > "$E2E_INJECT_QUEUE"
		else
			echo "$_line" > "$E2E_INJECT_QUEUE"
		fi
		printf "  Queued: \033[1;36m%s\033[0m (%s)\n" "$suite" "$_where"
	done
	echo ""
	_e2e_print_queue_dispatch_hint "${#suites_to_run[@]}" "${run_dir}/logs/daemon.log"
	echo "  Tip: if you changed suite code, run 'deploy --force' first."
	echo ""
}

# --- deploy (command) --------------------------------------------------------
# Full developer deploy: push source + harness to conN.

cmd_deploy() {
	local pool_list="$1"
	local aba_root="$2"
	local deploy_config="$3"

	echo ""
	echo "  Developer deploy: source + harness push to conN (${pool_list}) ..."

	local _deploy_tar
	_deploy_tar=$(_make_source_tar "$aba_root") || {
		echo "  FAILED to build source tarball" >&2
		return 1
	}
	local _deploy_size
	_deploy_size=$(du -h "$_deploy_tar" | cut -f1)
	echo "  Source tarball: $_deploy_size"
	echo ""

	local p
	for p in $pool_list; do
		deploy_pool "$p" "$aba_root" "$deploy_config" "$_deploy_tar"
	done

	rm -f "$_deploy_tar"
	echo ""
	echo "  Deploy complete."

	# Store local deploy checksum and per-file manifest for verify-code
	_record_source_deploy "$aba_root"
}

# --- verify-code: check source sync between workspace and pools --------------

cmd_verify_code() {
	local pool_list="$1"
	local aba_root="$2"

	echo ""
	echo "  Code sync verification"
	echo "  ─────────────────────────────────────────"

	# Current workspace checksum (live computation, saves per-file md5s)
	local _ws_cksum
	_ws_cksum=$(_source_checksum "$aba_root")

	# Last deploy info
	local _deploy_cksum="" _deploy_time=""
	if [ -f /tmp/e2e-last-deploy.meta ]; then
		_deploy_cksum=$(awk '{print $1}' /tmp/e2e-last-deploy.meta)
		_deploy_time=$(cut -d' ' -f2- /tmp/e2e-last-deploy.meta)
	fi

	# Workspace vs last deploy
	if [ -z "$_deploy_cksum" ]; then
		echo "  Workspace:   ${_ws_cksum:0:12}  (no deploy recorded)"
	elif [ "$_ws_cksum" = "$_deploy_cksum" ]; then
		echo "  Workspace:   ${_ws_cksum:0:12}  ✓ matches last deploy (${_deploy_time})"
	else
		echo "  Workspace:   ${_ws_cksum:0:12}  ✗ CHANGED since last deploy (${_deploy_time})"
		# The file list belongs to this deploy only when its aggregate matches
		# the recorded checksum. Auto-deploy used to store a tarball md5 and
		# leave an older per-file list in place; that list is not this deploy.
		local _snapshot_ok=""
		if [ -f /tmp/e2e-deploy-md5sums ]; then
			local _snap
			_snap=$(md5sum /tmp/e2e-deploy-md5sums | awk '{print $1}')
			[ "$_snap" = "$_deploy_cksum" ] && _snapshot_ok=1
		fi
		if [ -n "$_snapshot_ok" ] && [ -f /tmp/e2e-source-md5sums ]; then
			local _changed_files
			_changed_files=$(diff <(LC_ALL=C sort /tmp/e2e-deploy-md5sums) <(LC_ALL=C sort /tmp/e2e-source-md5sums) 2>/dev/null | \
				grep '^[<>]' | sed 's/^[<>] [a-f0-9]*  //' | LC_ALL=C sort -u || true)
			if [ -n "$_changed_files" ]; then
				local _count
				_count=$(echo "$_changed_files" | wc -l)
				echo "               ${_count} changed file(s):"
				echo "$_changed_files" | while read -r f; do echo "                 $f"; done
			fi
		elif [ -z "$_snapshot_ok" ]; then
			echo "               No per-file record for that deploy."
			echo "               The pool lines below are the current diff."
		fi
	fi

	echo ""

	# Check each pool (live checksum: hashes the same files as the workspace)
	local p _pool_cksum _target _user
	for p in $pool_list; do
		_export_pool_ssh_users "$p"
		_user="${CON_SSH_USER}"
		_target=$(_con_target "$p" "$_user")
		printf "  con%-2s (%s):  " "$p" "$_user"

		_pool_cksum=$(_remote_source_checksum "$_target") || _pool_cksum=""

		if [ -z "$_pool_cksum" ]; then
			echo "unreachable or ~/aba missing"
		elif [ "$_pool_cksum" = "$_ws_cksum" ]; then
			echo "${_pool_cksum:0:12}  ✓ matches workspace"
		elif [ -n "$_deploy_cksum" ] && [ "$_pool_cksum" = "$_deploy_cksum" ]; then
			echo "${_pool_cksum:0:12}  ✗ STALE (matches last deploy, workspace changed since)"
			# Show which files differ between pool and current workspace
			local _pool_md5s
			_pool_md5s=$(_remote_source_md5sums "$_target") || _pool_md5s=""
			if [ -n "$_pool_md5s" ] && [ -f /tmp/e2e-source-md5sums ]; then
				diff <(cat /tmp/e2e-source-md5sums) <(echo "$_pool_md5s") 2>/dev/null | \
					grep '^[<>]' | sed 's/^[<>] [a-f0-9]*  //' | LC_ALL=C sort -u | \
					while read -r f; do echo "                 $f"; done
			fi
		else
			echo "${_pool_cksum:0:12}  ✗ DIFFERS from workspace"
			# Show which files differ
			local _pool_md5s
			_pool_md5s=$(_remote_source_md5sums "$_target") || _pool_md5s=""
			if [ -n "$_pool_md5s" ]; then
				diff <(cat /tmp/e2e-source-md5sums) <(echo "$_pool_md5s") 2>/dev/null | \
					grep '^[<>]' | sed 's/^[<>] [a-f0-9]*  //' | LC_ALL=C sort -u | \
					while read -r f; do echo "                 $f"; done
			fi
		fi
	done
	echo ""
}

# --- Internal helpers --------------------------------------------------------

_ensure_govc() {
	if command -v govc >/dev/null; then
		return 0
	fi
	local _aba_root="${_ABA_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../.." && pwd)}"
	if [ -f "$_aba_root/scripts/include_all.sh" ]; then
		export ABA_ROOT="$_aba_root"
		source "$_aba_root/scripts/include_all.sh"
		if ensure_govc; then
			return 0
		fi
		echo "ERROR: govc installation failed." >&2
		exit 1
	fi
	echo "ERROR: govc not found. Install govc (e.g. from ABA: ensure_govc) or add it to PATH." >&2
	exit 1
}

# Process .cleanup and .mirror-cleanup files across selected pools.
_process_cleanup_on_pools() {
	local pool_list="$1"

	echo ""
	echo "=== Cleaning up test clusters and mirrors ==="
	local p
	for p in $pool_list; do
		echo "  con${p}: processing cleanup files ..."
		_process_pool_cleanup_files "$p" 2>&1 || true
		echo "  con${p}: cleanup done."
	done
	echo "=== Cleanup complete ==="
}

# Sweep pool folders for orphaned cluster VMs.
_sweep_orphan_vms() {
	local pool_list="$1"
	local _base="/Datacenter/vm/aba-e2e"

	echo ""
	echo "=== Sweeping pool folders for orphaned cluster VMs ==="
	local _all_orphans=""
	local p
	for p in $pool_list; do
		local _pfolder="${_base}/pool${p}"
		local _orphans=""
		_orphans=$(govc find "$_pfolder" -type m) || continue
		[ -z "$_orphans" ] && continue
		_all_orphans+="$_orphans"$'\n'
	done
	_all_orphans="${_all_orphans%$'\n'}"

	if [ -z "$_all_orphans" ]; then
		echo "  No orphaned VMs found in pool folders."
		return
	fi

	echo "  The following VMs will be DESTROYED:"
	while IFS= read -r _ovm; do
		[ -z "$_ovm" ] && continue
		echo "    $_ovm"
	done <<< "$_all_orphans"
	echo ""

	local _answer=""
	if [ -n "${CLI_YES:-}" ]; then
		_answer="y"
	else
		printf "  Destroy these VMs? (Y/n): "
		read -r -t 60 _answer || _answer="n"
	fi

	if [[ "$_answer" =~ ^[Yy]?$ ]]; then
		while IFS= read -r _ovm; do
			[ -z "$_ovm" ] && continue
			echo "  Destroying $_ovm ..."
			govc vm.power -off "$_ovm" || true
			govc vm.destroy "$_ovm"
		done <<< "$_all_orphans"
	else
		echo "  Skipped orphan cleanup."
	fi
}

# --- Suite selection helpers -------------------------------------------------

# List all available suite names (short form, no prefix/suffix).
# By default, dummy-* suites are excluded (framework test scaffolding).
# Set CLI_WITH_DUMMY=1 (--with-dummy / -D) to include them.
all_suite_names() {
	local run_dir="$1"
	local suites=()
	local f
	for f in "${run_dir}/suites/"suite-*.sh; do
		[ -f "$f" ] || continue
		local name
		name="$(basename "$f" .sh)"
		name="${name#suite-}"
		# Skip dummy-* suites unless --with-dummy / -D was passed
		if [ -z "${CLI_WITH_DUMMY:-}" ] && [[ "$name" == dummy-* ]]; then
			continue
		fi
		suites+=("$name")
	done
	echo "${suites[*]}"
}

# Resolve suite selection from CLI flags. Populates stdout with space-separated suite names.
resolve_suites() {
	local run_dir="$1"

	if [ -n "${CLI_RESUME:-}" ]; then
		echo "ERROR: --resume requires dispatcher context" >&2
		return 1
	elif [ -n "${CLI_ALL:-}" ]; then
		all_suite_names "$run_dir"
	elif [ -n "${CLI_SUITE:-}" ]; then
		echo "${CLI_SUITE//,/ }"
	else
		echo "ERROR: No suite selector (--all or --suite X)" >&2
		return 1
	fi
}

# Validate that suite files exist.
validate_suites() {
	local run_dir="$1"
	shift
	local suites=("$@")

	local _s
	for _s in "${suites[@]}"; do
		if [ ! -f "${run_dir}/suites/suite-${_s}.sh" ]; then
			echo "ERROR: Unknown suite '$_s' (no file: suites/suite-${_s}.sh)" >&2
			echo "  Available suites:" >&2
			local _sf
			for _sf in "${run_dir}/suites/"suite-*.sh; do
				echo "    $(basename "$_sf" .sh | sed 's/^suite-//')" >&2
			done
			return 1
		fi
	done
}
