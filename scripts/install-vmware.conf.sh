#!/bin/bash 
# Install and edit the vmware (govc) conf file
# This script should really only be run on the internal bastion (with access to vCenter) 

[ -n "${ABA_ROOT:-}" ] || { echo "Always run aba, abatui or make commands. Otherwise set/export ABA_ROOT first" >&2; exit 1; }
source "$ABA_ROOT/scripts/include_all.sh"

ensure_govc

aba_debug "Starting: $0 $* in $PWD"

# Verify that vSphere objects referenced in vmware.conf actually exist.
# Called after normalize-vmware-conf has been sourced (VC=1 for vCenter, VC= for ESXi).
# Runs all checks in parallel; silent on success, reports all failures at once.
_vmw_verify_objects() {
	local _tmpdir
	_tmpdir=$(mktemp -d)

	if [ "$GOVC_DATASTORE" ]; then
		( govc datastore.info "$GOVC_DATASTORE" >/dev/null 2>&1 \
			&& echo "ok Datastore '$GOVC_DATASTORE'" > "$_tmpdir/datastore" \
			|| echo "fail Datastore '$GOVC_DATASTORE' not found" > "$_tmpdir/datastore" ) &
	fi

	if [ "${ISO_DATASTORE:-}" ]; then
		( govc datastore.info "$ISO_DATASTORE" >/dev/null 2>&1 \
			&& echo "ok ISO Datastore '$ISO_DATASTORE'" > "$_tmpdir/iso-datastore" \
			|| echo "fail ISO Datastore '$ISO_DATASTORE' not found" > "$_tmpdir/iso-datastore" ) &
	fi

	if [ "$GOVC_NETWORK" ]; then
		if [ "${VC:-}" ]; then
			# vCenter: govc find works reliably (vCenter populates the MOB).
			( [ "$(govc find / -type Network -name "$GOVC_NETWORK" 2>/dev/null)" ] \
				&& echo "ok Network '$GOVC_NETWORK'" > "$_tmpdir/network" \
				|| echo "fail Network (port group) '$GOVC_NETWORK' not found" > "$_tmpdir/network" ) &
		else
			# ESXi standalone: govc find may not list some port groups (observed
			# on freshly installed ESXi 7.0.3). host.portgroup.info queries
			# host config directly and works reliably.
			# See Troubleshooting.md "ESXi: Network not found" for details.
			( govc host.portgroup.info "$GOVC_NETWORK" >/dev/null 2>&1 \
				&& echo "ok Network '$GOVC_NETWORK'" > "$_tmpdir/network" \
				|| echo "fail Network (port group) '$GOVC_NETWORK' not found" > "$_tmpdir/network" ) &
		fi
	fi

	# Datacenter, Cluster, VC_FOLDER, and Resource Pool are vCenter-only concepts.
	# On ESXi (VC is empty), skip these checks entirely.
	if [ "${VC:-}" ]; then
		if [ "${GOVC_DATACENTER:-}" ]; then
			( govc datacenter.info "$GOVC_DATACENTER" >/dev/null 2>&1 \
				&& echo "ok Datacenter '$GOVC_DATACENTER'" > "$_tmpdir/datacenter" \
				|| echo "fail Datacenter '$GOVC_DATACENTER' not found" > "$_tmpdir/datacenter" ) &
		fi

		if [ "${GOVC_CLUSTER:-}" ]; then
			( [ "$(govc find / -type ClusterComputeResource -name "$GOVC_CLUSTER" 2>/dev/null)" ] \
				&& echo "ok Cluster '$GOVC_CLUSTER'" > "$_tmpdir/cluster" \
				|| echo "fail Cluster '$GOVC_CLUSTER' not found" > "$_tmpdir/cluster" ) &
		fi

		if [ "${VC_FOLDER:-}" ]; then
			( govc folder.info "$VC_FOLDER" >/dev/null 2>&1 \
				&& echo "ok Folder '$VC_FOLDER'" > "$_tmpdir/folder" \
				|| echo "info Folder '$VC_FOLDER' does not exist yet (will be created at install time)" > "$_tmpdir/folder" ) &
		fi

		if [ "${GOVC_RESOURCE_POOL:-}" ]; then
			( govc pool.info "$GOVC_RESOURCE_POOL" >/dev/null 2>&1 \
				&& echo "ok Resource pool '$GOVC_RESOURCE_POOL'" > "$_tmpdir/pool" \
				|| echo "fail Resource pool '$GOVC_RESOURCE_POOL' not found" > "$_tmpdir/pool" ) &
		fi
	fi

	wait

	local _err=""
	for _f in "$_tmpdir"/*; do
		[ -f "$_f" ] || continue
		local _line
		_line=$(cat "$_f")
		case "$_line" in
			ok*)   aba_debug "Verified: ${_line#ok }" ;;       # strip "ok " prefix
			info*) aba_debug "${_line#info }" ;;               # strip "info " prefix
			fail*) aba_warn "${_line#fail }"; _err=1 ;;     # strip "fail " prefix
		esac
	done
	rm -rf "$_tmpdir"

	if [ "$_err" ]; then
		aba_abort "One or more vSphere objects in vmware.conf do not exist. Fix vmware.conf and try again."
	fi

	return 0
}

# Needed for $editor and $ask
source <(normalize-aba-conf)

verify-aba-conf || aba_abort "$_ABA_CONF_ERR"

[ "$platform" != "vmw" ] && \
	aba_info "To set the platform value in aba.conf run: 'aba -p vmw' and run: 'aba vmw'." && rm -f vmware.conf && exit 0

aba_debug "Checking for $PWD/vmware.conf file .."

if [ -d ~/.govmomi/sessions ]; then
	aba_debug "Deleting existing govc sessions in ~/.govmomi/sessions"
	rm -rf ~/.govmomi/sessions/
else
	aba_debug "No existing govc sessions in ~/.govmomi/sessions"
fi

if [ -s vmware.conf ]; then
	aba_debug "vmware.conf exists, test it..."

	source <(normalize-vmware-conf)

	aba_debug "Checking govc config file: $PWD/vmware.conf"

	_govc_err=""
	if ! _govc_err=$(govc about 2>&1 >/dev/null); then
		aba_debug "govc about failed: $_govc_err"
		aba_abort "Cannot access vSphere or ESXi at $GOVC_URL.  Please edit $PWD/vmware.conf and try again!" 
	fi

	_vmw_verify_objects

	aba_debug "Govc config file $PWD/vmware.conf ok"

	[ ! -s ~/.vmware.conf ] && cp vmware.conf ~/.vmware.conf && aba_debug "Saved vmware.conf to ~/.vmware.conf"

	exit 0
else
	aba_info "vmware.conf exists but is empty ..."

	if [ -s ~/.vmware.conf ]; then
		aba_info "Copying vmware.conf from '~/.vmware.conf' to $PWD/vmware.conf"
		cp ~/.vmware.conf vmware.conf   # The working user edited file, if it exists
	else
		aba_info "Copying 'vmware.conf' from 'templates/vmware.conf'"
		cp "$ABA_ROOT/templates/vmware.conf" .  # The default template
	fi

	trap - ERR
	edit_file vmware.conf "To deploy to VMware or ESXi, edit the 'vmware.conf' file" || exit 0

	source <(normalize-vmware-conf)

	aba_info "Checking govc config file: $PWD/vmware.conf"
	aba_debug "Running: govc about"
	if ! govc about; then
		aba_abort "Cannot access vSphere or ESXi at $GOVC_URL.  Please edit $PWD/vmware.conf and try again!" 
	else
		_vmw_verify_objects

		aba_info "Saving working version of 'vmware.conf' to '~/.vmware.conf'."
		[ -s vmware.conf ] && cp vmware.conf ~/.vmware.conf
	fi
fi

exit 0

