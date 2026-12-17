#!/bin/bash
# =============================================================================
# reg-common.sh -- Shared functions for registry install/uninstall
# =============================================================================
# Sourced by vendor-specific scripts (reg-install-quay.sh, reg-install-docker.sh,
# reg-install-omr.sh, etc.) and dispatchers. Provides common pre-checks,
# post-install, firewall, and configuration functions so vendor scripts only
# contain vendor-specific logic.
#
# Functions:
#   reg_install_begin      Shared local-install prelude (config, checks, password)
#   reg_load_config        Load and validate mirror.conf, set common variables
#   reg_check_fqdn         Verify registry hostname resolves to an IP
#   reg_detect_existing     Check for existing credentials or running registry
#   reg_verify_localhost    Confirm reg_host points to this machine (local installs)
#   reg_check_quay_resources  Abort if host has <4 vCPUs or <8GB RAM (Quay only)
#   reg_setup_data_dir      Validate and normalize data_dir + vendor root path
#   ensure_htpasswd         Install httpd-tools or stop before the password file is written
#   reg_generate_password   Generate random password if reg_pw is empty
#   reg_open_firewall       Open firewall port (firewalld/iptables, local or SSH)
#   reg_close_firewall      Close firewall port at uninstall time (mirrors reg_open_firewall)
#   reg_post_install        Copy CA, generate pull secret, write state.sh, verify
#   reg_stale_report        Probe whether a registry is still present (local or remote)
#   reg_finish_uninstall    Clear regcreds after a verified-clean uninstall
# =============================================================================

# Guard against double-sourcing
if [ "${_REG_COMMON_LOADED:-}" ]; then return 0; fi
_REG_COMMON_LOADED=1

# Enable INFO messages when called from make (unless parent set --quiet)
if [ -z "${INFO_ABA+x}" ]; then export INFO_ABA=1; fi

# Local install prelude shared by every vendor. The vendor script keeps going
# with its own checks, then emits DONE|reg_env. $1 is the data_dir vendor name.
# Remote installers do not use this: their SSH setup is not the same sequence.
reg_install_begin() {
	reg_load_config
	aba_progress "DONE|reg_config"
	aba_progress "START|reg_env"
	reg_detect_existing
	reg_check_fqdn
	reg_setup_data_dir "$1"
	reg_generate_password
	reg_verify_localhost
}

[ -n "${ABA_ROOT:-}" ] || { echo "Always run aba, abatui or make commands. Otherwise set/export ABA_ROOT first" >&2; exit 1; }
source "$ABA_ROOT/scripts/include_all.sh"

# Installer archives live in <repo>/mirror/<vendor>/, including when make
# runs in a named mirror directory. ABA_ROOT is that repo.
aba_installer_dir() {
	local _vendor="${1:?}"
	printf '%s\n' "$ABA_ROOT/mirror/$_vendor"
}

# Hidden backup path for regcreds — uses a dot-prefix so the glob
# ~/.aba/mirror/*/state.sh won't match it and won't interfere with
# the data-dir clash guard.
_regcreds_bk() {
	local _dir="$1"
	echo "$(dirname "$_dir")/.$(basename "$_dir").bk"
}

umask 077

# SSH config file used by all registry SSH operations
ssh_conf_file=~/.aba/ssh.conf

# --- reg_load_config ----------------------------------------------------------
# Normalize and verify both aba.conf and mirror.conf, set standard variables.
# aba.conf is needed for the ask= mode, ocp_version, etc.
# Installs required RPMs (podman, jq, etc.) for registry operations.
# Sets: reg_hostport, reg_url, reg_ssh_user (defaults to current user)
reg_load_config() {
	source <(normalize-aba-conf)
	source <(normalize-mirror-conf)
	export regcreds_dir=$HOME/.aba/mirror/$(basename "$PWD")
	export regcreds_display="regcreds"

	verify-aba-conf || aba_abort "$_ABA_CONF_ERR"
	verify-mirror-conf || aba_abort "Invalid or incomplete mirror.conf. Check the errors above and fix mirror/mirror.conf."

	"$ABA_ROOT/scripts/install-rpms.sh" internal

	export reg_hostport="$reg_host:$reg_port"
	export reg_url="https://$reg_hostport"

	export reg_user=$(resolved_reg_user)
	if [ ! "$reg_ssh_user" ]; then reg_ssh_user=$(whoami); fi
}

# --- reg_check_fqdn ----------------------------------------------------------
# Verify reg_host resolves to an IPv4 address via DNS (dig).
# ABA only uses DNS resolution — not local system lookups (getent/myhostname)
# — because cluster nodes resolve the registry hostname via DNS.
# Sets: fqdn_ip (the resolved IPv4 address)
# Also adjusts no_proxy if a proxy is configured.
reg_check_fqdn() {
	aba_debug "Verifying DNS resolution of mirror hostname: $reg_host"

	install_rpms bind-utils   # provides dig

	local _ipv4_re='([0-9]{1,3}\.){3}[0-9]{1,3}'

	# Try default system DNS resolution (all nameservers in resolv.conf)
	aba_debug "Running: dig +short $reg_host"
	fqdn_ip=$(dig +short "$reg_host" 2>/dev/null \
		| grep -Eo "$_ipv4_re" | head -1) || true
	aba_debug "dig result for $reg_host: '${fqdn_ip:-<empty>}'"

	if [ "$fqdn_ip" ]; then
		# Add registry host to no_proxy when a proxy is in use
		if [ "$http_proxy" ]; then export no_proxy="${no_proxy:+$no_proxy,}$reg_host"; fi
		return
	fi

	# dig failed — diagnose by querying each nameserver individually
	local ns_list ns_results="" ns_found=""
	ns_list=$(grep '^nameserver' /etc/resolv.conf 2>/dev/null \
		| awk '{print $2}') || true

	aba_info "DNS lookup for '$reg_host' returned no result. Checking each nameserver ..."
	local ns ns_ip ns_status
	for ns in $ns_list; do
		# Query with verbose output to distinguish NOERROR/NXDOMAIN/timeout
		ns_ip=$(dig +short +time=5 +tries=1 "@$ns" "$reg_host" 2>/dev/null \
			| grep -Eo "$_ipv4_re" | head -1) || true
		if [ -n "$ns_ip" ]; then
			ns_results="${ns_results}${ns_results:+, }$ns -> $ns_ip"
			[ -z "$ns_found" ] && ns_found="$ns_ip"
			aba_info "  $ns  ->  $ns_ip"
		else
			ns_status=$(dig +time=5 +tries=1 "@$ns" "$reg_host" 2>/dev/null \
				| grep -o 'status: [A-Z]*' | head -1) || true
			ns_status="${ns_status#status: }"
			case "$ns_status" in
				NOERROR)  ns_results="${ns_results}${ns_results:+, }$ns -> no record"
				          aba_info "  $ns  ->  no record (NOERROR, no A record)" ;;
				NXDOMAIN) ns_results="${ns_results}${ns_results:+, }$ns -> domain not found"
				          aba_info "  $ns  ->  domain not found (NXDOMAIN)" ;;
				REFUSED)  ns_results="${ns_results}${ns_results:+, }$ns -> refused"
				          aba_info "  $ns  ->  query refused" ;;
				*)        ns_results="${ns_results}${ns_results:+, }$ns -> ${ns_status:-timed out}"
				          aba_info "  $ns  ->  ${ns_status:-timed out / unreachable}" ;;
			esac
		fi
	done

	if [ -n "$ns_found" ]; then
		fqdn_ip="$ns_found"
		aba_warn \
			"'$reg_host' not resolved by the first nameserver in /etc/resolv.conf." \
			"Resolved to $fqdn_ip after checking all nameservers:" \
			"$ns_results"
		if [ "$http_proxy" ]; then export no_proxy="${no_proxy:+$no_proxy,}$reg_host"; fi
		return
	fi

	# No nameserver returned an IPv4 address
	aba_abort \
		"Hostname '$reg_host' does not resolve to an IPv4 address via DNS!" \
		"Nameserver results: ${ns_results:-no nameservers found in /etc/resolv.conf}" \
		"The registry hostname must be resolvable via DNS — cluster nodes depend on it." \
		"OpenShift also requires DNS records for API and App ingress." \
		"Please add an A record for '$reg_host' in your DNS server and verify with:" \
		"  dig $reg_host +short"
}

# --- reg_mark_installing ------------------------------------------------------
# Write a minimal state.sh with reg_status=installing BEFORE the vendor install.
# This lets reg_detect_existing() recognize a retry of a failed install and
# distinguish it from an unknown external registry.
reg_mark_installing() {
	local vendor="$1"
	mkdir -p "$regcreds_dir"
	cat > "$regcreds_dir/state.sh" <<-EOF
	reg_status=installing
	reg_vendor=$vendor
	reg_host=$reg_host
	reg_port=$reg_port
	reg_user=$reg_user
	reg_pw='$reg_pw'
	reg_root=$reg_root
	reg_path=$reg_path
	reg_ssh_key=${reg_ssh_key:-}
	reg_ssh_user=${reg_ssh_user:-}
	last_action_at='$(date '+%Y-%m-%d %H:%M:%S')'
	EOF
	aba_debug "Wrote installing marker to $regcreds_dir/state.sh"
}

# --- reg_detect_existing ------------------------------------------------------
# Safety check: abort if an unknown external registry is already running at
# reg_url.  This prevents ABA from blindly installing on top of a registry
# it did not create.
#
# Also aborts if ABA already manages a registry at this host (state.sh with
# matching reg_host).  There is no "reinstall". A registered registry
# (reg_vendor=existing) is dropped with unregister; uninstall refuses it.
#
# If state.sh has reg_status=installing (previous install failed midway),
# check if the service actually came up.  If healthy, return 0 and let the
# caller's idempotent flow handle resume.  If not healthy, remove the
# partial state and retry from scratch.
reg_detect_existing() {
	if [ -s "$regcreds_dir/state.sh" ]; then
		local _reg_status="" _cleanup
		_reg_status=$(grep "^[[:space:]]*reg_status=" "$regcreds_dir/state.sh" 2>/dev/null | tail -1 | cut -d= -f2) || true

		if [ "$_reg_status" = "installing" ]; then
			# Previous install attempt was interrupted — check if the service came up
			if probe_host --any "$reg_url/v2/" "registry from previous install" 2>/dev/null; then
				aba_info "Previous install was interrupted but registry is healthy at $reg_host:$reg_port"
				aba_info "Resuming installation ..."
				return 0
			else
				aba_info "Previous install was interrupted and registry is not running — retrying ..."
				rm -f "$regcreds_dir/state.sh"
				return 0
			fi
		fi

		# reg_status=installed (or legacy state.sh without reg_status field)
		if probe_host --any "$reg_url/v2/" "existing registry"; then
			aba_debug "Registry already installed and healthy at $reg_host -- skipping install"
			exit 0
		else
			if grep -qx 'reg_vendor=existing' "$regcreds_dir/state.sh"; then
				_cleanup="If the registry was removed externally, run '$(aba_cmd unregister)' to drop this registration."
			else
				_cleanup="If the registry was removed externally, run '$(aba_cmd uninstall)' to clean up, then re-install."
			fi
			aba_abort "Registry at $reg_host is unreachable but state.sh still exists." \
				"$_cleanup" \
				"If the host is temporarily down, wait and retry."
		fi
	fi

	# Probe for Quay health endpoint (stderr suppressed -- probes are expected to fail)
	aba_info "Probing $reg_url/health/instance"
	if probe_host "$reg_url/health/instance" "Quay registry health endpoint" 2>/dev/null; then
		aba_abort \
			"Existing Quay registry found at $reg_url/health/instance" \
			"If this is your registry, register it with: $(aba_cmd register --pull-secret-mirror '<file>' --ca-cert '<file>')" \
			"The pull secret can also be created via '$(aba_cmd password)'" \
			"See the README.md for further information."
	fi

	# Probe for Docker registry V2 API (returns 200 or 401 if a registry exists)
	aba_info "Probing $reg_url/v2/"
	if probe_host --any "$reg_url/v2/" "Docker registry API" 2>/dev/null; then
		aba_abort \
			"Existing registry found at $reg_url" \
			"If this is your registry, register it with: $(aba_cmd register --pull-secret-mirror '<file>' --ca-cert '<file>')" \
			"The pull secret can also be created via '$(aba_cmd password)'" \
			"See the README.md for further information."
	fi

	# Probe for any registry at the URL
	aba_info "Probing $reg_url/"
	if probe_host "$reg_url/" "registry root endpoint" 2>/dev/null; then
		aba_abort \
			"Endpoint found at $reg_url/" \
			"If this is your registry, register it with: $(aba_cmd register --pull-secret-mirror '<file>' --ca-cert '<file>')" \
			"The pull secret can also be created via '$(aba_cmd password)'" \
			"See the README.md for further information."
	fi
}

# --- reg_verify_localhost -----------------------------------------------------
# For local installs: verify that reg_host resolves to this machine's IP.
# Uses SSH flag-file trick first (definitive), falls back to IP check.
# Requires: fqdn_ip (call reg_check_fqdn first)
reg_verify_localhost() {
	local local_ips
	local_ips=$(hostname -I)

	aba_info "Verifying FQDN '$reg_host' (IP: $fqdn_ip) reaches this localhost ..."

	# SSH flag-file trick: definitive test. SSH to reg_host and create a temp
	# file. If the file appears locally, reg_host IS this host (NAT/LB is fine).
	# If the file doesn't appear, reg_host reaches a different machine.
	local flag_file="$ABA_TMP/flag.$RANDOM"
	rm -f "$flag_file"
	local _ssh_confirmed=""

	local remote_hostname
	if remote_hostname=$(ssh -F "$ssh_conf_file" "$reg_host" "mkdir -p $ABA_TMP && touch $flag_file && hostname" 2>/dev/null); then
		if [ -f "$flag_file" ]; then
			rm -f "$flag_file"
			aba_info "Confirmed: '$reg_host' reaches this localhost via SSH."
			_ssh_confirmed="local"
		else
			aba_abort \
				"Registry configured for *local* install (reg_ssh_key is not defined)." \
				"But $reg_host resolves to $fqdn_ip, which reaches remote host [$remote_hostname] via SSH!" \
				"Options:" \
				"1. Update DNS so '$reg_host' resolves to this localhost '$(hostname -s)'." \
				"2. Set 'reg_ssh_key' in mirror.conf for remote installation."
		fi
	fi

	# Fallback: if SSH couldn't confirm, check whether the IP is on a local interface.
	# The IP may still route here via NAT or load balancer — prompt the user.
	if [ -z "$_ssh_confirmed" ] && ! echo "$local_ips" | grep -qw "$fqdn_ip"; then
		aba_warn \
			"$reg_host resolves to $fqdn_ip which is not found on any local network interface." \
			"This host's IPs: $(echo $local_ips | xargs | tr ' ' ', ')" \
			"This may be fine if $fqdn_ip reaches this host via NAT or a load balancer." \
			"Could not verify via SSH — unable to confirm automatically."
		echo
		ask -n --auto-yes "Continue installing on this host anyway (e.g. NAT/LB in use)" || \
			aba_abort \
				"Install cancelled. To fix:" \
				"  - If $fqdn_ip should route here (NAT/LB), ensure the network path works and re-run." \
				"  - Otherwise, update DNS so '$reg_host' resolves to this host, or" \
				"  - Set 'reg_ssh_key' in mirror.conf to install on the remote host ($fqdn_ip) instead."
	fi
}

# --- reg_check_quay_resources -------------------------------------------------
# Warn if the target host lacks minimum resources for Quay (4 vCPUs, 8GB RAM).
# Usage: reg_check_quay_resources          # check localhost
#        reg_check_quay_resources "$_ssh"   # check remote host via SSH command
reg_check_quay_resources() {
	local run="${1:-}"
	local vcpus mem_kb mem_gb
	if [ -z "$run" ]; then
		vcpus=$(nproc)
		mem_kb=$(grep MemTotal /proc/meminfo | awk '{print $2}')
	else
		vcpus=$($run nproc)
		mem_kb=$($run grep MemTotal /proc/meminfo | awk '{print $2}')
	fi
	mem_gb=$(( mem_kb / 1024 / 1024 ))
	if [ "$vcpus" -le 2 ] || [ "$mem_gb" -le 4 ]; then
		aba_warn \
			"Quay mirror registry requires at least 4 vCPUs and 8GB RAM." \
			"This host has ${vcpus} vCPU(s) and ~${mem_gb}GB RAM." \
			"Use a Docker registry instead: set reg_vendor=docker in mirror.conf."
		ask -n --auto-yes "Continue with Quay installation anyway" || exit 1
	fi
}

# --- reg_setup_data_dir -------------------------------------------------------
# Validate and normalize data_dir from mirror.conf. Compute vendor-specific
# root directory.
# Usage: reg_setup_data_dir quay    -> reg_root=$data_dir/quay-install
#        reg_setup_data_dir docker  -> reg_root=$data_dir/docker-reg
# Sets: data_dir (expanded), reg_root, reg_root_opts (Quay only)
reg_setup_data_dir() {
	local vendor="${1:-quay}"

	# Remote (reg_ssh_key set): keep literal ~ so remote host expands it; do not expand here.
	# Local: default to home dir and expand ~ for absolute path.
	if [ "$reg_ssh_key" ]; then
		if [ ! "$data_dir" ]; then data_dir='~'; fi
	else
		if [ ! "$data_dir" ]; then data_dir="$HOME"; else data_dir=$(_expand_tilde "$data_dir"); fi
	fi

	case "$vendor" in
		quay)   reg_root="$data_dir/quay-install" ;;
		docker) reg_root="$data_dir/docker-reg" ;;
		$_OMR_VENDOR) reg_root="$data_dir/$_OMR_VENDOR" ;;
		*)      reg_root="$data_dir/$vendor" ;;
	esac

	# Validate path is absolute
	if [[ "$reg_root" != /* && "$reg_root" != ~* ]]; then
		aba_abort \
			"data_dir must be an absolute path (starting with '/' or '~')." \
			"Current value in mirror.conf: data_dir=$data_dir"
	fi

	# Build Quay-specific root options
	# Explicitly set --quayStorage and --sqliteStorage to subdirectories of reg_root.
	# Without these, mirror-registry defaults to Podman named volumes, which scatters
	# data outside the data dir and requires root to uninstall.
	# NB: paths in reg_root_opts are unquoted — spaces in data_dir are unsupported.
	# Fixing this requires splitting local/remote representations (see #1009).
	if [ "$vendor" = "quay" ]; then
		reg_root_opts="--quayRoot $reg_root --quayStorage $reg_root/quay-storage --sqliteStorage $reg_root/sqlite-storage"
	else
		reg_root_opts=""
	fi

	# Quay's installer chmods the storage tree as the login user (`file: recurse`).
	# Blob and sqlite files are owned by the container's host UID, so that chmod
	# fails with PermissionError unless we give the tree back first. The sqlite
	# mount uses :U, which returns the database to the container when it starts.
	if [ -z "$reg_ssh_key" ] && [ -d "$reg_root" ] && \
	   [ "$(find "$reg_root" -maxdepth 2 ! -user "$(id -u)" -print -quit 2>/dev/null)" ]; then
		aba_info "Preparing existing registry data at $reg_root for reinstall ..."
		if ! aba_sudo chown -R "$(id -un):$(id -gn)" "$reg_root"; then
			aba_abort \
				"Registry data at $reg_root has files owned by the container user, and chown failed." \
				"The installer cannot reuse that tree until those files belong to $(whoami)." \
				"Fix with:  sudo chown -R $(whoami) $reg_root"
		fi
	fi

	# Note other vendor data directories under the same data_dir.
	local _other_suffix _other_root _others=""
	local _all_suffixes="docker-reg quay-install $_OMR_VENDOR"
	for _other_suffix in $_all_suffixes; do
		_other_root="$data_dir/$_other_suffix"
		[ "$_other_root" = "$reg_root" ] && continue
		if [ -z "$reg_ssh_key" ]; then
			[ -d "$_other_root" ] && _others+=" $_other_root"
		else
			ssh -i "$reg_ssh_key" -F "$ssh_conf_file" "$reg_ssh_user@$reg_host" \
				"test -d '$_other_root'" 2>/dev/null && _others+=" $_other_root" || true
		fi
	done
	[ -n "$_others" ] && aba_info "Other registry data also under $data_dir:$_others"

	# Guard: detect if another mirror workdir already owns this reg_root on the
	# same host.  Different vendors under the same data_dir are fine because each
	# gets its own subdirectory (docker-reg, quay-install, etc.) — reg_root is
	# already vendor-qualified at this point.  Parse state.sh with grep rather
	# than sourcing it to avoid clobbering the caller's variables.
	local _current_mirror _sf _sf_mirror _sf_root _sf_host
	_current_mirror=$(basename "$PWD")
	for _sf in "$HOME/.aba/mirror"/*/state.sh; do
		[ -f "$_sf" ] || continue
		_sf_mirror=$(basename "$(dirname "$_sf")")
		[ "$_sf_mirror" = "$_current_mirror" ] && continue  # reinstall of same workdir is fine
		_sf_root=$(grep '^reg_root=' "$_sf" | head -1 | cut -d= -f2 | tr -d "'\"")
		_sf_host=$(grep '^reg_host=' "$_sf" | head -1 | cut -d= -f2 | tr -d "'\"")
		if [ "$_sf_root" = "$reg_root" ] && [ "$_sf_host" = "$reg_host" ]; then
			# Skip incomplete installs — reg_status=installing means the other
			# workdir never finished, so it shouldn't block this one.
			local _sf_status
			_sf_status=$(grep '^reg_status=' "$_sf" | head -1 | cut -d= -f2 | tr -d "'\"")
			[ "$_sf_status" = "installing" ] && continue

			# For local installs, skip stale state.sh entries where the data dir
			# no longer exists (previous install was cleaned up or removed).
			if [ -z "$reg_ssh_key" ] && [ ! -d "$reg_root" ]; then
				continue
			fi
			aba_abort \
				"Data directory '$reg_root' on host '$reg_host' is already in use by mirror workdir '$_sf_mirror'." \
				"Each registry instance of the same vendor needs its own data directory." \
				"Use --data-dir to specify a unique path:" \
				"  $(aba_cmd install --data-dir '~/my-data-dir')"
		fi
	done
}

# --- ensure_htpasswd ----------------------------------------------------------
# httpd-tools provides htpasswd. Call this before the password file is opened
# for writing. The shell truncates that file first, and a Docker registry
# will start with an empty one when the command is missing.
# Usage: ensure_htpasswd <why>
#   why finishes the sentence "htpasswd is required <why>."
ensure_htpasswd() {
	local why="$1"
	if command -v htpasswd >/dev/null 2>&1; then
		return 0
	fi
	# install_rpms warns and returns 1. This function is what stops the install.
	install_rpms httpd-tools || true
	if ! command -v htpasswd >/dev/null 2>&1; then
		aba_abort "htpasswd is required ${why}." \
			"Install it with: sudo dnf install httpd-tools"
	fi
}

# --- reg_generate_password ----------------------------------------------------
# Generate a random password if reg_pw is empty or unset.
# Sets: reg_pw
reg_generate_password() {
	local _saved _saved_user _saved_pw _ng_pw _stored_pw
	_saved="${reg_root:-}/.aba-reuse-creds"
	_ng_pw="${reg_root:-}/auth/admin-password"
	# Quay stores the user in its database. A new random password does not replace it.
	# Docker rewrites htpasswd, so an explicit new password is allowed to win.
	# omr keeps the password in auth/admin-password and skips init when that file exists.
	if [ -s "$_saved" ]; then
		_saved_user=$(sed -n "s/^reg_user='\(.*\)'/\1/p" "$_saved" | head -1)
		_saved_pw=$(sed -n "s/^reg_pw='\(.*\)'/\1/p" "$_saved" | head -1)
	fi
	if [ -f "${reg_root}/sqlite-storage/quay_sqlite.db" ] && [ -n "$_saved_pw" ]; then
		if [ "$reg_pw" ] && [ "$reg_pw" != "$_saved_pw" ]; then
			aba_warn "Using the Quay login saved with the data directory. The existing database user is unchanged."
		fi
		[ -n "$_saved_user" ] && reg_user="$_saved_user"
		reg_pw="$_saved_pw"
		aba_info "Reusing the Quay login saved with the data directory."
	elif [ -s "$_ng_pw" ]; then
		_stored_pw=$(cat "$_ng_pw")
		if [ -n "$_stored_pw" ]; then
			if [ "$reg_pw" ] && [ "$reg_pw" != "$_stored_pw" ]; then
				aba_warn "Using the OMR login stored with the data directory. The existing database user is unchanged."
			fi
			[ -n "$_saved_user" ] && reg_user="$_saved_user"
			reg_pw="$_stored_pw"
			aba_info "Reusing the OMR login stored with the data directory."
		fi
	elif [ ! "$reg_pw" ] && [ -n "$_saved_pw" ]; then
		[ -n "$_saved_user" ] && reg_user="$_saved_user"
		reg_pw="$_saved_pw"
		aba_info "Reusing the registry login saved with the data directory."
	fi
	if [ ! "$reg_pw" ]; then
		reg_pw=$(openssl rand -base64 12)
		aba_info "Generated random registry password."
	fi
}

# firewall-cmd and iptables both refuse a non-root read, so "is this already
# done?" has to run in the same root shell as the change. A match then skips
# the reload or the rule edit. $1 is an ssh prefix, or empty on this host.
# $2 is the shell script to run as root.
_reg_fw_root() {
	local _ssh="$1"
	local script="$2"
	if [ -n "$_ssh" ]; then
		# Quote the script so the local shell does not eat || and &&.
		$_ssh "$SUDO bash -c $(printf '%q' "$script")"
	else
		aba_tui_sudo_ready
		$SUDO bash -c "$script"
	fi
}

# $1 ssh prefix or empty. $2 command. Not root: this only detects which tool exists.
_reg_fw_detect() {
	local _ssh="$1"
	local cmd="$2"
	if [ -n "$_ssh" ]; then
		$_ssh "$cmd"
	else
		bash -c "$cmd"
	fi
}

# --- reg_open_firewall --------------------------------------------------------
# Open firewall port for registry access.
# Usage:
#   reg_open_firewall           Open $reg_port on this host (local install)
#   reg_open_firewall --ssh     Open $reg_port via SSH on $reg_host (remote install)
#
# Tries firewalld first, then iptables. firewall-offline-cmd only writes the
# zone file. A host can leave firewalld stopped and still REJECT new ports
# in the live filter, with INPUT policy ACCEPT. The saved zone does not
# change that filter, so this also inserts a live iptables ACCEPT. If a
# live firewall still rejects the port, abort. If nothing is filtering,
# warn when no rule could be added.
reg_open_firewall() {
	local via_ssh=""
	if [ "${1:-}" = "--ssh" ]; then via_ssh=1; fi

	local where="${via_ssh:+ on $reg_host}"

	# Track whether ABA opened the port (written to state.sh by reg_post_install)
	_reg_fw_opened=""

	local opened=0 offline=0 warn_manual=0 _fw_told=""
	local _ssh=""
	if [ "$via_ssh" ]; then
		_ssh="ssh -i $reg_ssh_key -F $ssh_conf_file $reg_ssh_user@$reg_host --"
	fi

	# An open port must not reload firewalld or insert a second iptables rule.
	# "updated" means this call changed the rules. A port that was already
	# open is left alone, and uninstall will not close it.
	# Query the live rule. A permanent rule that was never reloaded is not open yet.
	local add_live="if firewall-cmd --query-port=${reg_port}/tcp >/dev/null; then printf '%s\n' same; exit 0; fi; firewall-cmd --add-port=${reg_port}/tcp --permanent >/dev/null && firewall-cmd --reload >/dev/null && printf '%s\n' updated"
	local add_off="if firewall-offline-cmd --query-port=${reg_port}/tcp >/dev/null; then printf '%s\n' same; exit 0; fi; firewall-offline-cmd --add-port=${reg_port}/tcp >/dev/null && printf '%s\n' updated"
	local add_ipt="if iptables -C INPUT -p tcp --dport ${reg_port} -j ACCEPT >/dev/null 2>&1; then printf '%s\n' same; exit 0; fi; iptables -I INPUT 1 -p tcp --dport ${reg_port} -j ACCEPT && printf '%s\n' updated"
	local ipt_where="" _fw_out="" _ipt_out=""
	[ "$via_ssh" ] && ipt_where=" on $reg_host"

	# The result is captured in this shell. A check inside that capture
	# would exit only the capture, and the step would keep going.
	[ -z "$_ssh" ] && aba_tui_sudo_ready

	if _reg_fw_detect "$_ssh" "rpm -q firewalld &>/dev/null && systemctl is-active firewalld &>/dev/null"; then
		_fw_out=$(_reg_fw_root "$_ssh" "$add_live") || _fw_out=""
		[ "$_fw_out" = updated ] && opened=1
	elif _reg_fw_detect "$_ssh" "rpm -q firewalld &>/dev/null"; then
		# Zone file only. The live table is unchanged while firewalld is down.
		_fw_out=$(_reg_fw_root "$_ssh" "$add_off") || _fw_out=""
		[ "$_fw_out" = updated ] && offline=1
		# Saved zone does not punch a live REJECT. Same ACCEPT as the
		# no-firewalld path, so a retry reaches the registry.
		if _reg_fw_detect "$_ssh" "command -v iptables &>/dev/null"; then
			_ipt_out=$(_reg_fw_root "$_ssh" "$add_ipt") || _ipt_out=""
			if [ "$_ipt_out" = updated ]; then
				aba_info "firewalld not active${ipt_where}, opened port $reg_port via iptables."
				opened=1
				_fw_told=1
				_fw_out=updated
			fi
		fi
	elif _reg_fw_detect "$_ssh" "command -v iptables &>/dev/null"; then
		_fw_out=$(_reg_fw_root "$_ssh" "$add_ipt") || _fw_out=""
		if [ "$_fw_out" = updated ]; then
			aba_info "firewalld not active${ipt_where}, opened port $reg_port via iptables."
			opened=1
			_fw_told=1
		elif [ "$_fw_out" != same ]; then
			warn_manual=1
		fi
	else
		warn_manual=1
	fi

	# Prints firewalld, nft, or iptables when that live filter rejects the port.
	# Prints nothing and returns 1 when the port is allowed, or nothing is filtering.
	local reason=""
	local _fw_script
	_fw_script=$(cat <<'EOF'
port=$1
sudo_cmd=$2
if systemctl is-active firewalld >/dev/null 2>&1; then
	if $sudo_cmd firewall-cmd --query-port="${port}/tcp" >/dev/null 2>&1; then
		exit 1
	fi
	printf '%s\n' firewalld
	exit 0
fi
if $sudo_cmd nft list table inet firewalld >/dev/null 2>&1; then
	if $sudo_cmd nft list table inet firewalld | grep -Eq "tcp dport ${port}([^0-9].*)?accept"; then
		exit 1
	fi
	if $sudo_cmd nft list table inet firewalld | grep -q "reject with icmp"; then
		printf '%s\n' nft
		exit 0
	fi
	exit 1
fi
if command -v iptables >/dev/null 2>&1; then
	if $sudo_cmd iptables -C INPUT -p tcp --dport "$port" -j ACCEPT >/dev/null 2>&1; then
		exit 1
	fi
	policy=$($sudo_cmd iptables -S INPUT 2>/dev/null | awk 'NR==1 { print $3 }')
	case "$policy" in
	DROP|REJECT)
		printf '%s\n' iptables
		exit 0
		;;
	esac
fi
exit 1
EOF
)
	if [ "$via_ssh" ]; then
		reason=$($_ssh "bash -s -- $reg_port $SUDO" <<<"$_fw_script") || true
	else
		aba_tui_sudo_ready
		reason=$(bash -s -- "$reg_port" "$SUDO" <<<"$_fw_script") || true
	fi

	if [ -n "$reason" ]; then
		case "$reason" in
		firewalld)
			aba_abort \
				"Firewall port $reg_port is closed${where}." \
				"firewalld is running and does not allow tcp/$reg_port." \
				"Open that port and retry."
			;;
		nft)
			aba_abort \
				"Firewall port $reg_port is closed${where}." \
				"firewalld is not running, and the rules still loaded from it reject tcp/$reg_port." \
				"Start firewalld so the saved port is applied, or allow tcp/$reg_port in the live rules, then retry."
			;;
		iptables)
			aba_abort \
				"Firewall port $reg_port is closed${where}." \
				"The iptables INPUT policy rejects tcp/$reg_port." \
				"Allow that port and retry."
			;;
		esac
	fi

	if [ "$_fw_out" = same ]; then
		aba_info "Firewall port $reg_port${where} is already open and was left alone."
	elif [ "$opened" = 1 ] || [ "$offline" = 1 ]; then
		_reg_fw_opened=1
		if [ -z "$_fw_told" ]; then
			aba_info "Opened firewall port $reg_port${where}."
		fi
	elif [ "$warn_manual" = 1 ]; then
		if [ "$via_ssh" ]; then
			aba_warn "Could not auto-open firewall port $reg_port on $reg_host." \
				"If the registry is unreachable, open the port manually on $reg_host, e.g.:" \
				"  sudo nft insert rule ip filter INPUT tcp dport $reg_port accept" \
				"  or: sudo iptables -I INPUT 1 -p tcp --dport $reg_port -j ACCEPT"
		else
			aba_warn "Could not auto-open firewall port $reg_port." \
				"If the registry is unreachable, open the port manually, e.g.:" \
				"  sudo nft insert rule ip filter INPUT tcp dport $reg_port accept" \
				"  or: sudo iptables -I INPUT 1 -p tcp --dport $reg_port -j ACCEPT"
		fi
	fi
}

# --- reg_close_firewall -------------------------------------------------------
# Close firewall port opened by reg_open_firewall at install time.
# Only acts if state.sh records reg_fw_opened=1 (i.e. ABA opened the port).
# Also checks uppercase REG_FW_OPENED for backward compat with pre-ADR-007 state.
# Usage:
#   reg_close_firewall           Close $reg_port on this host (local install)
#   reg_close_firewall --ssh     Close $reg_port via SSH on $reg_host (remote install)
#
# Mirrors reg_open_firewall: tries firewalld first, then iptables fallback.
# Silently succeeds if the port was never opened or the firewall is not active.
reg_close_firewall() {
	if [ "${reg_fw_opened:-${REG_FW_OPENED:-}}" != "1" ]; then
		aba_info "Firewall port $reg_port was not opened by ABA -- skipping close"
		return 0
	fi

	local via_ssh=""
	if [ "${1:-}" = "--ssh" ]; then via_ssh=1; fi

	local where="${via_ssh:+ on $reg_host}"
	aba_info "Closing firewall port $reg_port${where} ..."

	local _ssh=""
	if [ "$via_ssh" ]; then
		_ssh="ssh -i $reg_ssh_key -F $ssh_conf_file $reg_ssh_user@$reg_host --"
	fi

	# Drop the rule only when it is there. -D on a missing iptables rule
	# is a root command that does not change anything.
	local drop_live="firewall-cmd --query-port=${reg_port}/tcp --permanent >/dev/null && firewall-cmd --remove-port=${reg_port}/tcp --permanent >/dev/null && firewall-cmd --reload >/dev/null"
	local drop_ipt="iptables -C INPUT -p tcp --dport ${reg_port} -j ACCEPT >/dev/null 2>&1 && iptables -D INPUT -p tcp --dport ${reg_port} -j ACCEPT"

	if _reg_fw_detect "$_ssh" "rpm -q firewalld &>/dev/null && systemctl is-active firewalld &>/dev/null"; then
		_reg_fw_root "$_ssh" "$drop_live" || true
	elif _reg_fw_detect "$_ssh" "command -v iptables &>/dev/null"; then
		_reg_fw_root "$_ssh" "$drop_ipt" || true
	fi
}

# --- reg_ensure_remote_pkgs ---------------------------------------------------
# Ensure required packages are installed on a remote host via SSH.
# Usage: reg_ensure_remote_pkgs <ssh_cmd> <pkg1> [pkg2 ...]
reg_ensure_remote_pkgs() {
	local ssh_cmd="$1"; shift
	local pkgs="$*"

	local missing
	# SSH output is newline-separated; convert to spaces so it can be safely
	# interpolated into subsequent SSH commands (for loops, dnf install, etc.)
	missing=$($ssh_cmd "for pkg in $pkgs; do rpm -q \$pkg >/dev/null 2>&1 || echo \$pkg; done" | tr '\n' ' ')
	missing="${missing% }"  # trim trailing space

	if [ "$missing" ]; then
		aba_info "Installing missing packages on remote host: $missing"
		$ssh_cmd "$SUDO dnf install -y $missing" >> .remote_host_check.out 2>&1 || true
		local still_missing
		still_missing=$($ssh_cmd "for pkg in $missing; do rpm -q \$pkg >/dev/null 2>&1 || echo \$pkg; done" | tr '\n' ' ')
		still_missing="${still_missing% }"  # trim trailing space
		if [ "$still_missing" ]; then
			aba_abort "Failed to install on remote host: $still_missing" \
				"See .remote_host_check.out for details."
		fi
	fi
}

# --- _reg_fetch_ca ------------------------------------------------------------
# Copy the registry root CA into $regcreds_dir/rootCA.pem.
# A failed fetch keeps the current file.
# Usage: _reg_fetch_ca <local_path>
#        _reg_fetch_ca <user@host:path> --ssh
_reg_fetch_ca() {
	local ca_source="$1"

	if [ "${2:-}" = "--ssh" ]; then
		aba_info "Fetching root CA from remote host: $ca_source"
		# Use ssh+cat instead of scp: podman :Z relabels volume files to
		# container_file_t, which SELinux blocks sshd/sftp from reading.
		# ssh+cat runs as the user shell (not sshd subsystem) so it works.
		local _remote_host="${ca_source%%:*}"
		local _remote_path="${ca_source#*:}"
		# Write a temp file first, so a failed fetch keeps the current rootCA.pem.
		if ! ssh -i "$reg_ssh_key" -F "$ssh_conf_file" "$_remote_host" "cat '$_remote_path'" > "$regcreds_dir/rootCA.pem.tmp"; then
			rm -f "$regcreds_dir/rootCA.pem.tmp"
			aba_abort "Failed to fetch root CA from remote host: $ca_source" \
				"The registry install or upgrade may have failed — check the output above."
		fi
		if [ ! -s "$regcreds_dir/rootCA.pem.tmp" ]; then
			rm -f "$regcreds_dir/rootCA.pem.tmp"
			aba_abort "Root CA from $ca_source is empty — the registry may not have generated certificates."
		fi
		mv -f "$regcreds_dir/rootCA.pem.tmp" "$regcreds_dir/rootCA.pem"
	else
		cp "$ca_source" "$regcreds_dir/rootCA.pem"
	fi
}

# --- reg_post_install ---------------------------------------------------------
# Post-install steps common to all registry vendors:
#   1. Back up old regcreds directory (if any)
#   2. Copy CA certificate into regcreds
#   3. Trust the CA system-wide
#   4. Generate pull secret from template
#   5. Write state.sh (persistent, survives clean/reset)
#   6. Print success message
#
# Usage:
#   reg_post_install <ca_source> <vendor>
#   reg_post_install <user@host:ca_path> <vendor> --ssh
#
# Arguments:
#   ca_source  Local path to CA cert, or "user@host:path" for SSH fetch
#   vendor     "quay" or "docker"
#   --ssh      Fetch CA via scp instead of local cp
reg_post_install() {
	local ca_source="$1"
	local vendor="$2"
	local via_ssh=""
	if [ "${3:-}" = "--ssh" ]; then via_ssh=1; fi

	# Back up existing regcreds to hidden dir (won't match */state.sh glob)
	local _bk
	_bk=$(_regcreds_bk "$regcreds_dir")
	if [ -d "$regcreds_dir" ]; then
		rm -rf "$_bk"
		mv "$regcreds_dir" "$_bk"
	fi
	mkdir -p "$regcreds_dir"

	_reg_fetch_ca "$ca_source" ${via_ssh:+--ssh}

	# Trust the CA system-wide (updates /etc/pki/ca-trust/)
	trust_root_ca "$regcreds_dir/rootCA.pem"

	# Default reg_user if empty
	if [ ! "$reg_user" ]; then reg_user=init; fi

	# Generate pull secret from template (uses enc_password, reg_host, reg_port)
	aba_info "Generating $regcreds_display/pull-secret-mirror.json"
	export enc_password
	enc_password=$(echo -n "$reg_user:$reg_pw" | base64 -w0)
	"$ABA_ROOT/scripts/j2" "$ABA_ROOT/templates/pull-secret-mirror.json.j2" > "$regcreds_dir/pull-secret-mirror.json"

	# Write persistent state for uninstall (survives aba clean/reset)
	cat > "$regcreds_dir/state.sh" <<-EOF
	reg_status=installed
	reg_vendor=$vendor
	reg_host=$reg_host
	reg_port=$reg_port
	reg_user=$reg_user
	reg_pw='$reg_pw'
	reg_root=$reg_root
	reg_path=$reg_path
	reg_ssh_key=${reg_ssh_key:-}
	reg_ssh_user=${reg_ssh_user:-}
	reg_root_opts="${reg_root_opts:-}"
	reg_fw_opened=${_reg_fw_opened:-}
	reg_running=true
	last_action=install
	last_action_at='$(date '+%Y-%m-%d %H:%M:%S')'
	reg_installed_at='$(date '+%Y-%m-%d %H:%M:%S')'
	EOF
	aba_info "Saved registry state to $regcreds_display/state.sh"

	# Backup mirror.conf + marker files for dir recreation (ADR-007)
	mkdir -p "$regcreds_dir/backup"
	if [ -f mirror.conf ]; then cp -p mirror.conf "$regcreds_dir/backup/"; fi
	# .available is created by the Makefile after this function returns
	for _flag in .init .rpmsext .rpmsint; do
		if [ -f "$_flag" ]; then cp -p "$_flag" "$regcreds_dir/backup/"; fi
	done

	# The global default leaves sigstore writes off. A signed image then fails
	# the copy with "writing sigstore attachments is disabled". The mirror
	# host is one we just installed, so writes belong on.
	if [ -n "${reg_host:-}" ] && [ -n "${reg_port:-}" ]; then
		ensure_sigstore_mirror_config "$reg_host:$reg_port"
	fi

	echo
	local _where="$reg_host:$reg_port"
	[ "${reg_ssh_key:-}" ] && _where+=" (remote, user: ${reg_ssh_user:-root})"
	aba_success "Registry installed/configured successfully!"
	aba_info "$vendor registry at $_where, root: $reg_root"

	# Write breadcrumb to registry data directory
	if [ "$via_ssh" ]; then
		local _ssh_cmd="ssh -i $reg_ssh_key -F $ssh_conf_file $reg_ssh_user@$reg_host"
		reg_write_breadcrumb "$_ssh_cmd"
	else
		reg_write_breadcrumb
	fi
}

# --- reg_cleanup_backup -------------------------------------------------------
# Remove the hidden regcreds backup after a successful install + verify.
reg_cleanup_backup() {
	local _bk
	_bk=$(_regcreds_bk "$regcreds_dir")
	if [ -d "$_bk" ]; then
		rm -rf "$_bk"
		aba_debug "Removed regcreds backup: $_bk"
	fi
}

# --- _reg_host_run ------------------------------------------------------------
# Run a shell snippet locally (bash -c) or via an ssh command-prefix string.
# Usage: _reg_host_run [<ssh_cmd>] <shell_command>
_reg_host_run() {
	local ssh_cmd="$1"
	local cmd="$2"

	if [ -n "$ssh_cmd" ]; then
		# Intentional word-split: ssh_cmd is a prefix like "ssh -i key -F conf user@host"
		# shellcheck disable=SC2086
		$ssh_cmd "$cmd"
	else
		bash -c "$cmd"
	fi
}

# --- _reg_port_probe_cmd ------------------------------------------------------
# Remote command: exit 0 when 127.0.0.1:port accepts TCP, exit 1 when the
# connection is refused. A netavark published port is a DNAT rule. ss does
# not show a listen socket, so this connect is the up/down check.
# timeout's own exit (124) is left intact so a hung connect fails closed.
# Usage: _reg_port_probe_cmd <port>
_reg_port_probe_cmd() {
	printf "timeout 3 bash -c 'echo >/dev/tcp/127.0.0.1/%s' >/dev/null 2>&1" "$1"
}

# --- _reg_port_open -----------------------------------------------------------
# Returns 0 when something accepts TCP on 127.0.0.1:port.
# Usage: _reg_port_open [<ssh_cmd>] <port>
_reg_port_open() {
	local ssh_cmd="$1"
	local port="$2"
	_reg_host_run "$ssh_cmd" "$(_reg_port_probe_cmd "$port")"
}

# --- _reg_port_closed ---------------------------------------------------------
# Returns 0 if the port is NOT accepting connections. For use with try_cmd.
# Usage: _reg_port_closed [<ssh_cmd>] <port>
_reg_port_closed() {
	local ssh_cmd="$1"
	local port="$2"
	! _reg_port_open "$ssh_cmd" "$port"
}

# --- _reg_port_bindable -------------------------------------------------------
# Returns 0 when nothing in the TCP table still owns the local port.
# A connect can fail while the socket is in TIME_WAIT. mirror-registry then
# dies with "address already in use". ss -tlnp does not show that socket.
# Usage: _reg_port_bindable [<ssh_cmd>] <port>
_reg_port_bindable() {
	local ssh_cmd="$1"
	local port="$2"
	_reg_host_run "$ssh_cmd" "o=\$(ss -H -tan 'sport = :${port}') || exit \$?; [ -z \"\$o\" ]"
}

# --- _reg_quay_ready ----------------------------------------------------------
# Returns 0 when Quay backend is serving requests (/v2/ returns 401 or 200).
# The /health/instance endpoint is unreliable: it reports 503 when
# registry_gunicorn is still initializing, even though the registry
# is already functional and serving /v2/ requests.
# Usage: _reg_quay_ready [<ssh_cmd>] <port>
_reg_quay_ready() {
	local ssh_cmd="$1"
	local port="$2"
	local _code
	# Use 127.0.0.1 instead of localhost: localhost may resolve to ::1 (IPv6)
	# and pasta/rootless podman may only forward on IPv4, causing TLS failures.
	_code=$(_reg_host_run "$ssh_cmd" "curl -sk -o /dev/null -w '%{http_code}' https://127.0.0.1:${port}/v2/ 2>/dev/null") || _code="000"
	# 401 = auth required (registry up), 200 = open access (registry up)
	[ "$_code" = "401" ] || [ "$_code" = "200" ]
}

# --- _reg_probe_set -----------------------------------------------------------
# Run a probe that uses exit 0 = present (stale), 1 = absent.
# Any other exit (SSH drop, missing tool, etc.) aborts -- never treat as gone.
# Usage: _reg_probe_set <ssh_cmd> <shell_command> <label> && stale+="..."
_reg_probe_set() {
	local ssh_cmd="$1"
	local cmd="$2"
	local label="$3"
	local rc=0

	_reg_host_run "$ssh_cmd" "$cmd" || rc=$?
	case "$rc" in
		0) return 0 ;;
		1) return 1 ;;
		*) aba_abort "Registry probe failed ($label, rc=$rc)" ;;
	esac
}

# --- reg_ask_delete_data — REMOVED -------------------------------------------
# Data directory is now preserved by default during uninstall.
# Deletion requires explicit --delete-data flag (sets REG_DELETE_DATA=1).
# See ADR: "uninstall should not destroy data by default."

# --- reg_rm_data_dir ----------------------------------------------------------
# Remove registry data directory, using sudo only for vendors that need it.
# Docker and omr use rootless podman (all files user-owned); quay v2 uses
# Ansible with become:yes (root-owned + postgres-owned files).
#
# Usage: reg_rm_data_dir <vendor> <dir>
#        reg_rm_data_dir <vendor> <dir> <ssh_cmd>   (remote)
reg_rm_data_dir() {
	local vendor="$1" dir="$2" ssh_cmd="${3:-}"

	if [ "$ssh_cmd" ]; then
		$ssh_cmd "[ -d '$dir' ]" 2>/dev/null || return 0
		aba_info "Removing registry data at $dir on $reg_host ..."
		case "$vendor" in
			quay)  $ssh_cmd "$SUDO rm -rf '$dir'" ;;
			*)     $ssh_cmd "rm -rf '$dir'" ;;
		esac
		# Remove empty parent data_dir (never HOME)
		$ssh_cmd "p=\$(dirname '$dir'); [ \"\$p\" != \"\$HOME\" ] && [ -d \"\$p\" ] && rmdir \"\$p\"" 2>/dev/null || true
	else
		[ -d "$dir" ] || return 0
		aba_info "Removing registry data at $dir ..."
		case "$vendor" in
			quay)  aba_sudo rm -rf "$dir" ;;
			*)     rm -rf "$dir" ;;
		esac
		# Remove empty parent data_dir (never HOME)
		local parent
		parent=$(dirname "$dir")
		if [ "$parent" != "$HOME" ] && [ -d "$parent" ]; then
			rmdir "$parent" 2>/dev/null || true
		fi
	fi
}

# --- reg_stale_report ---------------------------------------------------------
# Probe whether a registry is still present. Prints a multi-line report of
# leftovers (empty string = fully gone). Requires reg_root + reg_port from
# state.sh. Optional ssh_cmd probes a remote host instead of localhost.
# Probe/tool/SSH failures abort (fail closed) -- they must not look like "gone".
#
# Usage: _stale=$(reg_stale_report quay|docker|omr [ssh_cmd])
reg_stale_report() {
	local vendor="$1"
	local ssh_cmd="${2:-}"
	local port="${reg_port:-8443}"
	local stale=""
	local rc state

	# Exit 0 appends the listening line. Exit 1 is a free port and must not
	# fail the caller. _reg_probe_set aborts on any other status, so a
	# connect timeout is not reported as "gone".
	_reg_note_open_port() {
		_reg_probe_set "$ssh_cmd" "$(_reg_port_probe_cmd "$port")" "port $port" && \
			stale+="  Port $port still listening"$'\n'
		return 0
	}

	# Probe snippets: capture tool output first, then grep.
	# Never `tool | grep` alone — grep's "no match" (1) masks tool failures (e.g. 127)
	# even under pipefail (rightmost non-zero wins).
	case "$vendor" in
		quay)
			# Data dir is preserved by default; only check if --delete-data was used
			if [ "${REG_DELETE_DATA:-}" ]; then
				_reg_probe_set "$ssh_cmd" "test -d $reg_root" "reg_root" && \
					stale+="  reg_root ($reg_root) still exists"$'\n'
			fi
			_reg_note_open_port
			_reg_probe_set "$ssh_cmd" "_o=\$(podman ps -a --format '{{.Names}}') || exit \$?; echo \"\$_o\" | grep -qE 'quay-app|quay-redis|quay-postgres'" "quay containers" && \
				stale+="  Quay containers still present"$'\n'
			_reg_probe_set "$ssh_cmd" "_o=\$(podman secret ls --format '{{.Name}}') || exit \$?; echo \"\$_o\" | grep -q redis_pass" "redis_pass secret" && \
				stale+="  redis_pass podman secret still exists"$'\n'
			# Ansible-deployed Quay may create systemd user services
			rc=0
			state=$(_reg_host_run "$ssh_cmd" "systemctl --user is-active quay-app.service 2>/dev/null || true") || rc=$?
			if [ "$rc" -ne 255 ] && [ "$rc" -ne 127 ]; then
				echo "$state" | grep -qx "active" && stale+="  quay-app.service still active"$'\n'
			fi
			;;
		docker)
			if [ "${REG_DELETE_DATA:-}" ]; then
				_reg_probe_set "$ssh_cmd" "test -d $reg_root" "reg_root" && \
					stale+="  reg_root ($reg_root) still exists"$'\n'
			fi
			_reg_note_open_port
			_reg_probe_set "$ssh_cmd" "_o=\$(podman ps -a --format '{{.Names}}') || exit \$?; echo \"\$_o\" | grep -qE '^registry(-$port)?$'" "registry container" && \
				stale+="  registry container still present"$'\n'
			;;
		"$_OMR_VENDOR"|omr)
			if [ "${REG_DELETE_DATA:-}" ]; then
				_reg_probe_set "$ssh_cmd" "test -d $reg_root" "reg_root" && \
					stale+="  reg_root ($reg_root) still exists"$'\n'
			fi
			_reg_note_open_port
			# systemctl is-active: 0 + "active" = present; 3/"inactive" = gone.
			# SSH failure (255) or missing systemctl (127) must not look like gone.
			# Check both user-level and system-level (root creates system Quadlets).
			# Output may be multiline (user prints "inactive", then system prints
			# "active"), so grep for any "active" line instead of exact match.
			rc=0
			state=$(_reg_host_run "$ssh_cmd" "systemctl --user is-active quay.service 2>/dev/null || systemctl is-active quay.service 2>/dev/null") || rc=$?
			if [ "$rc" -eq 255 ] || [ "$rc" -eq 127 ]; then
				aba_abort "Registry probe failed (quay.service, rc=$rc)"
			fi
			echo "$state" | grep -qx "active" && stale+="  quay.service still active"$'\n'
			_reg_host_run "$ssh_cmd" "test -f ~/.config/containers/systemd/quay.container 2>/dev/null || test -f /etc/containers/systemd/quay.container 2>/dev/null" 2>/dev/null && \
				stale+="  Leftover Quadlet file (quay.container)"$'\n'
			;;
		*)
			aba_abort "reg_stale_report: unknown vendor '$vendor'"
			;;
	esac

	# Always succeed after a completed probe run. Individual absent-checks return 1
	# via `&&`, which must not make this function (or its $() caller) fail under set -e.
	printf '%s' "$stale"
	return 0
}

# --- reg_pre_install_stale_check ----------------------------------------------
# Detect stale state from a previous install that was not fully uninstalled.
# Wraps reg_stale_report with the standard pre-install guard: if the registry
# is already responding, skip the check (those are our resources from a resume).
# For Docker, stopped containers are excluded (the install script handles them).
# Usage: reg_pre_install_stale_check <vendor> [ssh_cmd]
reg_pre_install_stale_check() {
	local vendor="$1"
	local ssh_cmd="${2:-}"

	# Registry responding = our resources from a resume — skip
	if probe_host --any "$reg_url/v2/" "existing registry" 2>/dev/null; then
		return 0
	fi

	local _stale
	_stale=$(reg_stale_report "$vendor" "$ssh_cmd")

	# Docker: stopped containers are cleaned up during install (removed and
	# recreated), so don't flag them as stale during pre-install.
	if [ "$vendor" = "docker" ]; then
		_stale=$(echo "$_stale" | grep -v "registry container still present" || true)
	fi

	if [ -n "$_stale" ]; then
		local _where="${reg_host:-localhost}"
		[ -z "$ssh_cmd" ] && _where="localhost"
		aba_abort \
			"Stale registry state detected on $_where before install:" \
			"$_stale" \
			"A previous install was not fully cleaned up." \
			"Run '$(aba_cmd uninstall)' first, or clean up manually."
	fi
}

# --- reg_write_breadcrumb -----------------------------------------------------
# Write INSTALLED_BY_ABA.md to the registry data directory.
# Usage: reg_write_breadcrumb [ssh_cmd]
reg_write_breadcrumb() {
	local ssh_cmd="${1:-}"
	local _text="Mirror registry installed by ABA: https://github.com/sjbylo/aba.git
Installed from: $(hostname -f):$PWD
Date: $(date '+%Y-%m-%d %H:%M:%S')

On host $(hostname -f):
To verify:    cd $PWD && aba verify
To uninstall: cd $PWD && aba uninstall"

	if [ -n "$ssh_cmd" ]; then
		echo "$_text" | $ssh_cmd "cat > '$reg_root/INSTALLED_BY_ABA.md'"
	else
		echo "$_text" > "$reg_root/INSTALLED_BY_ABA.md"
	fi
}

# --- reg_load_state -----------------------------------------------------------
# Shared config setup for the uninstall and upgrade scripts (local and remote).
# Loads config, sources state.sh, makes regcreds_dir available.
# Sets: regcreds_dir, regcreds_display, plus all state.sh variables.
# Usage: reg_load_state <vendor_label>
reg_load_state() {
	local vendor_label="${1:-registry}"

	source <(normalize-aba-conf)
	source <(normalize-mirror-conf)
	export regcreds_dir=$HOME/.aba/mirror/$(basename "$PWD")
	export regcreds_display="regcreds"

	if [ ! -s "$regcreds_dir/state.sh" ]; then
		aba_abort "No $vendor_label registry state found in $regcreds_display/state.sh"
	fi

	source "$regcreds_dir/state.sh"
}

# --- reg_remote_load_state ----------------------------------------------------
# Shared setup for the remote uninstall and upgrade scripts: config + SSH verification.
# Extends reg_load_state with SSH connectivity check.
# Sets: $_ssh, ssh_conf_file (in addition to everything from reg_load_state)
# Usage: reg_remote_load_state <vendor_label>
reg_remote_load_state() {
	local vendor_label="${1:-registry}"

	reg_load_state "$vendor_label"

	ssh_conf_file=~/.aba/ssh.conf
	_ssh="ssh -i $reg_ssh_key -F $ssh_conf_file $reg_ssh_user@$reg_host"

	if ! $_ssh true; then
		aba_abort \
			"Cannot SSH to '$reg_ssh_user@$reg_host' using key '$reg_ssh_key'" \
			"The registry was installed remotely but SSH access has failed." \
			"Fix SSH connectivity and try again."
	fi
}

# =============================================================================
# Core vendor-specific uninstall helpers
# =============================================================================
# Stop the service, remove data (if approved), and verify clean.
# Called by both the per-vendor scripts and the fallback in reg-uninstall.sh.
#
# Each helper expects these globals to be set:
#   reg_root      Registry data directory
#   reg_port      Registry port (used by stale checks)
# For remote helpers, also: $_ssh (the SSH command prefix)
#
# Returns 0 on success, aborts on failure (stale state left behind).
# =============================================================================

# --- reg_docker_remove --------------------------------------------------------
# Core Docker uninstall: stop container + delete data + verify.
# Usage: reg_docker_remove [ssh_cmd]
reg_docker_remove() {
	local ssh_cmd="${1:-}"
	local _where="localhost"
	[ -n "$ssh_cmd" ] && _where="$reg_host"

	aba_info "Removing Docker registry on $_where ..."
	# Remove both new (registry-PORT) and legacy (registry) container names
	_reg_host_run "$ssh_cmd" "podman rm -f registry-${reg_port} 2>/dev/null; podman rm -f registry 2>/dev/null" || true

	if [ "${REG_DELETE_DATA:-}" ]; then
		reg_rm_data_dir docker "$reg_root" "$ssh_cmd"
	fi

	local _stale
	_stale=$(reg_stale_report docker "$ssh_cmd")
	if [ -n "$_stale" ]; then
		aba_abort \
			"Docker registry uninstall left stale state on $_where:" \
			"$_stale" \
			"Investigate and clean up manually before retrying."
	fi
}

# Quay keeps the server certificate in the data directory, next to the CA.
# Usage: _reg_quay_leaf_on_disk [ssh_cmd]
_reg_quay_leaf_on_disk() {
	local ssh_cmd="${1:-}"
	_reg_host_run "$ssh_cmd" "test -s '$reg_root/quay-config/ssl.cert' && test -s '$reg_root/quay-config/ssl.key'"
}

# --- reg_ensure_server_leaf ---------------------------------------------------
# Make the server certificate name $reg_host, signed by the CA key in the data
# directory. The CA file is not replaced. A leaf that already names this host
# is left as it is, so a same-host stop/start does not rewrite anything.
# Docker creates its CA when the key is absent. OMR creates its CA only when
# rootCA.pem is absent: mirror-registry stores that pem and no key, and the pem
# stays. Quay's installer creates its key; a Quay leaf that is not a file under
# the data directory stops here.
# Sets reg_leaf_reissued=1 when a leaf was written.
# Usage: reg_ensure_server_leaf <docker|quay|omr> [ssh_cmd]
reg_ensure_server_leaf() {
	local vendor="$1"
	local ssh_cmd="${2:-}"
	local out="" _tmp="" _hn="" _host_fixed=0 _omr_rc=0

	reg_leaf_reissued=0
	case "$vendor" in
		docker)
			# A new CA must sign a new leaf. Leaving the previous leaf in place
			# would serve a certificate this CA did not sign.
			out=$(_reg_host_run "$ssh_cmd" "set -e
mkdir -p '$reg_root/data/.docker-certs'
d='$reg_root/data/.docker-certs'
need=0
if [ ! -s \"\$d/ca.crt\" ] || [ ! -s \"\$d/ca.key\" ]; then
	openssl genrsa -out \"\$d/ca.key\" 4096
	openssl req -x509 -new -nodes -key \"\$d/ca.key\" -sha256 -days 3650 \
		-out \"\$d/ca.crt\" -subj '/CN=ABA-RegistryCA'
	need=1
fi
if [ ! -s \"\$d/registry.crt\" ] || [ ! -s \"\$d/registry.key\" ]; then
	need=1
elif ! openssl x509 -noout -ext subjectAltName -in \"\$d/registry.crt\" 2>/dev/null | grep -q 'DNS:${reg_host}\$'; then
	need=1
fi
if [ \"\$need\" = 1 ]; then
	openssl genrsa -out \"\$d/registry.key\" 4096
	openssl req -new -key \"\$d/registry.key\" -out \"\$d/registry.csr\" -subj '/CN=${reg_host}'
	printf '%s\n' 'subjectAltName = DNS:${reg_host}' 'extendedKeyUsage = serverAuth' > \"\$d/registry-ext.cnf\"
	openssl x509 -req -in \"\$d/registry.csr\" -CA \"\$d/ca.crt\" -CAkey \"\$d/ca.key\" -CAcreateserial \
		-out \"\$d/registry.crt\" -days 3650 -sha256 -extfile \"\$d/registry-ext.cnf\"
	rm -f \"\$d/registry.csr\" \"\$d/registry-ext.cnf\"
	echo ABA_LEAF_REISSUED
fi") || aba_abort "Failed to prepare the Docker registry certificate for $reg_host."
			;;
		quay)
			if ! _reg_quay_leaf_on_disk "$ssh_cmd"; then
				aba_abort \
					"Quay server certificate is not a file in the data directory ($reg_root/quay-config)." \
					"aba start cannot load a certificate that is not stored with the registry data."
			fi
			out=$(_reg_host_run "$ssh_cmd" "openssl x509 -noout -ext subjectAltName -in '$reg_root/quay-config/ssl.cert' 2>/dev/null" || true)
			if printf '%s\n' "$out" | grep -q "DNS:${reg_host}$"; then
				out=""
			else
				reg_quay_check_ca "$ssh_cmd"
				_tmp=$(_reg_host_run "$ssh_cmd" "mktemp -d /tmp/aba-leaf.XXXXXX")
				reg_quay_issue_leaf "$ssh_cmd" "$leaf_days" "$_tmp"
				# The installer stores a chain in ssl.cert (leaf, then the CA).
				# The CA file itself is not rewritten. The key is replaced first:
				# a failed cert write still has the old name, so the next start retries.
				if ! _reg_host_run "$ssh_cmd" "cat '$_tmp/ssl.key' > '$reg_root/quay-config/ssl.key' && cat '$_tmp/ssl.cert' '$reg_root/quay-rootCA/rootCA.pem' > '$reg_root/quay-config/ssl.cert' && rm -rf '$_tmp'"; then
					_reg_host_run "$ssh_cmd" "rm -rf '$_tmp'" || true
					aba_abort "Failed to install the new Quay server certificate in $reg_root/quay-config."
				fi
				out=$'ABA_LEAF_REISSUED\nABA_CERT_WRITTEN'
			fi
			# Quay exits when SERVER_HOSTNAME is not a name on the leaf.
			_hn=$(_reg_host_run "$ssh_cmd" "sed -n 's/^SERVER_HOSTNAME: //p' '$reg_root/quay-config/config.yaml'" 2>/dev/null || true)
			_hn=${_hn#\"}
			_hn=${_hn%\"}
			if [ -n "${reg_port:-}" ] && [ -n "$_hn" ] && [ "$_hn" != "${reg_host}:${reg_port}" ]; then
				if ! _reg_host_run "$ssh_cmd" "sed -i 's/^SERVER_HOSTNAME:.*/SERVER_HOSTNAME: ${reg_host}:${reg_port}/' '$reg_root/quay-config/config.yaml'"; then
					aba_abort "Failed to set Quay SERVER_HOSTNAME to ${reg_host}:${reg_port}."
				fi
				_host_fixed=1
				out="${out}"$'\n'"ABA_LEAF_REISSUED"
			fi
			;;
		"$_OMR_VENDOR"|omr)
			# mirror-registry stores rootCA.pem and does not store the key.
			# Replacing the pem would change the CA clusters already trust.
			_omr_rc=0
			out=$(_reg_host_run "$ssh_cmd" "set -e
mkdir -p '$reg_root'
if [ ! -s '$reg_root/rootCA.pem' ]; then
	openssl req -x509 -newkey rsa:2048 -nodes -sha256 -days 3650 \
		-subj '/CN=ABA-RegistryCA' \
		-addext 'basicConstraints=critical,CA:TRUE' \
		-keyout '$reg_root/rootCA.key' -out '$reg_root/rootCA.pem'
	chmod 600 '$reg_root/rootCA.key'
	rm -f '$reg_root/ssl.cert' '$reg_root/ssl.key'
elif [ ! -s '$reg_root/rootCA.key' ]; then
	if [ ! -s '$reg_root/ssl.cert' ] || [ ! -s '$reg_root/ssl.key' ] \
		|| ! openssl x509 -noout -ext subjectAltName -in '$reg_root/ssl.cert' 2>/dev/null | grep -q 'DNS:${reg_host}\$'; then
		echo ABA_OMR_NO_CA_KEY
		exit 1
	fi
fi
need=0
if [ ! -s '$reg_root/ssl.cert' ] || [ ! -s '$reg_root/ssl.key' ]; then
	need=1
elif ! openssl x509 -noout -ext subjectAltName -in '$reg_root/ssl.cert' 2>/dev/null | grep -q 'DNS:${reg_host}\$'; then
	need=1
fi
if [ \"\$need\" = 1 ]; then
	openssl req -new -newkey rsa:2048 -nodes -keyout '$reg_root/ssl.key' \
		-subj '/CN=${reg_host}' -addext 'subjectAltName=DNS:${reg_host}' \
		-out '$reg_root/ssl.csr'
	openssl x509 -req -in '$reg_root/ssl.csr' -CA '$reg_root/rootCA.pem' -CAkey '$reg_root/rootCA.key' \
		-set_serial 0x\$(openssl rand -hex 16) -days 3650 -sha256 -copy_extensions copy \
		-out '$reg_root/ssl.cert'
	rm -f '$reg_root/ssl.csr'
	chmod 600 '$reg_root/ssl.key'
	echo ABA_LEAF_REISSUED
fi") || _omr_rc=$?
			if [ "$_omr_rc" -ne 0 ]; then
				if printf '%s\n' "$out" | grep -q ABA_OMR_NO_CA_KEY; then
					aba_abort "OMR data directory has rootCA.pem and no rootCA.key ($reg_root)." \
						"The server certificate cannot be reissued for $reg_host without that key." \
						"The existing CA was left unchanged."
				fi
				aba_abort "Failed to prepare the OMR registry certificate for $reg_host."
			fi
			;;
		*)
			aba_abort "reg_ensure_server_leaf: unknown vendor '$vendor'"
			;;
	esac
	if printf '%s\n' "$out" | grep -q ABA_LEAF_REISSUED; then
		reg_leaf_reissued=1
		if [ "$_host_fixed" = 1 ] && ! printf '%s\n' "$out" | grep -q ABA_CERT_WRITTEN; then
			aba_info "Set Quay SERVER_HOSTNAME to ${reg_host}:${reg_port}."
		else
			aba_info "Issued a server certificate for $reg_host from the registry CA."
			if [ "$_host_fixed" = 1 ]; then
				aba_info "Set Quay SERVER_HOSTNAME to ${reg_host}:${reg_port}."
			fi
		fi
	fi
}

# After Quay's installer returns. A copied data dir may still name the previous
# host, and the installer leaves that leaf in place when the files are already
# there. A fresh install has no leaf file yet, so this returns and the
# installer keeps the certificate it just wrote. The pod is restarted only
# when the leaf was rewritten.
# Usage: reg_quay_reissue_installed_leaf [ssh_cmd]
reg_quay_reissue_installed_leaf() {
	local ssh_cmd="${1:-}"

	_reg_quay_leaf_on_disk "$ssh_cmd" || return 0
	reg_ensure_server_leaf quay "$ssh_cmd"
	if [ "$reg_leaf_reissued" = 1 ]; then
		aba_info "Restarting Quay to load the new server certificate${ssh_cmd:+ on $reg_host} ..."
		_reg_host_run "$ssh_cmd" "podman pod restart quay-pod" \
			|| aba_abort "Quay did not restart with the new server certificate${ssh_cmd:+ on $reg_host}."
	fi
}

# Copy the data-dir CA into regcreds when it is not the one verify already trusts.
# The pull secret and state.sh are left alone.
# Usage: _reg_sync_regcreds_ca <vendor> [ssh_cmd]
_reg_sync_regcreds_ca() {
	local vendor="$1"
	local ssh_cmd="${2:-}"
	local src="" fp_data="" fp_saved=""

	case "$vendor" in
		docker) src="$reg_root/data/.docker-certs/ca.crt" ;;
		quay) src="$reg_root/quay-rootCA/rootCA.pem" ;;
		"$_OMR_VENDOR"|omr) src="$reg_root/rootCA.pem" ;;
		*) return 0 ;;
	esac
	[ -n "${regcreds_dir:-}" ] || return 0

	fp_data=$(_reg_host_run "$ssh_cmd" "openssl x509 -in '$src' -noout -fingerprint -sha256" 2>/dev/null || true)
	fp_data="${fp_data#*=}"
	[ -n "$fp_data" ] || aba_abort "Cannot read the registry CA at $src."
	if [ -s "$regcreds_dir/rootCA.pem" ]; then
		fp_saved=$(openssl x509 -in "$regcreds_dir/rootCA.pem" -noout -fingerprint -sha256 2>/dev/null || true)
		fp_saved="${fp_saved#*=}"
		[ "$fp_data" = "$fp_saved" ] && return 0
	fi

	aba_info "Registry CA in the data directory differs from the saved CA. Updating trust ..."
	mkdir -p "$regcreds_dir"
	if [ -n "$ssh_cmd" ]; then
		_reg_fetch_ca "${reg_ssh_user}@${reg_host}:$src" --ssh
	else
		_reg_fetch_ca "$src"
	fi
	trust_root_ca "$regcreds_dir/rootCA.pem"
}

# --- reg_omr_install_or_recover -----------------------------------------------
# Run mirror-registry install (fresh or reinstall-with-data), with a temporary
# WORKAROUND for OMR's hardcoded 30s health-check timeout.
#
# Why: on timeout the Quadlet is often already written, but install exits
# non-zero. A blind second 'install' then fails with "existing installation
# found". Recovery: start quay.service + probe; if still down, uninstall the
# service (keep data) and retry install once; probe again if that also times out.
# A start that fails for another reason (the port is still taken) also leaves
# the Quadlet, and so does the install that then finds it. That case does not
# start the service. It uses the same keep-data uninstall and one install.
# That second recovery stays after the health-timeout workaround is removed.
#
# TEMPORARY — remove once OMR has a longer/configurable health timeout and we
# have re-tested clean installs without this path. Tracked in BACKLOG.md:
#   "OMR health check timeout too short" and
#   "OMR install: remove ABA 30s health-timeout workaround".
#
# Requires globals: reg_root, reg_host, reg_port, reg_user, reg_pw, reg_url,
#                   _OMR_LOG_FLAG, _OMR_VENDOR
# Usage (local):  reg_omr_install_or_recover <bin> <image-archive>
# Usage (remote): reg_omr_install_or_recover <bin> <image-archive> <ssh_cmd> <remote_dir>
#   remote: bin is unused for exec; remote_dir must contain mirror-registry and
#   the image archive basename.
# Returns 0 if registry is up (install ok or recovered), 1 on hard failure.
reg_omr_install_or_recover() {
	local bin="$1"
	local image_archive="$2"
	local ssh_cmd="${3:-}"
	local remote_dir="${4:-}"
	local _log _rc=0 _where="localhost"

	[ -n "$ssh_cmd" ] && _where="$reg_host"
	_log=$(mktemp) || aba_abort "Failed to create temp file for $_OMR_VENDOR install log"
	local _omr_ca_stash=""

	# mirror-registry install deletes rootCA.pem and leaves the key. The leaf
	# is signed by that CA. A missing pem on the next attempt is treated as
	# "no CA" and a new one is minted. Keep the pem outside the data dir.
	_reg_omr_save_ca() {
		[ -n "${_omr_ca_stash:-}" ] && return 0
		_omr_ca_stash=$(_reg_host_run "$ssh_cmd" "mktemp /tmp/aba-omr-ca.XXXXXX") \
			|| aba_abort "Failed to keep a copy of the OMR CA."
		if ! _reg_host_run "$ssh_cmd" "cp -f '$reg_root/rootCA.pem' '$_omr_ca_stash' && chmod 644 '$_omr_ca_stash'"; then
			_reg_host_run "$ssh_cmd" "rm -f '$_omr_ca_stash'" || true
			_omr_ca_stash=""
			aba_abort "Failed to keep a copy of the OMR CA at $reg_root/rootCA.pem."
		fi
	}
	_reg_omr_restore_ca() {
		[ -n "${_omr_ca_stash:-}" ] || return 0
		if ! _reg_host_run "$ssh_cmd" "
			if [ ! -s '$reg_root/rootCA.pem' ]; then
				rm -f '$reg_root/rootCA.pem'
				cp -f '$_omr_ca_stash' '$reg_root/rootCA.pem'
				chmod 644 '$reg_root/rootCA.pem'
			fi
		"; then
			aba_abort "Failed to restore the OMR CA at $reg_root/rootCA.pem."
		fi
	}
	_reg_omr_drop_ca_stash() {
		[ -n "${_omr_ca_stash:-}" ] || return 0
		_reg_host_run "$ssh_cmd" "rm -f '$_omr_ca_stash'" || true
		_omr_ca_stash=""
	}

	# --- inner: one install attempt (fresh vs reinstall by admin-password) ---
	# Certificate prep stays outside this function. It aborts, and the caller
	# captures this function's output. An abort in here would exit before that
	# output is shown.
	_reg_omr_do_install() {
		# One pair of flags for the fresh install and the keep-data install.
		local _tls="-ssl-cert $reg_root/ssl.cert -ssl-key $reg_root/ssl.key"
		if [ -n "$ssh_cmd" ]; then
			local _rbin="$remote_dir/mirror-registry"
			local _rimg="$remote_dir/$(basename "$image_archive")"
			# shellcheck disable=SC2086
			$ssh_cmd "
				set -e
				if [ -f $reg_root/auth/admin-password ]; then
					echo '[ABA] Existing data detected — reinstalling (preserving data) ...'
					$_rbin install $_OMR_LOG_FLAG -data-dir $reg_root -hostname $reg_host -port $reg_port $_tls -image-archive $_rimg
				else
					echo '$reg_pw' | $_rbin install $_OMR_LOG_FLAG -data-dir $reg_root -hostname $reg_host -port $reg_port $_tls -init-user $reg_user -init-password-stdin -image-archive $_rimg
				fi
			"
		else
			local -a _base=(
				-data-dir "$reg_root"
				-hostname "$reg_host"
				-port "$reg_port"
				-ssl-cert "$reg_root/ssl.cert"
				-ssl-key "$reg_root/ssl.key"
			)
			if [ -f "$reg_root/auth/admin-password" ]; then
				aba_info "Existing data detected at $reg_root — reinstalling (preserving data) ..."
				# shellcheck disable=SC2086
				"$bin" install \
					$_OMR_LOG_FLAG \
					"${_base[@]}" \
					-image-archive "$image_archive"
			else
				aba_info "Running: $bin install -data-dir $reg_root -hostname $reg_host -port $reg_port ..."
				# shellcheck disable=SC2086
				echo "$reg_pw" | "$bin" install \
					$_OMR_LOG_FLAG \
					"${_base[@]}" \
					-init-user "$reg_user" \
					-init-password-stdin \
					-image-archive "$image_archive"
			fi
		fi
	}

	# --- inner: start quay + probe /v2/ ---
	_reg_omr_try_start_and_probe() {
		local _msg="$1"
		aba_debug "OMR workaround: sleep 2s, then systemctl start quay.service on $_where"
		sleep 2
		_reg_host_run "$ssh_cmd" \
			"systemctl --user start quay.service 2>/dev/null || systemctl start quay.service 2>/dev/null || true"
		aba_debug "OMR workaround: probing $reg_url/v2/ (up to ~60s)"
		if try_cmd -n 30 -d 2 -m "$_msg" -- \
			probe_host --any --quick "$reg_url/v2/" "omr health-timeout recovery"; then
			# Keep as warn so the workaround is visible in normal (non-debug) logs
			aba_warn "$_OMR_VENDOR registry is up after ABA health-timeout WORKAROUND on $_where." \
				"OMR's install timed out at 30s; ABA started quay.service and waited." \
				"Temporary — see BACKLOG.md (remove once OMR health timeout is fixed)."
			return 0
		fi
		aba_debug "OMR workaround: probe still failing after start+wait on $_where"
		return 1
	}

	# --- inner: uninstall service only (keep data) so install can be retried ---
	_reg_omr_uninstall_service_keep_data() {
		aba_debug "OMR workaround: uninstall service (keep data) on $_where so install can retry"
		if [ -n "$ssh_cmd" ]; then
			# shellcheck disable=SC2086
			$ssh_cmd "'$remote_dir/mirror-registry' uninstall $_OMR_LOG_FLAG -data-dir '$reg_root' -auto-approve" || true
		else
			"$bin" uninstall $_OMR_LOG_FLAG -data-dir "$reg_root" -auto-approve || true
		fi
	}

	# The previous publisher can hold the port after its container is gone.
	# Installing again while it is held fails the same way, and the caller
	# then looks like a failed install that a later retry happens to pass.
	_reg_wait_port_bindable() {
		local n=0
		if _reg_port_bindable "$ssh_cmd" "$reg_port"; then
			return 0
		fi
		aba_info "Port $reg_port is still held on $_where. Waiting for it to close before installing again."
		while [ "$n" -lt 30 ]; do
			sleep 2
			n=$(( n + 1 ))
			if _reg_port_bindable "$ssh_cmd" "$reg_port"; then
				return 0
			fi
		done
		aba_warn "Port $reg_port is still held on $_where." \
			"Installing once more anyway."
		return 0
	}

	# Uninstall can drop the pem. Put it back before the retry mints a new CA.
	_reg_omr_reinstall_keep_data() {
		_reg_omr_uninstall_service_keep_data
		_reg_omr_restore_ca
		_reg_wait_port_bindable
		sleep 2
		_reg_omr_run_logged_install
	}

	# Prep aborts on its own. It stays outside the captured install so that
	# text reaches the terminal. The capture is only the mirror-registry
	# transcript, which is printed afterwards for the health-check check.
	_reg_omr_run_logged_install() {
		reg_ensure_server_leaf "$_OMR_VENDOR" "$ssh_cmd"
		_reg_omr_save_ca
		set +e
		_reg_omr_do_install >"$_log" 2>&1
		_rc=$?
		set -e
		_reg_omr_restore_ca
		cat "$_log"
	}

	_reg_omr_run_logged_install

	if [ "$_rc" -eq 0 ]; then
		_reg_omr_drop_ca_stash
		rm -f "$_log"
		return 0
	fi

	# Only recover the known OMR 30s health-check failure mode.
	# A leftover Quadlet is the other failure install can undo itself:
	# the service failed to start, or a later install found the unit file.
	if ! grep -qE 'health check:.*(timeout|timed out)' "$_log"; then
		if grep -qE 'existing installation found|start service:|address already in use' "$_log"; then
			aba_warn "$_OMR_VENDOR install left the service in place on $_where." \
				"Removing the service, keeping the data, and installing once more."
			_reg_omr_reinstall_keep_data
			if [ "$_rc" -eq 0 ]; then
				_reg_omr_drop_ca_stash
				rm -f "$_log"
				return 0
			fi
		else
			aba_debug "OMR install failed (exit=$_rc) without health-check timeout — no workaround"
		fi
		_reg_omr_drop_ca_stash
		rm -f "$_log"
		return "$_rc"
	fi

	# User-visible: ABA is forced to apply a temporary workaround
	aba_warn "$_OMR_VENDOR install FAILED the hardcoded 30s health-check on $_where." \
		"ABA is applying a TEMPORARY WORKAROUND (OMR often left the Quadlet installed)." \
		"Step 1: start quay.service and wait for /v2/ — see BACKLOG.md."

	if _reg_omr_try_start_and_probe "Wait for $_OMR_VENDOR after health-timeout on $_where"; then
		_reg_omr_drop_ca_stash
		rm -f "$_log"
		return 0
	fi

	aba_warn "$_OMR_VENDOR still not responding after start+wait — WORKAROUND step 2:" \
		"remove failed service (keeping data) and retry install once."
	_reg_omr_reinstall_keep_data

	if [ "$_rc" -eq 0 ]; then
		aba_warn "$_OMR_VENDOR install succeeded on retry after ABA health-timeout WORKAROUND." \
			"Temporary — see BACKLOG.md (remove once OMR health timeout is fixed)."
		_reg_omr_drop_ca_stash
		rm -f "$_log"
		return 0
	fi

	if grep -qE 'health check:.*(timeout|timed out)' "$_log"; then
		aba_warn "Retry install also hit the 30s health-check timeout — WORKAROUND: start+wait again."
		if _reg_omr_try_start_and_probe "Wait for $_OMR_VENDOR after install retry on $_where"; then
			_reg_omr_drop_ca_stash
			rm -f "$_log"
			return 0
		fi
	fi

	aba_debug "OMR health-timeout workaround exhausted on $_where"
	_reg_omr_drop_ca_stash
	rm -f "$_log"
	return 1
}

# OMR 3 ships one binary, built for RHEL 9. It runs on RHEL 9 and RHEL 10.
# Download, save, and aba bundle must not call these: the host that builds
# the bundle is not the host that will run the installer.
reg_omr_os_supported() {
	local id="${1:-}" ver="${2:-}" major
	[ "$id" = "rhel" ] || return 1
	major="${ver%%.*}"
	[ "$major" = "9" ] || [ "$major" = "10" ]
}

reg_omr_local_supported() {
	local line id ver
	[ -r /etc/os-release ] || return 1
	line=$(. /etc/os-release; printf '%s %s' "$ID" "$VERSION_ID")
	id=${line%% *}
	ver=${line#* }
	reg_omr_os_supported "$id" "$ver"
}

reg_omr_require_os() {
	local where="$1" id="${2:-}" ver="${3:-}" shown
	reg_omr_os_supported "$id" "$ver" && return 0
	if [ "$id" = "rhel" ] && [ -n "$ver" ]; then
		shown="RHEL $ver"
	elif [ -n "$id" ]; then
		shown="$id ${ver:-unknown}"
	else
		shown="an unknown OS"
	fi
	aba_abort "OMR 3 runs only on RHEL 9 or RHEL 10." \
		"$where is $shown." \
		"On RHEL 8, install the Quay mirror registry: aba install --vendor quay"
}

reg_omr_require_local() {
	local line id ver
	if [ ! -r /etc/os-release ]; then
		reg_omr_require_os "$(hostname -s)" "" ""
	fi
	line=$(. /etc/os-release; printf '%s %s' "$ID" "$VERSION_ID")
	id=${line%% *}
	ver=${line#* }
	reg_omr_require_os "$(hostname -s)" "$id" "$ver"
}

# $_ssh is the remote shell set up by reg_remote_pre_install.
reg_omr_require_remote() {
	local line id ver
	line=$( $_ssh '. /etc/os-release; printf "%s %s\n" "$ID" "$VERSION_ID"' ) || \
		aba_abort "Could not read /etc/os-release on $reg_host."
	line=${line%%$'\n'*}
	id=${line%% *}
	ver=${line#* }
	reg_omr_require_os "$reg_host" "$id" "$ver"
}

# --- _omr_ensure_binary ----------------------------------------------------
# Ensure the omr mirror-registry binary exists and is healthy.  Extracts from
# the podman image (loaded from omr-image-$ARCH.tgz if needed).  Detects and
# replaces a corrupt binary.
# Used by: reg-install-omr.sh, reg-install-omr-remote.sh, reg_omr_remove().
_omr_ensure_binary() {
	local _bin_dir
	_bin_dir=$(aba_installer_dir omr)
	local _bin="$_bin_dir/mirror-registry"
	local _image_file="$_bin_dir/omr-image-${ARCH}.tgz"
	mkdir -p "$_bin_dir"

	# Already exists and healthy?
	if [ -x "$_bin" ]; then
		if ! reg_omr_local_supported; then
			# This host cannot execute the RHEL 9 binary. Keep a non-empty
			# file so a bundle or a copy to a RHEL 9/10 host still has it.
			[ -s "$_bin" ] && return 0
		elif "$_bin" version >/dev/null 2>&1; then
			return 0
		else
			aba_warn "Binary $_bin exists but appears corrupt — re-extracting"
			rm -f "$_bin"
		fi
	fi

	aba_info "$_OMR_VENDOR binary not found — extracting ..."

	# Load the image into podman if not already present.
	if ! podman image exists "$_OMR_IMAGE" 2>/dev/null; then
		if [ -f "$_image_file" ]; then
			aba_info "Loading $_OMR_VENDOR image from $_image_file ..."
			podman load -i "$_image_file" || \
				aba_abort "Failed to load $_OMR_VENDOR image from $_image_file." \
					"The archive may be corrupt. Delete it and retry."
		else
			aba_abort "$_OMR_VENDOR binary '$_bin' not found and image '$_image_file' is missing." \
				"Re-run from the ABA repo that originally installed the registry," \
				"or copy '$_image_file' into $(pwd)."
		fi
	fi

	mkdir -p "$_bin_dir"
	local _cid
	_cid=$(podman create "$_OMR_IMAGE")
	podman cp "$_cid:/mirror-registry" "$_bin"
	podman rm "$_cid" >/dev/null
	chmod +x "$_bin"
	aba_info "Extracted $_bin"
}

# --- reg_omr_remove -------------------------------------------------------
# Core omr uninstall: call the tool's own 'uninstall' command.
# Same pattern as reg_quay_remove — use the tool, then verify clean.
# Usage: reg_omr_remove [ssh_cmd]
reg_omr_remove() {
	local ssh_cmd="${1:-}"
	local _where="localhost"
	[ -n "$ssh_cmd" ] && _where="$reg_host"

	aba_info "Uninstalling $_OMR_VENDOR registry on $_where ..."

	local _uninst_rc=0
	if [ -n "$ssh_cmd" ]; then
		# Remote: ensure mirror-registry binary is on remote host
		local _bin_dir="omr"
		local _bin
		_bin="$(aba_installer_dir omr)/mirror-registry"

		if ! $ssh_cmd "test -x '$reg_root/../$_bin_dir/mirror-registry' 2>/dev/null"; then
			aba_info "mirror-registry binary not found on remote host, uploading ..."
			_omr_ensure_binary
			local _scp="scp -i $reg_ssh_key -F $ssh_conf_file"
			local _target="$reg_ssh_user@$reg_host"
			$ssh_cmd "mkdir -p '$reg_root/../$_bin_dir'" || true
			$_scp "$_bin" "$_target:$reg_root/../$_bin_dir/mirror-registry" || \
				aba_abort "Failed to copy mirror-registry binary to $reg_host"
		fi

		local _remote_bin="$reg_root/../$_bin_dir/mirror-registry"
		aba_info "Running: mirror-registry uninstall on $reg_host ..."
		if [ "${REG_DELETE_DATA:-}" ]; then
			$ssh_cmd "'$_remote_bin' uninstall $_OMR_LOG_FLAG -data-dir '$reg_root' -auto-approve -purge" || _uninst_rc=$?
		else
			$ssh_cmd "'$_remote_bin' uninstall $_OMR_LOG_FLAG -data-dir '$reg_root' -auto-approve" || _uninst_rc=$?
		fi
	else
		# Local
		local _bin
		_bin="$(aba_installer_dir omr)/mirror-registry"
		_omr_ensure_binary

		aba_info "Running: mirror-registry uninstall -data-dir $reg_root ..."
		if [ "${REG_DELETE_DATA:-}" ]; then
			"$_bin" uninstall $_OMR_LOG_FLAG -data-dir "$reg_root" -auto-approve -purge || _uninst_rc=$?
		else
			"$_bin" uninstall $_OMR_LOG_FLAG -data-dir "$reg_root" -auto-approve || _uninst_rc=$?
		fi
	fi

	# Quadlet removal triggers async systemd processing — wait for the service
	# to fully deactivate before checking for stale state.
	try_cmd -n 10 -d 1 -m "Wait for quay.service to stop on $_where" -- \
		_reg_host_run "$ssh_cmd" "! systemctl --user is-active quay.service 2>/dev/null && ! systemctl is-active quay.service 2>/dev/null" >/dev/null 2>&1 || true

	local _stale
	_stale=$(reg_stale_report "$_OMR_VENDOR" "$ssh_cmd")
	if [ -n "$_stale" ]; then
		if [ "$_uninst_rc" -ne 0 ]; then
			aba_abort \
				"mirror-registry uninstall failed (exit=$_uninst_rc) and left stale state on $_where:" \
				"$_stale" \
				"Investigate the uninstall failure above. Do not force-clean past an aba failure."
		fi
		aba_abort \
			"mirror-registry uninstall reported success but left stale state on $_where:" \
			"$_stale" \
			"Investigate and clean up manually before retrying."
	fi
}

# --- reg_quay_remove ----------------------------------------------------------
# Core Quay (mirror-registry) uninstall.
# Local: runs ./mirror-registry uninstall directly.
# Remote: ensures binary is on remote host, then runs via SSH.
# Usage: reg_quay_remove [ssh_cmd]
reg_quay_remove() {
	local ssh_cmd="${1:-}"
	local _where="localhost"
	[ -n "$ssh_cmd" ] && _where="$reg_host"

	aba_info "Uninstalling Quay registry on $_where ..."

	if [ -n "$ssh_cmd" ]; then
		# Same temp directory as remote install. The parent of reg_root is the
		# home directory when data_dir is ~, so the tarball must not be
		# extracted there.
		local tarball=""
		local _quay_dir
		_quay_dir=$(aba_installer_dir quay)
		for f in "$_quay_dir"/mirror-registry-*.tar.gz; do
			[ -f "$f" ] && tarball="$f" && break
		done
		if [ -z "$tarball" ]; then
			aba_abort "mirror-registry tarball not found in $_quay_dir. Run 'aba -d mirror uninstall' so the Makefile provides it."
		fi

		_ssh="$ssh_cmd"
		reg_remote_work_dir reg-uninstall

		aba_info "Copying mirror-registry tarball to $reg_host ..."
		$_scp "$tarball" "$_target:$remote_dir/" || \
			aba_abort "Failed to copy mirror-registry tarball to $reg_host"
		# scp stores the basename. $tarball is absolute (mirror/quay/...).
		$ssh_cmd "tar -C '$remote_dir' --no-same-owner -xmzf '$remote_dir/$(basename "$tarball")'" || \
			aba_abort "Failed to extract mirror-registry on $reg_host"

		# mirror-registry hardcodes --name ansible_runner_instance without --replace
		$ssh_cmd "podman rm -f ansible_runner_instance 2>/dev/null" || true

		aba_info "Running: mirror-registry uninstall on $reg_host ..."
		local _uninst_rc=0
		if [ "${REG_DELETE_DATA:-}" ]; then
			$ssh_cmd "cd '$remote_dir' && ./mirror-registry uninstall -v --autoApprove $reg_root_opts" || _uninst_rc=$?
		else
			$ssh_cmd "cd '$remote_dir' && printf 'n\n' | ./mirror-registry uninstall -v $reg_root_opts" || _uninst_rc=$?
		fi
	else
		# Local
		ensure_quay_registry
		podman rm -f ansible_runner_instance 2>/dev/null || true

		local _uninst_rc=0
		if [ "${REG_DELETE_DATA:-}" ]; then
			aba_info "Running command: ./mirror-registry uninstall -v --autoApprove $reg_root_opts"
			./mirror-registry uninstall -v --autoApprove $reg_root_opts || _uninst_rc=$?
		else
			aba_info "Running command: ./mirror-registry uninstall -v $reg_root_opts  (keeping data)"
			printf 'n\n' | ./mirror-registry uninstall -v $reg_root_opts || _uninst_rc=$?
		fi
	fi

	# mirror-registry's Ansible playbook does not remove podman secrets.
	# Clean up redis_pass to prevent stale-state detection on next install.
	if [ -n "$ssh_cmd" ]; then
		$ssh_cmd "podman secret rm redis_pass 2>/dev/null" || true
	else
		podman secret rm redis_pass 2>/dev/null || true
	fi

	local _stale
	_stale=$(reg_stale_report quay "$ssh_cmd")
	if [ -n "$_stale" ]; then
		if [ "$_uninst_rc" -ne 0 ]; then
			aba_abort \
				"mirror-registry uninstall failed (exit=$_uninst_rc) and left stale state on $_where:" \
				"$_stale" \
				"Investigate the uninstall failure above. Do not force-clean past an aba failure."
		fi
		aba_abort \
			"mirror-registry uninstall reported success but left stale state on $_where:" \
			"$_stale" \
			"Investigate why mirror-registry's Ansible playbook did not fully clean up."
	fi
	[ "${_uninst_rc:-0}" -ne 0 ] && \
		aba_info "mirror-registry uninstall exited $_uninst_rc but registry is fully gone -- treating as success"

	# When keeping data (no REG_DELETE_DATA), fix ownership of persisted files.
	# Quay containers run in a user namespace, creating files owned by mapped UIDs
	# (e.g. 101000) that the host user cannot modify.  Without this, re-install
	# fails with PermissionError on quay-storage/uploads.
	# Inside 'podman unshare', UID 0 maps to the host user — so chown 0:0 gives
	# the files back to the calling user.
	if [ -z "${REG_DELETE_DATA:-}" ]; then
		aba_debug "Fixing ownership of persisted data in $reg_root"
		if [ -n "$ssh_cmd" ]; then
			$ssh_cmd "podman unshare chown -R 0:0 '$reg_root'" 2>/dev/null || true
		else
			podman unshare chown -R 0:0 "$reg_root" 2>/dev/null || true
		fi
	fi
}

# --- reg_finish_uninstall -----------------------------------------------------
# Clear persistent regcreds after a verified-clean uninstall (or already-gone).
# Usage: reg_finish_uninstall <vendor> ["already uninstalled"|"uninstall successful"]
reg_finish_uninstall() {
	local vendor="$1"
	local msg="${2:-uninstall successful}"

	# Data dir is preserved by default.  Remember the login, because Quay will
	# not apply a newly generated password to a user that already exists.
	if [ -z "${REG_DELETE_DATA:-}" ] && [ -n "${reg_root:-}" ] && [ -d "$reg_root" ] && [ -n "${reg_pw:-}" ]; then
		printf "reg_user='%s'\nreg_pw='%s'\n" "$reg_user" "$reg_pw" > "$reg_root/.aba-reuse-creds"
		chmod 600 "$reg_root/.aba-reuse-creds"
		aba_info "Saved the registry login in $reg_root/.aba-reuse-creds for the next install."
	fi

	rm -rf "${regcreds_dir:?}"

	# Remove the local regcreds symlink (now dangling) so reinstall can recreate it
	[ -L "regcreds" ] && rm -f "regcreds"

	# The install wrote a sigstore write exception for this host and port.
	# The registry is gone, so the exception goes with it. The next install
	# writes it again.
	if [ -n "${reg_host:-}" ] && [ -n "${reg_port:-}" ]; then
		drop_sigstore_mirror_config "$reg_host:$reg_port"
	fi

	aba_success "${vendor} registry ${msg}"
}

# --- reg_check_v2_auth --------------------------------------------------------
# Verify registry is reachable and credentials are valid via /v2/.
# Handles both Basic auth (Docker) and Bearer token exchange (Quay/OMR).
# Usage: reg_check_v2_auth <url> <user> <password>
#   url       Base registry URL, e.g. https://host:port
#   user      Registry username
#   password  Registry password
# Returns 0 on success, 1 on failure.
reg_check_v2_auth() {
	local url="$1" user="$2" pw="$3"

	# Try Basic auth first (works for Docker registry)
	local code
	code=$(curl -k -sS -o /dev/null -w "%{http_code}" \
		--connect-timeout 3 -u "$user:$pw" "$url/v2/" 2>/dev/null) || return 1
	if [ "$code" = "200" ]; then
		return 0
	fi

	# Basic auth returned 401 — try Bearer token exchange (Quay/OMR)
	# Parse service from the challenge header but always use the known-reachable
	# registry URL for the token endpoint.  OMR in port-mapped containers may
	# advertise a realm on port 443 which is unreachable externally.
	if [ "$code" = "401" ]; then
		local hdr service token
		hdr=$(curl -k -sS -D- -o /dev/null --connect-timeout 3 "$url/v2/" 2>/dev/null) || return 1
		service=$(printf '%s\n' "$hdr" | sed -n 's/.*service="\([^"]*\)".*/\1/p' | head -1)
		if [ -z "$service" ]; then
			return 1
		fi

		token=$(curl -k -fsS --connect-timeout 3 -u "$user:$pw" \
			"$url/v2/auth?service=${service}" 2>/dev/null \
			| sed -n 's/.*"token":"\([^"]*\)".*/\1/p') || return 1
		if [ -z "$token" ]; then
			return 1
		fi

		curl -k -fsS --connect-timeout 3 -o /dev/null \
			-H "Authorization: Bearer $token" "$url/v2/"
		return $?
	fi

	return 1
}

# --- reg_remote_pre_install ---------------------------------------------------
# Shared SSH pre-checks for all remote registry installs.
# Sets globals: _ssh, remote_dir, remote_tmp
# Usage: reg_remote_pre_install <vendor>
reg_remote_pre_install() {
	local vendor="$1"

	reg_load_config
	reg_detect_existing

	reg_check_fqdn
	reg_setup_data_dir "$vendor"
	reg_generate_password

	aba_info "Registry configured for *remote* install (reg_ssh_key is defined in mirror.conf)."
	aba_info "Verifying SSH access to $reg_ssh_user@$reg_host ..."

	_ssh="ssh -i $reg_ssh_key -F $ssh_conf_file $reg_ssh_user@$reg_host"

	local flag_file="/tmp/.aba-ssh-probe-${reg_ssh_user}.$$.$RANDOM"
	rm -f "$flag_file" 2>/dev/null || aba_sudo rm -f "$flag_file" 2>/dev/null || true

	if ! $_ssh "touch $flag_file"; then
		aba_abort \
			"Cannot SSH to '$reg_ssh_user@$reg_host' using key '$reg_ssh_key'" \
			"Tested with command: ssh -i $reg_ssh_key $reg_ssh_user@$reg_host" \
			"Ensure password-less SSH to '$reg_ssh_user@$reg_host' is working." \
			"You might also need to set 'reg_ssh_user' in mirror.conf."
	fi

	if [ -f "$flag_file" ]; then
		rm -f "$flag_file" 2>/dev/null || aba_sudo rm -f "$flag_file" 2>/dev/null || true
		aba_abort \
			"Registry configured for *remote* install (reg_ssh_key is defined)." \
			"But $reg_host ($fqdn_ip) reaches this localhost ($(hostname -s)) instead!" \
			"Options:" \
			"1. Undefine 'reg_ssh_key' in mirror.conf for local installation." \
			"2. Update DNS so '$reg_host' resolves to the actual remote host."
	fi

	$_ssh rm -f "$flag_file"
	aba_info "SSH access to $reg_ssh_user@$reg_host is working."

	# Refuse before packages, the firewall, and the image copy.
	if [ "$vendor" = "$_OMR_VENDOR" ]; then
		reg_omr_require_remote
	fi

	aba_info "Checking prerequisites on remote host $reg_host (see .remote_host_check.out) ..."

	> .remote_host_check.out
	$_ssh "set -x; ip a" >> .remote_host_check.out 2>&1

	# Not rpms-internal.txt. A remote mirror host does not run make, python,
	# or nmstate. acl is on this list because mirror-registry's Ansible
	# runs setfacl on the SSH target. htpasswd stays in the Docker script.
	# The list lives in the repo. A mirror directory does not link templates/.
	# A failed read must not look like an empty package list.
	_remote_rpms=$("$ABA_ROOT/scripts/rpm-list.sh" "$ABA_ROOT/templates/rpms-remote.txt") || \
		aba_abort "Cannot read $ABA_ROOT/templates/rpms-remote.txt"
	reg_ensure_remote_pkgs "$_ssh" $_remote_rpms

	$_ssh "podman images" >> .remote_host_check.out 2>&1 || \
		aba_abort "podman is not working on remote host '$reg_host'." \
			"See .remote_host_check.out for details."

	# Resolve reg_root on remote host (~ may expand differently than localhost)
	# NB: $reg_root intentionally unquoted inside SSH to allow remote ~ expansion
	reg_root=$($_ssh "echo $reg_root")

	# Rebuild reg_root_opts with resolved path (see reg_setup_data_dir comment)
	if [ "$vendor" = "quay" ]; then
		reg_root_opts="--quayRoot $reg_root --quayStorage $reg_root/quay-storage --sqliteStorage $reg_root/sqlite-storage"
	fi

	aba_info "Using registry root dir on remote: $reg_root"

	reg_open_firewall --ssh

	reg_remote_work_dir reg-install
}

# --- reg_remote_work_dir ------------------------------------------------------
# Create a working directory on the remote host, removed when the script exits.
# Requires: $_ssh, reg_ssh_user, reg_ssh_key, reg_host, ssh_conf_file
# Sets globals: remote_tmp, remote_dir, _scp, _target
# Usage: reg_remote_work_dir <name_prefix>
reg_remote_work_dir() {
	remote_tmp="/tmp/.aba-${reg_ssh_user}"
	remote_dir="$remote_tmp/$1-$$"
	$_ssh "mkdir -p $remote_dir"
	trap '$_ssh "rm -rf $remote_dir" 2>/dev/null' EXIT

	_scp="scp -i $reg_ssh_key -F $ssh_conf_file"
	_target="$reg_ssh_user@$reg_host"
}

# --- reg_remote_post_install --------------------------------------------------
# Shared post-install for all remote registry installs.
# Fetches CA, generates pull secret, verifies connectivity, writes breadcrumb.
# Usage: reg_remote_post_install <vendor> <remote_ca_path>
reg_remote_post_install() {
	local vendor="$1"
	local remote_ca="$2"

	reg_post_install "$_target:$remote_ca" "$vendor" --ssh
	reg_wait_and_check_auth
}

# --- reg_wait_and_check_auth --------------------------------------------------
# Wait until the registry answers on /v2/, then check the login once.
# Requires: reg_host, reg_port, reg_user, reg_pw
reg_wait_and_check_auth() {
	# Phase 1: Wait for the registry HTTP endpoint to respond (no auth = no
	# lockout risk).  Safe to retry freely — just checks connectivity + TLS.
	if ! try_cmd -n 12 -d 5 -m "Wait for registry on ${reg_host}:${reg_port}" -- \
		probe_host --any "https://${reg_host}:${reg_port}/v2/" "registry readiness"; then
		aba_abort \
			"Registry on $reg_host is not responding on port $reg_port after 60s." \
			"Check firewall rules and that the registry service started correctly." \
			"Credentials saved. After fixing: $(aba_cmd verify)"
	fi

	# Phase 2: Single auth check — NO retry to avoid Quay brute-force lockout.
	# Quay locks accounts after ~5 failed login attempts; retrying auth when
	# the registry is slow to initialize burns through that budget fast.
	if ! reg_check_v2_auth "https://${reg_host}:${reg_port}" "$reg_user" "$reg_pw"; then
		aba_abort \
			"Registry on $reg_host is reachable but authentication failed." \
			"Check registry credentials (reg_user=$reg_user in mirror.conf)." \
			"Credentials saved. After fixing: $(aba_cmd verify)"
	fi
}

# =============================================================================
# Quay helpers shared by install and upgrade
# =============================================================================

# --- reg_quay_ensure_local_ssh ------------------------------------------------
# The Quay mirror-registry installer uses Ansible, which requires SSH to localhost.
# Try SSH first. Only attempt remediation if it fails.
reg_quay_ensure_local_ssh() {
	local flag_file="$ABA_TMP/flag.$RANDOM"
	local _quay_ssh_ok=""
	local temp_aba_key temp_aba_pub_key
	rm -f "$flag_file"

	if ssh -F "$ssh_conf_file" "$reg_host" "mkdir -p $ABA_TMP && touch $flag_file" >/dev/null 2>&1 && [ -f "$flag_file" ]; then
		_quay_ssh_ok=1
	fi
	rm -f "$flag_file"

	[ -n "$_quay_ssh_ok" ] && return 0

	aba_info "SSH to '$reg_host' failed — attempting to fix ..."

	# Is sshd running?
	if ! systemctl is-active --quiet sshd; then
		aba_info "sshd is not running — starting and enabling ..."
		if ! aba_sudo systemctl enable --now sshd; then
			aba_abort \
				"Failed to start sshd." \
				"The Quay mirror-registry installer requires SSH access to localhost." \
				"Start sshd manually ('sudo systemctl start sshd') and try again."
		fi
	fi

	# Ensure ~/.ssh exists with correct permissions (sshd StrictModes requires 700).
	if [ ! -d ~/.ssh ]; then
		mkdir -p ~/.ssh
		chmod 700 ~/.ssh
	elif [ "$(stat -c '%a' ~/.ssh)" != "700" ]; then
		aba_info "Fixing ~/.ssh permissions ($(stat -c '%a' ~/.ssh) → 700) ..."
		chmod 700 ~/.ssh
	fi

	# Ensure a test key pair exists so we can SSH to localhost.
	temp_aba_key=~/.ssh/aba_check_ssh
	temp_aba_pub_key=~/.ssh/aba_check_ssh.pub

	if [ ! -s "$temp_aba_key" ]; then
		if [ ! -w ~/.ssh ]; then
			aba_abort \
				"Cannot write to ~/.ssh to create SSH test key." \
				"The Quay mirror-registry installer requires SSH access to localhost." \
				"Fix permissions on ~/.ssh and try again."
		fi
		aba_debug "Creating test ssh key: $temp_aba_key"
		ssh-keygen -t rsa -f "$temp_aba_key" -N '' >/dev/null
		chmod 600 "$temp_aba_key" "$temp_aba_pub_key"
		cat "$temp_aba_pub_key" >> ~/.ssh/authorized_keys
		chmod 600 ~/.ssh/authorized_keys
	fi

	# Retry SSH after remediation
	rm -f "$flag_file"
	if ! ssh -F "$ssh_conf_file" -i "$temp_aba_key" "$reg_host" "mkdir -p $ABA_TMP && touch $flag_file" >/dev/null 2>&1 || [ ! -f "$flag_file" ]; then
		rm -f "$flag_file"
		aba_warn "SSH to '$reg_host' failed — trying localhost instead ..."
		if ! ssh -F "$ssh_conf_file" -i "$temp_aba_key" localhost "mkdir -p $ABA_TMP && touch $flag_file" >/dev/null 2>&1 || [ ! -f "$flag_file" ]; then
			aba_abort \
				"For local Quay installation, SSH must work to localhost. The Quay installer requires this." \
				"Tried: ssh -F $ssh_conf_file -i $temp_aba_key $reg_host" \
				"Tried: ssh -F $ssh_conf_file -i $temp_aba_key localhost" \
				"Check: sshd running? ~/.ssh permissions? firewall?"
		fi
	fi
	rm -f "$flag_file"
}

# --- reg_quay_installer_key ---------------------------------------------------
# mirror-registry's internal Ansible SSHes back to the same host with
# ~/.ssh/quay_installer. Create that key once on the registry host.
# Usage: reg_quay_installer_key [ssh_cmd]
reg_quay_installer_key() {
	_reg_host_run "${1:-}" "if [ ! -s ~/.ssh/quay_installer ]; then mkdir -p ~/.ssh && chmod 700 ~/.ssh && ssh-keygen -t ed25519 -f ~/.ssh/quay_installer -N '' >/dev/null && cat ~/.ssh/quay_installer.pub >> ~/.ssh/authorized_keys; fi"
}

# --- reg_quay_prepare_tarball -------------------------------------------------
# Make sure mirror/quay/ has the pinned 2.x Quay installer tarball. On a
# connected host make fetches it. On a disconnected host the download fails
# and the copy in mirror/quay/ is used. The caller extracts it where it runs:
# ensure_quay_registry and run_once stop after the first extract, so a newer
# tarball would be ignored.
# Sets: quay_tarball (absolute path)
reg_quay_prepare_tarball() {
	local _quay_dir
	_quay_dir=$(aba_installer_dir quay)
	quay_tarball="$_quay_dir/mirror-registry-$ARCH.tar.gz"

	# aba may have started this download in the background. Wait for it, so
	# make does not write the same file at the same time.
	run_once -q -w -i "$TASK_DL_QUAY_REG" >/dev/null 2>&1 || true
	# The pin check normally runs only for reg_vendor=quay, and the default is
	# auto. Upgrade always uses Quay, so an old 2.0.x tarball must go too.
	if ! QUAY_PIN_ANY_VENDOR=1 make --no-print-directory download-quay-tarball; then
		aba_warn "Could not download $(basename "$quay_tarball"). Using the copy in $_quay_dir, if there is one."
	fi

	if [ ! -s "$quay_tarball" ]; then
		if [ "$ARCH" = "arm64" ]; then
			aba_abort "There is no Quay mirror-registry for aarch64."
		fi
		aba_abort "$quay_tarball not found." \
			"Copy $(basename "$quay_tarball") from the connected host into $_quay_dir/, then run the command again."
	fi

	# Only the Ansible 2.x installer has the upgrade subcommand and these flags.
	# 3.x is the omr binary. Check the file, not reg_vendor in mirror.conf.
	if ! tar tzf "$quay_tarball" 2>/dev/null | grep -qE '^(\./)?execution-environment\.tar$'; then
		aba_abort "$quay_tarball is not the pinned 2.x Quay installer." \
			"Remove it, then run '$(aba_cmd upgrade)' again on the connected host."
	fi
}

# --- reg_leaf_days ------------------------------------------------------------
# Leaf cert lifetime in days: one year, and never past the CA end date.
# Returns 1 when the CA has 30 days or fewer left.
# Usage: reg_leaf_days <ca_end_epoch> <now_epoch>
reg_leaf_days() {
	local _left=$(( ($1 - $2) / 86400 ))
	local _days

	if [ "$_left" -le 30 ]; then
		return 1
	fi
	_days=$(( _left - 1 ))
	if [ "$_days" -gt 365 ]; then
		_days=365
	fi
	echo "$_days"
}

# --- reg_quay_check_ca --------------------------------------------------------
# Read the Quay CA end date on the registry host and pick the leaf lifetime.
# A new CA would break trust on every cluster that uses this registry, so a
# CA near expiry stops here instead.
# Usage: reg_quay_check_ca [ssh_cmd]
# Sets: leaf_days
reg_quay_check_ca() {
	local ssh_cmd="${1:-}"
	local _ca="$reg_root/quay-rootCA/rootCA.pem"
	local _end=""

	_end=$(_reg_host_run "$ssh_cmd" "cat '$_ca'" | openssl x509 -noout -enddate 2>/dev/null) || true
	_end="${_end#notAfter=}"
	if [ -z "$_end" ]; then
		aba_abort "Cannot read the Quay CA certificate $_ca${ssh_cmd:+ on $reg_host}."
	fi

	# leaf_days is read by the caller.
	# shellcheck disable=SC2034
	if ! leaf_days=$(reg_leaf_days "$(date -d "$_end" +%s)" "$(date +%s)"); then
		aba_abort "Quay CA expires on $_end. A new CA breaks trust on clusters that use this registry."
	fi
}

# --- reg_quay_issue_leaf ------------------------------------------------------
# Sign a new server cert with the existing Quay CA, on the registry host: the
# CA key is there, not on the bastion. The CA is not replaced, so clusters that
# trust rootCA.pem keep working. A random serial means no rootCA.srl is written.
# Writes only ssl.cert and ssl.key into <out_dir>.
# Usage: reg_quay_issue_leaf <ssh_cmd|""> <days> <out_dir>
reg_quay_issue_leaf() {
	local ssh_cmd="$1"
	local days="$2"
	local out_dir="$3"
	local _ca="$reg_root/quay-rootCA"

	aba_info "Issuing a new server certificate for $reg_host ($days days) from the Quay CA ..."

	if ! _reg_host_run "$ssh_cmd" "set -e
umask 077
mkdir -p '$out_dir'
cd '$out_dir'
openssl req -new -newkey rsa:2048 -nodes -sha256 -subj '/CN=$reg_host' -keyout ssl.key -out ssl.csr 2>/dev/null
printf '%s\n' 'subjectAltName=DNS:$reg_host' 'extendedKeyUsage=serverAuth' 'basicConstraints=CA:FALSE' > ssl.ext
openssl x509 -req -in ssl.csr -CA '$_ca/rootCA.pem' -CAkey '$_ca/rootCA.key' -set_serial 0x\$(openssl rand -hex 16) -days $days -sha256 -extfile ssl.ext > ssl.cert
rm -f ssl.csr ssl.ext"; then
		aba_abort "Failed to issue a new certificate from the Quay CA in $_ca${ssh_cmd:+ on $reg_host}."
	fi
}

# --- reg_quay_snapshot_leaf ---------------------------------------------------
# Save the certificate the registry is serving now. The upgrade replaces it.
# A failed read warns and continues. This is a record, not a restore.
# Usage: reg_quay_snapshot_leaf [ssh_cmd]
reg_quay_snapshot_leaf() {
	local ssh_cmd="${1:-}"
	local dest="$regcreds_dir/leaf.pem.prev"
	local pem=""

	pem=$(_reg_host_run "$ssh_cmd" "echo | openssl s_client -connect 127.0.0.1:${reg_port} -servername '${reg_host}' -showcerts 2>/dev/null | openssl x509 2>/dev/null") || true
	if ! printf '%s\n' "$pem" | grep -q 'BEGIN CERTIFICATE'; then
		aba_warn "Could not read the current server certificate. Continuing without a snapshot."
		return 0
	fi
	mkdir -p "$regcreds_dir"
	printf '%s\n' "$pem" > "$dest"
	chmod 600 "$dest"
	aba_info "Saved the current server certificate to $dest"
}

# --- reg_post_upgrade ---------------------------------------------------------
# Store and trust the CA the same way install does, then mark the registry as
# running. The CA and the login do not change, so the pull secret stays.
# last_action is left alone: mirror-status.sh reads it (sync, load) to tell
# whether the mirror holds images.
# Usage: reg_post_upgrade <local_ca_path>
#        reg_post_upgrade <user@host:ca_path> --ssh
reg_post_upgrade() {
	_reg_fetch_ca "$1" "${2:-}"
	trust_root_ca "$regcreds_dir/rootCA.pem"

	replace-value-conf -q -n reg_running -v true -f "$regcreds_dir/state.sh"
}

# --- reg_stop_vendor ----------------------------------------------------------
# Stop a running registry without removing data or config.
# Idempotent: if already stopped, prints info and returns 0.
# Usage: reg_stop_vendor <vendor> [ssh_cmd]
reg_stop_vendor() {
	local vendor="$1"
	local ssh_cmd="${2:-}"
	local _where="localhost"
	[ -n "$ssh_cmd" ] && _where="$reg_host"

	local port="${reg_port:-8443}"

	# Already stopped? ss misses a netavark publish, so this is a connect.
	if _reg_port_closed "$ssh_cmd" "$port"; then
		aba_info "Registry on $_where is already stopped (port $port not listening)"
		return 0
	fi

	aba_info "Stopping $vendor registry on $_where ..."

	case "$vendor" in
		docker)
			_reg_host_run "$ssh_cmd" "podman stop registry-${port} 2>/dev/null || podman stop registry 2>/dev/null" || true
			;;
		quay)
			# Quay runs as a pod; stopping individual containers leaves the
			# pod infra container listening on the port.  Stop the pod.
			_reg_host_run "$ssh_cmd" "podman pod stop quay-pod 2>/dev/null" || true
			;;
		"$_OMR_VENDOR"|omr)
			# A system unit still needs root to stop. Ask before the command
			# so a progress run does not sit on a password prompt.
			[ -z "$ssh_cmd" ] && aba_tui_sudo_ready
			_reg_host_run "$ssh_cmd" "systemctl --user stop quay.service 2>/dev/null || sudo systemctl stop quay.service 2>/dev/null" || true
			;;
		*)
			aba_abort "reg_stop_vendor: unknown vendor '$vendor'"
			;;
	esac

	# Verify stopped — pods may take a moment to release ports
	if ! try_cmd -n 30 -d 2 -m "Wait for port $port to close on $_where" -q -- \
		_reg_port_closed "$ssh_cmd" "$port"; then
		aba_abort "Failed to stop $vendor registry on $_where — port $port still listening after 60s"
	fi

	aba_info "$vendor registry stopped on $_where"
}

# --- reg_start_vendor ---------------------------------------------------------
# Start a previously stopped registry.
# A copied data directory can already be listening with the previous host's
# certificate. That leaf is reissued and the registry is restarted. A leaf
# that already names this host is left running.
# Usage: reg_start_vendor <vendor> [ssh_cmd]
reg_start_vendor() {
	local vendor="$1"
	local ssh_cmd="${2:-}"
	local _where="localhost"
	local _verb="start"
	[ -n "$ssh_cmd" ] && _where="$reg_host"

	local port="${reg_port:-8443}"

	# Wrappers for aba_wait_show: it captures args via $* then eval,
	# which collapses empty $ssh_cmd (local install).  Single-word
	# function names sidestep the problem entirely.
	_wait_quay_ready() { _reg_quay_ready "$ssh_cmd" "$port"; }
	_wait_port_open() { _reg_port_open "$ssh_cmd" "$port"; }

	# The leaf is rewritten only when it does not name this host. A same-host
	# start leaves the certificate, the CA, and regcreds alone.
	reg_ensure_server_leaf "$vendor" "$ssh_cmd"
	_reg_sync_regcreds_ca "$vendor" "$ssh_cmd"

	if _wait_port_open; then
		if [ "$reg_leaf_reissued" != 1 ]; then
			# Quay: port opens immediately (nginx) but the backend may still be
			# initializing.  Verify the health endpoint before declaring "running".
			if [ "$vendor" = "quay" ] && ! _reg_quay_ready "$ssh_cmd" "$port"; then
				if ! aba_wait_show "Waiting for Quay backend on $_where" 2 600 \
					_wait_quay_ready; then
					aba_abort "Failed to start $vendor registry on $_where — port $port listening but backend not ready after 600s"
				fi
			fi
			aba_info "Registry on $_where is already running (port $port listening)"
			return 0
		fi
		# The process is still serving the certificate we just replaced.
		_verb="restart"
	fi

	if [ "$_verb" = "restart" ]; then
		aba_info "Restarting $vendor registry on $_where to load the certificate for $reg_host ..."
	else
		aba_info "Starting $vendor registry on $_where ..."
	fi

	case "$vendor" in
		docker)
			_reg_host_run "$ssh_cmd" "podman $_verb registry-${port} 2>/dev/null || podman $_verb registry 2>/dev/null"
			;;
		quay)
			_reg_host_run "$ssh_cmd" "podman pod $_verb quay-pod"
			;;
		"$_OMR_VENDOR"|omr)
			[ -z "$ssh_cmd" ] && aba_tui_sudo_ready
			_reg_host_run "$ssh_cmd" "systemctl --user $_verb quay.service 2>/dev/null || sudo systemctl $_verb quay.service 2>/dev/null"
			;;
		*)
			aba_abort "reg_start_vendor: unknown vendor '$vendor'"
			;;
	esac

	# podman pod start can return while Quay's port is still refusing.
	# The backend wait never runs if this wait gives up. 60s covers a
	# stop/start on a busy host. Docker and OMR keep the 15s wait.
	_port_wait=15
	[ "$vendor" = "quay" ] && _port_wait=60
	if ! aba_wait_show "Waiting for port $port on $_where" 1 "$_port_wait" \
		_wait_port_open; then
		aba_abort "Failed to start $vendor registry on $_where — port $port not listening after ${_port_wait}s"
	fi

	# Quay's nginx accepts connections before quay-app is ready.
	# Wait for /v2/ to return 200 or 401. Quay can take 2-4 minutes
	# (database init, migrations).
	if [ "$vendor" = "quay" ]; then
		if ! aba_wait_show "Waiting for Quay backend on $_where" 2 600 \
			_wait_quay_ready; then
			aba_abort "Failed to start $vendor registry on $_where — port $port listening but backend not ready after 600s"
		fi
	fi

	aba_info "$vendor registry ${_verb}ed on $_where (port $port)"
}
