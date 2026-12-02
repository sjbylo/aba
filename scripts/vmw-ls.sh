#!/bin/bash
# Display the VMs and their state.
# Thin shim over the VM provider seam -- see scripts/vm-provider.sh.

[ -z "${ABA_ROOT:-}" ] && ABA_ROOT=$(dirname "$(dirname "${BASH_SOURCE[0]}")")
source "$ABA_ROOT/scripts/include_all.sh"

aba_debug "Starting: $0 $* in $PWD"

if aba_hv_conf_ready vmware.conf; then
	ensure_govc
	source <(normalize-vmware-conf)  # This is needed for $VC_FOLDER
else
	aba_info "vmware.conf file not defined. Run 'aba vmw' to create it if needed"
	exit 0
fi

if [ ! "$CLUSTER_NAME" ]; then
	vm_load_names || exit 1
fi

source "$ABA_ROOT/scripts/vm-provider.sh"
vm_provider_load vmw
vm_ls
