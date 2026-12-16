# Offer to write this account's sudoers drop-in.
# Sourced by include_all.sh and by ./install. No output at source time.
# The password is passed to sudo -S on stdin. aba_sudo cannot do this write:
# it stops when passwordless sudo is not set yet.

# 0 when this account may use sudo without a password. A live timestamp is
# not enough: the progress command runs on another terminal.
aba_sudo_has_nopasswd() {
	local list
	[ "$(id -u)" -eq 0 ] && return 0
	command -v sudo >/dev/null 2>&1 || return 1
	list=$(sudo -n -l 2>/dev/null) || return 1
	grep -E -q 'NOPASSWD:[[:space:]]*ALL([[:space:]]|$)' <<< "$list"
}

# sudo ignores a sudoers.d name that contains '.' or '~'.
aba_sudo_name_ok() {
	local name="${1:-}"
	[ -n "$name" ] || return 1
	case "$name" in
		*.*|*'~'*) return 1 ;;
	esac
	case "$name" in
		*[!A-Za-z0-9_-]*) return 1 ;;
	esac
	return 0
}

aba_sudo_passwordless_path() {
	printf '/etc/sudoers.d/%s\n' "$1"
}

aba_sudo_timeout_path() {
	printf '/etc/sudoers.d/%s-timeout\n' "$1"
}

aba_sudo_passwordless_text() {
	printf '%s ALL=(ALL) NOPASSWD:ALL' "$1"
}

# timestamp_timeout is minutes. 5 hours is 300.
aba_sudo_timeout_text() {
	printf 'Defaults:%s timestamp_type=global\nDefaults:%s timestamp_timeout=%s' "$1" "$1" "$2"
}

# First timestamp_timeout number in a sudoers body, including a leading minus.
aba_sudo_timeout_minutes_from() {
	local line
	line=$(printf '%s\n' "$1" | sed -n 's/.*[Tt]imestamp_timeout[[:space:]]*=[[:space:]]*\(-\{0,1\}[0-9][0-9]*\).*/\1/p')
	line=${line%%$'\n'*}
	[ -n "$line" ] || return 1
	printf '%s\n' "$line"
}

# Minutes in this user's drop-in, or 1 when the file cannot be read.
# The file is root-only. A live sudo timestamp can read it. No password prompt.
aba_sudo_configured_timeout_minutes() {
	local user="$1" path body
	path=$(aba_sudo_timeout_path "$user")
	body=""
	if [ -r "$path" ]; then
		body=$(cat -- "$path" 2>/dev/null) || body=""
	elif command -v sudo >/dev/null 2>&1; then
		body=$(sudo -n cat -- "$path" 2>/dev/null) || body=""
	fi
	[ -n "$body" ] || return 1
	aba_sudo_timeout_minutes_from "$body"
}

# 1 minute, 45 minutes, 1 hour, 5 hours. A negative value lasts until reboot.
aba_sudo_minutes_phrase() {
	local mins="$1" hours
	if [ "$mins" -lt 0 ]; then
		printf '%s\n' "until reboot"
		return 0
	fi
	if [ "$mins" -ge 60 ] && [ $((mins % 60)) -eq 0 ]; then
		hours=$((mins / 60))
		if [ "$hours" -eq 1 ]; then
			printf '%s\n' "1 hour"
		else
			printf '%s\n' "$hours hours"
		fi
		return 0
	fi
	if [ "$mins" -eq 1 ]; then
		printf '%s\n' "1 minute"
	else
		printf '%s\n' "$mins minutes"
	fi
}

# 0 when this user's drop-in is already at least 3 hours, or does not expire.
aba_sudo_timeout_is_long() {
	local mins
	mins=$(aba_sudo_configured_timeout_minutes "$1") || return 1
	if [ "$mins" -lt 0 ]; then
		return 0
	fi
	[ "$mins" -ge 180 ]
}

# Empty is rejected. 08 is eight hours, not an octal error.
aba_sudo_hours_to_minutes() {
	local hours="${1:-}"
	case "$hours" in
		''|*[!0-9]*) return 1 ;;
	esac
	hours=$((10#$hours))
	[ "$hours" -ge 1 ] || return 1
	[ "$hours" -le 8760 ] || return 1
	printf '%s\n' $((hours * 60))
}

# aba and ./install. The TUI uses aba_sudo_offer_tui_text.
# Each line stays near 60 characters. _aba_sudo_say adds [ABA].
aba_sudo_offer_text() {
	cat <<'EOF'
ABA can be run as a user or as root. If aba is run
as a user, sudo is required for various configuration
changes, for example firewall ports and DNS.

Passwordless sudo is recommended.
EOF
}

aba_sudo_offer_tui_text() {
	cat <<'EOF'
abatui can be run as a user or as root. As a user,
system changes such as firewall ports and DNS need
your password. sudo is the program that asks for it.
The TUI cannot show that prompt, so sudo must not ask.
EOF
}

# sudo's compiled default is 5 minutes. Some builds print it from sudo -V.
# The sudoers file is not readable here, so a site override stays unknown.
aba_sudo_timestamp_minutes() {
	local line
	line=$(sudo -V 2>/dev/null | sed -n 's/.*[Tt]imestamp timeout: *\([0-9][0-9]*\).*/\1/p' | head -1)
	if [ -n "$line" ]; then
		printf '%s\n' "$line"
		return 0
	fi
	printf '%s\n' 5
}

# ask=false, ask=0, and a blank ask= are the non-interactive setting.
aba_sudo_ask_off() {
	local file="$1" raw
	[ -n "$file" ] && [ -f "$file" ] || return 1
	declare -F fetch_value >/dev/null 2>&1 || return 1
	raw=$(fetch_value ask "$file") || return 1
	case "$raw" in
		false|0|"") return 0 ;;
	esac
	return 1
}

aba_sudo_flags_skip() {
	local arg
	for arg in "$@"; do
		case "$arg" in
			-y|--yes|-Y|--yes-permanent|--noask) return 0 ;;
		esac
	done
	return 1
}

# 0 when an interactive start should offer. -y and ask=false stay quiet.
aba_sudo_offer_wanted() {
	[ -t 0 ] || return 1
	[ "$(id -u)" -eq 0 ] && return 1
	command -v sudo >/dev/null 2>&1 || return 1
	aba_sudo_has_nopasswd && return 1
	aba_sudo_flags_skip "$@" && return 1
	if [ -n "${ABA_ROOT:-}" ]; then
		aba_sudo_ask_off "$ABA_ROOT/aba.conf" && return 1
	fi
	return 0
}

aba_sudo_err_kind() {
	local err
	err=$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')
	case "$err" in
		*"incorrect password"*|*"sorry, try again"*|*"no password was provided"*|*"authentication failure"*)
			printf '%s\n' password
			;;
		*"no such file"*)
			printf '%s\n' missing
			;;
		*)
			printf '%s\n' failed
			;;
	esac
}

# Operator text. One [ABA] prefix per line. A blank line stays blank.
# The recommendation is the line the operator should notice.
_aba_sudo_say() {
	local arg line
	for arg in "$@"; do
		while IFS= read -r line || [ -n "$line" ]; do
			if [ -z "$line" ]; then
				printf '\n' >&2
			elif [ "$line" = "Passwordless sudo is recommended." ] || [ "$line" = "Please note that Passwordless sudo is recommended!" ]; then
				_aba_sudo_emphasize "[ABA] $line"
			else
				printf '[ABA] %s\n' "$line" >&2
			fi
		done <<< "$arg"
	done
	return 0
}

# Bold yellow on a terminal. Plain text when color is off.
_aba_sudo_emphasize() {
	if [ -t 2 ] && [ -z "${PLAIN_OUTPUT:-}" ] && [ "$(tput colors 2>/dev/null || echo 0)" -ge 8 ]; then
		tput bold >&2 2>/dev/null || true
		tput setaf 3 >&2 2>/dev/null || true
		printf '%s\n' "$1" >&2
		tput sgr0 >&2 2>/dev/null || true
	else
		printf '%s\n' "$1" >&2
	fi
}

# Run sudo in this shell. Stdout and stderr go to the two files so a wrong
# password is not lost inside a substitution. pipefail is off so a closed
# stdin is not the result.
_aba_sudo_exec() {
	local password="$1" outf="$2" errf="$3"
	shift 3
	local rc pf
	: > "$outf"
	: > "$errf"
	pf=$(set +o | grep 'pipefail$')
	set +o pipefail
	# Open the capture files in this shell. Root does not need to own them.
	# shellcheck disable=SC2024
	sudo "$@" <<<"$password" >"$outf" 2>"$errf"
	rc=$?
	[ -n "$pf" ] && eval "$pf"
	return "$rc"
}

# -k so an old timestamp cannot hide a wrong password. -k also does not
# store a new timestamp. The timeout path refreshes that after the file exists.
_aba_sudo_run() {
	local password="$1" outf="$2" errf="$3"
	shift 3
	_aba_sudo_exec "$password" "$outf" "$errf" -S -k -p '' "$@"
}

# Store a timestamp without -k. Called only after the timeout file is in place.
_aba_sudo_remember() {
	local password="$1" outf errf err
	outf=$(mktemp) || return 2
	errf=$(mktemp) || { rm -f "$outf"; return 2; }
	if _aba_sudo_exec "$password" "$outf" "$errf" -S -p '' -v; then
		rm -f "$outf" "$errf"
		return 0
	fi
	err=$(cat "$errf" 2>/dev/null || true)
	rm -f "$outf" "$errf"
	_aba_sudo_say "The timeout file was written, but sudo will"
	_aba_sudo_say "still ask for your password."
	[ -n "$err" ] && _aba_sudo_say "$err"
	return 2
}

_aba_sudo_fail_write() {
	local dest="$1" err="$2"
	_aba_sudo_say "Could not write $dest."
	[ -n "$err" ] && _aba_sudo_say "$err"
	_aba_sudo_say "No file was written."
}

# 0 written, 4 wrong password, 2 the host rejected the write.
aba_sudo_install_dropin() {
	local dest="$1" content="$2" password="$3"
	local tmp outf errf err kind
	tmp=$(mktemp) || return 2
	outf=$(mktemp) || { rm -f "$tmp"; return 2; }
	errf=$(mktemp) || { rm -f "$tmp" "$outf"; return 2; }
	chmod 600 "$tmp" || { rm -f "$tmp" "$outf" "$errf"; return 2; }
	printf '%s\n' "$content" > "$tmp" || { rm -f "$tmp" "$outf" "$errf"; return 2; }
	# $1 and $2 are the inner shell's paths, not this function's.
	# shellcheck disable=SC2016
	if _aba_sudo_run "$password" "$outf" "$errf" sh -c 'visudo -cf "$1" && install -m 400 "$1" "$2"' _ "$tmp" "$dest"; then
		rm -f "$tmp" "$outf" "$errf"
		return 0
	fi
	err=$(cat "$errf" 2>/dev/null || true)
	rm -f "$tmp" "$outf" "$errf"
	kind=$(aba_sudo_err_kind "$err")
	if [ "$kind" = password ]; then
		return 4
	fi
	_aba_sudo_fail_write "$dest" "$err"
	return 2
}

# 0 read, 3 absent, 4 wrong password, 2 other failure. Contents on stdout.
_aba_sudo_read_file() {
	local dest="$1" password="$2"
	local outf errf err kind
	outf=$(mktemp) || return 2
	errf=$(mktemp) || { rm -f "$outf"; return 2; }
	if _aba_sudo_run "$password" "$outf" "$errf" cat -- "$dest"; then
		cat "$outf"
		rm -f "$outf" "$errf"
		return 0
	fi
	err=$(cat "$errf" 2>/dev/null || true)
	rm -f "$outf" "$errf"
	kind=$(aba_sudo_err_kind "$err")
	if [ "$kind" = missing ]; then
		return 3
	fi
	if [ "$kind" = password ]; then
		return 4
	fi
	_aba_sudo_fail_write "$dest" "$err"
	return 2
}

_aba_sudo_line() {
	local line
	printf '%s' "$1" >/dev/tty || return 1
	IFS= read -r line </dev/tty || return 1
	printf '%s\n' "$line"
}

# The TUI startup list follows a successful write at once. Wait so that
# result can be read. aba and ./install keep going.
_aba_sudo_wrote_pause() {
	local rc="$1" for_tui="$2"
	[ "$rc" -eq 0 ] || return "$rc"
	[ -n "$for_tui" ] || return 0
	_aba_sudo_line "[ABA] Hit ENTER to continue: " >/dev/null || return 1
	return 0
}

# Empty answer is yes. y on stdout, n on stdout, 1 on EOF.
_aba_sudo_yn() {
	local prompt="$1" answer
	while true; do
		answer=$(_aba_sudo_line "$prompt") || return 1
		case "$answer" in
			''|y|Y|yes|YES) printf '%s\n' y; return 0 ;;
			n|N|no|NO) printf '%s\n' n; return 0 ;;
		esac
		_aba_sudo_say "Answer y or n."
	done
}

_aba_sudo_secret() {
	local line
	printf '%s' "[ABA] Your password: " >/dev/tty || return 1
	IFS= read -rs line </dev/tty || return 1
	printf '\n' >/dev/tty
	printf '%s\n' "$line"
}

_aba_sudo_again() {
	local choice
	_aba_sudo_say "That password was not accepted."
	choice=$(_aba_sudo_line "[ABA] 1) Type it again  2) Quit: ") || return 1
	[ "$choice" = 1 ]
}

_aba_sudo_show_existing() {
	local dest="$1" password="$2"
	local body rc mins
	body=$(_aba_sudo_read_file "$dest" "$password")
	rc=$?
	if [ "$rc" -eq 3 ]; then
		_aba_sudo_say "Creating $dest."
		return 0
	fi
	if [ "$rc" -ne 0 ]; then
		return "$rc"
	fi
	mins=$(aba_sudo_timeout_minutes_from "$body" 2>/dev/null) || mins=""
	if [ -n "$mins" ] && { [ "$mins" -lt 0 ] || [ "$mins" -ge 180 ]; }; then
		_aba_sudo_say "The current timeout is $(aba_sudo_minutes_phrase "$mins")."
		_aba_sudo_say "It was left alone."
		return 5
	fi
	_aba_sudo_say "Replacing $dest."
	_aba_sudo_say "The current file is:"
	_aba_sudo_say ""
	if [ -n "$body" ]; then
		printf '%s\n' "$body" >&2
	else
		_aba_sudo_say "(empty)"
	fi
	_aba_sudo_say ""
	if [ -n "$mins" ]; then
		_aba_sudo_say "That timeout is $(aba_sudo_minutes_phrase "$mins")."
	fi
	return 0
}

# Passwordless sudo never asks, so this user's timeout drop-in no longer applies.
_aba_sudo_drop_timeout() {
	local user="$1" password="$2"
	local path outf errf rc err
	path=$(aba_sudo_timeout_path "$user")
	_aba_sudo_read_file "$path" "$password" >/dev/null
	rc=$?
	[ "$rc" -eq 3 ] && return 0
	if [ "$rc" -ne 0 ]; then
		return "$rc"
	fi
	outf=$(mktemp) || return 2
	errf=$(mktemp) || { rm -f "$outf"; return 2; }
	if _aba_sudo_run "$password" "$outf" "$errf" rm -f -- "$path"; then
		rm -f "$outf" "$errf"
		_aba_sudo_say "Removed $path."
		_aba_sudo_say "Passwordless sudo does not use that timeout."
		return 0
	fi
	err=$(cat "$errf" 2>/dev/null || true)
	rm -f "$outf" "$errf"
	_aba_sudo_say "Could not remove $path."
	[ -n "$err" ] && _aba_sudo_say "$err"
	return 2
}

# A NOPASSWD drop-in beats the timeout. Leave that file in place.
_aba_sudo_warn_if_nopasswd_wins() {
	local user="$1" password="$2"
	local path body rc
	path=$(aba_sudo_passwordless_path "$user")
	body=$(_aba_sudo_read_file "$path" "$password")
	rc=$?
	[ "$rc" -eq 3 ] && return 0
	[ "$rc" -ne 0 ] && return "$rc"
	case "$body" in
		*NOPASSWD*)
			_aba_sudo_say "$path still has a passwordless rule."
			_aba_sudo_say "That rule wins, so this timeout has no effect."
			;;
	esac
	return 0
}

_aba_sudo_apply() {
	local kind="$1" user="$2" minutes="$3"
	local dest content pw rc
	if [ "$kind" = timeout ]; then
		[ -n "$minutes" ] || return 1
		dest=$(aba_sudo_timeout_path "$user")
		content=$(aba_sudo_timeout_text "$user" "$minutes")
	else
		dest=$(aba_sudo_passwordless_path "$user")
		content=$(aba_sudo_passwordless_text "$user")
	fi
	_aba_sudo_say "Enter your password so this configuration can be written."
	while true; do
		pw=$(_aba_sudo_secret) || return 1
		_aba_sudo_show_existing "$dest" "$pw"
		rc=$?
		if [ "$rc" -eq 4 ]; then
			_aba_sudo_again || return 1
			continue
		fi
		if [ "$rc" -eq 5 ]; then
			return 0
		fi
		[ "$rc" -eq 0 ] || return "$rc"
		if [ "$kind" = timeout ]; then
			_aba_sudo_warn_if_nopasswd_wins "$user" "$pw"
			rc=$?
			if [ "$rc" -eq 4 ]; then
				_aba_sudo_again || return 1
				continue
			fi
			[ "$rc" -eq 0 ] || return "$rc"
		fi
		aba_sudo_install_dropin "$dest" "$content" "$pw"
		rc=$?
		if [ "$rc" -eq 0 ]; then
			_aba_sudo_say "Wrote $dest."
			if [ "$kind" = timeout ]; then
				_aba_sudo_say "The new timeout is $(aba_sudo_minutes_phrase "$minutes")."
				# The write used -k, which does not store a timestamp. Refresh
				# it now that timestamp_type=global is in place, so this
				# terminal and the progress terminal share the ticket.
				if ! _aba_sudo_remember "$pw"; then
					return 2
				fi
			else
				# A failed removal still leaves passwordless sudo in place.
				_aba_sudo_drop_timeout "$user" "$pw" || true
			fi
			return 0
		fi
		if [ "$rc" -eq 4 ]; then
			_aba_sudo_again || return 1
			continue
		fi
		return 2
	done
}

# The timeout is already long enough for a task. Say so, then continue.
_aba_sudo_tui_continue() {
	_aba_sudo_say "Continuing. The sudo timeout lasts $1."
	_aba_sudo_say "If it ends during a task, the TUI stops,"
	_aba_sudo_say "because it cannot show a password prompt."
	_aba_sudo_say ""
	_aba_sudo_say "Passwordless sudo is recommended."
}

# 0 configured, skipped, or aba declined both questions.
# 1 the TUI declined both, or the read ended. 2 the write was rejected or the name is unsafe.
# --tui uses the TUI wording. aba and ./install use the other paragraph.
# abatui is the caller that passes --tui. This file's other caller does not.
# shellcheck disable=SC2120
aba_sudo_offer() {
	local for_tui=""
	while [ $# -gt 0 ]; do
		case "$1" in
			--tui) for_tui=1; shift ;;
			*) shift ;;
		esac
	done
	[ "$(id -u)" -eq 0 ] && return 0
	if aba_sudo_has_nopasswd; then
		return 0
	fi
	command -v sudo >/dev/null 2>&1 || return 2
	local user
	user=$(id -un) || return 2
	if ! aba_sudo_name_ok "$user"; then
		_aba_sudo_say "The account name \"$user\" cannot be used as a"
		_aba_sudo_say "sudoers file name. sudo ignores '.' and '~'."
		_aba_sudo_say "No file was written."
		return 2
	fi
	if [ ! -t 0 ]; then
		return 0
	fi
	# aba and ./install skip a timeout that is already long enough.
	# The TUI skips only when sudo also works right now. Say what is
	# configured, then the recommendation, so it can be read before the startup list.
	if aba_sudo_timeout_is_long "$user"; then
		if sudo -n true >/dev/null 2>&1; then
			if [ -n "$for_tui" ]; then
				# This branch is only reached when NOPASSWD is not set.
				_aba_sudo_say "Password-protected sudo is configured."
				_aba_sudo_say "Please note that Passwordless sudo is recommended!"
				sleep 1
			fi
			return 0
		fi
		if [ -z "$for_tui" ]; then
			return 0
		fi
	fi
	if [ -n "$for_tui" ]; then
		_aba_sudo_say "$(aba_sudo_offer_tui_text)"
	else
		_aba_sudo_say "$(aba_sudo_offer_text)"
	fi
	_aba_sudo_say ""
	local answer minutes which phrase configured
	_aba_sudo_say "Configure passwordless sudo for user $user"
	answer=$(_aba_sudo_yn "[ABA] (y/n) [y]: ") || return 1
	if [ "$answer" = y ]; then
		_aba_sudo_apply passwordless "$user"
		_aba_sudo_wrote_pause $? "$for_tui"
		return $?
	fi
	# Do not offer to replace a timeout that is already long enough.
	configured=$(aba_sudo_configured_timeout_minutes "$user" 2>/dev/null) || configured=""
	if [ -n "$configured" ] && { [ "$configured" -lt 0 ] || [ "$configured" -ge 180 ]; }; then
		_aba_sudo_say "Your sudo timeout was not changed."
		if [ -n "$for_tui" ]; then
			_aba_sudo_tui_continue "$(aba_sudo_minutes_phrase "$configured")"
			return 0
		fi
		_aba_sudo_say ""
		_aba_sudo_say "Passwordless sudo is recommended."
		return 0
	fi
	which=default
	minutes=$(aba_sudo_timestamp_minutes)
	if [ -n "$configured" ]; then
		minutes=$configured
		which=current
	fi
	phrase=$(aba_sudo_minutes_phrase "$minutes")
	_aba_sudo_say "As an alternative to passwordless sudo, extend the"
	if [ "$which" = current ]; then
		_aba_sudo_say "timeout from the current $phrase to 5 hours"
	else
		# The drop-in could not be read, so do not claim it is 5 minutes.
		_aba_sudo_say "timeout to 5 hours"
	fi
	answer=$(_aba_sudo_yn "[ABA] (y/n) [y]: ") || return 1
	if [ "$answer" != y ]; then
		# Under 30 minutes the TUI would lose sudo during a task.
		# A longer timeout continues, with a warning.
		if [ -n "$for_tui" ]; then
			if [ "$minutes" -ge 30 ]; then
				_aba_sudo_tui_continue "$phrase"
				return 0
			fi
			_aba_sudo_say "The TUI stops here. The sudo timeout is $phrase."
			_aba_sudo_say "That is under 30 minutes, and the TUI cannot"
			_aba_sudo_say "show a password prompt."
			return 1
		fi
		_aba_sudo_say "Continuing without passwordless sudo. A later step"
		_aba_sudo_say "may repeatedly ask for your password after it expires!"
		_aba_sudo_say ""
		_aba_sudo_say "Passwordless sudo is recommended."
		return 0
	fi
	minutes=$(aba_sudo_hours_to_minutes 5) || return 1
	_aba_sudo_apply timeout "$user" "$minutes"
	_aba_sudo_wrote_pause $? "$for_tui"
	return $?
}

# Startup path. A skip leaves the once-per-boot warning in place.
# A rejected write returns non-zero. No, then no, continues here.
# The TUI calls aba_sudo_offer --tui and stops on that answer.
aba_sudo_offer_or_warn() {
	if aba_sudo_offer_wanted "$@"; then
		# shellcheck disable=SC2119
		aba_sudo_offer || return $?
		return 0
	fi
	if declare -F aba_warn_sudo >/dev/null 2>&1; then
		aba_warn_sudo
	fi
	return 0
}
