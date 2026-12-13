#!/bin/bash -e
# Refresh VMs: delete and re-create them on the KVM host

[ -n "${ABA_ROOT:-}" ] || { echo "Always run aba, abatui or make commands. Otherwise set/export ABA_ROOT first" >&2; exit 1; }
source "$ABA_ROOT/scripts/include_all.sh"

aba_debug "Starting: $0 $* in $PWD"

. <(process_args "$@")

# Only prompt about deletion if VMs exist from a previous install.
# On fresh install, no VMs exist — just proceed to create.
# Exit 2 from kvm-exists = hypervisor unreachable — must abort, not skip.
# Capture via || so set -e / ERR trap do not treat "no VMs" (exit 1) as fatal.
_exists_rc=0
"$ABA_ROOT/scripts/kvm-exists.sh" || _exists_rc=$?
if [ $_exists_rc -eq 2 ]; then
	aba_abort "Cannot reach KVM host — refusing to refresh (existing VMs may still be running)"
elif [ $_exists_rc -eq 0 ]; then
	"$ABA_ROOT/scripts/kvm-delete.sh" || true
fi

# New VMs have not been through the agent probe yet.
rm -f .install-complete .vms-ready .agent-wait-done

"$ABA_ROOT/scripts/kvm-create.sh" --start --nomaccheck

# These VMs are a new install. aba install records that before it reaches
# this script. refresh does not, and day2 will not record completion without it.
touch .install-started

aba_progress "DONE|ci_vms" || true
# kvm-create.sh --start already powered the VMs on. Same Boot nodes close as vmw.
aba_progress "START|ci_boot" || true
aba_progress "DONE|ci_boot" || true
