#!/bin/bash
# Stop the VMs gracefully on the KVM host.
# Thin shim over the VM provider seam -- see scripts/vm-provider.sh.

[ -n "${ABA_ROOT:-}" ] || { echo "Always run aba, abatui or make commands. Otherwise set/export ABA_ROOT first" >&2; exit 1; }
source "$ABA_ROOT/scripts/include_all.sh"

aba_debug "Starting: $0 $* in $PWD"

. <(process_args "$@")
. <(echo $* | tr " " "\n")

if aba_hv_conf_ready kvm.conf; then
	ensure_virsh
	source <(normalize-kvm-conf)
else
	aba_info "kvm.conf file not defined. Run 'aba kvm' to create it if needed"
	exit 0
fi

if [ ! "$CLUSTER_NAME" ]; then
	"$ABA_ROOT/scripts/cluster-config-check.sh" || exit 1
	eval "$($ABA_ROOT/scripts/cluster-config.sh)" || exit 1
fi

source <(normalize-aba-conf)
verify-aba-conf || aba_abort "$_ABA_CONF_ERR"

source "$ABA_ROOT/scripts/vm-provider.sh"
vm_provider_load kvm

scope=all
[ "$workers" ] && scope=workers
[ "$masters" ] && scope=masters
# 2: the user declined the prompt. That is not a power failure.
_rc=0
vm_stop "$scope" || _rc=$?
[ "$_rc" -eq 2 ] && exit 0
exit "$_rc"
