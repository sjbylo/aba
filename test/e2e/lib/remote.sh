#!/usr/bin/env bash
# =============================================================================
# E2E Test Framework v2 -- Remote / SSH helpers
# =============================================================================
# Canonical SSH wrapper used by all framework modules.
# Defines _essh (the ONLY SSH function) and host-resolution helpers.
#
# Dependencies: constants.sh (for VM_BASE_DOMAIN fallback)
# =============================================================================

# SSH options: suppress host-key noise, fail fast, non-interactive, keepalive.
# ControlMaster reuses connections — cuts deploy from ~80 SSH handshakes to ~8.
# Sockets live under one directory. A dead process's directory is removed
# once ControlPersist (120s) has passed, so /tmp does not fill with ssh-*.
_E2E_SSH_PARENT="/tmp/aba-e2e"
_E2E_SSH_CONTROL_DIR="${_E2E_SSH_PARENT}/ssh-$$"
mkdir -p "$_E2E_SSH_CONTROL_DIR" 2>/dev/null
_e2e_ssh_reap_stale() {
	local d pid now mtime
	now=$(date +%s)
	for d in "${_E2E_SSH_PARENT}"/ssh-* /tmp/.e2e-ssh-*; do
		[ -d "$d" ] || continue
		pid=${d##*-}
		case "$pid" in
			''|*[!0-9]*) continue ;;
		esac
		[ "$pid" = "$$" ] && continue
		[ -d "/proc/$pid" ] && continue
		mtime=$(stat -c %Y "$d" 2>/dev/null) || continue
		[ $(( now - mtime )) -gt 180 ] || continue
		rm -rf "$d"
	done
}
_e2e_ssh_reap_stale
_E2E_SSH_OPTS="-o LogLevel=ERROR -o ConnectTimeout=30 -o BatchMode=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ServerAliveInterval=30 -o ServerAliveCountMax=3 -o ControlMaster=auto -o ControlPath=${_E2E_SSH_CONTROL_DIR}/%r@%h:%p -o ControlPersist=120"

# Close pool-lock fds so child processes don't inherit (and hold) the flocks.
# _LOCK_FDS is set by run.sh's _acquire_pool_locks(); empty when not running
# under the dispatcher (e.g. runner.sh sources remote.sh directly).
_close_lock_fds() {
	[ ${#_LOCK_FDS[@]} -eq 0 ] && return
	for _lfd in "${_LOCK_FDS[@]}"; do
		eval "exec ${_lfd}>&-" 2>/dev/null
	done
}
# &>/dev/null: declare -p prints "not found" on stderr when unset (runner.sh path)
[[ -v _LOCK_FDS ]] || _LOCK_FDS=()

# Canonical SSH wrapper -- the ONLY SSH function in the framework.
# Usage:
#   _essh user@host "command"
#   _essh user@host "command" < /dev/null   (inside while-read loops)
_essh() {
	( _close_lock_fds; exec ssh $_E2E_SSH_OPTS "$@" )
}

# SCP with the same options as _essh.
_escp() {
	( _close_lock_fds; exec scp -q $_E2E_SSH_OPTS "$@" )
}

# Resolve conN pool number to user@fqdn.
# Usage: _con_target 2          -> steve@con2.example.com
#        _con_target 2 root     -> root@con2.example.com
_con_target() {
	local pool_num="$1"
	local user="${2:-${CON_SSH_USER:-steve}}"
	local domain="${VM_BASE_DOMAIN:-example.com}"
	echo "${user}@con${pool_num}.${domain}"
}

# Resolve disN pool number to user@fqdn.
_dis_target() {
	local pool_num="$1"
	local user="${2:-${DIS_SSH_USER:-steve}}"
	local domain="${VM_BASE_DOMAIN:-example.com}"
	echo "${user}@dis${pool_num}.${domain}"
}

# SSH to conN for a given pool (convenience wrapper).
# Usage: _ssh_con 2 "hostname"
_ssh_con() {
	local pool_num="$1"; shift
	_essh "$(_con_target "$pool_num")" "$@"
}

# SSH to disN for a given pool.
_ssh_dis() {
	local pool_num="$1"; shift
	_essh "$(_dis_target "$pool_num")" "$@"
}

# Wait for SSH to become available on a host.
# Usage: _wait_for_ssh user@host [timeout_seconds]
_wait_for_ssh() {
	local target="$1"
	local timeout="${2:-${SSH_WAIT_TIMEOUT:-300}}"
	local deadline=$(( $(date +%s) + timeout ))

	while [ "$(date +%s)" -lt "$deadline" ]; do
		if _essh "$target" "true"; then
			return 0
		fi
		sleep 5
	done
	echo "ERROR: SSH to $target not available after ${timeout}s" >&2
	return 1
}

# A published container port is a netavark DNAT rule, not a host listen
# socket. ss does not show it. Connecting is the check that the port is up.
# Lives here so setup-infra can build the same command. framework.sh installs
# an INT trap, and setup-infra does not source it.
# Usage: e2e_cmd_port_open <port>
e2e_cmd_port_open() {
	printf 'timeout 3 bash -c '\''echo >/dev/tcp/127.0.0.1/%s'\''' "$1"
}

# Usage: e2e_cmd_port_closed <port>
e2e_cmd_port_closed() {
	printf '! %s' "$(e2e_cmd_port_open "$1")"
}
