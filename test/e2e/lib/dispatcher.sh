#!/usr/bin/env bash
# =============================================================================
# E2E Framework v2 -- Dispatcher Module
# =============================================================================
# Dynamic work-queue dispatcher functions. Dispatches one suite at a time to
# free pools, monitors completion, handles retries and force-clean operations.
#
# Depends on:
#   lib/constants.sh  -- E2E_TMUX_SESSION, E2E_RC_PREFIX, E2E_DISPATCH_STATE, etc.
#   lib/remote.sh     -- _essh, _escp, _ssh_con, _con_target, _dis_target, _wait_for_ssh
#   lib/cleanup.sh    -- _e2e_process_cleanup_dir (aba delete/uninstall)
#   lib/deploy.sh     -- sync_harness, sync_extras, sync_source, _make_source_tar
#
# Auto-deploy: _auto_deploy_dev_branch() runs on every poll cycle and at
# each dispatch, deploying new dev branch commits to ALL pools.  See the
# function and README.md "Auto-deploy" section for details.
#
# Caller must declare these arrays before calling dispatcher functions:
#   declare -A _completed=() _busy_pools=() _results=() _result_pool=()
#   declare -a _work_queue=()
#   declare -A _retried=()
# =============================================================================

_TMUX_SESSION="$E2E_TMUX_SESSION"
_RC_PREFIX="$E2E_RC_PREFIX"

# Draw a colored box around one or more text lines.
# Uses space-padded colored background.  Compensates for printf %-Ns counting
# bytes (not characters) by adding the multibyte overhead to the pad width.
# Usage: _print_box <ansi-color-code> "line1" ["line2" ...]
_print_box() {
	local _color="$1"; shift
	local _maxw=0 _line
	for _line in "$@"; do
		(( ${#_line} > _maxw )) && _maxw=${#_line}
	done
	local _w=$(( _maxw + 4 ))
	printf "\n  \033[${_color}m%-${_w}s\033[0m\n" ""
	for _line in "$@"; do
		local _bytes
		_bytes=$(printf '%s' "$_line" | wc -c)
		local _pad=$(( _maxw + 2 + _bytes - ${#_line} ))
		printf "  \033[${_color}m  %-${_pad}s\033[0m\n" "$_line"
	done
	printf "  \033[${_color}m%-${_w}s\033[0m\n\n" ""
}

_NOTIFY_STATUS_INTERVAL=3600
_last_status_notify_s=${SECONDS:-0}

declare -A _dispatch_time=()
declare -A _hung_notified=()

# Per-pool INFRA FAIL cooldown: after 3 consecutive failures on a pool,
# blacklist it for 5 minutes to prevent re-dispatch death spirals.
declare -A _pool_infra_fail_count=()
declare -A _pool_cooldown_until=()
_POOL_INFRA_FAIL_THRESHOLD=3
_POOL_COOLDOWN_SECONDS=300

# --- User-aware tmux helpers --------------------------------------------------
# tmux sessions live under /tmp/tmux-<uid>/. When CON_SSH_USER changes between
# dispatches (e.g. root -> steve), the new user can't see the old user's tmux.
# These helpers check/kill as both the current user and the stored suite user
# (/tmp/e2e-suite-user) in a single SSH call via sudo -u.

# A remain-on-exit pane stays after the suite exits. That is a finished
# suite, not a pool that is still working. _live is the only pane check;
# the stored suite user runs that same function.
_tmux_suite_running() {
	local pool_num="$1"
	_ssh_con "$pool_num" "
		_live() {
			tmux has-session -t '$_TMUX_SESSION' 2>/dev/null || return 1
			_dead=\$(tmux list-panes -t '$_TMUX_SESSION' -F '#{pane_dead}' 2>/dev/null | head -1)
			[ \"\$_dead\" = 1 ] && return 1
			return 0
		}
		if _live; then echo yes; exit 0; fi
		_su=\$(cat /tmp/e2e-suite-user 2>/dev/null) || true
		[ -z \"\$_su\" ] && exit 1
		[ \"\$_su\" = \"\$(whoami)\" ] && exit 1
		sudo -u \"\$_su\" bash -c 'eval \"\$1\"' _ \"\$(declare -f _live); _live\" && echo yes
	"
}

# start grows this set and stop shrinks it. The -p from daemon launch does not.
_dispatch_pool_list() {
	local cur=""
	if cur=$(_e2e_read_active_pools); then
		[ -n "$cur" ] && printf '%s\n' "$cur" && return 0
	fi
	printf '%s\n' "$CLI_POOL_LIST"
}

_tmux_kill_session() {
	local pool_num="$1"
	_ssh_con "$pool_num" "
		tmux kill-session -t '$_TMUX_SESSION' 2>/dev/null || true
		_su=\$(cat /tmp/e2e-suite-user 2>/dev/null) || true
		[ -z \"\$_su\" ] && exit 0
		[ \"\$_su\" = \"\$(whoami)\" ] && exit 0
		sudo -u \"\$_su\" tmux kill-session -t '$_TMUX_SESSION' 2>/dev/null || true
	"
	# Wait for session to fully disappear (remain-on-exit can delay cleanup)
	local _i
	for _i in 1 2 3 4 5; do
		_ssh_con "$pool_num" "tmux has-session -t '$_TMUX_SESSION' 2>/dev/null" || return 0
		sleep 1
	done
}

_kill_runner_any_user() {
	local pool_num="$1"
	_ssh_con "$pool_num" "
		pkill -f 'runner\\.sh.*$pool_num' 2>/dev/null || true
		_su=\$(cat /tmp/e2e-suite-user 2>/dev/null) || true
		[ -z \"\$_su\" ] && exit 0
		[ \"\$_su\" = \"\$(whoami)\" ] && exit 0
		sudo -u \"\$_su\" pkill -f 'runner\\.sh.*$pool_num' 2>/dev/null || true
	"
}

# --- Process cleanup files on a remote host -----------------------------------
# Fetches ~/.e2e-harness/logs/*cleanup* from the host, runs the shared aba-based
# cleanup helpers (lib/cleanup.sh), then deletes successfully processed files
# on the remote host.  On aba failure: keeps the remote file for investigation.
# Usage: _run_cleanup_on_host <user@host> [indent] [allowed_hosts]

_run_cleanup_on_host() {
	local logs_host="$1"
	local indent="${2:-    }"
	local allowed_hosts="${3:-}"
	local _tmp _remote_files _rf _base _all_ok=1

	_tmp=$(mktemp -d /tmp/e2e-cleanup.XXXXXX)
	_remote_files=$(_essh "$logs_host" \
		'ls ~/.e2e-harness/logs/*.cleanup ~/.e2e-harness/logs/*.mirror-cleanup 2>/dev/null' || true)
	if [ -z "$_remote_files" ]; then
		rm -rf "$_tmp"
		return 0
	fi

	for _rf in $_remote_files; do
		_base=$(basename "$_rf")
		_essh "$logs_host" "cat '$_rf'" > "$_tmp/$_base" || true
	done

	if ! _e2e_process_cleanup_dir "$_tmp" "$allowed_hosts" "$indent"; then
		_all_ok=""
	fi

	# Mirror deletions: files removed locally were fully cleaned -- drop remote copies.
	# Files still present locally failed aba or have cross-pool entries -- keep remote.
	for _rf in $_remote_files; do
		_base=$(basename "$_rf")
		if [ ! -f "$_tmp/$_base" ]; then
			_essh "$logs_host" "rm -f '$_rf'" || true
		fi
	done
	rm -rf "$_tmp"
	[ -n "$_all_ok" ]
}

# Convenience wrapper: process cleanup files on a pool's conN host.
# Passes pool-scoped allowed hosts so cross-pool entries are rejected.
_process_pool_cleanup_files() {
	local pool_num="$1"
	local target
	target=$(_con_target "$pool_num")
	local domain="${VM_BASE_DOMAIN:-example.com}"
	local allowed="con${pool_num}.${domain} dis${pool_num}.${domain}"
	_run_cleanup_on_host "$target" "    " "$allowed"
}

# --- Auto-deploy dev branch when bastion HEAD advances -----------------------
# Compares bastion HEAD against the last-deployed commit. Triggers when:
#   (a) someone pushes to origin/dev (fetch pulls it, HEAD advances), OR
#   (b) the user commits locally (HEAD advances past last deploy).
# Also fetches origin/dev periodically (rate-limited) to pick up remote pushes.
# Independent of --dev mode (which overlays uncommitted local changes).

_AUTO_DEPLOY_META_PREFIX="/tmp/e2e-auto-deploy-commit"
_AUTO_DEPLOY_FETCH_INTERVAL=300
_auto_deploy_last_fetch_s=0

_auto_deploy_dev_branch() {
	# Only auto-deploy if bastion workspace is on the dev branch
	local _branch
	_branch=$(git -C "$_ABA_ROOT" rev-parse --abbrev-ref HEAD 2>/dev/null) || return 0
	[ "$_branch" = "dev" ] || return 0

	# Periodically fetch origin/dev to detect remote pushes
	local _now=${SECONDS:-0}
	if (( _now - _auto_deploy_last_fetch_s >= _AUTO_DEPLOY_FETCH_INTERVAL )); then
		_auto_deploy_last_fetch_s=$_now
		git -C "$_ABA_ROOT" fetch origin dev --quiet 2>/dev/null || true

		# If origin is ahead of local, notify but NEVER merge.
		# The daemon must not modify the user's working tree — that
		# clobbers uncommitted edits.  The user pulls when ready.
		local _local_head _remote_head
		_local_head=$(git -C "$_ABA_ROOT" rev-parse HEAD 2>/dev/null) || return 0
		_remote_head=$(git -C "$_ABA_ROOT" rev-parse origin/dev 2>/dev/null) || return 0
		if [ "$_local_head" != "$_remote_head" ]; then
			echo "    AUTO-DEPLOY: origin/dev ($(echo "$_remote_head" | head -c 8)) ahead of local ($(echo "$_local_head" | head -c 8)) -- run 'git pull' to deploy remote changes"
		fi
	fi

	# Compare bastion HEAD against per-pool markers.  If ANY pool is behind,
	# build the tarball once and deploy to ALL stale pools.  This ensures a
	# commit reaches every pool promptly — not just the one being dispatched.
	local _head
	_head=$(git -C "$_ABA_ROOT" rev-parse HEAD 2>/dev/null) || return 0

	# Quick check: is any pool behind HEAD?
	local _any_stale=""
	local _p _p_meta _p_last
	for _p in $CLI_POOL_LIST; do
		# A stopped pool is powered off. Do not treat it as stale or SSH to it.
		_e2e_pool_in_service "$_p" || continue
		_p_meta="${_AUTO_DEPLOY_META_PREFIX}-${_p}"
		_p_last=""
		[ -f "$_p_meta" ] && _p_last=$(cat "$_p_meta" 2>/dev/null)
		[ "$_head" != "$_p_last" ] && _any_stale=1 && break
	done
	[ -z "$_any_stale" ] && return 0

	# Build the tarball once (committed code only — git archive, not disk).
	# Uncommitted WIP is never pushed; use --dev for that.
	# Files with uncommitted changes on bastion are EXCLUDED so that
	# --dev deployed overrides are not clobbered by the committed version.
	local _tar _manifest _paths=()
	_tar=$(mktemp /tmp/aba-auto-deploy.XXXXXX.tar.gz)
	_manifest="$_ABA_ROOT/test/e2e/.deploy-manifest"
	if [ -f "$_manifest" ]; then
		while IFS= read -r _line; do
			_line="${_line%%#*}"; _line="${_line## }"; _line="${_line%% }"
			[ -z "$_line" ] && continue
			_paths+=("$_line")
		done < "$_manifest"
	else
		_paths=(scripts/ templates/ tools/ test/lib.sh Makefile cli/Makefile aba install)
	fi

	# Collect files with uncommitted changes (modified or staged).
	# These were likely --dev deployed and must not be overwritten.
	local _dirty_files=()
	while IFS= read -r _df; do
		[ -n "$_df" ] && _dirty_files+=("$_df")
	done < <(git -C "$_ABA_ROOT" diff --name-only HEAD 2>/dev/null)

	if [ ${#_dirty_files[@]} -gt 0 ]; then
		# Build uncompressed tarball, remove dirty files, then compress.
		local _tar_raw
		_tar_raw=$(mktemp /tmp/aba-auto-deploy.XXXXXX.tar)
		if ! git -C "$_ABA_ROOT" archive HEAD -- "${_paths[@]}" 2>/dev/null > "$_tar_raw"; then
			echo "    AUTO-DEPLOY: git archive failed -- skipping"
			rm -f "$_tar_raw" "$_tar"
			return 0
		fi
		tar --delete -f "$_tar_raw" "${_dirty_files[@]}" 2>/dev/null || true
		gzip < "$_tar_raw" > "$_tar"
		rm -f "$_tar_raw"
		echo "    AUTO-DEPLOY: excluded ${#_dirty_files[@]} dirty file(s): ${_dirty_files[*]}"
	else
		if ! git -C "$_ABA_ROOT" archive HEAD -- "${_paths[@]}" 2>/dev/null | gzip > "$_tar"; then
			echo "    AUTO-DEPLOY: git archive failed -- skipping"
			rm -f "$_tar"
			return 0
		fi
	fi

	# Deploy to every pool that is behind HEAD
	local _p _p_meta _p_last _p_target _deployed_any=""
	for _p in $CLI_POOL_LIST; do
		_e2e_pool_in_service "$_p" || continue
		_p_meta="${_AUTO_DEPLOY_META_PREFIX}-${_p}"
		_p_last=""
		[ -f "$_p_meta" ] && _p_last=$(cat "$_p_meta" 2>/dev/null)
		[ "$_head" = "$_p_last" ] && continue

		_export_pool_ssh_users "$_p"
		_p_target=$(_con_target "$_p")
		echo "    AUTO-DEPLOY: new code ($(echo "${_p_last:-none}" | head -c 8)..$(echo "$_head" | head -c 8)) -> con${_p}"
		if sync_source "$_p_target" "$_tar"; then
			echo "$_head" > "$_p_meta"
			echo "    AUTO-DEPLOY: source deployed to con${_p} ($(echo "$_head" | head -c 8))"
			_deployed_any=1
		else
			echo "    AUTO-DEPLOY: source deploy FAILED to con${_p}"
		fi
	done

	# Same snapshot verify-code reads. The tarball md5 does not match a
	# per-file checksum, and skipping the file list left the previous
	# manual deploy on screen.
	if [ -n "$_deployed_any" ]; then
		_record_source_deploy "$_ABA_ROOT" "git:$(echo "$_head" | head -c 8)"
	fi
	rm -f "$_tar"
}

# --- Dispatch a single suite to a pool ----------------------------------------

_dispatch_suite() {
	local pool_num="$1"
	local suite="$2"

	printf "  \033[1;36mDISPATCH:\033[0m \033[1;33m%s\033[0m -> pool %s (con%s)\n" "$suite" "$pool_num" "$pool_num"

	# Resolve per-pool SSH users: CLI flags > pools.conf > config.env default
	_export_pool_ssh_users "$pool_num"

	_tmux_kill_session "$pool_num"
	sleep 1
	_kill_runner_any_user "$pool_num"
	_ssh_con "$pool_num" "sudo rm -f ${_RC_PREFIX}-*.rc ${_RC_PREFIX}-*.lock /tmp/e2e-paused-*"

	# Detect SSH user change since last run on this pool (con or dis)
	local _prev_user="" _prev_dis_user=""
	_prev_user=$(_ssh_con "$pool_num" "cat /tmp/e2e-suite-user") || true
	_prev_user="${_prev_user//[[:space:]]/}"
	_prev_dis_user=$(_ssh_con "$pool_num" "cat /tmp/e2e-suite-dis-user") || true
	_prev_dis_user="${_prev_dis_user//[[:space:]]/}"
	local _cur_user="${CON_SSH_USER:-steve}"
	local _cur_dis_user="${DIS_SSH_USER:-steve}"
	local _user_changed=""
	if [ -n "$_prev_user" ] && [ "$_prev_user" != "$_cur_user" ]; then
		_user_changed=1
		echo "    Con user changed ($_prev_user -> $_cur_user)"
	fi
	if [ -n "$_prev_dis_user" ] && [ "$_prev_dis_user" != "$_cur_dis_user" ]; then
		_user_changed=1
		echo "    Dis user changed ($_prev_dis_user -> $_cur_dis_user)"
	fi
	if [ -n "$_user_changed" ]; then
		local _old_con_user="${_prev_user:-$_cur_user}"
		echo "    Processing ${_old_con_user}'s cleanup files before revert ..."
		local _old_host="${_old_con_user}@con${pool_num}.${VM_BASE_DOMAIN}"
		local _old_allowed="con${pool_num}.${VM_BASE_DOMAIN} dis${pool_num}.${VM_BASE_DOMAIN}"
		_run_cleanup_on_host "$_old_host" "      " "$_old_allowed" 2>&1 || echo "    WARNING: old user cleanup had errors (continuing with revert)"
	fi

	# Process current user's leftover cleanup files
	if [ -z "$_user_changed" ]; then
		_process_pool_cleanup_files "$pool_num"
	fi

	# Revert VMs on user change
	if [ -n "$_user_changed" ]; then
		echo "    Reverting pool $pool_num VMs to snapshot ..."
		for _vm_prefix in con dis; do
			local _vm="${_vm_prefix}${pool_num}"
			if govc snapshot.tree -vm "$_vm" 2>&1 | grep -q "pool-ready"; then
				govc snapshot.revert -vm "$_vm" "pool-ready" || { echo "    FATAL: revert $_vm failed" >&2; return 1; }
				govc vm.power -on "$_vm" || true
				echo "      $_vm: reverted to pool-ready"
			else
				echo "      $_vm: WARNING -- pool-ready snapshot not found" >&2
			fi
		done
		local _host="con${pool_num}.${VM_BASE_DOMAIN}"
		local target="${_cur_user}@${_host}"
		_wait_for_ssh "$target" 120 || { echo "    FATAL: con${pool_num} not reachable after revert" >&2; return 1; }
		echo "    con${pool_num}: SSH ready"
	fi

	# Sync latest harness to conN + infra-owned aba to disN
	local target
	target=$(_con_target "$pool_num")

	# Auto-deploy: if bastion HEAD has advanced past last deploy, push source
	_auto_deploy_dev_branch

	if ! sync_harness "$target" "$_ABA_ROOT" "$_DEPLOY_CONFIG_ENV"; then
		echo "    DIAG: sync_harness attempt 1 failed on pool ${pool_num} -- retrying in 5s" >&2
		sleep 5
		if ! sync_harness "$target" "$_ABA_ROOT" "$_DEPLOY_CONFIG_ENV"; then
			echo "    ERROR: harness sync to con${pool_num} failed (both attempts) -- skipping dispatch" >&2
			return 1
		fi
	fi

	# After user-change revert, the new user's ~/aba is empty (snapshot
	# only had the previous user's files). Re-deploy source so ./install works.
	if [ -n "$_user_changed" ]; then
		echo "    Re-deploying source after user-change revert ..."
		local _tar
		_tar=$(_make_source_tar "$_ABA_ROOT")
		if sync_source "$target" "$_tar"; then
			echo "    Source deployed to con${pool_num}"
			_record_source_deploy "$_ABA_ROOT"
		else
			echo "    WARNING: source deploy to con${pool_num} failed"
		fi
		rm -f "$_tar"
	fi

	sync_dis_aba "$pool_num" "$_ABA_ROOT" || echo "    WARNING: infra aba deploy to dis${pool_num} failed"
	sync_extras "$target" "${CON_SSH_USER:-steve}" "$pool_num"

	local _retry_arg=""
	[ -n "${_retried[$suite]:-}" ] && _retry_arg=" retry"
	local runner_cmd="bash ~/.e2e-harness/runner.sh $pool_num $suite$_retry_arg"
	if ! _ssh_con "$pool_num" "tmux set-option -g history-limit 200000; tmux new-session -d -s '$_TMUX_SESSION' '$runner_cmd'; tmux rename-window -t '$_TMUX_SESSION' '$suite'; tmux set-option -t '$_TMUX_SESSION' remain-on-exit on; tmux set-window-option -t '$_TMUX_SESSION' remain-on-exit on"; then
		echo "    DIAG: tmux launch attempt 1 failed on con${pool_num} -- retrying in 3s" >&2
		_tmux_kill_session "$pool_num"
		sleep 3
		if ! _ssh_con "$pool_num" "tmux set-option -g history-limit 200000; tmux new-session -d -s '$_TMUX_SESSION' '$runner_cmd'; tmux rename-window -t '$_TMUX_SESSION' '$suite'; tmux set-option -t '$_TMUX_SESSION' remain-on-exit on; tmux set-window-option -t '$_TMUX_SESSION' remain-on-exit on"; then
			echo "    INFRA FAIL: tmux launch failed on con${pool_num} (both attempts)" >&2
			return 1
		fi
	fi

	# Verify the session actually exists (catches silent SSH failures)
	if ! _ssh_con "$pool_num" "tmux has-session -t '$_TMUX_SESSION'"; then
		echo "    INFRA FAIL: tmux session '$_TMUX_SESSION' not found after launch on con${pool_num}" >&2
		return 1
	fi

	_busy_pools[$pool_num]="$suite"
	_result_pool[$suite]="$pool_num"
	_dispatch_time[$pool_num]=$SECONDS
	unset '_hung_notified[$pool_num]'
	echo "    tmux session '$_TMUX_SESSION' started on con${pool_num}"
}

# --- Check if a pool's suite has completed ------------------------------------

_check_pool() {
	local pool_num="$1"
	local suite="$2"
	local rc_content

	_export_pool_ssh_users "$pool_num"

	rc_content=$(_ssh_con "$pool_num" "[ -f '${_RC_PREFIX}-${suite}.rc' ] && cat '${_RC_PREFIX}-${suite}.rc'") || rc_content=""
	if [ -n "$rc_content" ]; then
		# .rc may appear before the runner fully exits (legacy early write, or EXIT
		# trap still running cleanup). A live lock means harness must NOT be
		# redeployed yet -- sync_harness would truncate the running runner.sh.
		if _ssh_con "$pool_num" "
			_lf='${_RC_PREFIX}-${suite}.lock'
			[ -f \"\$_lf\" ] || exit 1
			read -r _pid _ < \"\$_lf\" || exit 1
			[ -n \"\$_pid\" ] && kill -0 \"\$_pid\"
		"; then
			return
		fi
		rc_content="${rc_content//[^0-9]/}"
		echo "${rc_content:-255}"
		return
	fi

	# Grace period: don't declare a suite dead within 60s of dispatch.
	# Transient SSH failures or slow runner startup would otherwise cause
	# a false rc=255 that kills the actually-running suite (death spiral).
	local _since_dispatch=$(( SECONDS - ${_dispatch_time[$pool_num]:-0} ))
	local _grace=60

	local sess_alive="" _ssh_rc=0
	sess_alive=$(_tmux_suite_running "$pool_num") || { _ssh_rc=$?; sess_alive=""; }
	if [ "$sess_alive" != "yes" ]; then
		echo "  DIAG: pool $pool_num tmux check 1 failed (ssh_rc=$_ssh_rc, got='$sess_alive')" >&2
		sleep 5
		sess_alive=$(_tmux_suite_running "$pool_num") || { _ssh_rc=$?; sess_alive=""; }
		if [ "$sess_alive" = "yes" ]; then
			return
		fi
		echo "  DIAG: pool $pool_num tmux check 2 failed (ssh_rc=$_ssh_rc, got='$sess_alive')" >&2
		if [ "$_since_dispatch" -lt "$_grace" ]; then
			echo "  NOTE: tmux check failed on con${pool_num} (${_since_dispatch}s since dispatch, grace=${_grace}s) -- will retry" >&2
			return
		fi
		echo "  WARNING: Suite '$suite' on con${pool_num} died without writing .rc (killed/crashed, ${_since_dispatch}s since dispatch)" >&2
		echo "255"
		return
	fi

}

# No-output watchdog: alert if summary log hasn't changed in E2E_HUNG_TIMEOUT.
# MUST be called from the parent shell (not inside $()) so _hung_notified persists.
_check_hung() {
	local pool_num="$1"
	local suite="$2"

	_export_pool_ssh_users "$pool_num"
	[ -n "${_hung_notified[$pool_num]:-}" ] && return
	[ -z "${_dispatch_time[$pool_num]:-}" ] && return

	local _elapsed=$(( SECONDS - _dispatch_time[$pool_num] ))
	[ "$_elapsed" -lt "${E2E_HUNG_TIMEOUT:-3600}" ] && return

	# Use the most recent of: summary log mtime OR tmux window activity.
	# A long-running single command (e.g. oc-mirror extraction) won't
	# Staleness based on log file timestamp (tmux pane queries removed — crash risk on RHEL 10)
	local _log_age=""
	_log_age=$(_ssh_con "$pool_num" "stat -L -c %Y ~/.e2e-harness/logs/${suite}-summary.log") || _log_age=""
	[ -z "$_log_age" ] && return

	local _now_epoch
	_now_epoch=$(date +%s)
	local _idle_secs=$(( _now_epoch - _log_age ))
	if [ "$_idle_secs" -ge "${E2E_HUNG_TIMEOUT:-3600}" ]; then
		# Paused suites produce no output by design -- skip hung detection.
		# Marker file is written by _interactive_prompt (framework.sh); same
		# signal cmd_status uses for PAUSED state.
		local _paused=""
		_paused=$(_ssh_con "$pool_num" "[ -f '/tmp/e2e-paused-${suite}' ] && echo yes") || _paused=""
		if [ "$_paused" = "yes" ]; then
			return
		fi

		_hung_notified[$pool_num]=1
		local _idle_min=$(( _idle_secs / 60 ))
		# Grab the last few lines of the summary log to show what step is stuck
		local _tail=""
		_tail=$(_ssh_con "$pool_num" "tail -6 ~/.e2e-harness/logs/${suite}-summary.log | sed 's/\x1b\[[0-9;]*m//g'") || _tail=""
		printf "  \033[1;35mHUNG?:\033[0m %s on pool %s -- no output (%d min)\n" "$suite" "$pool_num" "$_idle_min" >&2
		[ -n "$_tail" ] && printf "  Last log output:\n%s\n" "$_tail" >&2
		if [ -n "${NOTIFY_CMD:-}" ] && [ -x "${NOTIFY_CMD%% *}" ]; then
			local _notify_msg="[e2e] HUNG?: ${suite} on pool ${pool_num} -- no output (${_idle_min} min)"
			[ -n "$_tail" ] && _notify_msg="$_notify_msg"$'\n'"$_tail"
			$NOTIFY_CMD "$_notify_msg" < /dev/null >/dev/null &
		fi
	fi
}

# --- Find a free pool ---------------------------------------------------------

_find_free_pool() {
	local _now=${SECONDS:-0}
	local _pools
	_pools=$(_dispatch_pool_list)
	for _p in $_pools; do
		# The active file is the set start and stop edit while this process lives.
		_e2e_pool_in_service "$_p" || continue
		if [ -z "${_busy_pools[$_p]:-}" ]; then
			# Skip unreachable pools (state unknown -- could be running a suite)
			if [ -n "${_unreachable_pools[$_p]:-}" ]; then
				continue
			fi
			# Skip pools in INFRA FAIL cooldown
			if [ -n "${_pool_cooldown_until[$_p]:-}" ] && [ "$_now" -lt "${_pool_cooldown_until[$_p]}" ]; then
				continue
			fi
			# Cooldown expired -- clear it
			unset '_pool_cooldown_until[$_p]'
			_export_pool_ssh_users "$_p"
			if _essh "$(_con_target "$_p")" "true"; then
				# Trust _busy_pools as the authority.  Tmux sessions from
				# external processes, stale leftovers, or live-pane monitors
				# must not block dispatch.  The startup scan
				# (_detect_running_and_completed) already populates
				# _busy_pools for suites surviving a daemon restart.
				echo "$_p"
				return 0
			fi
		fi
	done
	return 1
}

# --- Record a completed result ------------------------------------------------

_record_result() {
	local suite="$1"
	local rc="$2"
	local pool_num="${_result_pool[$suite]:-?}"

	if [ "$rc" -eq 99 ]; then
		# Framework/infrastructure failure -- re-queue to a different pool.
		_bad_pools_map[$suite]="${_bad_pools_map[$suite]:-} ${pool_num}"

		# Track consecutive INFRA FAIL count per pool and apply cooldown
		_pool_infra_fail_count[$pool_num]=$(( ${_pool_infra_fail_count[$pool_num]:-0} + 1 ))
		local _pfc=${_pool_infra_fail_count[$pool_num]}

		local _infra_lines=("⚠  INFRA FAIL  ${suite}  pool ${pool_num}")
		if [ "$_pfc" -ge "$_POOL_INFRA_FAIL_THRESHOLD" ]; then
			_pool_cooldown_until[$pool_num]=$(( ${SECONDS:-0} + _POOL_COOLDOWN_SECONDS ))
			_infra_lines+=("⚠  Pool ${pool_num}: ${_pfc} consecutive fails -- cooldown $(( _POOL_COOLDOWN_SECONDS / 60 ))m")
		else
			_infra_lines+=("⚠  Re-queuing to another pool ...")
		fi
		_print_box "1;45;97" "${_infra_lines[@]}"
		# Don't record in _results; append to _work_queue for re-dispatch.
		# Caller handles _busy_pools unset and log collection.
		# Guard against duplicates from repeated infra failures.
		local _already_queued=""
		for _qi in "${_work_queue[@]:$_queue_idx}"; do
			[ "$_qi" = "$suite" ] && _already_queued=1 && break
		done
		[ -z "$_already_queued" ] && _work_queue+=("$suite")
		if [ -n "${NOTIFY_CMD:-}" ] && [ -x "${NOTIFY_CMD%% *}" ]; then
			local _cd_msg=""
			[ "$_pfc" -ge "$_POOL_INFRA_FAIL_THRESHOLD" ] && _cd_msg=" (pool $pool_num cooldown ${_POOL_COOLDOWN_SECONDS}s)"
			$NOTIFY_CMD "[e2e] INFRA FAIL: ${suite} on pool ${pool_num}${_cd_msg}" < /dev/null >/dev/null &
		fi
		return
	fi

	# Successful dispatch (not rc=99) resets pool's INFRA FAIL counter
	_pool_infra_fail_count[$pool_num]=0

	_results[$suite]="$rc"

	# Pass/fail only. Skip (3) and infra requeue (99, returned above) do not
	# move a suite. A write failure must not stop the dispatcher.
	if [ "$rc" -ne 3 ]; then
		_e2e_history_record "$suite" "$rc" || true
	fi

	if [ "$rc" -eq 0 ]; then
		_print_box "1;42;97" "✔  PASS  ${suite}  pool ${pool_num}"
		# Attribute this PASS to the current code-update stamp (may notify when
		# every suite has passed since the last deploy / auto-deploy).
		if declare -F _e2e_cov_record_pass >/dev/null 2>&1; then
			_e2e_cov_record_pass "$suite" || true
		fi
	elif [ "$rc" -eq 3 ]; then
		_print_box "1;43;30" "⊘  SKIP  ${suite}  pool ${pool_num}"
	else
		_print_box "1;41;97" "✘  FAIL  ${suite}  pool ${pool_num}  rc=${rc}"
	fi

	if [ "$rc" -ne 0 ] && [ -n "${NOTIFY_CMD:-}" ] && [ -x "${NOTIFY_CMD%% *}" ]; then
		local _status="FAIL (exit=$rc)"
		[ "$rc" -eq 3 ] && _status="SKIP"
		[ "$rc" -eq 5 ] && _status="FAIL (exit=5, orphan VMs or leftover containers)"
		[ "$rc" -eq 255 ] && _status="CRASH (exit=255, suite killed/VM unreachable)"
		$NOTIFY_CMD "[e2e] ${_status}: ${suite} (pool ${pool_num})" < /dev/null >/dev/null &
	fi
}

# --- Collect logs from conN and disN ------------------------------------------

_collect_pool_logs() {
	local pool_num="$1"
	_export_pool_ssh_users "$pool_num"
	local log_dir="$_RUN_DIR/logs/pool${pool_num}"

	mkdir -p "$log_dir"
	local _con_target _dis_target
	_con_target=$(_con_target "$pool_num")
	_dis_target=$(_dis_target "$pool_num")
	_escp -r "${_con_target}:~/.e2e-harness/logs/*" "$log_dir/" || true
	_escp -r "${_dis_target}:~/.e2e-harness/logs/*" "$log_dir/" || true
}

# --- Detect running and completed suites (stateless reconnect) ----------------

_detect_running_and_completed() {
	echo "  Scanning pools for existing suite state ..."
	local _rc_base
	_rc_base=$(basename "$_RC_PREFIX")

	# Pass 1: detect running suites (live tmux takes precedence over stale .rc)
	# Retry SSH up to 3 times per pool; if all fail, mark pool unreachable
	# so the dispatcher won't treat it as free and risk duplicate dispatch.
	local -A _running_suites=()
	local _max_ssh_retries=3
	for _p in $CLI_POOL_LIST; do
		_e2e_pool_in_service "$_p" || continue
		_export_pool_ssh_users "$_p"
		local sess_exists="" _attempt
		for _attempt in $(seq 1 $_max_ssh_retries); do
			sess_exists=$(_tmux_suite_running "$_p") || sess_exists=""
			[ -n "$sess_exists" ] && break
			if _ssh_con "$_p" "echo reachable" | grep -q reachable; then
				break
			fi
			[ "$_attempt" -lt "$_max_ssh_retries" ] && sleep 5
		done
		if [ "$sess_exists" = "yes" ]; then
			local suite=""
			suite=$(_ssh_con "$_p" "cat /tmp/e2e-last-suites") || suite=""
			if [ -n "$suite" ]; then
				_busy_pools[$_p]="$suite"
				_result_pool[$suite]="$_p"
				_running_suites[$suite]=1
				echo "    con${_p}: $suite still running"
			fi
			unset '_unreachable_pools[$_p]'
		elif _ssh_con "$_p" "echo reachable" | grep -q reachable; then
			unset '_unreachable_pools[$_p]'
		else
			_unreachable_pools[$_p]=1
			echo "    con${_p}: UNREACHABLE after ${_max_ssh_retries} attempts -- will not dispatch"
		fi
	done

	# Pass 1b: scan pools outside the live set for running suites.
	# Prevents duplicate dispatch when multiple dispatchers coexist.
	local _all_known_pools="" _ours=""
	_all_known_pools=$(_all_pool_numbers "$_RUN_DIR/pools.conf") || _all_known_pools=""
	_ours=$(_dispatch_pool_list)
	for _p in $_all_known_pools; do
		local _is_cli_pool=""
		for _cp in $_ours; do [ "$_cp" = "$_p" ] && _is_cli_pool=1 && break; done
		[ -n "$_is_cli_pool" ] && continue
		_export_pool_ssh_users "$_p"
		local sess_exists="" _attempt
		for _attempt in $(seq 1 $_max_ssh_retries); do
			sess_exists=$(_tmux_suite_running "$_p") || sess_exists=""
			[ -n "$sess_exists" ] && break
			if _ssh_con "$_p" "echo reachable" | grep -q reachable; then
				break
			fi
			[ "$_attempt" -lt "$_max_ssh_retries" ] && sleep 5
		done
		if [ "$sess_exists" = "yes" ]; then
			local suite=""
			suite=$(_ssh_con "$_p" "cat /tmp/e2e-last-suites") || suite=""
			if [ -n "$suite" ]; then
				_external_running[$suite]="$_p"
				echo "    con${_p}: $suite running (external pool -- will not duplicate)"
			fi
		fi
	done

	# Pass 2: detect completed suites (.rc files)
	for _p in $CLI_POOL_LIST; do
		_e2e_pool_in_service "$_p" || continue
		_export_pool_ssh_users "$_p"
		local rc_files=""
		rc_files=$(_ssh_con "$_p" "ls ${_RC_PREFIX}-*.rc") || rc_files=""
		if [ -n "$rc_files" ]; then
			while IFS= read -r rc_file; do
				[ -z "$rc_file" ] && continue
				local fname suite rc
				fname=$(basename "$rc_file" .rc)
				suite="${fname#${_rc_base}-}"
				if [ -n "${_running_suites[$suite]:-}" ]; then
					echo "    con${_p}: $suite .rc ignored (suite is running on another pool)"
					continue
				fi
				rc=$(_ssh_con "$_p" "cat '$rc_file'") || rc=""
				rc="${rc//[^0-9]/}"
				if [ -z "$rc" ]; then
					echo "    WARNING: con${_p}: $suite .rc exists but unreadable (permission denied?) -- recorded as exit=255" >&2
				fi
				_completed[$suite]="${rc:-255}"
				_result_pool[$suite]="$_p"
				echo "    con${_p}: $suite completed (exit=${_completed[$suite]})"
			done <<< "$rc_files"
		fi
	done
}

_is_running_on_external_pool() {
	local suite="$1"
	[ -n "${_external_running[$suite]:-}" ]
}

# Re-check pools that were unreachable at init time.  Called periodically from
# the main dispatch loop so recovered pools can rejoin the dispatch rotation.
_recheck_unreachable_pools() {
	[ ${#_unreachable_pools[@]} -eq 0 ] && return
	for _p in "${!_unreachable_pools[@]}"; do
		# Powering the VM back on is not enough. start puts the pool in service again.
		_e2e_pool_in_service "$_p" || continue
		_export_pool_ssh_users "$_p"
		if _ssh_con "$_p" "echo reachable" | grep -q reachable; then
			local sess_exists=""
			sess_exists=$(_tmux_suite_running "$_p") || sess_exists=""
			if [ "$sess_exists" = "yes" ]; then
				local suite=""
				suite=$(_ssh_con "$_p" "cat /tmp/e2e-last-suites") || suite=""
				if [ -n "$suite" ]; then
					_busy_pools[$_p]="$suite"
					_result_pool[$suite]="$_p"
					printf "  [%s] RECOVERED: con%s now reachable -- running %s\n" "$(date '+%H:%M:%S')" "$_p" "$suite"
				fi
			else
				printf "  [%s] RECOVERED: con%s now reachable -- idle\n" "$(date '+%H:%M:%S')" "$_p"
			fi
			unset '_unreachable_pools[$_p]'
		fi
	done
}

_refresh_external_running() {
	local _all_known_pools=""
	_all_known_pools=$(_all_pool_numbers "$_RUN_DIR/pools.conf") || return 0
	local -A _new_ext=()
	for _p in $_all_known_pools; do
		local _is_cli_pool=""
		for _cp in $(_dispatch_pool_list); do [ "$_cp" = "$_p" ] && _is_cli_pool=1 && break; done
		[ -n "$_is_cli_pool" ] && continue
		_export_pool_ssh_users "$_p"
		local sess_exists=""
		sess_exists=$(_tmux_suite_running "$_p") || sess_exists=""
		if [ "$sess_exists" = "yes" ]; then
			local suite=""
			suite=$(_ssh_con "$_p" "cat /tmp/e2e-last-suites") || suite=""
			[ -n "$suite" ] && _new_ext[$suite]="$_p"
		fi
	done
	_external_running=()
	for _s in "${!_new_ext[@]}"; do _external_running[$_s]="${_new_ext[$_s]}"; done
}

# --- Force-clean helpers (--fresh / --force) -----------------------------------

_force_clean_all() {
	echo "  --force: wiping all suite state on all pools ..."
	for _p in $CLI_POOL_LIST; do
		_export_pool_ssh_users "$_p"
		_tmux_kill_session "$_p"
		_ssh_con "$_p" "sudo rm -f ${_RC_PREFIX}-*.rc ${_RC_PREFIX}-*.lock /tmp/e2e-paused-*"
		_process_pool_cleanup_files "$_p"
		echo "    con${_p}: cleaned"
	done
	_completed=()
	_busy_pools=()
}

_force_clean_pool() {
	local pool_num="$1"
	_export_pool_ssh_users "$pool_num"
	echo "  --force: wiping suite state on con${pool_num} ..."
	_tmux_kill_session "$pool_num"
	_ssh_con "$pool_num" "sudo rm -f ${_RC_PREFIX}-*.rc ${_RC_PREFIX}-*.lock /tmp/e2e-paused-*"
	_process_pool_cleanup_files "$pool_num"
	local suite_on_pool="${_busy_pools[$pool_num]:-}"
	[ -n "$suite_on_pool" ] && unset '_busy_pools[$pool_num]'
	for s in "${!_completed[@]}"; do
		if [ "${_result_pool[$s]:-}" = "$pool_num" ]; then
			unset '_completed[$s]'
			unset '_result_pool[$s]'
		fi
	done
	echo "    con${pool_num}: cleaned"
}

_force_clean_suite() {
	local _raw="$1"
	local _suite_list=()
	IFS=',' read -ra _suite_list <<< "$_raw"

	echo "  --force: wiping state for suite '$_raw' ..."
	for _p in $CLI_POOL_LIST; do
		_export_pool_ssh_users "$_p"
		for suite in "${_suite_list[@]}"; do
			_ssh_con "$_p" "
				running=\$(cat /tmp/e2e-last-suites) || running=''
				if [ \"\$running\" = '$suite' ]; then
					tmux kill-session -t '$_TMUX_SESSION' 2>/dev/null || true
					_su=\$(cat /tmp/e2e-suite-user 2>/dev/null) || true
					if [ -n \"\$_su\" ] && [ \"\$_su\" != \"\$(whoami)\" ]; then
						sudo -u \"\$_su\" tmux kill-session -t '$_TMUX_SESSION' 2>/dev/null || true
					fi
				fi
				sudo rm -f '${_RC_PREFIX}-${suite}.rc' '${_RC_PREFIX}-${suite}.lock' '/tmp/e2e-paused-${suite}'
			"
		done
		local _dominated=""
		if [ -n "${_busy_pools[$_p]:-}" ]; then
			for suite in "${_suite_list[@]}"; do
				[ "${_busy_pools[$_p]}" = "$suite" ] && _dominated=1 && break
			done
		fi
		if [ -n "${_busy_pools[$_p]:-}" ] && [ -z "$_dominated" ]; then
			echo "    Skipping con${_p}: running ${_busy_pools[$_p]}"
			continue
		fi
		_process_pool_cleanup_files "$_p"
	done
	for suite in "${_suite_list[@]}"; do
		unset '_completed[$suite]'
		for _p in "${!_busy_pools[@]}"; do
			[ "${_busy_pools[$_p]}" = "$suite" ] && unset '_busy_pools[$_p]'
		done
	done
	echo "    $_raw: cleaned"
}

# --- Recent pass/fail, used only to order a full-suite queue ------------------
# Bastion-local. Missing or unreadable: the queue keeps its existing order.
# Lines older than four days are dropped on write and ignored on read.

_E2E_SUITE_HISTORY_SECS=$(( 4 * 24 * 60 * 60 ))

_e2e_history_path() {
	printf '%s\n' "${E2E_SUITE_HISTORY:-$HOME/.aba/e2e-suite-history}"
}

# Append one result and drop lines older than four days.
# Usage: _e2e_history_record <suite> <rc>
_e2e_history_record() {
	local suite="$1" rc="$2"
	local path now outcome dir tmp cutoff

	[[ "$suite" =~ ^[A-Za-z0-9._-]+$ ]] || return 0
	path=$(_e2e_history_path)
	dir=$(dirname "$path")
	mkdir -p "$dir" 2>/dev/null || return 0
	now=$(date +%s) || return 0
	if [ "$rc" -eq 0 ]; then
		outcome=pass
	else
		outcome=fail
	fi
	cutoff=$(( now - _E2E_SUITE_HISTORY_SECS ))
	tmp=$(mktemp "$dir/.e2e-suite-history.XXXXXX") || return 0
	{
		if [ -f "$path" ]; then
			awk -v cut="$cutoff" 'NF >= 3 && $1+0 >= cut { print }' "$path"
		fi
		printf '%s %s %s\n' "$now" "$suite" "$outcome"
	} > "$tmp" && mv -f "$tmp" "$path" || rm -f "$tmp"
	return 0
}

# Print suite names: recent failures first (more failures ahead), names with
# no history in their input order, then suites that only passed. The last
# group is shuffled so one green suite is not pinned to pool 1.
# Usage: _e2e_order_by_history name [name...]
_e2e_order_by_history() {
	local path now cutoff epoch suite outcome name f ran
	local -a in=("$@") front=() mid=() back=() ordered=()
	local -A fails=() runs=()

	if [ ${#in[@]} -eq 0 ]; then
		return 0
	fi
	path=$(_e2e_history_path)
	# A missing file, a directory, or an unreadable path is "no history".
	if [ ! -f "$path" ] || [ ! -r "$path" ]; then
		printf '%s\n' "${in[@]}"
		return 0
	fi
	now=$(date +%s) || { printf '%s\n' "${in[@]}"; return 0; }
	cutoff=$(( now - _E2E_SUITE_HISTORY_SECS ))
	while read -r epoch suite outcome; do
		[[ "$epoch" =~ ^[0-9]+$ ]] || continue
		[ "$epoch" -ge "$cutoff" ] || continue
		[[ "$suite" =~ ^[A-Za-z0-9._-]+$ ]] || continue
		case "$outcome" in
			pass) runs[$suite]=$(( ${runs[$suite]:-0} + 1 )) ;;
			fail)
				fails[$suite]=$(( ${fails[$suite]:-0} + 1 ))
				runs[$suite]=$(( ${runs[$suite]:-0} + 1 ))
				;;
		esac
	done < "$path"

	for name in "${in[@]}"; do
		f=${fails[$name]:-0}
		ran=${runs[$name]:-0}
		if [ "$f" -gt 0 ]; then
			front+=("$name")
		elif [ "$ran" -gt 0 ]; then
			back+=("$name")
		else
			mid+=("$name")
		fi
	done

	if [ ${#front[@]} -gt 1 ]; then
		local -a sorted=()
		local i=0
		while IFS= read -r name; do
			[ -n "$name" ] || continue
			sorted+=("$name")
		done < <(
			i=0
			for name in "${front[@]}"; do
				printf '%05d %05d %s\n' $(( 100000 - ${fails[$name]:-0} )) "$i" "$name"
				i=$(( i + 1 ))
			done | sort -s -k1,1n -k2,2n | cut -d' ' -f3-
		)
		[ ${#sorted[@]} -eq ${#front[@]} ] && front=("${sorted[@]}")
	fi

	if [ ${#back[@]} -gt 1 ]; then
		local -a shuffled=()
		while IFS= read -r name; do
			[ -n "$name" ] || continue
			shuffled+=("$name")
		done < <(printf '%s\n' "${back[@]}" | shuf)
		[ ${#shuffled[@]} -eq ${#back[@]} ] && back=("${shuffled[@]}")
	fi

	[ ${#front[@]} -gt 0 ] && ordered+=("${front[@]}")
	[ ${#mid[@]} -gt 0 ] && ordered+=("${mid[@]}")
	[ ${#back[@]} -gt 0 ] && ordered+=("${back[@]}")
	printf '%s\n' "${ordered[@]}"
}

# --- Build work queue from suites_to_run minus completed/running --------------

# Suites listed in /tmp/e2e-suite-hold.txt, one name per line, are not queued
# and are not started. Used while a lab host they need is down.
_e2e_suite_held() {
	local suite="$1"
	[ -f /tmp/e2e-suite-hold.txt ] || return 1
	grep -q -x -F -- "$suite" /tmp/e2e-suite-hold.txt
}

_build_work_queue() {
	_work_queue=()
	local _pending=() suite running _p
	for suite in "${suites_to_run[@]}"; do
		if _e2e_suite_held "$suite"; then
			echo "  HOLD: $suite (kept out of the queue)"
			continue
		fi
		[ -n "${_completed[$suite]:-}" ] && continue
		running=""
		for _p in "${!_busy_pools[@]}"; do
			[ "${_busy_pools[$_p]}" = "$suite" ] && running=1 && break
		done
		[ -n "$running" ] && continue
		_pending+=("$suite")
	done

	# Full-suite runs only. A named list and --resume keep the given order.
	# If the history sort drops a name, keep the unsorted queue.
	if [ -n "${CLI_ALL:-}" ] && [ ${#_pending[@]} -gt 1 ]; then
		local _ordered=() _name
		while IFS= read -r _name; do
			[ -n "$_name" ] || continue
			_ordered+=("$_name")
		done < <(_e2e_order_by_history "${_pending[@]}")
		if [ ${#_ordered[@]} -eq ${#_pending[@]} ]; then
			if [ "${_ordered[*]}" != "${_pending[*]}" ]; then
				echo "  Queue (last 4 days): ${_ordered[*]}"
			fi
			_pending=("${_ordered[@]}")
		fi
	fi
	[ ${#_pending[@]} -gt 0 ] && _work_queue=("${_pending[@]}")
}

# --loop: when the queue drains, immediately feed the next batch onto free pools.
# Do NOT wait for in-flight suites -- that left pools idle at the end of every round.
# Requires: _original_suites, _round (set by run.sh).
_loop_refill_queue() {
	[ -n "${CLI_LOOP:-}" ] || return 1
	[ ${#_original_suites[@]} -gt 0 ] || return 1

	# Quiet no-op if every original suite is still in-flight (e.g. --loop -s one-suite
	# with free pools waiting). Must not bump _round or notify on every poll tick.
	local _suite _bp _running _avail=0
	for _suite in "${_original_suites[@]}"; do
		_running=""
		for _bp in "${!_busy_pools[@]}"; do
			[ "${_busy_pools[$_bp]}" = "$_suite" ] && _running=1 && break
		done
		[ -z "$_running" ] && _avail=$(( _avail + 1 ))
	done
	if [ "$_avail" -eq 0 ]; then
		return 1
	fi

	local _n_ok=0 _n_fail=0 _n_skip=0 _rs
	for _rs in "${!_results[@]}"; do
		case "${_results[$_rs]}" in
			0) _n_ok=$(( _n_ok + 1 )) ;;
			3) _n_skip=$(( _n_skip + 1 )) ;;
			*) _n_fail=$(( _n_fail + 1 )) ;;
		esac
	done

	echo ""
	_print_box "1;46;97" "■  ROUND $_round DRAINED: ${_n_ok} pass, ${_n_fail} fail, ${_n_skip} skip -- refilling free pools  ($(date '+%H:%M'))"

	if [ -n "${NOTIFY_CMD:-}" ] && [ -x "${NOTIFY_CMD%% *}" ]; then
		local _busy_n=${#_busy_pools[@]}
		$NOTIFY_CMD "[e2e] Round $_round drained: ${_n_ok} pass, ${_n_fail} fail, ${_n_skip} skip. Refilling (${_busy_n} still in-flight). Starting round $(( _round + 1 ))." < /dev/null >/dev/null &
	fi

	# Drop completed-state for suites that are not still running so "already passed"
	# skip does not block the next batch. Leave in-flight suites alone.
	# Copy keys first -- unsetting while iterating "${!_results[@]}" can skip entries.
	local _result_keys=("${!_results[@]}")
	for _rs in "${_result_keys[@]}"; do
		local _still_busy=""
		for _bp in "${!_busy_pools[@]}"; do
			[ "${_busy_pools[$_bp]}" = "$_rs" ] && _still_busy=1 && break
		done
		[ -n "$_still_busy" ] && continue
		unset '_results[$_rs]'
		unset '_result_pool[$_rs]'
		unset '_retried[$_rs]'
		unset '_completed[$_rs]'
	done

	suites_to_run=("${_original_suites[@]}")
	if [ ${#suites_to_run[@]} -gt 1 ]; then
		readarray -t suites_to_run < <(printf '%s\n' "${suites_to_run[@]}" | shuf)
	fi

	# Build a fresh queue (excludes suites currently on a busy pool)
	_build_work_queue
	_queue_idx=0

	# Should not happen after _avail check; keep as safety.
	if [ ${#_work_queue[@]} -eq 0 ]; then
		printf "  [%s] LOOP: refill aborted -- queue empty after build\n" "$(date '+%H:%M:%S')"
		return 1
	fi

	_round=$(( _round + 1 ))
	echo ""
	_print_box "1;44;97" "■  ROUND $_round FEED  ($(date '+%H:%M'))"
	echo ""

	printf "  [%s] LOOP: queued %d suite(s) for free pools (in-flight suites excluded)\n" \
		"$(date '+%H:%M:%S')" "${#_work_queue[@]}"
	return 0
}

# --- Write dispatch state file for read-only commands -------------------------

_write_dispatch_state() {
	{
		echo "REQUESTED=${_work_queue[*]:-}"
		echo "QUEUED_IDX=$_queue_idx"
		echo "QUEUED_TOTAL=${#_work_queue[@]}"
		local _q_remaining=()
		for (( _qi=_queue_idx; _qi<${#_work_queue[@]}; _qi++ )); do
			_q_remaining+=("${_work_queue[$_qi]}")
		done
		echo "PENDING=${_q_remaining[*]:-}"
		local _bp_str=""
		for _bp in "${!_busy_pools[@]}"; do
			_bp_str+="${_busy_pools[$_bp]} "
		done
		echo "RUNNING=${_bp_str% }"
		echo "DONE=${#_results[@]}"
		local _done_str=""
		for _ds in "${!_results[@]}"; do
			_done_str+="${_ds}:${_results[$_ds]}@${_result_pool[$_ds]:-?} "
		done
		echo "DONE_LIST=${_done_str% }"
	} > "$E2E_DISPATCH_STATE"
}

# --- Periodic status notification ---------------------------------------------

_notify_periodic_status() {
	[ -n "${NOTIFY_CMD:-}" ] && [ -x "${NOTIFY_CMD%% *}" ] || return 0
	local _now_s=$SECONDS
	[ $(( _now_s - _last_status_notify_s )) -ge $_NOTIFY_STATUS_INTERVAL ] || return 0
	_last_status_notify_s=$_now_s

	local _n_ok=0 _n_fail=0 _n_skip=0
	local _notify_body=""

	# Build set of suites being retried (running or re-queued)
	local -A _retrying=()
	for _ns in "${!_busy_pools[@]}"; do
		_retrying[${_busy_pools[$_ns]}]=1
	done
	for (( _qi=_queue_idx; _qi<${#_work_queue[@]}; _qi++ )); do
		_retrying[${_work_queue[$_qi]}]=1
	done

	# Show running suites with PAUSED detection (file-based, avoids tmux 3.3a crash on RHEL 10)
	for _ns in "${!_busy_pools[@]}"; do
		_export_pool_ssh_users "$_ns"
		local _pool_state="RUNNING"
		local _paused_check=""
		_paused_check=$(_ssh_con "$_ns" "[ -f '/tmp/e2e-paused-${_busy_pools[$_ns]}' ] && echo yes") || _paused_check=""
		[ "$_paused_check" = "yes" ] && _pool_state="PAUSED"
		_notify_body+="  con${_ns}: ${_busy_pools[$_ns]} ${_pool_state}
"
	done

	# Show completed results; mark stale FAILs that are being retried
	for _ns in "${!_results[@]}"; do
		local _nrc="${_results[$_ns]}"
		local _np="${_result_pool[$_ns]:-?}"
		if [ "$_nrc" -eq 0 ]; then
			_notify_body+="  con${_np}: ${_ns} PASS
"
			_n_ok=$(( _n_ok + 1 ))
		elif [ "$_nrc" -eq 3 ]; then
			_notify_body+="  con${_np}: ${_ns} SKIP
"
			_n_skip=$(( _n_skip + 1 ))
		elif [ -n "${_retrying[$_ns]:-}" ]; then
			_notify_body+="  con${_np}: ${_ns} FAIL(${_nrc})→retry
"
			_n_fail=$(( _n_fail + 1 ))
		else
			_notify_body+="  con${_np}: ${_ns} FAIL(${_nrc})
"
			_n_fail=$(( _n_fail + 1 ))
		fi
	done
	local _q_left=$(( ${#_work_queue[@]} - _queue_idx ))
	local _hdr="[e2e $(date '+%H:%M:%S')] ${#_results[@]} done (${_n_ok}ok ${_n_fail}fail"
	[ "$_n_skip" -gt 0 ] && _hdr+=" ${_n_skip}skip"
	_hdr+="), ${#_busy_pools[@]} running"
	[ "$_q_left" -gt 0 ] && _hdr+=", ${_q_left} queued"
	$NOTIFY_CMD "${_hdr}
${_notify_body}" < /dev/null >/dev/null &
}

# --- Print final summary ------------------------------------------------------

_print_final_summary() {
	echo ""
	echo "  Collecting final logs ..."

	declare -A _pools_used=()
	for s in "${!_result_pool[@]}"; do
		_pools_used[${_result_pool[$s]}]=1
	done

	for _p in "${!_pools_used[@]}"; do
		_collect_pool_logs "$_p" && echo "    Pool $_p: logs collected" || echo "    Pool $_p: WARNING: log collection failed"
	done

	echo ""
	_print_box "1;44;97" "■  FINAL SUMMARY"

	local _total=0 _passed=0 _failed=0 _skipped=0 _infra=0

	for suite in "${suites_to_run[@]}"; do
		local rc="${_results[$suite]:-}"
		local pool="${_result_pool[$suite]:-?}"
		_total=$(( _total + 1 ))

		if [ -z "$rc" ]; then
			# No result at all -- check if it was an unresolved infra failure
			if [ -n "${_bad_pools_map[$suite]:-}" ]; then
				printf "  \033[1;35mINFRA\033[0m %-35s (failed on pools:%s)\n" "$suite" "${_bad_pools_map[$suite]}"
				_infra=$(( _infra + 1 ))
			else
				printf "  \033[1;33m????\033[0m  %-35s pool %-2s (no result)\n" "$suite" "$pool"
			fi
			_overall_rc=1
		elif [ "$rc" -eq 0 ]; then
			printf "  \033[1;32mPASS\033[0m  %-35s pool %-2s\n" "$suite" "$pool"
			_passed=$(( _passed + 1 ))
		elif [ "$rc" -eq 3 ]; then
			printf "  \033[1;33mSKIP\033[0m  %-35s pool %-2s\n" "$suite" "$pool"
			_skipped=$(( _skipped + 1 ))
		else
			printf "  \033[1;31mFAIL\033[0m  %-35s pool %-2s (exit=%s)\n" "$suite" "$pool" "$rc"
			_failed=$(( _failed + 1 ))
			_overall_rc=1
		fi
	done

	echo ""
	local _summary="  Total: $_total  Passed: $_passed  Failed: $_failed  Skipped: $_skipped"
	[ "$_infra" -gt 0 ] && _summary+="  Infra: $_infra"
	echo "$_summary"
	echo "  Logs: $_RUN_DIR/logs/"

	if [ -n "${NOTIFY_CMD:-}" ] && [ -x "${NOTIFY_CMD%% *}" ]; then
		local _done_detail=""
		for _ds in "${suites_to_run[@]}"; do
			local _drc="${_results[$_ds]:-}"
			local _dp="${_result_pool[$_ds]:-?}"
			if [ -z "$_drc" ]; then
				_done_detail+="  ???? $_ds (pool $_dp)
"
			elif [ "$_drc" -eq 0 ]; then
				_done_detail+="  PASS $_ds (pool $_dp)
"
			elif [ "$_drc" -eq 3 ]; then
				_done_detail+="  SKIP $_ds (pool $_dp)
"
			else
				_done_detail+="  FAIL $_ds (pool $_dp, exit=$_drc)
"
			fi
		done
		local _notify_hdr="[e2e] ALL DONE: ${_passed} passed, ${_failed} failed, ${_skipped} skipped"
		[ "$_infra" -gt 0 ] && _notify_hdr+=", ${_infra} infra"
		_notify_hdr+=" (of ${_total})"
		$NOTIFY_CMD "${_notify_hdr}
${_done_detail}Finished: $(date '+%Y-%m-%d %H:%M')" < /dev/null >/dev/null
	fi
}

# --- Main dispatch loop -------------------------------------------------------
# Caller must set up: _work_queue, _queue_idx, _busy_pools, _results,
# _result_pool, _retried, _pool_dead_count, _unreachable_pools, _external_running,
# _pool_os_map, suites_to_run, _MAX_RETRIES, _DEAD_THRESHOLD, _POLL_MIN, _POLL_MAX

_dispatch_loop() {
	local _poll_interval=$_POLL_MIN

	while [ $_queue_idx -lt ${#_work_queue[@]} ] || [ ${#_busy_pools[@]} -gt 0 ] || [ ${#_unreachable_pools[@]} -gt 0 ]; do

		_state_changed=""
		for _p in "${!_busy_pools[@]}"; do
			local_suite="${_busy_pools[$_p]}"
			rc=$(_check_pool "$_p" "$local_suite")
			# Hung detection runs in parent shell so _hung_notified persists
			[ -z "$rc" ] && { unset '_pool_dead_count[$_p]'; _check_hung "$_p" "$local_suite"; }
			if [ -n "$rc" ]; then
				# rc=255 (no .rc file + no tmux session) can be a false positive from
				# transient SSH failures.  Require _DEAD_THRESHOLD consecutive 255s
				# before accepting it; any other rc is trusted immediately.
				if [ "$rc" = "255" ]; then
					_pool_dead_count[$_p]=$(( ${_pool_dead_count[$_p]:-0} + 1 ))
					if [ "${_pool_dead_count[$_p]}" -lt "$_DEAD_THRESHOLD" ]; then
						echo "  DIAG: pool $_p dead-count ${_pool_dead_count[$_p]}/$_DEAD_THRESHOLD -- not killing yet" >&2
						continue
					fi
					echo "  DIAG: pool $_p dead-count ${_pool_dead_count[$_p]} >= $_DEAD_THRESHOLD -- accepting rc=255" >&2
				fi
				unset '_pool_dead_count[$_p]'
				_record_result "$local_suite" "$rc"
				_collect_pool_logs "$_p"
				_tmux_kill_session "$_p"
				unset '_busy_pools[$_p]'
				_state_changed=1
			fi
		done

		# Force-rerun: clear suites from _results so they can be re-dispatched.
		# Written by `reschedule` CLI; processed before inject queue so the
		# subsequent inject won't skip the suite as "already passed".
		if [ -f "$E2E_FORCE_RERUN" ] && [ -s "$E2E_FORCE_RERUN" ]; then
			mv "$E2E_FORCE_RERUN" "${E2E_FORCE_RERUN}.processing" || true
		fi
		if [ -f "${E2E_FORCE_RERUN}.processing" ]; then
			while IFS= read -r _rr_suite; do
				[ -z "$_rr_suite" ] && continue
				if [ -n "${_results[$_rr_suite]:-}" ]; then
					_old_rc="${_results[$_rr_suite]}"
					unset '_results[$_rr_suite]'
					printf "  [%s] RERUN: %s cleared from results (was exit=%s)\n" "$(date '+%H:%M:%S')" "$_rr_suite" "$_old_rc"
				fi
			done < "${E2E_FORCE_RERUN}.processing"
			rm -f "${E2E_FORCE_RERUN}.processing"
		fi

		# Inject queue (from reschedule) -- atomic: mv then read to avoid race with writer
		if [ -f "$E2E_INJECT_QUEUE" ] && [ -s "$E2E_INJECT_QUEUE" ]; then
			mv "$E2E_INJECT_QUEUE" "${E2E_INJECT_QUEUE}.processing" || true
		fi
		if [ -f "${E2E_INJECT_QUEUE}.processing" ]; then
			_inj_count=0
			while IFS= read -r _inj_suite; do
				[ -z "$_inj_suite" ] && continue
				if _e2e_suite_held "$_inj_suite"; then
					printf "  [%s] HOLD: %s (not queued)\n" "$(date '+%H:%M:%S')" "$_inj_suite"
					continue
				fi
				# Skip if already completed with PASS (exit=0)
				if [ "${_results[$_inj_suite]:-}" = "0" ]; then
					printf "  [%s] SKIPPED: %s (already passed)\n" "$(date '+%H:%M:%S')" "$_inj_suite"; continue
				fi
				_already_running=""
				for _bp in "${!_busy_pools[@]}"; do
					[ "${_busy_pools[$_bp]}" = "$_inj_suite" ] && _already_running=1 && break
				done
				[ -z "$_already_running" ] && _is_running_on_external_pool "$_inj_suite" && _already_running=1
				[ -n "$_already_running" ] && { printf "  [%s] SKIPPED: %s (running)\n" "$(date '+%H:%M:%S')" "$_inj_suite"; continue; }
				_already_queued=""
				for (( _qi=_queue_idx; _qi<${#_work_queue[@]}; _qi++ )); do
					[ "${_work_queue[$_qi]}" = "$_inj_suite" ] && _already_queued=1 && break
				done
				# Already pending: pull it out and put it next. Skipping left
				# reschedule as a no-op when the suite was already queued.
				if [ -n "$_already_queued" ]; then
					_wq_kept=()
					_inj_qi=0
					while [ "$_inj_qi" -lt "${#_work_queue[@]}" ]; do
						if [ "$_inj_qi" -ge "$_queue_idx" ] && [ "${_work_queue[$_inj_qi]}" = "$_inj_suite" ]; then
							_inj_qi=$(( _inj_qi + 1 ))
							continue
						fi
						_wq_kept+=("${_work_queue[$_inj_qi]}")
						_inj_qi=$(( _inj_qi + 1 ))
					done
					_work_queue=("${_wq_kept[@]}")
				fi
				# Front of the not-yet-dispatched queue. run.sh prepends the
				# inject file for this reason; appending left the suite behind
				# whatever was already pending.
				_wq_new=()
				_inj_qi=0
				while [ "$_inj_qi" -lt "$_queue_idx" ] && [ "$_inj_qi" -lt "${#_work_queue[@]}" ]; do
					_wq_new+=("${_work_queue[$_inj_qi]}")
					_inj_qi=$(( _inj_qi + 1 ))
				done
				_wq_new+=("$_inj_suite")
				while [ "$_inj_qi" -lt "${#_work_queue[@]}" ]; do
					_wq_new+=("${_work_queue[$_inj_qi]}")
					_inj_qi=$(( _inj_qi + 1 ))
				done
				_work_queue=("${_wq_new[@]}")
				_in_suites=""
				for _es in "${suites_to_run[@]}"; do
					[ "$_es" = "$_inj_suite" ] && _in_suites=1 && break
				done
				[ -z "$_in_suites" ] && suites_to_run+=("$_inj_suite")
				_inj_count=$(( _inj_count + 1 ))
				if [ -n "$_already_queued" ]; then
					printf "  [%s] MOVED: %s (front of queue)\n" "$(date '+%H:%M:%S')" "$_inj_suite"
				else
					printf "  [%s] INJECTED: %s (front of queue)\n" "$(date '+%H:%M:%S')" "$_inj_suite"
				fi
			done < "${E2E_INJECT_QUEUE}.processing"
			rm -f "${E2E_INJECT_QUEUE}.processing"
			if [ "$_inj_count" -gt 0 ] && [ -n "${NOTIFY_CMD:-}" ] && [ -x "${NOTIFY_CMD%% *}" ]; then
				$NOTIFY_CMD "[e2e] RESCHEDULE: ${_inj_count} suite(s) injected" < /dev/null >/dev/null
			fi
		fi

		# Forced dispatch pickup
		if [ -f "$E2E_FORCED_DISPATCH" ] && [ -s "$E2E_FORCED_DISPATCH" ]; then
			while IFS=' ' read -r _fd_pool _fd_suite; do
				[ -z "$_fd_pool" ] && continue
				_busy_pools[$_fd_pool]="$_fd_suite"; _result_pool[$_fd_suite]="$_fd_pool"
				printf "  [%s] EXTERNAL: %s -> pool %s\n" "$(date '+%H:%M:%S')" "$_fd_suite" "$_fd_pool"
			done < "$E2E_FORCED_DISPATCH"
			> "$E2E_FORCED_DISPATCH"
		fi

		# --loop: queue drained but a pool is free → refill now (do not wait for in-flight)
		if [ -n "${CLI_LOOP:-}" ] && [ $_queue_idx -ge ${#_work_queue[@]} ]; then
			if _find_free_pool >/dev/null; then
				if _loop_refill_queue; then
					_state_changed=1
				fi
			fi
		fi

		# Dispatch to free pools
		while [ $_queue_idx -lt ${#_work_queue[@]} ]; do
			free=$(_find_free_pool) || break
			suite="${_work_queue[$_queue_idx]}"
			if _e2e_suite_held "$suite"; then
				printf "  [%s] HOLD: %s (not running)\n" "$(date '+%H:%M:%S')" "$suite"
				_results[$suite]=3
				_queue_idx=$(( _queue_idx + 1 ))
				continue
			fi
			# Skip suites already completed with PASS
			if [ "${_results[$suite]:-}" = "0" ]; then
				printf "  [%s] SKIP: %s (already passed)\n" "$(date '+%H:%M:%S')" "$suite"
				_queue_idx=$(( _queue_idx + 1 )); continue
			fi
			_dup=""
			for _dp in "${!_busy_pools[@]}"; do
				[ "${_busy_pools[$_dp]}" = "$suite" ] && _dup=1 && break
			done
			if [ -z "$_dup" ] && _is_running_on_external_pool "$suite"; then
				_dup=1; _dp="${_external_running[$suite]}"
			fi
			if [ -n "$_dup" ]; then
				printf "  [%s] DEFER: %s (running on pool %s)\n" "$(date '+%H:%M:%S')" "$suite" "$_dp"
				_queue_idx=$(( _queue_idx + 1 )); continue
			fi
			_dispatch_suite "$free" "$suite" || _record_result "$suite" "99"
			_queue_idx=$(( _queue_idx + 1 ))
			_state_changed=1
		done

		# Inline retry -- only check for free pools if there are failed suites to retry
		_has_retryable=""
		if [ $_queue_idx -ge ${#_work_queue[@]} ]; then
			for _rs in "${!_results[@]}"; do
				_rrc="${_results[$_rs]}"
				if [ "$_rrc" -ne 0 ] && [ "$_rrc" -ne 3 ] && ! _e2e_suite_held "$_rs" && [ "${_retried[$_rs]:-0}" -lt "$_MAX_RETRIES" ]; then
					_has_retryable=1; break
				fi
			done
		fi
		if [ -n "$_has_retryable" ] && _find_free_pool >/dev/null; then
			_retry_added=0
			_retry_names=""
			for _rs in "${!_results[@]}"; do
				_rrc="${_results[$_rs]}"
				if [ "$_rrc" -ne 0 ] && [ "$_rrc" -ne 3 ] && ! _e2e_suite_held "$_rs" && [ "${_retried[$_rs]:-0}" -lt "$_MAX_RETRIES" ]; then
					_retried[$_rs]=$(( ${_retried[$_rs]:-0} + 1 ))
					_rp="${_result_pool[$_rs]:-}"
					if [ -n "$_rp" ]; then
						_export_pool_ssh_users "$_rp"
						_ssh_con "$_rp" "sudo rm -f '${_RC_PREFIX}-${_rs}.rc'"
					fi
					unset '_results[$_rs]'; _work_queue+=("$_rs")
					printf "  [%s] RETRY %d/%d: %s (was exit=%s)\n" "$(date '+%H:%M:%S')" "${_retried[$_rs]}" "$_MAX_RETRIES" "$_rs" "$_rrc"
					_retry_names="${_retry_names:+$_retry_names, }$_rs"
					_retry_added=$(( _retry_added + 1 ))
				fi
			done
			if [ "$_retry_added" -gt 0 ]; then
				[ -n "${NOTIFY_CMD:-}" ] && [ -x "${NOTIFY_CMD%% *}" ] && $NOTIFY_CMD "[e2e] RETRY: ${_retry_names} (${_retry_added} re-queued)" < /dev/null >/dev/null
				while [ $_queue_idx -lt ${#_work_queue[@]} ]; do
					free=$(_find_free_pool) || break
					suite="${_work_queue[$_queue_idx]}"
					if _e2e_suite_held "$suite"; then
						printf "  [%s] HOLD: %s (not running)\n" "$(date '+%H:%M:%S')" "$suite"
						_results[$suite]=3
						_queue_idx=$(( _queue_idx + 1 ))
						continue
					fi
					_dup=""
					for _dp in "${!_busy_pools[@]}"; do
						[ "${_busy_pools[$_dp]}" = "$suite" ] && _dup=1 && break
					done
					if [ -z "$_dup" ] && _is_running_on_external_pool "$suite"; then
						_dup=1; _dp="${_external_running[$suite]}"
					fi
					if [ -n "$_dup" ]; then
						printf "  [%s] DEFER: %s (running on pool %s)\n" "$(date '+%H:%M:%S')" "$suite" "$_dp"
						_queue_idx=$(( _queue_idx + 1 )); continue
					fi
					_dispatch_suite "$free" "$suite" || _record_result "$suite" "99"
					_queue_idx=$(( _queue_idx + 1 ))
				done
			fi
		fi

		_write_dispatch_state
		_notify_periodic_status

		_queued_remaining=$(( ${#_work_queue[@]} - _queue_idx ))
		if [ ${#_busy_pools[@]} -gt 0 ]; then
			_status_line="${#_results[@]}d ${#_busy_pools[@]}r ${_queued_remaining}q"
			for _p in "${!_busy_pools[@]}"; do _status_line+=" con${_p}:${_busy_pools[$_p]}"; done
			for (( _qi=_queue_idx; _qi<${#_work_queue[@]}; _qi++ )); do _status_line+=" q:${_work_queue[$_qi]}"; done
			if [ "${_status_line}" != "${_prev_status:-}" ]; then
				printf "  [%s] %d done, %d running" "$(date '+%H:%M:%S')" "${#_results[@]}" "${#_busy_pools[@]}"
				[ "$_queued_remaining" -gt 0 ] && printf ", %d queued" "$_queued_remaining"
				printf " |"; for _p in "${!_busy_pools[@]}"; do printf " con%s:%s" "$_p" "${_busy_pools[$_p]}"; done
				if [ "$_queued_remaining" -gt 0 ]; then
					printf " ||"; for (( _qi=_queue_idx; _qi<${#_work_queue[@]}; _qi++ )); do printf " %s" "${_work_queue[$_qi]}"; done
				fi
				echo ""; _prev_status="$_status_line"
			fi
		fi

		# Refresh external pool state every ~60s to detect new/finished external suites
		if [ $(( SECONDS - ${_last_ext_refresh:-0} )) -ge 60 ]; then
			_refresh_external_running
			_recheck_unreachable_pools
			_last_ext_refresh=$SECONDS
		fi

		# Auto-deploy: check on every poll, even when all pools are busy
		_auto_deploy_dev_branch

		# Adaptive polling: short interval after state changes, back off when idle
		if [ -n "$_state_changed" ]; then
			_poll_interval=$_POLL_MIN
		else
			_poll_interval=$(( _poll_interval * 2 ))
			[ "$_poll_interval" -gt "$_POLL_MAX" ] && _poll_interval=$_POLL_MAX
		fi
		sleep "$_poll_interval"
	done
}
