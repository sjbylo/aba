#!/bin/bash
# Check if at least one VM exists on the KVM host.
# Thin shim over the VM provider seam -- see scripts/vm-provider.sh.

[ -n "${ABA_ROOT:-}" ] || { echo "Always run aba, abatui or make commands. Otherwise set/export ABA_ROOT first" >&2; exit 1; }
source "$ABA_ROOT/scripts/include_all.sh"
aba_debug "Starting: $0 $* in $PWD"

if aba_hv_conf_ready kvm.conf; then
	ensure_virsh
	source <(normalize-kvm-conf)
else
	aba_info "kvm.conf file not defined. Run 'aba kvm' to create it if needed"
	exit 0
fi

if [ ! "$CLUSTER_NAME" ]; then
	if [ ! -s install-config.yaml ] || [ ! -s agent-config.yaml ]; then
		exit 1
	fi
	"$ABA_ROOT/scripts/cluster-config-check.sh" || exit 1
	eval "$($ABA_ROOT/scripts/cluster-config.sh)" || exit 1
fi

source "$ABA_ROOT/scripts/vm-provider.sh"
vm_provider_load kvm
# vm_exists_any returns: 0 = found, 1 = none exist, 2 = hypervisor unreachable.
# Capture via || so the ERR trap does not treat "no VMs" as a script error.
_rc=0
vm_exists_any || _rc=$?
exit $_rc
