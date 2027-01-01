# =============================================================================
# INTENT:      Shared functions and setup for all ABA scripts.
#              Provides: color output, config normalize/verify, IP math,
#              run_once, ensure_* tool installers, cluster state helpers
#              (ADR-007), HTTP probing, TUI validation, CLI tool management.
# CALLED BY:   Every script, from the scripts directory next to this file.
# CWD:         Varies (caller's working directory)
# REQUIRES:    Nothing (self-contained)
# PRODUCES:    No stdout (only function definitions and variable setup)
# SIDE EFFECTS: Sets ARCH, SUDO, sources ~/.aba/config if present
# IDEMPOTENT:  Yes (safe to source multiple times via _INCLUDE_ALL_LOADED guard)
# ENV:         DEBUG_ABA (optional), ABA_TTY_FD (optional), PLAIN_OUTPUT (optional)
# =============================================================================
# Ensure this script does not create any std output.
# Add any arg1 to turn off the below Error trap

# Strict mode:
# -e : exit immediately if a command fails
# -u : treat unset variables as an error
# -o pipefail : catch errors in any part of a pipeline
#set -euo pipefail
#set -o pipefail

# aba, abatui, and Make export ABA_ROOT before this file is sourced.
# A direct source with it empty stops here.
[ -n "${ABA_ROOT:-}" ] || { echo "Always run aba, abatui or make commands. Otherwise set/export ABA_ROOT first" >&2; exit 1; }

BASE_NAME=$(basename "${BASH_SOURCE[0]}")  # Needed in case this file is sourced from int. bash shell

# Check is sudo exists 
SUDO=
which sudo 2>/dev/null >&2 && SUDO=sudo

# Map uname -m to OpenShift download architecture names.
# x86_64 -> amd64, aarch64 -> arm64, s390x/ppc64le stay as-is (match OpenShift naming).
export ARCH=$(uname -m)
[ "$ARCH" = "aarch64" ] && export ARCH=arm64  # ARM
[ "$ARCH" = "x86_64" ] && export ARCH=amd64   # Intel
# s390x and ppc64le: no mapping needed — OpenShift uses the raw uname -m value

# Source user overrides (e.g. OC_MIRROR_IMAGE_TIMEOUT) if present
[[ -f "$HOME/.aba/config" ]] && source "$HOME/.aba/config"

# Per-user temp directory for all ABA internal temp files (flag files, caches, debug logs)
ABA_TMP="/tmp/.aba-${USER:-$(id -un)}"
mkdir -p "$ABA_TMP"
chmod 700 "$ABA_TMP"

# Once per process. A cluster make recipe is a new process and sources this
# file before it uses ssh. install calls the same helper on its own.
if [ -z "${_ABA_SSH_CONF_ENSURED:-}" ]; then
	source "$ABA_ROOT/scripts/ensure-ssh-conf.sh"
	ensure_ssh_conf
	_ABA_SSH_CONF_ENSURED=1
fi

_ABA_CONF_ERR="Invalid or incomplete aba.conf. Check the errors above, fix aba.conf or run aba or ./abatui."

# Registry vendor name for the new Go-based Quay mirror registry.
# Single rename point — change here to rename the vendor everywhere.
_OMR_VENDOR="omr"
_OMR_IMAGE="${OMR_IMAGE:-registry.redhat.io/openshift/mirror-registry-rhel9:v3.0}"

# OMR debug flag: pass -log-level debug when ABA is in debug mode (aba -D)
_OMR_LOG_FLAG=""
[ "${DEBUG_ABA:-}" ] && _OMR_LOG_FLAG="-log-level debug"

# RHEL 8 skopeo 1.14 rejects --retry-delay. That flag arrived in 1.18.
# --retry-times stays. An empty value adds no argument.
_aba_os=$(. /etc/os-release 2>/dev/null || true; printf '%s %s' "${ID:-}" "${VERSION_ID:-}")
[ "${_aba_os%% *}" = rhel ] && [[ "${_aba_os#* }" == 8* ]] && opt_skopeo_retry_delay="" || opt_skopeo_retry_delay="--retry-delay 5s"
unset _aba_os

# ===========================
# YAML / JSON
# ===========================

# Convert YAML on stdin to JSON on stdout.
yaml2json() {
	python3 -c 'import yaml, json, sys; print(json.dumps(yaml.safe_load(sys.stdin)))'
}

# ===========================
# Color Echo Functions
# ===========================

_color_echo() {
	local color="$1"; shift
	local n_opt=
	local text
	local -a lines
	local i n

	# Handle -n option if present
	if [ "$1" = "-n" ]; then
		n_opt="-n"
		shift
	fi

	# Determine input source: arguments or stdin
	if [ $# -gt 0 ]; then
		text="$*"
	else
		text=$(cat)
	fi

	# Split on real newlines. With -n, only the LAST line omits the newline —
	# applying -n to every line glued multi-line ask() prompts into one blob.
	mapfile -t lines <<< "$text"
	n=${#lines[@]}
	# mapfile keeps a trailing empty element when text ends with \n
	[ "$n" -gt 0 ] && [ -z "${lines[$((n - 1))]}" ] && n=$(( n - 1 ))
	[ "$n" -lt 1 ] && return 0

	for ((i = 0; i < n; i++)); do
		if [ -n "$n_opt" ] && [ "$i" -eq $(( n - 1 )) ]; then
			_print_colored "$color" "-n" "${lines[i]}"
		else
			_print_colored "$color" "" "${lines[i]}"
		fi
	done
}

# Helper function to handle color and terminal checks
_print_colored() {
	local color="$1"; shift
	local n_opt="$1"; shift
	local line="$*"

	# printf (not echo -e): do not interpret backslashes in user text (paths, etc.)
	if [ -t "${ABA_TTY_FD:-1}" ] && [ "$(tput colors 2>/dev/null || echo 0)" -ge 8 ] && [ -z "${PLAIN_OUTPUT:-}" ]; then
		tput setaf "$color"
		if [ "$n_opt" = "-n" ]; then
			printf '%s' "$line"
		else
			printf '%s\n' "$line"
		fi
		tput sgr0
	else
		if [ "$n_opt" = "-n" ]; then
			printf '%s' "$line"
		else
			printf '%s\n' "$line"
		fi
	fi
}

# Standard 8 colors
echo_black()   { _color_echo 0 "$@"; }
echo_red()     { _color_echo 1 "$@"; }
echo_green()   { _color_echo 2 "$@"; }
echo_yellow()  { _color_echo 3 "$@"; }
echo_blue()    { _color_echo 4 "$@"; }
echo_magenta() { _color_echo 5 "$@"; }
echo_cyan()    { _color_echo 6 "$@"; }
echo_white()   { _color_echo 7 "$@"; }

# Bright colors (8–15)
echo_bright_black()   { _color_echo 8 "$@"; }
echo_bright_red()     { _color_echo 9 "$@"; }
echo_bright_green()   { _color_echo 10 "$@"; }
echo_bright_yellow()  { _color_echo 11 "$@"; }
echo_bright_blue()    { _color_echo 12 "$@"; }
echo_bright_magenta() { _color_echo 13 "$@"; }
echo_bright_cyan()    { _color_echo 14 "$@"; }
echo_bright_white()   { _color_echo 15 "$@"; }

# ===========================
# Demo (optional)
# ===========================
color_demo() {
    echo_black       "black"
    echo_bright_black   "bright black (gray)"
    echo_red         "red"
    echo_bright_red     "bright red"
    echo_green       "green"
    echo_bright_green   "bright green"
    echo_yellow      "yellow"
    echo_bright_yellow  "bright yellow"
    echo_blue        "blue"
    echo_bright_blue    "bright blue"
    echo_magenta     "magenta"
    echo_bright_magenta "bright magenta"
    echo_cyan        "cyan"
    echo_bright_cyan    "bright cyan"
    echo_white       "white"
    echo_bright_white   "bright white"
}

# Live Output only reads Space. A "(Ctrl-C to …)" hint there is a dead key.
# CLI output is unchanged. The terminal Executing screen is a different
# view, where Ctrl-C does interrupt, so it keeps its own hint.
_aba_hide_ctrlc() {
	local s="$1"
	[ -z "${ABA_PROGRESS_FIFO:-}" ] && { printf '%s' "$s"; return 0; }
	s=$(printf '%s' "$s" | sed -E \
		-e 's/[[:space:]]*\(Ctrl-C to [^)]*\)//g' \
		-e 's/[[:space:]]*Hit Ctrl-C to stop\.?//g')
	printf '%s' "$s"
}

aba_info() {
	[ ! "${INFO_ABA:-}" ] && return 0

	if [ -n "${ABA_PROGRESS_FIFO:-}" ]; then
		local _a _args=()
		for _a in "$@"; do
			case "$_a" in
				-n|-m) _args+=("$_a") ;;
				*) _args+=("$(_aba_hide_ctrlc "$_a")") ;;
			esac
		done
		set -- "${_args[@]}"
	fi

	# Append to trace file (terminal output is not tee'd)
	[ -n "${ABA_TRACE_FILE:-}" ] && echo "[ABA] $*" >> "$ABA_TRACE_FILE" 2>/dev/null

	if [ "$1" = "-n" ]; then
		shift
		echo_white -n "[ABA] $@"
	elif [ "$1" = "-m" ]; then
		shift
		local main_msg="$1"; shift
		echo_white "[ABA] $main_msg"
		for line in "$@"; do
			echo_white "[ABA] $line"
		done
	else
		echo_white "[ABA] $@"
	fi
}

# Same as aba_info, but green
aba_success() {
	# Append to trace file
	[ -n "${ABA_TRACE_FILE:-}" ] && echo "[ABA] $*" >> "$ABA_TRACE_FILE" 2>/dev/null

	if [ "$1" = "-n" ]; then
		shift
		echo_green -n "[ABA] $@"
	else
		echo_green "[ABA] $@"
	fi
}

# TUI progress reporting.
# No-op unless the TUI sets ABA_PROGRESS_FIFO before launching the command.
# Events: PLAN|id|text, START|id, DONE|id, NOOP|id, FAIL|id, ERROR|id|msg,
#          DETAIL|msg, NEXT|msg, THEN|msg, ABORT|msg, PROMPT|msg, PROMPT_DONE
# NEXT is the command to run after a failure. THEN is the command after success.
# NOOP|id marks a planned step that had nothing to do. The dialog shows No-op.
aba_progress() {
	[ -n "${ABA_PROGRESS_FIFO:-}" ] || return 0
	printf '%s\n' "$*" >> "$ABA_PROGRESS_FIFO"
}

echo_warn() {
	if [ "$1" = "-n" ]; then
		shift
		echo_red -n "Warning: $@" >&2
	else
		echo_red "Warning: $@" >&2
	fi
}

_aba_debug_last=
aba_debug() {
    local newline=1

    # Suppress consecutive duplicate messages (e.g. polling loops)
    [ "$*" = "$_aba_debug_last" ] && return 0
    _aba_debug_last="$*"

    # Detect and consume "-n" if it's the first argument
    if [[ "$1" == "-n" ]]; then
        newline=0
        shift
    fi

    local timestamp
    timestamp="$(date +%H:%M:%S)"

    if [ "${DEBUG_ABA:-}" ]; then
        # Debug mode: write to terminal (stderr) and trace file
        [ "$TERM" ] && { tput el1 && tput cr; } >&2
        if (( newline )); then
            echo_magenta    "[ABA_DEBUG] ${timestamp}: $*" >&2
        else
            echo_magenta -n "[ABA_DEBUG] ${timestamp}: $*" >&2
        fi
    fi
    # Always append to trace file (stdout/stderr go direct to terminal, not tee'd)
    if [ -n "${ABA_TRACE_FILE:-}" ] && [ -w "${ABA_TRACE_FILE:-}" ]; then
        if (( newline )); then
            echo "[ABA_DEBUG] ${timestamp}: $*" >> "$ABA_TRACE_FILE"
        else
            echo -n "[ABA_DEBUG] ${timestamp}: $*" >> "$ABA_TRACE_FILE"
        fi
    fi
}

aba_abort() {
	# Usage: aba_abort [--tag TAG] [--next CMD] "message" ["detail" ...]
	# Prints error + details to stderr, then exits 1.
	# --tag TAG writes TAG to ~/.aba/.abort-tag so callers (e.g. TUI) can
	# identify the error category without parsing message strings.
	# Known tags: upgrade-path (config mismatch, not an infra problem)
	# --next CMD is the one command to run next. The progress dialog shows it.
	local _tag=""
	local _next=""
	local _args=()
	while [[ $# -gt 0 ]]; do
		if [[ "$1" == "--tag" ]]; then
			_tag="$2"; shift 2
		elif [[ "$1" == "--next" ]]; then
			_next="$2"; shift 2
		elif [[ "$1" == "--rc" ]]; then
			shift 2  # ignored (Make eats exit codes)
		else
			_args+=("$1"); shift
		fi
	done

	local main_msg="${_args[0]:-Error}"
	unset '_args[0]'

	echo >&2

	# Main error message in red to stderr
	echo_red "[ABA] Error: $main_msg" >&2

	# Indented follow-up lines, also red, to stderr
	for line in "${_args[@]}"; do
		echo_red "[ABA]        $line" >&2
	done
	if [ -n "$_next" ]; then
		echo_red "[ABA]        Next: $_next" >&2
	fi
	echo >&2

	# Append to trace file
	[ -n "${ABA_TRACE_FILE:-}" ] && echo "[ABA] Error: $main_msg ${_args[*]}" >> "$ABA_TRACE_FILE" 2>/dev/null

	# Write error tag for structured detection by callers (TUI, scripts)
	if [[ -n "$_tag" ]]; then
		mkdir -p ~/.aba
		echo "$_tag" > ~/.aba/.abort-tag
	fi

	sleep 1

	# Emit structured error for TUI progress dialog
	if [ -n "$_next" ]; then
		aba_progress "NEXT|$_next"
	fi
	[ -n "${ABA_PROGRESS_FIFO:-}" ] && aba_progress "ERROR|$main_msg"

	exit 1
}

# Non-fatal error (like aba_abort but does NOT exit)
aba_error() {
	echo_red "[ABA] Error: $*" >&2
}

aba_warn() {
	# TUI sets ABA_SUPPRESS_WARNINGS during startup splash to keep it clean
	[[ "${ABA_SUPPRESS_WARNINGS:-}" == "1" ]] && return 0

        local prefix="Warning"
	local newline=
	local col=yellow

	# Parse optional -p PREFIX
	while [ $# -gt 0 ]
	do
		if [ "$1" = "-p" ]; then
			prefix="$2"
			shift 
		elif [ "$1" = "-c" ]; then
			col=$2
			shift
		elif [ "$1" = "-n" ]; then
			newline='-n'
		else
			break
		fi
		shift
	done

	local main_msg="$1"
	shift

	# Calculate indent based on prefix length plus the "[ABA] " part
	# "[ABA] " = 6 chars, ": " = 2 chars
	#local indent_len=$((6 + ${#prefix} + 2))
	local indent_len=$((${#prefix} + 2))
	local indent
	printf -v indent "%*s" "$indent_len" ""

	# Print main message
	echo_$col $newline "[ABA] $prefix: $main_msg" >&2
	# Append to trace file
	[ -n "${ABA_TRACE_FILE:-}" ] && echo "[ABA] $prefix: $main_msg $*" >> "$ABA_TRACE_FILE" 2>/dev/null

	#[ "$*" ] && newline=  # Note, '-n' only make sense for a single line

	# Print follow-up lines with calculated indentation
	for line in "$@"; do
		echo_$col "[ABA] ${indent}${line}" >&2
	done
}

# Once per boot. /tmp is cleared on reboot, which drops the stamp.
# aba and abatui both call this. The text stays a plain warning so the
# TUI startup splash does not swallow it.
aba_warn_sudo() {
	local _sudo_warn="/tmp/.aba-${USER:-$(id -un)}/.sudo-warned"
	[ -n "${SUDO:-}" ] || return 0
	sudo -n true 2>/dev/null && return 0
	[ -f "$_sudo_warn" ] && return 0
	echo "[ABA] Warning: Passwordless sudo is not configured." >&2
	_aba_sudo_emphasize "[ABA] Passwordless sudo is recommended, or run as root."
	echo "[ABA] Otherwise sudo may ask for your password again." >&2
	mkdir -p "$(dirname "$_sudo_warn")"
	touch "$_sudo_warn"
}

# The progress view has no way to type a sudo password. A timestamp that
# is valid at startup can expire during a long run, so this is called
# again before each root command, not once per boot.
# --now is the progress launcher, which has not exported ABA_PROGRESS_FIFO
# yet and must return to the menu instead of exiting.
# The CLI is unchanged: a password prompt still works in a terminal.
# Returns 0 when sudo may proceed. With --now, returns 1 when it must not.
# Inside a progress command, a failure aborts that command.
aba_tui_sudo_ready() {
	local now=""
	[ "${1:-}" = "--now" ] && now=1
	if [ -z "$now" ] && [ -z "${ABA_PROGRESS_FIFO:-}" ]; then
		return 0
	fi
	[ "$(id -u)" -eq 0 ] && return 0
	if sudo -n true 2>/dev/null; then
		return 0
	fi
	if [ -n "$now" ]; then
		return 1
	fi
	aba_abort "Passwordless sudo is required for this step." \
		"The progress view cannot ask for a sudo password." \
		"Configure passwordless sudo, or run the command" \
		"in a terminal."
}

# Local root command. The TUI check is inside aba_tui_sudo_ready.
# A remote host's sudo is a different login and does not come through here.
# Do not call this inside $(...). An abort there only exits the substitution.
aba_sudo() {
	aba_tui_sudo_ready
	$SUDO "$@"
}

# Setup offer. ./install sources the same file before this one is loaded.
# shellcheck disable=SC1091
source "$(dirname "${BASH_SOURCE[0]}")/sudo-offer.sh"

#aba_warn() {
#	local prefix=Warning
#	[ "$1" = "-p" ] && prefix="$2" && shift 2
#	local main_msg="$1"
#	shift
#
#	# Main error message in red to stderr
#	echo_red "[ABA] $prefix: $main_msg" >&2
#
#	# Indented follow-up lines, also red, to stderr
#	for line in "$@"; do
#		echo_red "[ABA]          $line" >&2
#	done
#
#	sleep 1
#}


if ! [[ "$PATH" =~ "$HOME/bin:" ]]; then
	aba_debug "$0: Adding $HOME/bin to \$PATH for user $(whoami)" >&2
	PATH="$HOME/bin:$PATH"
fi

umask 077

vm_name() {
	# For SNO the hostname equals the cluster name; avoid doubling (e.g. sno1-sno1)
	local cluster=$1 host=$2
	[ "${CP_REPLICAS:-${num_masters:-0}}" = "1" ] && [ "${WORKER_REPLICAS:-${num_workers:-0}}" = "0" ] && echo "$host" || echo "${cluster}-${host}"
}

# Hostname of node i (1-based, masters first).
# Caller has already loaded cluster.conf. SNO's only node is the cluster name.
# Every other node is <master_prefix>N or <worker_prefix>N. Agent-config
# templates print the list from cluster_host_names; they do not rebuild it.
cluster_host_name() {
	local i=$1
	if [ "$i" -le "$num_masters" ]; then
		if [ "$num_masters" -eq 1 ] && [ "$num_workers" -eq 0 ]; then
			printf '%s\n' "$cluster_name"
			return 0
		fi
		printf '%s\n' "${master_prefix}${i}"
		return 0
	fi
	printf '%s\n' "${worker_prefix}$(( i - num_masters ))"
}

# Every node hostname, masters first, one per line.
# One line per name so a cluster with no workers does not end on a blank
# line. A blank line would be dropped by $(...).
cluster_host_names() {
	local i=1 total=$(( num_masters + num_workers ))
	while [ "$i" -le "$total" ]; do
		cluster_host_name "$i"
		i=$(( i + 1 ))
	done
}

# Print export lines for the VM identity in cluster.conf.
# aba delete removes install-config.yaml and agent-config.yaml. cluster.conf
# still has the counts and prefixes, so aba ls can ask the hypervisor about
# the same names create-agent-config.sh wrote.
vm_names_from_cluster_conf() {
	local cluster_name num_masters num_workers master_prefix worker_prefix
	local cp_names worker_names i host

	[ -s cluster.conf ] || { echo "cluster.conf is missing" >&2; return 1; }
	# shellcheck disable=SC1090
	source <(normalize-cluster-conf)
	[ -n "${cluster_name:-}" ] || { echo "cluster_name is missing from cluster.conf" >&2; return 1; }
	# An empty count is 0 in arithmetic, which would list no VMs.
	case "${num_masters:-}" in
		''|*[!0-9]*) echo "num_masters must be set in cluster.conf" >&2; return 1 ;;
	esac
	case "${num_workers:-}" in
		''|*[!0-9]*) echo "num_workers must be set in cluster.conf" >&2; return 1 ;;
	esac

	cp_names=
	worker_names=
	i=1
	while IFS= read -r host; do
		if [ "$i" -le "$num_masters" ]; then
			if [ -n "$cp_names" ]; then
				cp_names="$cp_names $host"
			else
				cp_names=$host
			fi
		else
			if [ -n "$worker_names" ]; then
				worker_names="$worker_names $host"
			else
				worker_names=$host
			fi
		fi
		i=$(( i + 1 ))
	done < <(cluster_host_names)

	printf 'export CLUSTER_NAME=%q\n' "$cluster_name"
	printf 'export CP_REPLICAS=%q\n' "$num_masters"
	printf 'export WORKER_REPLICAS=%q\n' "$num_workers"
	printf 'export num_masters=%q\n' "$num_masters"
	printf 'export num_workers=%q\n' "$num_workers"
	printf 'export CP_NAMES=%q\n' "$cp_names"
	printf 'export WORKER_NAMES=%q\n' "$worker_names"
}

# Load CLUSTER_NAME / CP_NAMES / WORKER_NAMES for vm_ls.
# The generated YAML wins. After aba delete only cluster.conf remains.
vm_load_names() {
	local _names
	[ -n "${CLUSTER_NAME:-}" ] && return 0
	if [ -s install-config.yaml ] && [ -s agent-config.yaml ]; then
		"$ABA_ROOT/scripts/cluster-config-check.sh" || return 1
		eval "$("$ABA_ROOT/scripts/cluster-config.sh")" || return 1
		return 0
	fi
	if [ -s cluster.conf ]; then
		_names=$(vm_names_from_cluster_conf) || return 1
		eval "$_names"
		return 0
	fi
	aba_abort "Cannot list VMs: install-config.yaml, agent-config.yaml, and cluster.conf are missing"
}

_vm_annotation() {
	local role=$1
	local cluster_type
	if [ "${CP_REPLICAS:-3}" = "1" ] && [ "${WORKER_REPLICAS:-0}" = "0" ]; then
		cluster_type=sno
	elif [ "${WORKER_REPLICAS:-0}" = "0" ]; then
		cluster_type=compact
	else
		cluster_type=standard
	fi
	local aba_ver
	aba_ver="$(cat "$ABA_ROOT/VERSION" 2>/dev/null || echo unknown)"
	local role_label
	[ "$role" = "control" ] && role_label="Control" || role_label="Worker"
	cat <<-EOF
	OpenShift ${role_label} Node (${cluster_type}), initial version v${ocp_version}
	Installed by ABA v${aba_ver} (github.com/sjbylo/aba) on $(date)
	Console: https://console-openshift-console.apps.${CLUSTER_NAME}.${base_domain}
	API: https://api.${CLUSTER_NAME}.${base_domain}:6443
	Manage from $(hostname):${PWD} — aba -d ${CLUSTER_NAME} [info|startup|shutdown|delete]
	EOF
}

# Select which VM hosts to operate on based on workers=/masters= args.
# Sets the caller's $hosts variable. Defaults to all VMs (workers + masters).
_select_vm_hosts() {
	if [ "${workers:-}" ]; then
		hosts="$WORKER_NAMES"
	elif [ "${masters:-}" ]; then
		hosts="$CP_NAMES"
	else
		hosts="${WORKER_NAMES:+$WORKER_NAMES }$CP_NAMES"
	fi
	if [ -z "$hosts" ]; then
		hosts="$CP_NAMES"
	fi
	return 0
}

# Output names of VMs that are currently poweredOn (VMware).
# Requires: govc, jq, $CLUSTER_NAME, vm_name()
vmw_running_vms() {
	local name vm power_state
	for name in "$@"; do
		vm=$(vm_name "$CLUSTER_NAME" "$name")
		power_state=$(govc vm.info -json "$vm" 2>/dev/null | jq -r '.virtualMachines[0].runtime.powerState' || true)
		if [ "$power_state" = "poweredOn" ]; then
			echo "$name"
		fi
	done
}

# Output names of VMs that are currently running (KVM).
# Requires: virsh, $CLUSTER_NAME, $LIBVIRT_URI, vm_name()
kvm_running_vms() {
	local name vm _state
	for name in "$@"; do
		vm=$(vm_name "$CLUSTER_NAME" "$name")
		_state=$(virsh -c "$LIBVIRT_URI" domstate "$vm" 2>/dev/null || true)
		if [ "$_state" = "running" ]; then
			echo "$name"
		fi
	done
}

# Shared sanitizer for normalize-*-conf() pipelines.  Reads config lines from
# stdin, cleans them up, and prepends "export " to each line.
#
# Steps:
#   1. Remove full-line comments (lines starting with optional whitespace then #)
#   2. Delete blank/whitespace-only lines
#   3. Strip leading whitespace (config files may be indented)
#   4. Strip trailing whitespace
#   5. Strip trailing comments outside single-quoted values
#      e.g. reg_pw='pass#word' # comment  ->  reg_pw='pass#word'
#      The regex skips over paired single-quote groups so # inside quotes is preserved
#   6. Strip trailing whitespace again (residue left after comment removal)
#   7. Prepend "export " to each surviving line
_normalize_export() {
	sed -E \
		-e "s/^\s*#.*//g" \
		-e '/^[ \t]*$/d' \
		-e "s/^[ \t]*//g" \
		-e "s/[ \t]*$//g" \
		-e "s/^(([^']*'[^']*')*[^']*)#.*$/\1/" \
		-e "s/[ \t]*$//g" \
		-e "s/^/export /"
}

# Read one raw key from a conf file. No coercion, no default, no abort.
# Same comment/quote/trim rules as _normalize_export.
# Prints the value (empty if the key is present but blank). Returns 1 if the
# file or key is missing — the caller decides whether that is fatal.
# Usage: fetch_value KEY FILE
fetch_value() {
	local key="$1" file="$2" line val

	[[ "$key" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || return 1
	[ -f "$file" ] || return 1

	line=$(_normalize_export < "$file" | grep -m1 -E "^export ${key}=") || true
	[ -n "$line" ] || return 1

	val="${line#export ${key}=}"
	if [[ "$val" == \'*\' ]]; then
		val="${val:1:${#val}-2}"
	elif [[ "$val" == \"*\" ]]; then
		val="${val:1:${#val}-2}"
	fi
	printf '%s\n' "$val"
}

# oc-mirror platform name. Empty follows this machine. x86_64 is amd64.
# Prints the name, or nothing. Returns 1 when the name is not one oc-mirror accepts.
mirror_arch_platform() {
	case "${1:-}" in
		"") ;;
		amd64|arm64|ppc64le|s390x) printf '%s\n' "$1" ;;
		x86_64) printf '%s\n' amd64 ;;
		*) return 1 ;;
	esac
}

# uname -m form of an oc-mirror platform. Client URL paths use this
# (x86_64, aarch64). Filenames use the platform name (amd64, arm64).
mirror_arch_uname() {
	case "${1:-}" in
		amd64) printf '%s\n' x86_64 ;;
		arm64) printf '%s\n' aarch64 ;;
		ppc64le|s390x) printf '%s\n' "$1" ;;
		*) return 1 ;;
	esac
}

# --arch for this command. Empty follows this machine.
# A mirror_arch= line in a config file is not used.
apply_mirror_arch() {
	local _ma="${ABA_ARCH:-}"
	if ! mirror_arch=$(mirror_arch_platform "$_ma"); then
		aba_abort "--arch $_ma is not amd64, arm64, ppc64le, or s390x."
	fi
	export mirror_arch
}

# Pull architecture $2 of image $1 and save it to $3.
# $4 "gzip" writes a gzipped docker archive. Anything else is podman save -o.
# The name is pointed back at the image that was tagged before the pull,
# so this host's store does not keep the other architecture.
podman_save_arch() {
	local image="$1" arch="$2" output="$3" mode="${4:-}"
	local prev="" new="" rc=0
	prev=$(podman image inspect --format '{{.Id}}' "$image" 2>/dev/null || true)
	podman pull --arch "$arch" "$image" || return 1
	new=$(podman image inspect --format '{{.Id}}' "$image") || return 1
	if [ "$mode" = gzip ]; then
		if ! (set -o pipefail; podman save "$new" | gzip > "${output}.tmp") || ! gzip -t "${output}.tmp"; then
			rm -f "${output}.tmp"
			rc=1
		else
			mv "${output}.tmp" "$output"
		fi
	else
		podman save -o "$output" "$new" || rc=1
	fi
	if [ "$prev" != "$new" ]; then
		if [ -n "$prev" ]; then
			podman tag "$prev" "$image" || true
		fi
		podman rmi "$new" >/dev/null 2>&1 || true
	fi
	return "$rc"
}

# Major number from an OCP version ("4.21.14" or "5.0.3" → "4" / "5").
# Pass a version, or omit to use $ocp_version. Prints nothing if unknown.
ocp_major_of() {
	local ver="${1:-${ocp_version:-}}"
	[ -n "$ver" ] || return 0
	printf '%s\n' "${ver%%.*}"
}

# If machine_network is a CIDR (10.0.0.0/20), split it in the current shell
# into machine_network (address) and prefix_length. No-op when already split.
# Not a normalize output (ADR-005): callers that validate or use the prefix
# invoke this after sourcing normalize-*-conf.
apply_cidr_split() {
	local cidr="${1:-${machine_network:-}}"
	[[ "$cidr" == */* ]] || return 0
	machine_network="${cidr%/*}"
	prefix_length="${cidr#*/}"
	export machine_network prefix_length
}

# sno | compact | standard from replica counts.
# Args optional; defaults to $num_masters and $num_workers (0 if unset —
# missing num_masters is verify-cluster-conf's abort, not a silent default).
cluster_type() {
	local masters="${1:-${num_masters:-0}}"
	local workers="${2:-${num_workers:-0}}"
	if [ "$masters" = "1" ] && [ "$workers" = "0" ]; then
		echo sno
	elif [ "$workers" = "0" ] && [ "$masters" -ge 3 ]; then
		echo compact
	else
		echo standard
	fi
}

is_sno() {
	[ "$(cluster_type "$@")" = "sno" ]
}

# Prompts are on only when ask is set and this run did not pass -y.
ask_is_on() {
	[ -z "${ASK_OVERRIDE:-}" ] && [ -n "${ask:-}" ]
}

normalize-aba-conf() {
	# Output only the values from aba.conf (with defaults for backwards compat).
	# Coerce the same key (ask=0/false, domain case). Do not emit derived names
	# (ocp_major, prefix_length) — those are helpers. See ADR-005.
	# The repo file. A work directory does not keep its own copy.
	local _aba_conf="$ABA_ROOT/aba.conf"
	[ ! -s "$_aba_conf" ] && echo "ask=true" && return 0  # if aba.conf is missing, output a safe default, "ask=true"

	# Sanitize config and normalize boolean flags (users may write =0/=1/=true/=false).
	# RFC 1123: domain must be lowercase for Kubernetes.
	_normalize_export < "$_aba_conf" | \
		sed -E	\
			-e "s/ask=0\b/ask=/g" -e "s/ask=false/ask=/g" \
			-e "s/ask=1\b/ask=true/g" \
			-e "s/excl_platform=0\b/excl_platform=/g" -e "s/excl_platform=false/excl_platform=/g" \
			-e "s/excl_platform=1\b/excl_platform=true/g" \
			-e "s/excl_operators=0\b/excl_operators=/g" -e "s/excl_operators=false/excl_operators=/g" \
			-e "s/excl_operators=1\b/excl_operators=true/g" \
			-e "s/excl_additional=0\b/excl_additional=/g" -e "s/excl_additional=false/excl_additional=/g" \
			-e "s/excl_additional=1\b/excl_additional=true/g" \
			-e "s/verify_conf=0\b/verify_conf=off/g" -e "s/verify_conf=false/verify_conf=off/g" \
			-e "s/verify_conf=1\b/verify_conf=all/g" -e "s/verify_conf=true/verify_conf=all/g" \
			-e 's/^(export domain=)(.*)/\1\L\2/'

	# Default verify_conf to "all" if not set or empty in config
	grep -q '^verify_conf=\S' "$_aba_conf" 2>/dev/null || echo "export verify_conf=all"
	# A file with no distribution= line is OpenShift.
	grep -q '^distribution=\S' "$_aba_conf" 2>/dev/null || echo "export distribution=ocp"
}

warn_if_cluster_unstable() {
	local _co_unavail
	aba_debug "Running: oc get co --no-headers (cluster stability check)"
	_co_unavail=$(oc get co --no-headers 2>/dev/null | awk '$3 != "True" { printf "%s ", $1 }')
	if [ -n "${_co_unavail% }" ]; then                 # trim trailing space before checking
		aba_warn "Cluster is still reconciling -- some ClusterOperators are not yet available: ${_co_unavail% }. Check: oc get co"  # trim trailing space
	fi

	aba_debug "Running: oc get mcp (MCP update check)"
	if oc get mcp -o jsonpath='{.items[*].status.conditions[?(@.type=="Updating")].status}' 2>/dev/null \
		| grep -q True; then
		aba_warn "MachineConfigPool is updating -- nodes may be restarting. If this fails, retry after: oc wait mcp --all --for=condition=Updated"
	fi
}

# Check if the cluster install is truly complete (all operators healthy).
# Returns 0 if ready, 1 if not. Requires oc to be authenticated.
# Uses individual ClusterOperators (oc get co) directly — the ClusterVersion
# object lags behind operator state and produces false negatives.
cluster_is_ready() {
	local _raw _unavail _progressing _degraded

	aba_debug "Running: oc get co (readiness check)"

	# For each ClusterOperator, extract "Available Progressing Degraded" as one line.
	# Example output: "True False False\nTrue False False\n..." (one line per CO).
	_raw=$(oc get co -o jsonpath='{range .items[*]}{.status.conditions[?(@.type=="Available")].status} {.status.conditions[?(@.type=="Progressing")].status} {.status.conditions[?(@.type=="Degraded")].status}{"\n"}{end}' 2>/dev/null) || return 1
	[ -n "$_raw" ] || return 1

	# Count operators not meeting each criterion
	_unavail=$(echo "$_raw" | awk '{print $1}' | grep -cv '^True$' || true)
	_progressing=$(echo "$_raw" | awk '{print $2}' | grep -c '^True$' || true)
	_degraded=$(echo "$_raw" | awk '{print $3}' | grep -c '^True$' || true)

	aba_debug "cluster_is_ready: Unavail=$_unavail Progressing=$_progressing Degraded=$_degraded"

	[ "$_unavail" -eq 0 ] && [ "$_progressing" -eq 0 ] && [ "$_degraded" -eq 0 ]
}

# Returns 0 when no MachineConfigPool is updating (all nodes settled).
mcp_is_updated() {
	! oc get mcp -o jsonpath='{.items[*].status.conditions[?(@.type=="Updating")].status}' 2>/dev/null | grep -q True
}

# Relaxed health check: only verifies the cluster API is reachable and functional.
# Use for upgrade pre-checks where "Available=True" is sufficient — a cluster with
# Progressing operators or a flapping Degraded operator can still accept upgrades.
# Reserve cluster_is_ready() for install-completion detection (strict).
cluster_is_accessible() {
	local _cv_available

	aba_debug "Running: oc get clusterversion (accessibility check)"

	_cv_available=$(oc get clusterversion version -o jsonpath='{.status.conditions[?(@.type=="Available")].status}' 2>/dev/null)
	[ "$_cv_available" = "True" ] || return 1

	return 0
}

# Check that ClusterVersion is not actively reconciling.
# Use after changes that trigger CVO reconciliation (OSUS install, CA/proxy patches)
# to wait until the CVO settles before issuing an upgrade command.
cluster_not_progressing() {
	local _cv_progressing

	aba_debug "Running: oc get clusterversion (progressing check)"

	_cv_progressing=$(oc get clusterversion version -o jsonpath='{.status.conditions[?(@.type=="Progressing")].status}' 2>/dev/null)
	[ "$_cv_progressing" = "False" ]
}

# Install was launched (aba install or aba mon) and has not been marked done.
# A directory that only has an ISO has no .install-started, so it is not pending.
# Usage: cluster_install_pending [dir]
cluster_install_pending() {
	local _dir="${1:-$PWD}"
	[[ -f "$_dir/.install-started" && ! -f "$_dir/.install-complete" ]]
}

# The previous ISO's kubeconfig is a different generation. The live
# auth.backup is the unmodified file from the image just built and stays.
# Missing files are a no-op. Does not externalize and does not touch markers.
remove_previous_iso_kubeconfig() {
	local _assets="${ASSETS_DIR:-iso-agent-based}"
	rm -f "$_assets.backup/auth/kubeconfig" "$_assets.backup/auth.backup/kubeconfig"
}

# Auto-detect that a cluster install has completed.
# Probes only when .install-started exists and .install-complete does not.
# If the cluster is ready, create the marker, drop the previous ISO kubeconfig,
# and externalize state.
# Usage: auto_complete_install <cluster-dir>  (absolute or relative to ABA_ROOT)
auto_complete_install() {
	local dir="${1:?usage: auto_complete_install <dir>}"
	local abs_dir

	# Resolve to absolute path
	if [[ "$dir" == /* ]]; then
		abs_dir="$dir"
	else
		abs_dir="${ABA_ROOT:-$PWD}/$dir"
	fi

	# Already completed — nothing to do
	[[ -f "$abs_dir/.install-complete" ]] && return 0
	# No install was launched. Do not probe.
	cluster_install_pending "$abs_dir" || return 1

	local _prev_pwd="$PWD"
	local saved_kc="${KUBECONFIG:-}"
	local _aci_rc=1
	cd "$abs_dir" || return 1
	if use_cluster_auth; then
	# Quick connectivity check — bail fast if API is unreachable
		if oc version --request-timeout=5s >/dev/null 2>&1 && cluster_is_ready; then
		touch "$abs_dir/.install-complete"
			aba_info "Detected cluster install completed"
			aba_debug "Detected cluster install completed — created .install-complete marker."
			remove_previous_iso_kubeconfig
		# Externalize state if not already done
		if [[ ! -L "$abs_dir/clusterstate" ]]; then
				externalize_cluster_state || true
		fi
			_aci_rc=0
		fi
		release_cluster_auth
	fi

	if [[ -n "$saved_kc" ]]; then
		export KUBECONFIG="$saved_kc"
	else
		unset KUBECONFIG
	fi
	cd "$_prev_pwd" || true
	return $_aci_rc
}

verify-aba-conf() {
	apply_cidr_split
	[ "$verify_conf" = "off" ] && return 0
	local _aba_conf="$ABA_ROOT/aba.conf"
	[ -f "$_aba_conf" ] && [ ! -s "$_aba_conf" ] && echo_red "$_aba_conf file is empty!" && return 1
	[ ! -s "$_aba_conf" ] && return 0

	local ret=0

	# Do not substitute stable/latest. Latest differs by channel, and save
	# records the choice in the mirror. See devel/01-SPEC.md (ocp_version semantics).
	dist_version_is_valid "$ocp_version" "$ocp_channel" || { echo_red "Error: ocp_version is missing or invalid in aba.conf. Set it with --version <x.y.z> or -v latest|previous." >&2; ret=1; }
	dist_channel_is_valid "$ocp_channel" || { echo_red "Error: ocp_channel is missing or invalid in aba.conf. Set it with --channel <stable|fast|candidate> or use -c." >&2; ret=1; }
	echo "$platform"    | grep -q -E "^(bm|vmw|kvm)$" || { echo_red "Error: platform incorrectly set or missing in aba.conf: [$platform]" >&2; ret=1; }
	case "${distribution:-ocp}" in
		ocp|okd) ;;
		*) echo_red "Error: distribution incorrectly set in aba.conf: [$distribution]" >&2; ret=1 ;;
	esac
	local _tp
	_tp="$(dist_target_problem "$platform")" || { echo_red "Error: $_tp" >&2; ret=1; }
	[ ! "$pull_secret_file" ] && { echo_red "Error: pull_secret_file missing in aba.conf" >&2; ret=1; }

	if [ "$op_sets" ]; then
		echo "$op_sets" | grep -q -E "^[a-z0-9,-]+" || { echo_red "Error: op_sets invalid in aba.conf: [$op_sets]" >&2; ret=1; }
		for f in $(echo $op_sets | tr , " ")
		do
			[ "$f" = "all" ] && continue # Skip checking this since 'all' means all operators
			test -s "$ABA_ROOT/templates/operator-set-$f" || { echo_red "Error: No such operator set [templates/operator-set-$f]!" >&2; ret=1; }
		done
	fi

	if [ "$ops" ]; then
		local _op
		for _op in $(echo "$ops" | tr , " "); do
			_valid_operator_name "$_op" || { echo_red "Error: invalid operator name '$_op' in aba.conf" >&2; ret=1; }
		done
	fi

	[ "$domain" ] && ! _valid_domain "$domain" && { echo_red "Error: domain is invalid in aba.conf [$domain]" >&2; ret=1; }

	# Check for ip addr
	[ "$machine_network" ] && ! echo $machine_network | grep -q -E '^([0-9]{1,3}\.){3}[0-9]{1,3}$' && { echo_red "Error: machine_network is invalid in aba.conf" >&2; ret=1; }
	# Check for number between 0 and 32
	[ "$prefix_length" ] && ! echo $prefix_length | grep -q -E '^([0-9]|[1-2][0-9]|3[0-2])$' && { echo_red "Error: prefix_length is invalid in aba.conf [$prefix_length]" >&2; ret=1; }
	# Check for comma separated list of either IPs or domains/hostnames
	[ "$ntp_servers" ] && ! echo $ntp_servers | grep -q -E '^([A-Za-z0-9.-]+|\b([0-9]{1,3}\.){3}[0-9]{1,3}\b)(,([A-Za-z0-9.-]+|\b([0-9]{1,3}\.){3}[0-9]{1,3}\b))*$' && \
			{ echo_red "Error: ntp_servers is invalid in aba.conf [$ntp_servers]" >&2; ret=1; }

	REGEX='^(([A-Za-z0-9][A-Za-z0-9.-]*\.[A-Za-z]{2,})|([A-Za-z0-9-]+)|([0-9]{1,3}(\.[0-9]{1,3}){3}))(,(([A-Za-z0-9][A-Za-z0-9.-]*\.[A-Za-z]{2,})|([A-Za-z0-9-]+)|([0-9]{1,3}(\.[0-9]{1,3}){3})))*$'
	PERL_DNS_IP_REGEX='^(?:25[0-5]|2[0-4]\d|1\d{2}|[0-9]{1,2})(?:\.(?:25[0-5]|2[0-4]\d|1\d{2}|[0-9]{1,2})){3}(?:,(?:25[0-5]|2[0-4]\d|1\d{2}|[0-9]{1,2})(?:\.(?:25[0-5]|2[0-4]\d|1\d{2}|[0-9]{1,2})){3})*$'
	#[ "$dns_servers" ] && echo $dns_servers | grep -q -E '^([0-9]{1,3}\.){3}[0-9]{1,3}(,([0-9]{1,3}\.){3}[0-9]{1,3})*$' || { echo_red "Error: dns_servers is invalid in aba.conf [$dns_servers]" >&2; ret=1; }
	[ "$dns_servers" ] && ! echo $dns_servers | grep -q -P $PERL_DNS_IP_REGEX && { echo_red "Error: dns_servers is invalid in aba.conf [$dns_servers]" >&2; ret=1; }
	[ "$next_hop_address" ] && ! echo $next_hop_address | grep -q -E '^([0-9]{1,3}\.){3}[0-9]{1,3}$' && { echo_red "Error: next_hop_address is invalid in aba.conf [$next_hop_address]" >&2; ret=1; }


	return $ret
}

_expand_tilde() {
	case "$1" in
		"~/"*) echo "$HOME/${1#\~/}" ;;    # ~/foo → /home/user/foo
		"~")   echo "$HOME" ;;
		*)     echo "$1" ;;
	esac
}

normalize-mirror-conf()
{
	# Output only the values from mirror.conf (with defaults for backwards compat).
	# Derived/computed values (e.g. regcreds_dir) belong in the calling script, not here.

	grep -q '^reg_vendor=' mirror.conf 2>/dev/null	|| echo export reg_vendor=auto

	[ ! -s mirror.conf ] &&                                                              return 0

	(
		# Sanitize config, then:
		#   - Mask empty/~/whitespace data_dir to \~ (expanded on remote host later)
		#   - Ensure reg_path starts with / (user convenience: reg_path=mypath -> /mypath)
		_normalize_export < mirror.conf | \
			sed -E	\
				-e 's/^(export data_dir=)([[:space:]].*|#.*|~|$)/\1\\~/' \
				-e 's#^(export reg_path=)([^/ \t])#\1/\2#g'
	)

	# Phase 3 (ADR-007): override immutable fields from installed state
	# Resolve the mirror dir name: when called from a cluster dir (where mirror.conf
	# is a symlink to ../mirror/mirror.conf), follow the symlink to find the actual
	# mirror directory name. Without this, cluster dirs would look for state at
	# ~/.aba/mirror/<cluster-name>/state.sh which doesn't exist.
	local _mn
	if [ -L mirror.conf ]; then
		_mn=$(basename "$(dirname "$(readlink -f mirror.conf)")")
	else
		_mn=$(basename "$PWD")
	fi
	if [ -s "$HOME/.aba/mirror/$_mn/state.sh" ]; then
		_state_override_mirror "$_mn"
	fi
}

# TCP port. 1 through 65535, the same range the TUI already uses.
valid_port() {
	[[ "$1" =~ ^[0-9]+$ ]] || return 1
	[[ "$1" -ge 1 && "$1" -le 65535 ]] || return 1
}

verify-mirror-conf() {
	[ "$verify_conf" = "off" ] && return 0
	# If the file exists and is empty?
	#[ -f mirror.conf -a ! -s mirror.conf ] && echo_red "$PWD/mirror.conf file is empty!" && return 1  # Causes error when installing cluster directly form internet
	[ ! -s mirror.conf ] && return 0

	local ret=0

	[ ! "$reg_host" ] && echo_red "Error: reg_host value is missing in mirror.conf" >&2 && ret=1
	[ "$reg_host" ] && ! _valid_fqdn "$reg_host" && { echo_red "Error: reg_host is invalid in mirror.conf [$reg_host] — must be a fully qualified domain name" >&2; ret=1; }

	if [ "$reg_port" ] && ! valid_port "$reg_port"; then
		aba_abort "reg_port is invalid in mirror.conf [$reg_port]" \
			"A registry port is an integer from 1 to 65535."
	fi

	####[ ! "$reg_ssh_user" ] && echo_red "Error: reg_ssh_user not defined!" >&2 && ret=1   # This should never happen as the user name (whoami) is added above if its empty.

	[ "$reg_root" ] && [ ! "$data_dir" ] &&  echo_red "Error: 'reg_root' is deprecated. Use 'data_dir' instead in 'mirror/mirror.conf'" >&2 && ret=1 

	[ "$data_dir" ] && { _valid_abs_path "$data_dir" || { echo_red "Error: data_dir is invalid in mirror.conf [$data_dir]" >&2; ret=1; }; }

	# Same rule as the TUI and --reg-path. Do not copy the test.
	_reg_path_abort_if_slash "$reg_path"

	[ "$reg_path" ] && { _valid_abs_path "$reg_path" || { echo_red "Error: reg_path is invalid in mirror.conf [$reg_path]" >&2; ret=1; }; }

	[ "$reg_ssh_key" ] && { _valid_abs_path "$reg_ssh_key" || { echo_red "Error: reg_ssh_key is invalid in mirror.conf [$reg_ssh_key]" >&2; ret=1; }; }

	[ "$reg_vendor" ] && { _valid_reg_vendor "$reg_vendor" || { echo_red "Error: reg_vendor must be auto, quay, docker, ${_OMR_VENDOR}, or existing in mirror.conf [$reg_vendor]" >&2; ret=1; }; }

	# Quay's mirror-registry passes the password through shell+Ansible without escaping.
	# These chars break install or silently corrupt the password (upstream bug).
	# omr and docker handle passwords safely, so skip this check for those vendors.
	if [ "$reg_pw" ] && [[ "$(resolved_reg_vendor)" != "docker" && "$(resolved_reg_vendor)" != "$_OMR_VENDOR" ]]; then
		case "$reg_pw" in
			*\`*) echo_red "Error: reg_pw contains a backtick (\`) which breaks Quay install. Remove it or use reg_vendor=docker." >&2; ret=1 ;;
			*'"'*) echo_red "Error: reg_pw contains a double-quote (\") which breaks Quay install. Remove it or use reg_vendor=docker." >&2; ret=1 ;;
			*"'"*) echo_red "Error: reg_pw contains a single-quote (') which breaks Quay install. Remove it or use reg_vendor=docker." >&2; ret=1 ;;
			*'$'*) echo_red "Error: reg_pw contains a dollar sign (\$) which breaks Quay install. Remove it or use reg_vendor=docker." >&2; ret=1 ;;
		esac
	fi

	return $ret
}

# An empty reg_user reaches the registry install verbatim (--initUser, -init-user
# and htpasswd, locally and over SSH), creating the appliance with a blank admin
# user, while reg_post_install() goes on to record init in regcreds and state.sh.
# templates/mirror.conf.j2 ships reg_user=init; apply the same default here, to
# the resolved value, so it does not depend on how the assignment was spelled.
resolved_reg_user() {
	local user="$reg_user"
	if [ ! "$user" ]; then user=init; fi
	printf '%s\n' "$user"
}

# Resolve reg_vendor to the actual registry type for this host.
# User intent (auto/quay/docker/omr/existing) stays in mirror.conf unchanged.
# This function is the ONLY place where "auto" is resolved to a concrete vendor.
resolved_reg_vendor() {
	local vendor="${reg_vendor:-auto}"
	if [ "$vendor" = "auto" ]; then
		case "$(uname -m)" in
			aarch64|arm64) vendor=docker ;;
			*)             vendor=quay ;;
		esac
	fi
	echo "$vendor"
}

normalize-cluster-conf()
{
	# Output only the values from cluster.conf (with defaults).
	# CIDR split (prefix_length) is apply_cidr_split(), not an output here.

	if [ ! -s cluster.conf ]; then
		echo 'export image_source=mirror'
		return 0
	fi

	# Sanitize config. RFC 1123: base_domain must be lowercase for Kubernetes.
	# machine_network is left as written (CIDR or address). Call apply_cidr_split
	# when a caller needs the address and prefix_length separately.
	_normalize_export < cluster.conf | \
		sed -E	\
			-e 's/^(export base_domain=)(.*)/\1\L\2/'

	# Default image_source if not in cluster.conf
	grep -q '^image_source=' cluster.conf || echo 'export image_source=mirror'

	# Default hostPrefix if not in cluster.conf
	grep -q '^hostPrefix=' cluster.conf || echo 'export hostPrefix=23'

	# Phase 3 (ADR-007): override immutable fields from installed state.
	# Only apply if this cluster dir has the 'clusterstate' symlink — it points
	# directly to the correct ~/.aba/clusters/<name>.<domain>/ directory.
	if [ -L clusterstate ] && [ -s clusterstate/state.sh ]; then
		local _cn _bd
		_cn=$(grep '^cluster_name=' clusterstate/state.sh 2>/dev/null | head -1 | cut -d= -f2)
		_bd=$(grep '^base_domain=' clusterstate/state.sh 2>/dev/null | head -1 | cut -d= -f2)
		[ "$_cn" ] && [ "$_bd" ] && _state_override_cluster "$_cn" "$_bd"
	fi
}

# True if the cluster uses a mirror registry (not direct/proxy).
image_source_is_mirror() {
	[[ "${image_source:-mirror}" != "direct" && "${image_source:-mirror}" != "proxy" ]]
}

# Set ssh_id_opts to the ssh identity options for cluster key file $1
# (ssh_key_file in cluster.conf, run from the cluster dir).
# Returns 1 with ssh_id_opts empty when there is no private key file: ssh then
# gets no -i and uses ssh-agent and the ~/.ssh default keys, as it did for a
# missing -i file. That keeps working for a public-key-only ssh_key_file
# (create-install-config.sh needs no more) and for the ~/.ssh/id_rsa default
# when the node takes another key. "-i <key>.pub" is not used: OpenSSH then
# fails when the private key is a default ~/.ssh/id_* file.
# Never aborts: the TUI calls it too.
# shellcheck disable=SC2034 # ssh_id_opts is read by the caller
cluster_ssh_id_opts() {
	local _key="${1/#\~/$HOME}"	# a default like "~/.ssh/id_rsa" can arrive unexpanded

	ssh_id_opts=()
	[ -s "$_key" ] || return 1
	ssh_id_opts=(-i "$_key")
}

# Print the mirror directory name.  Only meaningful when image_source_is_mirror.

# -----------------------------------------------------------------------------
# disk_hint / bond_mode resolution helpers
# -----------------------------------------------------------------------------

# Resolve a setting using node > role > global precedence.
# Usage: _resolve_node_setting <base> <hostname> <role>
# Example: _resolve_node_setting disk_hint master1 master
#   Checks: disk_hint_node_master1 > disk_hint_master > disk_hint
# Returns the first non-empty value found, or empty string.
_resolve_node_setting() {
	local base="$1" hostname="$2" role="$3"
	local varname val

	# Node-specific: e.g. disk_hint_node_master1
	# A hostname may contain '-'. That is not a legal shell name, and cluster.conf
	# is sourced as shell, so the key uses '_' instead: hostname e2e-bm-sno1 is
	# disk_hint_node_e2e_bm_sno1. DNS labels cannot contain '_', so this is only
	# the variable spelling, not the hostname.
	varname="${base}_node_${hostname}"
	varname=${varname//-/_}
	if [[ "$varname" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]; then
		val="${!varname:-}"
		[ "$val" ] && { echo "$val"; return 0; }
	fi

	# Role-level: e.g. disk_hint_master
	varname="${base}_${role}"
	val="${!varname:-}"
	[ "$val" ] && { echo "$val"; return 0; }

	# Global: e.g. disk_hint
	val="${!base:-}"
	[ "$val" ] && { echo "$val"; return 0; }

	return 0
}

# Parse a disk_hint value into a JSON object for rootDeviceHints.
# Path shorthand: /dev/sda → {"deviceName": "/dev/sda"}
# Criteria: path=/dev/sda,minSizeGigabytes=200 → {"deviceName": "/dev/sda", "minSizeGigabytes": 200}
# Prints JSON on stdout; returns non-zero with error on stderr on failure.
_parse_disk_hint() {
	local hint="$1"
	local -a valid_keys=(deviceName minSizeGigabytes maxSizeGigabytes model vendor serialNumber wwn hctl rotational)
	local -A seen
	local json="{"
	local first=true key val

	[ -z "$hint" ] && return 1

	# Path shorthand: value starts with / and contains no =
	if [[ "$hint" == /* && "$hint" != *=* ]]; then
		echo "{\"deviceName\": \"$hint\"}"
		return 0
	fi

	# Check if the value looks like criteria (contains recognized key=)
	# If it doesn't start with a recognized key=, treat as path shorthand
	local first_key="${hint%%=*}"
	local is_criteria=false
	for k in "${valid_keys[@]}" path; do
		if [ "$first_key" = "$k" ]; then
			is_criteria=true
			break
		fi
	done
	if ! $is_criteria; then
		# Not a recognized key= prefix, treat as deviceName path
		echo "{\"deviceName\": \"$hint\"}"
		return 0
	fi

	# Parse comma-separated key=value pairs
	local IFS=','
	local -a pairs
	read -ra pairs <<< "$hint"
	unset IFS

	for pair in "${pairs[@]}"; do
		key="${pair%%=*}"
		val="${pair#*=}"

		# Reject empty key or value
		if [ -z "$key" ] || [ -z "$val" ]; then
			echo "Error: empty key or value in disk_hint pair '$pair'" >&2
			return 1
		fi

		# path is an alias for deviceName
		if [ "$key" = "path" ]; then
			if [ "${seen[deviceName]+set}" ]; then
				echo "Error: both 'path' and 'deviceName' specified in disk_hint" >&2
				return 1
			fi
			key="deviceName"
		fi

		# Validate key is recognized
		local known=false
		for k in "${valid_keys[@]}"; do
			if [ "$key" = "$k" ]; then
				known=true
				break
			fi
		done
		if ! $known; then
			echo "Error: unknown disk_hint key '$key' (valid: ${valid_keys[*]})" >&2
			return 1
		fi

		# Reject duplicate keys
		if [ "${seen[$key]+set}" ]; then
			echo "Error: duplicate disk_hint key '$key'" >&2
			return 1
		fi
		seen[$key]=1

		# Type validation
		case "$key" in
			minSizeGigabytes|maxSizeGigabytes)
				if ! [[ "$val" =~ ^[1-9][0-9]*$ ]]; then
					echo "Error: $key must be a positive integer, got '$val'" >&2
					return 1
				fi
				;;
			rotational)
				if [[ "$val" != "true" && "$val" != "false" ]]; then
					echo "Error: rotational must be true or false, got '$val'" >&2
					return 1
				fi
				;;
		esac

		# Build JSON — integers and booleans unquoted, strings quoted
		if ! $first; then
			json+=", "
		fi
		first=false
		case "$key" in
			minSizeGigabytes|maxSizeGigabytes)
				json+="\"$key\": $val"
				;;
			rotational)
				json+="\"$key\": $val"
				;;
			*)
				json+="\"$key\": \"$val\""
				;;
		esac
	done

	json+="}"
	echo "$json"
	return 0
}

# Validate a bond mode string against known NMState values.
# Returns 0 if valid, 1 with error on stderr if not.
_validate_bond_mode() {
	local mode="$1"
	local -a valid_modes=(balance-rr active-backup balance-xor broadcast 802.3ad balance-tlb balance-alb)

	[ -z "$mode" ] && return 0

	for m in "${valid_modes[@]}"; do
		[ "$mode" = "$m" ] && return 0
	done

	echo "Error: invalid bond_mode '$mode' (valid: ${valid_modes[*]})" >&2
	return 1
}

# openshift-install wait-for status.
# 0: finished, caller continues.
# 8: Ctrl-C. Exit quietly with 8 so Make does not stamp success.
# other: return 1; the caller prints the error and exits with that status.
exit_unless_install_finished() {
	local ret=$1
	if [ "$ret" -eq 0 ]; then
		return 0
	fi
	if [ "$ret" -eq 8 ]; then
		exit 8
	fi
	return 1
}

# -----------------------------------------------------------------------------
# IP Address Math Helpers (pure bash, no external dependencies)
# -----------------------------------------------------------------------------

# Convert dotted-quad IP to a 32-bit integer: ip_to_int 10.0.2.12 => 167772684
ip_to_int() {
	local IFS='.'
	local -a o=($1)
	echo $(( (o[0] << 24) + (o[1] << 16) + (o[2] << 8) + o[3] ))
}

# Convert 32-bit integer back to dotted-quad: int_to_ip 167772684 => 10.0.2.12
int_to_ip() {
	local n=$1
	echo "$(( (n >> 24) & 255 )).$(( (n >> 16) & 255 )).$(( (n >> 8) & 255 )).$(( n & 255 ))"
}

# Check if an IP is within a CIDR: ip_in_cidr 10.0.2.12 10.0.0.0 20
# Args: IP  NETWORK_ADDR  PREFIX_LEN
# Returns 0 if IP is within the CIDR, 1 otherwise.
ip_in_cidr() {
	local ip_int=$(ip_to_int "$1")
	local net_int=$(ip_to_int "$2")
	local prefix=$3
	local mask=$(( 0xFFFFFFFF << (32 - prefix) & 0xFFFFFFFF ))
	[[ $(( ip_int & mask )) -eq $(( net_int & mask )) ]]
}

# Compute the broadcast (last) address of a CIDR: cidr_last_ip 10.0.2.200 30 => 10.0.2.203
cidr_last_ip() {
	local net_int=$(ip_to_int "$1")
	local prefix=$2
	local host_bits=$(( 32 - prefix ))
	local last=$(( net_int | ((1 << host_bits) - 1) ))
	int_to_ip $last
}

# Return the number of usable host addresses in a CIDR (excludes network + broadcast)
cidr_host_count() {
	local prefix=$1
	if (( prefix >= 31 )); then
		echo 0
	else
		echo $(( (1 << (32 - prefix)) - 2 ))
	fi
}

# Suggest a sensible starting IP for cluster nodes within a CIDR.
# Picks network_base + 100 to skip common infra addresses (routers, DNS, DHCP).
# If the range is too small for +100, falls back to 75% through the usable range.
# Args: NETWORK_ADDR  PREFIX_LEN
# Example: suggest_starting_ip 10.0.0.0 20 => 10.0.0.100
suggest_starting_ip() {
	local net_addr="$1" prefix="$2"
	local net_int=$(ip_to_int "$net_addr")
	local host_count=$(cidr_host_count "$prefix")
	[ "$host_count" -eq 0 ] && return 1
	local offset=100
	[ $offset -gt $host_count ] && offset=$(( host_count * 3 / 4 ))
	[ $offset -lt 1 ] && offset=1
	int_to_ip $(( net_int + offset ))
}

# Cross-validate networking fields against each other.
# Checks: starting_ip not network/broadcast, gateway in CIDR, IP collisions, VIP overlap.
# Reads cluster.conf variables from the environment (already sourced by caller).
# Returns 0 if consistent, 1 on error (all errors printed to stderr).
_validate_network_consistency() {
	local _ret=0
	local _net_int=$(ip_to_int "$machine_network")
	local _bcast=$(cidr_last_ip "$machine_network" "$prefix_length")
	local _start_int=$(ip_to_int "$starting_ip")
	local _total=$(( num_masters + num_workers ))

	# 1. Starting IP must not be the network or broadcast address
	if [ "$starting_ip" = "$machine_network" ]; then
		echo_red "Error: starting_ip ($starting_ip) is the network address of $machine_network/$prefix_length" >&2
		_ret=1
	fi
	if [ "$starting_ip" = "$_bcast" ]; then
		echo_red "Error: starting_ip ($starting_ip) is the broadcast address of $machine_network/$prefix_length" >&2
		_ret=1
	fi

	# 2. Gateway must be within the machine_network CIDR
	if [ -n "${next_hop_address:-}" ] && validate_ip "$next_hop_address" 2>/dev/null; then
		if ! ip_in_cidr "$next_hop_address" "$machine_network" "$prefix_length"; then
			echo_red "Error: next_hop_address ($next_hop_address) is outside the machine_network ($machine_network/$prefix_length)" >&2
			_ret=1
		fi
	fi

	# 3. Collision detection: build reserved IP list, check against node range
	local -A _reserved=()
	if [ -n "${next_hop_address:-}" ] && validate_ip "$next_hop_address" 2>/dev/null; then
		_reserved["$next_hop_address"]="next_hop_address (gateway)"
	fi
	if (( num_masters > 1 )); then
		[ -n "${api_vip:-}" ] && validate_ip "$api_vip" 2>/dev/null && _reserved["$api_vip"]="api_vip"
		[ -n "${ingress_vip:-}" ] && validate_ip "$ingress_vip" 2>/dev/null && _reserved["$ingress_vip"]="ingress_vip"
	fi

	local _i _node_ip
	for (( _i=0; _i<_total; _i++ )); do
		_node_ip=$(int_to_ip $(( _start_int + _i )))
		if [ -n "${_reserved[$_node_ip]:-}" ]; then
			echo_red "Error: node IP $_node_ip (node $((_i + 1)) of $_total) collides with ${_reserved[$_node_ip]}" >&2
			_ret=1
		fi
	done

	# 4. VIPs must not fall within the node IP range
	if (( num_masters > 1 && _total > 0 )); then
		local _last_node_int=$(( _start_int + _total - 1 ))
		for _vip_name in api_vip ingress_vip; do
			local _vip_val="${!_vip_name:-}"
			if [ -n "$_vip_val" ] && validate_ip "$_vip_val" 2>/dev/null; then
				local _vip_int=$(ip_to_int "$_vip_val")
				if (( _vip_int >= _start_int && _vip_int <= _last_node_int )); then
					echo_red "Error: $_vip_name ($_vip_val) falls within the node IP range ($starting_ip - $(int_to_ip $_last_node_int))" >&2
					_ret=1
				fi
			fi
		done
	fi

	return $_ret
}

# The _validate_network_consistency checks for a starting_ip list.  A list may
# leave gaps, so each check tests the listed node IPs, not a first-to-last range.
# Args: the node IPs (expand_starting_ips output), all inside machine_network.
# Returns 0 if consistent, 1 on error (all errors printed to stderr).
_validate_node_ip_list() {
	local _ret=0 _i=0 _ip _host _gw _vip_name _vip_val
	local _host_mask=$(( (1 << (32 - prefix_length)) - 1 ))

	# 1. No node IP may be the network or broadcast address
	for _ip in "$@"; do
		_host=$(( $(ip_to_int "$_ip") & _host_mask ))
		if (( _host == 0 )); then
			echo_red "Error: node IP $_ip in starting_ip is the network address of $machine_network/$prefix_length" >&2
			_ret=1
		elif (( _host == _host_mask )); then
			echo_red "Error: node IP $_ip in starting_ip is the broadcast address of $machine_network/$prefix_length" >&2
			_ret=1
		fi
	done

	# 2. Gateway must be within the machine_network CIDR
	if [ -n "${next_hop_address:-}" ] && validate_ip "$next_hop_address" 2>/dev/null; then
		if ! ip_in_cidr "$next_hop_address" "$machine_network" "$prefix_length"; then
			echo_red "Error: next_hop_address ($next_hop_address) is outside the machine_network ($machine_network/$prefix_length)" >&2
			_ret=1
		fi
	fi

	# 3. The gateway must not be a node IP.  Node IPs are canonical, so compare
	# the canonical gateway: 10.0.0.001 is node IP 10.0.0.1.
	_gw=$(normalize_ipv4 "${next_hop_address:-}") || _gw=""
	for _ip in "$@"; do
		_i=$(( _i + 1 ))
		if [ "$_ip" = "$_gw" ]; then
			echo_red "Error: node IP $_ip (node $_i of $#) collides with next_hop_address (gateway)" >&2
			_ret=1
		fi
	done

	# 4. VIPs must not be node IPs.  A VIP between two listed node IPs is fine.
	if (( num_masters > 1 )); then
		for _vip_name in api_vip ingress_vip; do
			_vip_val=$(normalize_ipv4 "${!_vip_name:-}") || continue
			if [[ " $* " == *" $_vip_val "* ]]; then
				echo_red "Error: $_vip_name (${!_vip_name}) is a node IP in starting_ip" >&2
				_ret=1
			fi
		done
	fi

	return $_ret
}

# Canonicalize a non-negative integer: strip leading zeros (08 → 8, 00 → 0).
# Empty input prints empty and returns 0 (caller decides if empty is allowed).
# Returns 1 if non-empty and not digits-only.
normalize_uint() {
	local n="$1"
	[[ -z "$n" ]] && { printf '\n'; return 0; }
	[[ "$n" =~ ^[0-9]+$ ]] || return 1
	printf '%s\n' "$((10#$n))"
}

# Canonicalize an IPv4 address: strip leading zeros per octet (10.0.0.08 → 10.0.0.8).
# Prints the normalized address on stdout. Returns 0 if valid, 1 if invalid.
# Uses 10# so bash never treats leading zeros as octal.
normalize_ipv4() {
	local ip="$1"
	local IFS='.'
	local -a octets
	local o out="" n

	[[ -z "$ip" ]] && return 1
	[[ "$ip" =~ ^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})$ ]] || return 1
	read -ra octets <<< "$ip"
	[[ ${#octets[@]} -ne 4 ]] && return 1
	for o in "${octets[@]}"; do
		[[ "$o" =~ ^[0-9]+$ ]] || return 1
		n=$((10#$o))
		(( n > 255 )) && return 1
		out+="${out:+.}$n"
	done
	printf '%s\n' "$out"
}

# Validate an IPv4 address: format + octet range (0-255).
# Leading zeros are accepted (same as normalize_ipv4); use normalize_ipv4 to
# strip them before storing. Returns 0 if valid, 1 if invalid.
_valid_ipv4() {
	normalize_ipv4 "$1" >/dev/null
}

# starting_ip may also be a comma list with one IP address per node, masters
# first, so nodes can skip used addresses or sit on another prefix.  A bare
# octet keeps the prefix of the last full address: 10.0.0.10,11,12,10.0.1.60,61

# Canonicalize a starting_ip list: drop spaces around items and leading zeros.
# Syntax only, because the CLI and TUI do not know the node count yet.  Spaces
# and leading zeros are dropped to store one canonical form.
# Prints the list.  Returns 1 if invalid.
normalize_starting_ip() {
	local spec item n out=""
	local -a items
	# sed works per line, so a second line would be dropped silently
	[[ "$1" == *$'\n'* ]] && return 1
	spec=$(sed -E 's/[[:space:]]*,[[:space:]]*/,/g; s/^[[:space:]]+//; s/[[:space:]]+$//' <<< "$1")
	# read -ra drops a trailing empty item, so reject empty items before the split
	[[ "$spec" =~ (^|,)(,|$) ]] && return 1
	IFS=',' read -ra items <<< "$spec"
	# A bare octet needs a prefix, so the first item must be a full address
	normalize_ipv4 "${items[0]}" >/dev/null || return 1
	for item in "${items[@]}"; do
		if [[ "$item" =~ ^[0-9]{1,3}$ ]] && (( 10#$item <= 255 )); then
			n=$(( 10#$item ))
		else
			n=$(normalize_ipv4 "$item") || return 1
		fi
		out+="${out:+,}$n"
	done
	printf '%s\n' "$out"
}

# Expand a starting_ip list into one IP address per node, masters first.
# Args: LIST  COUNT (num_masters + num_workers)
# Prints the addresses space separated.  Errors go to stderr, returns 1.
expand_starting_ips() {
	local spec="" item prefix=""
	local -a items ips=()
	local -A seen=()

	if ! spec=$(normalize_starting_ip "$1"); then
		echo_red "Error: starting_ip is invalid: [$1]. Expected one IPv4 per node, the first in full, bare octets 0-255 (e.g. 10.0.0.10,11,12)." >&2
		return 1
	fi
	IFS=',' read -ra items <<< "$spec"
	for item in "${items[@]}"; do
		if [[ "$item" == *.* ]]; then
			prefix=${item%.*}
			ips+=("$item")
		else
			ips+=("$prefix.$item")
		fi
	done

	if (( ${#ips[@]} != $2 )); then
		echo_red "Error: starting_ip lists ${#ips[@]} address(es) but the cluster has $2 node(s) (num_masters + num_workers): [$1]" >&2
		return 1
	fi
	for item in "${ips[@]}"; do
		if [ -n "${seen[$item]:-}" ]; then
			echo_red "Error: starting_ip lists $item more than once: [$1]" >&2
			return 1
		fi
		seen[$item]=1
	done
	echo "${ips[*]}"
}

# Validate a Unix username (SSH user, registry user, etc.)
# Rules: start with letter or underscore, then alphanumeric/dots/hyphens/underscores
# Returns 0 if valid, 1 if invalid.
_valid_username() {
	[[ "$1" =~ ^[a-zA-Z_][a-zA-Z0-9_.-]*$ ]]
}

# Validate an absolute filesystem path (or ~-prefixed path).
# Segments must be alphanumeric with dots, hyphens, underscores.
# Returns 0 if valid, 1 if invalid.
_valid_abs_path() {
	[[ "$1" =~ ^(/|~(/|$))([A-Za-z0-9._-]+/)*([A-Za-z0-9._-]+)?$ ]]
}

# reg_path is pasted into an image reference. A final slash is not a
# reference, so oc-mirror rejects it. Empty is allowed. Returns 0 when
# the value may be stored.
_valid_reg_path() {
	[[ "${1:-}" != */ ]]
}

# Abort with the one message for a bad reg_path. Callers that can ask
# again (the TUI) use _valid_reg_path and do not abort.
_reg_path_abort_if_slash() {
	_valid_reg_path "$1" && return 0
	aba_abort "reg_path [$1] must not end with /." \
		"Remove the final slash in mirror.conf."
}

# Validate a fully qualified domain name (at least 2 labels, dot-separated).
# Each label: start/end with alphanumeric or underscore, hyphens allowed inside.
# Underscores accepted (common in Windows/AD environments). TLD ≥ 1 alpha char.
# Used for: reg_host.
# Returns 0 if valid, 1 if invalid.
_valid_fqdn() {
	[[ "$1" =~ ^[a-zA-Z0-9_]([a-zA-Z0-9_-]*[a-zA-Z0-9_])?(\.[a-zA-Z0-9_]([a-zA-Z0-9_-]*[a-zA-Z0-9_])?)*\.[a-zA-Z]+$ ]]
}

# Validate a registry password.
# Rules (must match TUI and mirror.conf documentation):
#   - At least 8 characters
#   - No whitespace
#   - Must not contain: ' " ` $
# Returns 0 if valid, 1 if invalid.  Prints reason on failure.
_valid_password() {
	local pw="$1"
	if [[ ${#pw} -lt 8 ]]; then
		echo "too short (minimum 8 characters)"
		return 1
	fi
	if [[ "$pw" =~ [[:space:]] ]]; then
		echo "contains whitespace"
		return 1
	fi
	if [[ "$pw" == *"'"* ]]; then
		echo "contains single quote (')"
		return 1
	fi
	if [[ "$pw" == *'"'* ]]; then
		echo "contains double quote (\")"
		return 1
	fi
	if [[ "$pw" == *'`'* ]]; then
		echo "contains backtick (\`)"
		return 1
	fi
	if [[ "$pw" == *'$'* ]]; then
		echo "contains dollar sign (\$)"
		return 1
	fi
	return 0
}

# Domain validation — accepts single-label (lab, local, my_lab) or multi-label (example.com).
# Underscores accepted (common in Windows/AD environments).
# For FQDN-only validation (e.g. reg_host), use _valid_fqdn() instead.
_valid_domain() {
	[[ -z "$1" ]] && return 1
	# Each label: alphanumeric + hyphens + underscores, no leading/trailing hyphen, max 63 chars
	[[ "$1" =~ ^[a-zA-Z0-9_]([a-zA-Z0-9_-]{0,61}[a-zA-Z0-9_])?(\.[a-zA-Z0-9_]([a-zA-Z0-9_-]{0,61}[a-zA-Z0-9_])?)*$ ]]
}

# Validate a registry vendor value.
# Returns 0 if valid, 1 if invalid.
_valid_reg_vendor() {
	[[ "$1" =~ ^(auto|quay|docker|${_OMR_VENDOR}|existing)$ ]]
}

# Validate a CLI-facing registry vendor value (excludes 'existing', which is internal-only).
# Returns 0 if valid, 1 if invalid.
_valid_cli_vendor() {
	[[ "$1" =~ ^(auto|quay|docker|${_OMR_VENDOR})$ ]]
}

# Validate an image_source value (direct, proxy, or mirror directory name).
# Returns 0 if valid, 1 if invalid.
_valid_image_source() {
	[[ "$1" == "direct" || "$1" == "proxy" || "$1" =~ ^[a-zA-Z0-9_.-]+$ ]]
}

# Validate a port/interface name.
# Returns 0 if valid, 1 if invalid.
_valid_port_name() {
	[[ "$1" =~ ^[a-zA-Z0-9_.-]+$ ]]
}

# =============================================================================
# MAC address / macs.conf helpers
# Intelligence lives here (ADR: TUI is dumb, aba is smart). Callers:
#   create-agent-config.sh, bm-ask-edit.sh, TUI (display via macs_status/macs_report).
# Derived — NOT normalize*() (ADR-005).
#
# Policy (macs does NOT always win; macs.conf is a shortcut, not required):
#   macs has ≥1 unique address + (no agent-config | macs.conf -nt agent-config)
#        → apply those MACs (regen YAML). Shortfall → placeholder slots + warn
#   macs empty, or agent-config.yaml newer than macs.conf
#        → keep hand-edited agent-config.yaml (ignore macs)
#   platform=bm + no macs + no agent-config yet
#        → still write agent-config.yaml with placeholder MACs
#          (xx:xx:xx:xx:xx:xx) — do NOT invent real-looking MACs
#   platform=vmw|kvm + empty macs
#        → invent from mac_prefix (VMs only)
# =============================================================================

# Single Ethernet MAC (grep -oE / [[ =~ ]])
_MAC_ADDR_RE='([0-9a-fA-F]{2}:){5}[0-9a-fA-F]{2}'

# Stand-in written into agent-config.yaml when a bare-metal MAC is unknown.
# Not a real NIC address ('x' is not hex). One definition — callers must not copy it.
BM_MAC_PLACEHOLDER='xx:xx:xx:xx:xx:xx'

# Validate a full MAC address (e.g. 00:50:56:ab:cd:ef).
_valid_mac() {
	[[ "$1" =~ ^([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}$ ]]
}

# Map cluster type → "masters workers" (standard uses $2 or default 2 workers).
macs_nodes_from_type() {
	case "${1:-}" in
		sno)      echo "1 0" ;;
		compact)  echo "3 0" ;;
		standard) echo "3 ${2:-2}" ;;
		*)        echo "1 0" ;;
	esac
}

# Expected MAC count = nodes × ports. Args optional; else env from normalize-cluster-conf.
# Prints integer on stdout (minimum 1).
macs_expected_count() {
	local nm=${1:-${num_masters:-0}}
	local nw=${2:-${num_workers:-0}}
	local ports_csv=${3:-${ports:-}}
	local nodes=$(( nm + nw ))
	local nports
	nports=$(echo "$ports_csv" | tr ',' ' ' | tr -s '[:space:]' | wc -w)
	nports=${nports// /}
	[ "${nports:-0}" -lt 1 ] && nports=1
	local exp=$(( nodes * nports ))
	[ "$exp" -lt 1 ] && exp=1
	echo "$exp"
}

# Extract valid MACs from a file (default macs.conf). One per line on stdout.
macs_list_from_file() {
	local f=${1:-macs.conf}
	[ -s "$f" ] || return 0
	grep -oE "$_MAC_ADDR_RE" "$f" || true
}

# Extract valid MACs from a text blob (e.g. TUI paste buffer). One per line.
macs_list_from_text() {
	[ -n "${1:-}" ] || return 0
	# tr normalizes commas/spaces so paste formats match file format
	grep -oE "$_MAC_ADDR_RE" <<<"$(printf '%s\n' "$1" | tr ',;' ' ')" || true
}

# Text to store in macs.conf.
# Blank lines and whitespace at either end of a line are removed.
# A line that contains valid MAC(s) is stored as those MACs, one per line
# (comma or semicolon separated paste is accepted). Any other non-empty
# line is kept, trimmed, so a bad address is not thrown away.
macs_canonicalize_text() {
	local text=${1-} line trimmed macs
	[ -n "$text" ] || return 0
	while IFS= read -r line || [ -n "$line" ]; do
		trimmed=${line#"${line%%[![:space:]]*}"}
		trimmed=${trimmed%"${trimmed##*[![:space:]]}"}
		[ -n "$trimmed" ] || continue
		macs=$(printf '%s\n' "$trimmed" | tr ',;' ' ' | grep -oE "$_MAC_ADDR_RE" || true)
		if [ -n "$macs" ]; then
			printf '%s\n' "$macs"
		else
			printf '%s\n' "$trimmed"
		fi
	done <<< "$text"
}

# Sourceable status for ask gates and TUI (dumb consumer: eval + display).
#   eval "$(macs_status)"
#   eval "$(macs_status --text "$cl_macs" --type sno --ports ens1f0)"
#   eval "$(macs_status --file path --masters 3 --workers 2 --ports a,b)"
# Output keys: mac_count mac_expected mac_complete mac_nodes mac_ports
macs_status() {
	local file=macs.conf text= use_text=0
	local nm=${num_masters:-} nw=${num_workers:-} ports_csv=${ports:-}
	local cl_type= type_workers=
	while [ $# -gt 0 ]; do
		case "$1" in
			--file)    file=$2; shift 2 ;;
			--text)    text=$2; use_text=1; shift 2 ;;
			--masters) nm=$2; shift 2 ;;
			--workers) nw=$2; type_workers=$2; shift 2 ;;
			--ports)   ports_csv=$2; shift 2 ;;
			--type)    cl_type=$2; shift 2 ;;
			*) shift ;;
		esac
	done
	if [ -n "$cl_type" ]; then
		# Type mapping is core intelligence — TUI must not re-derive node counts.
		read -r nm nw <<<"$(macs_nodes_from_type "$cl_type" "${type_workers:-${nw:-2}}")"
	fi
	nm=${nm:-0}
	nw=${nw:-0}
	ports_csv=${ports_csv:-}

	local mac_nodes=$(( nm + nw ))
	local mac_ports
	mac_ports=$(echo "$ports_csv" | tr ',' ' ' | tr -s '[:space:]' | wc -w)
	mac_ports=${mac_ports// /}
	[ "${mac_ports:-0}" -lt 1 ] && mac_ports=1

	local mac_expected
	mac_expected=$(macs_expected_count "$nm" "$nw" "$ports_csv")

	local mac_count=0
	if [ "$use_text" -eq 1 ]; then
		mac_count=$(macs_list_from_text "$text" | wc -l)
	else
		mac_count=$(macs_list_from_file "$file" | wc -l)
	fi
	mac_count=${mac_count// /}

	local mac_complete=0
	[ "$mac_count" -ge "$mac_expected" ] && mac_complete=1

	printf 'mac_count=%s mac_expected=%s mac_complete=%s mac_nodes=%s mac_ports=%s\n' \
		"$mac_count" "$mac_expected" "$mac_complete" "$mac_nodes" "$mac_ports"
}

# Return 0 if macs are complete (same flags as macs_status).
macs_is_complete() {
	local mac_count mac_expected mac_complete mac_nodes mac_ports
	# shellcheck disable=SC2086
	eval "$(macs_status "$@")"
	[ "${mac_complete:-0}" -eq 1 ]
}

# Should macs.conf drive regeneration of agent-config.yaml? (see policy table above)
# Returns 0 when there is at least one MAC AND (no agent-config OR macs.conf -nt it).
# Completeness is not required: a short unique list is still applied; missing
# slots become placeholders in create-agent-config.sh (with a warning).
# Usage: macs_should_apply [macs_file] [agent_config_file]
#   Optional macs_status flags may be passed first: --masters N --ports …
macs_should_apply() {
	local status_args=() macs_file=macs.conf agent_file=agent-config.yaml
	while [ $# -gt 0 ]; do
		case "$1" in
			--file|--text|--masters|--workers|--ports|--type)
				status_args+=("$1" "$2"); shift 2 ;;
			*) break ;;
		esac
	done
	[ -n "${1:-}" ] && macs_file=$1 && shift
	[ -n "${1:-}" ] && agent_file=$1

	local mac_count mac_expected mac_complete mac_nodes mac_ports
	# shellcheck disable=SC2086
	eval "$(macs_status --file "$macs_file" "${status_args[@]}")"
	# Any real MAC list can win (complete or short). Empty cannot.
	[ "${mac_count:-0}" -ge 1 ] || return 1
	[ -f "$agent_file" ] || return 0
	# -nt: macs newer than agent-config → apply. Equal/older → ignore macs.
	[ "$macs_file" -nt "$agent_file" ]
}

# cluster.conf outranks macs.conf. A newer cluster.conf (SNO vs standard,
# node counts, IPs) must rebuild agent-config.yaml even when macs.conf is
# older than the YAML. macs.conf only chooses the MAC addresses inside that
# rebuild. Returns 0 when cluster.conf is strictly newer than the YAML.
# Usage: cluster_conf_outranks_agent [cluster.conf] [agent-config.yaml]
cluster_conf_outranks_agent() {
	local conf=${1:-cluster.conf} agent=${2:-agent-config.yaml}
	[ -f "$conf" ] && [ -f "$agent" ] && [ "$conf" -nt "$agent" ]
}

# Human-readable macs.conf state for ask() / aba_info (compact: ~2–5 lines).
# Same flags as macs_status, plus optional --agent PATH (default agent-config.yaml).
# Prints: presence/ready, vs agent-config, content preview (≤3 lines), errors
# (too few, duplicates, empty, not hex, not a MAC). Intelligence stays here — callers display.
macs_report() {
	local file=macs.conf text= use_text=0 agent_file=agent-config.yaml
	local nm=${num_masters:-} nw=${num_workers:-} ports_csv=${ports:-}
	local cl_type= type_workers=
	local status_args=()
	while [ $# -gt 0 ]; do
		case "$1" in
			--file)    file=$2; status_args+=(--file "$2"); shift 2 ;;
			--text)    text=$2; use_text=1; status_args+=(--text "$2"); shift 2 ;;
			--agent)   agent_file=$2; shift 2 ;;
			--masters) nm=$2; status_args+=(--masters "$2"); shift 2 ;;
			--workers) nw=$2; type_workers=$2; status_args+=(--workers "$2"); shift 2 ;;
			--ports)   ports_csv=$2; status_args+=(--ports "$2"); shift 2 ;;
			--type)    cl_type=$2; status_args+=(--type "$2"); shift 2 ;;
			*) shift ;;
		esac
	done

	local mac_count mac_expected mac_complete mac_nodes mac_ports
	# shellcheck disable=SC2086
	eval "$(macs_status "${status_args[@]}")"

	# Same trim the TUI writes. Whitespace-only input is empty, not corrupt.
	local raw_text= canon=
	if [ "$use_text" -eq 1 ]; then
		raw_text=$text
	elif [ -f "$file" ]; then
		raw_text=$(cat "$file" 2>/dev/null || true)
	fi
	canon=$(macs_canonicalize_text "$raw_text")

	local list= uniq_count=0 dup_list=
	local ready_word="NOT READY" vs_agent=""
	local -a errors=() warns=()
	if [ -z "$canon" ]; then
		printf 'macs.conf: missing/empty — NOT READY (need %s)\n' "$mac_expected"
		return 0
	fi

	list=$(macs_list_from_text "$canon")
	if [ -n "$list" ]; then
		# Case-insensitive: AA:BB:… and aa:bb:… are the same address.
		uniq_count=$(printf '%s\n' "$list" | tr '[:upper:]' '[:lower:]' | sort -u | wc -l)
		uniq_count=${uniq_count// /}
		dup_list=$(printf '%s\n' "$list" | tr '[:upper:]' '[:lower:]' | sort | uniq -d | tr '\n' ' ')
		dup_list=${dup_list%% }
	fi

	local _bad
	while IFS= read -r _bad || [ -n "$_bad" ]; do
		[ -n "$_bad" ] || continue
		_valid_mac "$_bad" && continue
		if [[ "$_bad" == *:* ]]; then
			errors+=("not hex: $_bad")
		else
			errors+=("not a MAC address: $_bad")
		fi
	done <<< "$canon"

	if [ "${mac_count:-0}" -eq 0 ] && [ "${#errors[@]}" -eq 0 ]; then
		errors+=("no valid MAC addresses found (file has content but nothing matched aa:bb:cc:dd:ee:ff)")
	fi
	if [ "${mac_count:-0}" -gt 0 ] && [ "${uniq_count:-0}" -ne "${mac_count:-0}" ]; then
		errors+=("duplicate MAC(s): ${dup_list:-?} — addresses must be unique")
	fi
	if [ "${mac_count:-0}" -gt 0 ] && [ "${mac_count:-0}" -lt "${mac_expected:-0}" ]; then
		# Mention placeholders only when these MACs will actually be written.
		# A newer hand-edited agent-config.yaml is kept as-is (macs_should_apply).
		# The have/need line stays short so the save dialog does not wrap it.
		local _short="too few — have ${mac_count}, need ${mac_expected}"
		if [ "$use_text" -eq 1 ] || [ ! -f "$agent_file" ] || [ "$file" -nt "$agent_file" ]; then
			_short="${_short}"$'\n'"  missing slots are ${BM_MAC_PLACEHOLDER}"
		fi
		warns+=("$_short")
	fi
	if [ "${mac_count:-0}" -gt "${mac_expected:-0}" ]; then
		warns+=("extra: have ${mac_count}, expected ${mac_expected} (first ${mac_expected} will be used)")
	fi

	# READY = full unique set. PARTIAL = unique but short (placeholders fill the rest).
	if [ "${#errors[@]}" -eq 0 ] && [ "${mac_complete:-0}" -eq 1 ]; then
		ready_word="READY"
	elif [ "${#errors[@]}" -eq 0 ] && [ "${mac_count:-0}" -ge 1 ] && [ "${uniq_count:-0}" -eq "${mac_count:-0}" ]; then
		ready_word="PARTIAL"
	fi

	# No mtime words in user text ("newer than"). Apply-or-not stays in macs_should_apply.
	if [ "$use_text" -eq 0 ]; then
		if [ ! -f "$agent_file" ]; then
			vs_agent="no agent-config.yaml yet"
			if [ "$ready_word" = "READY" ] || [ "$ready_word" = "PARTIAL" ]; then
				vs_agent="$vs_agent — will generate agent-config (cluster.conf + these MACs)"
			fi
		elif [ "$file" -nt "$agent_file" ] && { [ "$ready_word" = "READY" ] || [ "$ready_word" = "PARTIAL" ]; }; then
			vs_agent="will use these MACs in agent-config.yaml"
		fi
	fi

	# A complete set needs no count. A short list is "N of M".
	if [ "$ready_word" = "READY" ]; then
		if [ -n "$vs_agent" ]; then
			printf 'macs.conf: present, READY — %s\n' "$vs_agent"
		else
			printf 'macs.conf: present, READY\n'
		fi
	elif [ -n "$vs_agent" ]; then
		printf 'macs.conf: present, %s (%s of %s) — %s\n' \
			"$ready_word" "$mac_count" "$mac_expected" "$vs_agent"
	else
		printf 'macs.conf: present, %s (%s of %s)\n' \
			"$ready_word" "$mac_count" "$mac_expected"
	fi

	# Content preview — at most 3 lines (≤3 MACs/line; line 3 may end with “… and N more”).
	if [ -n "$list" ]; then
		local -a macs=()
		local _m
		while IFS= read -r _m; do
			[ -n "$_m" ] && macs+=("$_m")
		done <<<"$list"
		local total=${#macs[@]} i
		if [ "$total" -le 9 ]; then
			for ((i = 0; i < total; i += 3)); do
				printf '  %s' "${macs[$i]}"
				[ $(( i + 1 )) -lt "$total" ] && printf '  %s' "${macs[$((i + 1))]}"
				[ $(( i + 2 )) -lt "$total" ] && printf '  %s' "${macs[$((i + 2))]}"
				printf '\n'
			done
		else
			printf '  %s  %s  %s\n' "${macs[0]}" "${macs[1]}" "${macs[2]}"
			printf '  %s  %s  %s\n' "${macs[3]}" "${macs[4]}" "${macs[5]}"
			printf '  %s  %s  ... and %s more\n' "${macs[6]}" "${macs[7]}" "$(( total - 8 ))"
		fi
	fi

	local e
	for e in "${errors[@]}"; do
		printf '  ERROR: %s\n' "$e"
	done
	for e in "${warns[@]}"; do
		printf '  WARN: %s\n' "$e"
	done
}

# Validate the channel of a name:channel operator entry.
# Catalog channels may hold capitals and dots (e.g. Fast, stable-6.6).
_valid_channel_name() {
	[[ "$1" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]]
}

# Validate an operator package name against the catalog indexes.
# Format: lowercase alphanumeric with hyphens, may start with a digit (e.g. 3scale-operator),
# optionally followed by :channel to pin a channel (e.g. cluster-logging:stable-6.6).
# Warns (does NOT abort) if the name is not found in any catalog index for the configured OCP version.
# Returns 0 if the format is valid, 1 if invalid.
_valid_operator_name() {
	local name="${1%%:*}"
	[[ "$name" =~ ^[a-z0-9][a-z0-9-]*$ ]] || return 1
	if [[ "$1" == *:* ]]; then
		_valid_channel_name "${1#*:}" || return 1
	fi

	# Derive the version-specific index suffix (e.g. 4.22.0 → v4.22)
	local _ver_short
	_ver_short=$(_ver_minor "${ocp_version:-}")
	if [ ! "$_ver_short" ]; then
		# No OCP version configured yet — can't check index, skip warning
		return 0
	fi

	# Warn if the operator is not found in any catalog index for this version
	local _found=""
	for _idx in "$ABA_ROOT"/.index/*-operator-index-v${_ver_short}; do
		[ -f "$_idx" ] || continue
		if awk '{print $1}' "$_idx" | grep -qx "$name"; then
			_found=1
			break
		fi
	done
	[ ! "$_found" ] && aba_warn "Operator '$name' was not found in any catalog index for v${_ver_short} — it may be misspelled or from an uncached catalog"

	return 0
}

# -----------------------------------------------------------------------------
# Cluster State Helpers (ADR-007: unified state management)
# Scripts use these instead of hard-coding ~/.aba/ paths.
# Convenience symlinks (clusterstate) exist for humans; scripts use these.
# -----------------------------------------------------------------------------

# Returns path to the external state dir for a cluster.
# Key is cluster_name.base_domain (e.g. sno.example.com) for global uniqueness.
# Usage: cluster_state_dir [name [domain]]
cluster_state_dir() {
	local name="${1:-${cluster_name:-${CLUSTER_NAME:-}}}"
	local domain="${2:-${base_domain:-${BASE_DOMAIN:-}}}"
	[ -z "$name" ] && return 1
	[ -z "$domain" ] && return 1
	echo "$HOME/.aba/clusters/$name.$domain"
}

# Returns path to kubeconfig (prefers local, falls back to external state)
cluster_kubeconfig() {
	local _sd
	_sd=$(cluster_state_dir "$@") || return 1
	local local_path="iso-agent-based/auth/kubeconfig"
	if [[ -f "$local_path" ]]; then
		echo "$PWD/$local_path"
	elif [[ -f "$_sd/kubeconfig" ]]; then
		echo "$_sd/kubeconfig"
	fi
}

# Copy a kubeconfig to ~/.aba/tmp (mode 700 dir, 600 file) and print the path.
# oc must not be pointed at the stored file: oc login rewrites current-context.
cluster_auth_private_copy() {
	local _src="${1:?}"
	local _dir="$HOME/.aba/tmp" _dest
	mkdir -p "$_dir"
	chmod 700 "$_dir"
	_dest=$(mktemp "$_dir/kubeconfig.XXXXXX")
	cp -p "$_src" "$_dest"
	chmod 600 "$_dest"
	printf '%s\n' "$_dest"
}

# Select the installer client certificate on a working copy. A kube:admin
# token may still be in the file. It is no longer the context oc uses.
_aba_auth_use_admin() {
	local _kc="$1"
	if KUBECONFIG="$_kc" oc config get-contexts -o name 2>/dev/null | grep -qx admin; then
		KUBECONFIG="$_kc" oc config use-context admin >/dev/null 2>&1 || true
	fi
}

# Working copy only. If the API is up and the admin certificate is rejected,
# replace the copy from auth.backup once. A down API is left unchanged:
# aba startup arms the copy before power-on and calls this again once the
# API answers. The stored files are not modified.
_aba_auth_try_backup() {
	local _dest="$1" _backup
	cluster_api_reachable "$_dest" || return 0
	if KUBECONFIG="$_dest" oc whoami --request-timeout=10s >/dev/null 2>&1; then
		return 0
	fi
	_backup="iso-agent-based/auth.backup/kubeconfig"
	[ -f "$_backup" ] || return 0
	cp -p "$_backup" "$_dest"
	chmod 600 "$_dest"
	_aba_auth_use_admin "$_dest"
	KUBECONFIG="$_dest" oc whoami --request-timeout=10s >/dev/null 2>&1 || true
	return 0
}

# Remove the working kubeconfig created by use_cluster_auth.
release_cluster_auth() {
	if [ -n "${_ABA_AUTH_KC:-}" ]; then
		rm -f "$_ABA_AUTH_KC"
		unset _ABA_AUTH_KC
	fi
}

# use_cluster_auth arms this only when the caller has no EXIT trap yet.
# The path is fixed in the trap. A later --keep file in this process is a
# different path and must survive aba shell. cluster-startup.sh replaces the
# trap and calls release_cluster_auth itself.
_aba_auth_arm_cleanup() {
	local _path="$1" _quoted
	[ -n "$(trap -p EXIT)" ] && return 0
	_quoted=$(printf '%q' "$_path")
	trap "rm -f $_quoted" EXIT
}

# Working kubeconfig for oc. Exports KUBECONFIG to a copy.
# Stored files (iso auth, auth.backup, ~/.aba/clusters) are never passed to oc.
# Selecting admin, or a later oc login, writes the file KUBECONFIG names and
# can make an expiring token the current context. The stored files stay clean.
# If the API is up and the admin certificate is rejected, try auth.backup.
# If the API is down, do not try the backup. aba startup retries after power-on.
# --keep overwrites iso-agent-based/kubeconfig in the cluster directory and
# leaves it. That is the path aba shell prints. A random file under ~/.aba/tmp
# is an ABA working area, not a path to hand to the user. Hidden callers
# still use that area and remove the file on exit.
# --no-api skips the reachability check and the auth.backup swap. aba shell
# uses it: the installer kubeconfig with the admin context selected is the
# file to print, and that does not need the cluster to be up.
# Usage: use_cluster_auth [--keep] [--no-api] [name [domain]]
# Returns 1 when no stored kubeconfig exists.
use_cluster_auth() {
	local _keep=0 _try_backup=1
	while true; do
		case "${1:-}" in
			--keep) _keep=1; shift ;;
			--no-api) _try_backup=0; shift ;;
			*) break ;;
		esac
	done

	local _src="" _dest=""
	# Local file wins even when the caller has no cluster name yet.
	# cluster_kubeconfig still requires a name before it looks at the state dir.
	if [ -f iso-agent-based/auth/kubeconfig ]; then
		_src="$PWD/iso-agent-based/auth/kubeconfig"
	else
		_src=$(cluster_kubeconfig "$@") || return 1
	fi
	[ -n "$_src" ] && [ -f "$_src" ] || return 1

	ensure_oc
	if [ "$_keep" -eq 1 ]; then
		# Same path every time, next to the install tree, not the stored auth file.
		mkdir -p iso-agent-based
		_dest="$PWD/iso-agent-based/kubeconfig"
		cp -p "$_src" "$_dest"
		chmod 600 "$_dest"
	else
		_dest=$(cluster_auth_private_copy "$_src")
	fi
	_aba_auth_use_admin "$_dest"
	# Same file the caller will use. Startup retries this after power-on.
	# aba shell passes --no-api and skips it.
	[ "$_try_backup" -eq 1 ] && _aba_auth_try_backup "$_dest"

	export KUBECONFIG="$_dest"
	_ABA_AUTH_KC="$_dest"
	[ "$_keep" -eq 0 ] && _aba_auth_arm_cleanup "$_dest"
	return 0
}

# Check if a cluster has externalized state (installed at least once)
cluster_is_installed() {
	local _sd
	_sd=$(cluster_state_dir "$@") || return 1
	[[ -s "$_sd/state.sh" ]]
}

# Platform this cluster was installed with (bm, vmw, kvm).
# Recorded in clusterstate/state.sh. aba.conf platform is only the setting
# for the next install and can change afterwards.
# Usage: cluster_installed_platform [cluster-dir]
# Prints the value and returns 0, or returns 1 if state has no platform.
cluster_installed_platform() {
	local _dir="${1:-$PWD}" _state _plat
	if [ -s "$_dir/clusterstate/state.sh" ]; then
		_state="$_dir/clusterstate/state.sh"
	elif [ -s "$_dir/state.sh" ]; then
		_state="$_dir/state.sh"
	else
		return 1
	fi
	_plat=$(grep '^platform=' "$_state" 2>/dev/null | head -1 | cut -d= -f2-)
	_plat=${_plat%%#*}
	_plat=${_plat#\'}; _plat=${_plat%\'}
	_plat=${_plat#\"}; _plat=${_plat%\"}
	# Trim surrounding whitespace
	_plat=${_plat#"${_plat%%[![:space:]]*}"}
	_plat=${_plat%"${_plat##*[![:space:]]}"}
	[ -n "$_plat" ] || return 1
	printf '%s\n' "$_plat"
}

# Quick TCP probe of cluster API (3s timeout).
# Extracts the server endpoint from the given kubeconfig (or $KUBECONFIG).
# Returns 0 if reachable, 1 if not. Use before slow oc calls to fail fast.
cluster_api_reachable() {
	local _kc="${1:-$KUBECONFIG}"
	[ -f "$_kc" ] || return 1
	local _server _host _port
	_server=$(KUBECONFIG="$_kc" oc config view --minify -o jsonpath='{.clusters[0].cluster.server}' 2>/dev/null) || true
	# Fallback to grep if oc is not available
	[ -z "$_server" ] && _server=$(grep ' server:' "$_kc" | awk '{print $NF}' | head -1)
	[ -z "$_server" ] && return 1
	_host=$(echo "$_server" | sed -E 's|https?://||; s|:[0-9]+.*||')
	_port=$(echo "$_server" | grep -oE ':[0-9]+' | tr -d ':')
	_port=${_port:-6443}
	timeout 3 bash -c "</dev/tcp/$_host/$_port" 2>/dev/null
}

# oc adm uncordon exits 0 when the patch fails. kubectl prints the error and
# returns success, so the exit code is not the result. A node can take new
# pods only when a fresh read shows spec.unschedulable clear and no
# node.kubernetes.io/unschedulable taint. The scheduler honors both.
# Ready=True still includes SchedulingDisabled.
# One read: name|spec.unschedulable|yes.
# Repeated tabs are one separator in bash, which would hide the taint.
_cluster_node_sched_lines() {
	local oc_cmd=${OC:-oc}
	aba_debug "Running: $oc_cmd get nodes (schedulable check)"
	$oc_cmd get nodes -o jsonpath='{range .items[*]}{.metadata.name}{"|"}{.spec.unschedulable}{"|"}{range .spec.taints[?(@.key=="node.kubernetes.io/unschedulable")]}yes{end}{"\n"}{end}'
}

# Return 0 when every node is schedulable. No nodes, or a failed read, is not success.
cluster_nodes_schedulable() {
	local lines name unsched taint saw=
	lines=$(_cluster_node_sched_lines) || return 1
	[ -n "$lines" ] || return 1
	while IFS='|' read -r name unsched taint || [ -n "$name" ]; do
		[ -n "$name" ] || continue
		saw=1
		if [ "$unsched" = "true" ] || [ -n "$taint" ]; then
			return 1
		fi
	done <<< "$lines"
	[ -n "$saw" ]
}

# Uncordon nodes that are still blocked, then re-read. Ignore oc's exit code.
cluster_uncordon_unschedulable() {
	local lines name unsched taint oc_cmd=${OC:-oc}
	lines=$(_cluster_node_sched_lines) || return 1
	[ -n "$lines" ] || return 1
	while IFS='|' read -r name unsched taint || [ -n "$name" ]; do
		[ -n "$name" ] || continue
		if [ "$unsched" = "true" ] || [ -n "$taint" ]; then
			aba_debug "Running: $oc_cmd adm uncordon $name"
			$oc_cmd adm uncordon "$name" || true
		fi
	done <<< "$lines"
	cluster_nodes_schedulable
}

# Ready=True is not enough: SchedulingDisabled is Ready and still unschedulable.
cluster_all_nodes_ready() {
	local oc_cmd=${OC:-oc} ready
	aba_debug "Running: $oc_cmd get nodes (all_nodes_ready check)"
	cluster_nodes_schedulable || return 1
	ready=$($oc_cmd get nodes -o jsonpath='{range .items[*]}{.status.conditions[?(@.type=="Ready")].status}{"\n"}{end}') || return 1
	[ -n "$ready" ] || return 1
	[ -z "$(printf '%s\n' "$ready" | grep -v '^True$')" ]
}

# Externalize cluster state to ~/.aba/clusters/<name>.<domain>/
# Copies auth, config backups, and creates clusterstate symlink.
# Must be called from the cluster directory (e.g. ~/aba/sno/).
externalize_cluster_state() {
	# Always source both: cluster.conf values must override aba.conf defaults
	# (e.g. machine_network may differ). Conditional sourcing allowed stale
	# aba.conf values to leak through the Make/aba.sh environment.
	source <(normalize-aba-conf)
	source <(normalize-cluster-conf)
	apply_cidr_split

	[ -z "${cluster_name:-}" ] && aba_warn "externalize_cluster_state: cluster_name not set" && return 1
	[ -z "${base_domain:-}" ] && aba_warn "externalize_cluster_state: base_domain not set" && return 1

	local _assets_dir="${ASSETS_DIR:-iso-agent-based}"

	local _cluster_type
	_cluster_type=$(cluster_type "${num_masters:-3}" "${num_workers:-0}")

	local _state_dir
	_state_dir=$(cluster_state_dir "$cluster_name" "$base_domain")
	mkdir -p "$_state_dir/backup"
	chmod 700 "$_state_dir"
	chmod 700 "$(dirname "$_state_dir")"

	# Write state.sh (lowercase vars, sourceable)
	cat > "$_state_dir/state.sh" <<-EOF
	cluster_name=$cluster_name
	base_domain=$base_domain
	cluster_type=$_cluster_type
	platform=${platform:-bm}
	starting_ip=${starting_ip:-}
	machine_network=${machine_network:-}
	prefix_length=${prefix_length:-}
	cp_names="${cp_names:-}"
	worker_names="${worker_names:-}"
	image_source=${image_source:-mirror}
	installed_from="$PWD"
	installed_on="$(date -Iseconds)"
	EOF

	# Copy auth files
	[ -f "$_assets_dir/auth/kubeconfig" ] && cp -p "$_assets_dir/auth/kubeconfig" "$_state_dir/"
	[ -f "$_assets_dir/auth/kubeadmin-password" ] && cp -p "$_assets_dir/auth/kubeadmin-password" "$_state_dir/"

	# Backup config files (preserve timestamps for Make)
	[ -f cluster.conf ] && cp -p cluster.conf "$_state_dir/backup/"
	[ -f install-config.yaml ] && cp -p install-config.yaml "$_state_dir/backup/"
	[ -f agent-config.yaml ] && cp -p agent-config.yaml "$_state_dir/backup/"
	[ -f macs.conf ] && cp -p macs.conf "$_state_dir/backup/"
	# A relative ssh_key_file in the cluster dir: without its .pub a recreated
	# dir would get a new key from create-install-config.sh. Public key only: the
	# private key never goes into the state dir. An absolute path is the
	# operator's own key location and stays valid, so it is not copied.
	# realpath resolves .. and links, so a key that resolves outside the cluster
	# dir is not copied. The copy keeps the configured name (-s: links not
	# resolved), as cluster.conf names that.
	if [[ -n ${ssh_key_file:-} && $ssh_key_file != /* && $ssh_key_file != \~* ]] && [ -s "$ssh_key_file.pub" ]; then
		local _cdir _pub _rel
		_cdir=$(realpath "$PWD")
		_pub=$(realpath -m "$ssh_key_file.pub")
		_rel=$(realpath -m -s --relative-to="$PWD" "$PWD/$ssh_key_file.pub")
		if [[ $_pub == "$_cdir"/* && $_rel != ../* ]]; then
			mkdir -p "$_state_dir/backup/$(dirname "$_rel")"
			cp -p "$_pub" "$_state_dir/backup/$_rel"
		fi
	fi

	# Backup marker/flag files
	local _flag
	for _flag in .install-complete .install-started .init .preflight-done .vms-stopped .iso-uploaded .vms-ready .bm-bmc-boot-done .agent-wait-done .bootstrap-complete; do
		[ -f "$_flag" ] && cp -p "$_flag" "$_state_dir/backup/"
	done

	# Convenience symlink
	ln -sfn "$_state_dir" clusterstate

	aba_info "Cluster state saved"
	aba_debug "State dir: $_state_dir/"
}

# The only place that decides `aba` versus `aba -d <name>`.
# An empty name means the operator is already in the directory.
_aba_cmd_line() {
	local _name="$1"
	shift
	local _line="aba"
	[ -n "$_name" ] && _line="aba -d $_name"
	if [ $# -eq 0 ]; then
		echo "$_line"
	else
		echo "$_line $*"
	fi
}

# Command the operator can type again from this shell.
# `aba <words>` when they are already in the directory.
# `aba -d <name> <words>` only when this shell got here with aba -d / --dir.
# ABA_TARGET_DIR is set only in that second case (scripts/aba.sh).
aba_cmd() {
	if [ -n "${ABA_TARGET_DIR:-}" ]; then
		_aba_cmd_line "$(basename "$PWD")" "$@"
	else
		_aba_cmd_line "" "$@"
	fi
}

# /etc/hosts lines for the console. A hosts file cannot express *.apps, so the
# console name and the login redirect are listed on their own.
# api_vip and ingress_vip are the addresses DNS publishes. Use them whenever
# they are set, including when cluster.conf still says one master. A single
# node with those fields empty uses the node address for every name. The three
# lines have no [ABA] prefix so they paste into /etc/hosts.
# Args: cluster name, base domain, master count, worker count.
_show_console_hosts() {
	[ ! "${INFO_ABA:-}" ] && return 0
	local _cn=$1 _bd=$2 _api_ip="" _apps_ip="" _node_ip=""

	if [ -n "${api_vip:-}" ] && [ -n "${ingress_vip:-}" ]; then
		_api_ip=$api_vip
		_apps_ip=$ingress_vip
	elif is_sno "$3" "$4"; then
		[ -n "${starting_ip:-}" ] || return 0
		_node_ip=$(expand_starting_ips "$starting_ip" 1 2>/dev/null) || return 0
		_node_ip=${_node_ip%% *}
		[ -n "$_node_ip" ] || return 0
		_api_ip=$_node_ip
		_apps_ip=$_node_ip
	else
		return 0
	fi

	aba_info "Optionally, set these values in /etc/hosts to access the cluster."
	echo "$_api_ip api.${_cn}.${_bd}"
	echo "$_apps_ip console-openshift-console.apps.${_cn}.${_bd}"
	echo "$_apps_ip oauth-openshift.apps.${_cn}.${_bd}"
}

# One field from clusterstate/state.sh. Empty when the file or the field is missing.
# state.sh is written at install time and is the record of what was installed.
_card_state_file() {
	if [ -s clusterstate/state.sh ]; then
		printf '%s\n' clusterstate/state.sh
		return 0
	fi
	local _sd
	_sd=$(cluster_state_dir 2>/dev/null) || return 1
	[ -s "$_sd/state.sh" ] || return 1
	printf '%s\n' "$_sd/state.sh"
}

_card_state_val() {
	local line val
	[ -s "$1" ] || return 1
	line=$(grep -m1 "^${2}=" "$1" 2>/dev/null) || return 1
	val=${line#*=}
	val=${val#\"}; val=${val%\"}
	val=${val#\'}; val=${val%\'}
	printf '%s\n' "$val"
}

# One aligned card row. The password row is not this: aba_info copies its
# text into the trace file, and that copy must not contain the password.
_card_row() {
	aba_info "$(printf '%-12s%s' "$1" "$2")"
}

# Access card for a finished cluster. Same text after install and from aba info.
# Identity fields come from clusterstate/state.sh when it has them, then from
# the cluster directory. The password and the hosts lines are always shown.
# The password line on screen is clear; the trace file stores ***.
show_cluster_card() {
	local _state="" _sv=""
	local _cn="" _bd="" _type="" _plat="" _start="" _workers_named="" _masters_named=""
	local _masters _workers _role _kc _pw _pw_row

	_state=$(_card_state_file 2>/dev/null) || _state=""
	if [ -n "$_state" ]; then
		_sv=$(_card_state_val "$_state" cluster_name) || _sv=""
		[ -n "$_sv" ] && _cn=$_sv
		_sv=$(_card_state_val "$_state" base_domain) || _sv=""
		[ -n "$_sv" ] && _bd=$_sv
		_sv=$(_card_state_val "$_state" cluster_type) || _sv=""
		[ -n "$_sv" ] && _type=$_sv
		_sv=$(_card_state_val "$_state" platform) || _sv=""
		[ -n "$_sv" ] && _plat=$_sv
		_sv=$(_card_state_val "$_state" starting_ip) || _sv=""
		[ -n "$_sv" ] && _start=$_sv
		_sv=$(_card_state_val "$_state" cp_names) || _sv=""
		[ -n "$_sv" ] && _masters_named=$_sv
		_sv=$(_card_state_val "$_state" worker_names) || _sv=""
		[ -n "$_sv" ] && _workers_named=$_sv
	fi

	[ -n "$_cn" ] || _cn="${CLUSTER_NAME:-${cluster_name:-?}}"
	[ -n "$_bd" ] || _bd="${BASE_DOMAIN:-${base_domain:-?}}"
	[ -n "$_plat" ] || _plat="${platform:-unknown}"
	[ -n "$_start" ] || _start="${starting_ip:-}"

	# A recorded type beats cluster.conf counts. Those counts can be rewritten
	# after install and then describe a different cluster than the one running.
	case "$_type" in
		sno)
			_masters=1
			_workers=0
			;;
		compact)
			_masters=3
			_workers=0
			;;
		standard)
			_masters=3
			_workers=${WORKER_REPLICAS:-${num_workers:-0}}
			if [ -n "$_masters_named" ]; then
				_masters=$(printf '%s' "$_masters_named" | wc -w | tr -d ' ')
			fi
			if [ -n "$_workers_named" ]; then
				_workers=$(printf '%s' "$_workers_named" | wc -w | tr -d ' ')
			fi
			;;
		*)
			_masters=${CP_REPLICAS:-${num_masters:-0}}
			_workers=${WORKER_REPLICAS:-${num_workers:-0}}
			_type=$(cluster_type "$_masters" "$_workers")
			;;
	esac

	if [ "$_masters" -eq 1 ]; then
		_role="1 master"
	else
		_role="$_masters masters"
	fi
	if [ "$_workers" -eq 1 ]; then
		_role="$_role, 1 worker"
	elif [ "$_workers" -gt 0 ]; then
		_role="$_role, $_workers workers"
	fi

	case "$_plat" in
		kvm) _plat="KVM" ;;
		vmw) _plat="VMware" ;;
		bm)  _plat="bare-metal" ;;
	esac

	_kc=$(cluster_kubeconfig 2>/dev/null) || _kc=""
	_pw=""
	if [ -f iso-agent-based/auth/kubeadmin-password ]; then
		_pw=$(cat iso-agent-based/auth/kubeadmin-password)
	else
		local _sd=""
		_sd=$(cluster_state_dir 2>/dev/null) || _sd=""
		if [ -n "$_sd" ] && [ -f "$_sd/kubeadmin-password" ]; then
			_pw=$(cat "$_sd/kubeadmin-password")
		fi
	fi

	[ "${INFO_ABA:-}" ] && echo
	aba_info "$_cn.$_bd    ${ocp_version:-?}    $_plat    $_type, $_role"
	_card_row "Console" "https://console-openshift-console.apps.$_cn.$_bd"
	_card_row "User" "kubeadmin"
	if [ -n "$_pw" ]; then
		if [ "${INFO_ABA:-}" ]; then
			_pw_row=$(printf '%-12s%s' "Password" "$_pw")
			echo_white "[ABA] $_pw_row"
			if [ -n "${ABA_TRACE_FILE:-}" ]; then
				echo "[ABA] $(printf '%-12s%s' "Password" "***")" >> "$ABA_TRACE_FILE"
			fi
		fi
	else
		_card_row "Password" "(not available)"
	fi
	_card_row "API" "https://api.$_cn.$_bd:6443"
	if [ -n "$_kc" ]; then
		_card_row "Kubeconfig" "$_kc"
	else
		_card_row "Kubeconfig" "(not available)"
	fi
	[ "${INFO_ABA:-}" ] && echo
	starting_ip="$_start" _show_console_hosts "$_cn" "$_bd" "$_masters" "$_workers"
	[ "${INFO_ABA:-}" ] && echo
	_card_row "Terminal" "$(aba_cmd terminal)"
	_card_row "Shell" ". <($(aba_cmd shell))"
	_card_row "Login" ". <($(aba_cmd login))"
	_card_row "Later" "$(aba_cmd day2), $(aba_cmd day2-osus), $(aba_cmd day2-ntp)"
	if [ -n "${ABA_ROOT:-}" ]; then
		_card_row "Help" "$ABA_ROOT/README.md, Day-2 Operations"
	else
		_card_row "Help" "README.md, Day-2 Operations"
	fi
}

# Install just finished. aba info calls show_cluster_card and skips this line.
show_cluster_summary() {
	echo
	if [ "${installed_from:-}" = "imported" ]; then
		aba_success "Cluster imported successfully!"
	else
	aba_success "Cluster installed successfully!"
	fi
	show_cluster_card
}

# Emit export lines for cluster status fields from state.sh.
# Called at the end of normalize-cluster-conf() so state wins over config.
# Drift (config != state) triggers a visible warning — cluster.conf should
# NOT be edited for status fields after install.  Delete cluster first.
_state_override_cluster() {
	local _name="$1" _domain="$2"
	local _state="$HOME/.aba/clusters/$_name.$_domain/state.sh"
	local _status="cluster_name base_domain starting_ip cluster_type machine_network prefix_length platform"
	local _warn_fields="cluster_name base_domain starting_ip cluster_type platform"
	local _field _sval _cval

	source "$_state"

	for _field in $_status; do
		_sval="${!_field:-}"
		[ -z "$_sval" ] && continue
		case " $_warn_fields " in
			*" $_field "*)
				_cval=$(grep "^${_field}=" cluster.conf 2>/dev/null | head -1 | cut -d= -f2- | sed "s/^'\(.*\)'.*/\1/; t; s/^\"\(.*\)\".*/\1/; t; s/[[:space:]]#.*//; s/[[:space:]]*$//")
				if [ "$_cval" ] && [ "$_cval" != "$_sval" ]; then
					aba_warn \
						"cluster.conf has '${_field}=${_cval}' but installed cluster has '${_field}=${_sval}'." \
						"Using installed value. If needed, run 'aba -d $_name delete' before changing cluster.conf."
				fi
				;;
		esac
		# state.sh may store machine_network as CIDR (10.0.0.0/20); split it
		if [ "$_field" = "machine_network" ] && [[ "$_sval" == */* ]]; then
			echo "export machine_network='${_sval%/*}'"      # IP part of CIDR
			echo "export prefix_length='${_sval#*/}'"        # prefix part of CIDR
			continue
		fi
		echo "export ${_field}='${_sval}'"
	done
}

# Emit export lines for mirror status fields from state.sh.
# Called at the end of normalize-mirror-conf() so state wins over config.
# Drift (config != state) triggers a visible warning — mirror.conf should
# NOT be edited after install.  Uninstall first, then change mirror.conf.
# Warning is shown once per process to avoid noisy repeated output.
_state_override_mirror() {
	local _name="$1" _state="$HOME/.aba/mirror/$1/state.sh"
	# ocp_version is intentionally excluded: it must always come from aba.conf (user intent),
	# not from state.sh (mirror fact). After an upgrade sync, state.sh holds the TARGET version,
	# which broke CLI version checks and ISC upgrade-path generation.
	# See BACKLOG.md: "ISC upgrade mode broken by state.sh ocp_version override"
	# and "day2-osus: channel set fails after cross-minor upgrade".
	# mirror_ocp_version and mirror_ocp_upgrade_from are the mirror-fact equivalents:
	# they track what's actually in the mirror registry (set by reg-sync.sh / reg-load.sh).
	local _status="reg_host reg_port reg_path reg_root reg_user reg_pw mirror_ocp_version mirror_ocp_upgrade_from last_action last_action_at"
	local _field _sval _cval _drifted="" _change _vdrift="" _cmd

	source "$_state"

	for _field in $_status; do
		_sval="${!_field:-}"
		[ -z "$_sval" ] && continue
		# A key absent from mirror.conf fails the grep; under set -eo pipefail that would end normalize.
		_cval=$(grep "^${_field}=" mirror.conf 2>/dev/null | head -1 | cut -d= -f2- | sed "s/^'\(.*\)'.*/\1/; t; s/^\"\(.*\)\".*/\1/; t; s/[[:space:]]#.*//; s/[[:space:]]*$//") || true
		if [ "$_cval" ] && [ "$_cval" != "$_sval" ]; then
			if [[ "$_field" == "reg_pw" ]]; then
				_drifted="${_drifted:+$_drifted, }${_field}=*** (installed: ***)"
			else
			_drifted="${_drifted:+$_drifted, }${_field}=${_cval} (installed: ${_sval})"
			fi
		fi
		echo "export ${_field}='${_sval}'"
	done

	# reg_vendor is compared, not overridden: install still dispatches on mirror.conf and keeps
	# the running registry. auto, existing and unknown values are left to reg-install.sh.
	# Read state.sh itself: a legacy state.sh without reg_vendor must not pick up the caller's value.
	_cval=$(fetch_value reg_vendor mirror.conf) || true
	_sval=$(fetch_value reg_vendor "$_state") || true
	case "$_cval" in
		quay|docker|"$_OMR_VENDOR")
			[ -n "$_sval" ] && [ "$_sval" != existing ] && [ "$_sval" != "$_cval" ] && _vdrift=1 ;;
	esac

	# Show drift warnings once per shell process (file flag using $$)
	if { [ -n "$_drifted" ] || [ -n "$_vdrift" ]; } && [ ! -f "$ABA_TMP/drift.$$" ]; then
		touch "$ABA_TMP/drift.$$"
		if [ -n "$_drifted" ]; then
			# uninstall refuses reg_vendor=existing. unregister is the command that drops it.
			if grep -qx 'reg_vendor=existing' "$_state"; then
				_change="To change, run '$(aba_cmd unregister)' first, then edit mirror.conf."
			else
				_change="To change, run '$(aba_cmd uninstall)' first, then edit mirror.conf."
			fi
		aba_warn \
			"mirror.conf differs from installed registry: $_drifted" \
				"Using installed values. $_change"
		fi
		if [ -n "$_vdrift" ]; then
			# From a cluster dir aba_cmd would name the cluster. The absolute mirror path works anywhere.
			if [ -L mirror.conf ]; then
				_cmd=$(_aba_cmd_line "$(dirname "$(readlink -f mirror.conf)")" uninstall)
			else
				_cmd=$(aba_cmd uninstall)
			fi
			aba_warn \
				"The registry ABA set up is '$_sval', but mirror.conf says reg_vendor=$_cval." \
				"To replace it, run '$_cmd', then run the install again." \
				"Then sync or load the images again."
		fi
	fi
}

# Recreate a deleted cluster directory from externalized state backup.
# Returns 0 if successfully recreated, 1 if no backup exists.
# backup/ holds everything needed: configs, markers, macs.conf.
# The third argument is the directory to fill. The default is a new
# child named $_name. Pass "." when already inside aba/<name>.
_recreate_cluster_dir() {
	local _name="$1" _domain="$2" _dest="$3"
	# local clears every name in the statement before the values are set,
	# so ${_dest:-$_name} in that same line would see an empty _name.
	[ -n "$_dest" ] || _dest="$_name"
	local _state_dir="$HOME/.aba/clusters/$_name.$_domain"
	local _backup="$_state_dir/backup"

	[ -s "$_state_dir/state.sh" ] || return 1
	[ -s "$_backup/cluster.conf" ] || return 1

	aba_info "Recreating cluster directory '$_name' from state backup"

	mkdir -p "$_dest"
	cp -pa "$_backup/." "$_dest/"
	ln -fs ../templates/Makefile.cluster "$_dest/Makefile"
	rm -f "$_dest/.init"
	make -s -C "$_dest" init 2>/dev/null || true
	ln -sfn "$_state_dir" "$_dest/clusterstate"

	return 0
}

# Validate a cluster name: DNS label rules + reserved ABA directory names.
# Returns 0 if valid, 1 if invalid (error on stderr).
_valid_cluster_name() {
	local name="$1"
	[ -z "$name" ] && echo_red "Error: cluster name is empty" >&2 && return 1

	if [[ ${#name} -gt 63 || ! "$name" =~ ^[a-z]([a-z0-9-]*[a-z0-9])?$ ]]; then
		echo_red "Error: invalid cluster name '$name' — must be a DNS label (lowercase letters, digits, hyphens; start with letter; max 63 chars)" >&2
		return 1
	fi

	# Reserved ABA directories that must never be used as cluster names
	case "$name" in
		mirror|scripts|cli|templates|tui|build|others|test|ai|tools|rpms|images|catalogs|bundles|docs|devel)
			echo_red "Error: '$name' is a reserved ABA directory name — choose a different cluster name" >&2
			return 1
			;;
	esac

	return 0
}

_valid_mirror_name() {
	local name="$1"
	[ -z "$name" ] && echo_red "Error: mirror name is empty" >&2 && return 1

	if [[ ${#name} -gt 63 || ! "$name" =~ ^[a-z]([a-z0-9-]*[a-z0-9])?$ ]]; then
		echo_red "Error: invalid mirror name '$name' — must be a DNS label (lowercase letters, digits, hyphens; start with letter; max 63 chars)" >&2
		return 1
	fi

	# Reserved ABA directories — 'mirror' is allowed (it's the default mirror name)
	case "$name" in
		scripts|cli|templates|tui|build|others|test|ai|tools|rpms|images|catalogs|bundles|docs|devel)
			echo_red "Error: '$name' is a reserved ABA directory name — choose a different mirror name" >&2
			return 1
			;;
	esac

	return 0
}

verify-cluster-conf() {
	apply_cidr_split
	[ "$verify_conf" = "off" ] && return 0
	[ -f cluster.conf ] && [ ! -s cluster.conf ] && echo_red "$PWD/cluster.conf file is empty!" && return 1
	[ ! -s cluster.conf ] && return 0

	local ret=0
	echo $cluster_name | grep -q -E -i '^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$' || { echo_red "Error: cluster_name incorrectly set or missing in cluster.conf" >&2; ret=1; }

	_valid_domain "$base_domain" || { echo_red "Error: base_domain is invalid in cluster.conf [$base_domain]" >&2; ret=1; }

	# apply_cidr_split (above) separated a CIDR into address + prefix_length.
	echo $machine_network | grep -q -E '^([0-9]{1,3}\.){3}[0-9]{1,3}$' || { echo_red "Error: machine_network is invalid in cluster.conf" >&2; ret=1; }
	echo $prefix_length | grep -q -E '^([0-9]|[1-2][0-9]|3[0-2])$' || { echo_red "Error: prefix_length is invalid in cluster.conf [$prefix_length]" >&2; ret=1; }

	# Node IPs from a starting_ip list (comma); empty for one starting IP
	local node_ips=""
	if [ "$starting_ip" = "ADD-IP-ADDR-HERE" ]; then
		echo_red "Warning: Starting IP address needs to be set in $PWD/cluster.conf.  Try using --starting-ip option." >&2
	else
		if [[ "$starting_ip" == *,* ]]; then
			# The list length needs valid node counts.  Invalid counts are
			# reported below, so skip the list checks without a message.
			if ! normalize_starting_ip "$starting_ip" >/dev/null; then
				echo_red "Error: starting_ip is invalid in cluster.conf: [$starting_ip]. Expected one IPv4 per node, the first in full, bare octets 0-255 (e.g. 10.0.0.10,11,12). Try using --starting-ip option." >&2
				ret=1
			elif [[ "$num_masters" =~ ^[1-9][0-9]*$ && "$num_workers" =~ ^(0|[1-9][0-9]*)$ ]]; then
				node_ips=$(expand_starting_ips "$starting_ip" $(( num_masters + num_workers ))) || ret=1
			else
				ret=1
			fi
		else
			validate_ip "$starting_ip" || { echo_red "Error: starting_ip is invalid in cluster.conf: [$starting_ip]. Try using --starting-ip option." >&2; ret=1; }
		fi

		# Validate starting_ip falls within machine_network CIDR
		if [[ $ret -eq 0 ]] && echo "$machine_network" | grep -q -E '^([0-9]{1,3}\.){3}[0-9]{1,3}$'; then
			local cidr_first_ip=$(int_to_ip $(( $(ip_to_int "$machine_network") + 1 )))
			local cidr_last=$(cidr_last_ip "$machine_network" "$prefix_length")
			local cidr_range="Valid range: $cidr_first_ip - $cidr_last"

			if [ -n "$node_ips" ]; then
				# A list can name any address: check each node IP
				local _ip
				for _ip in $node_ips; do
					if ! ip_in_cidr "$_ip" "$machine_network" "$prefix_length"; then
						echo_red "Error: node IP $_ip in starting_ip is outside the machine_network ($machine_network/$prefix_length). $cidr_range" >&2
						ret=1
					fi
				done
			else
			if ! ip_in_cidr "$starting_ip" "$machine_network" "$prefix_length"; then
				echo_red "Error: starting_ip ($starting_ip) is outside the machine_network ($machine_network/$prefix_length). $cidr_range" >&2
				ret=1
			fi

			# Validate all nodes fit within the CIDR
			local total_nodes=$(( num_masters + num_workers ))
			if (( total_nodes > 0 )); then
				local start_int=$(ip_to_int "$starting_ip")
				local last_node_int=$(( start_int + total_nodes - 1 ))
				local last_node_ip=$(int_to_ip $last_node_int)
				if ! ip_in_cidr "$last_node_ip" "$machine_network" "$prefix_length"; then
					echo_red "Error: not all $total_nodes nodes fit in machine_network ($machine_network/$prefix_length)." \
						"Last node IP would be $last_node_ip. $cidr_range" >&2
					ret=1
					fi
				fi
			fi

			# For non-SNO: check VIPs are within CIDR too
			if (( num_masters > 1 )); then
				if [ -n "${api_vip:-}" ] && echo "$api_vip" | grep -q -E '^([0-9]{1,3}\.){3}[0-9]{1,3}$'; then
					if ! ip_in_cidr "$api_vip" "$machine_network" "$prefix_length"; then
						echo_red "Error: api_vip ($api_vip) is outside the machine_network ($machine_network/$prefix_length). $cidr_range" >&2
						ret=1
					fi
				fi
				if [ -n "${ingress_vip:-}" ] && echo "$ingress_vip" | grep -q -E '^([0-9]{1,3}\.){3}[0-9]{1,3}$'; then
					if ! ip_in_cidr "$ingress_vip" "$machine_network" "$prefix_length"; then
						echo_red "Error: ingress_vip ($ingress_vip) is outside the machine_network ($machine_network/$prefix_length). $cidr_range" >&2
						ret=1
					fi
				fi
				if [ -n "${api_vip:-}" ] && [ -n "${ingress_vip:-}" ] && [ "$api_vip" = "$ingress_vip" ]; then
					echo_red "Error: api_vip and ingress_vip cannot be the same address ($api_vip)" >&2
					ret=1
				fi
			fi
		fi
	fi

	echo $hostPrefix | grep -q -E '^([0-9]|[1-2][0-9]|3[0-2])$' || { echo_red "Error: hostPrefix is invalid in cluster.conf" >&2; ret=1; }

	echo $master_prefix | grep -q -E '^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$' || { echo_red "Error: master_prefix is invalid in cluster.conf" >&2; ret=1; }
	echo $worker_prefix | grep -q -E '^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$' || { echo_red "Error: worker_prefix is invalid in cluster.conf" >&2; ret=1; }

	echo $num_masters | grep -q -E '^[1-9][0-9]*$' || { echo_red "Error: num_masters is invalid in cluster.conf (must be 1 or 3, no leading zeros)" >&2; ret=1; }
	echo $num_workers | grep -q -E '^(0|[1-9][0-9]*)$' || { echo_red "Error: num_workers is invalid in cluster.conf (no leading zeros)" >&2; ret=1; }

	# Topology rules: num_masters must be 1 (SNO) or 3 (compact/standard)
	if echo "$num_masters" | grep -q -E '^[0-9]+$'; then
		[ "$num_masters" -ne 1 ] && [ "$num_masters" -ne 3 ] && { echo_red "Error: num_masters can only be 1 or 3 in cluster.conf" >&2; ret=1; }
		# SNO: workers must be 0 when masters is 1
		[ "$num_masters" -eq 1 ] && [ "$num_workers" -ne 0 ] && { echo_red "Error: num_workers must be 0 when num_masters is 1 (SNO)" >&2; ret=1; }
	fi

	REGEX='^(([A-Za-z0-9][A-Za-z0-9.-]*\.[A-Za-z]{2,})|([A-Za-z0-9-]+)|([0-9]{1,3}(\.[0-9]{1,3}){3}))(,(([A-Za-z0-9][A-Za-z0-9.-]*\.[A-Za-z]{2,})|([A-Za-z0-9-]+)|([0-9]{1,3}(\.[0-9]{1,3}){3})))*$'
	PERL_DNS_IP_REGEX='^(?:25[0-5]|2[0-4]\d|1\d{2}|[0-9]{1,2})(?:\.(?:25[0-5]|2[0-4]\d|1\d{2}|[0-9]{1,2})){3}(?:,(?:25[0-5]|2[0-4]\d|1\d{2}|[0-9]{1,2})(?:\.(?:25[0-5]|2[0-4]\d|1\d{2}|[0-9]{1,2})){3})*$'
	#! echo $dns_servers | grep -q -P $PERL_DNS_IP_REGEX && { echo_red "Error: dns_servers is invalid in cluster.conf [$dns_servers]" >&2; ret=1; }
	[ "$dns_servers" ] && ! echo $dns_servers | grep -q -P $PERL_DNS_IP_REGEX && { echo_red "Error: dns_servers is invalid in cluster.conf [$dns_servers]" >&2; ret=1; }

	echo $next_hop_address | grep -q -E '^([0-9]{1,3}\.){3}[0-9]{1,3}$' || { echo_red "Error: next_hop_address is invalid in cluster.conf" >&2; ret=1; }

	# The next few values are all optional — only validate if set
	if [ -n "${ports:-}" ]; then
		local _p
		for _p in $(echo "$ports" | tr , " "); do
			_valid_port_name "$_p" || { echo_red "Error: invalid port/interface name '$_p' in cluster.conf" >&2; ret=1; break; }
		done
	fi

	[[ -z "$vlan" || ( "$vlan" =~ ^[0-9]+$ && vlan -ge 1 && vlan -le 4094 ) ]] || { echo_red "Error: vlan is invalid in cluster.conf: [$vlan]" >&2; ret=1; }

	[ "${image_source:-}" ] && ! _valid_image_source "$image_source" && { echo_red "Error: image_source is invalid in cluster.conf [$image_source]" >&2; ret=1; }

	# Match a mac *prefix*, e.g. 00:52:11:00:xx: (x is replaced by random number)
	[ "$mac_prefix" ] && ! echo $mac_prefix | grep -q -E '^([0-9A-Fa-fXx]{2}:){5}$' && { aba_warn -p "Error" "mac_prefix is invalid in cluster.conf: [$mac_prefix]" "Expected: 5 octets + trailing colon, e.g. 52:54:00:1a:2b: (use 'x' for random hex, e.g. 52:54:00:xx:xx:)"; ret=1; }

	# mac_prefix is required for virtual platforms (VMs need unique MACs)
	[[ "$platform" == "vmw" || "$platform" == "kvm" ]] && [ -z "$mac_prefix" ] && { aba_warn -p "Error" "mac_prefix is required for platform=$platform in cluster.conf"; ret=1; }

	[ "$master_cpu_count" ] && ! echo $master_cpu_count | grep -q -E '^[1-9][0-9]*$' && { echo_red "Error: master_cpu_count is invalid in cluster.conf: [$master_cpu_count] (must be > 0)" >&2; ret=1; }
	[ "$master_mem" ] && ! echo $master_mem | grep -q -E '^[1-9][0-9]*$' && { echo_red "Error: master_mem is invalid in cluster.conf: [$master_mem] (must be > 0)" >&2; ret=1; }

	[ "$worker_cpu_count" ] && ! echo $worker_cpu_count | grep -q -E '^[1-9][0-9]*$' && { echo_red "Error: worker_cpu_count is invalid in cluster.conf: [$worker_cpu_count] (must be > 0)" >&2; ret=1; }
	[ "$worker_mem" ] && ! echo $worker_mem | grep -q -E '^[1-9][0-9]*$' && { echo_red "Error: worker_mem is invalid in cluster.conf: [$worker_mem] (must be > 0)" >&2; ret=1; }

	[ "$data_disk" ] && ! echo $data_disk | grep -q -E '^[0-9]+$' && { echo_red "Error: data_disk is invalid in cluster.conf: [$data_disk]" >&2; ret=1; }

	# Cross-validate networking (only if individual fields are valid)
	if [[ $ret -eq 0 ]] && validate_ip "$starting_ip" 2>/dev/null && \
	   echo "$machine_network" | grep -q -E '^([0-9]{1,3}\.){3}[0-9]{1,3}$' 2>/dev/null; then
		_validate_network_consistency || ret=1
	fi
	if [[ $ret -eq 0 ]] && [ -n "$node_ips" ]; then
		# Unquoted on purpose: one argument per node IP
		_validate_node_ip_list $node_ips || ret=1
	fi

	return $ret
}

# Path of a hypervisor config file.
# A file in the work directory is a per-cluster override, including an old
# symlink to the repo file. Otherwise the repo file is the default.
# Prints the path. Returns 1 when neither exists.
aba_hv_conf() {
	local _name="${1:-}"
	[ -n "$_name" ] || return 1
	if [ -f "$_name" ]; then
		printf '%s\n' "$_name"
		return 0
	fi
	if [ -n "${ABA_ROOT:-}" ] && [ -f "$ABA_ROOT/$_name" ]; then
		printf '%s\n' "$ABA_ROOT/$_name"
		return 0
	fi
	return 1
}

# True when the resolved hypervisor config exists and is not empty.
aba_hv_conf_ready() {
	local _path
	_path=$(aba_hv_conf "$1") || return 1
	[ -s "$_path" ]
}

normalize-vmware-conf()
{
	# Determine if ESXi or vCenter and adjust VC_FOLDER accordingly

	local _hv
	_hv=$(aba_hv_conf vmware.conf) || return 0
	[ ! -s "$_hv" ] && return 0  # vmware.conf can be empty

	vars=$(_normalize_export < "$_hv")
	eval "$vars"

	# Temporarily unset datacenter/cluster before ESXi detection.
	# Template defaults (GOVC_DATACENTER=Datacenter, GOVC_CLUSTER=Cluster) cause
	# 'govc about' to fail on standalone ESXi where these objects don't exist,
	# preventing the HostAgent grep from ever matching.
	local _saved_dc="${GOVC_DATACENTER:-}" _saved_cl="${GOVC_CLUSTER:-}"
	unset GOVC_DATACENTER GOVC_CLUSTER

	aba_debug "Running: govc about (ESXi detection)"
	if govc about 2>/dev/null | grep -q "^API type:.*HostAgent$"; then
		echo "$vars" | sed -e "s#VC_FOLDER.*#VC_FOLDER=/ha-datacenter/vm#g" -e "/GOVC_DATACENTER/d" -e "/GOVC_CLUSTER/d"
		echo "$vars" | grep -q "VC_FOLDER" || echo "export VC_FOLDER=/ha-datacenter/vm"
		# Explicitly clear vCenter-only vars so any inherited exports are overwritten (Bug #618)
		echo "export GOVC_DATACENTER="
		echo "export GOVC_CLUSTER="
		echo export VC=
	else
		# Restore for vCenter path
		GOVC_DATACENTER="$_saved_dc"
		GOVC_CLUSTER="$_saved_cl"
		echo "$vars"
		echo export VC=1
		# Resolve $GOVC_DATACENTER and $GOVC_CLUSTER placeholders in GOVC_RESOURCE_POOL.
		# Users can write e.g. '/$GOVC_DATACENTER/host/$GOVC_CLUSTER/Resources' in vmware.conf
		# and ABA expands it to the absolute path openshift-install requires.
		# ${var//pattern/replacement} replaces all occurrences of pattern in var.
		# The \$ in the pattern matches a literal '$' character.
		if [ -n "${GOVC_RESOURCE_POOL:-}" ]; then
			local _rp="${GOVC_RESOURCE_POOL//\$GOVC_DATACENTER/$GOVC_DATACENTER}"
			_rp="${_rp//\$GOVC_CLUSTER/$GOVC_CLUSTER}"
			echo "export GOVC_RESOURCE_POOL='$_rp'"
		fi
	fi
}

# Resolve the resource-pool path used by the vSphere preflight RES-06 check (Phase 2).
# When GOVC_RESOURCE_POOL is set and non-empty, echo it unchanged - normalize-vmware-conf
# has already expanded any $GOVC_DATACENTER / $GOVC_CLUSTER placeholders inside the value.
# When unset or empty, echo the implicit per-cluster default path that vSphere always
# provisions: /<DC>/host/<Cluster>/Resources. Callers pass the result to
# `govc object.collect -s "<path>" name` to probe existence.
#
# This lives OUTSIDE normalize-vmware-conf because the default-path computation is a
# DERIVED value; normalize-*-conf helpers emit only file/default VALUES (CLAUDE.md +
# Phase 1 carry-forward). Placeholder expansion of an explicit value is a separate
# concern, already handled inside normalize-vmware-conf.
resolve-default-resource-pool() {
	if [ -n "${GOVC_RESOURCE_POOL:-}" ]; then
		echo "$GOVC_RESOURCE_POOL"
	else
		echo "/$GOVC_DATACENTER/host/$GOVC_CLUSTER/Resources"
	fi
}

normalize-bmc-conf()
{
	# Normalize/sanitize bmc.conf. Single entry point for BMC config reads.
	# Mirrors normalize-vmware-conf shape (see above). Adds mode-0600 enforcement
	# and bmc_password_* filtering on the echoed stdout so downstream consumers
	# (.bk backups, aba show config, aba_debug env snapshots) never see plaintext.
	#
	# NOTE: do NOT pipe through `awk '{print $1}'` - bmc_password_* values
	# containing spaces would be truncated (same precedent as GOVC_PASSWORD above).

	# INT-03 silent-skip: absent file -> return 0, no output, no env change.
	[ -f bmc.conf ] || return 0

	# Mode-0600 enforcement BEFORE eval (defense against file-poison if perms drift).
	# Accept only modes whose last two digits are "00" (600, 400, 500, 700) so that
	# group/world read/write/exec is rejected. GNU stat -c '%a' emits octal (no BSD target).
	local mode
	mode=$(stat -c '%a' bmc.conf)
	case "$mode" in
		*00) : ;;
		*)   aba_abort "bmc.conf must be mode 0600 (found: $mode - run: chmod 600 bmc.conf)" ;;
	esac

	# Strip comments, trim whitespace, prepend 'export '. Mirror of normalize-vmware-conf.
	local vars
	vars=$(cat bmc.conf | \
		sed -E \
			-e "s/^\s*#.*//g" \
			-e '/^[ \t]*$/d' -e "s/^[ \t]*//g" -e "s/[ \t]*$//g" \
			-e "s/^(([^']*'[^']*')*[^']*)#.*$/\1/" | \
		sed -e "s/^/export /g")

	# eval populates the process env so _bm_build_auth can read bmc_password_<node>
	# via ${!varname} indirection in preflight-check-bm.sh.
	eval "$vars"

	# D-11 / Phase 10: validate mac_discovery_<node> allowlist. Only "disabled"
	# or unset is accepted in v1.1; any other value calls aba_abort. Kept inline
	# (not extracted to a helper) to preserve the single-grep-point pattern.
	local _mdv _mdval
	for _mdv in $(compgen -v mac_discovery_ 2>/dev/null); do
		_mdval="${!_mdv}"
		case "$_mdval" in
			disabled|'') : ;;
			*)
				aba_abort "BMC: $_mdv='$_mdval' must be 'disabled' or unset (only allowed value in v1.1 per D-09)"
				;;
		esac
	done

	# D-09 advisory cross-field check: warn (do NOT abort) when discovery is opted
	# out but no operator mac_<node> is set in this env. The hard-fail with MAC-09
	# lands in preflight-check-bm.sh (Plan 10-02) where the full cluster context
	# (including cluster.conf mac_master*/mac_worker* values) is available.
	# Hard-aborting here would regress D-16 (v1.1-compatible bmc.conf with no
	# mac_discovery_* still works) because normalize-bmc-conf is called from
	# multiple sites before cluster.conf is loaded.
	local _mdnode _macvar
	for _mdv in $(compgen -v mac_discovery_ 2>/dev/null); do
		[ "${!_mdv}" = "disabled" ] || continue
		_mdnode="${_mdv#mac_discovery_}"
		_macvar="mac_${_mdnode}"
		if [ -z "${!_macvar:-}" ]; then
			aba_warn "BMC: mac_discovery_${_mdnode}=disabled but mac_${_mdnode} not set in bmc.conf - cluster.conf must provide mac_master*/mac_worker* (final check in preflight)"
		fi
	done

	# Filter bmc_password_* from echoed stdout. Consumers of this output never see plaintext.
	echo "$vars" | grep -v '^export bmc_password_'
}

# BMC host inventory helpers (derived from bmc.conf — not normalize*() output; ADR-005).
# Single grep/sed chokepoint for "any / how many / which bmc_host_* nodes".

# List node name suffixes from bmc_host_<node>= lines (declaration order).
# Empty stdout if bmc.conf absent or no matching keys.
bmc_host_list() {
	[ -f bmc.conf ] || return 0
	grep -E '^[[:space:]]*bmc_host_[A-Za-z0-9_-]+=' bmc.conf \
		| sed -E 's/^[[:space:]]*bmc_host_([A-Za-z0-9_-]+)=.*/\1/'
}

# Count of bmc_host_* nodes (0 if none / no file).
bmc_host_count() {
	local n=0
	n=$(bmc_host_list | grep -c . || true)
	echo "${n:-0}"
}

# Return 0 if at least one bmc_host_* key is defined.
bmc_has_hosts() {
	[ -f bmc.conf ] || return 1
	grep -qE '^[[:space:]]*bmc_host_[A-Za-z0-9_-]+=' bmc.conf
}

bmc_redact_env()
{
	# D-07 chokepoint: emit 'export <var>=<val>' lines for every BMC config env var
	# EXCEPT bmc_password_*. Used by any consumer that needs a BMC env snapshot
	# (aba show config, .bk backup, aba_debug env dump). One place filters passwords.
	#
	# compgen -v lists ALL shell variable names starting with the given prefix (bash 4.0+).
	# We also emit iso_url (cluster-level, no suffix). bmc_password_* is filtered explicitly.
	# Single-quote wrapping protects values with spaces; internal single quotes are rare
	# in hostnames/usernames but the caller is responsible for sanitizing exotic values.

	local var
	for var in $(compgen -v bmc_) iso_url; do
		# Skip unset iso_url (compgen already filters unset bmc_* since they wouldn't exist).
		[ "$var" = "iso_url" ] && [ -z "${iso_url+x}" ] && continue
		case "$var" in
			bmc_password_*) continue ;;
		esac
		printf "export %s='%s'\n" "$var" "${!var}"
	done
}

normalize-kvm-conf()
{
	local _hv
	_hv=$(aba_hv_conf kvm.conf) || return 0
	[ ! -s "$_hv" ] && return 0

	local vars
	vars=$(_normalize_export < "$_hv")
	eval "$vars"
	echo "$vars"

	# Extract KVM_HOST (user@host) from LIBVIRT_URI for scp/ssh
	local kvm_host
	kvm_host=$(echo "$LIBVIRT_URI" | sed -E 's|^[^:]+://([^/]+)/.*|\1|')
	echo "export KVM_HOST=$kvm_host"
}

# Print bridge or network for KVM_NETWORK.
# A host interface of that name is a bridge. Otherwise a libvirt network
# (virsh net-info) is a network. KVM_NETWORK_TYPE in kvm.conf overrides.
# Return 0 and print the kind, 1 when the name is neither, 2 when the
# override is not bridge or network.
kvm_network_kind() {
	local kind=${KVM_NETWORK_TYPE:-}
	case "$kind" in
		bridge|network) ;;
		'') kind= ;;
		*) return 2 ;;
	esac
	[ -n "${KVM_NETWORK:-}" ] || return 1

	# Same name as both an interface and a libvirt network stays a bridge
	# unless kvm.conf says network. That keeps existing bridge labs.
	if [ "$kind" = bridge ] || [ -z "$kind" ]; then
		if ssh -F "$HOME/.aba/ssh.conf" "$KVM_HOST" "test -d '/sys/class/net/$KVM_NETWORK'" 2>/dev/null; then
			printf '%s\n' bridge
			if [ -n "$kind" ]; then
				aba_debug "KVM_NETWORK_TYPE=bridge in kvm.conf"
			else
				aba_debug "KVM_NETWORK=$KVM_NETWORK is a host interface, using a bridge"
			fi
			return 0
		fi
		[ "$kind" = bridge ] && return 1
	fi

	if [ "$kind" = network ] || [ -z "$kind" ]; then
		if virsh -c "$LIBVIRT_URI" net-info "$KVM_NETWORK" >/dev/null 2>&1; then
			printf '%s\n' network
			if [ -n "$kind" ]; then
				aba_debug "KVM_NETWORK_TYPE=network in kvm.conf"
			else
				aba_debug "KVM_NETWORK=$KVM_NETWORK is a libvirt network"
			fi
			return 0
		fi
	fi
	return 1
}

install_rpms() {
	# Try to install the RPMs only if they are missing
	# On RHEL 8, `rpm -q python3` fails even after `dnf install python3`
	# because the actual RPM is `python36` (or `python3.11`, etc.).
	# DNF resolves the virtual provide, but rpm -q does not.
	# Check for /usr/bin/python3 instead to avoid re-running dnf every time.
	local rpms_to_install=

	for rpm in $@
	do
		# Skip python3 RPM check if the binary already exists (RHEL 8 compat)
		[ "$rpm" = "python3" ] && [ -x /usr/bin/python3 ] && continue
		# Check if each rpm is already installed.  Don't run dnf unless we have to.
		rpm -q --quiet $rpm || rpms_to_install="$rpms_to_install $rpm" 
	done

	if [ "$rpms_to_install" ]; then
		echo "Installing required rpm packages:$rpms_to_install (logging to .dnf-install.log). Please wait!" >&2  # send to stderr so this can be seen during "aba bundle -o -"
		if ! aba_sudo dnf install $rpms_to_install -y >> .dnf-install.log 2>&1; then
			aba_warn \
				"an error occurred during rpm installation. See the logs at .dnf-install.log." \
				"If dnf cannot be used to install rpm packages, please install the following packages manually and try again!" 
			aba_info $rpms_to_install >&2

			return 1
		fi
	fi
}

ask() {
	aba_debug $0: aba.conf ask=$ask ASK_OVERRIDE=${ASK_OVERRIDE:-} ASK_ALWAYS=${ASK_ALWAYS:-}
	local ret_default=
	local force_always=

	# Default reply is 'yes' (or 'no') and return 0
	yn_opts="(y/n) [y]"
	def_response=y
	local auto_response=
	[ "$1" == "-n" ] && def_response=n && yn_opts="(y/n) [n]" && shift
	[ "$1" == "-y" ] && def_response=y && yn_opts="(y/n) [y]" && shift
	# --always: force interactive even when ask=false (BM edit/boot gates).
	# Does NOT override aba -y (ASK_OVERRIDE) — automation still skips prompts.
	[ "$1" == "--always" ] && force_always=1 && shift
	# --auto-yes/--auto-no: override the non-interactive (ask=false) answer
	# independently of the interactive default (-n/-y).  Allows e.g.
	# "ask -n --auto-yes" = human default N (safe), automation default Y (proceed).
	[ "$1" == "--auto-yes" ] && auto_response=y && shift
	[ "$1" == "--auto-no" ] && auto_response=n && shift
	timer=
	[ "$1" == "-t" ] && timer="-t $2" && shift 2

	# Precedence: aba -y → auto; --always/ASK_ALWAYS → interactive; ask=false → auto.
	if [ "${ASK_OVERRIDE:-}" ]; then
		ret_default="-y"
	elif [ -n "${ASK_ALWAYS:-}" ] || [ -n "$force_always" ]; then
		ret_default=
	else
		source <(normalize-aba-conf)  # missing aba.conf → ask=true (safe)
		aba_debug $0: aba.conf ask=$ask ASK_OVERRIDE=${ASK_OVERRIDE:-}
		[ ! "$ask" ] && ret_default="ask=false"
	fi

	# Preserve newlines in multi-line prompts.
	# 1) Always quote the message ("$*") — unquoted $@ collapses \n to spaces.
	# 2) Multi-line: print body with newlines, then "? (y/n):" on its own line.
	#    (echo_* -n used to apply -n to every line and glue the blob; fixed in
	#    _color_echo, but keep this layout for readable CLI prompts.)
	local _ask_msg="$*"
	if [[ "$_ask_msg" == *$'\n'* ]]; then
		# Same rule as aba_info -m: one [ABA] per physical line.
		local _aline=
		while IFS= read -r _aline; do
			echo_yellow "[ABA] $_aline" >&2
		done <<< "$_ask_msg"
		echo_yellow -n "[ABA] ? $yn_opts: " >&2
	else
		echo_yellow -n "[ABA] ${_ask_msg}? $yn_opts: " >&2
	fi
	if [ "$ret_default" ]; then
		echo_white "[default: $ret_default]" >&2
		# ASK_OVERRIDE (-y flag): always proceed (like dnf -y)
		# unless --auto-no explicitly blocks this specific prompt
		if [ "$ret_default" = "-y" ]; then
			[ "${auto_response:-}" = "n" ] && return 1
			return 0
		fi
		# ask=false (config): use auto_response if set, else def_response
		local effective=${auto_response:-$def_response}
		[ "$effective" = "n" ] && return 1
		return 0
	fi
	# TUI progress PROMPT (does NOT change CLI output):
	#   CLI already printed _ask_msg with real newlines via echo_yellow above.
	#   FIFO is line-oriented (one event per line), so multi-line ask text must
	#   be encoded as literal \n here; tui-progress.sh expands them back for
	#   the yes/no dialog only. When ABA_PROGRESS_FIFO is unset, this block is
	#   skipped — pure CLI/ask behavior is unchanged.
	if [ -n "${ABA_PROGRESS_FIFO:-}" ]; then
		local _ask_prompt="$_ask_msg"
		_ask_prompt=${_ask_prompt//$'\n'/\\n}
		aba_progress "PROMPT|${_ask_prompt}|$def_response"
	fi
	read $timer yn
	[ -n "${ABA_PROGRESS_FIFO:-}" ] && aba_progress "PROMPT_DONE"

	# Empty input = use default
	if [ ! "$yn" ]; then
		[ "$def_response" = "n" ] && return 1 || return 0
	fi
	# Explicit yes
	{ [ "$yn" = "y" ] || [ "$yn" = "Y" ] || [ "$yn" = "yes" ] || [ "$yn" = "Yes" ] || [ "$yn" = "YES" ]; } && return 0
	# Explicit no
	{ [ "$yn" = "n" ] || [ "$yn" = "N" ] || [ "$yn" = "no" ] || [ "$yn" = "No" ] || [ "$yn" = "NO" ]; } && return 1
	# Unrecognized input — don't proceed (safety: only explicit y/Y/yes means yes)
	return 1
}

edit_file() {
	conf_file=$1
	shift
	msg="$*"

	if ask_is_on; then
		if [ ! "$editor" -o "$editor" == "none" ]; then
			echo
			echo_yellow "The file '$PWD/$conf_file' has been created (editor=none in aba.conf). Please edit it & repeat the same command."

			return 1
		else
			ask "$msg" || return 1
			if [ -n "${ABA_TTY_FD:-}" ]; then
				$editor $conf_file >&${ABA_TTY_FD} 2>&1
			else
				$editor $conf_file
			fi
		fi
	else
		echo_yellow "'$conf_file' has been created for you (skipping edit since ask=false in aba.conf)."
	fi

	return 0
}

try_cmd() {
	# Run a command with retries and optional increasing backoff.
	# Usage: try_cmd [-n attempts] [-d delay] [-D increase] [-m message] [-q|-Q] [--] cmd [args...]
	#   -n  max attempts        (default: 3)
	#   -d  initial delay in s  (default: 5)
	#   -D  add to delay each retry (default: 0 = fixed delay)
	#   -m  context label for log messages (default: first word of command)
	#   -q  quiet: only show final success/failure, suppress per-attempt chatter
	#   -Q  silent: suppress all try_cmd output; return code only
	local _tc_attempts=3 _tc_delay=5 _tc_increase=0 _tc_message="" _tc_quiet="" _tc_silent=""

	while [ $# -gt 0 ]; do
		case "$1" in
			-n) _tc_attempts="$2"; shift 2 ;;
			-d) _tc_delay="$2"; shift 2 ;;
			-D) _tc_increase="$2"; shift 2 ;;
			-m) _tc_message="$2"; shift 2 ;;
			-q) _tc_quiet=1; shift ;;
			-Q) _tc_silent=1; shift ;;
			--) shift; break ;;
			*)  break ;;
		esac
	done

	[ $# -eq 0 ] && { echo_red "try_cmd: no command specified" >&2; return 1; }

	local _tc_label="${_tc_message:-$1}"
	local _tc_count=1 _tc_pause=$_tc_delay _tc_rc=0

	while [ $_tc_count -le $_tc_attempts ]; do
		# Only show retry messages from attempt 2 onwards (silence = success on first try)
		[ -z "$_tc_silent" ] && [ -z "$_tc_quiet" ] && [ $_tc_count -gt 1 ] && \
			aba_info "Retry $_tc_count/$_tc_attempts: $_tc_label" >&2

		_tc_rc=0
		"$@" || _tc_rc=$?

		if [ $_tc_rc -eq 0 ]; then
			[ -z "$_tc_silent" ] && [ -z "$_tc_quiet" ] && [ $_tc_attempts -gt 1 ] && \
				aba_success "$_tc_label" >&2
			return 0
		fi

		_tc_count=$(( _tc_count + 1 ))
		if [ $_tc_count -le $_tc_attempts ]; then
			[ -z "$_tc_silent" ] && [ -z "$_tc_quiet" ] && \
				aba_warn "$_tc_label failed (attempt $(( _tc_count - 1 ))/$_tc_attempts), retrying in ${_tc_pause}s ..."
			sleep $_tc_pause
			_tc_pause=$(( _tc_pause + _tc_increase ))
		fi
	done

	[ -z "$_tc_silent" ] && \
		echo_red "[ABA] Failed after $_tc_attempts attempts: $_tc_label" >&2
	return $_tc_rc
}

# Compact elapsed for aba_wait_show: "45s" if <1m; "4m" or "4m20s" if >=1m (no spaces).
_aba_format_elapsed() {
	local s=$1
	local m=$(( s / 60 ))
	local r=$(( s % 60 ))
	if [ "$s" -lt 60 ]; then
		printf '%ds' "$s"
	elif [ "$r" -eq 0 ]; then
		printf '%dm' "$m"
	else
		printf '%dm%ds' "$m" "$r"
	fi
}

# Poll until command succeeds or wall-clock budget is exhausted.
# Usage: aba_wait_show <message> <interval_sec> <max_sec> <command>
# Evaluates <command> each iteration; exit 0 => success. Always prints progress (not gated by INFO_ABA).
# The spinner runs in the background so it keeps updating even when the
# check command blocks (e.g. curl --connect-timeout 10).  The check command
# runs via eval so caller-defined functions are available.
# TTY: spinner refreshes every 0.2s. Non-TTY: one elapsed tick per check cycle.
#
# Uses ( ) function body so job table, traps, and set options are isolated.
aba_wait_show() (
	msg=$(_aba_hide_ctrlc "$1")
	interval=$2
	max=$3
	shift 3
	check_cmd=$*
	max_fmt=$(_aba_format_elapsed "$max")

	if ! [[ "$interval" =~ ^[0-9]+$ ]] || ! [[ "$max" =~ ^[0-9]+$ ]]; then
		echo_red "[ABA] aba_wait_show: interval and max_sec must be non-negative integers" >&2
		return 2
	fi

	set +m
	trap - ERR

	use_tty=0
	[ -t "${ABA_TTY_FD:-1}" ] && [ -z "${PLAIN_OUTPUT:-}" ] && use_tty=1

	# Check command output goes to a debug log (not /dev/null) so failures
	# are diagnosable.  Truncated on each aba_wait_show invocation.
	_wait_log="$HOME/.aba/logs/.aba-wait-show.log"
	mkdir -p "$(dirname "$_wait_log")"
	: > "$_wait_log"

	start_ts=$(date +%s)
	_spinner_pid=
	hdr_done=

	# Launch a background spinner that updates every 0.5s (TTY only).
	_start_spinner() {
		[ "$use_tty" -eq 0 ] && return
		[ -n "$_spinner_pid" ] && return
		(
			_frames=( '|' '/' '-' '\' )
			_s=0
			while true; do
				_e=$(( $(date +%s) - start_ts ))
				printf '\r[ABA] %s  %s  %s (max %s)\033[K' "$msg" "${_frames[$(( _s % 4 ))]}" "$(_aba_format_elapsed "$_e")" "$max_fmt"
				_s=$(( _s + 1 ))
				sleep 0.2
			done
		) &
		_spinner_pid=$!
	}

	_stop_spinner() {
		[ -z "$_spinner_pid" ] && return
		kill "$_spinner_pid" 2>/dev/null
		wait "$_spinner_pid" 2>/dev/null || true
		_spinner_pid=
	}

	# Check is launched under set -m so PGID==PID; kill the whole group.
	_kill_check() {
		local pid=${1:-}
		[ -n "$pid" ] || return 0
		kill -TERM -- -"$pid" 2>/dev/null || kill -TERM "$pid" 2>/dev/null || true
		kill -KILL -- -"$pid" 2>/dev/null || kill -KILL "$pid" 2>/dev/null || true
	}

	_cleaned=
	_cleanup() {
		[ -n "$_cleaned" ] && return
		_cleaned=1
		_stop_spinner
		if [ -n "${_cmd_pid:-}" ]; then
			_kill_check "$_cmd_pid"
			wait "$_cmd_pid" 2>/dev/null || true
			_cmd_pid=
		fi
		if [ "$use_tty" -eq 1 ]; then
			_final=$(( $(date +%s) - start_ts ))
			printf '\r[ABA] %s     %s (max %s)\033[K\n' "$msg" "$(_aba_format_elapsed "$_final")" "$max_fmt"
		elif [ -n "$hdr_done" ]; then
			printf '\n'
		fi
	}
	trap '_cleanup; exit 130' INT
	trap '_cleanup; exit 143' TERM
	trap '_cleanup' EXIT

	_rc=1
	_start_spinner

	while true; do
		elapsed=$(( $(date +%s) - start_ts ))
		[ "$elapsed" -ge "$max" ] && break

		# eval in a forked subshell so caller-defined functions are available.
		# set -m: own process group so _kill_check can reap the whole tree.
		remaining=$(( max - elapsed ))
		cmd_rc=0
		set -m 2>/dev/null || true
		( eval "$check_cmd" ) >> "$_wait_log" 2>&1 &
		_cmd_pid=$!
		set +m 2>/dev/null || true
		_deadline=$(( $(date +%s) + remaining ))
		while kill -0 "$_cmd_pid" 2>/dev/null; do
			[ "$(date +%s)" -ge "$_deadline" ] && { _kill_check "$_cmd_pid"; break; }
			# Bg sleep + wait: foreground sleep + SIGINT triggers bash WCE
			# which suppresses the INT trap; this pattern keeps the trap alive.
			sleep 0.2 &
			wait $! 2>/dev/null || true
		done
		wait "$_cmd_pid" 2>/dev/null || cmd_rc=$?

		elapsed=$(( $(date +%s) - start_ts ))
		[ "$cmd_rc" -eq 0 ] && { _rc=0; break; }
		[ "$elapsed" -ge "$max" ] && break

		# Non-TTY: print elapsed tick after each failed check
		if [ "$use_tty" -eq 0 ]; then
			[ -z "$hdr_done" ] && { printf '[ABA] %s (max %s) ... ' "$msg" "$max_fmt"; hdr_done=1; }
			printf '%s ' "$(_aba_format_elapsed "$elapsed")"
		fi

		# Sleep for the interval (or remaining budget, whichever is less)
		# Same bg+wait pattern so SIGINT during interval sleep is trapped.
		remaining=$(( max - elapsed ))
		wait_secs=$(( interval < remaining ? interval : remaining ))
		if [ "$wait_secs" -gt 0 ]; then
			sleep "$wait_secs" &
			wait $! 2>/dev/null || true
		fi
	done

	_cleanup
	return "$_rc"
)

# Semver-aware sort (stdin -> stdout). Handles pre-release: ec < rc < GA.
# sort -V puts pre-release suffixes ABOVE bare versions (wrong for semver);
# the -zzz trick tags GA versions so they sort after their pre-release siblings.
_semver_sort() {
	sed 's/^\([0-9]*\.[0-9]*\.[0-9]*\)$/\1-zzz/' | sort -V "$@" | sed 's/-zzz$//'
}

# Check if version1 is strictly greater than version2 (semver-aware).
is_version_greater() {
	local version1=$1
	local version2=$2

	local sorted_versions=$(printf "%s\n%s" "$version1" "$version2" \
		| _semver_sort \
		| tr "\n" "|")

	[[ "$sorted_versions" != "$version1|$version2|" ]]
}

longest_line() {
    # Calculate the longest line from stdin
    awk '{
        if (length($0) > max) {
            max = length($0)
            longest = $0
        }
    } END {
        print max
    }'
}

oc_mirror_version() {
	oc-mirror version --output json 2>/dev/null | jq -r '.clientVersion.gitVersion' | cut -d- -f1
}

files_on_same_device() {
	# Check if two file paths were provided
	if [ "$#" -ne 2 ]; then
		echo "Usage: files_on_same_device <file_path1> <file_path2>"

		return 1
	fi

	# Get the device number for each file path using 'stat'
	DIR1=$(dirname "$1")
	DIR2=$(dirname "$2")

	DEV1=$(stat -c %d "$DIR1")
	DEV2=$(stat -c %d "$DIR2")

	# Compare the device numbers
	[ "$DEV1" == "$DEV2" ] && return 0 || return 1
}


# Cincinnati API endpoint -- same URL for OCP 4.x and 5.x (confirmed Apr 2026).
# Channel names follow the pattern: stable-X.Y, fast-X.Y, candidate-X.Y
ABA_GRAPH_API="https://api.openshift.com/api/upgrades_info/v1/graph"

# Architecture: default is amd64
ARCH="${ARCH:-amd64}"
[[ "$ARCH" == "x86_64" ]] && ARCH="amd64"

# Cache settings
ABA_CACHE_DIR="${ABA_CACHE_DIR:-$HOME/.aba/cache}"
ABA_CACHE_TTL="${ABA_CACHE_TTL:-100m}"
# Note: Cache directory is created lazily when first needed

# Convert human-readable duration string to seconds (e.g. 30m, 12h, 1d, 300s, or bare integer)
parse_duration() {
	local val="$1"
	local num
	case "$val" in
		*d) num=${val%d} ;;
		*h) num=${val%h} ;;
		*m) num=${val%m} ;;
		*s) num=${val%s} ;;
		*)  num=$val ;;
	esac
	if ! [[ "$num" =~ ^[0-9]+$ ]]; then
		echo_red "Error: invalid duration '$val' — use a single unit: 30m, 12h, 1d, 300s, or a bare number of seconds" >&2
		return 1
	fi
	case "$val" in
		*d) echo $(( num * 86400 )) ;;
		*h) echo $(( num * 3600 )) ;;
		*m) echo $(( num * 60 )) ;;
		*s) echo "$num" ;;
		*)  echo "$num" ;;
	esac
}

############################################
# Helpers (best-effort, no error output)
############################################

_now() {
	date +%s
}

_cache_fresh() {
	local file="$1" ttl="$2"
	[[ -s "$file" ]] || return 1
	local age
	age=$(( $(_now) - $(stat -c %Y "$file" 2>/dev/null || echo 0) ))
	(( age < ttl ))
}

# safe fetch:
# - only replaces cache on successful fetch + optional validator
# - never prints errors; returns 0 if cache exists (fresh or stale), 1 only if nothing usable
_fetch_cached() {
	local url="$1" cache_file="$2" ttl="$3" validator_fn="${4:-}"

	if _cache_fresh "$cache_file" "$ttl"; then
		return 0
	fi

	# Lazy creation: ensure cache directory exists before creating temp files
	mkdir -p "$(dirname "$cache_file")" 2>/dev/null || true

	local tmp
	tmp="$(mktemp "${cache_file}.XXXXXX")" || true

	# Retry transient failures (DNS, connection reset) — curl --retry alone skips DNS errors
	# Worst case: 3 × 30s max-time + 2 × 2s delay = ~94s
	if [[ -n "$tmp" ]] && try_cmd -n 3 -d 2 -q curl -f -s --connect-timeout 5 --max-time 30 "$url" -o "$tmp"; then
		if [[ -n "$validator_fn" ]]; then
			if "$validator_fn" "$tmp"; then
				mv -f "$tmp" "$cache_file"
			else
				rm -f "$tmp"
			fi
		else
			mv -f "$tmp" "$cache_file"
		fi
	else
		aba_debug "fetch failed: $url"
		rm -f "$tmp" 2>/dev/null || true
	fi

	[[ -s "$cache_file" ]]
}

_validate_json_file() {
	jq -c '.' "$1" >/dev/null 2>&1
}

_is_ga_version() {
	[[ "$1" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
}

# X.Y.Z or X.Y.Z-<suffix>.N (e.g. 4.22.0-rc.1, 5.0.0-ec.2)
_is_version_string() {
	[[ "${1:-}" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[a-z]+\.[0-9]+)?$ ]]
}

# X.Y (partial/minor version, e.g. 4.22)
_is_minor_version() {
	[[ "${1:-}" =~ ^[0-9]+\.[0-9]+$ ]]
}

# decrement minor: "4.21" -> "4.20" ; "4.0" -> "" (no prev)
_prev_minor() {
	local minor="$1"
	local x y
	x="${minor%%.*}"                           # major: "4.21" → "4"
	y="${minor#*.}"                            # minor: "4.21" → "21"
	[[ "$y" =~ ^[0-9]+$ ]] || { echo ""; return 0; }
	(( y > 0 )) || { echo ""; return 0; }
	echo "${x}.$((y - 1))"
}

# Next minor in the same major: "4.22" -> "4.23" ; "5.0" -> "5.1"
_next_minor() {
	local minor="$1"
	local x y
	x="${minor%%.*}"
	y="${minor#*.}"
	[[ "$x" =~ ^[0-9]+$ && "$y" =~ ^[0-9]+$ ]] || { echo ""; return 0; }
	echo "${x}.$(( y + 1 ))"
}

# First minor of the next major: "4.22" -> "5.0" ; "5.7" -> "6.0"
_next_major() {
	local minor="$1"
	local x
	x="${minor%%.*}"
	[[ "$x" =~ ^[0-9]+$ ]] || { echo ""; return 0; }
	echo "$(( x + 1 )).0"
}

# Version field from a cached release.txt. Empty when the file has none.
_cdn_release_txt_version() {
	local file="$1"
	[ -s "$file" ] || return 0
	grep -Eo 'Version: +[0-9]+\.[0-9]+\..+' "$file" 2>/dev/null | awk '{print $2}' | head -n1
}

# Echo ver only when its first component is major. A 5.x tip is not a 4.x tip.
_cdn_version_for_major() {
	local ver="$1" major="$2"
	[[ -n "$ver" && "${ver%%.*}" == "$major" ]] || return 0
	echo "$ver"
}

# Highest channel-MAJOR.Y tip under openshift-vMAJOR (e.g. stable-4.22 → 4.22.22).
# Used when the floating ocp/<channel> tip has crossed into another major.
_cdn_scoped_tip_version() {
	local channel="${1:-stable}"
	local major="$2"
	local index_url index_cache tip_dir tip_url tip_cache latest_ver

	[[ "$major" =~ ^[0-9]+$ ]] || { echo ""; return 0; }

	index_url="https://mirror.openshift.com/pub/openshift-v${major}/${ARCH}/clients/ocp/"
	index_cache="${ABA_CACHE_DIR}/ocp_index_v${major}_${ARCH}.html"
	_fetch_cached "$index_url" "$index_cache" "$(parse_duration "$ABA_CACHE_TTL")" "" || { echo ""; return 0; }

	# Directory links look like href="stable-4.22/"; pick highest Y for this major.
	# href=" stops unstable-4.22 from matching the stable-4.22 pattern.
	tip_dir="$(grep -Eo "href=\"${channel}-${major}\.[0-9]+/\"" "$index_cache" 2>/dev/null \
		| sed -E 's/^href="([^"]+)\/"$/\1/' \
		| sort -t. -k2,2n \
		| tail -n1)"
	[[ -n "$tip_dir" ]] || { echo ""; return 0; }

	tip_url="https://mirror.openshift.com/pub/openshift-v${major}/${ARCH}/clients/ocp/${tip_dir}/release.txt"
	tip_cache="${ABA_CACHE_DIR}/release_${tip_dir}_${ARCH}.txt"
	_fetch_cached "$tip_url" "$tip_cache" "$(parse_duration "$ABA_CACHE_TTL")" "" || { echo ""; return 0; }

	latest_ver="$(_cdn_release_txt_version "$tip_cache")"
	_cdn_version_for_major "$latest_ver" "$major"
}

# Full Version: string from CDN release.txt for channel + major (openshift-vN/...).
# Cincinnati is channel-tip truth; CDN is only the floating download anchor (can lag
# or, after a major GA, publish the next major under the previous tree —
# e.g. openshift-v4/.../ocp/stable → 5.0.1). Same-major tips only.
_cdn_tip_version() {
	local channel="${1:-stable}"
	local major="$2"
	local url cache_file latest_ver

	[[ "$major" =~ ^[0-9]+$ ]] || { echo ""; return 0; }

	url="https://mirror.openshift.com/pub/openshift-v${major}/${ARCH}/clients/ocp/${channel}/release.txt"
	cache_file="${ABA_CACHE_DIR}/release_${channel}_v${major}_${ARCH}.txt"

	if _fetch_cached "$url" "$cache_file" "$(parse_duration "$ABA_CACHE_TTL")" ""; then
		latest_ver="$(_cdn_version_for_major "$(_cdn_release_txt_version "$cache_file")" "$major")"
		if [[ -n "$latest_ver" ]]; then
			echo "$latest_ver"
				return 0
			fi
		fi

	# Floating tip empty or wrong major → highest channel-MAJOR.Y under this tree.
	_cdn_scoped_tip_version "$channel" "$major"
}

# CDN floating-tip minor for a specific major. Rejects cross-contaminated tips
# (e.g. v5 path still publishing 4.x). Used to step back across majors at X.0.
_cdn_tip_minor() {
	local channel="${1:-stable}"
	local major="$2"
	local latest_ver tip_minor tip_maj

	latest_ver="$(_cdn_tip_version "$channel" "$major")"
	[[ -n "$latest_ver" ]] || { echo ""; return 0; }

	tip_minor="$(_ver_minor "$latest_ver")"
	tip_maj="${tip_minor%%.*}"
	[[ "$tip_maj" == "$major" ]] || { echo ""; return 0; }

	echo "$tip_minor"
}

# One channel minor back. Within a major uses _prev_minor; at X.0 jumps to the
# previous major's CDN tip (5.0 → 4.22, not empty).
_channel_prev_minor() {
	local channel="${1:-stable}"
	local minor="$2"
	local prev maj

	prev="$(_prev_minor "$minor")"
	if [[ -n "$prev" ]]; then
		echo "$prev"
	return 0
	fi

	maj="${minor%%.*}"
	[[ "$maj" =~ ^[0-9]+$ ]] || { echo ""; return 0; }
	[[ "$maj" -gt 1 ]] || { echo ""; return 0; }

	_cdn_tip_minor "$channel" "$(( maj - 1 ))"
}

# GA tip of next major when it is strictly newer than cdn_tip (CDN lag after major GA).
# Echoes the newer tip, or empty if none / not GA / not greater.
# Trust: Cincinnati graph tip wins over a lagging CDN floating tip.
_peek_next_major_ga() {
	local channel="$1"
	local minor="$2"
	local cdn_tip="${3:-}"
	local next_maj newer

	next_maj="$(_next_major "$minor")"
	[[ -n "$next_maj" ]] || return 0

	newer="$(fetch_all_versions "$channel" "$next_maj" 2>/dev/null | tail -n1)"
	[[ -n "$newer" ]] && ! _is_prerelease "$newer" || return 0

	if [[ -z "$cdn_tip" ]] || is_version_greater "$newer" "$cdn_tip"; then
		echo "$newer"
	fi
}

# CDN floating minor + its Cincinnati tip for this channel.
# Usage: _channel_cdn_head "$channel" minor_var tip_var
_channel_cdn_head() {
	local channel="$1"
	local -n _cdn_minor_out="$2"
	local -n _cdn_tip_out="$3"

	_cdn_minor_out="$(fetch_latest_minor_version "$channel")"
	[[ -n "$_cdn_minor_out" ]] || return 1
	_cdn_tip_out="$(fetch_all_versions "$channel" "$_cdn_minor_out" | tail -n1)"
	[[ -n "$_cdn_tip_out" ]] || return 1
	return 0
}

# TTL for OCP Latest/Previous/Older run_once tips. Override with ABA_VERSION_CACHE_TTL.
_ocp_version_ttl() {
	parse_duration "${ABA_VERSION_CACHE_TTL:-${ABA_CACHE_TTL:-100m}}"
}

# return 0 if v contains prerelease suffix (has '-') else 1
_is_prerelease() {
	[[ "$1" == *-* ]]
}

# Extract major.minor from any version string, stripping pre-release suffix.
# e.g. "4.22.0-rc.1" → "4.22", "5.0.3" → "5.0", "4.20.20" → "4.20"
_ver_minor() {
	echo "${1%%-*}" | cut -d. -f1-2
}

############################################
# Fetch latest minor (GA-aware)
# Returns MAJOR.MINOR (e.g. 4.20)
# If mirror reports prerelease (e.g. 4.21.0-rc.1), returns previous minor (e.g. 4.20)
# Note: CDN is the floating download anchor only; channel tips come from Cincinnati.
############################################
_ocp_fetch_latest_minor_version() {
	local channel="${1:-stable}"
	local major
	major="$(ocp_major_of "${ocp_version:-}")"
	[ -n "$major" ] || major=4
	local latest_ver minor prev

	latest_ver="$(_cdn_tip_version "$channel" "$major")"
	[[ -n "$latest_ver" ]] || { echo ""; return 0; }

	minor="$(_ver_minor "$latest_ver")"

	# If the "latest" is prerelease, ignore that minor until GA exists
	if _is_prerelease "$latest_ver"; then
		prev="$(_channel_prev_minor "$channel" "$minor")"
		[[ -n "$prev" ]] && { echo "$prev"; return 0; }
	fi

	echo "$minor"
}

############################################
# Internal: Fetch + cache Cincinnati graph JSON for channel-minor
# Args:
#	$1 = channel base (e.g. stable)
#	$2 = minor (e.g. 4.20) [optional]
# Output:
#	Prints JSON (cached)
############################################
_fetch_graph_cached() {
	local channel="${1:-stable}"
	local minor="$2"
	local chann_minor url cache_file

	[[ -n "$minor" ]] || minor="$(fetch_latest_minor_version "$channel")"
	[[ -n "$minor" ]] || return 0

	chann_minor="${channel}-${minor}"
	# The channel name is shared (stable-4.21). The distribution keeps the
	# OpenShift graph from being reused as an OKD graph.
	cache_file="${ABA_CACHE_DIR}/graph_$(dist_of)_${chann_minor}_${ARCH}.json"
	url="$(dist_graph_api)?channel=${chann_minor}&arch=${ARCH}"

	_fetch_cached "$url" "$cache_file" "$(parse_duration "$ABA_CACHE_TTL")" _validate_json_file || return 0
	cat "$cache_file"
}

############################################
# Fetch all versions in channel-minor (semver-sorted: ec < rc < GA)
# Args:
#	$1 = channel base (e.g. stable)
#	$2 = minor (e.g. 4.20) [optional]
############################################
_ocp_fetch_all_versions() {
	local channel="${1:-stable}"
	local minor="$2"

	_fetch_graph_cached "$channel" "$minor" \
		| jq -r '.nodes[].version' \
		| grep "^${minor}\." \
		| _semver_sort
}

############################################
# True when this version has an upgrade edge from a different minor.
# Reads the candidate graph cache that fetch_all_versions just filled.
# A build with no such edge is listed but nothing can upgrade to it.
############################################
_version_has_cross_minor_edge() {
	local version="$1"
	local minor src cache_file

	minor="$(_ver_minor "$version")"
	[[ -n "$minor" ]] || return 1

	cache_file="${ABA_CACHE_DIR}/graph_$(dist_of)_candidate-${minor}_${ARCH}.json"
	[[ -s "$cache_file" ]] || return 1

	while IFS= read -r src; do
		[[ -z "$src" ]] && continue
		[[ "$(_ver_minor "$src")" != "$minor" ]] && return 0
	done < <(jq -r --arg ver "$version" '
		. as $g
		| ($g.nodes | to_entries | map(select(.value.version == $ver)) | .[0].key) as $dst
		| select($dst != null)
		| $g.edges[]?
		| select(.[1] == $dst)
		| $g.nodes[.[0]].version
	' "$cache_file" 2>/dev/null)

	return 1
}

############################################
# Candidate versions to offer, newest first, at most 3.
# Starts at the newest stable CDN minor (inclusive), then steps forward
# with _next_minor. The first empty minor jumps once via _next_major; the
# next empty minor stops. Keep a minor when its newest candidate build has
# an upgrade edge from another minor — including when that build already
# matches fast/stable (post-GA catch-up). Showing the same tip under
# candidate is intentional so Latest/Previous/Older are not left empty.
# This is not fetch_upgrade_targets: that walk starts from an installed
# version and stops when that version is absent from the next graph.
############################################
_candidate_offer_compute() {
	local anchor minor head jump
	local -a heads=()
	local crossed=0 steps=0
	local n i start

	anchor="$(fetch_latest_minor_version stable)"
	[[ -n "$anchor" ]] || return 0
	minor=""

	while [[ $steps -lt 6 ]]; do
		# Inclusive: first pass is the stable CDN minor; then step forward.
		if [[ -z "$minor" ]]; then
			minor="$anchor"
		else
			minor="$(_next_minor "$minor")"
			[[ -n "$minor" ]] || break
		fi
		steps=$(( steps + 1 ))

		head="$(fetch_all_versions candidate "$minor" 2>/dev/null | tail -n1)"
		if [[ -z "$head" ]]; then
			# First gap in this major: try the next major's .0 once.
			[[ $crossed -eq 1 ]] && break
			crossed=1
			jump="$(_next_major "$minor")"
			[[ -n "$jump" ]] || break
			minor="$jump"
			head="$(fetch_all_versions candidate "$minor" 2>/dev/null | tail -n1)"
			[[ -n "$head" ]] || break
		fi

		_is_version_string "$head" || continue
		_version_has_cross_minor_edge "$head" || continue

		heads+=("$head")
	done

	n=${#heads[@]}
	[[ $n -eq 0 ]] && return 0
	start=0
	[[ $n -gt 3 ]] && start=$(( n - 3 ))
	i=$(( n - 1 ))
	while [[ $i -ge $start ]]; do
		printf '%s\n' "${heads[$i]}"
		i=$(( i - 1 ))
	done
}

# Cached offer list. A file that is only a newline means the walk found nothing.
# flock so the parallel latest/previous/older tasks compute this once.
_candidate_offer() {
	local cache_file="${ABA_CACHE_DIR}/candidate_offer_${ARCH}.txt"
	local lock_file="${cache_file}.lock"
	local ttl tmp

	ttl="$(parse_duration "$ABA_CACHE_TTL")"
	mkdir -p "${ABA_CACHE_DIR}" 2>/dev/null || true

	(
		flock -w 120 9 || exit 1
		if _cache_fresh "$cache_file" "$ttl"; then
			grep -v '^$' "$cache_file" || true
			exit 0
		fi
		tmp="$(mktemp "${cache_file}.XXXXXX")" || exit 1
		_candidate_offer_compute > "$tmp" || true
		if [[ ! -s "$tmp" ]]; then
			printf '\n' > "$tmp"
		fi
		mv -f "$tmp" "$cache_file"
		grep -v '^$' "$cache_file" || true
	) 9>"$lock_file"
}

############################################
# Fetch latest version.
# Stable and fast come from the channel release file.
# Candidate uses _candidate_offer when that walk found a version, and
# otherwise the same release-file path.
# When CDN tip lags a GA next major (e.g. stable still 4.22 while
# stable-5.0 has 5.0.0), prefer that GA tip. Previous then becomes
# the CDN tip via fetch_previous_version.
############################################
_ocp_fetch_latest_version() {
	local channel="${1:-stable}"
	local minor v prev offer newer

	if [[ "$channel" = "candidate" ]]; then
		offer="$(_candidate_offer | sed -n '1p' || true)"
		if _is_version_string "$offer"; then
			echo "$offer"
	return 0
		fi
	fi

	if ! _channel_cdn_head "$channel" minor v; then
		# Head empty: try one minor back (cross-major aware).
		minor="$(fetch_latest_minor_version "$channel")"
		[[ -n "$minor" ]] || return 1
		prev="$(_channel_prev_minor "$channel" "$minor")"
		[[ -n "$prev" ]] || return 1
		v="$(fetch_all_versions "$channel" "$prev" | tail -n1)"
	fi

	# CDN floating tip can lag Cincinnati after a major GA.
	if [[ "$channel" = "stable" || "$channel" = "fast" ]]; then
		newer="$(_peek_next_major_ga "$channel" "$minor" "$v")"
		[[ -n "$newer" ]] && v="$newer"
	fi

	_is_version_string "$v" && echo "$v" && return 0
	return 1
}

############################################
# Fetch latest GA z-stream within a minor (best-effort fallback)
# Args:
#	$1 = channel base (e.g. stable)
#	$2 = minor (e.g. 4.20) [optional]
# If requested minor has no GA, fall back to previous minor.
############################################
_ocp_fetch_latest_z_version() {
	local channel="${1:-stable}"
	local minor="$2"
	local v prev

	[[ -n "$minor" ]] || minor="$(fetch_latest_minor_version "$channel")"
	[[ -n "$minor" ]] || return 1

	v="$(fetch_all_versions "$channel" "$minor" | tail -n1)"
	if [[ -z "$v" ]]; then
		prev="$(_channel_prev_minor "$channel" "$minor")"
		[[ -n "$prev" ]] || return 1
		v="$(fetch_all_versions "$channel" "$prev" | tail -n1)"
	fi

	_is_version_string "$v" && echo "$v" && return 0
	return 1
}

############################################
# Fetch latest version of previous minor
# Example: if latest minor is 4.20 -> return latest 4.19.z
# When Latest has peeked to a GA next major (CDN tip still on N),
# Previous is the CDN tip (former Latest), not N-1.
# At X.0 (CDN already on next major), Previous is previous-major CDN tip.
# On candidate: line 2 of _candidate_offer (the one before latest). Empty if none.
############################################
_ocp_fetch_previous_version() {
	local channel="${1:-stable}"
	local minor prev v offer newer cdn_tip

	if [[ "$channel" = "candidate" ]]; then
		offer="$(_candidate_offer | sed -n '2p' || true)"
		_is_version_string "$offer" && echo "$offer" && return 0
		return 1
	fi

	_channel_cdn_head "$channel" minor cdn_tip || return 1

	# When Latest peeked past CDN, Previous is the CDN tip (former Latest).
	newer="$(_peek_next_major_ga "$channel" "$minor" "$cdn_tip")"
	if [[ -n "$newer" ]]; then
		_is_version_string "$cdn_tip" && echo "$cdn_tip" && return 0
		return 1
	fi

	prev="$(_channel_prev_minor "$channel" "$minor")"
	[[ -n "$prev" ]] || return 1

	v="$(fetch_all_versions "$channel" "$prev" | tail -n1)"
	_is_version_string "$v" && echo "$v" && return 0
	return 1
}

############################################
# Fetch latest version of N-2 minor (older)
# Example: if latest minor is 4.21 -> return latest 4.19.z
# When Latest peeked past CDN, Older is one minor behind the CDN tip.
# Crosses majors at X.0 via _channel_prev_minor.
# On candidate: line 3 of _candidate_offer. Empty if the walk found fewer than 3.
############################################
_ocp_fetch_older_version() {
	local channel="${1:-stable}"
	local minor prev older v offer newer cdn_tip

	if [[ "$channel" = "candidate" ]]; then
		offer="$(_candidate_offer | sed -n '3p' || true)"
		_is_version_string "$offer" && echo "$offer" && return 0
		return 1
	fi

	_channel_cdn_head "$channel" minor cdn_tip || return 1

	newer="$(_peek_next_major_ga "$channel" "$minor" "$cdn_tip")"
	if [[ -n "$newer" ]]; then
		# Latest advanced; Older is one behind the CDN tip (former Previous).
		older="$(_channel_prev_minor "$channel" "$minor")"
	else
		prev="$(_channel_prev_minor "$channel" "$minor")"
		[[ -n "$prev" ]] || return 1
		older="$(_channel_prev_minor "$channel" "$prev")"
	fi
	[[ -n "$older" ]] || return 1

	v="$(fetch_all_versions "$channel" "$older" | tail -n1)"
	_is_version_string "$v" && echo "$v" && return 0
	return 1
}


############################################
# Verify that an upgrade path exists from current → target in the Cincinnati graph.
# Phase 1: checks that the current version appears as a node in the target channel.
# Phase 2: BFS to verify a path (direct or multi-hop) exists from current to target.
# Works for both same-minor (z-stream) and cross-minor upgrades.
# Args:
#	$1 = current version (e.g. 4.21.4)
#	$2 = target version (e.g. 4.22.1 or 4.21.20)
#	$3 = channel base (e.g. fast, stable, candidate) [optional, default: from aba.conf]
#	$4 = --shell: machine-parseable output for TUI consumption [optional]
# Output (on failure):
#	Default: "current_ver|target_channel|lowest_entry" on stderr
#	--shell:  "REACHABLE=0|1 HOPS=N NEAREST=x.y.z CHANNEL=ch" on stdout
# Returns: 0 if path exists, 1 if source not in graph, 2 if no path to target
############################################
verify_upgrade_path_exists() {
	# The ImageSet file already states the versions. Do not fetch the graph.
	aba_isc_is_user_managed "$(_aba_isc_file)" && return 0
	local current_ver="${1:-}"
	local target_ver="${2:-}"
	local channel="${3:-${ocp_channel:-stable}}"
	local shell_mode=""
	[[ "${4:-}" == "--shell" ]] && shell_mode=1

	[[ -z "$current_ver" || -z "$target_ver" ]] && return 1

	# Extract target minor (e.g. 4.22 from 4.22.1 or 4.22.0-rc.1)
	local tgt_minor="${target_ver%.*}"                  # 4.22.1 → 4.22
	[[ "$target_ver" == *-* ]] && tgt_minor="${target_ver%%-*}" && tgt_minor="${tgt_minor%.*}"  # 4.22.0-rc.1 → 4.22

	local tgt_channel="${channel}-${tgt_minor}"

	local graph_json
	graph_json=$(_fetch_graph_cached "${tgt_channel%%-*}" "$tgt_minor" 2>/dev/null) || return 0

	# If graph is empty/unreachable, don't block — let later checks handle it
	[[ -z "$graph_json" ]] && return 0

	local graph_versions
	graph_versions=$(echo "$graph_json" | jq -r '.nodes[].version' 2>/dev/null) || return 0
	[[ -z "$graph_versions" ]] && return 0

	# Phase 1: check source version is a node in the graph
	if ! echo "$graph_versions" | grep -qxF "$current_ver"; then
		local lowest
		lowest=$(echo "$graph_versions" | _semver_sort | head -1)
		if [[ "$shell_mode" ]]; then
			echo "REACHABLE=0 HOPS=0 NEAREST= CHANNEL=${tgt_channel} REASON=source_not_in_graph LOWEST=${lowest:-unknown}"
		else
			echo "${current_ver}|${tgt_channel}|${lowest:-unknown}" >&2
		fi
		return 1
	fi

	# Phase 2: BFS — verify a path exists from current_ver to target_ver
	# Checks both regular edges and conditionalEdges (which have known risks).
	local bfs_result
	bfs_result=$(echo "$graph_json" | python3 -c '
import sys, json
data = json.load(sys.stdin)
nodes = {i: n["version"] for i, n in enumerate(data.get("nodes", []))}
rev = {v: k for k, v in nodes.items()}

# Build adjacency from regular edges
adj = {}
for e in data.get("edges", []):
    adj.setdefault(e[0], []).append(e[1])

# Build adjacency from conditionalEdges (version-based, not index-based)
cond_adj = {}
cond_risks = {}
for ce in data.get("conditionalEdges", []):
    risks = [r.get("name", "") for r in ce.get("risks", [])]
    for e in ce.get("edges", []):
        s_ver, d_ver = e.get("from", ""), e.get("to", "")
        s_idx, d_idx = rev.get(s_ver), rev.get(d_ver)
        if s_idx is not None and d_idx is not None:
            cond_adj.setdefault(s_idx, []).append(d_idx)
            cond_risks[(s_idx, d_idx)] = risks

src, tgt = rev.get(sys.argv[1]), rev.get(sys.argv[2])
if src is None or tgt is None:
    print("REACHABLE=0 HOPS=0")
    sys.exit(0)

# BFS on regular edges first
visited = {src: 0}
queue = [src]
while queue:
    n = queue.pop(0)
    if visited[n] >= 10:
        continue
    for nb in adj.get(n, []):
        if nb not in visited:
            visited[nb] = visited[n] + 1
            queue.append(nb)
            if nb == tgt:
                print("REACHABLE=1 HOPS=%d CONDITIONAL=0" % visited[nb])
                sys.exit(0)

# BFS including conditional edges
visited2 = {src: 0}
queue2 = [src]
used_cond = False
while queue2:
    n = queue2.pop(0)
    if visited2[n] >= 10:
        continue
    for nb in adj.get(n, []) + cond_adj.get(n, []):
        if nb not in visited2:
            visited2[nb] = visited2[n] + 1
            if (n, nb) in cond_risks:
                used_cond = True
            queue2.append(nb)
            if nb == tgt:
                # Collect risk names for the direct edge
                edge_risks = cond_risks.get((n, nb), [])
                print("REACHABLE=1 HOPS=%d CONDITIONAL=1 RISKS=%s" % (
                    visited2[nb], ",".join(edge_risks) if edge_risks else "unknown"))
                sys.exit(0)

# Not reachable even with conditional edges
reachable = sorted([nodes[k] for k in visited2 if k != src])
print("REACHABLE=0 HOPS=0 TARGETS=%s" % ",".join(reachable))
' "$current_ver" "$target_ver" 2>/dev/null) || return 0

	local reachable hops conditional risks
	reachable=$(echo "$bfs_result" | grep -oP 'REACHABLE=\K[01]')
	hops=$(echo "$bfs_result" | grep -oP 'HOPS=\K[0-9]+')
	conditional=$(echo "$bfs_result" | grep -oP 'CONDITIONAL=\K[01]')
	risks=$(echo "$bfs_result" | grep -oP 'RISKS=\K\S+')

	if [[ "$reachable" == "1" ]]; then
		if [[ "$shell_mode" ]]; then
			echo "REACHABLE=1 HOPS=${hops:-1} CHANNEL=${tgt_channel} CONDITIONAL=${conditional:-0} RISKS=${risks:-}"
		fi
		if [[ "${conditional:-0}" == "1" ]]; then
			aba_warn "Upgrade path from $current_ver to $target_ver is available but has known risks:"
			local _r
			for _r in $(echo "${risks:-}" | tr ',' '\n'); do
				[[ -n "$_r" ]] && aba_warn "  - $_r"
			done
			aba_warn "Proceeding anyway. Review risks before upgrading the cluster."
		elif [[ "${hops:-1}" -ge 3 ]]; then
			aba_warn "Upgrade path from $current_ver to $target_ver requires ${hops} intermediate versions."
		fi
		return 0
	fi

	# No path — extract reachable targets for diagnostic
	local targets nearest
	targets=$(echo "$bfs_result" | grep -oP 'TARGETS=\K\S+')
	nearest=$(echo "$targets" | tr ',' '\n' | _semver_sort | tail -1)

	if [[ "$shell_mode" ]]; then
		echo "REACHABLE=0 HOPS=0 NEAREST=${nearest:-} CHANNEL=${tgt_channel} REASON=no_path"
	else
		echo "${current_ver}|${tgt_channel}|${nearest:-unknown}" >&2
	fi
	return 2
}

# Abort unless $1 can reach $2 on channel $3. The same version is not an
# upgrade. verify_upgrade_path_exists returns 0 when the graph cannot be
# read, and this does too, so a failed fetch still allows the write.
# Usage: upgrade_path_or_abort <current> <target> <channel>
upgrade_path_or_abort() {
	local current_ver="${1:-}" target_ver="${2:-}" channel="${3:-}"
	local _path_rc=0 _path_diag _tgt_ch _lowest _nearest _hint

	[ -z "$channel" ] && channel="${ocp_channel:-stable}"
	[ -z "$target_ver" ] && return 0
	[ "$target_ver" = "$current_ver" ] && return 0
	[ -z "$current_ver" ] && return 0

	_path_diag=$(verify_upgrade_path_exists "$current_ver" "$target_ver" "$channel" 2>&1) || _path_rc=$?
	if [[ $_path_rc -eq 0 ]]; then
		return 0
	elif [[ $_path_rc -eq 1 ]]; then
		_tgt_ch="${_path_diag#*|}" && _tgt_ch="${_tgt_ch%%|*}"
		_lowest="${_path_diag##*|}"
		_hint="Your version may not be in this channel yet. Try a different channel or target."
		if [[ -n "${_lowest:-}" ]] && is_version_greater "$_lowest" "$current_ver"; then
			_hint="Upgrade to at least ${_lowest} first."
		fi
		aba_abort --tag upgrade-path \
			"Cannot upgrade from $current_ver to $target_ver." \
			"Version $current_ver is not in channel ${_tgt_ch} (lowest entry: ${_lowest:-unknown})." \
			"$_hint" \
			"" \
			"To cancel upgrade mode: aba --upgrade-to ''" \
			"Verify upgrade paths at: https://access.redhat.com/labs/ocpupgradegraph/update_path/"
	elif [[ $_path_rc -eq 2 ]]; then
		_tgt_ch="${_path_diag#*|}" && _tgt_ch="${_tgt_ch%%|*}"
		_nearest="${_path_diag##*|}"
		aba_abort --tag upgrade-path \
			"No upgrade path from $current_ver to $target_ver in channel ${_tgt_ch}." \
			"${_nearest:+Nearest reachable target from $current_ver: ${_nearest}}" \
			"Update your upgrade target and try again." \
			"" \
			"To cancel upgrade mode: aba --upgrade-to ''" \
			"Verify upgrade paths at: https://access.redhat.com/labs/ocpupgradegraph/update_path/"
	fi
	return 0
}

############################################
# Find valid upgrade targets reachable from a given version.
# Queries the Cincinnati graph for the next minor (and optionally next-major.0)
# to find which versions the user can actually upgrade to.
# Args:
#	$1 = current version (e.g. 4.19.38)
#	$2 = channel base (e.g. fast, stable, candidate)
#	$3 = max forward minors to probe (default: 3)
# Output:
#	One line per reachable target, tab-separated:
#	  LABEL<tab>VERSION
#	Labels: "zstream" (latest z in current minor), "next" (latest in next reachable minor),
#	        "next+N" (Nth reachable minor beyond next)
#	Versions are semver-sorted (highest last within each minor).
#	Omits the current version itself and versions below it.
############################################
fetch_upgrade_targets() {
	local current_ver="${1:-}"
	local channel="${2:-${ocp_channel:-stable}}"
	local max_probe="${3:-3}"

	[[ -z "$current_ver" ]] && return 0

	local cur_minor
	cur_minor="$(_ver_minor "$current_ver")"
	[[ -n "$cur_minor" ]] || return 0

	# If only a minor was given (e.g. "4.22"), resolve to the latest z-stream
	if [[ "$current_ver" == "$cur_minor" ]]; then
		current_ver="$(fetch_all_versions "$channel" "$cur_minor" 2>/dev/null | tail -n1)"
		[[ -n "$current_ver" ]] || return 0
	fi

	# 1) Latest z-stream in current minor (if newer than current)
	local latest_z
	latest_z="$(fetch_all_versions "$channel" "$cur_minor" 2>/dev/null | tail -n1)"
	if [[ -n "$latest_z" ]] && is_version_greater "$latest_z" "$current_ver"; then
		if verify_upgrade_path_exists "$current_ver" "$latest_z" "$channel" >/dev/null 2>&1; then
			printf "zstream\t%s\n" "$latest_z"
		fi
	fi

	# 2) Probe forward minors: is current_ver a node in channel-(cur_minor+N)?
	local x="${cur_minor%%.*}" y="${cur_minor#*.}"
	local probed=0 next_label=0

	while [[ $probed -lt $max_probe ]]; do
		local probe_minor
		probe_minor="$(_next_minor "${x}.${y}")"
		[[ -n "$probe_minor" ]] || break
		y="${probe_minor#*.}"

		local graph_versions
		graph_versions=$(_fetch_graph_cached "$channel" "$probe_minor" 2>/dev/null |
			jq -r '.nodes[].version' 2>/dev/null) || true

		if [[ -z "$graph_versions" ]]; then
			# No graph for this minor — try next major.0 (e.g. 4.22 → 5.0) once
			if [[ $probed -eq 0 || $y -gt 99 ]]; then
				local next_major
				next_major="$(_next_major "${x}.${y}")"
				graph_versions=$(_fetch_graph_cached "$channel" "$next_major" 2>/dev/null |
					jq -r '.nodes[].version' 2>/dev/null) || true
				[[ -z "$graph_versions" ]] && break
				probe_minor="$next_major"
				# Prevent re-probing major boundary
				x=$(( x + 1 )); y=0
			else
				break
			fi
		fi

		# Is our current version a valid entry point in this minor's graph?
		if echo "$graph_versions" | grep -qxF "$current_ver"; then
			# Find the latest version in this minor that is BFS-reachable
			local target _candidate
			for _candidate in $(echo "$graph_versions" | grep "^${probe_minor}\." | _semver_sort -r); do
				if verify_upgrade_path_exists "$current_ver" "$_candidate" "$channel" >/dev/null 2>&1; then
					target="$_candidate"
					break
				fi
			done
			if [[ -n "${target:-}" ]]; then
				if [[ $next_label -eq 0 ]]; then
					printf "next\t%s\n" "$target"
				else
					printf "next+%d\t%s\n" "$next_label" "$target"
				fi
				next_label=$(( next_label + 1 ))
			fi
		else
			# Current version not in this minor's graph — can't reach it
			break
		fi

		probed=$(( probed + 1 ))
	done

	return 0
}

############################################
# Fetch upgrade targets for ALL relevant channels (user's + fast + candidate).
# Outputs tab-separated: CHANNEL\tLABEL\tVERSION
# Used by TUI "Prepare Upgrade" to build the version picker without
# calling fetch_upgrade_targets multiple times.
# Args:
#	$1 = current version (e.g. 4.20.30)
#	$2 = user's channel (e.g. candidate) [optional, default: stable]
############################################
fetch_all_upgrade_targets() {
	local ver="${1:-}" channel="${2:-${ocp_channel:-stable}}"
	[[ -n "$ver" ]] || return 0

	local ch _seen_ch=" " _tmpdir _pids=() _chans=()
	_tmpdir=$(mktemp -d) || return 1

	# Fetch each channel in parallel (max 3 concurrent processes)
	for ch in "$channel" fast candidate stable; do
		[[ "$_seen_ch" == *" $ch "* ]] && continue
		_seen_ch+="$ch "
		( fetch_upgrade_targets "$ver" "$ch" 2>/dev/null | while IFS=$'\t' read -r _label _tgt_ver; do
			[[ -n "$_tgt_ver" ]] && printf '%s\t%s\t%s\n' "$ch" "$_label" "$_tgt_ver"
		done > "$_tmpdir/$ch" ) &
		_pids+=($!)
		_chans+=("$ch")
	done

	wait "${_pids[@]}" 2>/dev/null || true

	for ch in "${_chans[@]}"; do
		cat "$_tmpdir/$ch" 2>/dev/null || true
	done
	rm -rf "$_tmpdir"
}

############################################
# Start (or skip) the background upgrade-targets fetch via run_once.
# Single source of truth for task ID, command, and TTL.
# Called by aba_prefetch_catalogs() at startup and TUI fallback.
# Args:
#	$1 = current version [optional, default: $ocp_version]
#	$2 = user's channel [optional, default: $ocp_channel or stable]
############################################
aba_upgrade_targets_start() {
	local ver="${1:-${ocp_version:-}}" channel="${2:-${ocp_channel:-stable}}"
	[[ -n "$ver" ]] || return 0
	run_once -i "aba:upgrade-targets:${ver}" -t "$(parse_duration "$ABA_CACHE_TTL")" -- \
		bash -lc "source '$ABA_ROOT/scripts/include_all.sh'; fetch_all_upgrade_targets '$ver' '$channel'"
}

############################################
# Resolve the update channel the cluster should be set to, based on what
# is actually mirrored — NOT just what aba.conf says.
#
# WHY THIS EXISTS (Bug found 2026-09-30):
#   cluster-upgrade.sh and day2-config-osus.sh both need to set the cluster's
#   update channel (via 'oc adm upgrade channel').  They were deriving the
#   channel independently — cluster-upgrade.sh read the ISC (correct),
#   day2-config-osus.sh read aba.conf (wrong when upgrading across channels,
#   e.g. stable install → fast upgrade).  When day2-config-osus.sh was called
#   from inside the upgrade flow, it would UNDO the channel change that
#   cluster-upgrade.sh had just made, causing OSUS to serve the wrong graph.
#
# PRIORITY:
#   1. ISC (imageset-config.yaml) — what was actually mirrored.  But only
#      trusted if the ISC's maxVersion release image exists in the mirror
#      (guards against the ISC being updated for an upgrade whose images
#      haven't been loaded yet).
#   2. aba.conf ocp_channel — the install-time default (fallback).
#
# NOTE: This function is ONLY for "what channel should the live cluster be
#   set to?"  Other uses of ocp_channel (Cincinnati queries, ISC generation,
#   version lookups, display) should continue reading aba.conf directly.
#
# Args:
#	$1 = reference version (optional, defaults to $ocp_version) — the version
#	     whose channel we're resolving (upgrade target during upgrade,
#	     current cluster version otherwise)
# Returns: channel name on stdout (e.g. "fast-4.22")
# Requires: reg_host, reg_port, reg_path, ocp_channel (from normalize-*-conf)
# Safe:    falls back to aba.conf if ISC missing, mirror unreachable, or no version
############################################
resolve_cluster_channel() {
	local ver="${1:-${ocp_version:-}}"
	if [ -z "$ver" ]; then
		aba_debug "resolve_cluster_channel: no version provided and ocp_version not set — using aba.conf channel"
		echo "${ocp_channel:-stable}"
		return
	fi
	local major
	major=$(echo "$ver" | cut -d. -f1-2)

	local isc_file="../${image_source:-mirror}/data/imageset-config.yaml"
	local prefix=""

	if [ -f "$isc_file" ]; then
		# Read the last platform channel entry (upgrade channels are appended).
		# Use yaml2json + jq to reliably extract from the platform section only.
		local isc_ch isc_max _isc_json
		_isc_json=$(yaml2json < "$isc_file")
		isc_ch=$(echo "$_isc_json" | jq -r '[.mirror.platform.channels[].name] | last')
		isc_max=$(echo "$_isc_json" | jq -r '.mirror.platform.channels[-1].maxVersion')

		if [ -n "$isc_ch" ] && [ -n "$isc_max" ]; then
			# Only trust the ISC channel if its maxVersion image is in the mirror.
			# This prevents setting the cluster to a channel whose images haven't
			# been loaded yet (e.g. ISC updated for upgrade, but 'aba load' not run).
			# Check .available first to avoid a 90s timeout when the mirror isn't installed.
			local _mirror_dir="${isc_file%/data/imageset-config.yaml}"
			local _repo="$reg_host:$reg_port$reg_path/openshift/release-images"
			local _arch
			_arch=$(uname -m)
			if [ ! -f "$_mirror_dir/.available" ]; then
				aba_debug "resolve_cluster_channel: mirror not installed ($_mirror_dir/.available missing) — using aba.conf"
			elif timeout 90 skopeo inspect --retry-times 2 $opt_skopeo_retry_delay "docker://${_repo}:${isc_max}-${_arch}" >/dev/null 2>&1; then
				prefix="${isc_ch%-*}"
				aba_debug "resolve_cluster_channel: ISC channel=$isc_ch (maxVersion $isc_max verified in mirror)"
			else
				aba_debug "resolve_cluster_channel: ISC channel=$isc_ch but maxVersion $isc_max not in mirror (or unreachable) — falling back to aba.conf"
			fi
		fi
	fi

	[ -z "$prefix" ] && prefix="${ocp_channel:-stable}"
	echo "${prefix}-${major}"
}

############################################
# Verify a release version exists in the Cincinnati graph.
# Used as a pre-flight before oc-mirror to avoid wasted time on non-existent versions.
# Args:
#	$1 = version (e.g. 4.22.2 or 4.22.0-rc.1)
#	$2 = channel base (e.g. fast, stable, candidate) [optional, default: from aba.conf]
# Returns: 0 if version found, 1 if not
############################################
_ocp_verify_release() {
	local ver="${1:-}"
	local channel="${2:-${ocp_channel:-stable}}"

	[[ -z "$ver" ]] && return 1

	# Extract minor (e.g. 4.22 from 4.22.2 or 4.22.0-rc.1)
	local minor="${ver%.*}"                                 # 4.22.2 → 4.22
	[[ "$ver" == *-* ]] && minor="${ver%%-*}" && minor="${minor%.*}"  # 4.22.0-rc.1 → 4.22

	# Check the channel the caller asked for. An rc on stable must fail here,
	# or the TUI will save it and oc-mirror will find no release.

	local all_versions
	all_versions=$(_fetch_graph_cached "$channel" "$minor" 2>/dev/null | jq -r '.nodes[].version' 2>/dev/null) || return 1

	if echo "$all_versions" | grep -qxF "$ver"; then
		return 0
	fi

	return 1
}

############################################
# Compute the shortest upgrade path between two versions using BFS on the
# Cincinnati graph.  Prints the path as "v1 → v2 → v3" (arrow-separated).
# Returns 1 (and prints nothing) if no path exists or the graph is unavailable.
# Args:
#	$1 = source version (e.g. 4.20.0)
#	$2 = target version (e.g. 4.22.8)
#	$3 = channel (e.g. candidate-4.22)  [uses target minor's graph]
############################################
compute_upgrade_path() {
	local src="$1" dst="$2" channel="${3:-}"
	[[ -z "$src" || -z "$dst" || "$src" == "$dst" ]] && return 1

	local ch_base="${channel%%-*}"
	[[ -z "$ch_base" ]] && ch_base="${ocp_channel:-stable}"
	local tgt_minor="${dst%.*}"
	[[ "$dst" == *-* ]] && tgt_minor="${dst%%-*}" && tgt_minor="${tgt_minor%.*}"

	local graph_json
	graph_json=$(_fetch_graph_cached "$ch_base" "$tgt_minor" 2>/dev/null) || return 1
	[[ -z "$graph_json" ]] && return 1

	local result
	result=$(echo "$graph_json" | jq -r --arg src "$src" --arg dst "$dst" '
		.nodes as $nodes |
		($nodes | to_entries | map({(.value.version): .key}) | add) as $idx |
		($idx[$src] // -1) as $si |
		($idx[$dst] // -1) as $di |
		if $si == -1 or $di == -1 then empty
		else
			[.edges[] | {from: .[0], to: .[1]}] as $edges |
			(reduce $edges[] as $e ({}; .[$e.from | tostring] += [$e.to])) as $adj |
			{queue: [$si], visited: {($si|tostring): true}, parent: {}, found: false} |
			until(.found or (.queue | length) == 0;
				.queue[0] as $cur |
				.queue[1:] as $rest |
				if $cur == $di then .found = true | .queue = $rest
				else
					($adj[$cur|tostring] // []) as $nbrs |
					reduce $nbrs[] as $n (. | .queue = $rest;
						if .visited[$n|tostring] then .
						else .visited[$n|tostring] = true | .parent[$n|tostring] = $cur | .queue += [$n]
							| (if $n == $di then .found = true else . end)
						end
					)
				end
			) |
			if .found then
				.parent as $par |
				[$di] | until(.[0] == $si; [$par[.[0]|tostring]] + .) |
				map($nodes[.].version) | join(" \u2192 ")
			else empty
			end
		end
	' 2>/dev/null) || return 1

	[[ -z "$result" ]] && return 1
	echo "$result"
}

# Escape characters that are special in sed replacement strings.
# Must be called before interpolating user values into sed 's|...|...|' commands.
_sed_escape_replacement() {
	# Order matters: escape \ first (otherwise later escapes get double-escaped).
	# & → \&  (& means "entire matched text" in sed replacement)
	# | → \|  (| is our sed delimiter in replace-value-conf)
	printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/[&|]/\\&/g'
}

# True for keys whose values must not be written to a log line.
# The file still receives the real value.
_rvc_secret_key() {
	case "$1" in
		reg_pw|GOVC_PASSWORD|bmc_password_*) return 0 ;;
		*) return 1 ;;
	esac
}

# Replace a value in a conf file, taking care of white-space and optional commented ("#") values
replace-value-conf() {
	# -n <string> : name of value to change
	# -v <string> : new value. If missing, remove the value
	# -f <files>
	# -q          : quiet (debug-level messages only)
	# --lower     : convert value to lowercase before writing
	# --upper     : convert value to uppercase before writing
	#
	# Handles single-quoted old values (e.g. reg_pw='p4ssw0rd').
	# Auto-quotes new values that contain spaces or '#'.
	# If the caller already pre-quotes (e.g. -v "'password'"), no double-quoting occurs.

	# Saved before the loop consumes the arguments. A password value is
	# replaced below, after the key name is known. vSphere passwords can
	# contain spaces, so this is a literal replace, not a single token.
	local _rvc_dbg_args="$*"

	local quiet=
	local _rvc_case=

	while [ $# -gt 0 ]; do
		case "$1" in
			-n)
				# If arg missing?
				[[ -z "$2" || "$2" =~ ^- ]] && aba_abort "Missing arg after [$1]"
				local name="$2"
				shift 2
				;;
			-v)
				shift
				local value="$1"
				shift
				;;
			-f)
				shift
				local files="$@"
				break
				;;
			-q)
				local quiet=1
				shift
				;;
			--lower)
				_rvc_case=lower
				shift
				;;
			--upper)
				_rvc_case=upper
				shift
				;;
			*)
				local files="$files $1"
				shift
				;;
		esac
	done

	# Hide the password in the call line now that the key name is known.
	if _rvc_secret_key "${name:-}" && [ -n "${value:-}" ]; then
		_rvc_dbg_args="${_rvc_dbg_args//"$value"/***}"
	fi
	aba_debug "Calling: replace-value-conf() $_rvc_dbg_args"

	# Apply case transformation if requested
	if [ -n "$_rvc_case" ] && [ -n "${value:-}" ]; then
		local _orig_value="$value"
		case "$_rvc_case" in
			lower) value="${value,,}" ;;
			upper) value="${value^^}" ;;
		esac
		if [ "$value" != "$_orig_value" ]; then
			local _case_show="$value"
			_rvc_secret_key "${name:-}" && _case_show="***"
			aba_info "Converted $name to ${_rvc_case}case: $_case_show" >&2
		fi
	fi

	# Auto-quote values that contain shell metacharacters so they survive sourcing.
	# Safe unquoted: alphanumeric, dot, slash, colon, @, comma, equals, plus, hyphen, percent, underscore.
	# Everything else gets single-quoted. Only single-quote (') cannot be stored.
	#
	# NOTE ON PASSWORDS: replace-value-conf can store ANY character except '.
	# However, Quay's mirror-registry installer has ADDITIONAL restrictions:
	#   backtick (`), double-quote ("), single-quote ('), dollar ($)
	# all break the Quay install (upstream bug — Ansible doesn't escape them).
	# Those are enforced separately in verify-mirror-conf(), NOT here.
	# Docker registry has no such limitation.
	#
	# Skip if the caller already pre-quoted (value starts and ends with single quote).
	local _write_value="$value"
	if [ -n "$value" ]; then
		if [[ "$value" == \'*\' ]]; then
			# Already single-quoted by caller (e.g. -v "'password'")
			_write_value="$value"
		elif [[ "$value" == *"'"* ]]; then
			# Single quote in an unquoted value cannot be safely auto-quoted
			aba_abort "Value for [$name] contains a single quote which cannot be stored safely. Use the pre-quoted form: -v \"'value'\""
		elif [[ "$value" =~ [^a-zA-Z0-9_./:@,=+%~-] ]]; then
			_write_value="'$value'"
		fi
	fi

	# Step through the files by priority...
	local _first_file=
	local _log_val="${_write_value:-}"
	_rvc_secret_key "${name:-}" && _log_val="***"
	for f in $files
	do
		[ ! -s "$f" ] && continue # Try next file
		[ ! "$_first_file" ] && _first_file="$f"

		aba_debug "Replacing config value [$name] with [$_log_val] in file: $f" >&2

		# Idempotency: if the file already has the desired state, skip the write.
		# Uses grep -F (fixed string) first so regex chars in values (e.g. passwords) don't cause false matches.
		if [ "$value" ]; then
			if grep -q -F "${name}=${_write_value}" "$f" && \
			   grep -q "^${name}=${_write_value}[[:space:]]*\(#.*\)\?$" "$f"; then
				aba_debug "Value ${name}=${_log_val} already exists in file $f"
				return 0
			fi
		else
			# Empty value means "clear" — check if already empty
			if grep -q -E "^${name}=$" "$f" || grep -q -E "^${name}=[[:space:]]*#" "$f"; then
				aba_debug "Value ${name} is already empty in file $f"
				return 0
			fi
		fi

		# Key must exist in file (active or commented out) for sed to work
		if ! grep -q -E "^[#[:space:]]*${name}=" "$f"; then
			aba_debug "Key [$name] not found in file $f — skipping" >&2
			continue
		fi

		# Escape sed-special chars (&, \, |) in the replacement value
		local _sed_safe
		_sed_safe=$(_sed_escape_replacement "$_write_value")

		# Match old value: single-quoted ('...'), double-quoted ("..."), or unquoted.
		# Trailing whitespace + comment is captured in \1 and preserved.
		# Uses | as sed delimiter (| is forbidden in config values).
		if grep -q -E "^[#[:space:]]*${name}='" "$f"; then
			sed -i --follow-symlinks "s|^[# \t]*${name}='[^']*'\(.*\)|${name}=${_sed_safe}\1|g" "$f"
		elif grep -q -E "^[#[:space:]]*${name}=\"" "$f"; then
			sed -i --follow-symlinks "s|^[# \t]*${name}=\"[^\"]*\"\(.*\)|${name}=${_sed_safe}\1|g" "$f"
		else
			sed -i --follow-symlinks "s|^[# \t]*${name}=[^ \t]*\(.*\)|${name}=${_sed_safe}\1|g" "$f"
		fi

		if [ ! "$quiet" ]; then
			[ "$value" ] && aba_success "Added value ${name}=${_log_val} to file $f" >&2 || aba_success "Clearing ${name} in file $f" >&2
		else
			[ "$value" ] && aba_debug "Added value ${name}=${_log_val} to file $f"     || aba_debug "Clearing ${name} in file $f"
		fi

		return 0
	done

	# Key not found in any file — append to the first valid file
	if [ "$_first_file" ] && [ "$value" ]; then
		echo "${name}=${_write_value}" >> "$_first_file"
		if [ ! "$quiet" ]; then
			aba_success "Added value ${name}=${_log_val} to file $_first_file" >&2
		else
			aba_debug "Added value ${name}=${_log_val} to file $_first_file"
		fi
		return 0
	fi

	# Clearing a key that doesn't exist is a no-op (already empty)
	if [ ! "$value" ]; then
		aba_debug "Key [$name] not found — nothing to clear"
		return 0
	fi

	return 1 # Files do not exist or no value to write
}

output_table() {
	num_cols=$1
	string="$2"

	# Convert string into an array
	mapfile -t lines <<< "$string"

	# Get total lines and calculate rows
	num_lines=${#lines[@]}
	num_rows=$(( (num_lines + num_cols - 1) / num_cols ))

	# Use awk to format into 3 aligned columns
	local o=$(awk -v rows="$num_rows" -v cols="$num_cols" -v lines="${lines[*]}" '
	BEGIN {
		split(lines, arr, " ");
		for (i = 1; i <= rows; i++) {
			for (j = i; j <= length(arr); j += rows) {
				printf "%s ", arr[j];
			}
			print "";
		}
	}' <<< "$string" | column -t --output-separator " | ")

	width=$(echo "$o" | longest_line)
	printf '=%.0s' $(seq 1 "$width")
	echo
	echo "$o"
	printf '=%.0s' $(seq 1 "$width")
	echo
}

# Turn all key=val args into $vars
process_args() {
	[ ! "$*" ] && return 0

	echo "$*" | grep -Eq '^([a-zA-Z_]\w*=?[^ ]*)( [a-zA-Z_]\w*=?[^ ]*)*$' || aba_abort "invalid params [$*], not key=value pairs"
	# eval all key value args
	#[ "$*" ] && . <(echo $* | tr " " "\n")  # Get $name, $type etc from here
	#echo $* | tr " " "\n"  # Get $name, $type etc from here
	echo $* | tr " " "\n" | sed 's/^/export /'
	shift $#
}

# Track anonymous install events.
# Per hit only. This does not track the source IP address.
aba-track() {
	# One counter: 'installed'. One curl at a time, for at most 30 minutes.
	[ "$ABA_TESTING" ] && return 0

	mkdir -p ~/.aba
	(
		exec {_track_fd}>>~/.aba/track-install.lock || exit 0
		flock -n "$_track_fd" || exit 0
		curl \
			--fail \
			--silent \
			--retry 999 \
			--retry-delay 30 \
			--retry-max-time 1800 \
			--connect-timeout 10 \
			--max-time 20 \
			https://abacus.jasoncameron.dev/hit/bylo.de-aba/installed \
			>/dev/null 2>&1
	) & disown
}

#aba-track() {
#	# Note this tracker has only one counter: 'installed'
#	[ ! "$ABA_TESTING" ] && ( curl --retry 20 --fail -s https://abacus.jasoncameron.dev/hit/bylo.de-aba/installed >/dev/null 2>&1 & disown ) & disown
#}

# ===========================================================
# Deduce reasonable defaults for OpenShift cluster net config
# ===========================================================

# Pick the "install interface" for ABA's best-guess network defaults.
#
# WHY: Dual-homed bastions often have the default route on a mgmt NIC
# (e.g. 192.168.2.33) while Quay/cluster traffic must use the lab NIC
# (e.g. 10.0.0.10). Using the mgmt IP in dnsmasq (add-mirror) makes guest
# pulls fail with "no route to host". Prefer the iface that reaches the
# configured cluster gateway / machine_network instead.
#
# Callers: get_next_hop, get_machine_network, get_dns_servers,
#   scripts/infra-dns.sh add-mirror, tools/setup-dns.sh, tools/setup-ntp.sh
#
# Order: ABA_INSTALL_IFACE → route to next_hop → IP in machine_network →
#   default-route iface → first real UP iface.
# Reuses ip_in_cidr / apply_cidr_split; next_hop via kernel `ip route get`.
_pick_install_iface() {
	local ifc= _conf= _nh= _mn= _pl= _ip=

	_is_usable_iface() {
		local i="$1"
		ip link show dev "$i" >/dev/null 2>&1 || return 1
		ip link show dev "$i" 2>/dev/null | grep -q "state UP" || return 1
		ip -o -4 addr show dev "$i" 2>/dev/null | grep -q "inet " || return 1
		return 0
	}

	# 1) User override
	if [[ -n "${ABA_INSTALL_IFACE:-}" ]] && _is_usable_iface "$ABA_INSTALL_IFACE"; then
			echo "$ABA_INSTALL_IFACE"
			return 0
		fi

	# Cluster-net hints: shell vars, else aba.conf (add-mirror only loads mirror.conf)
	_nh="${next_hop_address:-}"
	_mn="${machine_network:-}"
	_pl="${prefix_length:-}"
	if [[ -z "$_nh" || -z "$_mn" ]]; then
		for _conf in ${ABA_CONF:+"$ABA_CONF"} aba.conf ../aba.conf ${ABA_ROOT:+"$ABA_ROOT/aba.conf"}; do
			[[ -n "$_conf" && -f "$_conf" ]] || continue
			[[ -n "$_nh" ]] || _nh=$(grep -E '^next_hop_address=' "$_conf" 2>/dev/null | head -1 | cut -d= -f2- | sed 's/#.*//;s/[[:space:]]//g')
			[[ -n "$_mn" ]] || _mn=$(grep -E '^machine_network=' "$_conf" 2>/dev/null | head -1 | cut -d= -f2- | sed 's/#.*//;s/[[:space:]]//g')
			[[ -n "$_nh" || -n "$_mn" ]] && break
		done
	fi
	if [[ "$_mn" == */* ]]; then
		_pl="${_mn#*/}"
		_mn="${_mn%/*}"
	fi

	# 2) Iface that reaches the cluster gateway (lab NIC on dual-homed hosts)
	if [[ -n "$_nh" ]]; then
		ifc=$(ip route get "$_nh" 2>/dev/null | awk '/dev/ {for(i=1;i<=NF;i++) if($i=="dev"){print $(i+1); exit}}')
		if [[ -n "${ifc:-}" ]] && _is_usable_iface "$ifc"; then
			echo "$ifc"
			return 0
		fi
	fi

	# 3) Iface with an address inside configured machine_network
	if [[ -n "$_mn" && -n "$_pl" ]] && echo "$_pl" | grep -qE '^[0-9]+$'; then
		while read -r ifc; do
			echo "$ifc" | grep -Eq '^(lo|docker|podman|cni|virbr|br-|veth|tun|tap|zt|wg|flannel|cilium|kube|ovs|vnet|vmnet|dummy|sit|ip6tnl|gre)' && continue
			_is_usable_iface "$ifc" || continue
			_ip=$(ip -o -4 addr show dev "$ifc" 2>/dev/null | awk '{print $4; exit}')
			_ip=${_ip%/*}
			[[ -n "$_ip" ]] && ip_in_cidr "$_ip" "$_mn" "$_pl" || continue
			echo "$ifc"
			return 0
		done < <(ip -o link show 2>/dev/null | awk -F': ' '{print $2}' | cut -d@ -f1)
	fi

	# 4) Default-route iface (single-homed / no cluster net configured yet)
	ifc=$(ip route get 8.8.8.8 2>/dev/null | awk '/dev/ {for(i=1;i<=NF;i++) if($i=="dev"){print $(i+1); exit}}')
	if [[ -n "${ifc:-}" ]] && _is_usable_iface "$ifc"; then
		echo "$ifc"
		return 0
	fi

	# 5) First "real" UP iface with IPv4
	while read -r ifc; do
		echo "$ifc" | grep -Eq '^(lo|docker|podman|cni|virbr|br-|veth|tun|tap|zt|wg|flannel|cilium|kube|ovs|vnet|vmnet|dummy|sit|ip6tnl|gre)' && continue
		if _is_usable_iface "$ifc"; then
			echo "$ifc"
			return 0
		fi
	done < <(ip -o link show 2>/dev/null | awk -F': ' '{print $2}' | cut -d@ -f1)

	return 1
}

# Get base domain
get_domain() {
	local d fqdn

	# 1) domain from hostname -d
	d=$(hostname -d 2>/dev/null || true)

	# 2) derive from FQDN if empty
	if [[ -z "${d:-}" ]]; then
		fqdn=$(hostname -f 2>/dev/null || true)
		if echo "$fqdn" | grep -q '\.'; then
			d="${fqdn#*.}"                             # strip hostname → domain (host.example.com → example.com)
		fi
	fi

	# 3) resolv.conf search/domain as fallback
	if [[ -z "${d:-}" ]] && [[ -r /etc/resolv.conf ]]; then
		d=$(awk '
			$1=="search" && NF>=2 {print $2; exit}
			$1=="domain" && NF>=2 {print $2; exit}
		' /etc/resolv.conf 2>/dev/null || true)
	fi

	echo "${d:-example.com}"
}

# Get the default gateway / next hop (best guess for install interface, not system default)
get_next_hop() {
	local gw ifc cidr ip prefix a b c d ip_int mask net_int gw_int

	ifc=$(_pick_install_iface 2>/dev/null || true)

	# 1) If this iface has a default route, use its gateway
	if [[ -n "${ifc:-}" ]]; then
		gw=$(ip route show default dev "$ifc" 2>/dev/null \
			| awk '/default/ {for(i=1;i<=NF;i++) if($i=="via"){print $(i+1); exit}}')
	fi

	# 2) No default route: compute network_base+1 from iface CIDR (subnet-aware)
	if [[ -z "${gw:-}" ]] && [[ -n "${ifc:-}" ]]; then
		cidr=$(ip -o -4 addr show dev "$ifc" 2>/dev/null | awk '{print $4; exit}')
		ip=${cidr%/*}                              # IP from CIDR (10.0.0.5/24 → 10.0.0.5)
		prefix=${cidr#*/}                          # prefix from CIDR (10.0.0.5/24 → 24)

		if [[ -n "$ip" && -n "$prefix" ]]; then
			# Convert IP to 32-bit integer, mask to network base, add 1
			IFS=. read -r a b c d <<< "$ip"
			ip_int=$(( (a << 24) + (b << 16) + (c << 8) + d ))
			mask=$(( 0xFFFFFFFF << (32 - prefix) & 0xFFFFFFFF ))
			net_int=$(( ip_int & mask ))
			gw_int=$(( net_int + 1 ))
			gw="$(( (gw_int >> 24) & 0xFF )).$(( (gw_int >> 16) & 0xFF )).$(( (gw_int >> 8) & 0xFF )).$(( gw_int & 0xFF ))"
		fi
	fi

	# Validate IPv4
	echo "${gw:-}" | grep -q -E '^([0-9]{1,3}\.){3}[0-9]{1,3}$' || gw=

	echo "${gw:-}"
}

# Get machine network (CIDR of the chosen install interface)
# Get machine network (CIDR of the chosen install interface)
get_machine_network() {
	local ifc cidr net ip prefix

	ifc=$(_pick_install_iface 2>/dev/null || true)

	# 1) Best: ask the kernel for the connected (scope link) route on that iface
	if [[ -n "${ifc:-}" ]]; then
		net=$(ip -o -4 route list dev "$ifc" proto kernel scope link 2>/dev/null \
			| awk '$1 ~ "/" {print $1; exit}')
	fi

	# 2) Fallback: derive from iface IPv4/prefix (if route output not present)
	if [[ -z "${net:-}" ]] && [[ -n "${ifc:-}" ]]; then
		cidr=$(ip -o -4 addr show dev "$ifc" 2>/dev/null | awk '{print $4; exit}')
		ip=${cidr%/*}                              # IP from CIDR
		prefix=${cidr#*/}                          # prefix from CIDR

		# If python3 exists, use it for portable CIDR math
		if command -v python3 >/dev/null 2>&1; then
			net=$(python3 - <<-PY 2>/dev/null
				import ipaddress
				ip="${ip}"
				pfx=int("${prefix}")
				print(str(ipaddress.ip_network(f"{ip}/{pfx}", strict=False)))
			PY
			)
		fi
	fi

	# 3) Fallback: first RFC1918 connected route not associated with container/VM bridges
	if [[ -z "${net:-}" ]]; then
		net=$(ip -o -4 route list proto kernel scope link 2>/dev/null \
			| awk '$1 ~ "/" && $0 !~ /(docker|podman|cni|virbr|br-|veth|tun|tap)/ {print $1}' \
			| awk '/^(10\.|192\.168\.|172\.(1[6-9]|2[0-9]|3[0-1])\.)/ {print; exit}')
	fi

	# Validate CIDR
	echo "${net:-}" | grep -q -E '^([0-9]{1,3}\.){3}[0-9]{1,3}/[0-9]{1,2}$' || net=

	echo "${net:-}"
}


# Get DNS servers (comma-separated)
get_dns_servers() {
	local dns= ifc=

	ifc=$(_pick_install_iface 2>/dev/null || true)

	# 1) NetworkManager per-interface (RHEL / most accurate)
	if [[ -n "${ifc:-}" ]] && command -v nmcli >/dev/null 2>&1; then
		dns=$(nmcli -t -f IP4.DNS dev show "$ifc" 2>/dev/null \
			| cut -d: -f2 \
			| grep -E '^[0-9.]+' \
			| sort -u \
			| paste -sd,)
	fi

	# 2) NetworkManager global (fallback)
	if [[ -z "${dns:-}" ]] && command -v nmcli >/dev/null 2>&1; then
		dns=$(nmcli -t -f IP4.DNS dev show 2>/dev/null \
			| cut -d: -f2 \
			| grep -E '^[0-9.]+' \
			| sort -u \
			| paste -sd,)
	fi

	# 3) systemd-resolved only if active (Fedora/Ubuntu)
	if [[ -z "${dns:-}" ]] && command -v resolvectl >/dev/null 2>&1; then
		if systemctl is-active systemd-resolved >/dev/null 2>&1; then
			dns=$(resolvectl dns 2>/dev/null \
				| awk '{print $2}' \
				| grep -E '^[0-9.]+' \
				| sort -u \
				| paste -sd,)
		fi
	fi

	# 4) resolv.conf fallback
	if [[ -z "${dns:-}" ]] && [[ -r /etc/resolv.conf ]]; then
		dns=$(awk '/^nameserver/ {print $2}' /etc/resolv.conf 2>/dev/null \
			| grep -E '^[0-9.]+' \
			| sort -u \
			| paste -sd,)
	fi

	# Validate IPv4 list
	echo "${dns:-}" | grep -q -E '^([0-9]{1,3}(\.[0-9]{1,3}){3})(,([0-9]{1,3}(\.[0-9]{1,3}){3}))*$' || dns=

	echo "${dns:-}"
}

# Get NTP servers (comma-separated)
get_ntp_servers() {
	local ntp=

	# chrony configs can be in /etc/chrony.conf and /etc/chrony.d/*.conf
	ntp=$(awk '
		$1=="server" && NF>=2 {print $2}
		$1=="pool"   && NF>=2 {print $2}
	' /etc/chrony.conf /etc/chrony.d/*.conf 2>/dev/null \
		| grep -v '^\s*#' \
		| sort -u \
		| paste -sd,)

	# Validate list of IPv4 and/or domain names
	echo "${ntp:-}" | grep -q -E '^(([0-9]{1,3}(\.[0-9]{1,3}){3})|([A-Za-z0-9-]+(\.[A-Za-z0-9-]+)*))(,(([0-9]{1,3}(\.[0-9]{1,3}){3})|([A-Za-z0-9-]+(\.[A-Za-z0-9-]+)*)))*$' || ntp=

	# No forced public fallback: many environments require internal NTP.
	# If you really want a fallback, uncomment:
	#echo "${ntp:-pool.ntp.org}"
	echo "${ntp:-}"
}


trust_root_ca() {
	if [ -s "$1" ]; then
		if diff "$1" /etc/pki/ca-trust/source/anchors/aba-rootCA.pem >/dev/null 2>&1; then
			aba_debug "$1 already in system trust"
		else
			aba_sudo bash -c "install -m 644 '$1' /etc/pki/ca-trust/source/anchors/aba-rootCA.pem && update-ca-trust extract"
			aba_info "Cert '${regcreds_display:-regcreds}/rootCA.pem' updated in system trust"
		fi
	else
		aba_info "No $1 cert file found"
	fi

	return 0
}

is_valid_dns_label() {
	local name="$1"

	if [[ "$name" =~ ^[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?$ ]]; then
		[ "$ABA_INFO" ] && aba_info "Valid DNS label" >&2
		return 0
	else
		echo_red "Invalid DNS label: $name" >&2
		return 1
	fi
}

# Coarse buckets so a guessed duration does not look measured.
# Under an hour: nearest 5 minutes. Up to 3 hours: nearest 15. After that: nearest 30.
# Never below 5 minutes. oc-mirror spends that long starting even for a tiny set.
_aba_round_minutes() {
	local n=$1
	local step=5 half rounded
	if [ "$n" -gt 180 ]; then
		step=30
	elif [ "$n" -ge 60 ]; then
		step=15
	fi
	half=$(( step / 2 ))
	rounded=$(( (n + half) / step * step ))
	[ "$rounded" -lt 5 ] && rounded=5
	printf '%s\n' "$rounded"
}

# Whole GB once the estimate is at least half a GB, otherwise whole MB.
_aba_rough_size() {
	local n=$1
	local gb=$(( 1024 * 1024 * 1024 ))
	local mb=$(( 1024 * 1024 ))
	local whole
	if [ "$n" -ge $(( gb / 2 )) ]; then
		whole=$(( (n + gb / 2) / gb ))
		[ "$whole" -lt 1 ] && whole=1
		printf '%s GB\n' "$whole"
	else
		whole=$(( (n + mb / 2) / mb ))
		[ "$whole" -lt 1 ] && whole=1
		printf '%s MB\n' "$whole"
	fi
}

# Imageset size in bytes, or empty. ABA_MIRROR_ETA_BYTES skips the estimator
# so tests do not need a real imageset.
_aba_mirror_estimate_bytes() {
	local bytes=${ABA_MIRROR_ETA_BYTES:-} est= line= estimator=
	local isc="data/imageset-config.yaml"
	if [ -n "$bytes" ]; then
		printf '%s\n' "$bytes"
		return 0
	fi
	estimator="$ABA_ROOT/scripts/estimate-isc-size.sh"
	[ -x "$estimator" ] && [ -s "$isc" ] || return 0
	est=$("$estimator" --shell --isc "$isc" --arch "${ABA_ARCH:-${ARCH:-amd64}}" 2>/dev/null) || return 0
	line=$(printf '%s\n' "$est" | sed -n 's/^estimate_bytes=//p' | head -1)
	printf '%s\n' "$line"
}

_aba_mirror_rate_file() {
	printf '%s\n' "${ABA_MIRROR_RATE_FILE:-$HOME/.aba/mirror-rate.sh}"
}

# One stored number from the last successful mirror of that kind.
# Prints "<mb/s> <op>" or nothing. save and sync share the network number.
_aba_mirror_rate_read() {
	local op=$1 file mb from
	file=$(_aba_mirror_rate_file)
	[ -f "$file" ] || return 0
	if [ "$op" = "load" ]; then
		mb=$(sed -n 's/^local_mb_s=//p' "$file" | head -1)
		from=$(sed -n 's/^local_op=//p' "$file" | head -1)
	else
		mb=$(sed -n 's/^network_mb_s=//p' "$file" | head -1)
		from=$(sed -n 's/^network_op=//p' "$file" | head -1)
	fi
	case "$mb" in
		''|*[!0-9]*) return 0 ;;
	esac
	[ "$mb" -gt 0 ] || return 0
	case "$from" in
		save|sync|load) ;;
		*) from=$op ;;
	esac
	printf '%s %s\n' "$mb" "$from"
}

# Start the clock just before oc-mirror. Stop records only on exit 0.
aba_mirror_time_start() {
	_ABA_MIRROR_T0=$(date +%s 2>/dev/null) || _ABA_MIRROR_T0=
	return 0
}

# Bytes are the imageset estimate, not the bytes that actually moved.
# A warm cache makes this rate high. That is the simple guess we keep.
# save and sync update the network rate. load updates its own.
aba_mirror_time_stop() {
	local op=${1:-}
	local t0=${_ABA_MIRROR_T0:-}
	local t1= elapsed= bytes= mb_s= file=
	local network_mb_s= network_op= local_mb_s= local_op=
	_ABA_MIRROR_T0=
	case "$op" in
		save|sync|load) ;;
		*) return 0 ;;
	esac
	case "$t0" in
		''|*[!0-9]*) return 0 ;;
	esac
	t1=$(date +%s 2>/dev/null) || return 0
	elapsed=$(( t1 - t0 ))
	[ "$elapsed" -gt 0 ] || return 0
	bytes=$(_aba_mirror_estimate_bytes) || return 0
	case "$bytes" in
		''|*[!0-9]*) return 0 ;;
	esac
	[ "$bytes" -gt 0 ] || return 0
	mb_s=$(( bytes / elapsed / 1024 / 1024 ))
	[ "$mb_s" -lt 1 ] && mb_s=1

	file=$(_aba_mirror_rate_file)
	mkdir -p "$(dirname "$file")" 2>/dev/null || return 0
	if [ -f "$file" ]; then
		network_mb_s=$(sed -n 's/^network_mb_s=//p' "$file" | head -1)
		network_op=$(sed -n 's/^network_op=//p' "$file" | head -1)
		local_mb_s=$(sed -n 's/^local_mb_s=//p' "$file" | head -1)
		local_op=$(sed -n 's/^local_op=//p' "$file" | head -1)
	fi
	case "$network_mb_s" in ''|*[!0-9]*) network_mb_s= ;; esac
	case "$local_mb_s" in ''|*[!0-9]*) local_mb_s= ;; esac
	case "$network_op" in save|sync) ;; *) network_op= ;; esac
	case "$local_op" in load) ;; *) local_op= ;; esac
	if [ "$op" = "load" ]; then
		local_mb_s=$mb_s
		local_op=load
	else
		network_mb_s=$mb_s
		network_op=$op
	fi
	cat > "$file" <<EOF
network_mb_s=${network_mb_s}
network_op=${network_op}
local_mb_s=${local_mb_s}
local_op=${local_op}
EOF
	return 0
}

# Rough mirror duration from the imageset size estimate.
# Until a mirror has finished, save/sync use 10 MB/s and load uses 40 MB/s.
# After that, aba_mirror_time_stop replaces the rate with estimate/time.
# A missing estimate keeps the old fixed sentence. Always returns 0.
# Usage: aba_mirror_eta save|sync|load [bytes]
# The byte count is for tests. Callers omit it and the imageset is read.
aba_mirror_eta() {
	local op=${1:-}
	local bytes=${2:-}
	local fallback="This can take 5 to 20 minutes or more to complete, much longer for large image sets."
	local rate secs mins size_txt finish msg start_epoch
	local mb_s=10 rate_note="" learned=""

	case "$op" in
		save|sync|load) ;;
		*) aba_info "$fallback"; return 0 ;;
	esac

	if [ -z "$bytes" ]; then
		bytes=$(_aba_mirror_estimate_bytes) || bytes=""
	fi

	case "$bytes" in
		''|*[!0-9]*) aba_info "$fallback"; return 0 ;;
	esac
	if [ "$bytes" -le 0 ]; then
		aba_info "$fallback"
		return 0
	fi

	# 10 MB/s pull, 40 MB/s local copy, unless a finished mirror taught us better.
	if [ "$op" = "load" ]; then
		mb_s=40
	fi
	learned=$(_aba_mirror_rate_read "$op") || learned=""
	if [ -n "$learned" ]; then
		mb_s=${learned%% *}
		rate_note=" (from the last ${learned#* })"
	fi
	rate=$(( mb_s * 1024 * 1024 ))
	secs=$(( (bytes + rate - 1) / rate ))
	mins=$(( (secs + 30) / 60 ))
	[ "$mins" -lt 1 ] && mins=1
	mins=$(_aba_round_minutes "$mins")
	size_txt=$(_aba_rough_size "$bytes")

	start_epoch=${ABA_MIRROR_ETA_NOW:-}
	case "$start_epoch" in
		''|*[!0-9]*) start_epoch="" ;;
	esac
	if [ -n "$start_epoch" ]; then
		finish=$(date -d "@$(( start_epoch + mins * 60 ))" "+%b %-d %H:%M" 2>/dev/null) || finish=""
	else
		finish=$(date -d "+${mins} minutes" "+%b %-d %H:%M" 2>/dev/null) || finish=""
	fi

	case "$op" in
		save)
			msg="About ${mins} minutes for ~${size_txt} at a rate of ${mb_s}MB/s${rate_note}, if the cache is empty."
			;;
		sync)
			msg="About ${mins} minutes for ~${size_txt} at a rate of ${mb_s}MB/s${rate_note}."
			;;
		load)
			msg="About ${mins} minutes to copy ~${size_txt} into the registry at a rate of ${mb_s}MB/s${rate_note}."
			;;
	esac
	if [ -n "$finish" ]; then
		msg="$msg Rough finish: ${finish}."
	fi
	if [ "$op" = "save" ]; then
		msg="$msg Cached images finish sooner."
	fi
	aba_info "$msg"
	return 0
}

calculate_and_show_completion() {
    local num_masters=$1
    local num_workers=$2
    
    # 1. Validation: Check if a number was provided
    if [[ -z "$num_masters" || -z "$num_workers" ]]; then
        echo "Error: Please provide the number of masters and workers."
        echo "Usage: calculate_completion <number_of_masters> <number_of_workers>"
        return 1
    fi

    # 2. Rough math: 36 mins base + (4 mins * nodes) + (1 min per worker)
    local base_mins=36
    local master_node_mins=4
    local worker_node_mins=1
    local total_duration=$(( base_mins + (master_node_mins * num_masters) + ( worker_node_mins * num_workers)))

    # 3. Date Formatting
    # %b = Abbreviated month (e.g., Jan)
    # %e = Day of month, space padded (e.g.,  6)
    # %H:%M = 24-hour time
    local time_format="+%b %e %H:%M"

    # Get current time
    local start_time=$(date "$time_format")

    # Calculate future time (Linux GNU date syntax)
    # We use -d to describe the time offset
    local end_time=$(date -d "+${total_duration} minutes" "$time_format")

    # 4. Output
    aba_success "Installation started at ${start_time} — estimated completion: ${end_time} (${total_duration} minutes)"
}


# Run long-running tasks in the backhground.

#!/usr/bin/env bash
# TAB-indented runner (no timeout option)

run_once() {
	local mode="start"
	local work_id=""
	local purge=false
	local reset=false
	local global_clean=false
	local global_failed_clean=false
	local ttl=""
	local wait_timeout=""
	local waiting_message=""
	local quiet_wait=false
	local skip_validation=false
	local -a output_paths=()
	local OPTIND=1

	# Allow override for tests
	local WORK_DIR="${RUN_ONCE_DIR:-$HOME/.aba/runner}"
	mkdir -p "$WORK_DIR"

	while getopts "swi:cprAGFt:eoEW:m:qSO:" opt; do
		case "$opt" in
			s) mode="start" ;;
			w) mode="wait" ;;
			i) work_id=$OPTARG ;;
			c) purge=true ;;
			p) mode="peek" ;;
			A) mode="active" ;;
			r) reset=true ;;
			G) global_clean=true ;;
			F) global_failed_clean=true ;;
			t) ttl=$OPTARG ;;
			e) mode="get_error" ;;
			o) mode="get_output" ;;
			E) mode="get_exit" ;;
			W) wait_timeout=$OPTARG ;;
			m) waiting_message=$OPTARG ;;
			q) quiet_wait=true ;;
			S) skip_validation=true ;;
			O) output_paths+=("$OPTARG") ;;
			*) return 1 ;;
		esac
	done
	shift $((OPTIND-1))
	local command=("$@")

	_kill_id() {
		local id="$1"
		local id_dir="$WORK_DIR/${id}"
		local pid_file="$id_dir/pid"
		local lock_file="$id_dir/lock"
		local exit_file="$id_dir/exit"
		local log_out_file="$id_dir/log.out"
		local log_err_file="$id_dir/log.err"
		local cmd_file="$id_dir/cmd"

		if [[ -f "$pid_file" ]]; then
			local old_pid
			old_pid="$(cat "$pid_file" 2>/dev/null || true)"
			if [[ -n "$old_pid" ]]; then
				# We run the job under setsid, so PGID==PID; kill the whole group.
				kill -TERM -"$old_pid" 2>/dev/null || true
				sleep 0.2
				kill -KILL -"$old_pid" 2>/dev/null || true

				# Last-resort: also try PID itself
				kill -KILL "$old_pid" 2>/dev/null || true
			fi
		fi

		# Surgical cleanup: remove runtime/cached state but preserve task identity
		# Identity files (cmd.sh, cmd, cwd) allow run_once -w to reload and
		# re-execute a task after TTL expiry without the caller providing a command.
		rm -f "$id_dir"/{pid,lock,exit}
		# Rotate logs for one generation of diagnostic history
		[[ -f "$id_dir/log.out" ]] && mv -f "$id_dir/log.out" "$id_dir/log.out.prev" || true
		[[ -f "$id_dir/log.err" ]] && mv -f "$id_dir/log.err" "$id_dir/log.err.prev" || true
	}

	# --- GLOBAL CLEAN ---
	if [[ "$global_clean" == true ]]; then
		local d id
		shopt -s nullglob
		for d in "$WORK_DIR"/*/; do
			id="$(basename "$d")"
			_kill_id "$id"
		done
		shopt -u nullglob
		rm -rf "$WORK_DIR"/* 2>/dev/null || true
		return 0
	fi

	# --- GLOBAL FAILED-ONLY CLEAN ---
	if [[ "$global_failed_clean" == true ]]; then
		local d id exitf lockf rc _fc_bad=0 _fc_d _fc_list
		# aba calls this on every start. A successful exit file and a
		# directory that only has logs are already settled. Flocking each
		# of those in this shell is most of the wait. One grep finds a
		# failed exit. A pid or lock with no exit file is a job that died
		# or is still running, and that still takes the full scan below.
		# grep -L exits 0 even when every file matches, so the exit code
		# cannot be the test. A printed name is a failed task.
		_fc_list=$(grep -L -x '0' "$WORK_DIR"/*/exit 2>/dev/null || true)
		if [ -n "$_fc_list" ]; then
			_fc_bad=1
		else
			shopt -s nullglob
			for _fc_d in "$WORK_DIR"/*/; do
				if [[ ! -f "$_fc_d/exit" && ( -f "$_fc_d/pid" || -f "$_fc_d/lock" ) ]]; then
					_fc_bad=1
					break
				fi
			done
			shopt -u nullglob
		fi
		if [ "$_fc_bad" -eq 0 ]; then
			return 0
		fi
		shopt -s nullglob
		for d in "$WORK_DIR"/*/; do
			id="$(basename "$d")"
			exitf="$d/exit"
			lockf="$d/lock"
			if [[ -f "$exitf" ]]; then
				rc="$(cat "$exitf" 2>/dev/null || echo 1)"
			if [[ "$rc" -ne 0 ]]; then
				aba_debug "Cleaning failed task: $id (exit code: $rc)"
				_kill_id "$id"
				rm -f "$d"/{cmd.sh,cmd,cwd,output}   # Full clean (like explicit -r)
			fi
		elif [[ -e "$d" ]]; then
			# Zombie task: directory exists but no exit file.
			# Caused by SIGKILL, OOM, or machine crash killing the
			# subshell before it could write the exit file.
			# Only clean if the lock is free (process is definitely dead).
			if ( exec 9>>"$lockf" && flock -n 9 ); then
				aba_debug "Cleaning zombie task: $id (no exit file, lock free)"
				_kill_id "$id"
				rm -f "$d"/{cmd.sh,cmd,cwd,output}   # Full clean (like explicit -r)
				else
					aba_debug "Skipping task: $id (no exit file, lock held — still running)"
				fi
			fi
		done
		shopt -u nullglob
		return 0
	fi

	if [[ -z "$work_id" ]]; then
		echo "Error: Work ID (-i) is required." >&2
		return 1
	fi

	local id_dir="$WORK_DIR/${work_id}"
	local lock_file="$id_dir/lock"
	local exit_file="$id_dir/exit"
	local log_out_file="$id_dir/log.out"
	local log_err_file="$id_dir/log.err"
	local cmd_file="$id_dir/cmd"
	local pid_file="$id_dir/pid"
	local history_file="$id_dir/history"

	# Append a timestamped one-line entry to the task history file
	_log_history() {
		echo "$(date '+%Y-%m-%d %H:%M:%S') $*" >> "$history_file"
	}

	# Create the task directory
	mkdir -p "$id_dir"
	chmod 711 "$id_dir"  # Make directory traversable (execute-only for group/others)

	# --- GET ERROR MODE (stderr) ---
	if [[ "$mode" == "get_error" ]]; then
		[[ -f "$log_err_file" ]] && cat "$log_err_file"
		return 0
	fi

	# --- GET OUTPUT MODE (stdout) ---
	if [[ "$mode" == "get_output" ]]; then
		[[ -f "$log_out_file" ]] && cat "$log_out_file"
		return 0
	fi

	# --- GET EXIT CODE MODE ---
	# Prints exit code to stdout if task completed, returns 0.
	# Returns 1 (prints nothing) if task has not completed.
	if [[ "$mode" == "get_exit" ]]; then
		if [[ -f "$exit_file" ]]; then
			cat "$exit_file"
			return 0
		fi
		return 1
	fi

	# --- TTL CHECK ---
	# If TTL specified and exit file exists, check if it's expired.
	# Failed tasks (exit != 0) use a shorter TTL (max 30s) so transient
	# failures recover quickly without caching "down" state for minutes.
	if [[ -n "$ttl" && -f "$exit_file" ]]; then
		local now=$(date +%s)
		local exit_mtime=$(stat -c %Y "$exit_file" 2>/dev/null || stat -f %m "$exit_file" 2>/dev/null)
		
		if [[ -n "$exit_mtime" ]]; then
			local age=$((now - exit_mtime))
			local effective_ttl=$ttl
			local _exit_rc
			_exit_rc=$(cat "$exit_file" 2>/dev/null) || _exit_rc=0
			if [[ "$_exit_rc" != "0" && $ttl -gt 30 ]]; then
				effective_ttl=30
			fi
			if [[ $age -gt $effective_ttl ]]; then
				_log_history "TTL_EXPIRED age=${age}s ttl=${effective_ttl}s exit=${_exit_rc}"
				aba_debug "run_once: task '$work_id' expired (age=${age}s ttl=${effective_ttl}s exit=${_exit_rc}), resetting"
				_kill_id "$work_id"
				mkdir -p "$id_dir"
				chmod 711 "$id_dir"  # Make directory traversable (execute-only for group/others)
			fi
		fi
	fi

	# --- RESET/KILL ---
	# Full clean slate: _kill_id removes runtime state (pid, lock, exit, logs)
	# but preserves identity files (cmd.sh, cmd, cwd) for TTL re-execution.
	# Explicit reset also removes identity files -- "forget everything."
	if [[ "$reset" == true ]]; then
		# ppid + parent cmdline help RCA who issued -r (double-STARTED after RESET)
		local _pp_cmd=
		_pp_cmd=$(tr '\0' ' ' <"/proc/$PPID/cmdline" 2>/dev/null | sed 's/[[:space:]]*$//') || _pp_cmd=
		_log_history "RESET caller_pid=$$ ppid=$PPID${_pp_cmd:+ pp_cmd=\"$_pp_cmd\"}"
		aba_debug "run_once: task '$work_id' explicitly reset (killing and clearing state)"
		_kill_id "$work_id"
		rm -f "$id_dir"/{cmd.sh,cmd,cwd,output}
		return 0
	fi

	# A successful task (exit 0) whose recorded output is gone must run again.
	# Paths passed on this call are stored even when the task already succeeded,
	# so a later peek or wait sees them. No path means the exit file alone
	# decides, which is what every existing caller depends on. -S skips the
	# old self-heal re-run; it does not skip this check. get_exit, get_output,
	# get_error, and active do not consult output paths.
	_run_once_honor_outputs() {
		local _base="" _p="" _line="" _rc_now="" _output_file="$id_dir/output"
		local -a _norm=() _check=()
		local _saw=0

		_base="$(pwd)"
		if [[ -f "$id_dir/cwd" ]]; then
			_base="$(cat "$id_dir/cwd" 2>/dev/null || true)"
		fi

		for _p in "${output_paths[@]}"; do
			[[ -z "$_p" ]] && continue
			_saw=1
			# The caller passes an expanded path. A literal ~ is not special.
			if [[ "$_p" != /* ]]; then
				_p="${_base%/}/$_p"
			fi
			_norm+=("$_p")
		done

		if [[ "$_saw" -eq 1 ]]; then
			printf '%s\n' "${_norm[@]}" > "${_output_file}.tmp"
			mv -f "${_output_file}.tmp" "$_output_file"
			_check=("${_norm[@]}")
		elif [[ -f "$_output_file" ]]; then
			while IFS= read -r _line || [[ -n "$_line" ]]; do
				[[ -z "$_line" ]] && continue
				_check+=("$_line")
			done < "$_output_file"
		fi

		[[ ${#_check[@]} -eq 0 ]] && return 0
		[[ -f "$exit_file" ]] || return 0
		_rc_now="$(cat "$exit_file" 2>/dev/null || true)"
		# A failed task stays failed. Only a recorded success is stale
		# when an output path is gone.
		[[ "$_rc_now" == "0" ]] || return 0

		for _p in "${_check[@]}"; do
			# -e, not -f or -s: an empty file, a directory, and a symlink
			# to an existing target all count. A dangling symlink does not.
			if [[ ! -e "$_p" ]]; then
				# Hold the lock across the delete so a waiter blocked on it
				# cannot read the old success and return before the file is gone.
				# A live job already holds the lock; leave its exit file alone.
				if [[ -f "$lock_file" ]]; then
					exec 9>>"$lock_file"
					if flock -n 9; then
						rm -f "$exit_file"
						_log_history "OUTPUT_MISSING clearing exit"
						aba_debug "run_once: task '$work_id' output missing, clearing success"
						exec 9>&-
					else
						exec 9>&-
						aba_debug "run_once: task '$work_id' output missing but lock held, leaving exit"
					fi
				else
					rm -f "$exit_file"
					_log_history "OUTPUT_MISSING clearing exit"
					aba_debug "run_once: task '$work_id' output missing, clearing success"
				fi
				return 0
			fi
		done
	}

	if [[ "$mode" == "start" || "$mode" == "peek" || "$mode" == "wait" ]]; then
		_run_once_honor_outputs
	fi

	# --- PEEK ---
	if [[ "$mode" == "peek" ]]; then
		[[ -f "$exit_file" ]] && return 0 || return 1
	fi

	# --- ACTIVE (running or completed) ---
	if [[ "$mode" == "active" ]]; then
		[[ -f "$exit_file" ]] && return 0
		# Check if lock is currently held (task running)
		if [[ -f "$lock_file" ]]; then
			exec 9>>"$lock_file"
			if flock -n 9; then
				exec 9>&-
				return 1  # lock free — not running
			fi
			exec 9>&-
			return 0  # lock held — running
		fi
		return 1  # no lock file — never started
	fi

	_start_task() {
		local is_fg="$1"
		local lock_held="${2:-false}"
		# Caller of run_once (make/TUI/shell). Logged so double-STARTED races
		# show which processes overlapped on the same work_id.
		local _caller_pid=$$

		if [[ "$lock_held" != "true" ]]; then
			# Acquire lock via FD 9; lock remains held while subshell keeps FD open
			exec 9>>"$lock_file"
			if ! flock -n 9; then
				exec 9>&-
				local _held_job=
				[[ -f "$pid_file" ]] && _held_job=$(cat "$pid_file" 2>/dev/null || true)
				_log_history "SKIP_RUNNING caller_pid=$_caller_pid${_held_job:+ held_job_pid=$_held_job}"
				aba_debug "run_once: task '$work_id' already running (lock held), skipping start"
				return 0
			fi
		fi

		# Rotate non-empty logs before truncating (keep one previous copy for debugging)
		[[ -s "$log_out_file" ]] && mv "$log_out_file" "${log_out_file}.1"
		[[ -s "$log_err_file" ]] && mv "$log_err_file" "${log_err_file}.1"

		# Initialize log files
		: >"$log_out_file"
		: >"$log_err_file"
		rm -f "$exit_file"

		# Normalize whitespace in command args (tabs→spaces, collapse runs)
		# so that cmd.sh is deterministic regardless of caller formatting
		local _i
		for _i in "${!command[@]}"; do
			command[$_i]="${command[$_i]//$'\t'/ }"     # tabs → spaces
		done

		aba_debug "run_once: starting task '$work_id': ${command[*]}"
		
		# Save command in two formats:
		# 1. cmd.sh - Machine-readable (declare -p) for reliable re-execution
		#    Preserves exact array structure including spaces, quotes, special chars
		# 2. cmd - Human-readable (one line) for debugging/troubleshooting
		declare -p command > "$id_dir/cmd.sh"
		printf '%s ' "${command[@]}" > "$cmd_file"
		echo >> "$cmd_file"  # trailing newline
		
		# Save current working directory for re-execution (self-healing validation)
		# Commands with relative paths need the same CWD to work correctly
		pwd > "$id_dir/cwd"
		
		# Backward compatibility: create symlink for old scripts that reference 'log'
		ln -sf log.out "$id_dir/log" 2>/dev/null || true

		(
			# Keep FD 9 open in this subshell so lock remains held until it exits.
			# Use setsid to create a new session/process group (PGID==PID we capture).
			# Disable set -e: callers may have it on, and we must always write the
			# exit file even when the command fails (wait returns non-zero).
			set +e
			local rc=0
			local _waiter_pid=$BASHPID
			local _cmd_line
			_cmd_line=$(printf '%s ' "${command[@]}")

			if [[ "$is_fg" == "true" ]]; then
				# Foreground-ish: stream + log
				# Capture stderr separately, combined to stdout for display
				# setsid is in a pipeline — job_pid is not a single $!; log waiter.
				_log_history "STARTED caller_pid=$_caller_pid waiter_pid=$_waiter_pid mode=fg cmd=\"$_cmd_line\""
				setsid "${command[@]}" 9>&- 2> >(tee -a "$log_err_file" >&2) | tee -a "$log_out_file"
				rc="${PIPESTATUS[0]}"
				echo "$rc" >"$exit_file"
				_log_history "COMPLETE rc=$rc caller_pid=$_caller_pid waiter_pid=$_waiter_pid mode=fg"
				exit "$rc"
			fi

			# Background: log.out gets stdout+stderr, log.err gets only stderr
			# Close inherited stdout/stderr first so this background subshell
			# doesn't hold a parent pipeline (e.g. `cmd | tee`) open.
			exec >/dev/null 2>&1
			# 9>&- closes the lock FD in the child so only this subshell holds
			# the lock. If this subshell is killed, the lock releases immediately
			# instead of being held by the orphaned child until it finishes.
			setsid "${command[@]}" 9>&- 2> >(tee -a "$log_err_file" >> "$log_out_file") >> "$log_out_file" &
			local _job_pid=$!
			echo "$_job_pid" >"$pid_file"
		chmod 644 "$pid_file"  # Make PID file readable so run_once -w can display it
			# STARTED after job_pid is known — double-start races show distinct pids
			_log_history "STARTED caller_pid=$_caller_pid waiter_pid=$_waiter_pid job_pid=$_job_pid cmd=\"$_cmd_line\""
			wait "$_job_pid"
			rc=$?
			echo "$rc" >"$exit_file"
			_log_history "COMPLETE rc=$rc caller_pid=$_caller_pid waiter_pid=$_waiter_pid job_pid=$_job_pid"
			exit "$rc"
		) &

		# Parent closes FD; background subshell retains the lock
		exec 9>&-
		return 0
	}

	# --- start mode ---
	if [[ "$mode" == "start" ]]; then
		if [[ ${#command[@]} -eq 0 ]]; then
			echo "Error: start mode requires a command." >&2
			return 1
		fi
		
		# If exit file exists (task already completed), skip
		if [[ -f "$exit_file" ]]; then
			aba_debug "run_once: task '$work_id' already completed, skipping: ${command[*]}"
			return 0
		fi
		
		_start_task "false"
		return 0
	fi

	# --- wait mode ---
	if [[ "$mode" == "wait" ]]; then
		# Check if exit file exists and if task was killed by signal
		if [[ -f "$exit_file" ]]; then
			local exit_code
			exit_code="$(cat "$exit_file" 2>/dev/null || echo 1)"
			
			# Exit codes 128-165 indicate termination by signal (kill, Ctrl-C, etc.)
			# These are interruptions, not legitimate failures, so treat as crash and retry
			if [[ $exit_code -ge 128 && $exit_code -le 165 ]]; then
				_log_history "SIGNAL rc=$exit_code (restarting) caller_pid=$$"
				aba_debug "Task $work_id was killed by signal (exit $exit_code), restarting..."
				# Surgical cleanup: preserve cmd.sh/cmd/cwd so wait can reload the command
				rm -f "$id_dir"/{pid,lock,exit}
				[[ -f "$id_dir/log.out" ]] && mv -f "$id_dir/log.out" "$id_dir/log.out.prev" || true
				[[ -f "$id_dir/log.err" ]] && mv -f "$id_dir/log.err" "$id_dir/log.err.prev" || true
				# Fall through to restart logic below
			fi
		fi

		if [[ ! -f "$exit_file" ]]; then
			exec 9>>"$lock_file"
			if flock -n 9; then
				# Lock is free => not running => implicitly start
				# Keep FD 9 open -- lock transfers to _start_task's subshell
				if [[ ${#command[@]} -eq 0 ]]; then
					# No command on CLI -- try reloading from saved cmd.sh
					if [[ -f "$id_dir/cmd.sh" ]]; then
						source "$id_dir/cmd.sh"
						aba_debug "Reloaded saved command for restart: ${command[*]}"
					fi
				fi
				if [[ ${#command[@]} -eq 0 ]]; then
					exec 9>&-   # Release lock on error path
					# Only show internal diagnostic when not in quiet mode;
					# callers that check rc already have their own error messages.
					[[ "$quiet_wait" != true ]] && \
						echo "Error: Task not started and no command provided." >&2
					return 1
				fi
				aba_debug "run_once: task '$work_id' not running, restarting in foreground: ${command[*]}"
				_start_task "true" "true"
				wait $!
			else
				# Running elsewhere => block until lock released
				exec 9>&-
			
			# Build and display waiting message (unless quiet mode)
			if [[ "$quiet_wait" != true ]]; then
				local msg=""
				if [[ -n "$waiting_message" ]]; then
					msg="$waiting_message"
				else
					msg="Waiting for task: $work_id"
				fi
				
				# Add PID if available
				if [[ -f "$pid_file" ]]; then
					local pid=$(<"$pid_file")
					if [[ -n "$pid" ]]; then
						msg="$msg (PID: $pid)"
					fi
				fi
				
				# Display message
				aba_info "$msg"
			fi
				
				if [[ -n "$wait_timeout" ]]; then
					# Wait with timeout
					if ! flock -w "$wait_timeout" -x "$lock_file" -c "true"; then
						aba_debug "run_once: task '$work_id' timed out after ${wait_timeout}s"
						echo "Error: Timeout waiting for task $work_id after ${wait_timeout}s" >&2
						return 124  # Standard timeout exit code
					fi
				else
					# Wait indefinitely
					flock -x "$lock_file" -c "true"
				fi
			fi
		fi

	local exit_code
	exit_code="$(cat "$exit_file" 2>/dev/null || echo 1)"
	# Guard against empty exit_file (concurrent write in progress)
	[[ -z "$exit_code" ]] && exit_code=1

	# Read saved command for debug output if not already loaded
	local _cmd_str="${command[*]}"
	if [[ -z "$_cmd_str" && -f "$cmd_file" ]]; then
		_cmd_str="$(cat "$cmd_file" 2>/dev/null)"
	fi

	if [[ $exit_code -eq 0 ]]; then
		aba_debug "run_once: task '$work_id' finished successfully: $_cmd_str"
	else
		aba_debug "run_once: task '$work_id' FAILED (exit code: $exit_code): $_cmd_str"
	fi

	# --- SELF-HEALING VALIDATION ---
	# If no command provided but task previously succeeded, load saved command
	# This allows validation even when wait is called without explicit command
	if [[ $exit_code -eq 0 && ${#command[@]} -eq 0 && -f "$id_dir/cmd.sh" ]]; then
		source "$id_dir/cmd.sh"  # Reconstructs command array via declare -p
		aba_debug "Loaded saved command for validation: ${command[*]}"
	fi

	# Self-healing: re-run successful tasks to verify outputs still exist
	# Tasks are idempotent - they check their artifacts and exit quickly if valid
	# If artifacts missing (e.g. user deleted files), task recreates them automatically
	# This prevents "file not found" errors from stale cached success states
	if [[ $exit_code -eq 0 && ${#command[@]} -gt 0 && "$skip_validation" != true ]]; then
		# Check if task is currently running (lock held)
		exec 9>>"$lock_file"
		if flock -n 9; then
			# Lock acquired - safe to validate
			aba_debug "Task $work_id completed successfully, running validation..."
			
			# Restore original CWD if saved (needed for relative paths in commands)
			local saved_cwd original_cwd
			original_cwd="$(pwd)"
			if [[ -f "$id_dir/cwd" ]]; then
				saved_cwd="$(cat "$id_dir/cwd")"
				cd "$saved_cwd" 2>/dev/null || aba_debug "Warning: Could not restore CWD to $saved_cwd"
			fi

			# Use saved command for validation (it was recorded with the saved CWD)
			# Callers may pass a different command with different relative paths
			if [[ -f "$id_dir/cmd.sh" ]]; then
				source "$id_dir/cmd.sh"
				aba_debug "Loaded saved command for validation: ${command[*]}"
			fi
			
			# Run validation command directly (keep lock held to prevent races)
			# NOTE: Do NOT delete exit_file before validation — concurrent readers
			# at line 1676 would see it missing and get exit_code=1 (TOCTOU race).
			# Validation runs synchronously while we hold the lock
			# Rotate non-empty logs before validation (keep previous run for debugging)
			[[ -s "$log_out_file" ]] && mv "$log_out_file" "${log_out_file}.1"
			[[ -s "$log_err_file" ]] && mv "$log_err_file" "${log_err_file}.1"
			
			"${command[@]}" >"$log_out_file" 2>"$log_err_file"
			local validation_rc=$?
			# Atomic write: rename is atomic on same filesystem, avoids
			# concurrent readers seeing a truncated (empty) file
			echo "$validation_rc" > "${exit_file}.tmp" && mv -f "${exit_file}.tmp" "$exit_file"
			exit_code="$validation_rc"
			_log_history "VALIDATE rc=$validation_rc"
			
			# Restore current CWD
			cd "$original_cwd" || true
			
			# Release lock after validation complete
			exec 9>&-
			
			aba_debug "Task $work_id validation completed with exit code: $exit_code"
		else
			# Lock held - another process is running this task, skip validation
			exec 9>&-
			aba_debug "Task $work_id is currently running, skipping validation"
		fi
	fi

	# Show error context and recovery guidance on failure
	if [[ $exit_code -ne 0 && "$quiet_wait" != true ]]; then
		if [[ -s "$log_err_file" ]]; then
			tail -5 "$log_err_file" >&2
		fi
		echo_yellow "[ABA] If this problem persists, re-run './install' from the ABA directory to clear the task cache." >&2
		aba_debug "Failed task ID: $work_id (exit code: $exit_code)"
	fi

	if [[ "$purge" == true ]]; then
		rm -rf "$id_dir"
	fi
	return "$exit_code"
	fi

	echo "Error: Unknown mode." >&2
	return 1
}

# --- Catalog Download Helpers ---

# Return space-separated list of major.minor versions needing catalog downloads.
# Always includes the current ocp_version; adds ocp_upgrade_to's major.minor
# when it differs (cross-minor upgrade).  Expects ocp_version (and optionally
# ocp_upgrade_to) to be set in the environment.
_catalog_versions_to_mirror() {
	local _cur=$(_ver_minor "$ocp_version")
	local _versions=("$_cur")
	if [ "${ocp_upgrade_to:-}" ] && [ "$ocp_upgrade_to" != "$ocp_version" ]; then
		local _tgt=$(_ver_minor "$ocp_upgrade_to")
		[ "$_tgt" != "$_cur" ] && _versions+=("$_tgt")
	fi
	echo "${_versions[*]}"
}

# --- CatalogSource Naming Helpers (day2) ---
# In upgrade mode the ISC holds the operator catalogs of two minors and oc-mirror
# writes one CatalogSource file per catalog image, named by digest, not version.
# These helpers give the catalogs of one family distinct names.

# Print the OCP minor (e.g. 4.21) of an operator catalog image, or nothing if unknown.
# Uses the image tag (:v4.21) or else the catalog label com.redhat.index.delivery.version,
# which survives oc-mirror's catalog rebuild.
# Usage: catalog_image_minor <image> [<authfile>] [<ca_file>]
catalog_image_minor() {
	local _image="$1" _authfile="${2:-}" _ca_file="${3:-}"
	local _label="" _cert_dir=""
	local _skopeo_args=()

	if [[ "$_image" =~ :v([0-9]+\.[0-9]+)$ ]]; then
		echo "${BASH_REMATCH[1]}"
		return 0
	fi

	[ -s "$_authfile" ] && _skopeo_args+=(--authfile "$_authfile")
	if [ -s "$_ca_file" ]; then
		_cert_dir=$(mktemp -d)
		cp "$_ca_file" "$_cert_dir/ca.crt"
		_skopeo_args+=(--cert-dir "$_cert_dir")
	fi

	aba_debug "Running: skopeo inspect --retry-times 2 $opt_skopeo_retry_delay --format '{{index .Labels \"com.redhat.index.delivery.version\"}}' ${_skopeo_args[*]} docker://$_image"
	_label=$(skopeo inspect --retry-times 2 $opt_skopeo_retry_delay --format '{{index .Labels "com.redhat.index.delivery.version"}}' "${_skopeo_args[@]}" "docker://$_image") || _label=""
	[ "$_cert_dir" ] && rm -rf "$_cert_dir"

	_label="${_label#v}"
	[[ "$_label" =~ ^[0-9]+\.[0-9]+$ ]] && echo "$_label"
	return 0
}

# Print the minor whose catalog keeps the standard CatalogSource name: the cluster's
# minor if one of the catalogs matches it, else the lowest catalog minor.
# Usage: catalog_source_preferred_minor <cluster_minor> <catalog_minor>...
catalog_source_preferred_minor() {
	local _cluster_minor="$1"; shift
	local _m

	for _m in "$@"; do
		[ "$_m" ] && [ "$_m" = "$_cluster_minor" ] && { echo "$_m"; return 0; }
	done
	printf '%s\n' "$@" | sed '/^$/d' | sort -V | head -1
}

# Print the CatalogSource name for one catalog file.
# A family with one catalog keeps the standard name (e.g. redhat-operators). With
# catalogs of several minors, the preferred minor keeps it and the others get a
# -v<major>-<minor> suffix, or -<file_id> when their minor is unknown.
# Usage: catalog_source_name <standard_name> <catalog_minor> <preferred_minor> <family_count> <file_id>
catalog_source_name() {
	local _name="$1" _minor="$2" _preferred="$3" _count="$4" _file_id="$5"

	if [ "$_count" -le 1 ] || { [ "$_minor" ] && [ "$_minor" = "$_preferred" ]; }; then
		echo "$_name"
	elif [ "$_minor" ]; then
		echo "${_name}-v${_minor//./-}"
	else
		echo "${_name}-${_file_id}"
	fi
}

# Download all 3 operator catalogs using run_once, throttled by CATALOG_MAX_PARALLEL
# Usage: download_all_catalogs <version_short> [ttl_seconds]
# Example: download_all_catalogs "4.19"          (uses CATALOG_CACHE_TTL from ~/.aba/config)
# Example: download_all_catalogs "4.19" 5        (explicit TTL override, e.g. for tests)
download_all_catalogs() {
	local version_short="${1}"
	local ttl="${2:-}"

	# Indexes exist only so ABA can write the ImageSet file.
	aba_isc_is_user_managed "$(_aba_isc_file)" && return 0

	if [[ -z "$version_short" ]]; then
		echo_red "[ABA] Error: download_all_catalogs requires version (e.g., 4.19)" >&2
		return 1
	fi

	# Read user config for TTL and parallelism (defaults: 12h TTL, 3 parallel)
	local max_parallel="${CATALOG_MAX_PARALLEL:-3}"
	if [[ -f "$HOME/.aba/config" ]]; then
		source "$HOME/.aba/config"
		max_parallel="${CATALOG_MAX_PARALLEL:-3}"
	fi
	[[ -z "$ttl" ]] && ttl="$(parse_duration "${CATALOG_CACHE_TTL:-12h}")"

	local catalogs
	read -ra catalogs <<< "$(dist_catalogs)"
	local running=0

	aba_debug "Starting catalog downloads for OCP $version_short (max_parallel=$max_parallel, TTL: ${ttl}s)"

	# Start: catalog downloads in background (with optional throttle-wait inline).
	# Wait: wait_for_all_catalogs() below, or download-catalogs-wait.sh (via Makefile)
	for catalog in "${catalogs[@]}"; do
		if (( running >= max_parallel )); then
			local wait_idx=$(( running - max_parallel ))
			run_once -S -q -w -i "catalog:${version_short}:${catalogs[$wait_idx]}"
		fi

		# The dependency file is not a run_once output. A missing file would
		# clear a download that already succeeded and pull again. An
		# air-gapped host cannot pull; it keeps the index it has. The
		# download script records dependencies the next time it runs.
		run_once -i "catalog:${version_short}:${catalog}" -t "$ttl" -- \
			"$ABA_ROOT/scripts/download-catalog-index.sh" "$catalog" "$version_short"
		running=$(( running + 1 ))
	done

	aba_debug "Catalog download tasks started (max_parallel=$max_parallel)"
}

# Wait for all 3 catalog downloads to complete (all required)
# Wait for all catalog downloads to complete
# Usage: wait_for_all_catalogs <version_short>
# Example: wait_for_all_catalogs "4.19"
#
# NOTE: This function is called from reg-create-imageset-config.sh where stdout
#       may be redirected to YAML file. ALL user messages MUST use >&2 (stderr)!
wait_for_all_catalogs() {
	local version_short="${1}"

	# Indexes exist only so ABA can write the ImageSet file.
	aba_isc_is_user_managed "$(_aba_isc_file)" && return 0
	
	if [[ -z "$version_short" ]]; then
		echo_red "[ABA] Error: wait_for_all_catalogs requires version (e.g., 4.19)" >&2
		return 1
	fi
	
	# Read timeout from user config (default: 20m)
	if [[ -f "$HOME/.aba/config" ]]; then
		source "$HOME/.aba/config"
	fi
	local timeout_secs
	timeout_secs="$(parse_duration "${CATALOG_INDEX_DOWNLOAD_TIMEOUT:-20m}")"
	
	aba_debug "wait_for_all_catalogs: Called for OCP $version_short (timeout: ${timeout_secs}s)"
	
	# Wait: block for catalogs started by download_all_catalogs() above
	# Skip run_once validation (-S): download_all_catalogs() already ensures tasks
	# are started. Validation re-runs the full podman pull+extract (~15s per catalog).
	CATALOG_ERROR=""
	local _failed_cat="" catalog catalogs
	# Wait only for the catalogs this distribution started. OKD ships
	# community-operator alone; waiting on redhat-operator never returns.
	read -ra catalogs <<< "$(dist_catalogs)"
	for catalog in "${catalogs[@]}"; do
		if ! run_once -S -w -W "$timeout_secs" -m "Waiting for $catalog catalog download to complete" -i "catalog:${version_short}:${catalog}"; then
			_failed_cat="$catalog"
			break
		fi
	done

	if [[ -n "$_failed_cat" ]]; then
		CATALOG_ERROR=$(get_task_error "catalog:${version_short}:${_failed_cat}" 2>/dev/null | tail -8 | tail -c 600)
		echo_red "[ABA] Error: Failed to download ${_failed_cat} catalog for $(dist_display) $version_short" >&2
		return 1
	fi
	aba_debug "redhat-operator catalog ready"
	aba_debug "certified-operator catalog ready"
	aba_debug "community-operator catalog ready"
	
	# Must use stderr since stdout may be redirected to YAML file
	aba_success "All catalog downloads completed for $(dist_display) $version_short" >&2
}

# Copy shipped catalog indexes into .index/ if live versions don't exist yet.
# Gives the TUI instant operator browsing before background downloads complete.
# Dependency files are copied too, including an empty one: empty means the
# catalog was parsed and nothing was required. A missing file must stay
# missing so the image set does not treat "never parsed" as "no requirements".
_populate_shipped_indexes() {
	local f target
	# .index/ is an empty directory in the repo. Do not create it here.
	for f in "$ABA_ROOT"/catalogs/*-operator-index-v*; do
		[[ -s "$f" ]] || continue
		target="$ABA_ROOT/.index/$(basename "$f")"
		[[ -s "$target" ]] && continue
		cp "$f" "$target"
	done
	for f in "$ABA_ROOT"/catalogs/*-operator-deps-v*; do
		[[ -f "$f" ]] || continue
		target="$ABA_ROOT/.index/$(basename "$f")"
		[[ -f "$target" ]] && continue
		cp "$f" "$target"
	done
}

# Prefetch catalog indexes for current, previous, and upgrade-target minor versions.
# Called by scripts/prefetch-catalogs.sh and TUI v2 for early background catalog fetching.
# Requires: ocp_version and/or ocp_channel from aba.conf (or callers set them beforehand).
aba_prefetch_catalogs() {
	# Populate .index/ from shipped catalogs (instant fallback for TUI)
	_populate_shipped_indexes

	local _ver="${ocp_version:-}"
	local _channel="${ocp_channel:-stable}"

	# If no version set, try to determine latest z for channel
	if [[ -z "$_ver" ]]; then
		_ver=$(fetch_latest_z_version "$_channel" "" 2>/dev/null) || return 0
	fi

	[[ -n "$_ver" ]] || return 0

	# Pre-warm upgrade targets for all channels (TUI "Prepare Upgrade" peeks at this)
	aba_upgrade_targets_start "$_ver" "$_channel"

	# Minor x.y — download_all_catalogs uses catalog:${minor}:* task IDs (not patch z)
	local _minor=$(_ver_minor "$_ver")

	download_all_catalogs "$_minor"
	wait_for_all_catalogs "$_minor" || return 0

	# Collect additional minors to prefetch (all background, no wait)
	local _extra=() _seen=" $_minor "

	# Previous minor (N-1, same major)
	local _major="${_minor%%.*}"
	local _minor_num="${_minor##*.}"
	if [[ "$_minor_num" -gt 0 ]]; then
		local _prev_minor="$_major.$((_minor_num - 1))"
		local _prev_ver
		_prev_ver=$(fetch_latest_z_version "$_channel" "$_prev_minor" 2>/dev/null) || true
		if [[ -n "$_prev_ver" ]]; then
			local _pm="$(_ver_minor "$_prev_ver")"
			_extra+=("$_pm")
			_seen+="$_pm "
		fi
	fi

	# Upgrade targets from Cincinnati graph (e.g. 4.22 → 4.23, or 4.22 → 5.0)
	if type -t fetch_upgrade_targets &>/dev/null; then
		local _tgt_minor
		while IFS=$'\t' read -r _label _tgt_ver; do
			[[ -z "$_tgt_ver" ]] && continue
			_tgt_minor="$(_ver_minor "$_tgt_ver")"
			[[ "$_seen" == *" $_tgt_minor "* ]] && continue
			_seen+="$_tgt_minor "
			_extra+=("$_tgt_minor")
			aba_debug "Prefetching upgrade-target catalog: $_tgt_minor (from $_label $_tgt_ver)"
		done < <(fetch_upgrade_targets "$_ver" "$_channel" 2>/dev/null)
	fi

	# Fire off all extra catalog downloads (non-blocking via run_once)
	local _m
	for _m in "${_extra[@]}"; do
		download_all_catalogs "$_m"
	done
}

# --- ABA-facing cleanup ---
# Note: No automatic cleanup on Ctrl-C. Background tasks continue naturally.
# Use 'aba reset' to explicitly kill all background tasks and clean up.

# -----------------------------------------------------------------------------
# HTTP/HTTPS Probing
# -----------------------------------------------------------------------------

# Probe HTTP/HTTPS endpoint with sensible timeouts

# --- ISC operator-parsing helpers (DRY -- shared by mirror-status.sh, etc.) ---
#
# Parse operator names from an ImageSet Configuration YAML using yaml2json + jq.

# Usage: _isc_operator_list <isc-path>
# Prints: comma-separated sorted operator names (empty string if none)
_isc_operator_list() {
	local _isc="${1:?Usage: _isc_operator_list <isc-path>}"
	[ -f "$_isc" ] || return 0
	yaml2json < "$_isc" | \
		jq -r '[.mirror.operators[]?.packages[]?.name] | sort | join(",")' 2>/dev/null
}

# Usage: _isc_operator_count <isc-path>
# Prints: integer count of operators (0 if none, empty if file missing)
_isc_operator_count() {
	local _isc="${1:?Usage: _isc_operator_count <isc-path>}"
	[ -f "$_isc" ] || return 0
	yaml2json < "$_isc" | \
		jq -r '[.mirror.operators[]?.packages[]?.name] | length' 2>/dev/null || echo 0
}

_isc_additional_count() {
	local _isc="${1:?Usage: _isc_additional_count <isc-path>}"
	[ -f "$_isc" ] || { echo 0; return 0; }
	yaml2json < "$_isc" | \
		jq -r '[.mirror.additionalImages[]?.name] | length' 2>/dev/null || echo 0
}

# --- oc-mirror retry loop (shared by reg-save.sh, reg-sync.sh, reg-load.sh) ---
#
# Usage: _run_oc_mirror_with_retry <action> <try_tot> <oc_mirror_cmd>
#   action:    "save", "sync", or "load" (for log messages)
#   try_tot:   total attempts (1 = no retry)
#   oc_mirror_cmd: the oc-mirror command WITHOUT tuning flags (those are appended)
#
# Reads from environment: OC_MIRROR_PARALLEL_IMAGES, OC_MIRROR_IMAGE_TIMEOUT, OC_MIRROR_FLAGS
# Exits the calling script with 0 on success or 1 on failure.
_oc_mirror_decode_exit() {
	local code=$1
	local parts=""
	[ $(( code & 2 )) -ne 0 ] && parts="${parts}release "
	[ $(( code & 4 )) -ne 0 ] && parts="${parts}operator "
	[ $(( code & 8 )) -ne 0 ] && parts="${parts}additional-image "
	[ $(( code & 16 )) -ne 0 ] && parts="${parts}helm "
	if [ -n "$parts" ]; then
		echo "${parts% }"                              # trim trailing space
	elif [ "$code" -eq 1 ]; then
		echo "generic/pre-batch"
	else
		echo "unknown($code)"
	fi
}

# oc-mirror v2 binds its cache registry to TCP 55000. lsof is not installed
# on the bastion, so a leftover listener was invisible and every retry failed
# in the same second. ss is always present and shows the owning pid.
_oc_mirror_port_pids() {
	ss -H -ltnp 'sport = :55000' 2>/dev/null \
		| sed -n 's/.*pid=\([0-9][0-9]*\).*/\1/p' \
		| sort -u
}

# An interrupted copy can leave release-images/<repo>/<tag>/ with no index.json.
# The next oc-mirror stats that file and exits without downloading the blob again.
# Drop only those tag directories. A tag that already has index.json stays.
_oc_mirror_drop_incomplete_release() {
	local _root="data/working-dir/release-images"
	local _tag
	[ -d "$_root" ] || return 0
	while IFS= read -r -d '' _tag; do
		if [ ! -e "$_tag/index.json" ]; then
			aba_debug "Removing incomplete release image cache $_tag before retry"
			rm -rf "$_tag"
		fi
	done < <(find "$_root" -mindepth 2 -maxdepth 2 -type d -print0)
}

_run_oc_mirror_with_retry() {
	local action="$1"
	local try_tot="$2"
	local base_cmd="$3"

	local parallel_images="${OC_MIRROR_PARALLEL_IMAGES:-8}"
	local retry_delay=2
	local retry_times=2
	local image_timeout="${OC_MIRROR_IMAGE_TIMEOUT:-40m}"
	aba_debug "Initial tuning: parallel_images=$parallel_images retry_delay=$retry_delay retry_times=$retry_times image_timeout=$image_timeout"

	local try=1
	local failed=1
	local exit_history=""
	aba_debug "Starting retry loop: try_tot=$try_tot"

	# Pre-check: warn if port 55000 is already occupied (stale oc-mirror local registry)
	local _precheck_pid _precheck_first
	_precheck_pid=$(_oc_mirror_port_pids | paste -sd' ' -) || true
	if [ -n "$_precheck_pid" ]; then
		local _age_sec="" _age_str="unknown"
		_precheck_first=${_precheck_pid%% *}
		_age_sec=$(ps -o etimes= -p "$_precheck_first" 2>/dev/null | tr -d ' ') || true
		if [ -n "$_age_sec" ]; then
			local _m=$(( _age_sec / 60 )) _s=$(( _age_sec % 60 ))
			_age_str="${_m}m${_s}s"
		fi
		aba_warn "Port 55000 is already in use by PID $_precheck_pid (age: $_age_str)." \
			"A previous oc-mirror process may still be running or cleaning up." \
			"If this causes failures, kill it manually:  kill $_precheck_pid"
	fi

	while [ $try -le $try_tot ]; do
		[[ -f "$HOME/.aba/config" ]] && source "$HOME/.aba/config"
		aba_debug "Attempt $try/$try_tot: parallel_images=$parallel_images retry_delay=$retry_delay retry_times=$retry_times"

		# OKD sync needs the CI signature store. save/load add --remove-signatures.
		dist_prepare_oc_mirror
		local _dist_flags
		_dist_flags="$(dist_oc_mirror_flags "$action")"
		local cmd="$base_cmd --image-timeout $image_timeout --parallel-images $parallel_images --retry-delay ${retry_delay}s --retry-times $retry_times ${OC_MIRROR_FLAGS-} ${_dist_flags}"

		echo
		if [ $try -gt 1 ]; then
			aba_info "Attempt ($try/$try_tot). [timeout=${image_timeout}, parallel=${parallel_images}]"
		else
			aba_info -n "Attempt ($try/$try_tot) using oc-mirror $(oc_mirror_version)."
		[ $try_tot -le 1 ] && echo_white " Set number of retries with 'aba -d mirror $action --retry <count>'" || echo
		fi
		aba_info "Running: $cmd"

		aba_debug "Running oc-mirror $action"
		mkdir -p data
		aba_mirror_time_start
		( cd data && umask 0022 && eval "$cmd" )
		local ret=$?
		aba_debug "oc-mirror $action exit code: $ret"

		if [ $ret -eq 0 ]; then
			aba_mirror_time_stop "$action" || true
			aba_debug "$action completed successfully (ret=0)"
			failed=
			break
		fi

		# Decode the bitmask exit code for user feedback
		local decoded
		decoded=$(_oc_mirror_decode_exit $ret)
		exit_history="${exit_history:+$exit_history, }$ret"

		# Reduce parallelism and increase timeouts/retries on failure
		parallel_images=$(( parallel_images - 2 < 2 ? 2 : parallel_images - 2 ))
		retry_delay=$(( retry_delay + 2 > 10 ? 10 : retry_delay + 2 ))
		retry_times=$(( retry_times + 2 > 10 ? 10 : retry_times + 2 ))
		if [[ "$image_timeout" =~ ^([0-9]+)m$ ]]; then
			_tm=$(( ${BASH_REMATCH[1]} + 10 > 90 ? 90 : ${BASH_REMATCH[1]} + 10 ))
			image_timeout="${_tm}m"
		fi
		aba_debug "New tuning: parallel_images=$parallel_images retry_delay=$retry_delay retry_times=$retry_times image_timeout=$image_timeout"

		try=$(( try + 1 ))
		if [ $try -le $try_tot ]; then
			# Kill orphaned oc-mirror processes and free port 55000 (local registry).
			# oc-mirror panics can leave the child registry process alive.
			local _stale_pids
			_stale_pids=$(_oc_mirror_port_pids) || true
			if [ -n "$_stale_pids" ]; then
				aba_debug "Killing stale process(es) on port 55000: $_stale_pids"
				kill $_stale_pids 2>/dev/null || true
				sleep 1
			fi
			# Remove stale .history so oc-mirror re-processes all images from
			# scratch against the fresh (empty) internal registry.  Without this,
			# oc-mirror skips images it already recorded → "manifest unknown".
			if [ -d data/working-dir/.history ]; then
				aba_debug "Removing stale data/working-dir/.history before retry"
				rm -rf data/working-dir/.history
			fi
			# Same moment as .history: this attempt failed and another will run.
			# A successful oc-mirror never reaches here.
			_oc_mirror_drop_incomplete_release
			aba_warn "[ABA] oc-mirror $action failed (exit=$ret: $decoded) -- history: [$exit_history] ... Trying again." >&2
		fi
	done

	if [ "$failed" ]; then
		try=$(( try - 1 ))
		aba_warn -n "Image $action aborted ..." >&2
		[ $try_tot -gt 1 ] && echo_white " (after $try/$try_tot attempts, history: [$exit_history])" || echo
		aba_warn \
			"Check the output above for specific errors (auth, network, timeout). Resolve any issues and try again." \
			"View https://status.redhat.com/ for any current issues or planned maintenance." \
			"Tuning: see ~/.aba/config (image timeout, parallelism) or README.md 'Troubleshooting'."
		[ $try_tot -eq 1 ] && aba_warn "         Consider using the --retry option!" >&2

		return $ret
	fi

	echo
	local _past="${action}ed"; [ "$action" = "save" ] && _past="saved"
	aba_success -n "Images $_past successfully!"
	[ $try_tot -gt 1 ] && [ $try -gt 1 ] && echo_white " (after $try attempts!)" || echo

	# Backup cluster-resources after successful oc-mirror run (keep last 5)
	local _cr_dir="data/working-dir/cluster-resources"
	local _hist_dir="data/working-dir/.cluster-resources-history"
	if [ -d "$_cr_dir" ]; then
		local _ts; _ts=$(date '+%Y%m%d-%H%M%S')
		mkdir -p "$_hist_dir"
		cp -a "$_cr_dir" "$_hist_dir/${_ts}-${action}"
		# Prune oldest beyond 5
		ls -dt "$_hist_dir"/*/ 2>/dev/null | tail -n +6 | xargs rm -rf 2>/dev/null || true
		aba_debug "Backed up cluster-resources to $_hist_dir/${_ts}-${action}"
	fi

	# Accumulate signatures across syncs into an ABA-owned merged file.
	# oc-mirror regenerates signature-configmap.json from scratch each run,
	# dropping signatures for versions not in the current sync.
	local _sig_file="$_cr_dir/signature-configmap.json"
	local _merged_file="data/working-dir/signature-configmap-merged.json"
	if [ -s "$_sig_file" ]; then
		if [ -s "$_merged_file" ]; then
			jq -s '.[0].binaryData as $old |
				.[1] | .binaryData = ($old + .binaryData)' \
				"$_merged_file" "$_sig_file" > "${_merged_file}.tmp"

			local _new_count _merged_count
			_new_count=$(jq '.binaryData | length' "$_sig_file")
			_merged_count=$(jq '.binaryData | length' "${_merged_file}.tmp" 2>/dev/null) || _merged_count=0
			_merged_count=${_merged_count:-0}
			if [ "$_merged_count" -ge "$_new_count" ]; then
				mv "${_merged_file}.tmp" "$_merged_file"
				aba_debug "Merged signatures into $_merged_file ($_merged_count keys)"
			else
				rm -f "${_merged_file}.tmp"
				aba_warn "Signature merge validation failed (got $_merged_count keys, expected >= $_new_count). Removing merged file."
				rm -f "$_merged_file"
			fi
		else
			cp "$_sig_file" "$_merged_file"
			aba_debug "Seeded merged signature file: $_merged_file"
		fi
	fi

	return 0
}

# Usage: probe_host [--quick] [--any] <url> [description]
# Returns: 0 if reachable, 1 if not
#   --any:   accept any HTTP response (including 401); only fail on connection errors
#   --quick: short timeout, no retries (for interactive/TUI paths)
#
# Examples:
#   probe_host "https://api.openshift.com/"
#   probe_host --quick --any "https://registry:8443/v2/" "registry"
probe_host() {
	local _pf="-f" _connect_timeout=5 _max_time=15 _retry=2

	while true; do
		case "${1:-}" in
			--any)   _pf=""; shift ;;
			--quick) _connect_timeout=3; _max_time=5; _retry=0; shift ;;
			*)       break ;;
		esac
	done

	local url="$1"
	local desc="${2:-$url}"

	aba_debug "Probing $desc (timeout=${_connect_timeout}s, retries=$_retry)"

	# -k: skip TLS verification — probe_host checks unknown/untrusted hosts
	# (e.g. hairpin NAT diagnostics via localhost). Not used for primary verification.
	local _probe_err
	_probe_err=$(curl -s $_pf \
		--connect-timeout "$_connect_timeout" \
		--max-time "$_max_time" \
		--retry "$_retry" \
		-ILk \
		"$url" 2>&1 >/dev/null) && return 0

	aba_debug "probe_host failed for $desc: $_probe_err"
	return 1
}

# -----------------------------------------------------------------------------
# Validation Functions for TUI inputs
# -----------------------------------------------------------------------------

# Validate IPv4 address (allows leading zeros; prefer normalize_ipv4 before store)
# Usage: validate_ip "192.168.1.1" && echo "valid"
# Returns: 0 if valid, 1 if invalid
validate_ip() {
	normalize_ipv4 "$1" >/dev/null
}

# Validate comma-separated IP list
# Usage: validate_ip_list "8.8.8.8,1.1.1.1" && echo "valid"
# Returns: 0 if valid, 1 if invalid
validate_ip_list() {
	local ip_list="$1"
	local IFS=','
	local -a ips
	
	# Empty is invalid
	[[ -z "$ip_list" ]] && return 1
	
	# Split by comma
	read -ra ips <<< "$ip_list"
	
	# Validate each IP
	for ip in "${ips[@]}"; do
		# Trim whitespace
		ip="${ip##[[:space:]]}"
		ip="${ip%%[[:space:]]}"
		
		# Validate this IP
		validate_ip "$ip" || return 1
	done
	
	return 0
}

# Canonicalize CIDR: strip leading zeros in address and prefix (010.0.0.0/08 → 10.0.0.0/8).
# Prints normalized CIDR on stdout. Returns 0 if valid, 1 if invalid.
normalize_cidr() {
	local cidr="$1"
	local ip prefix nip npre
	[[ -z "$cidr" ]] && return 1
	[[ ! "$cidr" =~ ^[^/]+/[^/]+$ ]] && return 1
	ip="${cidr%/*}"
	prefix="${cidr#*/}"
	nip=$(normalize_ipv4 "$ip") || return 1
	npre=$(normalize_uint "$prefix") || return 1
	[[ -n "$npre" && "$npre" -ge 0 && "$npre" -le 32 ]] || return 1
	printf '%s\n' "$nip/$npre"
}

# Validate CIDR notation (IPv4 only)
# Usage: validate_cidr "10.0.0.0/24" && echo "valid"
# Returns: 0 if valid, 1 if invalid
validate_cidr() {
	normalize_cidr "$1" >/dev/null
}

# Validate pull secret by testing authentication with registry.redhat.io
# Usage: validate_pull_secret "/path/to/pull-secret.json" && echo "valid"
# Returns: 0 if valid, 1 if invalid
validate_pull_secret() {
	local pull_secret_file="$1"
	
	if [[ ! -f "$pull_secret_file" ]]; then
		echo_red "[ABA] Error: Pull secret file not found: $pull_secret_file" >&2
		return 1
	fi
	
	# Check that pull secret contains registry.redhat.io
	if ! jq -e '.auths["registry.redhat.io"]' "$pull_secret_file" >/dev/null 2>&1; then
		echo_red "[ABA] Error: No registry.redhat.io entry in pull secret" >&2
		return 1
	fi
	
	aba_debug "Validating pull secret by testing authentication with registry.redhat.io"
	
	# Use skopeo login --get-login to quickly test credentials (much faster than inspect)
	# This returns the username if auth succeeds, non-zero if auth fails
	local error_output
	
	error_output=$(skopeo login --authfile "$pull_secret_file" --get-login registry.redhat.io 2>&1)
	local rc=$?
	
	if [[ $rc -eq 0 ]]; then
		aba_success "Pull secret validated successfully"
		return 0
	else
		echo_red "[ABA] Error: Pull secret validation failed" >&2
		echo_red "[ABA]        Could not authenticate with registry.redhat.io" >&2
		
		# Parse common error messages
		if echo "$error_output" | grep -qi "unauthorized\|authentication\|credentials\|invalid"; then
			echo_red "[ABA]        Invalid credentials or expired token" >&2
		elif echo "$error_output" | grep -qi "no such host\|network\|connection"; then
			echo_red "[ABA]        Network/DNS issue (not a pull secret problem)" >&2
		fi
		
		return 1
	fi
}

# Validate domain name (basic validation)
# Usage: validate_domain "example.com" && echo "valid"
# Returns: 0 if valid, 1 if invalid
validate_domain() {
	local domain="$1"
	
	# Empty is invalid
	[[ -z "$domain" ]] && return 1
	
	# Must not start or end with dot or hyphen
	[[ "$domain" =~ ^[.-] || "$domain" =~ [.-]$ ]] && return 1
	
	# Must contain only valid characters (alphanumeric, dots, hyphens)
	[[ ! "$domain" =~ ^[a-zA-Z0-9.-]+$ ]] && return 1
	
	# Must not contain consecutive dots
	[[ "$domain" =~ \.\. ]] && return 1
	
	# Length check (1-253 chars for full domain)
	[[ ${#domain} -gt 253 ]] && return 1
	
	# Each label (part between dots) must be 1-63 chars and not start/end with hyphen
	local IFS='.'
	local -a labels
	read -ra labels <<< "$domain"
	
	for label in "${labels[@]}"; do
		# Length check
		[[ ${#label} -eq 0 || ${#label} -gt 63 ]] && return 1
		# Must not start or end with hyphen
		[[ "$label" =~ ^- || "$label" =~ -$ ]] && return 1
		# Must contain only alphanumeric and hyphens
		[[ ! "$label" =~ ^[a-zA-Z0-9-]+$ ]] && return 1
	done
	
	return 0
}

# Validate comma-separated list of NTP servers (IPs or hostnames)
# Usage: validate_ntp_servers "pool.ntp.org,time.google.com,192.168.1.1" && echo "valid"
# Returns: 0 if valid, 1 if invalid
validate_ntp_servers() {
	local server_list="$1"
	local IFS=','
	local -a servers
	
	# Empty is invalid
	[[ -z "$server_list" ]] && return 1
	
	# Split by comma
	read -ra servers <<< "$server_list"
	
	# Validate each server (must be valid IP OR valid domain/hostname)
	for server in "${servers[@]}"; do
		# Trim whitespace
		server="${server##[[:space:]]}"
		server="${server%%[[:space:]]}"
		
		# Try to validate as IP first, then as domain/hostname
		if ! validate_ip "$server" && ! validate_domain "$server"; then
			# Special case: single-label hostnames without dots are OK
			# (e.g., "ntp", "timeserver", "localhost")
			if [[ "$server" =~ ^[a-zA-Z0-9-]+$ ]] && [[ ! "$server" =~ ^- ]] && [[ ! "$server" =~ -$ ]] && [[ ${#server} -le 63 ]]; then
				continue  # Valid single-label hostname
			fi
			return 1  # Invalid
		fi
	done
	
	return 0
}


# ============================================
# CLI Tool Management Functions
# Centralized task IDs and installation logic
# ============================================

# Task IDs (single source of truth)
# Guard against re-declaration when include_all.sh is sourced multiple times
if [[ -z "${TASK_INST_OC_MIRROR+x}" ]]; then
	# Install task IDs (TASK_INST_* to distinguish from TASK_DL_* download tasks)
	readonly TASK_INST_OC_MIRROR="cli:install:oc-mirror"
	readonly TASK_INST_OC="cli:install:oc"
	readonly TASK_INST_OPENSHIFT_INSTALL="cli:install:openshift-install"
	readonly TASK_INST_GOVC="cli:install:govc"
	readonly TASK_INST_BUTANE="cli:install:butane"
	readonly TASK_INST_QUAY_REG="mirror:reg:install"

	# Download task IDs (TASK_DL_*)
	readonly TASK_DL_OC_MIRROR="cli:download:oc-mirror"
	readonly TASK_DL_GOVC="cli:download:govc"
	readonly TASK_DL_BUTANE="cli:download:butane"
	readonly TASK_DL_QUAY_REG="mirror:reg:download:quay"
	readonly TASK_DL_DOCKER_REG="mirror:reg:download:docker"
	readonly TASK_DL_OMR_REG="mirror:reg:download:omr"

	# Download commands (arrays)
	CMD_DL_OC=(make -sC "$ABA_ROOT/cli" download-oc)
	CMD_DL_OC_MIRROR=(make -sC "$ABA_ROOT/cli" download-oc-mirror)
	CMD_DL_OPENSHIFT_INSTALL=(make -sC "$ABA_ROOT/cli" download-openshift-install)
	CMD_DL_GOVC=(make -sC "$ABA_ROOT/cli" download-govc)
	CMD_DL_BUTANE=(make -sC "$ABA_ROOT/cli" download-butane)

	# Install commands (arrays) — plain make, no nesting
	CMD_INST_OC=(make -sC "$ABA_ROOT/cli" oc)
	CMD_INST_OC_MIRROR=(make -sC "$ABA_ROOT/cli" oc-mirror)
	CMD_INST_OPENSHIFT_INSTALL=(make -sC "$ABA_ROOT/cli" openshift-install)
	CMD_INST_GOVC=(make -sC "$ABA_ROOT/cli" govc)
	CMD_INST_BUTANE=(make -sC "$ABA_ROOT/cli" butane)

	# Mirror registry commands (arrays) — one command per vendor file (no races)
	# Callers run from the repo root or from inside a mirror dir, so pick the dir at run time.
	# A mirror -> . self-link used to do this, but it makes scp -r, WinSCP and cp -rL loop.
	_MIRROR_MAKE='d=mirror; grep -qs "^# Mirror Makefile" Makefile && d=.; exec make -sC "$d" "$@"'
	CMD_DL_QUAY_REG=(bash -c "$_MIRROR_MAKE" _ download-quay-tarball)
	CMD_DL_DOCKER_REG=(bash -c "$_MIRROR_MAKE" _ download-docker-image)
	CMD_DL_OMR_REG=(bash -c "$_MIRROR_MAKE" _ download-omr-image)
	CMD_INST_QUAY_REG=(bash -c "$_MIRROR_MAKE" _ mirror-registry)
fi

# Download task IDs -- version-dependent (functions, return full ID with version)
task_dl_oc()                { echo "cli:download:oc:${ocp_version:?ocp_version not set}"; }
task_dl_openshift_install() { echo "cli:download:openshift-install:${ocp_version:?ocp_version not set}"; }

# Start all CLI tarball downloads (parallel, non-blocking)
start_all_cli_downloads() {
	"$ABA_ROOT/scripts/cli-download-all.sh"
}

# Wait for all CLI tarball downloads to complete
wait_all_cli_downloads() {
	"$ABA_ROOT/scripts/cli-download-all.sh" --wait
}

# Ensure the mirror registry has sigstore writes enabled in registries.d.
# Without this, oc-mirror fails with "writing sigstore attachments is disabled"
# when loading or syncing images whose source had use-sigstore-attachments: true.
# Creates a per-mirror file so multiple mirrors each get their own entry.
ensure_sigstore_mirror_config() {
	local mirror_host_port="$1"
	local sigstore_dir="$HOME/.config/containers/registries.d"

	[ -f "$sigstore_dir/aba-sigstore.yaml" ] || return 0

	# Replace colon with dash for safe filename (e.g. "mirror.example.com:8443" → "mirror.example.com-8443")
	local safe_name="${mirror_host_port//:/-}"
	local mirror_file="$sigstore_dir/aba-sigstore-mirror-${safe_name}.yaml"

	mkdir -p "$sigstore_dir"
	printf 'docker:\n    %s:\n        use-sigstore-attachments: true\n' \
		"$mirror_host_port" > "$mirror_file"

	aba_debug "Sigstore mirror config: $mirror_file ($mirror_host_port)"
}

# Uninstall removes the exception written above. The registry is gone, so a
# later service on that host and port must not inherit sigstore writes.
# The Red Hat files and aba-sigstore.yaml are not this registry's.
drop_sigstore_mirror_config() {
	local mirror_host_port="$1"
	local sigstore_dir="$HOME/.config/containers/registries.d"
	local safe_name mirror_file

	case "$mirror_host_port" in
		*:*) ;;
		*) return 0 ;;
	esac
	safe_name="${mirror_host_port//:/-}"
	mirror_file="$sigstore_dir/aba-sigstore-mirror-${safe_name}.yaml"
	[ -f "$mirror_file" ] || return 0
	rm -f "$mirror_file"
	aba_debug "Removed sigstore mirror config: $mirror_file"
}

# Ensure oc-mirror is installed in ~/bin
ensure_oc_mirror() {
	command -v oc-mirror >/dev/null && return 0

	aba_debug "ensure_oc_mirror: downloading and installing oc-mirror"
	# Liberal bg kick-off (idempotent — fast no-op if already running/done)
	run_once -i "$TASK_DL_OC_MIRROR" -- "${CMD_DL_OC_MIRROR[@]}"
	# Targeted fg wait (no command — reloads from cmd.sh)
	run_once -q -w -i "$TASK_DL_OC_MIRROR"

	run_once -i "$TASK_INST_OC_MIRROR" -- "${CMD_INST_OC_MIRROR[@]}"
	run_once -w -m "Installing oc-mirror" -i "$TASK_INST_OC_MIRROR"
}

# Ensure oc CLI is installed in ~/bin
ensure_oc() {
	command -v oc >/dev/null && return 0

	if [[ -z "${ocp_version:-}" ]]; then
		aba_debug "ensure_oc: ocp_version not set, skipping"
		return 0
	fi
	local task_dl
	task_dl=$(task_dl_oc)
	# Liberal bg kick-off (idempotent)
	run_once -i "$task_dl" -- "${CMD_DL_OC[@]}"
	# Targeted fg wait
	run_once -q -w -i "$task_dl"

	run_once -i "$TASK_INST_OC" -- "${CMD_INST_OC[@]}"
	run_once -w -m "Installing oc" -i "$TASK_INST_OC"
}

# Ensure openshift-install is installed in ~/bin
ensure_openshift_install() {
	command -v openshift-install >/dev/null && return 0

	if [[ -z "${ocp_version:-}" ]]; then
		aba_debug "ensure_openshift_install: ocp_version not set, skipping"
		return 0
	fi
	local task_dl
	task_dl=$(task_dl_openshift_install)
	# Liberal bg kick-off (idempotent)
	run_once -i "$task_dl" -- "${CMD_DL_OPENSHIFT_INSTALL[@]}"
	# Targeted fg wait
	run_once -q -w -i "$task_dl"

	run_once -i "$TASK_INST_OPENSHIFT_INSTALL" -- "${CMD_INST_OPENSHIFT_INSTALL[@]}"
	run_once -w -m "Installing openshift-install" -i "$TASK_INST_OPENSHIFT_INSTALL"
}

# Check if the OCP release image is available in the mirror registry.
# Pure curl — no skopeo or openshift-install needed.
# Handles both Docker (Basic auth) and Quay (Bearer token exchange).
# Two-phase check (run in parallel for speed):
#   Phase 1: GET /v2/ — verifies connectivity + TLS + credentials
#   Phase 2: GET /v2/.../manifests/<tag> — verifies the release image exists
# Requires: ocp_version (from normalize-aba-conf)
# Requires: reg_host, reg_port, reg_path, regcreds_dir (from normalize-mirror-conf)
# Returns: 0 if available, 1 if not.
# Sets: _release_ver, _release_http_code, _release_check_err, _release_check_extra[], _registry_auth_ok
check_release_image() {
	local _vendor="${1:-}"
	local _tag
	_tag="$(dist_mirror_manifest_ref)" || return 1
	local _authfile="${regcreds_dir}/pull-secret-mirror.json"
	local _cacert="${regcreds_dir}/rootCA.pem"
	local _repo="${reg_path#/}/openshift/release-images"   # strip leading slash from registry path
	# The manifest verify asked for. Callers print this on success and on a miss.
	_release_repo="${_repo}:${_tag}"
	local _v2_url="https://$reg_host:$reg_port/v2/"
	local _manifest_url="https://$reg_host:$reg_port/v2/$_repo/manifests/$_tag"
	local _accept="Accept: application/vnd.oci.image.manifest.v1+json,application/vnd.docker.distribution.manifest.v2+json"

	_release_ver="$ocp_version"
	_release_http_code=""
	_release_check_err=""
	_release_check_extra=()
	_registry_auth_ok=false

	local _b64auth _userpass _curl_opts
	aba_debug "Running: jq -r '.auths[\"$reg_host:$reg_port\"].auth' $_authfile"
	_b64auth=$(jq -r ".auths[\"$reg_host:$reg_port\"].auth" "$_authfile" 2>/dev/null)

	# Guard: if pull secret has no entry for this hostname, fail fast with 401.
	# Without this, base64 -d of "null" produces garbage without a colon, causing
	# curl -u to prompt interactively for a password — hanging indefinitely (Bug #396).
	if [ -z "$_b64auth" ] || [ "$_b64auth" = "null" ]; then
		_release_http_code="401"
		_release_check_err="no credentials in pull secret for $reg_host:$reg_port"
		# Show what the pull secret actually contains to reveal hostname mismatches
		local _available_hosts
		_available_hosts=$(jq -r '.auths | keys[]' "$_authfile" 2>/dev/null | paste -sd ', ')
		if [ -n "$_available_hosts" ]; then
			_release_check_extra+=("Pull secret has credentials for: $_available_hosts")
			# Suggest fix if there's exactly one entry on the same port
			local _same_port
			_same_port=$(jq -r ".auths | keys[] | select(endswith(\":$reg_port\"))" "$_authfile" 2>/dev/null)
			if [ -n "$_same_port" ] && [ "$(echo "$_same_port" | wc -l)" -eq 1 ]; then
				_release_check_extra+=("Did you mean reg_host=${_same_port%:*} in mirror.conf?")  # strip :port
			fi
		fi
		_release_check_extra+=("Config: ${image_source:-mirror}/mirror.conf (reg_host=$reg_host)")
		_release_check_extra+=("Pull secret: ${regcreds_display:-$regcreds_dir}/pull-secret-mirror.json")
		return 1
	fi

	_userpass=$(echo "$_b64auth" | base64 -d)
	_curl_opts="--cacert $_cacert --connect-timeout 3 --max-time 10 --retry 1"

	local _td="$ABA_TMP/cri.$$"
	mkdir -p "$_td"

	# Vendor-aware auth: skip the wrong path when caller knows the vendor
	local _try_basic=true _try_bearer=true
	case "$_vendor" in
		docker)               _try_bearer=false ;;
		quay|*omr*)       _try_basic=false ;;
	esac

	local _p1_code="" _p2_code=""

	# --- Phase 1+2: Basic auth (parallel) — Docker/omr fast path ---
	if [ "$_try_basic" = "true" ]; then

	# --- Fire Phase 1 (/v2/) and Phase 2 (manifest) in parallel with Basic auth ---
	aba_debug "Parallel check: Phase 1 ($_v2_url) + Phase 2 ($_manifest_url)"

	curl -sS -o "$_td/p1.body" -w "%{http_code}" \
		$_curl_opts -H "Authorization: Basic $_b64auth" \
		"$_v2_url" 2>"$_td/p1.err" > "$_td/p1.code" &
	local _pid1=$!

	curl -sS -o "$_td/p2.body" -w "%{http_code}" \
		$_curl_opts -H "Authorization: Basic $_b64auth" \
		-H "$_accept" \
		"$_manifest_url" 2>"$_td/p2.err" > "$_td/p2.code" &
	local _pid2=$!

	wait "$_pid1" "$_pid2" 2>/dev/null || true

	_p1_code=$(cat "$_td/p1.code" 2>/dev/null)
	_p2_code=$(cat "$_td/p2.code" 2>/dev/null)

	aba_debug "Parallel Basic auth results: Phase 1=$_p1_code Phase 2=$_p2_code"

	# --- Fast path: Docker registry where Basic auth works for both ---
	if [ "$_p1_code" = "200" ]; then
		_registry_auth_ok=true
		if [ "$_p2_code" = "200" ]; then
			rm -rf "$_td"
			return 0
		fi
	fi

	fi  # _try_basic

	# --- Quay path: Bearer token exchange ---
	# When vendor is known (quay), skip Basic entirely and come straight here.
	# When vendor is unknown, enter only if Basic returned 401.
	# A successful token exchange proves credentials are valid (no separate /v2/ check needed).
	# Parse the service name from the actual WWW-Authenticate header — omr may
	# advertise a service without a port even when the registry runs on a non-standard
	# port (e.g. port-mapped containers).  Always hit the known-reachable registry
	# endpoint for the token exchange, not the realm URL (which may point to port 443).
	if [ "$_try_bearer" = "true" ] && { [ "$_try_basic" != "true" ] || [ "$_p1_code" = "401" ]; }; then
		local _bearer_svc _token_url _challenge_hdr _bearer_code
		# Probe /v2/ for the challenge header (also captures _p1_code when Basic was skipped)
		_bearer_code=$(curl -k -sS -D "$_td/bearer.headers" -o /dev/null -w "%{http_code}" \
			--connect-timeout 3 "$_v2_url" 2>/dev/null) || true
		[ -z "$_p1_code" ] && _p1_code="$_bearer_code"
		_challenge_hdr=$(cat "$_td/bearer.headers" 2>/dev/null)
		_bearer_svc=$(printf '%s\n' "$_challenge_hdr" | sed -n 's/.*service="\([^"]*\)".*/\1/p' | head -1)
		[ -z "$_bearer_svc" ] && _bearer_svc="$reg_host:$reg_port"
		_token_url="https://$reg_host:$reg_port/v2/auth?service=${_bearer_svc}&scope=repository:$_repo:pull"
		aba_debug "Bearer challenge: service=$_bearer_svc token_url=$_token_url"
		local _token
		_token=$(curl -s $_curl_opts \
			-u "$_userpass" \
			"$_token_url" 2>/dev/null \
			| jq -r '.token // empty' 2>/dev/null)

		if [ -n "$_token" ]; then
			_registry_auth_ok=true
			aba_debug "Bearer token obtained — credentials valid, checking manifest"
			aba_debug "Running: curl -sS -w %{http_code} $_curl_opts -H 'Authorization: Bearer <redacted>' -H '$_accept' $_manifest_url"
			_p2_code=$(curl -sS -o "$_td/p2.body" -w "%{http_code}" \
				$_curl_opts \
				-H "Authorization: Bearer $_token" \
				-H "$_accept" \
				"$_manifest_url" 2>"$_td/p2.err") || true

			aba_debug "Bearer manifest result: HTTP $_p2_code"
			if [ "$_p2_code" = "200" ]; then
				rm -rf "$_td"
				return 0
			fi
		fi
	fi

	# --- Failure: extract error details ---
	if [ "$_registry_auth_ok" = "false" ]; then
		# Phase 1 failed — report /v2/ error
		_release_http_code="${_p1_code:-000}"
		_release_check_err=$(cat "$_td/p1.err" 2>/dev/null)
		if [ -s "$_td/p1.body" ]; then
			local _body_err
			_body_err=$(jq -r '.errors[0].message // empty' "$_td/p1.body" 2>/dev/null)
			if [ -n "$_body_err" ]; then
				_release_check_err="$_body_err"
			elif [ "$_p1_code" != "000" ]; then
				_release_check_err=$(head -c 200 "$_td/p1.body")
			fi
		fi
	else
		# Phase 1 passed but Phase 2 failed — report manifest error
		_release_http_code="${_p2_code:-000}"
		_release_check_err=$(cat "$_td/p2.err" 2>/dev/null)
		if [ -s "$_td/p2.body" ]; then
			local _body_err
			_body_err=$(jq -r '.errors[0].message // empty' "$_td/p2.body" 2>/dev/null)
			if [ -n "$_body_err" ]; then
				_release_check_err="$_body_err"
			elif [ "$_p2_code" != "000" ]; then
				_release_check_err=$(head -c 200 "$_td/p2.body")
			fi
		fi
	fi

	rm -rf "$_td"
	aba_debug "FAILED: auth_ok=$_registry_auth_ok HTTP $_release_http_code — $_release_check_err"

	return 1
}

# =============================================================================
# Image Sets (curated additional images for operator sets)
# =============================================================================
_ABA_SCRIPTS="${_ABA_SCRIPTS:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}"
[[ -f "$_ABA_SCRIPTS/image-sets.sh" ]] && source "$_ABA_SCRIPTS/image-sets.sh"

# =============================================================================
# Additional Images (images.conf) — ADR-013
# =============================================================================
# Plain-text image lists merged into the ISC additionalImages section.
# Two files: images.conf (repo-wide, next to aba.conf) and mirror/images.conf (per-mirror).
# See: devel/adr/013-additional-images-conf.md

# Read one images.conf file: strip comments, blank lines, leading/trailing whitespace.
# Returns one image ref per line on stdout.  Returns 1 if file does not exist.
_read_images_conf() {
	local file="$1"
	[ -f "$file" ] || return 1
	sed -e 's/#.*//' -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' -e '/^$/d' "$file"
}

# Resolve the images.conf path for the current context.
# With -d <dir>: returns <dir>/images.conf (per-mirror file).
# Without -d:    returns images.conf (repo-wide, next to aba.conf).
_images_conf_path() {
	local dir="${1:-}"
	if [ -n "$dir" ]; then
		echo "$dir/images.conf"
	else
		echo "images.conf"
	fi
}

# Merge repo-wide + per-mirror images.conf, deduplicate, output JSON array for j2.
# Each element: {"name":"<image-ref>","source":"<origin>"}
# Source is "images.conf", "mirror/images.conf", or "both".
# Stdout: JSON array (empty [] if no images).
# Usage: json_additional_images=$(_merge_images_conf [mirror-dir])
_merge_images_conf() {
	local mirror_dir="${1:-.}"

	# Locate repo-wide images.conf (next to the real aba.conf, not a symlink)
	local repo_file=""
	local _aba_dir=""
	if [ -f "aba.conf" ] && [ ! -L "aba.conf" ]; then
		_aba_dir="."
	elif [ -f "../aba.conf" ] && [ ! -L "../aba.conf" ]; then
		_aba_dir=".."
	fi
	[ -n "$_aba_dir" ] && [ -f "$_aba_dir/images.conf" ] && repo_file="$_aba_dir/images.conf"

	# Per-mirror images.conf
	local mirror_file="$mirror_dir/images.conf"

	# Don't read the same file twice (happens when mirror_dir=. at repo root)
	if [ -n "$repo_file" ] && [ -f "$mirror_file" ] && \
	   [ "$(readlink -f "$repo_file")" = "$(readlink -f "$mirror_file")" ]; then
		mirror_file=""
	fi

	declare -A _seen_images
	declare -A _image_source
	local _ordered_images=()

	# Read repo-wide file
	local _line
	if [ -n "$repo_file" ]; then
		while IFS= read -r _line; do
			if [ -z "${_seen_images[$_line]+x}" ]; then
				_seen_images["$_line"]=1
				_image_source["$_line"]="images.conf"
				_ordered_images+=("$_line")
			fi
		done < <(_read_images_conf "$repo_file" 2>/dev/null || true)
	fi

	# Read per-mirror file
	if [ -n "$mirror_file" ]; then
		while IFS= read -r _line; do
			if [ -z "${_seen_images[$_line]+x}" ]; then
				_seen_images["$_line"]=1
				_image_source["$_line"]="$(basename "$mirror_dir")/images.conf"
				_ordered_images+=("$_line")
			else
				# Already seen from repo file — mark as "both"
				_image_source["$_line"]="both"
			fi
		done < <(_read_images_conf "$mirror_file" 2>/dev/null || true)
	fi

	# Build JSON array
	if [ ${#_ordered_images[@]} -eq 0 ]; then
		echo '[]'
		return 0
	fi

	local _json="["
	local _first=true
	for _img in "${_ordered_images[@]}"; do
		$_first || _json+=","
		_json+='{"name":"'"$_img"'","source":"'"${_image_source[$_img]}"'"}'
		_first=false
	done
	_json+="]"
	echo "$_json"
}

# =============================================================================
# Background task wrappers (for TUI and CLI callers)
# =============================================================================
# These wrap run_once() so callers don't need to know task IDs or flags.

# --- Mirror check-image (release image present in registry?) ---

# Start check-image in background (non-blocking)
aba_mirror_verify_start() {
	# A named mirror directory is already the work dir. Anywhere else, the
	# repo root is ABA_ROOT and the mirror directory is the one named mirror.
	run_once -i "aba:mirror:check-image" -- bash -lc "if ! grep -qs '^# Mirror Makefile' Makefile 2>/dev/null; then cd '${ABA_ROOT:-.}' || exit 1; fi; $_MIRROR_MAKE" _ check-image
}

# Re-trigger after sync/load (invalidate old result, start fresh check)
aba_mirror_verify_refresh() {
	run_once -r -i "aba:mirror:check-image" 2>/dev/null || true
	aba_mirror_verify_start
}

# Wait for check-image to complete (blocking). For use after sync/load/install.
# Uses -S (skip validation) because _invalidate_mirror_cache already started a
# fresh check — re-running it would add a redundant 4-5s delay.
aba_mirror_verify_wait() {
	run_once -q -w -S -i "aba:mirror:check-image" 2>/dev/null || true
}

# Get cached exit code (non-blocking, for menu rendering). Echoes exit code.
aba_mirror_verify_exit() {
	run_once -E -i "aba:mirror:check-image" 2>/dev/null
}

# --- Mirror runtime state (reg_state + release image — replaces check-image) ---

# Start runtime check in background (non-blocking)
aba_mirror_runtime_start() {
	run_once -i "aba:mirror:runtime" -- \
		bash -lc "cd '$ABA_ROOT/mirror' && '$ABA_ROOT/scripts/mirror-status.sh' --runtime"
}

# Reset + restart (after state-changing operations)
aba_mirror_runtime_refresh() {
	run_once -r -i "aba:mirror:runtime" 2>/dev/null || true
	aba_mirror_runtime_start
}

# Wait for completion (blocking)
aba_mirror_runtime_wait() {
	run_once -q -w -S -i "aba:mirror:runtime" 2>/dev/null || true
}

# Read cached stdout (non-blocking). Returns key=value lines.
aba_mirror_runtime_read() {
	run_once -o -i "aba:mirror:runtime" 2>/dev/null || true
}

# --- Internet connectivity ---

# Start internet check in background (non-blocking)
aba_inet_check_start() {
	run_once -i "aba:check:internet" -- \
		bash -lc "source '$ABA_ROOT/scripts/include_all.sh' && check_internet_connectivity aba quiet"
}

# Wait for internet check result (blocking)
aba_inet_check_wait() {
	run_once -q -w -i "aba:check:internet" 2>/dev/null || true
}

# Wait and return success/failure (for mode detection)
aba_inet_check_wait_status() {
	run_once -q -w -S -i "aba:check:internet" 2>/dev/null || true
}

# Reset cached internet check (use at TUI startup to force a fresh probe)
aba_inet_check_reset() {
	run_once -r -i "aba:check:internet"
	# Also reset per-site caches (300s TTL) so a fresh probe doesn't reuse stale failures
	run_once -r -i "aba:check:api.openshift.com" 2>/dev/null || true
	run_once -r -i "aba:check:mirror.openshift.com" 2>/dev/null || true
	run_once -r -i "aba:check:registry.redhat.io" 2>/dev/null || true
}

# Re-check internet with TTL cache (returns cached result within TTL seconds)
aba_inet_check_cached() {
	local ttl="${1:-30}"
	run_once -i "aba:check:internet" -t "$ttl" -- \
		bash -lc "source '$ABA_ROOT/scripts/include_all.sh' && check_internet_connectivity aba quiet" 2>/dev/null
	# If no result exists yet (first call or after TTL expiry), wait for the check to complete.
	# Uses -S: TTL already ensures freshness — self-healing validation is redundant here.
	if ! run_once -p -i "aba:check:internet" 2>/dev/null; then
		run_once -q -w -S -i "aba:check:internet" 2>/dev/null || true
	fi
	run_once -E -i "aba:check:internet" 2>/dev/null | grep -q '^0$'
}

# --- OCP version fetch ---

# Start tip fetches for one channel (idempotent; -t refreshes after ABA_CACHE_TTL).
# Single cmd string for all callers — avoids run_once cmd.sh drift (ADR 008).
aba_version_fetch_channel() {
	local _ch="${1:-stable}"
	local _ttl
	_ttl="$(_ocp_version_ttl)"
	run_once -i "ocp:${_ch}:latest_version"          -t "$_ttl" -- bash -lc "source '$ABA_ROOT/scripts/include_all.sh'; trap - ERR; fetch_latest_version $_ch"
	run_once -i "ocp:${_ch}:latest_version_previous" -t "$_ttl" -- bash -lc "source '$ABA_ROOT/scripts/include_all.sh'; trap - ERR; fetch_previous_version $_ch"
	run_once -i "ocp:${_ch}:latest_version_older"    -t "$_ttl" -- bash -lc "source '$ABA_ROOT/scripts/include_all.sh'; trap - ERR; fetch_older_version $_ch"
}

# Start version fetches for all channels in background (non-blocking).
# Stable/stable-channel graph data is warmed early; prefetch uses fetch_latest_z_version
# (shared Cincinnati cache via _fetch_graph_cached) when aba.conf has no ocp_version yet.
aba_version_fetch_start() {
	local _ch
	for _ch in stable fast candidate; do
		aba_version_fetch_channel "$_ch"
	done
}

# Wait for tip tasks for one channel. Extra run_once flags (e.g. -S) go after channel.
# Latest + Previous are required; Older is best-effort.
# Returns 1 if latest or previous wait fails.
aba_version_fetch_wait() {
	local _ch="${1:-stable}"
	local _ttl rc=0
	shift || true
	_ttl="$(_ocp_version_ttl)"
	run_once -q -w "$@" -i "ocp:${_ch}:latest_version" -t "$_ttl" || rc=1
	run_once -q -w "$@" -i "ocp:${_ch}:latest_version_previous" -t "$_ttl" || rc=1
	run_once -q -w "$@" -i "ocp:${_ch}:latest_version_older" -t "$_ttl" || true
	return "$rc"
}

# --- ISC helpers ---

# Where the ImageSet file lives from this working directory.
# Make runs inside the mirror, so the file is data/imageset-config.yaml.
# aba from the repo root still has it under mirror/data/.
_aba_isc_file() {
	if [ -s Makefile ] && grep -q "Mirror Makefile" Makefile; then
		printf '%s\n' "data/imageset-config.yaml"
	else
		printf '%s\n' "$ABA_ROOT/mirror/data/imageset-config.yaml"
	fi
}

# Returns 0 when the caller owns the ImageSet file.
# ABA touches .created after every generation. A non-empty file with no
# .created was placed by the caller. Treating that as "not generated yet"
# would make the next save overwrite it.
# A file strictly newer than .created was edited after that generation.
# Equal timestamps are not an edit. s390x can leave them equal, and those
# must still regenerate.
aba_isc_is_user_managed() {
	local _isc="${1:-mirror/data/imageset-config.yaml}"
	local _created="${_isc%/*}/.created"
	[[ -s "$_isc" && ! -f "$_created" ]] && return 0
	[[ -f "$_isc" && -f "$_created" && "$_isc" -nt "$_created" ]]
}

# Copy a caller-owned ImageSet file into place.
# .created is stamped in the past so the archive stores the same pair a hand-edit would.
aba_isc_install_user_file() {
	local src="$1" dest dir
	[ -s "$src" ] || aba_abort "file not found or empty: $src"
	# jq exits 0 when its input is empty, so a failed parse must be checked on its own.
	local json
	json=$(yaml2json < "$src") || aba_abort "Image set file is not YAML: $src"
	printf '%s\n' "$json" | jq -e '.mirror | type == "object"' >/dev/null \
		|| aba_abort "Image set file has no mirror: key: $src"
	dest="$(_aba_isc_file)"
	dir=$(dirname "$dest")
	mkdir -p "$dir"
	cp "$src" "$dest"
	touch -d '2000-01-01' "$dir/.created"
	touch "$dest"
}

# --- ISC generation ---

# Start ISC generation in background (non-blocking)
# Uses make directly to avoid aba.sh's CLI download side-effects (SIGPIPE race condition)
aba_isconf_generate_start() {
	run_once -i "aba:isconf:generate" -- \
		make -sC "$ABA_ROOT/mirror" isconf
}

# --- Podman preflight (TUI background check) ---

# Fire a lightweight podman pull in the background to verify the podman stack:
# podman binary, rootless subuid/subgid, network, DNS.
# Uses a public image (no pull secret needed) so the check can run early.
# TTL-cached: re-checks every 2 hours.
aba_podman_check_start() {
	run_once -i "aba:preflight:podman" -t 7200 -- \
		bash -c 'podman rmi -f quay.io/podman/hello &>/dev/null; podman pull quay.io/podman/hello'
}

# Wait for the podman preflight result.  Sets PODMAN_CHECK_ERROR on failure.
# Returns 0=ok, 1=failed.
aba_podman_check_wait() {
	if ! run_once -q -w -S -i "aba:preflight:podman" 2>/dev/null; then
		PODMAN_CHECK_ERROR=$(get_task_error "aba:preflight:podman" 2>/dev/null)
		return 1
	fi
	return 0
}

# --- Cleanup ---

# Clean up failed/stale run_once tasks
aba_bg_cleanup() {
	run_once -F 2>/dev/null || true
}

# Ensure govc is installed in ~/bin (VMware only)
ensure_govc() {
	command -v govc >/dev/null && return 0

	[ -z "${platform:-}" ] && source <(normalize-aba-conf)
	if [ "${platform:-}" != "vmw" ]; then
		aba_debug "ensure_govc: skipping (platform=${platform:-unset}, not vmw)"
		return 0
	fi

	aba_debug "ensure_govc: downloading and installing govc"
	# Liberal bg kick-off (idempotent)
	run_once -i "$TASK_DL_GOVC" -- "${CMD_DL_GOVC[@]}"
	# Targeted fg wait
	run_once -q -w -i "$TASK_DL_GOVC"

	run_once -i "$TASK_INST_GOVC" -- "${CMD_INST_GOVC[@]}"
	run_once -w -m "Installing govc" -i "$TASK_INST_GOVC"
}

ensure_vmware_conf() {
	local cluster_dir="${1:?usage: ensure_vmware_conf <cluster-dir>}"
	# The cluster Makefile builds $(ABA_ROOT)/vmware.conf by calling this.
	# make must run at the repo, or the cluster vmw target calls this again
	# until the shell is killed. A file already in the cluster directory is
	# an override and is not replaced. No symlink is created.
	aba_debug "ensure_vmware_conf: repo file, cluster dir $cluster_dir"
	cd "$ABA_ROOT" || return 1
	if [ -f vmware.conf ]; then
		echo "[ABA] vmware.conf initialized"
		return 0
	fi
		ensure_govc
		make -s vmw
	[ -f vmware.conf ]
}

ensure_virsh() {
	install_rpms libvirt-client virt-install
}

# Ensure butane is installed in ~/bin
ensure_butane() {
	command -v butane >/dev/null && return 0

	aba_debug "ensure_butane: downloading and installing butane"
	# Liberal bg kick-off (idempotent)
	run_once -i "$TASK_DL_BUTANE" -- "${CMD_DL_BUTANE[@]}"
	# Targeted fg wait
	run_once -q -w -i "$TASK_DL_BUTANE"

	run_once -i "$TASK_INST_BUTANE" -- "${CMD_INST_BUTANE[@]}"
	run_once -w -m "Installing butane" -i "$TASK_INST_BUTANE"
}

# A cached mirror-registry 3.0.0 tarball must be removed before run_once
# treats the quay download as finished. The Make target no-ops unless
# reg_vendor=quay.
_quay_refresh_pinned_tarball() {
	bash -c "$_MIRROR_MAKE" _ quay-tarball-pin
}

# Ensure mirror-registry (Quay) is installed (extracted)
# Wait: aba.sh starts $TASK_INST_QUAY_REG and $TASK_DL_QUAY_REG in background
ensure_quay_registry() {
	aba_debug "ensure_quay_registry: installing mirror-registry"
	_quay_refresh_pinned_tarball
	run_once -i "$TASK_DL_QUAY_REG" -- "${CMD_DL_QUAY_REG[@]}"
	run_once -q -w -i "$TASK_DL_QUAY_REG"

	run_once -i "$TASK_INST_QUAY_REG" -- "${CMD_INST_QUAY_REG[@]}"
	run_once -w -m "Installing mirror-registry binary" -i "$TASK_INST_QUAY_REG"
}

# Start all registry vendor downloads in background (non-blocking)
# Used by: aba.sh pre-fetch, tui-direct.sh early download
start_all_registry_downloads() {
	_quay_refresh_pinned_tarball
	run_once -i "$TASK_DL_QUAY_REG" -- "${CMD_DL_QUAY_REG[@]}"
	run_once -i "$TASK_DL_DOCKER_REG" -- "${CMD_DL_DOCKER_REG[@]}"
	run_once -i "$TASK_DL_OMR_REG" -- "${CMD_DL_OMR_REG[@]}"
}

# Wait for all registry vendor downloads to complete (blocking)
# Returns non-zero if any download failed
# Used by: TUI _ensure_offline_prereqs, anywhere that needs all vendor binaries ready
wait_all_registry_downloads() {
	local _failed=false
	run_once -q -w -i "$TASK_DL_QUAY_REG" -- "${CMD_DL_QUAY_REG[@]}" || _failed=true
	run_once -q -w -i "$TASK_DL_DOCKER_REG" -- "${CMD_DL_DOCKER_REG[@]}" || _failed=true
	run_once -q -w -i "$TASK_DL_OMR_REG" -- "${CMD_DL_OMR_REG[@]}" || _failed=true
	[[ "$_failed" == "false" ]]
}

# Check if all registry vendor downloads are already complete (non-blocking peek)
# Returns 0 if all done, 1 if any pending
registry_downloads_ready() {
	run_once -p -i "$TASK_DL_QUAY_REG" 2>/dev/null &&
	run_once -p -i "$TASK_DL_DOCKER_REG" 2>/dev/null &&
	run_once -p -i "$TASK_DL_OMR_REG" 2>/dev/null
}

# Get error output from a task (helper for error messages)
get_task_error() {
	local task_id="$1"
	run_once -e -i "$task_id"
}

# Check if running from an ABA bundle (disconnected/DISCO environment).
# The .bundle flag file is created by backup.sh when building the archive.
# Returns: 0 if in bundle mode, 1 otherwise.
is_bundle_mode() {
	# The flag lives at the repo root. A copied tree with no root found
	# still has it in the current directory.
	if [ -n "${ABA_ROOT:-}" ] && [ -f "$ABA_ROOT/.bundle" ]; then
		return 0
	fi
	[ -f .bundle ]
}

# Download optional convenience CLIs (virtctl, kn, tkn, helm, opm, argocd, roxctl).
# Not required by ABA — warn-and-continue so a flake never fails bundle/save.
# Usage: cli_download_extra_clis           # start (non-blocking)
#        cli_download_extra_clis --wait    # wait for completion
#        cli_download_extra_clis --reset   # reset task state
cli_download_extra_clis() {
	local _mode="${1:-}"
	local _dl="$ABA_ROOT/scripts/cli-download-all.sh"

	# Soft-fail in Make recipes: skip missing extras instead of aborting bundle/save.
	# Direct "aba -d cli download-extra-clis" leaves SOFT_EXTRA unset → hard fail.
	export SOFT_EXTRA=1

	case "$_mode" in
		--wait)
			if ! "$_dl" --wait --extra; then
				aba_warn "Optional extra CLI download failed — continuing (not required by ABA)." \
					"You can retry with: aba -d cli download-extra-clis"
			fi
			;;
		--reset)
			"$_dl" --reset --extra 2>/dev/null || true
			;;
		*)
			"$_dl" --extra 2>/dev/null || \
				aba_warn "Optional extra CLI download start failed — continuing (not required by ABA)."
			;;
	esac
	return 0
}

# Check internet connectivity to required sites
# Usage: check_internet_connectivity <prefix> [quiet]
#   prefix: Task ID prefix (e.g., "aba" for shared CLI/TUI probes)
#   quiet:  If "true", suppress checking message (default: false)
# Returns: 0 if all sites accessible, 1 if any failed
# Sets global variables: FAILED_SITES, ERROR_DETAILS (for caller to handle)
check_internet_connectivity() {
	local prefix="$1"
	local quiet="${2:-false}"
	local site err_msg

	# quiet is accepted so existing callers keep their argument.
	# The sites come from the loaded distribution file.
	: "$quiet"

	# Start: one probe per site, in parallel (5-min TTL). Wait: loop below.
	for site in $(dist_probe_sites); do
		run_once -t 300 -i "${prefix}:check:${site}" -- curl -sL --head --connect-timeout 8 --max-time 15 "https://${site}/"
	done

	FAILED_SITES=""
	ERROR_DETAILS=""
	for site in $(dist_probe_sites); do
		if ! run_once -w -q -S -i "${prefix}:check:${site}"; then
		[[ -n "$FAILED_SITES" ]] && FAILED_SITES="$FAILED_SITES, "
			FAILED_SITES="${FAILED_SITES}${site}"
			err_msg=$(run_once -e -i "${prefix}:check:${site}" | head -1)
		[[ -z "$err_msg" ]] && err_msg="Connection failed"
			[[ -n "$ERROR_DETAILS" ]] && ERROR_DETAILS="$ERROR_DETAILS"$'\n'
			ERROR_DETAILS="${ERROR_DETAILS}  ${site}: $err_msg"
		fi
	done

	[[ -z "$FAILED_SITES" ]] && return 0 || return 1
}

# Pre-flight check for commands that require internet + pull secret (save, sync).
# Checks both conditions and reports ALL issues at once so the user can fix everything in one pass.
# Usage: require_internet_and_pull_secret [fallback_pull_secret]
# Requires: $pull_secret_file set (from normalize-aba-conf)
# Args:     $1 (optional) — fallback pull secret path (e.g. mirror-specific pull secret for sync)
require_internet_and_pull_secret() {
	local fallback_ps="${1:-}"
	local errors=()
	local has_internet=true

	# Reachability gate for the registry save/sync pull from. One short curl.
	# --retry 2 is curl's own retry for a timeout, not the oc-mirror --retry count.
	# -sS keeps curl's error for the abort. HTTP 401 means the host answered.
	local _inet_err _probe
	_probe="$(dist_quick_probe_host)"
	if ! _inet_err=$(curl -sS -ILk --connect-timeout 5 --max-time 10 --retry 2 \
		"https://${_probe}/v2/" 2>&1 >/dev/null); then
		has_internet=false
		_inet_err="${_inet_err//$'\n'/ }"
		errors+=("No internet access (cannot reach ${_probe}: ${_inet_err:-curl failed})")
	fi

	# Check pull secret (global, then fallback). OKD without operators needs none.
	local _ps_reg
	_ps_reg="$(dist_pull_secret_registry)"
	if [ -s "$pull_secret_file" ]; then
		# An empty registry name would make grep match every file.
		if dist_pull_secret_required && [ -n "$_ps_reg" ] && ! grep -q "$_ps_reg" "$pull_secret_file"; then
			errors+=("Pull secret at $pull_secret_file does not contain ${_ps_reg} credentials")
		elif ! jq empty "$pull_secret_file" 2>/dev/null; then
			errors+=("Pull secret at $pull_secret_file has invalid JSON syntax")
		fi
	elif [ -n "$fallback_ps" ] && [ -s "$fallback_ps" ]; then
		aba_debug "Global pull secret not found; using fallback: $fallback_ps"
	elif dist_pull_secret_required; then
		errors+=("Pull secret not found at $pull_secret_file")
	fi

	# All good
	[ ${#errors[@]} -eq 0 ] && return 0

	# Report all issues
	if [ ${#errors[@]} -eq 1 ]; then
		if [ "$has_internet" = "false" ]; then
			aba_abort "${errors[0]}" \
				"The 'save' and 'sync' commands require a connected host with internet access."
		else
			aba_abort "${errors[0]}" \
				"Fetch your pull secret from https://console.redhat.com/openshift/downloads#tool-pull-secret (select 'Tokens' in the pull-down)" \
				"and save it to $pull_secret_file"
		fi
	else
		aba_abort "Cannot proceed — the following issues must be resolved:" \
			"  1. ${errors[0]}" \
			"  2. ${errors[1]}" \
			"" \
			"The 'save' and 'sync' commands require a connected host with internet access." \
			"Fetch your pull secret from https://console.redhat.com/openshift/downloads#tool-pull-secret (select 'Tokens' in the pull-down)" \
			"and save it to $pull_secret_file"
	fi
}

# Distribution file. Loaded last so ocp_major_of, _is_version_string and
# ABA_GRAPH_API already exist.
source "$ABA_ROOT/scripts/dist.sh"

# Public names. The loaded distribution file supplies the body. The
# OpenShift bodies are the _ocp_* functions above. OKD does not use the CDN.
fetch_latest_minor_version() { dist_fetch_latest_minor_version "$@"; }
fetch_all_versions() { dist_fetch_all_versions "$@"; }
fetch_latest_version() { dist_fetch_latest_version "$@"; }
fetch_latest_z_version() { dist_fetch_latest_z_version "$@"; }
fetch_previous_version() { dist_fetch_previous_version "$@"; }
fetch_older_version() { dist_fetch_older_version "$@"; }
verify_release_version_exists() {
	# The caller already named the version. Do not fetch the graph to prove it.
	aba_isc_is_user_managed "$(_aba_isc_file)" && return 0
	dist_verify_release "$@"
}

# aba.sh sets _ABA_DIST_HOLD when aba.conf does not exist yet. It writes
# the key, then calls dist_load itself. Every other source loads now.
if [ -z "${_ABA_DIST_HOLD:-}" ]; then
	dist_load
fi
