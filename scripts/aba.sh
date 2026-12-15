#!/bin/bash
# Start here, run this script to get going!
#
# =============================================================================
# ABA Architecture: Connected -> Bundle -> Disconnected
# =============================================================================
# ABA always starts on a CONNECTED workstation with internet access.
# It downloads all required artifacts: CLI tools, container images,
# mirror registry installers, and operator catalogs.
#
# These are packaged into an "ABA Bundle" (via 'aba bundle' or 'aba tar')
# which is transferred into a FULLY DISCONNECTED environment (the "DISCO").
#
# The disconnected bastion has NO INTERNET by design.
# ALL dependencies must already be inside the ABA bundle/repo.
# If an artifact is missing in the disconnected environment, the bundle
# creation failed -- it is never acceptable to reach the internet from there.
#
# See: https://developers.redhat.com/articles/2025/10/14/simplify-openshift-installation-air-gapped-environments
# =============================================================================

# Semantic version (updated by build/release.sh at release time)
ABA_VERSION=1.5.0

# Build timestamp (updated by build/pre-commit-checks.sh)
ABA_BUILD=20261213185747

# Sanity check version and build timestamp at startup
# FIXME: Can only use 'echo' here since can't locate the include_all.sh file yet
echo -n "$ABA_VERSION" | grep -qE "^[0-9]+\.[0-9]+\.[0-9]+" || { echo "ABA_VERSION in $0 is corrupt [$ABA_VERSION]! Must be semver (e.g. 1.1.0). Fix and try again." >&2 && exit 1; }
echo -n $ABA_BUILD | grep -qE "^[0-9]{14}$" || { echo "ABA_BUILD in $0 is incorrect [$ABA_BUILD]! Fix the format to YYYYMMDDhhmmss and try again!" >&2 && exit 1; }

# Map uname -m to OpenShift architecture names (s390x/ppc64le stay as-is)
ARCH=$(uname -m)
[ "$ARCH" = "aarch64" ] && export ARCH=arm64  # ARM
[ "$ARCH" = "x86_64" ] && export ARCH=amd64   # Intel

uname -o | grep -q "^Darwin$" && echo "Run aba on RHEL, Fedora or even in a CentOS Stream container. Most tested is RHEL 9 (no oc-mirror for Mac OS!)." >&2 && exit 1

# --aba-version, version, and -v/--version with no value. A value after
# -v/--version is the OpenShift release and is parsed later.
_aba_print_version() {
	local ver git_branch git_commit
	ver=$(cat "$(dirname "$(readlink -f "$0")")/../VERSION" 2>/dev/null)
	echo "aba${ver:+ v$ver} version $ABA_VERSION (build $ABA_BUILD)"
	git_branch=$(git branch --show-current 2>/dev/null)
	git_commit=$(git rev-parse --short HEAD 2>/dev/null)
	[ "$git_branch" -a "$git_commit" ] && echo "Git: $git_branch @ $git_commit"
	exit 0
}
if [ "$1" = "--aba-version" -o "$1" = "version" ] || { [ $# -eq 1 ] && [ "$1" = "-v" -o "$1" = "--version" ]; }; then
	_aba_print_version
fi

SUDO=
which sudo 2>/dev/null >&2 && SUDO=sudo

# Warn once per session (resets on reboot) if passwordless sudo is not available
_sudo_warn="/tmp/.aba-${USER:-$(id -un)}/.sudo-warned"
if [ "$SUDO" ] && ! sudo -n true 2>/dev/null && [ ! -f "$_sudo_warn" ]; then
	echo "Warning: Passwordless sudo not configured. For best results, configure passwordless sudo (recommended) or run as root. With password-based sudo you may be prompted repeatedly." >&2
	mkdir -p "$(dirname "$_sudo_warn")"
	touch "$_sudo_warn"
fi

WORK_DIR=$PWD # Remember so can change config file here 


# Pre-process ALL arguments to extract --dir/-d (first only), --debug/-D, and
# --distribution (anywhere). The distribution has to be known before --version.
# This scans through all arguments and filters out these special options
new_args=()           # Array to collect arguments we want to keep
dir_already_set=false # Only process first --dir/-d
_CLI_CLUSTER_NAME=""  # Extracted from --name/-n for flag handlers
_CLI_DISTRIBUTION="" # Extracted from --distribution, applied after aba.conf is loaded
_CLI_DISTRIBUTION_SET="" # 1 when the flag was present, even if its value was missing
_CLI_IMAGESET="" # Extracted from --imageset-import, installed before -v starts any fetch
_CLI_ORIG_PWD=$PWD
i=1

while [ $i -le $# ]; do
	arg="${!i}"  # Get the i-th argument (indirect expansion: if i=1, get $1)

	case "$arg" in
		--dir|-d)
			if [ "$dir_already_set" = false ]; then
				dir_already_set=true
				i=$((i + 1))  # Move to next arg (the directory value)
				target_dir="${!i}"

				# Validate directory argument
				[ -z "$target_dir" ] && echo "Error: directory path expected after option $arg" >&2 && exit 1
				case "$target_dir" in "~/"*) target_dir="$HOME/${target_dir#\~/}" ;; "~") target_dir="$HOME" ;; esac  # expand tilde
				# Only the path that was typed. Do not search parent directories.
				# aba_abort is not loaded yet.
				if [ ! -d "$target_dir" ]; then
					if [ -e "$target_dir" ]; then
						echo "Error: cannot change to $target_dir: not a directory!" >&2
						exit 1
					fi
					# ADR-007: recreate a missing cluster dir from its state
					# backup only when the typed path's parent is the aba repo.
					# Anywhere else, mkdir would create the dir in the current
					# directory (aba/mirror/<name>, or <name>/<name>).
					_parent=$(dirname -- "$target_dir")
					if [ "$_parent" = "." ]; then
						_parent_abs=$PWD
					elif [ -d "$_parent" ]; then
						_parent_abs=$(cd -- "$_parent" && pwd)
					else
						_parent_abs=""
					fi
					_sdir=""
					if [ -n "$_parent_abs" ] && [ -s "$_parent_abs/Makefile" ] && grep -q "Top level Makefile" "$_parent_abs/Makefile"; then
						_bn=$(basename -- "$target_dir")
						for _candidate in "$HOME/.aba/clusters/${_bn}."*; do
							[ -s "$_candidate/state.sh" ] && [ -s "$_candidate/backup/cluster.conf" ] && _sdir="$_candidate" && break
						done
					fi
					if [ "$_sdir" ]; then
						echo "[ABA] Recreating cluster directory '$target_dir' from state backup" >&2
						mkdir -p "$target_dir"
						cp -pa "$_sdir/backup/." "$target_dir/"
						ln -fs ../templates/Makefile.cluster "$target_dir/Makefile"
						rm -f "$target_dir/.init"
						make -s -C "$target_dir" init 2>/dev/null || true
						ln -sfn "$_sdir" "$target_dir/clusterstate"
					else
						echo "Error: directory $target_dir does not exist!" >&2
						exit 1
					fi
				fi

				[ "$DEBUG_ABA" ] && echo "Changing dir to: $target_dir"

				if ! cd "$target_dir" 2>/dev/null; then
					echo "Error: cannot change to directory $target_dir (permission denied)" >&2
					exit 1
				fi

				WORK_DIR=$PWD # Remember so can change config file here - can override existing value (set above)
				export ABA_TARGET_DIR="$target_dir"
			else
				# Skip subsequent --dir/-d and their values
				echo "[ABA] Warning: ignoring duplicate $arg (only the first --dir/-d is used)" >&2
				i=$((i + 1))
			fi
			# --ops and --op-sets read until the next dash. This flag is
			# already applied, so a dash word stays here to keep that stop.
			new_args+=("--dummy-not-used-opt")
			;;

		--debug|-D)
			export DEBUG_ABA=1
			new_args+=("--dummy-not-used-opt")
			;;

		--name|-n)
			# Extract cluster name early so flag handlers (--ntp, --dns, etc.)
			# can target the correct cluster.conf
			i=$((i + 1))
			_CLI_CLUSTER_NAME="${!i}"
			# Basic validation before include_all.sh is sourced (full check in --name handler later)
			[[ -z "$_CLI_CLUSTER_NAME" ]] && echo "Error: missing value after --name/-n" >&2 && exit 1
			[[ ! "$_CLI_CLUSTER_NAME" =~ ^[a-z]([a-z0-9-]*[a-z0-9])?$ ]] && echo "Error: invalid cluster name '$_CLI_CLUSTER_NAME'" >&2 && exit 1
			new_args+=("$arg" "$_CLI_CLUSTER_NAME")
			;;

		--channel|-c)
			# Extract channel early so --version latest/previous resolves against
			# the correct channel regardless of flag order (#1225).
			# -v is parsed before -c, so this value must already be fast/stable/
			# candidate. A letter that is not one of those is remembered.
			# The scan continues so a later flag is still seen. aba then stops
			# without writing aba.conf, before a version lookup.
			# aba_abort is not loaded yet.
			i=$((i + 1))
			chan="${!i}"
			if [ -z "${chan:-}" ] || [[ "$chan" == -* ]]; then
				echo >&2
				echo "[ABA] Error: missing argument after option $arg" >&2
				exit 1
			fi
			_chan_bad=
			case "$chan" in
				stable|s) chan=stable ;;
				fast|f) chan=fast ;;
				eus|e) chan=eus ;;
				candidate|c) chan=candidate ;;
				*)
					# Keep scanning so a later flag is still seen, then stop
					# without writing aba.conf. A version lookup has not
					# started. install -q is skipped so a re-exec cannot drop
					# the flag. The bad word stays out of the argument list
					# so the later handler cannot look it up.
					_CLI_BAD_CHANNEL=$chan
					_CLI_BAD_CHANNEL_OPT=$arg
					_chan_bad=1
					;;
			esac
			if [ -z "$_chan_bad" ]; then
				new_args+=("$arg" "$chan")
			fi
			;;

		--imageset-import)
			# Taken out of the main parse so the file is in place before -v
			# starts a catalog or version fetch, whichever flag is first.
			i=$((i + 1))
			_CLI_IMAGESET="${!i}"
			if [[ -z "${_CLI_IMAGESET:-}" || "$_CLI_IMAGESET" =~ ^- ]]; then
				echo "Error: missing argument after option --imageset-import" >&2
				exit 1
			fi
			# Paths are relative to the directory aba was started in.
			# -d may change directory before the file is copied.
			case "$_CLI_IMAGESET" in
				/*) ;;
				*) _CLI_IMAGESET="$_CLI_ORIG_PWD/$_CLI_IMAGESET" ;;
			esac
			new_args+=("--dummy-not-used-opt")
			;;

		--distribution)
			# Taken out of the main parse so the file is written before
			# include_all.sh loads the distribution, whichever flag is first.
			i=$((i + 1))
			_CLI_DISTRIBUTION="${!i}"
			_CLI_DISTRIBUTION_SET=1
			if [[ -z "${_CLI_DISTRIBUTION:-}" || "$_CLI_DISTRIBUTION" =~ ^- ]]; then
				echo "Error: missing argument after option --distribution" >&2
				exit 1
			fi
			case "$_CLI_DISTRIBUTION" in
				ocp|okd) ;;
				*)
					echo "Error: wrong value [$_CLI_DISTRIBUTION] after option --distribution" >&2
					exit 1
					;;
			esac
			new_args+=("--dummy-not-used-opt")
			;;

		*)
			# Keep all other arguments
			new_args+=("$arg")
			;;
	esac

	i=$((i + 1))
done

# Replace $1, $2, etc. with filtered arguments
set -- "${new_args[@]}"

# Stop before distribution= is written. A failed command leaves aba.conf as it was.
_aba_bad_channel_exit() {
	[ -n "${_CLI_BAD_CHANNEL:-}" ] || return 0
	echo >&2
	echo "[ABA] Error: wrong value [${_CLI_BAD_CHANNEL}] after option ${_CLI_BAD_CHANNEL_OPT}" >&2
	exit 1
}

# A channel this distribution does not publish. Same rule: do not write the key.
# Uses the distribution named on the command line, not the one already in the file.
# include_all.sh is not loaded yet, so this sources that one dist file for the check.
_aba_reject_dist_channel() {
	local ch="" line
	[ -n "${_CLI_DISTRIBUTION_SET:-}" ] || return 0
	if [ -n "${chan:-}" ]; then
		ch=$chan
	elif [ -s "$ABA_ROOT/aba.conf" ]; then
		line=$(grep -E '^[[:space:]]*ocp_channel=' "$ABA_ROOT/aba.conf" | tail -1 || true)
		ch=${line#*=}
		ch=${ch%%#*}
		ch=${ch#"${ch%%[![:space:]]*}"}
		ch=${ch%"${ch##*[![:space:]]}"}
		case "$ch" in
			stable|s) ch=stable ;;
			fast|f) ch=fast ;;
			eus|e) ch=eus ;;
			candidate|c) ch=candidate ;;
		esac
	fi
	[ -n "$ch" ] || return 0
	case "${_CLI_DISTRIBUTION}" in
		okd) source "$ABA_ROOT/scripts/dist-okd.sh" ;;
		*) source "$ABA_ROOT/scripts/dist-ocp.sh" ;;
	esac
	dist_channel_is_valid "$ch" && return 0
	echo >&2
	echo "[ABA] Error: ocp_channel [$ch] is not a channel for distribution $(dist_display)" >&2
	exit 1
}

export INFO_ABA=1
export ABA_ROOT
interactive_mode=1


# The repo root is the directory whose Makefile says "Top level Makefile".
# Walk to /. A checkout can sit deeper than three directories.
# ~/bin/aba is a copy of this file, so the walk stays here.
aba_find_root() {
	local _dir="${1:-}"
	[ -n "$_dir" ] || return 1
	_dir=$(readlink -f "$_dir" 2>/dev/null) || return 1
	while [ -n "$_dir" ]; do
		if [ -s "$_dir/Makefile" ] && grep -q "Top level Makefile" "$_dir/Makefile" 2>/dev/null; then
			printf '%s\n' "$_dir"
			return 0
		fi
		[ "$_dir" = "/" ] && return 1
		_dir=$(dirname "$_dir")
	done
	return 1
}

_aba_dir=$(pwd -P)
ABA_ROOT=$(aba_find_root "$_aba_dir") || ABA_ROOT=
if [ -n "$ABA_ROOT" ]; then
	# Interactive prompts only when already standing in the repo root.
	[ "$_aba_dir" = "$ABA_ROOT" ] || interactive_mode=
	unset _aba_dir
else
	unset _aba_dir
	_aba_bad_channel_exit
	# Give an error to change to the top level dir. Text must be coded here.
	_cmd=$(basename "$0")
	(
		echo "  __   ____   __  "
		echo " / _\ (  _ \ / _\     Install & manage air-gapped OpenShift easily with the ABA utility!"
		echo "/    \ ) _ (/    \    Follow the instructions below or see the aba/README.md file for more."
		echo "\_/\_/(____/\_/\_/"
		echo
		echo "Run ABA from the top of its repository."
		echo
		echo "For example:                          cd aba"
		echo "                                      $_cmd"
		echo "                                      aba -h"
		echo
		echo "Otherwise, clone ABA from GitHub:     git clone https://github.com/sjbylo/aba.git"
		echo "Change to the ABA repo directory:     cd aba"
		echo "Install latest ABA:                   ./install"
		echo "Run ABA:                              $_cmd" 
		echo "                                      aba -h" 
	) >&2

	exit 1
fi

# A rejected channel leaves aba.conf unchanged. Checked before install -q so a
# re-exec cannot drop --distribution and then write the key.
_aba_bad_channel_exit
_aba_reject_dist_channel

# Do not do this.  CWD must be the user proivided dir
##cd $ABA_ROOT

# install -q checks if ~/bin/aba is outdated vs scripts/aba.sh.
# Returns 2 when it copied a new version → re-exec so the updated script runs.
# Use 'exec' (not fork+exit) so the process replaces in-place: same PID,
# same stdout, no orphaned tee/stdbuf children, no invisible nested output.
if [ -z "${_CLI_BAD_CHANNEL:-}" ] && [ ! "$ABA_DO_NOT_UPDATE" ]; then
	$ABA_ROOT/install -q   # Only aba itself should use the flag -q
	if [ $? -eq 2 ]; then
		export ABA_DO_NOT_UPDATE=1
		exec $0 "$@"
	fi
fi

# Write distribution= before any load. A missing key is OpenShift, same as
# --platform writing platform=. The TUI reads the file itself, so it starts
# only after this write. A first run has no file yet: hold the load, create
# the file below, then write and load once.
_aba_write_distribution() {
	local f="$ABA_ROOT/aba.conf" v="${1:-}"
	[ -s "$f" ] || return 0
	if [ -n "$v" ]; then
		if grep -q '^distribution=' "$f"; then
			sed -i --follow-symlinks "s/^distribution=.*/distribution=$v/" "$f"
		else
			printf 'distribution=%s\n' "$v" >>"$f"
		fi
	elif ! grep -q '^distribution=' "$f"; then
		printf 'distribution=ocp\n' >>"$f"
	fi
}

_ABA_DIST_HOLD=
if [ -s "$ABA_ROOT/aba.conf" ]; then
	_aba_write_distribution "${_CLI_DISTRIBUTION:-}"
else
	_ABA_DIST_HOLD=1
fi

# No file and a flag: fall through so the template is created first.
if [ "$(basename "$0")" = "abatui" ] && { [ -s "$ABA_ROOT/aba.conf" ] || [ -z "${_CLI_DISTRIBUTION_SET:-}" ]; }; then
	cd "$ABA_ROOT" || exit 1
	exec "$ABA_ROOT/tui/v2/abatui2.sh" "$@"
fi

source "$ABA_ROOT/scripts/include_all.sh"

# Redact sensitive flags (--reg-password) from argument strings before logging.
_redact_args() {
	echo "$*" | sed -E 's/(--reg-password[[:space:]]+)[^[:space:]]+/\1***/g'
}

# --- Trace logging setup ---
# Always capture full output + debug to a trace file for post-mortem debugging.
# Keeps the last 5 trace files (trace.log, trace.log.1, ... trace.log.4).
export ABA_TRACE_DIR="$HOME/.aba/logs"
export ABA_TRACE_FILE="$ABA_TRACE_DIR/trace.log"
mkdir -p "$ABA_TRACE_DIR"
chmod 700 "$ABA_TRACE_DIR"
# Rotate: keep last 5 logs
for i in 3 2 1 0; do
	[ -f "$ABA_TRACE_FILE.$i" ] && mv -f "$ABA_TRACE_FILE.$i" "$ABA_TRACE_FILE.$((i+1))"
done
[ -f "$ABA_TRACE_FILE" ] && mv -f "$ABA_TRACE_FILE" "$ABA_TRACE_FILE.0"
: > "$ABA_TRACE_FILE"
chmod 600 "$ABA_TRACE_FILE"
{
	echo "=== ABA Trace ==="
	echo "Timestamp: $(date '+%Y-%m-%d %H:%M:%S %Z')"
	echo "Command:   aba $(_redact_args "$*")"
	echo "Version:   $ABA_VERSION (build $ABA_BUILD)"
	echo "CWD:       $PWD"
	echo "ABA_ROOT:  $ABA_ROOT"
	echo "==="
} >> "$ABA_TRACE_FILE"
# Preserve original TTY fd for color/spinner detection
if [ -t 1 ]; then
	exec {ABA_TTY_FD}>&1
	export ABA_TTY_FD
fi
# Trace logging: aba_debug/aba_info/aba_warn/aba_abort append directly to the trace file
# via >> (no pipes, no process substitution, no buffering issues).
# Stdout and stderr go straight to the terminal — preserving interactive prompts,
# terminal animations (oc-mirror spinners), and isatty() detection.

aba_debug "Sourced file $ABA_ROOT/scripts/include_all.sh"
# Note: No automatic cleanup on Ctrl-C. Background tasks continue naturally.
[ ! "$RUN_ONCE_CLEANED" ] && run_once -F # Clean out only the previously failed tasks
export RUN_ONCE_CLEANED=1 # Be sure it's only run once!

aba_debug DEBUG_ABA=$DEBUG_ABA
aba_debug "Starting: $0 $(_redact_args "$*") in $PWD"
aba_debug "ABA_ROOT=[$ABA_ROOT]"

# Guard: mirror config flags require WORK_DIR to be a mirror directory.
# Same pattern as root Makefile's MIRROR_CMDS guard (tells user to use -d mirror).
_require_mirror_dir() {
	grep -q "Mirror Makefile" "$WORK_DIR/Makefile" 2>/dev/null && return
	aba_abort "Mirror config flags require a mirror directory. Use: aba -d mirror $1 ..."
}

# This will be the actual 'make' command that will eventually be run
BUILD_COMMAND=

# Init aba.conf
if [ ! -s $ABA_ROOT/aba.conf ]; then
	aba_debug Creating $ABA_ROOT/aba.conf

	# Auto-detect domain only (needed by mirror.conf). Other network values deferred to cluster creation.
	export domain=$(get_domain)

	aba_info "Auto-detected domain: $domain (override with: aba --domain <domain>)"

	$ABA_ROOT/scripts/j2 $ABA_ROOT/templates/aba.conf.j2 > $ABA_ROOT/aba.conf

	# Create images.conf from template (if not already present)
	[ ! -f "$ABA_ROOT/images.conf" ] && cp "$ABA_ROOT/templates/images.conf" "$ABA_ROOT/images.conf"
else
	source <(cd "$ABA_ROOT" && normalize-aba-conf)
	# Only auto-fill empty network values in bundle mode (on internal/disconnected network).
	# For pre-created bundles, aba.conf will exist but network values will be empty ... so attempt to fill them in.
	if [ -f "$ABA_ROOT/.bundle" ]; then
		[ ! "$domain" ]			&& v=$(get_domain)		&& [ "$v" ] && replace-value-conf --lower -n domain		-v "$v"	-f $ABA_ROOT/aba.conf && aba_debug Add: domain=$domain
		[ ! "$machine_network" ]	&& v=$(get_machine_network) 	&& [ "$v" ] && replace-value-conf -n machine_network	-v "$v"	-f $ABA_ROOT/aba.conf && aba_debug Add: machine_network=$machine_network
		[ ! "$dns_servers" ]		&& v=$(get_dns_servers)		&& [ "$v" ] && replace-value-conf -n dns_servers	-v "$v"	-f $ABA_ROOT/aba.conf && aba_debug Add: dns_servers=$dns_servers
		[ ! "$next_hop_address" ]	&& v=$(get_next_hop)		&& [ "$v" ] && replace-value-conf -n next_hop_address	-v "$v"	-f $ABA_ROOT/aba.conf && aba_debug Add: next_hop_address=$next_hop_address
		[ ! "$ntp_servers" ]		&& v=$(get_ntp_servers) 	&& [ "$v" ] && replace-value-conf -n ntp_servers	-v "$v"	-f $ABA_ROOT/aba.conf && aba_debug Add: ntp_servers=$ntp_servers

		aba_debug domain:		$domain
		aba_debug machine_network:	$machine_network
		aba_debug dns_servers:		$dns_servers
		aba_debug next_hop_address:	$next_hop_address
		aba_debug ntp_servers:		$ntp_servers
	fi
fi

# The file was missing at startup. The template is written above; apply the
# flag and load once. abatui with a flag waits until that write.
if [ -n "${_ABA_DIST_HOLD:-}" ]; then
	_aba_write_distribution "${_CLI_DISTRIBUTION:-}"
	_ABA_DIST_HOLD=
	dist_load
	if [ "$(basename "$0")" = "abatui" ]; then
		cd "$ABA_ROOT" || exit 1
		exec "$ABA_ROOT/tui/v2/abatui2.sh" "$@"
	fi
fi

# Fetch any existing values (e.e. ocp_channel is used later for '-v')
source <(cd "$ABA_ROOT" && normalize-aba-conf)
# A channel this distribution does not publish already stopped, before the key
# was written. Nothing here changes distribution=.

# Interactive mode is used when no args are suplied
[ "$*" ] && interactive_mode= && have_args=1

# For non-interactive mode (aba bundle, aba -d mirror save, etc.):
# Start CLI downloads early to maximize parallel download time.
# For interactive mode: Wait until after user input (line ~1152) to avoid
# bandwidth contention that could slow down reaching the user prompts.
# When ocp_version is unknown, still download version-independent tools
# (oc-mirror, butane, govc) via --no-version to save time.
# Skip for housekeeping commands that never need CLI tools.
if [ ! "$interactive_mode" ]; then
	case " $* " in
		*" clean "*|*" reset "*|*" help "*|*" version "*|*" ocp-ver "*|*" ocp-versions "*|*" show-op-sets "*|*" op-sets "*|*" show-ops "*|*" show-operators "*|*" image "*|*" status "*)
			aba_debug "Housekeeping command - skipping early CLI downloads"
			;;
		*)
		# When targeting cli/ directly, Make handles its own downloads serially.
		# Starting bg downloads would race with the foreground Make on the same tarballs.
		if [[ "$PWD" == "$ABA_ROOT/cli" ]]; then
			aba_debug "Direct cli target - Make will download serially, skipping early bg downloads"
		elif [ "$ocp_version" ]; then
			aba_debug "Non-interactive mode - starting all CLI downloads early"
			$ABA_ROOT/scripts/cli-download-all.sh >&2
		else
			aba_debug "Non-interactive mode - starting version-independent CLI downloads early"
			$ABA_ROOT/scripts/cli-download-all.sh --no-version >&2
		fi
			;;
	esac
fi

cur_target=   # Can be 'cluster', 'mirror', 'save', 'load' etc 

# Write a cluster-conf variable. If cluster.conf exists, write directly.
# If the target is 'cluster' (creating a new cluster), forward via BUILD_COMMAND.
# Otherwise abort -- the flag has no valid target.
_set_cluster_conf() {
	local var="$1" val="$2" flag="$3"
	if [ -f cluster.conf ]; then
		replace-value-conf -n "$var" -v "$val" -f cluster.conf
	elif [ "$cur_target" = "cluster" ]; then
		BUILD_COMMAND="$BUILD_COMMAND ${var}='${val}'"
	else
		aba_abort "Flag $flag sets cluster config but no cluster.conf found. Use 'aba -d <cluster> $flag' or 'aba cluster -n <name> $flag'."
	fi
}

# Unsigned count or size written to cluster.conf. $1 is the flag as typed,
# $2 the raw value, $3 the cluster.conf key.
_aba_set_uint_cluster() {
	local _flag="$1" _raw="$2" _key="$3" _n
	[[ "$_raw" =~ ^- || -z "$_raw" ]] && aba_abort "missing argument after option $_flag"
	_n=$(normalize_uint "$_raw") || aba_abort "argument invalid [$_raw] after option $_flag"
	[[ -n "$_n" ]] || aba_abort "argument invalid [$_raw] after option $_flag"
	_set_cluster_conf "$_key" "$_n" "$_flag"
}

# Required file path stored as a Make variable. $1 is the flag as typed,
# $2 the path, $3 the variable name.
_aba_set_build_file() {
	local _flag="$1" _path="$2" _key="$3"
	[[ "$_path" =~ ^- || -z "$_path" ]] && aba_abort "missing argument after option $_flag"
	[ ! -f "$_path" ] && aba_abort "file not found: $_path"
	BUILD_COMMAND="$BUILD_COMMAND ${_key}='${_path}'"
}

# ADR-007 locks reg_vendor and reg_port after install or register, the same
# way -H locks reg_host. A registered registry is reg_vendor=existing, and
# uninstall refuses that vendor, so the recovery command is unregister.
# $1 flag, $2 field, $3 new value. Returns when there is no conflict.
_aba_reject_locked_mirror_field() {
	local _flag="$1" _field="$2" _new="$3"
	local _file _old _how
	_file="$HOME/.aba/mirror/$(basename "$WORK_DIR")/state.sh"
	[ -s "$_file" ] || return 0
	_old=$(grep "^${_field}=" "$_file" 2>/dev/null | head -1 | cut -d= -f2)
	[ -n "$_old" ] && [ "$_old" != "$_new" ] || return 0
	if grep -qx 'reg_vendor=existing' "$_file"; then
		_how="run '$(aba_cmd unregister)' first."
	else
		_how="run '$(aba_cmd unregister)' (or 'uninstall') first."
	fi
	aba_abort \
		"${_field} is locked to '${_old}' by installed state." \
		"The ${_flag} flag cannot override an installed/registered registry." \
		"To change it, ${_how}"
}

# Creating mirror.conf validates aba.conf. aba.sh has no set -e, so a failed
# make must exit here. Otherwise the command continues and the same check runs again.
_aba_make_mirror_conf() {
	make -sC "$WORK_DIR" mirror.conf force=yes || exit $?
}

# Required mirror.conf value. $1 flag, $2 raw value, $3 key, $4 validator, $5 abort text.
_aba_set_mirror_conf() {
	local _flag="$1" _val="$2" _key="$3" _check="$4" _err="$5"
	_require_mirror_dir "$_flag"
	[[ "$_val" =~ ^- || -z "$_val" ]] && aba_abort "missing argument after option $_flag"
	"$_check" "$_val" || aba_abort "$_err"
	case "$_key" in
		reg_vendor|reg_port) _aba_reject_locked_mirror_field "$_flag" "$_key" "$_val" ;;
	esac
	# force skips the editor prompt when mirror.conf is created.
	_aba_make_mirror_conf
	replace-value-conf -n "$_key" -v "$_val" -f $WORK_DIR/mirror.conf
}

# Optional IPv4 written to cluster.conf. A missing or flag-like next arg clears the key.
# $1 flag, $2 raw value, $3 cluster.conf key. Caller still shifts.
_aba_set_optional_ipv4() {
	local _flag="$1" _raw="$2" _key="$3" _ip=
	if [[ -n "$_raw" && "$_raw" != -* ]]; then
		_ip=$(normalize_ipv4 "$_raw") || aba_abort "invalid IPv4 address [$_raw] after option: $_flag"
	fi
	_set_cluster_conf "$_key" "$_ip" "$_flag"
}

# Copy a non-empty file into the working directory. $1 flag, $2 source, $3 dest name.
_aba_copy_conf_file() {
	local _flag="$1" _src="$2" _dest="$3"
	[[ "$_src" =~ ^- || -z "$_src" ]] && aba_abort "missing argument after option $_flag"
	[ -s "$_src" ] || aba_abort "file not found or empty: $_src"
	cp "$_src" "$_dest"
}

# One images.conf. -d, or a mirror as the current directory, selects that
# mirror's file. Otherwise the repo file next to aba.conf.
_images_conf_selected() {
	if [ "$target_dir" ] || grep -qs '^# Mirror Makefile' "$WORK_DIR/Makefile"; then
		printf '%s\n' "$WORK_DIR/images.conf"
	else
		printf '%s\n' "$ABA_ROOT/images.conf"
	fi
}

_image_ref_ok() {
	echo "$1" | grep -qE '^[a-zA-Z0-9][-a-zA-Z0-9.]*(/[-a-zA-Z0-9._]+)+(:[a-zA-Z0-9][-a-zA-Z0-9._]*|@sha256:[0-9a-fA-F]{64})?$'
}

# A curated set is a template file. NAME:version uses the name before the colon.
# The list flags stop on a word this rejects. They do not report it as unknown.
_image_set_known() {
	local _name=${1%%:*}
	[ -n "$_name" ] && [ -f "$ABA_ROOT/templates/image-set-$_name" ]
}

# Words after a list flag. $1 is the checker. $2 is the array to append to.
# The remaining arguments are those words. A flag, or a word the checker
# rejects, is left in _ABA_LIST_REST. The caller puts that tail back with
# set --. Checking before the append is what keeps `isc` as the command:
# the image reject path would abort instead.
_ABA_LIST_REST=()
_aba_take_list() {
	local _check=$1
	local -n _dest=$2
	shift 2
	_img_got=
	while [[ -n "${1:-}" && "$1" != -* ]]; do
		if ! "$_check" "$1"; then
			break
		fi
		_dest+=("$1")
		_img_got=1
		shift
	done
	_ABA_LIST_REST=("$@")
}

_images_conf_reject_ref() {
	aba_abort "Invalid image reference: $1" \
		"Expected format: registry/repo/image:tag  or  registry/repo/image@sha256:digest" \
		"Examples:" \
		"  registry.redhat.io/ubi9/ubi:latest" \
		"  quay.io/openshift/hello-openshift:1.2.0" \
		"  registry.redhat.io/rhel9/support-tools@sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
}

# Append refs to one images.conf. Every ref is checked before the file is touched.
# $1 path. Remaining args are refs.
_images_conf_append() {
	local _file="$1" _img _added=0
	shift
	for _img in "$@"; do
		_image_ref_ok "$_img" || _images_conf_reject_ref "$_img"
	done
	touch "$_file" || aba_abort "Cannot write $_file"
	for _img in "$@"; do
		if grep -qxF "$_img" "$_file" 2>/dev/null; then
			aba_info "Image already in $_file: $_img"
		else
			echo "$_img" >> "$_file" || aba_abort "Cannot write $_file"
			_added=$(( _added + 1 ))
			aba_info "Added to $_file: $_img"
		fi
	done
	if [ "$_added" -gt 0 ]; then
		if [ "$_added" -eq 1 ]; then
			aba_success "$_added image added to $_file"
		else
			aba_success "$_added images added to $_file"
		fi
	fi
}

# $1 set name, $2 version (empty for a static set), $3 images.conf path.
_aba_add_image_set() {
	local _name="$1" _ver="$2" _file="$3" _count
	_count=$(image_set_add "$_name" "$_ver" "$_file") || return 1
	_count=${_count//[[:space:]]/}
	if [ "$_count" -eq 0 ] 2>/dev/null; then
		aba_warn "Image set '$_name' has no images (published list is empty)"
	else
		aba_success "Image set '$_name' added ($_count images) to images.conf"
	fi
}

# --image and --image-set are collected during parse, then applied together
# so one bad ref does not leave a partial file. No command: stop here.
# A command such as isc runs after the files are written.
_CLI_IMAGES=()
_CLI_IMAGE_SETS=()
_aba_apply_image_flags() {
	[ "${#_CLI_IMAGES[@]}" -eq 0 ] && [ "${#_CLI_IMAGE_SETS[@]}" -eq 0 ] && return 0
	local _file _ref _spec _name _ver _i
	local -a _names=() _vers=()
	# Check refs before any set work so a bad ref still leaves the file untouched.
	for _ref in "${_CLI_IMAGES[@]}"; do
		_image_ref_ok "$_ref" || _images_conf_reject_ref "$_ref"
	done
	for _spec in "${_CLI_IMAGE_SETS[@]}"; do
		_name=${_spec%%:*}
		if [ "$_name" = "$_spec" ]; then
			_ver=
		else
			_ver=${_spec#*:}
			[ -n "$_ver" ] || aba_abort "missing version in image set '$_spec'"
		fi
		[ -n "$_name" ] || aba_abort "missing argument after option --image-set"
		_image_set_known "$_name" || aba_abort "Failed to add image set '$_name'" \
			"Available sets: ocp, virt, ai"
		_names+=("$_name")
		_vers+=("$_ver")
	done
	_file=$(_images_conf_selected)
	if [ "${#_CLI_IMAGES[@]}" -gt 0 ]; then
		_images_conf_append "$_file" "${_CLI_IMAGES[@]}"
	fi
	_i=0
	while [ "$_i" -lt "${#_names[@]}" ]; do
		_aba_add_image_set "${_names[$_i]}" "${_vers[$_i]}" "$_file" || aba_abort "Failed to add image set '${_names[$_i]}'"
		_i=$(( _i + 1 ))
	done
}

# ops= and op_sets= are one value each. --ops replaces that value with the
# words that follow it. --op adds one name to the same value. A bad name
# has to fail before either flag writes, and --help exits inside the parse
# loop, so the write waits until the next argument is not one of these flags.
_CLI_OPS=()
_CLI_OP_SETS=()
_CLI_OPS_SET=
_CLI_OP_SETS_SET=
_CLI_OPS_USED=
_CLI_OP_SETS_USED=

_aba_take_op() {
	_valid_operator_name "$1" || aba_abort "invalid operator name '$1' — must be lowercase alphanumeric with hyphens (e.g. advanced-cluster-management, 3scale-operator)"
}

_aba_take_op_set() {
	if [ -s "$ABA_ROOT/templates/operator-set-$1" ] || [ "$1" = "all" ]; then
		return 0
	fi
	aba_warn "No such operator set: $1" >&2
	aba_info -n "Available operator sets are: all " >&2
	local _f
	for _f in "$ABA_ROOT"/templates/operator-set-*; do
		[ -f "$_f" ] && echo -n "${_f##*operator-set-} "
	done >&2
	echo >&2
	echo_white "(as defined in files: aba/templates/operator-set-*)" >&2
	exit 1
}

_aba_flush_ops() {
	[ -n "${_CLI_OPS_SET:-}" ] || return 0
	local _list=
	if [ "${#_CLI_OPS[@]}" -gt 0 ]; then
		_list=$(echo "${_CLI_OPS[@]}" | xargs | tr -s " " | tr " " ",")
		replace-value-conf -n ops -v $_list -f $ABA_ROOT/aba.conf
	else
		replace-value-conf -n ops -v '' -f $ABA_ROOT/aba.conf
	fi
	_CLI_OPS_SET=
}

_aba_flush_op_sets() {
	[ -n "${_CLI_OP_SETS_SET:-}" ] || return 0
	local _list= _n
	if [ "${#_CLI_OP_SETS[@]}" -gt 0 ]; then
		for _n in "${_CLI_OP_SETS[@]}"; do
			[ "$_list" ] && _list="$_list,$_n" || _list=$_n
		done
		replace-value-conf -n op_sets -v $_list -f $ABA_ROOT/aba.conf
	else
		replace-value-conf -n op_sets -v '' -f $ABA_ROOT/aba.conf
	fi
	_CLI_OP_SETS_SET=
}

# Write a pending operator list before this argument is handled.
# --help exits in this loop, so the write cannot wait until parse returns.
_aba_flush_op_flags_for() {
	case "$1" in
		--op|--operator|--ops|--operators|-O) ;;
		*) _aba_flush_ops ;;
	esac
	case "$1" in
		--op-set|--operator-set|--op-sets|--operator-sets|-P) ;;
		*) _aba_flush_op_sets ;;
	esac
}

aba_parse_args() {
while [ "$*" ] 
do
	aba_debug "Args: [$(_redact_args "$@")]"
	aba_debug "BUILD_COMMAND=[$BUILD_COMMAND]" 

	# Treat bare "help" the same as "--help" (prevents destructive fallthrough to Make)
	[ "$1" = "help" ] && set -- "--help" "${@:2}"

	_aba_flush_op_flags_for "$1"

	# Switches that only record a choice and consume themselves.
	# The words that take a value, or that choose the verb, stay below.
	case "$1" in
		--dummy-not-used-opt)
			# Left by the first pass where -d, --debug, --distribution, or
			# --imageset-import was removed. It is only a stop for list options.
			shift
			continue
			;;
		--interactive)
			interactive_mode=1
			replace-value-conf -n ask -v true -f $ABA_ROOT/aba.conf
			export ask=1
			shift
			continue
			;;
		--quiet|-q)
			export INFO_ABA=
			shift
			continue
			;;
		--info)
			export INFO_ABA=1
			shift
			continue
			;;
		--debug|-D)
			export DEBUG_ABA=1
			export INFO_ABA=1
			shift
			continue
			;;
		--light|--lite)
			export opt_light="--light"
			shift
			continue
			;;
		--delete-data)
			export REG_DELETE_DATA=1
			shift
			continue
			;;
		-y|--yes)
			export ASK_OVERRIDE=1
			export ask=1
			shift
			continue
			;;
		-Y|--yes-permanent)
			export ASK_OVERRIDE=1
			replace-value-conf -n ask -v false -f $ABA_ROOT/aba.conf
			export ask=
			shift
			continue
			;;
		--ask|-a)
			replace-value-conf -n ask -v true -f $ABA_ROOT/aba.conf
			export ask=1
			shift
			continue
			;;
		--noask)
			replace-value-conf -n ask -v false -f $ABA_ROOT/aba.conf
			export ask=
			shift
			continue
			;;
		--shell)
			shift
			BUILD_COMMAND="$BUILD_COMMAND output=shell"
			upgrade_shell="--shell"
			opt_shell="--shell"
			continue
			;;
		--force|-f)
			shift
			opt_force="--force"
			BUILD_COMMAND="$BUILD_COMMAND force=force"
			continue
			;;
		--wait|-w)
			shift
			BUILD_COMMAND="$BUILD_COMMAND wait=1"
			upgrade_wait=1
			continue
			;;
		--workers)
			BUILD_COMMAND="$BUILD_COMMAND workers=1"
			opt_workers="--workers"
			shift
			continue
			;;
		--masters)
			BUILD_COMMAND="$BUILD_COMMAND masters=1"
			opt_masters="--masters"
			shift
			continue
			;;
		--start)
			BUILD_COMMAND="$BUILD_COMMAND start=--start"
			shift
			continue
			;;
		--dry-run)
			upgrade_dry_run="--dry-run"
			shift
			continue
			;;
		--validate)
			_cli_validate_only=true
			shift
			continue
			;;
		--skip-day2)
			upgrade_skip_day2="--skip-day2"
			shift
			continue
			;;
		--allow-not-recommended)
			upgrade_allow_not_recommended="--allow-not-recommended"
			shift
			continue
			;;
		--primed)
			opt_primed="--primed"
			shift
			continue
			;;
		--all)
			opt_all="--all"
			shift
			continue
			;;
	esac

	if [ "$1" = "--help" -o "$1" = "-h" ]; then
		# Peek at next arg if no target yet (allows "aba --help cluster")
		_ht="${cur_target:-$2}"
		if [ ! "$_ht" ]; then
			cat $ABA_ROOT/others/help-aba.txt
		elif [ "$_ht" = "mirror" -o "$_ht" = "save" -o "$_ht" = "load" -o "$_ht" = "sync" -o "$_ht" = "register" -o "$_ht" = "unregister" -o "$_ht" = "install" -o "$_ht" = "uninstall" -o "$_ht" = "verify" ]; then
			cat $ABA_ROOT/others/help-mirror.txt
		elif [ "$_ht" = "upgrade" ] && grep -qs '^# Mirror Makefile' "$WORK_DIR/Makefile"; then
			# In a mirror dir, upgrade is the registry upgrade.
			cat $ABA_ROOT/others/help-mirror.txt
		elif [ "$_ht" = "cluster" -o "$_ht" = "upgrade" ]; then
			cat $ABA_ROOT/others/help-cluster.txt
		elif [ "$_ht" = "bundle" -o "$_ht" = "bundle-primed" ]; then
			cat $ABA_ROOT/others/help-bundle.txt
		elif [ "$_ht" = "deploy-primed" -o "$_ht" = "deploy" ]; then
			cat $ABA_ROOT/others/help-deploy.txt
		elif [ "$_ht" = "transfer-primed" -o "$_ht" = "transfer" ]; then
			cat $ABA_ROOT/others/help-transfer.txt
		elif [ "$_ht" = "setup" -o "$_ht" = "remove" ]; then
			cat $ABA_ROOT/others/help-setup.txt
		elif [ "$_ht" = "import" ]; then
			cat $ABA_ROOT/others/help-import.txt
		else
			# If some other target, then show the main help
			cat $ABA_ROOT/others/help-aba.txt
		fi

		exit 0
	elif [ "$1" = "ocp-versions" -o "$1" = "ocp-ver" ]; then
		shift
		echo_yellow "Available OpenShift versions:"
		# Same lookups as the serial walk. Channels overlap; within a channel
		# latest runs first so previous reuses the files just cached.
		# Candidate previous reads the offer file latest just wrote.
		_ov_dir=$(mktemp -d "$ABA_TMP/ocp-ver-XXXX")
		(
			fetch_latest_version stable > "$_ov_dir/lat_s" || true
			fetch_previous_version stable > "$_ov_dir/prev_s" || true
		) &
		(
			fetch_latest_version fast > "$_ov_dir/lat_f" || true
			fetch_previous_version fast > "$_ov_dir/prev_f" || true
		) &
		(
			fetch_latest_version candidate > "$_ov_dir/lat_c" || true
			fetch_previous_version candidate > "$_ov_dir/prev_c" || true
		) &
		wait
		_lat_s=$(cat "$_ov_dir/lat_s" 2>/dev/null) || true
		_lat_f=$(cat "$_ov_dir/lat_f" 2>/dev/null) || true
		_lat_c=$(cat "$_ov_dir/lat_c" 2>/dev/null) || true
		_prev_s=$(cat "$_ov_dir/prev_s" 2>/dev/null) || true
		_prev_f=$(cat "$_ov_dir/prev_f" 2>/dev/null) || true
		_prev_c=$(cat "$_ov_dir/prev_c" 2>/dev/null) || true
		rm -rf "$_ov_dir"
		[ -n "$_lat_s" ] && echo_white  "Latest stable:      $_lat_s"
		[ -n "$_lat_f" ] && echo_white  "Latest fast:        $_lat_f"
		[ -n "$_lat_c" ] && echo_white  "Latest candidate:   $_lat_c"
		echo
		[ -n "$_prev_s" ] && echo_white  "Previous stable:    $_prev_s"
		[ -n "$_prev_f" ] && echo_white  "Previous fast:      $_prev_f"
		[ -n "$_prev_c" ] && echo_white  "Previous candidate: $_prev_c"

		which openshift-install >/dev/null 2>&1 && os_inst=$(openshift-install version | grep ^openshift-install | grep -E -o "[0-9]+\.[0-9]+\.[0-9]+")
		[ "$os_inst" ] && \
			echo && \
			echo_white  "openshift-install:  $os_inst"

		exit 0
	elif [ "$1" = "show-op-sets" -o "$1" = "op-sets" ]; then
		shift
		if [ "${1:-}" ]; then
			# Show contents of a specific operator set
			_set_name="$1"
			_set_file="$ABA_ROOT/templates/operator-set-$_set_name"
			[ -f "$_set_file" ] || aba_abort "Unknown operator set: $_set_name. Use 'aba show-op-sets' to list available sets."
			_desc=$(grep "^# Name:" "$_set_file" | head -1 | sed 's/^# Name: *//')
			echo_yellow "Operator set '$_set_name': $_desc"
			echo
			# Show non-comment, non-empty lines (operator names)
			grep -v '^[[:space:]]*#' "$_set_file" | grep -v '^[[:space:]]*$' | sed 's/#.*//' | awk '{$1=$1; print "  " $0}'
			exit 0
		fi
		echo_yellow "Available operator sets:"
		echo
		printf "  %-16s %s\n" "SET" "DESCRIPTION"
		printf "  %-16s %s\n" "---" "-----------"
		printf "  %-16s %s\n" "all" "All available operator sets combined"
		for f in "$ABA_ROOT"/templates/operator-set-*; do
			[ -f "$f" ] || continue
			set_name="${f##*operator-set-}"   # extract set name from full path
			# Skip auto-generated custom sets
			echo "$set_name" | grep -q "^custom-" && continue
			desc=$(grep "^# Name:" "$f" | head -1 | sed 's/^# Name: *//')
			printf "  %-16s %s\n" "$set_name" "$desc"
		done
		exit 0
	elif [ "$1" = "show-ops" ] || [ "$1" = "show-operators" ]; then
		shift
		cd "$ABA_ROOT"
		exec $ABA_ROOT/scripts/show-ops.sh "$@"
	elif [ "$1" = "image" ]; then
		shift
		_img_action="${1:-}"
		[ -z "$_img_action" ] && aba_abort "Usage: aba image {add|remove|list|set} [<image:tag> ...]"
		shift

		# -d, or a mirror as the current directory, selects that mirror's file.
		_img_file=$(_images_conf_selected)

		case "$_img_action" in
			set)
				_set_action="${1:-}"
				[ -z "$_set_action" ] && aba_abort "Usage: aba image set {add|remove|list} [<set-name>]"
				shift
				cd "$ABA_ROOT"
				case "$_set_action" in
					add)
						[ $# -eq 0 ] && aba_abort "Usage: aba image set add <set-name> [version]" \
							"Available sets: ocp, virt, ai"
						_set_name="$1"
						_set_ver="${2:-}"
						_aba_add_image_set "$_set_name" "$_set_ver" "$_img_file" || \
							aba_abort "Failed to add image set '$_set_name'"
						;;
					remove|rm)
						[ $# -eq 0 ] && aba_abort "Usage: aba image set remove <set-name>"
						_set_name="$1"
						image_set_remove "$_set_name" "$_img_file" || \
							aba_abort "Image set '$_set_name' not found in images.conf"
						aba_success "Image set '$_set_name' removed from images.conf"
						;;
					list|ls)
						_output=$(image_set_list "$_img_file")
						if [ -z "$_output" ]; then
							echo "No image sets available."
						else
							printf '%-8s  %-35s  %-10s  %5s  %s\n' "SET" "DESCRIPTION" "STATUS" "IMAGES" "DETAIL"
							printf '%-8s  %-35s  %-10s  %5s  %s\n' "---" "-----------" "------" "------" "------"
							echo "$_output" | while IFS=$'\t' read -r name display status count detail; do
								printf '%-8s  %-35s  %-10s  %5s  %s\n' "$name" "$display" "$status" "$count" "$detail"
							done
						fi
						;;
					*)
						aba_abort "Unknown action '$_set_action'. Usage: aba image set {add|remove|list}"
						;;
				esac
				exit 0
				;;
			add)
				[ $# -eq 0 ] && aba_abort "Usage: aba image add <image:tag> [<image:tag> ...]"
				# Validate all images before creating/modifying files (#1169, #1170)
				_images_conf_append "$_img_file" "$@"
				exit 0
				;;
			remove|rm)
				[ $# -eq 0 ] && aba_abort "Usage: aba image remove <image:tag>"
				[ ! -f "$_img_file" ] && aba_abort "No images.conf found at $_img_file"
				_removed=0
				for _img in "$@"; do
					if grep -qxF "$_img" "$_img_file" 2>/dev/null; then
						# Remove exact line (fixed-string match avoids regex escaping pitfalls)
						grep -vxF "$_img" "$_img_file" > "${_img_file}.tmp" || true
						mv -f "${_img_file}.tmp" "$_img_file"
						_removed=$(( _removed + 1 ))
						aba_info "Removed from $_img_file: $_img"
					else
						aba_warn "Image not found in $_img_file: $_img"
					fi
				done
				if [ "$_removed" -gt 0 ]; then
					if [ "$_removed" -eq 1 ]; then
						aba_success "$_removed image removed from $_img_file"
					else
						aba_success "$_removed images removed from $_img_file"
					fi
					exit 0
				else
					exit 1
				fi
				;;
			list|ls)
				cd "$ABA_ROOT"
				# List unions the repo file and the mirror file. Which mirror
				# directory that is, is the same choice the edit commands make.
				_merged=$(_merge_images_conf "$(dirname "$(_images_conf_selected)")")
				if [ "$_merged" = "[]" ]; then
					echo "No additional images configured."
					echo "Add images with: aba --image <image:tag>"
				else
					echo "$_merged" | python3 -c "
import sys, json
imgs = json.load(sys.stdin)
w = max((len(i['name']) for i in imgs), default=5)
w = max(w, 5)
print(f\"{'IMAGE':<{w}}  SOURCE\")
print(f\"{'-----':<{w}}  ------\")
for i in imgs:
    print(f\"{i['name']:<{w}}  {i['source']}\")
"
				fi
				exit 0
				;;
			*)
				aba_abort "Unknown image action '$_img_action'. Usage: aba image {add|remove|list|set}"
				;;
		esac
	elif [ "$1" = "--arch" ]; then
		# One run. Not written to aba.conf. x86_64 is the amd64 release.
		opt=$1
		shift
		[[ -z "${1:-}" || "$1" == -* ]] && aba_abort "missing argument after option $opt"
		if ! ABA_ARCH=$(mirror_arch_platform "$1"); then
			aba_abort "--arch $1 is not amd64, arm64, ppc64le, or s390x."
		fi
		export ABA_ARCH
		aba_debug "This run uses architecture $ABA_ARCH"
		shift
	elif [ "$1" = "--out" -o "$1" = "-o" ]; then
		opt=$1
		shift
		[[ -z "$1" ]] && aba_abort "missing argument after option $opt"
		if [ "$1" = "-" ]; then
			BUILD_COMMAND="$BUILD_COMMAND out=-"  # FIXME: This only works if command=bundle
			opt_out="--out -"
		else
			echo "$1" | grep -q "^-" && aba_abort "in parsing --out path argument"
			[ "$1" ] && [ ! -d "$(dirname "$1")" ] && aba_abort "directory: [$(dirname "$1")] incorrect or missing!"
			[ -f "$1.tar" ] && aba_abort "install bundle file [$1.tar] already exists!"

			BUILD_COMMAND="$BUILD_COMMAND out='$1'"
			opt_out="--out '$1'"
		fi
		shift
	elif [ "$1" = "--channel" -o "$1" = "-c" ]; then
		opt=$1
		# Be strict if arg missing
		[[ "$2" =~ ^- || -z "$2" ]] && aba_abort "missing argument after option $opt"
		chan=$2  # This $chan var can be used below for "--version"
		# As far as possible, always ensure there is a valid value in aba.conf
		case "$chan" in
			stable | s)	chan=stable ;;
			fast | f)	chan=fast ;;
			eus | e)	chan=eus ;;
			candidate | c)	chan=candidate ;;
			*)
				aba_abort "wrong value [$chan] after option $opt" 
				;;
		esac
		# fast and eus are real tokens. A distribution that does not publish
		# them gets the same reason as the --distribution check above.
		dist_channel_is_valid "$chan" || aba_abort "ocp_channel [$chan] is not a channel for distribution $(dist_display)"
		replace-value-conf -n ocp_channel -v $chan -f $ABA_ROOT/aba.conf 
		ocp_channel=$chan
		shift 2
	elif [ "$1" = "--version" -o "$1" = "-v" ]; then
		opt=$1
		# No argument → same text as --aba-version (aba -c fast -v).
		if [[ -z "${2+x}" ]]; then
			_aba_print_version
		fi
		arg=$2
		ver=$arg
		# Reject obvious format errors immediately (before any network lookups)
		# Valid: x.y.z, x.y.z-suffix.N, x.y (short form), "latest", "l", "previous", "p", "older", "o"
		if ! dist_version_is_valid "$arg" "${chan:-$ocp_channel}" && ! _is_minor_version "$arg" && \
		   ! [[ "$arg" =~ ^(latest|l|previous|p|older|o)$ ]]; then
			aba_abort "incorrect version format '$arg' — expected X.Y.Z or X.Y.Z-suffix.N (e.g. 4.22.0, 5.0.0-ec.2)"
		fi
		[ ! "$chan" ] && chan=$ocp_channel  # Prioritize the $chan var (from above) or fetch from aba.conf file
		tmp_out=
		case "$arg" in
			latest | l)
				tmp_out="latest "
				ver=$(fetch_latest_version "$chan") || true
			;;
			previous | p)
				tmp_out="previous "
				ver=$(fetch_previous_version "$chan") || true
			;;
			older | o)
				tmp_out="older "
				ver=$(fetch_older_version "$chan") || true
			;;
		esac

		# Expand ver to latest, if it's just a point version (x.y)
		_is_minor_version "$ver" && { ver=$(fetch_latest_z_version "$ocp_channel" "$ver") || true; }

		# Validate version for the distribution that is loaded.
		dist_version_is_valid "$ver" "$chan" || ver=""

		# As far as possible, always ensure there is a valid value in aba.conf
		if [ ! "$ver" ]; then
			_err_msg="incorrect version format '$arg' — expected X.Y.Z or X.Y.Z-suffix.N (e.g. 4.22.0, 5.0.0-ec.2)"
			[ "$tmp_out" ] && _err_msg="failed to look up the ${tmp_out}version for channel [$chan] after option [$opt $arg]"
			aba_abort "$_err_msg"
		fi

		# ver should now be x.y.z or x.y.z-prerelease format (guaranteed by early validation)

		# Warn if pre-release version
		dist_is_prerelease "$ver" && aba_warn "Pre-release version '$ver' — not for production use."

		# Same graph check save/sync use. Do not store a version the channel does not list.
		if ! verify_release_version_exists "$ver" "$chan"; then
			aba_abort \
				"Release version $ver not found in '$chan' channel (arch: ${ARCH:-amd64})." \
				"A pre-release (rc or ec) is published on the candidate channel." \
				"Use 'aba ocp-versions' to list available versions."
		fi

		replace-value-conf -n ocp_version -v $ver -f $ABA_ROOT/aba.conf

		# -v is parsed before -c. The catalog job reads aba.conf as soon as
		# it starts, so the channel from the early -c scan has to be on disk
		# first. E2E passes --channel before --version, which hides this.
		if [ -n "${chan:-}" ]; then
			replace-value-conf -n ocp_channel -v "$chan" -f $ABA_ROOT/aba.conf
			ocp_channel=$chan
		fi

		# Now we have the required ocp version, we can fetch the operator index in the background (to save time).
	aba_debug Downloading operator index for version $ver 

	# Start parallel catalog downloads (uses podman extraction, no oc-mirror dependency)
	ver_short=$(_ver_minor "$ver")  # Extract major.minor (e.g., 4.20.8 -> 4.20, 4.22.0-rc.1 -> 4.22)
	download_all_catalogs "$ver_short"

	# Version is now known -- start full CLI downloads (oc, openshift-install, etc.).
	# The early download (line ~337) only fetched version-independent tools.
	$ABA_ROOT/scripts/cli-download-all.sh >&2

		shift 2
		ocp_version=$ver
	elif [ "$1" = "--upgrade-to" ]; then
		dist_stop_unsupported "--upgrade-to"
		opt=$1
		# save does not install a registry. Create the config file in a mirror
		# directory. A cluster directory uses the symlink, or still needs one.
		if [ ! -f "$WORK_DIR/mirror.conf" ] && grep -q "Mirror Makefile" "$WORK_DIR/Makefile" 2>/dev/null; then
			_aba_make_mirror_conf
		fi
		[ ! -f "$WORK_DIR/mirror.conf" ] && \
			aba_abort "No mirror.conf found. Run from a mirror or cluster directory: aba -d <mirror|cluster> $opt ..."
		# If no value (or "none"), clear the target version in mirror.conf
		if [[ "$2" =~ ^- || -z "$2" || "$2" = "none" ]]; then
			[[ "${2:-}" = "none" ]] && shift
			replace-value-conf -q -n ocp_upgrade_to -v "" -f "$WORK_DIR/mirror.conf"
			aba_info "Upgrade version cleared from mirror.conf"
			shift
			continue
		fi
		arg=$2
		tgt_ver=$arg
		[ ! "$chan" ] && chan=$ocp_channel
		tgt_tmp_out=
		case "$arg" in
			latest | l)
				tgt_tmp_out="latest "
				tgt_ver=$(fetch_latest_version "$chan") || true
			;;
			previous | p)
				tgt_tmp_out="previous "
				tgt_ver=$(fetch_previous_version "$chan") || true
			;;
			older | o)
				tgt_tmp_out="older "
				tgt_ver=$(fetch_older_version "$chan") || true
			;;
		esac
		_is_minor_version "$tgt_ver" && { tgt_ver=$(fetch_latest_z_version "$ocp_channel" "$tgt_ver") || true; }
		dist_version_is_valid "$tgt_ver" "$chan" || tgt_ver=""
		[ ! "$tgt_ver" ] && aba_abort "failed to look up the${tgt_tmp_out}version for channel [$chan] after option [$opt $arg]"
		dist_version_is_valid "$tgt_ver" "$chan" || aba_abort "incorrect version format: [$tgt_ver] for channel [$chan] after option [$opt $arg]"
		dist_is_prerelease "$tgt_ver" && aba_warn "Pre-release target version '$tgt_ver' — not for production use."
		# Reject a target with no path before it is stored. save and sync
		# still check a value that is already in the file.
		upgrade_path_or_abort "$ocp_version" "$tgt_ver" "$chan"
		replace-value-conf -n ocp_upgrade_to -v $tgt_ver -f $WORK_DIR/mirror.conf
		shift 2
	elif [ "$1" = "--reg-host" -o "$1" = "--mirror-hostname" -o "$1" = "-H" ]; then
		_require_mirror_dir "$1"
		[[ "$2" =~ ^- || -z "$2" ]] && aba_abort "missing argument after option $1"
		_valid_fqdn "$2" || aba_abort "invalid hostname '$2' — must be a fully qualified domain name (e.g. registry.example.com)"
		# ADR-007: persistent state locks reg_host after install/register.
		# Reject -H if it conflicts with the installed value.
		_h_state_file="$HOME/.aba/mirror/$(basename "$WORK_DIR")/state.sh"
		if [ -s "$_h_state_file" ]; then
			_h_state_host=$(grep '^reg_host=' "$_h_state_file" 2>/dev/null | head -1 | cut -d= -f2)
			if [ "$_h_state_host" ] && [ "$_h_state_host" != "$2" ]; then
				aba_abort \
					"reg_host is locked to '$_h_state_host' by installed state." \
					"The -H flag cannot override an installed/registered registry." \
					"To change the registry host, run '$(aba_cmd unregister)' (or 'uninstall') first."
			fi
		fi
		# force will skip over asking to edit the conf file
		_aba_make_mirror_conf
		replace-value-conf -n reg_host -v "$2" -f $WORK_DIR/mirror.conf
		shift 2
	elif [ "$1" = "--reg-ssh-key" -o "$1" = "-k" ]; then
		_require_mirror_dir "$1"
		# The ssh key used to access the linux registry host
		# If no value, remove from mirror.conf
		[[ "$2" =~ ^- || -z "$2" ]] && reg_ssh_key= || { reg_ssh_key=$2; shift; }
		# Validate path format if a value was provided
		if [ "$reg_ssh_key" ] && ! _valid_abs_path "$reg_ssh_key"; then
			aba_abort "invalid SSH key path '$reg_ssh_key' — must be an absolute path (starting with '/' or '~')"
		fi
		# force will skip over asking to edit the conf file
		_aba_make_mirror_conf
		replace-value-conf -n reg_ssh_key -v "$reg_ssh_key" -f $WORK_DIR/mirror.conf
		shift
	elif [ "$1" = "--reg-ssh-user" -o "$1" = "-U" ]; then
		_require_mirror_dir "$1"
		# The ssh username used to access the linux registry host
		# If no value, remove from mirror.conf
		[[ "$2" =~ ^- || -z "$2" ]] && reg_ssh_user_val= || { reg_ssh_user_val=$2; shift; }
		# Validate SSH username format if a value was provided
		if [ "$reg_ssh_user_val" ] && ! _valid_username "$reg_ssh_user_val"; then
			aba_abort "invalid SSH username '$reg_ssh_user_val' — must start with a letter or underscore, followed by alphanumeric, dots, hyphens, or underscores"
		fi
		# force will skip over asking to edit the conf file
		_aba_make_mirror_conf
		replace-value-conf -n reg_ssh_user -v "$reg_ssh_user_val" -f $WORK_DIR/mirror.conf
		shift
	elif [ "$1" = "--data-dir" ]; then
		_aba_set_mirror_conf "$1" "$2" data_dir _valid_abs_path \
			"invalid data-dir '$2' — must be an absolute path (starting with '/' or '~')"
		shift 2
	elif [ "$1" = "--vendor" ]; then
		_aba_set_mirror_conf "$1" "$2" reg_vendor _valid_cli_vendor \
			"invalid vendor '$2' -- must be auto, quay, docker, or $_OMR_VENDOR. Use 'aba register' to connect an externally managed registry."
		shift 2
	elif [ "$1" = "--reg-port" ]; then
		_aba_set_mirror_conf "$1" "$2" reg_port valid_port \
			"invalid port '$2' -- must be 1-65535"
		shift 2
	elif [ "$1" = "--reg-user" -o "$1" = "-u" ]; then
		_aba_set_mirror_conf "$1" "$2" reg_user _valid_username \
			"invalid registry username '$2' — must start with a letter or underscore, followed by alphanumeric, dots, hyphens, or underscores"
		shift 2
	elif [ "$1" = "--reg-password" ]; then
		_require_mirror_dir "$1"
		# Always consume the next arg as the password (passwords can start with -)
		[[ -z "${2+x}" ]] && aba_abort "missing argument after option $1"
		reg_pw_value="$2"
		# Empty password = "clear / let installer generate". Only validate non-empty.
		if [ -n "$reg_pw_value" ]; then
			_pw_err=$(_valid_password "$reg_pw_value") || \
				aba_abort "Invalid password: $_pw_err." \
					"Password must be at least 8 characters with no whitespace and not include: \"'\`\$"
		fi
		# force will skip over asking to edit the conf file
		_aba_make_mirror_conf
		replace-value-conf -n reg_pw -v "'$reg_pw_value'" -f $WORK_DIR/mirror.conf
		shift 2
	elif [ "$1" = "--reg-path" ]; then
		_require_mirror_dir "$1"
		[[ "$2" =~ ^- || -z "$2" ]] && aba_abort "missing argument after option $1"
		_rp="$2"
		[[ "$_rp" =~ ^/ ]] || _rp="/$_rp"
		_reg_path_abort_if_slash "$_rp"
		# force will skip over asking to edit the conf file
		_aba_make_mirror_conf
		replace-value-conf -n reg_path -v "$_rp" -f $WORK_DIR/mirror.conf
		shift 2
	elif [ "$1" = "--pull-secret-mirror" ]; then
		_aba_set_build_file "$1" "$2" pull_secret_mirror
		shift 2
	elif [ "$1" = "--ca-cert" ]; then
		_aba_set_build_file "$1" "$2" ca_cert
		shift 2
	elif [ "$1" = "--base-domain" -o "$1" = "--domain" -o "$1" = "-b" ]; then
		[[ "$2" =~ ^- || -z "$2" ]] && aba_abort "missing argument after option $1" 
		domain="$2"
		_valid_domain "$domain" || aba_abort "domain format incorrect [$domain] — must be a valid domain (e.g. lab, example.com, lab.internal)"
		replace-value-conf --lower -n domain -v "$domain" -f $WORK_DIR/cluster.conf ${_CLI_CLUSTER_NAME:+$ABA_ROOT/$_CLI_CLUSTER_NAME/cluster.conf} $ABA_ROOT/aba.conf
		shift 2
	elif [ "$1" = "--machine-network" -o "$1" = "-M" ]; then
		[[ "$2" =~ ^- || -z "$2" ]] && aba_abort "missing argument after option $1"
		_cidr=$(normalize_cidr "$2") || aba_abort "invalid CIDR [$2] — expected X.X.X.X/N (octets 0-255, prefix 0-32)"
		replace-value-conf -n machine_network -v "$_cidr" -f $WORK_DIR/cluster.conf ${_CLI_CLUSTER_NAME:+$ABA_ROOT/$_CLI_CLUSTER_NAME/cluster.conf} $ABA_ROOT/aba.conf
		shift 2
	elif [ "$1" = "--dns" -o "$1" = "-N" ]; then
		# If arg missing remove from aba.conf
		dns_ips=""
		while [[ -n $2 && $2 != -* ]]; do
			_dip=$(normalize_ipv4 "$2") || aba_abort "invalid DNS server IP [$2] — expected valid IPv4 (octets 0-255)"
			[ "$dns_ips" ] && dns_ips="$dns_ips,$_dip" || dns_ips="$_dip"
			shift
		done
		replace-value-conf -n dns_servers -v "$dns_ips" -f $WORK_DIR/cluster.conf ${_CLI_CLUSTER_NAME:+$ABA_ROOT/$_CLI_CLUSTER_NAME/cluster.conf} $ABA_ROOT/aba.conf
		shift 
	elif [ "$1" = "--ntp" -o "$1" = "-T" ]; then
		# If arg missing remove from aba.conf
		# Check arg after --ntp, if "empty" then remove value from aba.conf, otherwise add valid ip/hostname
		ntp_vals=""
		while [[ -n $2 && $2 != -* ]]; do
			if _ntp_one=$(normalize_ipv4 "$2" 2>/dev/null); then
				: # IP — store canonical form
			elif [[ "$2" =~ ^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$ ]]; then
				_ntp_one=$2
			else
				aba_abort "invalid NTP server [$2] — must be a hostname or IP address"
			fi
			[ "$ntp_vals" ] && ntp_vals="$ntp_vals,$_ntp_one" || ntp_vals="$_ntp_one"
			shift
		done
		replace-value-conf -n ntp_servers -v "$ntp_vals" -f $WORK_DIR/cluster.conf ${_CLI_CLUSTER_NAME:+$ABA_ROOT/$_CLI_CLUSTER_NAME/cluster.conf} $ABA_ROOT/aba.conf
		shift 
	elif [ "$1" = "--gateway-ip" -o "$1" = "--gateway" -o "$1" = "-g" ]; then
		# If arg missing remove from aba.conf
		shift
		gw_ip=
		if [[ -n $1 && $1 != -* ]]; then
			gw_ip=$(normalize_ipv4 "$1") || aba_abort "invalid gateway IP [$1] — expected valid IPv4 (octets 0-255)"
			shift
		fi
		replace-value-conf -n next_hop_address -v "$gw_ip" -f $WORK_DIR/cluster.conf ${_CLI_CLUSTER_NAME:+$ABA_ROOT/$_CLI_CLUSTER_NAME/cluster.conf} $ABA_ROOT/aba.conf
	elif [ "$1" = "--api-vip" -o "$1" = "-A" ]; then
		# Strip leading zeros immediately (10.0.0.08 -> 10.0.0.8)
		_aba_set_optional_ipv4 "$1" "$2" api_vip
		if [[ -n $2 && $2 != -* ]]; then shift 2; else shift; fi
	elif [ "$1" = "--ingress-vip" -o "$1" = "-G" ]; then
		_aba_set_optional_ipv4 "$1" "$2" ingress_vip
		if [[ -n $2 && $2 != -* ]]; then shift 2; else shift; fi
	elif [ "$1" = "--ports" ]; then
		_flag="$1"
		ports_vals=""
		while [ "$2" ] && ! echo "$2" | grep -q -e "^-"
		do
			_valid_port_name "$2" || aba_abort "invalid port/interface name '$2' — must be alphanumeric (hyphens, dots, underscores allowed)"
			[ "$ports_vals" ] && ports_vals="$ports_vals,$2" || ports_vals="$2"
			shift	
		done
		_set_cluster_conf ports "$ports_vals" "$_flag"
		shift 
	elif [ "$1" = "--platform" -o "$1" = "-p" ]; then
		[[ "$2" =~ ^- || -z "$2" ]] && aba_abort "missing argument after option $1" 
		case "$2" in vmw|kvm|bm) ;; *) aba_abort "invalid platform '$2' (use: vmw, kvm, bm)" ;; esac
		replace-value-conf -n platform -v "$2" -f $ABA_ROOT/aba.conf
		shift 2
	elif [ "$1" = "--op-sets" -o "$1" = "-P" -o "$1" = "--operator-sets" ]; then
		# No name clears op_sets. Names replace the value. --op-set appends one.
		# --operator-sets is this same flag. The list stops only at the next flag.
		_CLI_OP_SETS=()
		_CLI_OP_SETS_SET=1
		_CLI_OP_SETS_USED=1
		if [[ "$2" =~ ^- || -z "$2" ]]; then
			shift
		else
			shift
			while [[ -n "$1" && "$1" != -* ]]; do
				_aba_take_op_set "$1"
				_CLI_OP_SETS+=("$1")
				shift
			done
		fi
	elif [ "$1" = "--op-set" -o "$1" = "--operator-set" ]; then
		# One set. The next word is the command, not another set.
		[[ -z "$2" || "$2" =~ ^- ]] && aba_abort "missing argument after option $1"
		_aba_take_op_set "$2"
		[ -n "${_CLI_OP_SETS_SET:-}" ] || _CLI_OP_SETS=()
		_CLI_OP_SETS_SET=1
		_CLI_OP_SETS_USED=1
		_CLI_OP_SETS+=("$2")
		shift 2
	elif [ "$1" = "--ops" -o "$1" = "-O" -o "$1" = "--operators" ]; then
		# No name clears ops. Names replace the value. --op appends one.
		# --operators is the same flag. isc matches an operator name, so this
		# list still stops only at the next flag. Put the command first.
		_CLI_OPS=()
		_CLI_OPS_SET=1
		_CLI_OPS_USED=1
		if [[ "$2" =~ ^- || -z "$2" ]]; then
			shift
		else
			shift
			while [[ -n "$1" && "$1" != -* ]]; do
				_aba_take_op "$1"
				_CLI_OPS+=("$1")
				shift
			done
		fi
	elif [ "$1" = "--op" -o "$1" = "--operator" ]; then
		# One operator. The next word is the command, not another operator.
		[[ -z "$2" || "$2" =~ ^- ]] && aba_abort "missing argument after option $1"
		_aba_take_op "$2"
		[ -n "${_CLI_OPS_SET:-}" ] || _CLI_OPS=()
		_CLI_OPS_SET=1
		_CLI_OPS_USED=1
		_CLI_OPS+=("$2")
		shift 2
	elif [ "$1" = "--verify" ]; then
		[[ "$2" =~ ^- || -z "$2" ]] && aba_abort "missing argument after option $1"
		case "$2" in
			all|conf|off) replace-value-conf -n verify_conf -v "$2" -f $ABA_ROOT/aba.conf ;;
			*) aba_abort "invalid verify_conf value '$2' (use: all, conf, off)" ;;
		esac
		shift 2
	elif [ "$1" = "--excl-platform" ]; then
		case "${2:-}" in
			true)  replace-value-conf -n excl_platform -v "true"  -f $ABA_ROOT/aba.conf; shift ;;
			false) replace-value-conf -n excl_platform -v "false" -f $ABA_ROOT/aba.conf; shift ;;
			-*|"") replace-value-conf -n excl_platform -v "true"  -f $ABA_ROOT/aba.conf ;;
			*)     aba_abort "invalid value '$2' for --excl-platform (use true or false, or omit for true)" ;;
		esac
		shift
	elif [ "$1" = "--editor" -o "$1" = "-e" ]; then
		# If no value (or next arg is a flag), clear editor (set to none)
		if [[ -z "$2" || "$2" =~ ^- ]]; then
			editor="none"
		else
			editor="$2"
			shift
		fi
		if [ "$editor" != "none" ] && ! which "$editor" >/dev/null 2>&1; then
			aba_abort "editor '$editor' command not found! Please install your preferred editor and try again."
		fi
		replace-value-conf -n editor -v "$editor" -f $ABA_ROOT/aba.conf
		shift
	elif [ "$1" = "--pull-secret" -o "$1" = "-S" ]; then
		[[ "$2" =~ ^- || -z "$2" ]] && aba_abort "missing argument after option $1"
		[ -f "$(_expand_tilde "$2")" ] || aba_abort "pull secret file not found: $2"
		replace-value-conf -n pull_secret_file -v "$2" -f $ABA_ROOT/aba.conf
		shift 2
	elif [ "$1" = "--vmware" -o "$1" = "--vmw" -o "$1" = "-V" ]; then
		_aba_copy_conf_file "$1" "$2" vmware.conf
		shift 2
	elif [ "$1" = "--kvm" -o "$1" = "-K" ]; then
		_aba_copy_conf_file "$1" "$2" kvm.conf
		shift 2
	elif [ "$1" = "--mcpu" -o "$1" = "--master-cpu" ]; then
		_aba_set_uint_cluster "$1" "$2" master_cpu_count
		shift 2
	elif [ "$1" = "--mmem" -o "$1" = "--master-memory" ]; then
		_aba_set_uint_cluster "$1" "$2" master_mem
		shift 2
	elif [ "$1" = "--wcpu" -o "$1" = "--worker-cpu" ]; then
		_aba_set_uint_cluster "$1" "$2" worker_cpu_count
		shift 2
	elif [ "$1" = "--wmem" -o "$1" = "--worker-memory" ]; then
		_aba_set_uint_cluster "$1" "$2" worker_mem
		shift 2
	elif [ "$1" = "--starting-ip" -o "$1" = "-i" ]; then
		[[ "$2" =~ ^- || -z "$2" ]] && aba_abort "missing argument after option $1"
		if [[ "$2" == *,* ]]; then
			# Syntax only: the list length is checked when cluster.conf is verified
			_sip=$(normalize_starting_ip "$2") || aba_abort "invalid starting IP list [$2] - expected one IPv4 address per node, the first one in full (e.g. 10.0.0.10,11,12,10.0.1.60)"
		else
			_sip=$(normalize_ipv4 "$2") || aba_abort "invalid starting IP [$2] — expected valid IPv4 (octets 0-255)"
		fi
		_set_cluster_conf starting_ip "$_sip" "$1"
		shift 2

	elif [ "$1" = "--disk-hint" -o "$1" = "--disk-hint-master" -o "$1" = "--disk-hint-worker" ]; then
		_flag="$1"
		[[ -z "$2" || "$2" =~ ^- ]] && aba_abort "missing argument after option $_flag"
		_parse_disk_hint "$2" >/dev/null || aba_abort "invalid disk hint '$2' after option $_flag"
		case "$_flag" in
			--disk-hint)         _set_cluster_conf disk_hint "$2" "$_flag" ;;
			--disk-hint-master)  _set_cluster_conf disk_hint_master "$2" "$_flag" ;;
			--disk-hint-worker)  _set_cluster_conf disk_hint_worker "$2" "$_flag" ;;
		esac
		shift 2
	elif [ "$1" = "--bond-mode" -o "$1" = "--bond-mode-master" -o "$1" = "--bond-mode-worker" ]; then
		_flag="$1"
		[[ -z "$2" || "$2" =~ ^- ]] && aba_abort "missing argument after option $_flag"
		_validate_bond_mode "$2" || aba_abort "invalid bond mode '$2' after option $_flag — valid: balance-rr active-backup balance-xor broadcast 802.3ad balance-tlb balance-alb"
		case "$_flag" in
			--bond-mode)         _set_cluster_conf bond_mode "$2" "$_flag" ;;
			--bond-mode-master)  _set_cluster_conf bond_mode_master "$2" "$_flag" ;;
			--bond-mode-worker)  _set_cluster_conf bond_mode_worker "$2" "$_flag" ;;
		esac
		shift 2

	elif [ "$1" = "--data-disk-gb" -o "$1" = "--data-disk" ]; then
		if echo "$2" | grep -q -E '^[0-9]+$'; then
			_set_cluster_conf data_disk "$2" "$1"
		else
			aba_abort "argument invalid [$2] after option $1" 
		fi
		shift 2
	elif [ "$1" = "--image-source" ]; then
		[[ -z "$2" || "$2" =~ ^- ]] && aba_abort "missing argument after option $1"
		_valid_image_source "$2" || aba_abort "invalid image source '$2' — use direct, proxy, or a mirror directory name"
		_set_cluster_conf image_source "$2" "$1"
		shift 2
	elif [ "$1" = "--int-connection" -o "$1" = "-I" ]; then
		# Deprecated alias for --image-source (direct/proxy)
		_flag="$1"
		_val=mirror
		if [ "$2" ] && ! echo "$2" | grep -q "^-"; then
			if echo "$2" | grep -q -E '^(proxy|p|direct|d)$'; then
				_val=$2
				[ "$2" = "p" ] && _val=proxy
				[ "$2" = "d" ] && _val=direct
			else
				aba_abort "argument invalid [$2] after option: $_flag"
			fi
			shift
		fi
		_set_cluster_conf image_source "$_val" "$_flag"
		shift
	elif [ "$1" = "--name" -o "$1" = "-n" ]; then
		[[ "$2" =~ ^- || -z "$2" ]] && aba_abort "missing argument after option $1" 
		if [ "$cur_target" = "cluster" -o "$cur_target" = "mirror" ]; then
			if [[ "$cur_target" = "cluster" ]]; then
				_valid_cluster_name "$2" || exit 1
			else
				_valid_mirror_name "$2" || exit 1
			fi
			BUILD_COMMAND="$BUILD_COMMAND name='$2'"
		else
			aba_abort "option $1 requires target 'cluster' or 'mirror'.  See aba cluster -h or aba mirror -h"
			exit 1
		fi

		shift 2
	elif [ "$1" = "--type" -o "$1" = "-t" ]; then
		[[ "$2" =~ ^- || -z "$2" ]] && aba_abort "missing argument after option $1" 
		if echo "$2" | grep -qE "^sno$|^compact$|^standard$"; then
			# Map type to num_masters/num_workers (works for existing cluster.conf or new creation)
			case "$2" in
				sno)      _set_cluster_conf num_masters 1 "$1"; _set_cluster_conf num_workers 0 "$1" ;;
				compact)  _set_cluster_conf num_masters 3 "$1"; _set_cluster_conf num_workers 0 "$1" ;;
				standard) _set_cluster_conf num_masters 3 "$1"; _set_cluster_conf num_workers 2 "$1" ;;
			esac
			# Forward type for new cluster creation (template selection)
			[ "$cur_target" = "cluster" ] && BUILD_COMMAND="$BUILD_COMMAND type='$2'"
			shift 2
		else
			aba_abort "missing or incorrect argument (sno|compact|standard) after option $1" 
		fi
	elif [ "$1" = "--step" -o "$1" = "-s" ]; then
		[[ "$2" =~ ^- || -z "$2" ]] && aba_abort "missing argument after option $1"
		[[ "$2" =~ ^[a-zA-Z0-9._-]+$ ]] || aba_abort "invalid step '$2' — must be a valid Make target name"
		BUILD_COMMAND="$BUILD_COMMAND target='$2'"
		shift 2
	elif [ "$1" = "--retry" -o "$1" = "-r" ]; then
		# If there's another arg and it's a number then accept it
		if [ "$2" ] && echo "$2" | grep -qE "^[0-9]+$"; then
			BUILD_COMMAND="$BUILD_COMMAND retry='$2'"
			aba_debug "Adding retry=$2 to BUILD_COMMAND"
			shift 2
		# In all other cases, use default of 3
		else
			BUILD_COMMAND="$BUILD_COMMAND retry=3"
			aba_debug "Adding retry=3 (default) to BUILD_COMMAND"
			shift
		fi
	elif [ "$1" = "--num-workers" -o "$1" = "-W" ]; then
		_n=$(normalize_uint "$2") || aba_abort "argument invalid [$2] after option $1"
		[[ -n "$_n" ]] || aba_abort "argument invalid [$2] after option $1"
		_set_cluster_conf num_workers "$_n" "$1"
		shift 2
	elif [ "$1" = "--num-masters" ]; then
		_n=$(normalize_uint "$2") || aba_abort "argument invalid [$2] after option $1"
		[[ -n "$_n" ]] || aba_abort "argument invalid [$2] after option $1"
		_set_cluster_conf num_masters "$_n" "$1"
		shift 2
	elif [ "$1" = "--vlan" ]; then
		_flag="$1"
		vlan_val=
		if [[ -n $2 && $2 != -* ]]; then
			vlan_val=$(normalize_uint "$2") || aba_abort "invalid VLAN '$2' — must be 1-4094"
			shift
		fi
		if [[ -n "$vlan_val" ]]; then
			[[ "$vlan_val" -ge 1 && "$vlan_val" -le 4094 ]] || \
				aba_abort "invalid VLAN '$vlan_val' — must be 1-4094"
		fi
		_set_cluster_conf vlan "$vlan_val" "$_flag"
		shift
	elif [ "$1" = "--mac-prefix" ]; then
		[[ -z "$2" || "$2" =~ ^- ]] && aba_abort "missing argument after option $1"
		echo "$2" | grep -qE '^([0-9A-Fa-fXx]{2}:){5}$' || \
			aba_abort "invalid MAC prefix '$2' — expected 5 octets + colon, e.g. 52:54:00:xx:xx:"
		_set_cluster_conf mac_prefix "$2" "$1"
		shift 2
	elif [ "$1" = "--host-prefix" ]; then
		[[ -z "$2" || "$2" =~ ^- ]] && aba_abort "missing argument after option $1"
		echo "$2" | grep -qE '^([0-9]|[1-2][0-9]|3[0-2])$' || \
			aba_abort "invalid host prefix '$2' — must be 0-32"
		_set_cluster_conf hostPrefix "$2" "$1"
		shift 2
	elif [ "$1" = "--master-prefix" ]; then
		[[ -z "$2" || "$2" =~ ^- ]] && aba_abort "missing argument after option $1"
		[[ "$2" =~ ^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$ ]] || \
			aba_abort "invalid master prefix '$2' — must be a DNS label (lowercase alphanumeric, hyphens)"
		_set_cluster_conf master_prefix "$2" "$1"
		shift 2
	elif [ "$1" = "--worker-prefix" ]; then
		[[ -z "$2" || "$2" =~ ^- ]] && aba_abort "missing argument after option $1"
		[[ "$2" =~ ^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$ ]] || \
			aba_abort "invalid worker prefix '$2' — must be a DNS label (lowercase alphanumeric, hyphens)"
		_set_cluster_conf worker_prefix "$2" "$1"
		shift 2
	elif [ "$1" = "--ssh-key" ]; then
		_flag="$1"
		ssh_key_val=
		if [[ -n $2 && $2 != -* ]]; then
			# A missing <key>.pub would lead to a new key pair, not the named key.
			# A path without .pub still allows generation. A relative path is
			# resolved later from the cluster dir, so only / and ~ paths are checked.
			if [[ $2 == *.pub && ( $2 == /* || $2 == \~* ) ]] && [ ! -f "${2/#\~/$HOME}" ]; then
				aba_abort "SSH public key file not found: $2" \
					"Give an existing <key>.pub, or the key path without .pub to create a new key pair."
			fi
			# ssh_key_file is the key path without .pub: its users append .pub,
			# so a given <key>.pub would turn into <key>.pub.pub.
			ssh_key_val=${2%.pub}
			shift
		fi
		_set_cluster_conf ssh_key_file "$ssh_key_val" "$_flag"
		shift
	elif [ "$1" = "--image" -o "$1" = "--img" ]; then
		# One ref per flag. The next word is the command (isc), not another image.
		# A bad ref is still taken here. Apply rejects it and writes nothing.
		[[ -z "$2" || "$2" =~ ^- ]] && aba_abort "missing argument after option $1"
		_CLI_IMAGES+=("$2")
		shift 2
	elif [ "$1" = "--images" -o "$1" = "--imgs" ]; then
		# Several refs. A non-ref stays the command.
		_img_flag=$1
		shift
		_aba_take_list _image_ref_ok _CLI_IMAGES "$@"
		set -- "${_ABA_LIST_REST[@]}"
		[ -n "$_img_got" ] || aba_abort "missing argument after option $_img_flag"
	elif [ "$1" = "--image-set" -o "$1" = "--img-set" ]; then
		[[ -z "$2" || "$2" =~ ^- ]] && aba_abort "missing argument after option $1"
		_CLI_IMAGE_SETS+=("$2")
		shift 2
	elif [ "$1" = "--image-sets" -o "$1" = "--img-sets" ]; then
		# Several sets. A word that is not a known set stays the next argument.
		_img_flag=$1
		shift
		_aba_take_list _image_set_known _CLI_IMAGE_SETS "$@"
		set -- "${_ABA_LIST_REST[@]}"
		[ -n "$_img_got" ] || aba_abort "missing argument after option $_img_flag"
	elif [ "$1" = "--mirror-name" ]; then
		# Deprecated alias for --image-source <mirror-dir-name>
		[[ -z "$2" || "$2" =~ ^- ]] && aba_abort "missing argument after option $1"
		_valid_image_source "$2" || aba_abort "invalid mirror name '$2' — must be alphanumeric (hyphens, dots, underscores allowed)"
		_set_cluster_conf image_source "$2" "$1"
		shift 2
	# Upgrade-specific flags (prefixed with upgrade_ to avoid future collisions)
	elif [ "$1" = "--to" ]; then
		[[ "$2" =~ ^- || -z "$2" ]] && aba_abort "missing argument after option $1"
		dist_version_is_valid "$2" "${chan:-$ocp_channel}" || aba_abort "invalid version format '$2' for --to — expected X.Y.Z or X.Y.Z-suffix.N (e.g. 4.22.0, 5.0.0-rc.1)"
		upgrade_to="$2"
		shift 2
	elif [ "$1" = "--cmd" ]; then
		# Note, -c is used for --channel
		cmd=
		shift 
		echo "$1" | grep -q "^-" || cmd="$1"
		[ "$cmd" ] && shift || cmd="get co" # Set default command here
	else
		if echo "$1" | grep -q "^-"; then
			aba_abort "$(basename $0): no such option $1" 
		elif [ "$cur_target" ]; then
			# cur_target already set — additional positionals are make arguments
			# Guard: reject shell metacharacters to prevent eval injection (#1099)
			[[ "$1" =~ ^[a-zA-Z0-9._=-]+$ ]] || aba_abort "invalid argument '$1'"
			BUILD_COMMAND="$BUILD_COMMAND $1"
			aba_debug Command added: BUILD_COMMAND=$BUILD_COMMAND
		else
			cur_target=$1

			case $cur_target in
				setup|remove)
					# Dispatch immediately — pass all remaining args to the tool script
					shift
					_infra_sub="${1:-}"
					[ "$_infra_sub" ] && shift
					case "$_infra_sub" in
						-h|--help|"")
							cat $ABA_ROOT/others/help-setup.txt
							exit 0
							;;
					esac
					case "$cur_target" in
						setup)
							case "$_infra_sub" in
								dns) exec $ABA_ROOT/tools/setup-dns.sh "$@" ;;
								ntp) exec $ABA_ROOT/tools/setup-ntp.sh "$@" ;;
								*)   aba_abort "Usage: aba setup {dns|ntp} [options]" ;;
							esac
							;;
						remove)
							case "$_infra_sub" in
								dns) exec $ABA_ROOT/tools/remove-dns.sh "$@" ;;
								ntp) exec $ABA_ROOT/tools/remove-ntp.sh "$@" ;;
								*)   aba_abort "Usage: aba remove {dns|ntp} [options]" ;;
							esac
							;;
					esac
					;;
				import)
				shift
				exec $ABA_ROOT/scripts/cluster-import.sh "$@"
				;;
			tui|ssh|run|bundle|bundle-primed|info|login|setpassword|shell|terminal|term|getco|unstick|day2|day2-ntp|day2-osus|day2-virt|upgrade|upgrade-mon|shutdown|startup|rescue|create|ls|start|stop|kill|poweroff|delete|refresh|upload|install|write-usb|deploy-primed|deploy|transfer-primed|transfer)
					# These are processed directly in code below, bypassing Make
					:
					;;
				cluster)
					# The cluster Makefile has no cluster target. This command belongs at the repo root.
					if ! grep -q "Top level Makefile" Makefile 2>/dev/null; then
						aba_abort "Run aba cluster from the ABA repo root." \
							"cd $ABA_ROOT && aba cluster --name <name> ..."
					fi
					BUILD_COMMAND="$BUILD_COMMAND $1"
					aba_debug Command added: BUILD_COMMAND=$BUILD_COMMAND
					;;
				*)
					BUILD_COMMAND="$BUILD_COMMAND $1"
					aba_debug Command added: BUILD_COMMAND=$BUILD_COMMAND 
					;;
			esac
		fi
		shift 
	fi
done
	_aba_flush_ops
	_aba_flush_op_sets
}

# --imageset-import was stored before this parse so -v cannot start a fetch first.
if [ -n "${_CLI_IMAGESET:-}" ]; then
	aba_isc_install_user_file "$_CLI_IMAGESET"
fi

aba_parse_args "$@"

# --arch is this command only. bundle also fetches that architecture's CLIs
# and registry installers. save and sync mirror that release.
if [ -n "${ABA_ARCH:-}" ]; then
	case "${cur_target:-}" in
		bundle|bundle-primed)
			# stderr: aba bundle --out - keeps stdout as the tar.
			aba_info "This run builds the $ABA_ARCH release, CLI tarballs, and registry installers." >&2
			;;
		save|sync)
			aba_info "This run mirrors the $ABA_ARCH release." >&2
			;;
		*)
			aba_abort "--arch applies to bundle, save, and sync."
			;;
	esac
fi

# Image flags write images.conf, then a command such as isc runs.
# Operator flags were written during parse. With no command, stop.
# Do not fall through into the interactive installer.
_aba_apply_image_flags
if [ -z "$cur_target" ] && { [ "${#_CLI_IMAGES[@]}" -gt 0 ] || [ "${#_CLI_IMAGE_SETS[@]}" -gt 0 ] || [ -n "${_CLI_OPS_USED:-}" ] || [ -n "${_CLI_OP_SETS_USED:-}" ]; }; then
	exit 0
fi

# Set $platform from aba.conf. An installed cluster keeps its platform in
# state.sh, which wins and sets _from_state=1.
_resolve_cluster_platform() {
	source <(cd "$ABA_ROOT" && normalize-aba-conf)
	_from_state=
	local _installed=
	if _installed=$(cluster_installed_platform "$PWD"); then
		platform=$_installed
		_from_state=1
	fi
}

# Bare metal has no VMs: stop and kill power the servers off through the BMC.
# Arg 1: Redfish ResetType. Exits when the platform is bm, else returns.
_bm_poweroff_if_bm() {
	_resolve_cluster_platform
	[ "$platform" = "bm" ] || return 0
	# Powering off every node when the user asked for a subset would surprise them.
	if [ "${opt_workers:-}${opt_masters:-}" ]; then
		aba_abort "--workers and --masters are not supported on bare metal." \
			"Run the command without them to power off every node in bmc.conf."
	fi
	make -s init
	$ABA_ROOT/scripts/bm-power.sh "$1" || exit $?
	exit
}

# Guard for VM lifecycle targets: validate platform + hypervisor config
_ensure_vm_platform_ready() {
	local _from_state=
	_resolve_cluster_platform
	case "$platform" in
		vmw)
			# A broken link is not an override. The repo file is the default.
			[ -L vmware.conf ] && [ ! -e vmware.conf ] && rm -f vmware.conf
			aba_hv_conf_ready vmware.conf || aba_abort "vmware.conf not found. Run 'aba vmw' first."
			ensure_govc
			;;
		kvm)
			[ -L kvm.conf ] && [ ! -e kvm.conf ] && rm -f kvm.conf
			aba_hv_conf_ready kvm.conf || aba_abort "kvm.conf not found. Run 'aba kvm' first."
			ensure_virsh
			;;
		bm)
			if [ "$_from_state" ]; then
				aba_abort "This cluster was installed on bare metal (platform=bm in state.sh)."
			else
				aba_abort "VM operations require platform=vmw or platform=kvm in aba.conf"
			fi
			;;
		*)   aba_abort "Unknown platform '$platform' in aba.conf" ;;
	esac
	[ -f agent-config.yaml ] || aba_warn "agent-config.yaml not found. Run 'aba cluster' first."
	HV=$platform
}

if [ "$cur_target" ]; then
	aba_debug cur_target=$cur_target

	# In a mirror dir, upgrade means the registry. Run it before the cluster
	# guard and the cluster-only checks below. Cluster dirs are unchanged.
	if [ "$cur_target" = "upgrade" ] && grep -qs '^# Mirror Makefile' "$WORK_DIR/Makefile"; then
		if [ "${upgrade_to:-}${upgrade_dry_run:-}${upgrade_skip_day2:-}${upgrade_allow_not_recommended:-}${upgrade_shell:-}${upgrade_wait:-}${opt_force:-}" ]; then
			aba_abort "--to, --dry-run, --skip-day2, --allow-not-recommended, --shell, --wait and --force apply to cluster upgrade only." \
				"Upgrade the mirror registry with: $(aba_cmd upgrade)"
		fi
		aba_debug "Running: make -sC $WORK_DIR upgrade (mirror registry)"
		exec make -sC "$WORK_DIR" upgrade
	fi

	# --validate: validate name and exit (no side effects)
	if [ "$_cli_validate_only" ] && [ "$cur_target" = "cluster" ]; then
		_valid_cluster_name "$_CLI_CLUSTER_NAME"
		exit $?
	fi

	# Externalized targets require a cluster directory (cluster.conf present).
	# A partial aba/<name> (directory there, cluster.conf gone) is restored
	# in place from its backup. Restoring into a child would nest <name>/<name>.
	case $cur_target in
		info|login|setpassword|shell|terminal|term|getco|unstick|day2|day2-ntp|day2-osus|day2-virt|upgrade|upgrade-mon|shutdown|startup|rescue|create|ls|kill|poweroff|delete|refresh|upload|write-usb|deploy-primed|deploy)
			if [ ! -f cluster.conf ]; then
				_cn=$(basename "$PWD")
				_recreated=false
				case "$_cn" in
					mirror|scripts|cli|templates|tui|build|others|test|ai|tools|rpms|images|catalogs|bundles|docs|devel)
						;;
					*)
						if [ -s ../Makefile ] && grep -q "Top level Makefile" ../Makefile; then
							for _candidate in "$HOME/.aba/clusters/${_cn}."*; do
								if [ -s "$_candidate/state.sh" ] && [ -s "$_candidate/backup/cluster.conf" ]; then
									_bd=$(grep '^base_domain=' "$_candidate/state.sh" 2>/dev/null | head -1 | cut -d= -f2)
									if [ "$_bd" ] && _recreate_cluster_dir "$_cn" "$_bd" .; then
										_recreated=true
										break
									fi
								fi
							done
						fi
						;;
				esac
				$_recreated || aba_abort "Not in a cluster directory. Use 'aba --dir <cluster> $cur_target'."
			fi
			;;
	esac

	# Auto-detect install completion. An ISO with no .install-started is not probed.
	case $cur_target in
		day2|day2-ntp|day2-osus|day2-virt|upgrade|upgrade-mon|shutdown|startup|rescue|unstick)
			if cluster_install_pending "$PWD"; then
				for _aci_try in 1 2 3; do
					auto_complete_install "$PWD" 2>/dev/null || true
					[[ -f .install-complete ]] && break
					[[ $_aci_try -lt 3 ]] && sleep 5
				done
				# Still installing. Ask before talking to a cluster that is not ready.
				if [[ ! -f .install-complete ]]; then
					aba_warn "Cluster has not completed installation."
					ask "Cluster has not completed installation, continue anyway" || exit 1
				fi
			fi
			;;
	esac

	case $cur_target in
		day2-osus|day2-virt|upgrade|upgrade-mon)
			dist_stop_unsupported "$cur_target"
			;;
	esac

	case $cur_target in
		tui)
			echo "Please run 'abatui' (without a space) to launch the TUI." >&2
			exit 1
		;;
		ssh)
			$ABA_ROOT/scripts/ssh-rendezvous.sh ${opt_all:-} ${opt_masters:-} ${opt_workers:-} "$cmd"
			exit 
		;;
		run)
			$ABA_ROOT/scripts/oc-command.sh "$cmd"
			exit 
		;;
		bundle)
			aba_debug Running: $ABA_ROOT/scripts/make-bundle.sh -o "$opt_out" $opt_force $opt_light $opt_primed
			eval $ABA_ROOT/scripts/make-bundle.sh $opt_out $opt_force $opt_light $opt_primed
			exit 
		;;
		bundle-primed)
			aba_debug "Running: aba bundle-primed"
			eval $ABA_ROOT/scripts/make-bundle.sh $opt_out $opt_force $opt_light --primed
			exit
		;;
		deploy-primed|deploy)
			$ABA_ROOT/scripts/deploy-primed.sh
			exit
		;;
		transfer-primed|transfer)
			$ABA_ROOT/scripts/transfer-primed.sh
			exit
		;;
		status)
			if [ "$PWD" = "$ABA_ROOT" ]; then
				# Top-level: repo status
				$ABA_ROOT/scripts/repo-status.sh ${opt_all:-} ${opt_shell:-}
				exit
			elif [ -f cluster.conf ]; then
				# Inside a cluster dir
				$ABA_ROOT/scripts/cluster-status.sh --dir "$PWD" ${opt_shell:-}
				exit
			fi
			# Inside mirror dir — fall through to Make dispatch
		;;
		info)
			$ABA_ROOT/scripts/cluster-info.sh
			exit
		;;
		login)
			$ABA_ROOT/scripts/show-cluster-login.sh
			exit
		;;
		setpassword)
			# A password on the command line would be ignored and left in the shell history.
			if [ -n "${BUILD_COMMAND:-}" ]; then
				aba_abort "setpassword reads the new password from standard input." \
					"Pipe it in: printf '%s\n' '<password>' | aba -d <cluster> setpassword"
			fi
			$ABA_ROOT/scripts/cluster-set-password.sh
			exit
		;;
		shell)
			source <(normalize-cluster-conf)
			# iso-agent-based/kubeconfig in this cluster directory, overwritten
			# each time. The user can open that path. It is not auth/kubeconfig
			# or auth.backup: an expiring token must not become their current
			# context. ~/.aba/tmp is an ABA working area and is not shown.
			# --no-api: the admin certificate is already in that file. Reaching
			# the API is aba startup's retry, once the machines are on.
			use_cluster_auth --keep --no-api || aba_abort "No kubeconfig found. Is the cluster installed?"
			printf 'export KUBECONFIG=%q\n' "$KUBECONFIG"
			exit
		;;
	terminal|term)
		exec $ABA_ROOT/scripts/cluster-terminal.sh
	;;
		getco)
			ensure_oc
			source <(normalize-cluster-conf)
			use_cluster_auth || aba_abort "No kubeconfig found. Is the cluster installed?"
			cluster_api_reachable "$KUBECONFIG" || aba_abort "Cluster API is not reachable. Is the cluster running?"
			OC="oc --kubeconfig $KUBECONFIG"
			aba_debug "Running: $OC get clusterversion"
			$OC get clusterversion
			echo
			aba_debug "Running: $OC get co"
			$OC get co
			exit
		;;
		unstick)
			$ABA_ROOT/scripts/cluster-unstick.sh
			exit
		;;
		write-usb)
			$ABA_ROOT/scripts/cluster-write-usb.sh
			exit
		;;
		cluster-version)
			$ABA_ROOT/scripts/cluster-version.sh
			exit
		;;
		day2)
			_rc=0
			$ABA_ROOT/scripts/day2.sh || _rc=$?
			[ "$_rc" -eq 0 ] && auto_complete_install "$PWD"
			exit $_rc
		;;
		day2-ntp)
			_rc=0
			$ABA_ROOT/scripts/day2-config-ntp.sh || _rc=$?
			[ "$_rc" -eq 0 ] && auto_complete_install "$PWD"
			exit $_rc
		;;
		day2-osus)
			_rc=0
			$ABA_ROOT/scripts/day2-config-osus.sh || _rc=$?
			[ "$_rc" -eq 0 ] && auto_complete_install "$PWD"
			exit $_rc
		;;
		day2-virt)
			_rc=0
			$ABA_ROOT/scripts/day2-config-virt.sh || _rc=$?
			[ "$_rc" -eq 0 ] && auto_complete_install "$PWD"
			exit $_rc
		;;
		upgrade)
			upgrade_args=()
			[ "$upgrade_to" ] && upgrade_args+=(--to "$upgrade_to")
			[ "$opt_force" ] && upgrade_args+=(--force)
			[ "$upgrade_dry_run" ] && upgrade_args+=($upgrade_dry_run)
			[ "$upgrade_skip_day2" ] && upgrade_args+=($upgrade_skip_day2)
			[ "$upgrade_shell" ] && upgrade_args+=($upgrade_shell)
			[ "$upgrade_allow_not_recommended" ] && upgrade_args+=($upgrade_allow_not_recommended)
			_rc=0
			$ABA_ROOT/scripts/cluster-upgrade.sh "${upgrade_args[@]}" || _rc=$?
			[ "$_rc" -eq 0 ] && auto_complete_install "$PWD"

			# --wait: keep monitoring until the upgrade completes
			if [ "$upgrade_wait" ] && [ "$_rc" -eq 0 ]; then
				_mon_args=()
				[ "$upgrade_to" ] && _mon_args+=(--to "$upgrade_to")
				$ABA_ROOT/scripts/cluster-upgrade-mon.sh "${_mon_args[@]}" || true
			fi

			exit $_rc
		;;
		upgrade-mon)
			_mon_args=()
			[ "$upgrade_to" ] && _mon_args+=(--to "$upgrade_to")
			$ABA_ROOT/scripts/cluster-upgrade-mon.sh "${_mon_args[@]}"
			exit
		;;
		shutdown)
			eval $BUILD_COMMAND
			$ABA_ROOT/scripts/cluster-graceful-shutdown.sh wait=$wait
			_shutdown_rc=$?
			exit "$_shutdown_rc"
		;;
		startup)
			$ABA_ROOT/scripts/cluster-startup.sh
			exit
		;;
		rescue)
			$ABA_ROOT/scripts/cluster-rescue.sh
			exit
		;;
		create)
			eval $BUILD_COMMAND
			_ensure_vm_platform_ready
			$ABA_ROOT/scripts/${HV}-exists.sh || $ABA_ROOT/scripts/${HV}-create.sh $start || exit $?
			# Sync Make stamp files: VMs exist, so all prior steps (poweroff, upload,
			# refresh) are logically complete. Without these, a subsequent 'aba bootstrap'
			# or 'aba install' would re-run the entire chain and destroy the running VMs.
			touch .vms-stopped .iso-uploaded .vms-ready
			exit
		;;
		ls)
			_ensure_vm_platform_ready
			exec_cmd="make -s init"
			aba_debug "Running: $exec_cmd (ls)"
			$exec_cmd
			# vm_ls prints "No resources" only after the hypervisor says the
			# domains are absent. A failed query must not look like success.
			$ABA_ROOT/scripts/${HV}-ls.sh
			exit
		;;
		start)
			# Cluster VM start (requires cluster.conf); otherwise fall through to Makefile
			if [ -f cluster.conf ]; then
				eval $BUILD_COMMAND
				_ensure_vm_platform_ready
				exec_cmd="make -s init"
				aba_debug "Running: $exec_cmd (start)"
				$exec_cmd
				$ABA_ROOT/scripts/${HV}-start.sh workers=$workers masters=$masters || exit $?
				exit
			fi
			BUILD_COMMAND="start $BUILD_COMMAND"
		;;
		stop)
			# Cluster VM stop (requires cluster.conf); otherwise fall through to Makefile
			if [ -f cluster.conf ]; then
				eval $BUILD_COMMAND
				_bm_poweroff_if_bm GracefulShutdown
				_ensure_vm_platform_ready
				exec_cmd="make -s init"
				aba_debug "Running: $exec_cmd (stop)"
				$exec_cmd
				$ABA_ROOT/scripts/${HV}-stop.sh wait=$wait workers=$workers masters=$masters
				exit
			fi
			BUILD_COMMAND="stop $BUILD_COMMAND"
		;;
		kill|poweroff)
			_bm_poweroff_if_bm ForceOff
			_ensure_vm_platform_ready
			exec_cmd="make -s init"
			aba_debug "Running: $exec_cmd (kill)"
			$exec_cmd
			$ABA_ROOT/scripts/${HV}-kill.sh || exit $?
			exit
		;;
		delete)
			# Kill any running openshift-install monitoring this cluster
			_oi_pids=""
			for _pid in $(pgrep -f "openshift-install.*agent.*wait-for" 2>/dev/null); do
				[ "$(readlink /proc/$_pid/cwd 2>/dev/null)" = "$PWD" ] && _oi_pids="$_oi_pids $_pid"
			done
			_oi_pids="${_oi_pids# }"                         # trim leading space
			if [ "$_oi_pids" ]; then
				aba_info "Stopping active install monitor (PID:$_oi_pids)"
				kill $_oi_pids 2>/dev/null || true
				sleep 1
				kill -9 $_oi_pids 2>/dev/null || true
			fi

			# init may fail on corrupted state — non-fatal for delete
			make -s init 2>/dev/null || aba_warn "Cluster .init failed — proceeding with best-effort delete."

			source <(cd "$ABA_ROOT" && normalize-aba-conf)
			if _installed=$(cluster_installed_platform "$PWD"); then
				platform=$_installed
			fi
			case "$platform" in
				vmw|kvm)
					# Best-effort: missing vmware.conf/kvm.conf must not block cleanup —
					# vmw-delete.sh / kvm-delete.sh handle missing config gracefully.
					( _ensure_vm_platform_ready ) 2>/dev/null || aba_warn "vmware.conf/kvm.conf not found — proceeding with best-effort delete."
					$ABA_ROOT/scripts/${platform}-delete.sh || exit $?
					;;
				bm)
					aba_info "Bare-metal: no VMs to delete. Removing cluster state."
					;;
				*)
					aba_abort "Unknown platform '$platform' in aba.conf"
					;;
			esac
			# Clean up externalized state (~/.aba/clusters/<name>.<domain>/)
			source <(normalize-cluster-conf) 2>/dev/null || true
			_del_sd=$(cluster_state_dir "${cluster_name:-}" "${base_domain:-}")

			# Remove ABA-managed DNS records for this cluster (no-op if not using ABA DNS)
			$ABA_ROOT/scripts/infra-dns.sh remove-cluster "${cluster_name:-}" "${base_domain:-}"

			if [ "$_del_sd" ] && [ -d "$_del_sd" ]; then
				rm -rf "$_del_sd"
				aba_info "Cluster state removed"
				aba_debug "State dir: $_del_sd"
			fi
			# Clean generated artifacts so next install starts fresh from current config.
			# force=1: .install-complete may still exist until clean removes it; VMs are already gone.
			make -s clean force=1 || true
			# --force: remove the entire cluster directory (for clean re-creation)
			if [ "$opt_force" ]; then
				_cdir="$PWD"
				cd ..
				rm -rf "$_cdir"
				aba_info "Cluster directory removed: $_cdir"
			fi
			exit
		;;
		install)
			# `aba install` is already the full Make goal. --step would turn it
			# into `make install target=iso`, which is `aba install iso`.
			# A stage is its own command (`aba iso`). `aba cluster -s` is how
			# creation selects a goal.
			if echo " $BUILD_COMMAND " | grep -q " target="; then
				aba_abort "--step cannot be used with install." \
					"aba install is the full install." \
					"A single stage is its own command: aba iso, aba upload, aba create --start, aba mon." \
					"To create a cluster directory and run a stage: aba cluster -s iso"
			fi
			# Guard: install needs a cluster, mirror, or cli directory
			if [ ! -f cluster.conf ] && [ ! -f mirror.conf ] && [ "$(basename "$PWD")" != "cli" ]; then
				aba_abort "'install' requires a cluster or mirror directory." \
					"To install ABA itself:    ./install" \
					"To install a mirror:      aba -d mirror install" \
					"To install a cluster:     aba -d <cluster> install" \
					"To install CLI tools:     aba -d cli install"
			fi
			# Idempotent install: if cluster is already installed, succeed
			# without invoking make (avoids cascading dependency rebuilds
			# that could recreate VMs on an already-running cluster).
			if [ -f .install-complete ]; then
				# On VM platforms, verify VMs still exist. If they were
				# deleted outside ABA, the markers are stale and the user
				# would otherwise be sent in circles (install→startup→install).
				_install_vms_gone=
				case "${platform:-}" in
					vmw|kvm)
						_vm_rc=0
						$ABA_ROOT/scripts/${platform}-exists.sh 2>/dev/null || _vm_rc=$?
						[ "$_vm_rc" -eq 1 ] && _install_vms_gone=1
						;;
				esac
				if [ "$_install_vms_gone" ]; then
					aba_warn "Cluster was installed but VMs no longer exist (deleted outside ABA?)."
					aba_info "To re-install: '$(aba_cmd delete)' then '$(aba_cmd install)'."
					exit 0
				fi
				if [ -f .shutdown.log ]; then
					aba_info "Cluster is installed but shut down. Run '$(aba_cmd startup)' to power it on."
				else
					aba_info "Cluster already installed. Nothing to do."
				fi
				aba_info "To re-install: '$(aba_cmd delete)' then '$(aba_cmd install)'."
				exit 0
			fi
			# Not yet installed — re-add target and fall through to generic make block
			BUILD_COMMAND="install $BUILD_COMMAND"
		;;
		refresh)
			eval $BUILD_COMMAND
			_ensure_vm_platform_ready
			exec_cmd="make -s init"
			aba_debug "Running: $exec_cmd (refresh)"
			$exec_cmd
			$ABA_ROOT/scripts/${HV}-refresh.sh workers=$workers masters=$masters || exit $?
			# Sync Make stamp files: refresh = delete + create, so all VM-related steps
			# are logically complete.
			touch .vms-stopped .iso-uploaded .vms-ready
			exit
		;;
		upload)
			_ensure_vm_platform_ready
			exec_cmd="make -s init"
			aba_debug "Running: $exec_cmd (upload)"
			$exec_cmd
			if "$ABA_ROOT/scripts/${HV}-exists.sh" 2>/dev/null; then
				ask "VMs exist and must be powered off before uploading the ISO. Power off" || exit 1
				$ABA_ROOT/scripts/${HV}-kill.sh || true
			fi
			$ABA_ROOT/scripts/${HV}-upload.sh || exit $?
			# Sync Make stamp files: upload implies poweroff already happened.
			touch .vms-stopped .iso-uploaded
			exit
		;;
	esac
fi

aba_debug "interactive_mode=[$interactive_mode]"

# Sanitize $BUILD_COMMAND
BUILD_COMMAND=$(echo "$BUILD_COMMAND" | tr -s " " | sed -E -e "s/^ //g" -e "s/ $//g")

# Default mirror name to "mirror" (not Makefile's "standard" which is for clusters)
if [ "$cur_target" = "mirror" ] && ! echo "$BUILD_COMMAND" | grep -q "name="; then
	BUILD_COMMAND="$BUILD_COMMAND name='mirror'"
fi

# Auto-inject 'register' target when --pull-secret-mirror and --ca-cert are given without an explicit target
if echo "$BUILD_COMMAND" | grep -q "pull_secret_mirror=" && echo "$BUILD_COMMAND" | grep -q "ca_cert="; then
	if [ -z "$cur_target" ]; then
		BUILD_COMMAND="register $BUILD_COMMAND"
	fi
fi

aba_debug "ABA_ROOT=[$ABA_ROOT]" 
aba_debug "BUILD_COMMAND=[$BUILD_COMMAND]" 

# Do not execute interactive mode if args are provided and no make command to run.
# FIXME: Would it be better to run interactive mode before the 2nd while loop at the top?!
[ "$have_args" -a ! "$BUILD_COMMAND" ] && exit 0

# We want interactive mode if aba is running at the top of the repo and without any args
[ ! "$BUILD_COMMAND" -a "$ABA_ROOT" = "." ] && interactive_mode=1

if [ ! "$interactive_mode" ]; then
	# Only run make if there's a target
	if [ "$BUILD_COMMAND" ]; then

		if [ "$DEBUG_ABA" ]; then
			aba_debug ask=$ask DEBUG_ABA=$DEBUG_ABA INFO_ABA=$INFO_ABA
			aba_debug "Running: \"make $BUILD_COMMAND\" from directory: $PWD" 
			#aba_debug -n "Pausing 5s ... [Return to continue]:"
			#read -t 5 || echo  # Need to remove since we now write to a trace file

			# eval is needed here since $BUILD_COMMAND should not be evaluated/processed (it may have ' or " in it)
			eval make $BUILD_COMMAND
		else
			# eval needed since $BUILD_COMMAND should not be evaluated/processed (it may have ' or " in it)
			# Run make in silent mode
			aba_debug ask=$ask
			aba_debug "Running: \"make -s $BUILD_COMMAND\" from directory: $PWD" 
			eval make -s $BUILD_COMMAND
		fi
	fi
	ret=$?
	aba_debug "Exiting $0 with code $ret"
	exit $ret # Important that we exit here with exit code from the above make command
fi

# Change to the top level repo directory
cd "$ABA_ROOT"

aba_debug "Running aba interactive mode ..."

# ###########################################
# From now on it's all considered INTERACTIVE

# If in interactive mode then ensure all prompts are active!
### replace-value-conf aba.conf ask true   # Do not make this permanent!
source <(normalize-aba-conf)
export ask=1  # In interactive mode let's use the safe option!
export ASK_OVERRIDE=  # Do NOT override $ask, even if $ask is false (re-read from aba.conf - omg this needs to be simplified!)
export ASK_ALWAYS=1   # Force to always ask, no matter the $ask or $ASK_OVERRIDE !!

sed "s/VERSION/v$ABA_VERSION/" others/message.txt

##############################################################################################################################
# Determine if this is an "aba bundle" or just a clone from GitHub

if [ -f .bundle ]; then
	# aba is running on the internal bastion, in 'bundle mode'.

	# make & jq are needed below and in the next steps. Best to install all at once.
	"$ABA_ROOT/scripts/install-rpms.sh" internal

	# Start extracting all CLI binaries and mirror-registry in parallel (tarballs already in bundle)
	# These run in background and will be ready when user runs commands that need them
	
	"$ABA_ROOT/scripts/cli-install-all.sh"                                    # Start: CLI extractions. Wait: ensure_oc() etc in include_all.sh
	run_once -i "$TASK_INST_QUAY_REG" -- "${CMD_INST_QUAY_REG[@]}"  # Start: Quay extract. Wait: ensure_quay_registry() in include_all.sh

	echo_yellow "ABA install bundle detected for OpenShift v$ocp_version."

	# Check if tar files are already in place
	if [ ! "$(ls mirror/data/mirror_*tar 2>/dev/null)" ]; then
		{
			echo
			aba_warn -p "IMPORTANT" \
				"The Image-set archive file(s) (ISA image payload) are not included in this install bundle." \
				"The ISA file(s) were left out of the install bundle during its creation and *must be*" \
				"moved or copied into the install bundle under the aba/mirror/data directory before continuing!"
			echo
			echo_white "Example (copy ISA from portable media):" 
			echo_white "  cp /path/to/portable/media/mirror_*.tar aba/mirror/data/" 
			echo_white "Run aba again for further instructions." 
		} >&2

		exit 0
	else
		{
			echo 
			echo_yellow "This bundle is ready to install OpenShift in your disconnected environment." 
		} >&2
	fi

	echo 
	echo_yellow "Instructions"
	echo
	echo_yellow "IMPORTANT: Review the values in aba.conf and update them to ensure they are complete and correctly match your disconnected environment."

	echo_white "Existing values in aba.conf:"
	to_output=$(normalize-aba-conf | sed -e "s/^export //g" -e "/^pull_secret_file=.*/d")  # In disco env, no need to show pull-secret.
	output_table 3 "$to_output"

	echo
	echo_white "Next steps:"
	echo_white "Set up a mirror registry and load it with the required container images from this install bundle."
	echo_white "ABA can deploy the 'Mirror Registry for Red Hat OpenShift' (Quay) or use an existing container registry."
	echo_white "As an alternative, ABA can also install a Docker registry. See the README.md FAQ for instructions."

	[ ! "$domain" ] && domain=example.com  # Just in case
	echo
	echo_white "Examples:"
	echo_white "To install the registry on the local machine, accessible via $(hostname -s).$domain, run:"
	echo_white "  aba -d mirror load -H $(hostname -s).$domain --retry 2"
	echo
	echo_white "To install the (docker) registry on a remote host, specify the SSH key (and optionally the remote user) to access the host, run:"
	echo_white "  aba -d mirror load -H remote-registry.$domain --vendor docker -k '~/.ssh/id_rsa' -U user --retry"
	echo
	echo_white "If unsure, run:"
	echo_white "  aba -d mirror install                 # to configure and/or install Quay."
	echo
	echo_white "Once the mirror registry is installed/configured, verify authentication with:"
	echo_white "  aba -d mirror verify"
	echo
	echo_white "For more, run: aba load --help"

	exit 0
fi


# Fresh GitHub clone of ABA repo detected!

##############################################################################################################################
# Determine OpenShift channel

[ "$ocp_channel" = "eus" ] && ocp_channel=stable  # btw .../ocp/eus/release.txt does not exist!

#if [ "$ocp_channel" ]; then
#	#echo_white "OpenShift update channel is defined in aba.conf as '$ocp_channel'."
#	echo_white "OpenShift update channel is set to '$ocp_channel' in aba.conf."
#else

	aba_debug "Fetching OpenShift version data in background ..."
	# Start: shared tip tasks (same cmd strings as TUI — see aba_version_fetch_start).
	# Wait: ~80 lines below via aba_version_fetch_wait.
	aba_version_fetch_start

	# Start: download+install oc-mirror in background. Wait: ensure_oc_mirror()
	aba_debug "Installing oc-mirror in the background ..."
	PLAIN_OUTPUT=1 run_once -i "$TASK_INST_OC_MIRROR"			-- "${CMD_INST_OC_MIRROR[@]}"

	# Check Internet connectivity to required sites (using shared function)
	aba_info "Checking Internet connectivity to required sites..."
	
	if ! check_internet_connectivity "aba"; then
		aba_abort \
			"Cannot access required sites: $FAILED_SITES" \
			"" \
			"Error details:" \
			"  $ERROR_DETAILS" \
			"" \
			"Ensure you have Internet access to download the required images." \
			"To get started with ABA run it on a connected workstation/laptop with Fedora, RHEL or CentOS Stream and try again." \
			"" \
			"Required sites:                                Other sites:" \
			"   mirror.openshift.com                           docker.io" \
			"   api.openshift.com                              docker.com" \
			"   registry.redhat.io                             hub.docker.com" \
			"   quay.io and *.quay.io                          index.docker.io" \
			"   console.redhat.com" \
			"   registry.access.redhat.com"
	fi
	
	# Only show success message if we actually checked (not from cache)
	if [[ "$checking_connectivity" == "true" ]]; then
		aba_debug "Connectivity check passed - all sites accessible"
		aba_info "  ✓ All required sites accessible"
	else
		aba_debug "Connectivity check skipped - using cached results"
	fi

	[ "$ocp_channel" ] && ch_def=${ocp_channel:0:1} || ch_def=s  # Set the default 

	while true; do
		aba_info -n "Which OpenShift update channel do you want to use? (c)andidate, (f)ast or (s)table [$ch_def]: "
		read -r ans

		[ ! "$ans" ] && ans=$ch_def

		case "$ans" in
			"s"|"S")
			        ocp_channel="stable"
				break
			;;
			"f"|"F")
				ocp_channel="fast"
				break
			;;
			"c"|"C")
				ocp_channel="candidate"
				break
			;;
			*)
				echo_red "Invalid choice. Please enter f, s, or c."
			;;
		esac
	done

	replace-value-conf -q -n ocp_channel -v $ocp_channel -f "$ABA_ROOT/aba.conf"
	aba_info "'ocp_channel' set to '$ocp_channel' in aba.conf"

#fi

##############################################################################################################################
# Determine OpenShift version 

#if [ "$ocp_version" ]; then
#	#echo_white "OpenShift version is defined in aba.conf as '$ocp_version'."
#	echo_white "OpenShift version is set to '$ocp_version' in aba.conf."
#else

	echo_white -n "Fetching available versions ..."
	# Wait: tip tasks started above via aba_version_fetch_start
	if ! aba_version_fetch_wait "$ocp_channel"; then
		error_msg=$(run_once -e -i "ocp:${ocp_channel}:latest_version")
		[ -z "$error_msg" ] && error_msg=$(run_once -e -i "ocp:${ocp_channel}:latest_version_previous")
		aba_abort "Failed to fetch $(dist_display) versions from Cincinnati API:\n$error_msg\n\nPlease check network/DNS and try again."
	fi
#	if [ "$ocp_channel" = "stable" ]; then
#		run_once -w -i ocp:stable:latest_version
#		run_once -w -i ocp:stable:latest_version_previous
#	elif [ "$ocp_channel" = "fast" ]; then
#		run_once -w -i ocp:fast:latest_version
#		run_once -w -i ocp:fast:latest_version_previous
#	elif [ "$ocp_channel" = "candidate" ]; then
#		run_once -w -i ocp:candidate:latest_version
#		run_once -w -i ocp:candidate:latest_version_previous
#	fi

	##############################################################################################################################
	# Fetch release.txt

#	aba_debug "Looking up release at https://mirror.openshift.com/pub/openshift-v4/$ARCH/clients/ocp/$ocp_channel/release.txt"

#	if ! release_text=$(curl -f --connect-timeout 30 --retry 8 -sSL https://mirror.openshift.com/pub/openshift-v4/$ARCH/clients/ocp/$ocp_channel/release.txt); then
#		[ "$TERM" ] && tput el1 && tput cr
#		aba_abort "failed to access https://mirror.openshift.com/pub/openshift-v4/$ARCH/clients/ocp/$ocp_channel/release.txt" 
#	fi

	## Get the latest stable OpenShift version number, e.g. 4.14.6
	#channel_ver=$(echo "$release_text" | grep -E -o "Version: +[0-9]+\.[0-9]+\.[0-9]+" | awk '{print $2}')
	aba_debug "Looking up latest version using fetch_latst_version() $ocp_channel"
	channel_ver=$(fetch_latest_version "$ocp_channel") || true
	default_ver=$channel_ver

	aba_debug "Looking up previous version using fetch_previous_version() $ocp_channel"

	channel_ver_prev=$(fetch_previous_version "$ocp_channel") || true

	# Third choice. Stable and fast prompts stay as they were; candidate can offer the extra minor.
	channel_ver_older=""
	if [ "$ocp_channel" = "candidate" ]; then
		channel_ver_older=$(fetch_older_version candidate) || true
		[ "$channel_ver_older" = "$channel_ver" ] && channel_ver_older=""
		[ "$channel_ver_older" = "$channel_ver_prev" ] && channel_ver_older=""
	fi

	# Determine any already installed tool versions
	which openshift-install >/dev/null 2>&1 && cur_ver=$(openshift-install version | grep ^openshift-install | grep -E -o "[0-9]+\.[0-9]+\.[0-9]+")
	[ "$ocp_version" ] && cur_ver=$ocp_version  # prioritize the current version as defined in aba.conf

	# If openshift-install is already installed, then offer that version also
	[ "$cur_ver" ] && or_ret="or [current version] " && default_ver=$cur_ver

	[ "$TERM" ] && tput el1 && tput cr

	aba_info "Which version of OpenShift do you want to install?"

	target_ver=
	while true
	do
		# Exit loop if release version exists
		if [ "$target_ver" ]; then
			aba_debug "Validating user input: target_ver=[$target_ver]"
			if _is_version_string "$target_ver"; then
				# Validate version against Cincinnati graph (includes pre-release on candidate channel)
				minor=$(_ver_minor "$target_ver")
				aba_debug "Detected x.y.z format, extracting minor: $minor"
				
				# Fetch all versions for this channel-minor (may fail if minor doesn't exist)
				aba_debug "Fetching all versions for $ocp_channel/$minor"
				if all_versions=$(fetch_all_versions "$ocp_channel" "$minor" 2>/dev/null) && [ -n "$all_versions" ]; then
					aba_debug "Successfully fetched version list ($(echo "$all_versions" | wc -l) versions)"
					if echo "$all_versions" | grep -qx "$target_ver"; then
						aba_debug "Version $target_ver validated successfully"
						_is_prerelease "$target_ver" && aba_warn "Pre-release version '$target_ver' — not for production use."
						break
					else
						aba_debug "Version $target_ver not found in version list"
						echo_red "Version $target_ver not found in $ocp_channel channel" >&2
						echo_red "" >&2
						echo_red "This version is either invalid or has reached End-of-Life." >&2
						echo_red "" >&2
						echo_red "Try:" >&2
						[ -n "$channel_ver" ] && echo_red "  • Latest: $channel_ver (press 'l')" >&2
						[ -n "$channel_ver_prev" ] && echo_red "  • Previous: $channel_ver_prev (press 'p')" >&2
						[ -n "$channel_ver_older" ] && echo_red "  • Older: $channel_ver_older (press 'o')" >&2
						echo_red "  • List all: aba ocp-versions" >&2
						target_ver=""  # Reset to loop again
					fi
				else
					aba_debug "Failed to fetch versions for $ocp_channel/$minor (minor doesn't exist)"
					echo_red "Version $target_ver not found in $ocp_channel channel" >&2
					echo_red "" >&2
					echo_red "OpenShift $minor does not exist or has reached End-of-Life." >&2
					echo_red "" >&2
					echo_red "Try:" >&2
					[ -n "$channel_ver" ] && echo_red "  • Latest: $channel_ver (press 'l')" >&2
					[ -n "$channel_ver_prev" ] && echo_red "  • Previous: $channel_ver_prev (press 'p')" >&2
					[ -n "$channel_ver_older" ] && echo_red "  • Older: $channel_ver_older (press 'o')" >&2
					echo_red "  • List all: aba ocp-versions" >&2
					target_ver=""  # Reset to loop again
				fi
			else
				aba_debug "Invalid format: $target_ver (not x.y or x.y.z or x.y.z-pre.N)"
				echo_red "Invalid input. Enter a valid OpenShift version (e.g., 4.18.10, 4.18, or 4.22.0-rc.1)." >&2
				target_ver=""  # Reset to loop again
			fi
		fi

		[ "$channel_ver" ] && or_s="or $channel_ver (l)atest "
		[ "$channel_ver_prev" ] && or_p="or $channel_ver_prev (p)revious "
		or_o=""
		_keys="l/p"
		if [ "$channel_ver_older" ]; then
			or_o="or $channel_ver_older (o)lder "
			_keys="l/p/o"
		fi

		aba_info -n "Enter x.y.z or x.y version $or_s$or_p$or_o(<version>/$_keys/Enter) [$default_ver]: "
		read target_ver

		[ ! "$target_ver" ] && target_ver=$default_ver && aba_debug "Using default: $default_ver"
		[ "$target_ver" = "l" -a "$channel_ver" ] && target_ver=$channel_ver && aba_debug "User selected latest: $channel_ver"
		[ "$target_ver" = "p" -a "$channel_ver_prev" ] && target_ver=$channel_ver_prev && aba_debug "User selected previous: $channel_ver_prev"
		[ "$target_ver" = "o" -a "$channel_ver_older" ] && target_ver=$channel_ver_older && aba_debug "User selected older: $channel_ver_older"

		# If user enters just a point version, x.y, fetch the latest .z value for that point version of OpenShift
		if _is_minor_version "$target_ver"; then
			aba_debug "Detected x.y format, resolving to latest z-stream: $target_ver"
			resolved_ver=$(fetch_latest_z_version "$ocp_channel" "$target_ver") || true
			if [ -n "$resolved_ver" ]; then
				aba_debug "Resolved $target_ver -> $resolved_ver"
				target_ver="$resolved_ver"
			else
				aba_debug "Failed to resolve $target_ver (minor doesn't exist)"
				echo_red "Version $target_ver not found in $ocp_channel channel" >&2
				echo_red "" >&2
				echo_red "This version is either invalid or has reached End-of-Life." >&2
				echo_red "" >&2
				echo_red "Try:" >&2
				[ -n "$channel_ver" ] && echo_red "  • Latest: $channel_ver (press 'l')" >&2
				[ -n "$channel_ver_prev" ] && echo_red "  • Previous: $channel_ver_prev (press 'p')" >&2
				[ -n "$channel_ver_older" ] && echo_red "  • Older: $channel_ver_older (press 'o')" >&2
				echo_red "  • List all: aba ocp-versions" >&2
				target_ver=""  # Reset to loop again
			fi
		fi
	done

	# Update the conf file
	aba_debug "Updating aba.conf with validated version: $target_ver"
	replace-value-conf -q -n ocp_version -v $target_ver -f "$ABA_ROOT/aba.conf"
	aba_info "'ocp_version' set to '$target_ver' in aba.conf"
#fi

# Now we know the desired openshift version...

# Trigger download of all CLI binaries (oc-mirror needed for mirror save/sync/load)
# Note: Non-interactive mode already started these at line ~205
# Note: Another place this is checked is in "scripts/reg-save.sh"
"$ABA_ROOT/scripts/cli-download-all.sh"

# Fetch the operator indexes (in the background to save time).
# Use new helper function for parallel catalog downloads (runs in background)
# NOTE: catalogs use podman extraction (no oc-mirror dependency)
ocp_ver_short=$(_ver_minor "$target_ver")  # Extract major.minor (e.g., 4.20.8 -> 4.20, 4.22.0-rc.1 -> 4.22)
download_all_catalogs "$ocp_ver_short"
# Note: Catalogs wait/check happens in scripts that actually need them
# (e.g., reg-create-imageset-config.sh, download-and-wait-catalogs.sh)

# Start: download registry vendor binaries (per-vendor, non-blocking). Wait: ensure_quay_registry() / save target
start_all_registry_downloads

# make & jq are needed below and in the next steps 
"$ABA_ROOT/scripts/install-rpms.sh" external

# Just in case, check the target ocp version in aba.conf matches any existing versions defined in oc-mirror imageset config files. 
# FIXME: Any better way to do this?! .. or just keep this check in 'aba -d mirror sync' and 'aba -d mirror save' (i.e. before we d/l the images
{
	install_rpms make || exit 1
	make -s -C mirror checkversion 
} || exit 

##############################################################################################################################
source <(normalize-aba-conf)
verify-aba-conf || aba_abort "$_ABA_CONF_ERR"
export ask=1 # Must set for interactive mode!

##############################################################################################################################
# Determine editor

if [ ! "$editor" ]; then
	echo
	def_editor="${EDITOR:-${VISUAL:-vi}}"

	echo    "ABA uses an editor to aid in the workflow."
	echo_yellow -n "Enter your preferred editor or set to 'none' if you prefer to edit manually! ('vi', 'emacs', 'nano' etc or 'none')? [$def_editor]: "
	read new_editor

	[ ! "$new_editor" ] && new_editor=$def_editor  # default

	if [ "$new_editor" != "none" ]; then
		if ! which $new_editor >/dev/null 2>&1; then
			aba_abort "editor '$new_editor' command not found! Please install your preferred editor and try again!" 
		fi
	fi

	replace-value-conf -n editor -v "$new_editor" -f "$ABA_ROOT/aba.conf"
	export editor=$new_editor
fi

##############################################################################################################################
# Allow edit of aba.conf

if [ ! -f .aba.conf.seen ]; then
	if edit_file aba.conf "Edit aba.conf to set global values, e.g. platform type & base domain. Network values will be auto-detected at cluster install if not set here"; then
		# If edited/seen, no need to ask again.
		touch .aba.conf.seen
	else
		touch .aba.conf.seen
		exit 0
	fi
fi

##############################################################################################################################
# Determine pull secret

if grep -qi "registry.redhat.io" $pull_secret_file 2>/dev/null; then
	if jq empty $pull_secret_file; then
		aba_info "Pull secret found at '$pull_secret_file'."
		
		# Validate pull secret by testing authentication with registry.redhat.io
		aba_info -n "Validating pull secret authentication..."
		if validate_pull_secret "$pull_secret_file" >/dev/null 2>&1; then
			echo_white " ✓ Authentication successful"
		else
			echo
			# validate_pull_secret already outputs detailed error with [ABA] prefix
			validate_pull_secret "$pull_secret_file" >/dev/null || true  # Show stderr, ignore exit code
			echo >&2
			aba_info "This may mean:" >&2
			aba_info "  • Pull secret is expired (download new from console.redhat.com)" >&2
			aba_info "  • Invalid credentials" >&2
			aba_info "  • Network/DNS issue" >&2
			echo >&2
			aba_info "Get your pull secret from: https://console.redhat.com/openshift/downloads#tool-pull-secret" >&2
			echo >&2
			aba_abort "Pull secret validation failed. Please fix and try again."
		fi
	else
		aba_abort "pull secret file syntax error: $pull_secret_file!" 
	fi
else
	aba_abort \
		"No Red Hat pull secret file found at '$pull_secret_file'!" \
		"" \
		"To allow access to the Red Hat image registry, download your Red Hat pull secret and store it in the file '$pull_secret_file' and try again!" \
		"Get your pull secret from: https://console.redhat.com/openshift/downloads#tool-pull-secret (select 'Tokens' in the pull-down)"
fi

##############################################################################################################################
# Determine air-gapped

echo
echo       "Fully Disconnected (air-gapped)"
echo_white "If you plan to install OpenShift in a fully disconnected (air-gapped) environment, ABA can download all required components—including"
echo_white "the Quay mirror registry install file, container images, and CLI install files—and package them into an install bundle that you can"
echo_white "transfer into your disconnected environment."

aba_debug ask=$ask ASK_OVERRIDE=$ASK_OVERRIDE

if ask "Install OpenShift into a fully disconnected network environment"; then
	echo
	echo_yellow "Instructions for a fully disconnected installation"
	echo
	echo_white "Run: aba bundle --out /path/to/portable/media             # to save all images to local disk & then create the install bundle"
	echo_white "                                                          # (size ~20-30GB for a base installation)."
	echo_white "     aba bundle --out - | ssh user@remote -- 'rm -rf aba && tar xvf -'  # Stream the archive. The destination must not already exist."
	echo_white "     aba bundle --out - | split -b 10G - ocp_             # Stream the archive and split it into several, more manageable files."
	echo_white "                                                          # Unpack on the internal bastion with: rm -rf aba && cat ocp_* | tar xvf -"
	echo_white "     aba bundle --help                                    # See for help."
	echo

	exit 0
fi

##############################################################################################################################
# Determine online installation (e.g. via a proxy/NAT)

echo
echo "Partially Disconnected"
echo_white "A mirror registry can be synchronized directly from the Internet, allowing OpenShift to be installed from the mirrored content."
if ask "Install OpenShift from a mirror registry that is synchronized directly from the Internet"; then

	echo 
	echo_yellow "Instructions for synchronizing images directly from the Internet to a mirror registry"
	echo_white "Set up the mirror registry and sync it with the necessary container images."
	echo_white "To store container images, ABA can install the Quay mirror appliance or you can use an existing container registry."
	echo
	echo_white "Run:"
	echo_white "  aba -d mirror install                # to configure an existing registry or install Quay."
	echo_white "  aba -d mirror sync --retry <count>   # to synchronize all container images - from the Internet - into your registry."
	echo
	echo_white "Or run:"
	echo_white "  aba -d mirror sync --retry <count>   # to complete both actions and ensure any image synchronization issues are retried."
	echo
	echo_white "  aba mirror --help                    # See for help."

	echo_white "After the images are stored in your mirror registry, proceed with the OpenShift installation."
	echo

	exit 0
fi

echo 
echo "Fully Connected"
echo_white "Optionally, configure a proxy or use direct Internet access through NAT or a transparent proxy."
echo_yellow "Instructions for installing directly from the Internet"
echo_white "Example:"
echo_white "aba cluster --name mycluster --type sno --starting-ip 10.0.1.203 --image-source proxy --step install"
echo_white "See aba cluster --help for more"

exit 0


