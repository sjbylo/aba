#!/bin/bash -e
# Refresh VMs: delete and re-create them, start them.

[ -n "${ABA_ROOT:-}" ] || { echo "Always run aba, abatui or make commands. Otherwise set/export ABA_ROOT first" >&2; exit 1; }
source "$ABA_ROOT/scripts/include_all.sh"

#[ "$1" = "1" -o "$1" = "true" ] && export DEBUG_ABA=1 && shift
aba_debug "Starting: $0 $* in $PWD"

. <(process_args "$@")

# Only prompt about deletion if VMs exist from a previous install.
# On fresh install, no VMs exist — just proceed to create.
# Exit 2 from vmw-exists = hypervisor unreachable — must abort, not skip.
# Capture via || so set -e / ERR trap do not treat "no VMs" (exit 1) as fatal.
_exists_rc=0
"$ABA_ROOT/scripts/vmw-exists.sh" || _exists_rc=$?
if [ $_exists_rc -eq 2 ]; then
	aba_abort "Cannot reach vCenter — refusing to refresh (existing VMs may still be running)"
elif [ $_exists_rc -eq 0 ]; then
	"$ABA_ROOT/scripts/vmw-delete.sh" || true
fi

# New VMs have not been through the agent probe yet.
rm -f .install-complete .vms-ready .agent-wait-done

"$ABA_ROOT/scripts/vmw-create.sh" --start --nomaccheck  # Do not re-check the mac addresses since we are re-creating the exact same VMs

# These VMs are a new install. aba install records that before it reaches
# this script. refresh does not, and day2 will not record completion without it.
touch .install-started

aba_progress "DONE|ci_vms" || true
# vmw-create.sh --start already powered the VMs on. Close Boot nodes here so
# it does not sit at No-op until monitor starts. Bare metal uses bm-ask-boot.sh.
aba_progress "START|ci_boot" || true
aba_progress "DONE|ci_boot" || true

