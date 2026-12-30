#!/bin/bash
# VM provider adapter: VMware vSphere / ESXi (via govc).
#
# Sourced by the VM driver (scripts/vm-provider.sh) and by the vmw-*.sh shims.
# Defines the vmp_* primitive contract -- the genuinely platform-specific calls.
# All shared lifecycle logic (config resolution, host iteration, confirmation,
# waiting) lives in the driver, NOT here.
#
# Primitive contract (every adapter must define these):
#   vmp_exists <vm>        exit 0 if the VM exists
#   vmp_is_on <vm>         exit 0 if the VM is powered on / running
#   vmp_info  <vm>         print "<numCPU> <memoryGB> <state>" or exit non-zero
#   vmp_power_on  <vm>     start the VM (idempotent)
#   vmp_power_off <vm>     graceful shutdown request
#   vmp_kill      <vm>     immediate power off
#
# All primitives take a fully-resolved VM name (see vm_name in include_all.sh)
# and rely on govc environment from vmware.conf.

# Retry a govc command on transient vCenter errors (task conflicts, locks, etc.).
# Waits with linear backoff (3s, 6s, 9s) for up to ~18s total.
_govc_retry() {
	try_cmd -q -n 3 -d 3 -D 3 -m "govc $1" -- govc "$@"
}

# Query a VM's runtime+hardware as JSON via govc with retry.
# Returns 0 with JSON on stdout when the VM is found (even if powered off).
# Returns 0 with empty stdout when the VM genuinely does not exist.
# Returns non-zero (abort) when vCenter is unreachable or govc fails — callers
# must NOT treat this as "VM absent".
# stdout MUST stay pure JSON: never 2>&1 — try_cmd and govc warnings on
# stderr would make jq fail (Invalid numeric literal).
_vmw_vm_json() {
	local out err_file rc=0
	err_file=$(mktemp)
	out=$(_govc_retry vm.info -json "$1" 2>"$err_file") || rc=$?
	if [ $rc -ne 0 ]; then
		aba_warn "govc vm.info failed for '$1' (rc=$rc) — vCenter may be unreachable"
		aba_debug "govc stderr: $(cat "$err_file")"
		rm -f "$err_file"
		return 1
	fi
	rm -f "$err_file"
	echo "$out"
}

vmp_exists() {
	local vm=$1 json ps
	aba_debug "Running: govc vm.info -json $vm"
	json=$(_vmw_vm_json "$vm") || return 2   # 2 = hypervisor unreachable
	[ -n "$json" ] || return 1
	ps=$(echo "$json" | jq -r '.virtualMachines[0].runtime.powerState') || return 1
	[ "$ps" != "null" ] && [ -n "$ps" ]      # 0 = exists, 1 = not found
}

vmp_is_on() {
	local vm=$1 json ps
	aba_debug "Running: govc vm.info -json $vm"
	json=$(_vmw_vm_json "$vm") || return 1
	[ -n "$json" ] || return 1
	ps=$(echo "$json" | jq -r '.virtualMachines[0].runtime.powerState') || return 1
	[ "$ps" = "poweredOn" ]
}

# Print "<numCPU> <memoryGB> <state>" for an existing VM; non-zero if absent.
vmp_info() {
	local vm=$1 json ps num_cpu memory_mb memory_gb
	aba_debug "Running: govc vm.info -json $vm"
	json=$(_vmw_vm_json "$vm") || return $?
	[ "$json" ] || return 1
	ps=$(echo "$json" | jq -r '.virtualMachines[0].runtime.powerState') || return 1
	[ "$ps" = "null" ] && return 1
	num_cpu=$(echo "$json" | jq -r '.virtualMachines[0].config.hardware.numCPU')
	memory_mb=$(echo "$json" | jq -r '.virtualMachines[0].config.hardware.memoryMB')
	[ "$memory_mb" ] && [ "$memory_mb" != "null" ] && memory_gb=$(( memory_mb / 1024 )) || memory_gb="?"
	echo "$num_cpu ${memory_gb}GB $ps"
}

vmp_power_on() {
	local vm=$1
	# Skip when already on -- avoids govc "current state (Powered on)" error.
	vmp_is_on "$vm" && return 0
	aba_debug "Running: govc vm.power -on $vm"
	_govc_retry vm.power -on "$vm"
}

# Guest shutdown. Already-off is success and is not sent to govc again.
# "VMware Tools is not running" and "current state (Powered off)" are permanent:
# retrying them only repeats the same error.
vmp_power_off() {
	local vm=$1 err rc=0
	if ! vmp_is_on "$vm"; then
		return 0
	fi
	aba_debug "Running: govc vm.power -s $vm"
	err=$(govc vm.power -s "$vm" 2>&1) || rc=$?
	if [ "$rc" -eq 0 ]; then
		# govc's own line was captured above. Say what happened, once.
		aba_info "$vm: guest shutdown requested"
		return 0
	fi
	if printf '%s\n' "$err" | grep -q "VMware Tools is not running"; then
		aba_warn "$vm: VMware Tools is not running. Run 'aba kill' to power it off."
		return 1
	fi
	if printf '%s\n' "$err" | grep -q "current state (Powered off)"; then
		return 0
	fi
	printf '%s\n' "$err" >&2
	if _govc_retry vm.power -s "$vm"; then
		aba_info "$vm: guest shutdown requested"
		return 0
	fi
	return 1
}

vmp_kill() {
	local vm=$1 err rc=0
	if ! vmp_is_on "$vm"; then
		return 0
	fi
	aba_debug "Running: govc vm.power -off $vm"
	err=$(govc vm.power -off "$vm" 2>&1) || rc=$?
	if [ "$rc" -eq 0 ]; then
		aba_info "$vm: powered off"
		return 0
	fi
	if printf '%s\n' "$err" | grep -q "current state (Powered off)"; then
		return 0
	fi
	printf '%s\n' "$err" >&2
	if _govc_retry vm.power -off "$vm"; then
		aba_info "$vm: powered off"
		return 0
	fi
	return 1
}

# ---------------------------------------------------------------------------
# Higher-level reusable primitives (create / upload / attach / destroy)
# ---------------------------------------------------------------------------

# Upload a local ISO to a vSphere datastore.
#   vmp_upload_iso <local_iso> <datastore> <remote_path>
vmp_upload_iso() {
	local local_iso=$1 datastore=$2 remote_path=$3
	local ret=0

	[ -f "$local_iso" ] || { echo "vmp_upload_iso: local ISO not found: $local_iso" >&2; return 1; }

	aba_debug "Running: govc datastore.upload -ds $datastore $local_iso $remote_path"
	if [ "${PLAIN_OUTPUT:-}" ]; then
		cat "$local_iso" | govc datastore.upload -ds "$datastore" - "$remote_path" || ret=$?
	else
		govc datastore.upload -ds "$datastore" "$local_iso" "$remote_path" || ret=$?
	fi

	if [ $ret -ne 0 ]; then
		echo "vmp_upload_iso: upload failed (rc=$ret)" >&2
		return $ret
	fi

	local remote_size
	remote_size=$(govc datastore.ls -ds "$datastore" -l "$remote_path" 2>/dev/null | awk '{print $1}')
	if [ "$remote_size" = "0B" ] || [ -z "$remote_size" ]; then
		echo "vmp_upload_iso: post-upload verification failed -- ISO on datastore is 0 bytes or missing" >&2
		return 1
	fi
}

# Create a VM with UEFI firmware, vmxnet3 NIC, hot-add, and disks.
# Secure boot follows dist_vm_secure_boot.
#   vmp_create_vm <vm_name> <cpu> <mem_gb> <mac> <datastore> <network> <folder> <nested_hv> [data_disk_gb]
vmp_create_vm() {
	local vm_name=$1 cpu=$2 mem_gb=$3 mac=$4 datastore=$5 network=$6 folder=$7 nested_hv=$8
	local data_disk_gb=${9:-}
	local _ex=0 _obj _vmpath _inv

	aba_debug "vmp_create_vm: $vm_name ${cpu}C/${mem_gb}G mac=$mac ds=$datastore net=$network folder=$folder nested=$nested_hv data_disk=${data_disk_gb:-none}"

	# A vmx left on the datastore after the VM drops out of inventory makes
	# vm.create fail. The install used to continue and wait on that old node.
	vmp_exists "$vm_name" || _ex=$?
	if [ "$_ex" -eq 2 ]; then
		aba_abort "Cannot reach the hypervisor — not creating $vm_name"
	fi
	if [ "$_ex" -eq 1 ]; then
		aba_info "Removing leftover datastore files for $vm_name"
		govc datastore.rm -ds="$datastore" "$vm_name" || true
		# A missing vmx still registered by its datastore path makes the next
		# create land in ${vm_name}_1. The disk is then created as
		# ${vm_name}/${vm_name}.vmdk and ESXi reports that file was not found.
		govc find -type m 2>/dev/null | while read -r _obj; do
			case "$_obj" in
			*/"${vm_name}/${vm_name}.vmx")
				aba_info "Unregistering stale inventory object for $vm_name"
				govc vm.unregister "$_obj" || true
				;;
			esac
		done || true
	fi

	govc vm.create \
		-version vmx-15 \
		-g rhel8_64Guest \
		-firmware=efi \
		-c="$cpu" \
		-m=$(( mem_gb * 1024 )) \
		-net="$network" \
		-net.adapter vmxnet3 \
		-net.address="$mac" \
		-disk-datastore="$datastore" \
		-folder="$folder" \
		-on=false \
		"$vm_name"

	# The VM name is not an inventory path. object.collect on the name comes
	# back empty on ESXi, and an empty result is not a wrong datastore folder.
	_inv="${folder%/}/$vm_name"
	_vmpath=$(govc object.collect -s "$_inv" config.files.vmPathName 2>/dev/null || true)
	case "$_vmpath" in
	*" ${vm_name}/${vm_name}.vmx") ;;
	"")
		aba_abort "Created $vm_name but could not read its datastore path"
		;;
	*)
		govc vm.destroy "$vm_name" || true
		aba_abort "Created $vm_name at $_vmpath; expected ${vm_name}/${vm_name}.vmx"
		;;
	esac

	# OpenShift enables this. OKD leaves it off.
	if dist_vm_secure_boot; then
		govc device.boot -secure -vm "$vm_name"
	fi

	govc vm.change -vm "$vm_name" \
		-e disk.enableUUID=TRUE \
		-cpu-hot-add-enabled=true \
		-memory-hot-add-enabled=true \
		-nested-hv-enabled="$nested_hv"

	aba_debug "vmp_create_vm: attaching 120GB OS disk on [$datastore]"
	govc vm.disk.create \
		-vm "$vm_name" \
		-name "$vm_name/$vm_name" \
		-size 120GB \
		-thick=false \
		-ds="$datastore"

	if [ -n "$data_disk_gb" ]; then
		aba_debug "vmp_create_vm: attaching ${data_disk_gb}GB data disk on [$datastore]"
		govc vm.disk.create \
			-vm "$vm_name" \
			-name "$vm_name/${vm_name}_data" \
			-size "${data_disk_gb}GB" \
			-thick=false \
			-ds="$datastore"
	fi
}

# Attach an ISO to a VM via explicit cdrom.add + cdrom.insert (3 retries).
#   vmp_attach_iso <vm_name> <iso_datastore> <iso_path>
vmp_attach_iso() {
	local vm_name=$1 iso_datastore=$2 iso_path=$3
	local _cdrom_out _cdrom_dev _rc

	_cdrom_out=$(govc device.cdrom.add -vm "$vm_name" 2>&1)
	_rc=$?
	_cdrom_dev=$(echo "$_cdrom_out" | grep -o 'cdrom-[0-9]*')
	aba_debug "vmp_attach_iso: cdrom.add vm=$vm_name rc=$_rc dev=$_cdrom_dev out=$_cdrom_out"

	if [ $_rc -ne 0 ] || [ -z "$_cdrom_dev" ]; then
		echo "vmp_attach_iso: failed to add CD-ROM on $vm_name: $_cdrom_out" >&2
		return 1
	fi

	if ! try_cmd -n 3 -d 3 -m "Insert ISO on $vm_name" -- \
		govc device.cdrom.insert -vm "$vm_name" -device "$_cdrom_dev" \
			-ds "$iso_datastore" "$iso_path"; then
		return 1
	fi

	local _verify_out
	_verify_out=$(govc device.info -json -vm "$vm_name" "$_cdrom_dev" 2>&1) || true
	if ! echo "$_verify_out" | grep -q '"startConnected": true'; then
		echo "vmp_attach_iso: WARNING -- startConnected is NOT true on $vm_name $_cdrom_dev after insert" >&2
	fi
}

# After power-on, verify the CD-ROM is actually connected.  NFS-backed ISO
# datastores can fail to attach at boot time (transient NFS timeout), leaving
# the device in recoverableError state.  If disconnected, force-connect and
# reset the VM so it boots from the ISO.
#   vmp_ensure_cdrom_connected <vm_name>
vmp_ensure_cdrom_connected() {
	local vm_name=$1
	local _dev _connected

	# Find the cdrom device name
	_dev=$(govc device.ls -vm "$vm_name" 2>/dev/null | awk '/cdrom/ {print $1}')
	[ -z "$_dev" ] && return 0

	# Brief pause — let vSphere settle after power-on
	sleep 3

	_connected=$(govc device.info -json -vm "$vm_name" "$_dev" 2>/dev/null \
		| grep -o '"connected": *[a-z]*' | head -1 | awk '{print $2}')

	if [ "$_connected" = "true" ]; then
		aba_debug "vmp_ensure_cdrom_connected: $vm_name $_dev already connected"
		return 0
	fi

	aba_warn "CD-ROM disconnected on $vm_name (NFS datastore race) — reconnecting and resetting VM"
	govc device.connect -vm "$vm_name" "$_dev" || true
	sleep 1
	govc vm.power -reset "$vm_name" || true
	aba_debug "vmp_ensure_cdrom_connected: $vm_name reset after reconnecting $_dev"
}

# Destroy a VM and verify it no longer exists.
#   vmp_destroy <vm_name>
vmp_destroy() {
	local vm=$1 json ps
	aba_debug "Running: govc vm.destroy $vm"
	_govc_retry vm.destroy "$vm" || true

	json=$(_vmw_vm_json "$vm") || {
		aba_warn "Cannot verify VM '$vm' was destroyed (vCenter unreachable)"
		return 1
	}
	ps=$(echo "$json" | jq -r '.virtualMachines[0].runtime.powerState') || return 1
	if [ "$ps" != "null" ] && [ -n "$ps" ]; then
		echo "vmp_destroy: VM $vm still exists after destroy (state=$ps)" >&2
		return 1
	fi
}
