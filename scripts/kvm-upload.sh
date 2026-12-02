#!/bin/bash
# Upload ISO image to the KVM host

[ -n "${ABA_ROOT:-}" ] || { echo "Always run aba, abatui or make commands. Otherwise set/export ABA_ROOT first" >&2; exit 1; }
source "$ABA_ROOT/scripts/include_all.sh"

ARCH=$(uname -m)
[ "$ARCH" = "amd64" ] && ARCH=x86_64

aba_debug "Starting: $0 $* in $PWD"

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

iso_src="$ASSETS_DIR/agent.${ARCH}.iso"
iso_dest="${KVM_STORAGE_POOL}/agent-${CLUSTER_NAME}.iso"

aba_info "Uploading image ${iso_src} to ${KVM_HOST}:${iso_dest}"

# Remove existing ISO if present: libvirt changes ownership to qemu:qemu 0600
# when attached to a VM, preventing non-root users from overwriting via SCP.
ssh -F ~/.aba/ssh.conf "${KVM_HOST}" "$SUDO rm -f '${iso_dest}'" 2>/dev/null || true

if ! scp -F ~/.aba/ssh.conf "$iso_src" "${KVM_HOST}:${iso_dest}"; then
	aba_abort "ISO file failed to upload to KVM host!"
	exit 1
fi

exit 0
