#!/bin/bash
# Stop the currently installed registry without removing data or config.
# Reads persistent state from $regcreds_dir/state.sh to determine vendor
# and whether it was a local or remote install.

[ -z "${INFO_ABA+x}" ] && export INFO_ABA=1

[ -n "${ABA_ROOT:-}" ] || { echo "Always run aba, abatui or make commands. Otherwise set/export ABA_ROOT first" >&2; exit 1; }
source "$ABA_ROOT/scripts/include_all.sh"

aba_debug "Starting: $0 $* in $PWD"

source <(normalize-aba-conf)
source <(normalize-mirror-conf)
export regcreds_dir=$HOME/.aba/mirror/$(basename "$PWD")

source "$ABA_ROOT/scripts/reg-common.sh"

if [ ! -s "$regcreds_dir/state.sh" ]; then
	aba_abort "No registry state found in $regcreds_dir/state.sh — is a registry installed?"
fi

source "$regcreds_dir/state.sh"

if [ "$reg_vendor" = "existing" ]; then
	aba_abort \
		"This is an externally-managed registry (registered, not installed by ABA)." \
		"ABA cannot stop/start registries it does not manage."
fi

ssh_conf_file=~/.aba/ssh.conf

aba_progress "START|stop_reg"

if [ "$reg_ssh_key" ]; then
	_ssh="ssh -i $reg_ssh_key -F $ssh_conf_file $reg_ssh_user@$reg_host"
	reg_stop_vendor "$reg_vendor" "$_ssh"
else
	reg_stop_vendor "$reg_vendor"
fi

aba_progress "DONE|stop_reg"
aba_progress "START|stop_verify"

replace-value-conf -q -n reg_running -v "false" -f "$regcreds_dir/state.sh"

aba_progress "DONE|stop_verify"
