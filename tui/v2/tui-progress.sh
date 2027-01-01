#!/bin/bash
# tui-progress.sh — TUI progress dialog engine
#
# Provides _exec_with_progress() for running ABA commands with a
# dialog --mixedgauge progress display driven by FIFO events.
#
# Architecture:
#   Caller (tui-mirror.sh etc.)
#     → _exec_with_progress "aba -d mirror save" "Mirror Save"
#       → creates FIFO + input FIFO
#       → launches command in a real PTY (pty-run.py)
#       → main loop: drain FIFO → draw progress → auto-complete → handle prompts
#       → shows outcome dialog (success/error/abort)
#       → cleans up
#
# The command's scripts call aba_progress() (defined in include_all.sh)
# which writes structured events to the FIFO.  When ABA_PROGRESS_FIFO
# is unset (CLI mode), aba_progress() is a no-op — zero overhead.
#
# Sourced by abatui2.sh alongside tui-lib.sh.

# Guard against double-sourcing
[[ -n "${_TUI_PROGRESS_LOADED:-}" ]] && return 0
_TUI_PROGRESS_LOADED=1

# ============================================================
# Internal state — reset per workflow run
# ============================================================

declare -A _tp_status _tp_text _tp_real_done _tp_weight
declare -a _tp_order _tp_errors _tp_details _tp_nexts _tp_thens _tp_failed
_tp_prompt_msg=""
_tp_abort=""
_tp_aba_exited=0
_tp_exit_code=0
_tp_done=0
_tp_script_pid=""
_tp_tail_pid=""

# FIFOs and paths — set by _tp_init, cleaned by _tp_cleanup
_tp_tmpdir=""
_tp_progress_fifo=""
_tp_input_fifo=""
_tp_output_log=""

# Read one key from the controlling tty (not stdin).
# dialog redraws and TUI redirects can leave stdin unusable; keys from the
# real terminal / tmux pane still arrive on /dev/tty.
_tp_read_key() {
	IFS= read -rsn1 -t "$1" key < /dev/tty 2>/dev/null
}

# ============================================================
# Init / Cleanup
# ============================================================

_tp_init() {
	# Clean up stale temp dirs from previous crashed/interrupted runs
	local _stale
	for _stale in /tmp/aba-tui-progress.*/; do
		[ -d "$_stale" ] && rm -rf "$_stale" 2>/dev/null || true
	done

	_tp_tmpdir=$(mktemp -d /tmp/aba-tui-progress.XXXXXX)
	_tp_progress_fifo="$_tp_tmpdir/progress"
	_tp_input_fifo="$_tp_tmpdir/input"
	_tp_output_log="$_tp_tmpdir/output.log"

	mkfifo "$_tp_progress_fifo"
	mkfifo "$_tp_input_fifo"
	: > "$_tp_output_log"

	# Auto-allocate FDs to avoid collision with TUI (FD 5/6) and run_once (FD 9).
	# Read-write open prevents blocking on FIFO.
	exec {_tp_input_fd}<>"$_tp_input_fifo"
	exec {_tp_progress_fd}<>"$_tp_progress_fifo"
}

_tp_cleanup() {
	[ -n "${_tp_tail_pid:-}" ] && kill "$_tp_tail_pid" 2>/dev/null || true
	[ -n "${_tp_script_pid:-}" ] && kill "$_tp_script_pid" 2>/dev/null || true
	# Guard: only close FDs if the variable holds a valid number
	[[ "${_tp_progress_fd:-}" =~ ^[0-9]+$ ]] && exec {_tp_progress_fd}>&- 2>/dev/null || true
	[[ "${_tp_input_fd:-}" =~ ^[0-9]+$ ]] && exec {_tp_input_fd}>&- 2>/dev/null || true
	[ -n "${_tp_script_pid:-}" ] && wait "$_tp_script_pid" 2>/dev/null || true
	_tp_tail_pid=""
	_tp_script_pid=""
	rm -rf "${_tp_tmpdir:?}" 2>/dev/null || true
	rm -rf "$(dirname "${BASH_SOURCE[0]}")/__pycache__" 2>/dev/null || true
	_tp_tmpdir=""
}

_tp_reset_state() {
	_tp_status=()
	_tp_text=()
	_tp_real_done=()
	_tp_weight=()
	_tp_order=()
	_tp_errors=()
	_tp_details=()
	_tp_nexts=()
	_tp_thens=()
	_tp_failed=()
	_tp_prompt_msg=""
	_tp_abort=""
	_tp_aba_exited=0
	_tp_exit_code=0
	_tp_done=0
	_tp_less_hint_added=""
	# Drain any leftover FIFO data
	local _line
	while read -t 0.05 -r -u "$_tp_progress_fd" _line 2>/dev/null; do :; done
}

# ============================================================
# Event parsing — FIFO lines into bash arrays
# ============================================================

_tp_parse_event() {
	local _line="$1" event _tail id arg1
	[ -z "$_line" ] && return
	event=${_line%%|*}
	_tail=${_line#*|}
	id="" arg1=""
	if [ "$_tail" != "$_line" ]; then
		id=${_tail%%|*}
		[ "$id" != "$_tail" ] && arg1=${_tail#*|}
	fi
	case "$event" in
		PLAN)
			# Dedup: _tp_text[] is the "already planned" flag.
			# A PLAN can arrive AFTER START/DONE for the same ID (late PLAN).
			# This happens when Make runs a script before its plan target fires.
			# In that case, _tp_status[] is already set but _tp_text[] is empty.
			# We add to _tp_order and set _tp_text, but keep the existing status.
			if [ -z "${_tp_text[$id]:-}" ]; then
				# arg1 is "text" or "text|weight" — split on last |
				local _plan_text="${arg1%|*}" _plan_weight="${arg1##*|}"
				# If no weight field, text==weight (no | separator)
				if [ "$_plan_text" = "$_plan_weight" ]; then
					_plan_weight=1
				fi
				_tp_order+=("$id")
				_tp_text[$id]="$_plan_text"
				_tp_weight[$id]="$_plan_weight"
				# Only set initial N/A status if no START/DONE has arrived yet.
				# Use if/then — NOT "[ ] && cmd" which returns 1 under set -e.
				if [ -z "${_tp_status[$id]:-}" ]; then
					_tp_status[$id]="9"
				fi
			fi
			;;
		START)
			if [ "${_tp_status[$id]:-9}" != "0" ]; then
				_tp_status[$id]="77"
			fi
			_tp_real_done[$id]="started"
			# Catch missing PLAN declarations early — visible in debug logs (aba -D)
			if [ -z "${_tp_text[$id]:-}" ]; then
				aba_debug "Progress: START for unplanned step '$id' — add PLAN|$id to progress-plan.sh"
			fi
			;;
		DONE)        _tp_status[$id]="0"; _tp_real_done[$id]="done" ;;
		# Explicit no-op from the task. Same label as a step that never started,
		# but _tp_real_done keeps the final sweep from treating it as a missing event.
		NOOP)        _tp_status[$id]="6"; _tp_real_done[$id]="noop" ;;
		FAIL)        _tp_status[$id]="1"; _tp_real_done[$id]="fail"; _tp_failed+=("${_tp_text[$id]:-$id}") ;;
		ERROR)       _tp_errors+=("${arg1:-$id}") ;;
		DETAIL)      _tp_details+=("${arg1:-$id}") ;;
		NEXT)        _tp_nexts+=("${arg1:-$id}") ;;
		THEN)        _tp_thens+=("${arg1:-$id}") ;;
		ABORT)       _tp_abort="${arg1:-$id}" ;;
		PROMPT)      _tp_prompt_msg="${id}${arg1:+|$arg1}" ;;
		PROMPT_DONE) _tp_prompt_msg="" ;;
	esac
}

# Non-blocking drain: read all pending FIFO events
_tp_drain_events() {
	local _line
	while read -t 0.01 -r -u "$_tp_progress_fd" _line 2>/dev/null; do
		_tp_parse_event "$_line"
	done
	if [ "$_tp_aba_exited" -eq 0 ] && ! kill -0 "$_tp_script_pid" 2>/dev/null; then
		_tp_aba_exited=1
		while read -t 0.2 -r -u "$_tp_progress_fd" _line 2>/dev/null; do
			_tp_parse_event "$_line"
		done
		# Capture exit code — non-zero means the command crashed
		_tp_exit_code=0
		wait "$_tp_script_pid" 2>/dev/null || _tp_exit_code=$?
		_tp_done=1
	fi
}

# ============================================================
# Progress display
# ============================================================

# Use TUI's dlg() when available (handles flags, flock FD, terminal state).
# Falls back to raw dialog for standalone test scripts.
_tp_dlg() {
	if type dlg &>/dev/null; then
		dlg "$@"
	else
		dialog "$@"
	fi
}

_tp_draw() {
	local _title="$1"
	local _subtitle_override="${2:-}"
	local args=() total=0 done_weight=0 total_weight=0 id text status
	local _idx=0

	# Find the last step with a non-N/A status (the "frontier").
	# Everything after the frontier is masked as N/A.
	# This handles background tasks: a bg step (In Progress near the top)
	# alongside sequential work (In Progress further down) is fine —
	# only steps beyond the last real activity get masked.
	local _last_real_idx=-1 _scan=0
	for id in "${_tp_order[@]}"; do
		status="${_tp_status[$id]:-9}"
		if [ "$status" != "9" ]; then
			_last_real_idx=$_scan
		fi
		_scan=$((_scan + 1))
	done

	for id in "${_tp_order[@]}"; do
		text="${_tp_text[$id]:-$id}"
		status="${_tp_status[$id]:-9}"
		# 77 = "just received START" — display as 7 (In Progress)
		[ "$status" = "77" ] && status="7"
		# Mask steps beyond the frontier as N/A
		if [ "$_idx" -gt "$_last_real_idx" ]; then
			status="9"
		fi
		# Custom label: "No-op" instead of dialog's built-in "Skipped"
		[ "$status" = "6" ] && status="No-op"
		args+=("$text" "$status")
		total=$((total + 1))
		# Accumulate weighted progress for completed steps
		local _w="${_tp_weight[$id]:-1}"
		case "$status" in 0|3|5|6|No-op) done_weight=$((done_weight + _w)) ;; esac
		total_weight=$((total_weight + _w))
		_idx=$((_idx + 1))
	done

	[ "$total" -eq 0 ] && return

	local pct=0
	[ "$total_weight" -gt 0 ] && pct=$((done_weight * 100 / total_weight))

	local _subtitle="\n     < Output (Space) >      < Quit (Q/ESC) >\n"
	if [ -n "$_subtitle_override" ]; then
		_subtitle="$_subtitle_override"
	elif [ -n "$_tp_prompt_msg" ]; then
		_subtitle="\n     ⚠  ABA needs input — press < Output (Space) >\n"
	fi

	# Dynamic height: 10 rows for chrome (title, subtitle, progress bar) + 1 per step, min 18.
	# A longer subtitle (the success hint) needs one more row so the bar is not clipped.
	local _sub_lines _extra=0
	_sub_lines=$(printf '%s' "$_subtitle" | wc -l)
	_sub_lines=${_sub_lines// /}
	[ "${_sub_lines:-0}" -gt 2 ] && _extra=$(( _sub_lines - 2 ))
	local _height=$(( ${#_tp_order[@]} + 10 + _extra ))
	[ "$_height" -lt 18 ] && _height=18

	_tp_dlg --backtitle "$(ui_backtitle)" --title " $_title " \
		--mixedgauge "$_subtitle" \
		$_height 56 "$pct" \
		"${args[@]}" < /dev/null 2>/dev/null || true
}

# ============================================================
# Auto-complete — one predecessor per call
# ============================================================
#
# When a step gets START (status 77), all pending predecessors (status 9)
# above it in _tp_order must have already been processed.
# This function marks ONE such predecessor per call, using _tp_real_done[]
# to decide the label:
#
#   _tp_real_done[id] is set  → step got real START/DONE → "Succeeded" (0)
#   _tp_real_done[id] is empty → step never ran           → "Skipped"   (6)

_tp_auto_complete_one() {
	local _first_pending="" id ps
	for id in "${_tp_order[@]}"; do
		ps="${_tp_status[$id]:-9}"
		case "$ps" in
			9)
				[ -z "$_first_pending" ] && _first_pending="$id"
				;;
			77)
				if [ -n "$_first_pending" ]; then
					if [ -n "${_tp_real_done[$_first_pending]:-}" ]; then
						_tp_status[$_first_pending]="0"
					else
						_tp_status[$_first_pending]="6"
					fi
					return 0
				fi
				_tp_status[$id]="7"
				return 0
				;;
			7|0|1|6)
				if [ -n "$_first_pending" ]; then
					if [ -n "${_tp_real_done[$_first_pending]:-}" ]; then
						_tp_status[$_first_pending]="0"
					else
						_tp_status[$_first_pending]="6"
					fi
					return 0
				fi
				;;
		esac
	done
	return 1
}

# ============================================================
# Skipped sweep — final pass after command exits
# ============================================================
#
# After the command finishes, any step that:
#   - has status 0 (auto-completed as Succeeded) or 9 (still N/A)
#   - has NO entry in _tp_real_done[] (never got a real FIFO event)
# is changed to status 6 (Skipped).

_tp_sweep_skipped() {
	local id ps _any=0 _saw_failure=0
	for id in "${_tp_order[@]}"; do
		ps="${_tp_status[$id]:-9}"
		# Once a step has failed, leave all subsequent steps untouched (N/A)
		# so the dialog doesn't label unreached steps as "No-op".
		[ "$ps" = "1" ] && _saw_failure=1 && continue
		[ "$_saw_failure" -eq 1 ] && continue
		if [ -z "${_tp_real_done[$id]:-}" ]; then
			if [ "$ps" = "9" ] || [ "$ps" = "0" ]; then
				_tp_status[$id]="6"
				_any=1
			fi
			# Flag PLANned steps that never got any real events.
			# Intentional skips (RPMs already installed, registry already available)
			# are normal — this is debug-level for catching missing aba_progress calls.
			aba_debug "Progress: PLANned step '$id' (${_tp_text[$id]:-?}) was never started"
		fi
	done
	return $(( 1 - _any ))
}

# ============================================================
# Prompt handling
# ============================================================

# dialog --colors. Dialog has no orange, so a warning uses \Z3 (yellow),
# which draws as amber on the white dialog. READY is green. ERROR,
# IMPORTANT, and NOT READY stay red. PARTIAL is the same amber as WARN.
# A line that is only an absolute path (the ISO file line) is bold.
# Applied here so CLI ask() text stays plain.
_tp_color_alerts() {
	local _line _out="" _first=1 _indent _path
	while IFS= read -r _line || [ -n "$_line" ]; do
		if [[ "$_line" == *ERROR:* || "$_line" == *IMPORTANT:* ]]; then
			_line=$'\\Z1'"${_line}"$'\\Zn'
		elif [[ "$_line" == *WARN:* ]]; then
			_line=$'\\Z3'"${_line}"$'\\Zn'
		elif [[ "$_line" =~ ^[[:space:]]*/[^[:space:]]+$ ]]; then
			_indent="${_line%%/*}"
			_path="${_line#"$_indent"}"
			_line="${_indent}"$'\\Zb'"${_path}"$'\\Zn'
		else
			# Yes: and No: are the choice labels. Bold only the label.
			_line=${_line//Yes:/\\ZbYes:\\Zn}
			_line=${_line//No:/\\ZbNo:\\Zn}
			# NOT READY contains the word READY. Hide it until READY is painted.
			_line=${_line//NOT READY/$'\1'}
			_line=${_line//PARTIAL/$'\2'}
			_line=${_line//READY/\\Z2\\ZbREADY\\Zn}
			_line=${_line//$'\1'/\\Z1NOT READY\\Zn}
			_line=${_line//$'\2'/\\Z3PARTIAL\\Zn}
		fi
		if [ "$_first" -eq 1 ]; then
			_out="$_line"
			_first=0
		else
			_out="${_out}"$'\n'"${_line}"
		fi
	done <<< "$1"
	printf '%s' "$_out"
}

# Directory of the YAML files for the bare-metal MAC ask.
# That ask prints "agent-config.yaml: <absolute path>". install-config.yaml
# is the sibling Make wrote before the ask. Any other prompt has no View button.
# Prints the directory, or returns 1.
_tp_bm_config_dir() {
	local _prompt=$1 _line _dir
	case "$_prompt" in
		*"Bare-metal MAC check"*) ;;
		*) return 1 ;;
	esac
	_line=$(printf '%s\n' "$_prompt" | sed -n 's/^agent-config.yaml: //p' | head -n 1)
	# The only files opened are the two names in this directory.
	case "$_line" in
		/*/agent-config.yaml) ;;
		*) return 1 ;;
	esac
	_dir=${_line%/agent-config.yaml}
	[ -d "$_dir" ] || return 1
	printf '%s\n' "$_dir"
}

# Read-only view of the two config files. Back returns to the Yes/No.
# Does not write the answer FIFO.
# dialog 1.3 drops custom Yes/No labels when a yesno also has Extra, so this
# is one Help button, then a menu, rather than two buttons on the question.
_tp_view_bm_configs() {
	local _dir=$1 _rc _choice _file _title _pick
	_pick=$(mktemp) || return 0
	while :; do
		_rc=0
		_tp_dlg --backtitle "$(ui_backtitle)" --title " View " \
			--ok-label "Open" --cancel-label "Back" \
			--menu "\nOpen a file. This does not answer Yes or No." 0 0 0 \
			"A" "agent-config.yaml" \
			"I" "install-config.yaml" \
			2>"$_pick" || _rc=$?
		if [ "$_rc" -ne 0 ]; then
			rm -f "$_pick"
			return 0
		fi
		_choice=$(head -n 1 "$_pick" 2>/dev/null || true)
		_choice=${_choice//$'\r'/}
		_choice=${_choice%%[[:space:]]*}
		case "$_choice" in
			A) _file="$_dir/agent-config.yaml"; _title=" agent-config.yaml " ;;
			I) _file="$_dir/install-config.yaml"; _title=" install-config.yaml " ;;
			*) continue ;;
		esac
		if [ -f "$_file" ]; then
			_tp_dlg --backtitle "$(ui_backtitle)" --title "$_title" \
				--exit-label "OK" --textbox "$_file" 0 0 || true
		else
			_tp_dlg --backtitle "$(ui_backtitle)" --title "$_title" \
				--msgbox "\n$_file\n\nThat file is not there yet." 0 0 || true
		fi
	done
}

_tp_handle_prompt() {
	local _raw="$1" rc=0
	# Extract default from "question|y" or "question|n" format
	local _prompt="${_raw%|*}"
	local _default="${_raw##*|}"
	# If no separator, prompt is the full string
	[ "$_prompt" = "$_raw" ] && _prompt="$_raw" && _default=""

	local _default_flag=""
	[ "$_default" = "n" ] && _default_flag="--defaultno"

	# Decode ask() PROMPT transport: real newlines → literal \n in the FIFO
	# (line-oriented), expanded here for dialog only. CLI ask() never sees
	# this path — it prints $* with real newlines before read.
	_prompt="${_prompt//\\n/$'\n'}"

	# View is the bare-metal MAC ask only. Decide before coloring so the
	# path line is still the plain text the ask printed.
	local _view_dir=""
	local -a _extra=()
	[ -n "$_default_flag" ] && _extra+=("$_default_flag")
	if _view_dir=$(_tp_bm_config_dir "$_prompt"); then
		_extra+=(--help-button --help-label "View")
	else
		_view_dir=""
	fi
	_prompt=$(_tp_color_alerts "$_prompt")

	# dialog turns real newlines into spaces unless --cr-wrap. Without it the
	# boot ask is one paragraph and a long `dd` line breaks mid-token.
	# --no-collapse keeps the blank line between sections.
	# --colors makes the \Z codes from _tp_color_alerts visible. dlg() also passes it.
	# Help (exit 2) opens the files and redisplays. It does not answer.
	while :; do
		rc=0
		_tp_dlg --backtitle "$(ui_backtitle)" --title " ABA " --yes-label "Yes" --no-label "No" \
			"${_extra[@]}" \
			--colors --cr-wrap --no-collapse \
			--yesno "\n$_prompt" 0 0 || rc=$?
		case "$rc" in
			0) printf 'y\r' > "$_tp_input_fifo"; return 0 ;;
			1) printf 'n\r' > "$_tp_input_fifo"; return 0 ;;
			2)
				[ -n "$_view_dir" ] || return 1
				_tp_view_bm_configs "$_view_dir"
				;;
			*) return 1 ;;
		esac
	done
}

# ============================================================
# Output view
# ============================================================

_tp_show_output() {
	if [ "$_tp_done" -eq 1 ]; then
		# Post-completion: scrollable pager with ANSI color support.
		if [ ! -s "$_tp_output_log" ]; then
			_tp_dlg --backtitle "$(ui_backtitle)" --title " Output " --msgbox "\n  No output was captured.\n" 7 40 || true
			return
		fi
		# Append a navigation hint once so the user knows how to scroll/quit.
		if [ -z "${_tp_less_hint_added:-}" ]; then
			printf '\n\n\033[0;30;43m ↑/↓/PgUp/PgDn to scroll.  Press Q to quit. \033[0m\n\n' >> "$_tp_output_log"
			_tp_less_hint_added=1
		fi
		# -R: render ANSI color codes natively (safer than -r)
		# smcup/rmcup: preserve the dialog screen behind less
		tput smcup 2>/dev/null
		# oc-mirror emits SI/SO bytes (\016/\017), cursor-up, \r overwrites and
		# progress bars that need heavy filtering.  Detect by checking for SI/SO
		# in the output — other commands (Ansible, oc, podman) never emit these.
		if grep -qP '\x0E|\x0F' "$_tp_output_log" 2>/dev/null; then
			# oc-mirror PTY cleanup:
			#   1. Collapse \r overwrites (progress ticks)
			#   2. Strip SI/SO (^O/^N) — emitted after every ANSI reset
			#   3. Strip cursor-up (ESC[nA) and erase-to-end (ESC[J)
			#   4. Strip progress bar lines (NNN / NNN ...)
			#   5. Strip spinner ticks (Braille chars) and blank-spinner lines
			#      — keeps only ✓ (completed) lines from the progress block
			#   6. Remove duplicate lines from block redraws
			#   7. Squeeze consecutive blank lines
			sed $'s/.*\r\\(.\\)/\\1/' "$_tp_output_log" |
				tr -d $'\r\017\016' |
				sed $'s/\033\\[[0-9]*A//g; s/\033\\[J//g' |
				grep -v '^ *[0-9]\{1,\} / [0-9]\{1,\} (' |
				grep -v '[⠏⠋⠙⠹⠸⠼⠴⠦⠧⠇]\|^     (' |
				awk '!seen[$0]++' |
				cat -s |
				less -Rf +G 2>/dev/null || true
		else
			less -Rf +G "$_tp_output_log" 2>/dev/null || true
		fi
		tput rmcup 2>/dev/null
		# Clear screen so dialog redraws cleanly (fixes terminals without
		# alternate-screen support, e.g. nested tmux over SSH)
		clear 2>/dev/null
	else
		# Live: enter alternate screen for output, dialog stays in main buffer.
		# tput smcup saves the dialog screen; rmcup restores it instantly.
		# clear ensures a clean canvas on terminals without alternate-screen support.
		tput smcup 2>/dev/null
		clear 2>/dev/null
		printf '\033[1;33m'
		printf '═══════════════════════════════════════════════════════\n'
		printf '  ABA Live Output         (press Space to return)\n'
		printf '═══════════════════════════════════════════════════════\n'
		printf '\033[0m\n'
		cat "$_tp_output_log" 2>/dev/null
		tail -n 0 -f "$_tp_output_log" 2>/dev/null &
		_tp_tail_pid=$!
		# Only Space leaves this view. Other keys stay here so a stray
		# keypress cannot drop the user back onto the progress dialog.
		# When the command finishes, print a hint (header may have scrolled off).
		# Use /dev/tty (same as the progress key loop) — not stdin.
		local _tp_hint_shown=0
		while true; do
			if _tp_read_key 1; then
				[ "$key" = ' ' ] && break
			fi
			if [[ "$_tp_hint_shown" -eq 0 ]] && ! kill -0 "$_tp_script_pid" 2>/dev/null; then
				sleep 0.3
				printf '\n\033[1;33m  ── Command finished. Press Space to return ──\033[0m\n'
				_tp_hint_shown=1
			fi
		done
		kill "$_tp_tail_pid" 2>/dev/null || true
		wait "$_tp_tail_pid" 2>/dev/null || true
		_tp_tail_pid=""
		# Restore dialog screen — clear handles terminals without alternate-screen
		tput rmcup 2>/dev/null
		clear 2>/dev/null
	fi
}

# ============================================================
# Outcome determination and display
# ============================================================

_tp_finish_outcome() {
	local id status outcome=success
	[ -n "$_tp_abort" ] && outcome=abort
	for id in "${_tp_order[@]}"; do
		status="${_tp_status[$id]:-9}"
		case "$status" in
			1) outcome=error ;;
			7|9|77)
				[ "$outcome" = success ] && outcome=stopped
				;;
		esac
	done
	[ "${#_tp_errors[@]}" -gt 0 ] && outcome=error
	printf '%s' "$outcome"
}

_tp_show_error() {
	local _title="${1:-Error}"
	local _msg="\n" line id
	local _btn_rc

	# Show which step(s) failed
	for line in "${_tp_failed[@]}"; do
		_msg="${_msg}  Failed: ${line}\n"
	done

	# Show only the first ERROR (the most specific/tailored one).
	# aba_abort auto-emits ERROR, so duplicates are expected — first wins.
	[ "${#_tp_errors[@]}" -eq 0 ] && _msg="${_msg}\n  A step failed.\n"
	[ "${#_tp_errors[@]}" -gt 0 ] && _msg="${_msg}\n  \\Z1ERROR: ${_tp_errors[0]}\\Zn\n"
	if [ "${#_tp_details[@]}" -gt 0 ]; then
		_msg="${_msg}\n"
		for line in "${_tp_details[@]}"; do
			if [[ "$line" == *WARN:* || "$line" == *ERROR:* ]]; then
				_msg="${_msg}  \\Z1${line}\\Zn\n"
			else
				_msg="${_msg}  ${line}\n"
			fi
		done
	fi
	if [ "${#_tp_nexts[@]}" -gt 0 ]; then
		_msg="${_msg}\n  Next:\n"
		for line in "${_tp_nexts[@]}"; do
			_msg="${_msg}    ${line}\n"
		done
	fi
	_msg="${_msg}\n  Press 'View Output' for full output.\n"
	while true; do
		_btn_rc=0
		# Use --msgbox (not --yesno) — dialog 1.3 ignores custom labels on
		# --yesno when --extra-button is present.  --msgbox + --help-button
		# gives 3 reliable buttons: Dismiss (OK), Retry (Extra), View Output (Help).
		_tp_dlg --backtitle "$(ui_backtitle)" --title " ${_title}: Error " \
			--ok-label "Dismiss" \
			--extra-button --extra-label "Retry" \
			--help-button --help-label "View Output" \
			--msgbox "$_msg" \
			0 0 || _btn_rc=$?
		case "$_btn_rc" in
			2) _tp_show_output ;;
			3) _TP_RETRY=1; return ;;
			*) return ;;
		esac
	done
}

# One command per line. Empty when the script did not send one.
_tp_next_block() {
	local _line _block=""
	[ "${#_tp_nexts[@]}" -eq 0 ] && return 0
	_block="\n  Next:\n"
	for _line in "${_tp_nexts[@]}"; do
		_block="${_block}    ${_line}\n"
	done
	printf '%s' "$_block"
}

_tp_show_abort() {
	local _title="${1:-ABA}"
	local _why="${_tp_abort:-Aborted.}"
	local _extra _h
	_extra=$(_tp_next_block)
	_h=$(( 8 + ${#_tp_nexts[@]} ))
	_tp_dlg --backtitle "$(ui_backtitle)" --title " ${_title}: Aborted " \
		--msgbox "\n  $_why\n${_extra}" "$_h" 60 || true
}

_tp_show_stopped() {
	local _title="${1:-ABA}"
	local _extra _h
	_extra=$(_tp_next_block)
	_h=$(( 8 + ${#_tp_nexts[@]} ))
	_tp_dlg --backtitle "$(ui_backtitle)" --title " ${_title}: Stopped " \
		--msgbox "\n  Stopped before all steps finished.\n${_extra}" "$_h" 60 || true
}

# Bracket field mixedgauge uses: 14 columns, status centered in the 12-wide gap.
# "No-op" is our label for status 6 (dialog would say "Skipped").
_tp_status_bracket() {
	local _label="$1" _slen _off _left _right
	_slen=${#_label}
	_off=$(( (13 - _slen) / 2 ))
	_left=$(( _off - 1 ))
	[ "$_left" -lt 0 ] && _left=0
	_right=$(( 12 - _left - _slen ))
	[ "$_right" -lt 0 ] && _right=0
	printf '[%*s%s%*s]' "$_left" '' "$_label" "$_right" ''
}

_tp_show_success() {
	local _title="${1:-ABA}"
	local _body id text status _label _bracket _row _height _rc

	# Same rows as the live mixedgauge (name in a 38-column field, then the
	# bracket). Literal \n so dialog keeps the line breaks. Height must be
	# explicit: dialog autosize drops this prompt and draws an empty box.
	_body="\n"
	for id in "${_tp_order[@]}"; do
		text="${_tp_text[$id]:-$id}"
		status="${_tp_status[$id]:-9}"
		[ "$status" = "77" ] && status="7"
		case "$status" in
			0) _label="Succeeded" ;;
			1) _label="Failed" ;;
			6) _label="No-op" ;;
			7) _label="In Progress" ;;
			9) _label="N/A" ;;
			*) _label="$status" ;;
		esac
		_bracket=$(_tp_status_bracket "$_label")
		text="${text:0:38}"
		printf -v _row '%-38s%s' "$text" "$_bracket"
		_body="${_body}${_row}\n"
	done
	if [ "${#_tp_thens[@]}" -gt 0 ]; then
		_body="${_body}\n  Next: ${_tp_thens[0]}\n"
	fi
	_body="${_body}\n  All steps completed successfully.\n "

	_height=$(( ${#_tp_order[@]} + 8 ))
	[ "${#_tp_thens[@]}" -gt 0 ] && _height=$(( _height + 2 ))
	[ "$_height" -lt 12 ] && _height=12

	while true; do
		_rc=0
		_tp_dlg --backtitle "$(ui_backtitle)" --title " $_title " \
			--yes-label "Done" --no-label "Output" \
			--yesno "$_body" "$_height" 56 || _rc=$?
		case "$_rc" in
			1) _tp_show_output ;;
			*) break ;;
		esac
	done
}

# ============================================================
# Main entry point — run a command with progress dialog
# ============================================================
#
# Usage:
#   _exec_with_progress "aba -d mirror save" "Mirror Save" [post_hook]
#
# The command inherits ABA_PROGRESS_FIFO in its environment.
# Scripts call aba_progress() to emit events.
# Returns 0 on success, 1 on error/abort/stopped.

_exec_with_progress() {
	local cmd="$1"
	local title="${2:-ABA}"
	local post_cmd_hook="${3:-}"
	local _rc=0
	local _tp_interrupted=0
	local _TP_RETRY=0

	# Restore terminal for progress display (TUI redirects stdout/stderr to log).
	# Clear _TUI_REDIRECT_ACTIVE so dlg() uses its simple path (no per-call
	# restore/activate cycling during the tight draw loop).
	local _tp_saved_redirect="${_TUI_REDIRECT_ACTIVE:-}"
	_tui_redirect_restore 2>/dev/null || true
	_TUI_REDIRECT_ACTIVE=""

	# Stop before the gauge. The password was collected in the terminal
	# when abatui started. This view cannot type one, and it does not ask.
	# A later root command checks again, because a timeout can expire.
	if ! aba_tui_sudo_ready --now; then
		_TUI_REDIRECT_ACTIVE="$_tp_saved_redirect"
		_tui_redirect_activate 2>/dev/null || true
		return 1
	fi

	# Override INT handler: flag interrupt so main loop exits cleanly
	# (the previous handler may be 'exit 0' from _exec_in_terminal, which
	# would skip cleanup entirely)
	trap '_tp_interrupted=1' INT

	while true; do
	_TP_RETRY=0
	_tp_interrupted=0
	_tp_user_quit=0
	_tp_init
	_tp_reset_state

	export ABA_PROGRESS_FIFO="$_tp_progress_fifo"

	local _pty_run
	_pty_run="$(dirname "${BASH_SOURCE[0]}")/pty-run.py"

	# Write the command being executed to the output log header
	printf 'Executing: %s\n\n' "$cmd" > "$_tp_output_log"

	# Launch command in a real PTY
	# Close flock FD so child processes don't hold the TUI lock
	# Unset KUBECONFIG so child resolves from cluster dir
	if [[ -n "${ABA_TUI_FLOCK_FD:-}" ]]; then
		eval 'KUBECONFIG= python3 "$_pty_run" --input-fifo "$_tp_input_fifo" "$_tp_output_log" \
			bash -c "$cmd" '"${ABA_TUI_FLOCK_FD}"'>&- &'
	else
		KUBECONFIG= python3 "$_pty_run" --input-fifo "$_tp_input_fifo" "$_tp_output_log" \
			bash -c "$cmd" &
	fi
	_tp_script_pid=$!

	# Show immediate feedback while waiting for the command to emit PLAN events.
	# 0 0 lets dialog size the box to the title. The extra newline is the blank
	# row under the sentence; dialog drops a single trailing newline when autosizing.
	_tp_dlg --backtitle "$(ui_backtitle)" --title " $title " --infobox "\n  One moment please ...\n\n" 0 0 2>/dev/null || true

	# Wait for PLAN events before first draw (10s timeout — aba.sh startup takes ~4s)
	local _wait=100
	while [ "${#_tp_order[@]}" -eq 0 ] && [ "$_wait" -gt 0 ] && [ "$_tp_done" -eq 0 ] && [ "$_tp_interrupted" -eq 0 ]; do
		_tp_drain_events
		sleep 0.1
		_wait=$((_wait - 1))
	done

	# If no PLAN events arrived, fall back (command doesn't use progress)
	if [ "${#_tp_order[@]}" -eq 0 ]; then
		unset ABA_PROGRESS_FIFO
		_tp_cleanup
		_TUI_REDIRECT_ACTIVE="$_tp_saved_redirect"
		_tui_redirect_activate 2>/dev/null || true
		# Fall back to progressbox mode
		return 2
	fi

	# Main event loop
	while true; do
		_tp_drain_events
		_tp_draw "$title"

		# Check for Ctrl+C (INT signal)
		[ "$_tp_interrupted" -eq 1 ] && break

		if [ "$_tp_done" -eq 1 ]; then
			while _tp_auto_complete_one; do
				_tp_draw "$title"
				# Check for keypress during auto-complete animation so user input
				# isn't swallowed by dialog redraws in rapid succession.
				if _tp_read_key 0.2; then
					case "$key" in
						' ') _tp_show_output ;;
						# Command already finished — leave outcome to finish_outcome below.
						q|Q|$'\e') _rc=1; break ;;
					esac
				fi
			done

			# Crash detection: if the process exited non-zero and no step
			# emitted FAIL, mark the last active step as Failed.
			# Must run HERE (main shell), not inside _tp_finish_outcome
			# which runs in a subshell $(...) — array changes would be lost.
			if [ "$_tp_exit_code" -ne 0 ]; then
				local _has_fail=0 _last_active="" _cid _cst
				for _cid in "${_tp_order[@]}"; do
					_cst="${_tp_status[$_cid]:-9}"
					case "$_cst" in
						1) _has_fail=1 ;;
						7|77) _last_active="$_cid" ;;
					esac
				done
				if [ "$_has_fail" -eq 0 ] && [ -n "$_last_active" ]; then
					_tp_status[$_last_active]="1"
					_tp_real_done[$_last_active]="fail"
					_tp_failed+=("${_tp_text[$_last_active]:-$_last_active}")
					if [ "${#_tp_errors[@]}" -eq 0 ]; then
						_tp_errors+=("${_tp_text[$_last_active]:-$_last_active} failed (exit code $_tp_exit_code)")
						_tp_nexts+=("Check the live output for details")
					fi
				fi
			fi

			# Final sweep: mark steps that were PLANned but never ran
			if _tp_sweep_skipped; then
				_tp_draw "$title"
				sleep 1.5
			fi
			sleep 0.5

			_tp_draw "$title"

			# Kick off the post-command hook early (e.g. mirror cache
			# invalidation) so it runs in the background while the user
			# reads the outcome dialog.  The hook is idempotent.
			if [[ -n "$post_cmd_hook" ]]; then
				"$post_cmd_hook"
			fi

			case "$(_tp_finish_outcome)" in
				error)   _tp_show_error "$title"; _rc=1 ;;
				abort)   _tp_show_abort "$title"; _rc=1 ;;
				stopped) _tp_show_stopped "$title"; _rc=1 ;;
				*)       _tp_show_success "$title"; _rc=0 ;;
			esac
			break
		fi

		if _tp_auto_complete_one; then
			# Check for keypress during auto-complete animation so user input
			# isn't swallowed by dialog redraws in rapid succession.
			if _tp_read_key 0.2; then
				case "$key" in
					' ') _tp_show_output ;;
					q|Q|$'\e') _tp_user_quit=1; break ;;
				esac
			fi
			continue
		fi

		if [ -n "$_tp_prompt_msg" ]; then
			_tp_handle_prompt "$_tp_prompt_msg" || break
			continue
		fi

		if _tp_read_key 0.4; then
			case "$key" in
				' ') _tp_show_output ;;
				q|Q|$'\e')
					# Leave before the command finishes. Callers treat 0 as
					# success and would offer Day-2 on a mirror that was not updated.
					_tp_user_quit=1
					break
					;;
			esac
		fi
	done

	# Acknowledge Quit (Q/ESC) / Ctrl+C so the UI matches the live hint.
	if [ "${_tp_user_quit:-0}" -eq 1 ] || [ "${_tp_interrupted:-0}" -eq 1 ]; then
		_tp_show_stopped "$title"
		_rc=1
	fi

	unset ABA_PROGRESS_FIFO
	_tp_cleanup

	# If user pressed Retry, loop; otherwise break out
	[[ "$_TP_RETRY" -eq 1 ]] && continue
	break
	done  # retry loop

	# Run post-command hook (mirror cache invalidation, etc.)
	if [ -n "$post_cmd_hook" ]; then
		"$post_cmd_hook"
	fi

	# Restore TUI's global INT handler and redirect state
	trap 'exit 0' HUP TERM INT
	_TUI_REDIRECT_ACTIVE="$_tp_saved_redirect"
	_tui_redirect_activate 2>/dev/null || true
	return $_rc
}
