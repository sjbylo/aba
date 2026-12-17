#!/bin/bash -e
# Create the VMs for the cluster on the KVM host

START_VM=
NO_MAC_CHECK=
if [ "$1" = "--start" ]; then
	START_VM=1; shift
fi
if [ "$1" = "--nomaccheck" ]; then
	NO_MAC_CHECK=1; shift
fi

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

if [ -z "${CLUSTER_NAME:-}" ]; then
	"$ABA_ROOT/scripts/cluster-config-check.sh" || exit 1
	eval "$($ABA_ROOT/scripts/cluster-config.sh)" || exit 1
fi

CP_MAC_ADDRS_ARRAY=($CP_MAC_ADDRS)
WKR_MAC_ADDRS_ARRAY=($WKR_MAC_ADDRS)

aba_info "Provisioning VMs on KVM host ..."

if [ -z "${NO_MAC_CHECK:-}" ]; then
	"$ABA_ROOT/scripts/check-macs.sh" || exit 1
fi

source <(normalize-aba-conf)
source <(normalize-cluster-conf)

verify-cluster-conf || exit 1
verify-aba-conf || aba_abort "$_ABA_CONF_ERR"

master_nested_hv=
if [ "$WORKER_REPLICAS" -eq 0 ]; then
	master_nested_hv=1
	aba_info "Setting CPU host-passthrough on master nodes ..."
fi

aba_info "Setting CPU host-passthrough on worker nodes ..."
worker_nested_hv=1

num_ports_per_node=$PORTS_PER_NODE

iso_path="${KVM_STORAGE_POOL}/agent-${CLUSTER_NAME}.iso"

create_node() {
	local role=$1
	local names=$2
	local mac_array_name=$3
	local cpu_count=$4
	local mem_gb=$5
	local nested_hv=$6

	local -n mac_array=$mac_array_name
	local i=0

	for name in ${names}; do
		local vm_name=$(vm_name "$CLUSTER_NAME" "$name")
		local idx=$(( i * num_ports_per_node ))
		local mac=${mac_array[$idx]}

		local disk_path="${KVM_STORAGE_POOL}/${vm_name}.qcow2"
		local mem_mb=$(( mem_gb * 1024 ))

		aba_info "Create VM: $vm_name: [${cpu_count}C/${mem_gb}G] [${kvm_net_kind} ${KVM_NETWORK}] [$mac] [${iso_path}]"

		local cpu_model="host-passthrough"
		local extra_cpu_args=""
		if [ "$nested_hv" ]; then
			extra_cpu_args="--cpu ${cpu_model}"
		fi

		local extra_disk_args=""
		if [ -n "${data_disk:-}" ]; then
			extra_disk_args="--disk path=${KVM_STORAGE_POOL}/${vm_name}_data.qcow2,size=${data_disk},format=qcow2,bus=virtio"
			aba_info "Adding a 2nd data disk of size ${data_disk}GB"
		fi

		local _net_extra="${KVM_NETWORK_OPTS:+,$KVM_NETWORK_OPTS}"
		local net_args="--network ${kvm_net_kind}=${KVM_NETWORK},model=virtio,mac=${mac}${_net_extra}"
		local max_ports=$(( num_ports_per_node - 1 ))
		for cnt in $(seq 1 $max_ports); do
			local sub_idx=$(( idx + cnt ))
			local sub_mac=${mac_array[$sub_idx]}
			net_args="$net_args --network ${kvm_net_kind}=${KVM_NETWORK},model=virtio,mac=${sub_mac}${_net_extra}"
			aba_info "Adding network interface [$((cnt + 1))/${num_ports_per_node}] with mac address: $sub_mac"
		done

		# Build arch-aware --boot and --graphics from kvm.conf (with sensible fallbacks)
		local boot_args="${KVM_BOOT_ARGS:-uefi,hd,cdrom}"
		local graphics_args="${KVM_GRAPHICS_ARGS:-vnc,listen=0.0.0.0 --video virtio}"

		# --disk device=cdrom (not --cdrom) so --events on_reboot=restart is honoured.
		# --cdrom silently forces on_reboot=destroy on QEMU 9.1+/libvirt 10.10+.
		virt-install \
			--connect "$LIBVIRT_URI" \
			--name "$vm_name" \
			--ram "$mem_mb" \
			--vcpus "$cpu_count" \
			--disk "path=${disk_path},size=120,format=qcow2,bus=virtio" \
			$extra_disk_args \
			--disk "$iso_path",device=cdrom \
			$net_args \
			--os-variant rhel9-unknown \
			--boot $boot_args \
			--events on_reboot=restart \
			--check disk_size=off \
			--graphics $graphics_args \
			$extra_cpu_args \
			--noautoconsole

		local annotation
		annotation=$(_vm_annotation "$role")
		aba_debug "Running: virsh -c $LIBVIRT_URI desc $vm_name --config --title"
		virsh -c "$LIBVIRT_URI" desc "$vm_name" --config --title --new-desc "ABA: ${CLUSTER_NAME}.${base_domain}"
		aba_debug "Running: virsh -c $LIBVIRT_URI desc $vm_name --config --new-desc"
		virsh -c "$LIBVIRT_URI" desc "$vm_name" --config --new-desc "$annotation"

		if [ -n "${START_VM:-}" ]; then
			exec_cmd="virsh -c $LIBVIRT_URI autostart $vm_name"
			aba_debug "Running: $exec_cmd"
			$exec_cmd
		else
			aba_debug "Running: virsh -c $LIBVIRT_URI destroy $vm_name (post-create power-off)"
			virsh -c "$LIBVIRT_URI" destroy "$vm_name" 2>/dev/null || true
		fi

		i=$(( i + 1 ))
	done
}

kvm_net_kind=$(kvm_network_kind) || {
	if [ "$?" -eq 2 ]; then
		aba_abort "KVM_NETWORK_TYPE='$KVM_NETWORK_TYPE' in kvm.conf must be bridge or network."
	fi
	aba_abort "'${KVM_NETWORK:-}' is not a bridge or a libvirt network on ${KVM_HOST:-the KVM host}." \
		"Set KVM_NETWORK_TYPE in kvm.conf or fix KVM_NETWORK."
}

create_node "control" "$CP_NAMES" CP_MAC_ADDRS_ARRAY "$master_cpu_count" "$master_mem" "$master_nested_hv"

create_node "worker" "$WORKER_NAMES" WKR_MAC_ADDRS_ARRAY "$worker_cpu_count" "$worker_mem" "$worker_nested_hv"

if [ -n "${START_VM:-}" ]; then
	cp_arr=($CP_NAMES);		cp_cnt=${#cp_arr[*]}
	wkr_arr=($WORKER_NAMES);	wkr_cnt=${#wkr_arr[*]}

	# Verify all VMs are running and log host resource state for debugging boot hangs
	_all_names=()
	_total_vcpus=0
	_total_mem_gb=0
	for name in $CP_NAMES $WORKER_NAMES; do
		_all_names+=("$(vm_name "$CLUSTER_NAME" "$name")")
	done

	_failed=0
	for _vm in "${_all_names[@]}"; do
		_state=$(virsh -c "$LIBVIRT_URI" domstate "$_vm" 2>/dev/null) || _state="unknown"
		if [ "$_state" != "running" ]; then
			aba_warn "VM $_vm is '$_state' — expected 'running'"
			_failed=$(( _failed + 1 ))
		fi
		_info=$(virsh -c "$LIBVIRT_URI" dominfo "$_vm" 2>/dev/null) || continue
		_vcpu=$(echo "$_info" | awk '/^CPU\(s\):/ {print $2}')
		_mem_kb=$(echo "$_info" | awk '/^Max memory:/ {print $3}')
		_total_vcpus=$(( _total_vcpus + ${_vcpu:-0} ))
		_total_mem_gb=$(( _total_mem_gb + ${_mem_kb:-0} / 1048576 ))
	done

	_host_info=$(virsh -c "$LIBVIRT_URI" nodeinfo 2>/dev/null) || true
	_host_cpus=$(echo "$_host_info" | awk '/^CPU\(s\):/ {print $2}')
	_host_mem_kb=$(echo "$_host_info" | awk '/^Memory size:/ {print $3}')
	_host_mem_gb=$(( ${_host_mem_kb:-0} / 1048576 ))

	aba_debug "KVM host: ${_host_cpus:-?} CPUs, ${_host_mem_gb}GB RAM"
	aba_debug "VMs total: ${#_all_names[@]} VMs, ${_total_vcpus} vCPUs, ${_total_mem_gb}GB RAM"

	if [ "${_host_cpus:-0}" -gt 0 ]; then
		_cpu_ratio=$(( _total_vcpus * 100 / _host_cpus ))
		if [ "$_cpu_ratio" -gt 300 ]; then
			aba_warn "CPU overcommit: ${_total_vcpus} vCPUs on ${_host_cpus} host cores (${_cpu_ratio}%)" \
				"High CPU overcommit can cause VMs to hang during UEFI boot."
		fi
	fi
	if [ "${_host_mem_gb}" -gt 0 ]; then
		_mem_free_gb=$(( _host_mem_gb - _total_mem_gb ))
		if [ "$_mem_free_gb" -lt 4 ]; then
			aba_warn "Memory pressure: ${_total_mem_gb}GB allocated on ${_host_mem_gb}GB host (${_mem_free_gb}GB free)" \
				"Low free memory can cause VMs to hang during UEFI boot."
		fi
	fi

	if [ "$_failed" -gt 0 ]; then
		aba_abort "$_failed VM(s) failed to start. Check 'virsh -c $LIBVIRT_URI list --all' on the KVM host."
	fi

	calculate_and_show_completion $cp_cnt $wkr_cnt
else
	aba_success "To start the VMs and monitor the installation, run: aba start mon"
fi

exit 0
