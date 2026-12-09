#!/bin/bash
# Write ~/.aba/ssh.conf.
# include_all.sh calls this once per process. ./install calls it too.
# install must not source include_all.sh (that sets ARCH and loads ~/.aba/config).
# Always rewrite, so a new option arrives without a reinstall.
# No stdout: include_all.sh is sourced by every script.

ensure_ssh_conf() {
	[ -n "${HOME:-}" ] || return 0
	mkdir -p "$HOME/.aba" || return 0
	# ssh -F reads this file once, at start. A truncate-then-write leaves a
	# window where the file is empty. ssh then uses its default host-key
	# check, asks the tty to accept the key, and never returns.
	local _dest="$HOME/.aba/ssh.conf" _tmp
	_tmp=$(mktemp "$HOME/.aba/.ssh.conf.XXXXXX") || return 0
	cat > "$_tmp" <<'END'
StrictHostKeyChecking no
UserKnownHostsFile=/dev/null
ConnectTimeout=15
ServerAliveInterval=30
ServerAliveCountMax=10
BatchMode=yes
LogLevel=ERROR
END
	if ! mv -f "$_tmp" "$_dest"; then
		rm -f "$_tmp"
		return 0
	fi
}
