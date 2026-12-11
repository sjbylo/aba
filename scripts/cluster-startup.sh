#!/bin/bash
# Start up the cluster.  Need to uncordon to allow pods to run again.

[ -n "${ABA_ROOT:-}" ] || { echo "Always run aba, abatui or make commands. Otherwise set/export ABA_ROOT first" >&2; exit 1; }
source "$ABA_ROOT/scripts/include_all.sh"

aba_debug "Starting: $0 $* in $PWD"

source <(normalize-cluster-conf)
source <(normalize-aba-conf)
# state.sh is how this cluster was installed. aba.conf platform is the next
# install and can change, so it must not decide bare metal vs VM here.
# A leftover vmware.conf symlink must not either.
if _installed_platform=$(cluster_installed_platform); then
	platform=$_installed_platform
else
	platform=${platform:-bm}
fi

"$ABA_ROOT/scripts/progress-plan.sh" cluster-startup
aba_progress "START|su_power"

# Private copy of the install kubeconfig. The admin certificate is the context.
if ! use_cluster_auth; then
	aba_progress "FAIL|su_power"
	aba_progress "ERROR|Cluster not installed"
	aba_progress "DETAIL|Cannot find kubeconfig"
	aba_progress "NEXT|Run '$(aba_cmd install)' to install this cluster"
	aba_abort "Cluster not installed! Cannot find kubeconfig. Run '$(aba_cmd install)' to install this cluster."
fi

#aba_info "Ensuring CLI binaries are installed"
"$ABA_ROOT/scripts/cli-install-all.sh" --wait oc

server_url=$(grep " server: " "$KUBECONFIG" | awk '{print $NF}' | head -1)
cluster_name=$(echo $server_url| grep -o -E '(([a-zA-Z](-?[a-zA-Z0-9])*)\.)+[a-zA-Z]{2,}:[0-9]{2,}' | sed "s/^api\.//g")
server_url=${server_url}/

_cluster_startup_api_up() {
	curl --connect-timeout 10 --retry 2 -skIL "$server_url" >/dev/null
}

# Retry VM start during the API wait for transient hypervisor failures
# (e.g. VMs were mid-shutdown when power-on was first attempted).
_has_vms=
_cluster_startup_wait_api() {
	_cluster_startup_api_up && return 0
	if [ "$_has_vms" ]; then
		aba -y start >/dev/null 2>&1 || true
	fi
	return 1
}

# Bare metal: the operator powers the servers. ask() is the gate (same
# pattern as the install boot ask) so the TUI progress dialog can show it.
_bm_startup_ask() {
	local _cn="${cluster_name%%:*}"
	if [ -n "${ABA_PROGRESS_FIFO:-}" ]; then
		printf '%s\n' "Power on the bare-metal servers for cluster '$_cn'.

The API is not reachable at $server_url

Yes: the servers are on (or you are turning them on now). ABA waits for the API, then brings the nodes back.
No: stop this run. Turn the servers on, then run aba startup again."
		return 0
	fi
	printf '%s\n' "Power on the bare-metal servers for cluster '$_cn'.

The API is not reachable at $server_url

Yes: the servers are on (or you are turning them on now). ABA waits for the API, then brings the nodes back.
No: stop this run. Turn the servers on, then re-run:
    $(aba_cmd startup)"
}

_bm_startup_stop() {
	aba_progress "FAIL|su_power"
	aba_progress "ERROR|Bare-metal servers were not powered on"
	aba_progress "NEXT|Power on the servers and re-run aba startup"
	if [ -n "${ABA_PROGRESS_FIFO:-}" ]; then
		aba_info "Stopped. Power on the bare-metal servers, then run aba startup again."
	else
		aba_info "Power on the servers, then re-run: $(aba_cmd startup)"
	fi
	exit 1
}

# Power-on is only the ask or the BMC power command. The API wait is the
# next progress step. Waiting here left "Wait for Cluster API" at N/A and
# the bar at 0% for the whole 20 minutes.
_bm_api_down=
if [ "$platform" = "bm" ]; then
	if ! _cluster_startup_api_up; then
		_bm_api_down=1
		if bmc_has_hosts; then
			# ask -y: Enter and ask=false power the nodes on.
			# aba -y sets ASK_OVERRIDE, so ask() answers yes and powers them on too.
			ask -y "Power on bare-metal nodes via BMC" || _bm_startup_stop
			"$ABA_ROOT/scripts/bm-power.sh" On || _bm_startup_stop
		# No BMC hosts: still prompt when ask=false. aba -y answers yes and waits.
		elif ! ask -y --always "$(_bm_startup_ask)"; then
			_bm_startup_stop
		fi
	fi
elif [ "$platform" = "vmw" ] || [ "$platform" = "kvm" ]; then
	_has_vms=1
	aba_info Starting cluster $cluster_name ...
	if ! aba start; then
		aba_info "Aborted. Power on VMs with 'aba start' and re-run 'aba startup'."
		aba_progress "DONE|su_power"
		exit 0
	fi
else
	aba_progress "FAIL|su_power"
	aba_abort "Unknown platform '$platform' in aba.conf"
fi

aba_progress "DONE|su_power"
aba_progress "START|su_api"

# Bare metal already probed the API. That probe failed, so wait here, on
# su_api, instead of probing once more and skipping the step label.
if [ "$_bm_api_down" ]; then
	aba_info "Waiting for cluster API endpoint to become alive at $server_url ..."
	_wait_rc=0
	aba_wait_show "Waiting for cluster API (Ctrl-C to abort)" 5 1200 _cluster_startup_api_up || _wait_rc=$?
	if [ "$_wait_rc" -eq 130 ] || [ "$_wait_rc" -eq 143 ]; then
		aba_info "Aborted. Power on the servers and re-run 'aba startup' to uncordon nodes."
		exit 0
	elif [ "$_wait_rc" -ne 0 ]; then
		aba_progress "FAIL|su_api"
		aba_progress "ERROR|Cluster API not available at $server_url after 20 min"
		aba_progress "NEXT|Power on all servers and try again"
		aba_abort "Cluster API not available at $server_url after 20 min. Power on all servers and try again."
	fi
elif ! curl --connect-timeout 10 --retry 2 -skIL "$server_url" >/dev/null; then
	aba_info "Waiting for cluster API endpoint to become alive at $server_url ..."
	_wait_rc=0
	aba_wait_show "Waiting for cluster API (Ctrl-C to abort)" 5 600 _cluster_startup_wait_api || _wait_rc=$?
	if [ "$_wait_rc" -eq 130 ] || [ "$_wait_rc" -eq 143 ]; then
		aba_info "Aborted. Re-run 'aba startup' to uncordon nodes and complete startup."
		exit 0
	elif [ "$_wait_rc" -ne 0 ]; then
		aba_progress "FAIL|su_api"
		aba_progress "ERROR|Cluster API not available at $server_url after 10 min"
		aba_progress "NEXT|Check that VMs are powered on: aba ls"
		aba_progress "NEXT|Check cluster health"
		aba_abort "Cluster API not available at $server_url after 10 min." \
			"Check that VMs are powered on ('aba ls') and the cluster is healthy."
	fi
fi

OC="oc --kubeconfig $KUBECONFIG"

# The copy was armed before the API was up, so a rejected certificate could
# not fall back to auth.backup then. The API is up now.
_aba_auth_try_backup "$KUBECONFIG"

# Auth check — abort immediately if we can't authenticate (expired certs, bad creds, etc.)
aba_debug "Running: $OC whoami --request-timeout=10s"
if ! _oc_err=$($OC whoami --request-timeout='10s' 2>&1 >/dev/null); then
	[ -n "$_oc_err" ] && echo "$_oc_err" >&2
	aba_progress "FAIL|su_api"
	aba_progress "ERROR|Cannot authenticate to cluster at $server_url"
	[ -n "$_oc_err" ] && aba_progress "DETAIL|$_oc_err"
	aba_progress "NEXT|The admin certificate in the cluster kubeconfig was not accepted"
	aba_abort "Cannot authenticate to cluster at $server_url" \
		"Authentication failed. The admin certificate and auth.backup were not accepted."
fi

_cluster_startup_oc_get_nodes() {
	exec_cmd="$OC get nodes"
	aba_debug "Running: $exec_cmd"
	$exec_cmd
}

# Just to be as sure as possible we can access the cluster!
aba_debug "Running: $OC get nodes"
if ! $OC get nodes; then
	if ! aba_wait_show "Waiting for oc get nodes" 3 120 _cluster_startup_oc_get_nodes; then
		aba_progress "FAIL|su_api"
		aba_progress "ERROR|Cluster API not responding after 2 min"
		aba_progress "NEXT|Check that VMs are powered on: aba ls"
		aba_progress "NEXT|Check cluster health"
		aba_abort "Cluster API not responding after 2 min. Check 'aba ls' and cluster health."
	fi
fi

aba_info "Cluster endpoint accessible at $server_url"
rm -f .shutdown.log

# Remove stale 'oc debug' pods that may re-execute shutdown commands.
# These persist in etcd after a graceful shutdown and can cause an
# infinite shutdown loop when kubelet re-syncs them on startup.
aba_debug "Running: $OC get pods -n default (checking for stale debug pods)"
for pod in $($OC get pods -n default --no-headers 2>/dev/null | grep "\-debug-" | awk '{print $1}'); do
	aba_info "Removing stale debug pod: $pod"
	aba_debug "Running: $OC delete pod -n default $pod --grace-period=0 --force"
	$OC delete pod -n default "$pod" --grace-period=0 --force 2>/dev/null || true
done

aba_info Cluster $cluster_name nodes:
aba_debug "Running: $OC get nodes"
if ! _oc_err=$($OC get nodes 2>&1); then
	[ -n "$_oc_err" ] && echo "$_oc_err" >&2
	aba_progress "FAIL|su_api"
	aba_progress "ERROR|Failed to access the cluster"
	[ -n "$_oc_err" ] && aba_progress "DETAIL|$_oc_err"
	aba_abort "Failed to access the cluster!"
else
	echo "$_oc_err"
fi

aba_progress "DONE|su_api"
aba_progress "START|su_nodes"

# Re-read after each uncordon. oc adm uncordon can exit 0 and leave the cordon.
sleep 5 	# Sometimes need to wait to avoid uncordon errors!

aba_info "Making all nodes schedulable (uncordon):"
if ! aba_wait_show "Uncordon all nodes" 5 600 cluster_uncordon_unschedulable; then
	aba_progress "FAIL|su_nodes"
	aba_progress "ERROR|Nodes still unschedulable after 10 min"
	aba_progress "NEXT|Check 'oc get nodes', then run aba rescue"
	aba_abort "Nodes are still unschedulable after 10 minutes."
fi

# Wait for this command to work!
if ! aba_wait_show "Waiting for cluster API after uncordon" 10 300 _cluster_startup_oc_get_nodes; then
	aba_warn "Could not reach cluster API after 5 minutes, continuing ..."
fi

check_and_approve_csrs() {
	# Keep on watching for and approving those CSRs ...
	local i=0
	local pause=5
	while true
	do
		# Check any pending CSRs
		CSRS=$($OC get csr -A --no-headers 2>/dev/null | grep -i pending | awk '{print $1}')
		if [ "$CSRS" ]; then
			aba_info "$OC adm certificate approve $CSRS"
			$OC adm certificate approve $CSRS
		fi

		sleep $pause
		i=$(( i + pause ))
		[ $i -gt 3600 ] && exit 0  # Try for ~1 hour
	done
}

(check_and_approve_csrs) &>/dev/null & 
pid=$!
trap '_rc=$?; release_cluster_auth; trap - ERR; kill $pid &>/dev/null; wait $pid 2>/dev/null; exit $_rc' EXIT

aba_progress "DONE|su_nodes"

aba_progress "START|su_nodes_ready"
# Wait for all nodes in Ready state. SchedulingDisabled must not pass this.
if ! cluster_all_nodes_ready; then
	if ! aba_wait_show "Waiting for all nodes Ready (Ctrl-C to skip)" 10 600 cluster_all_nodes_ready; then
		if ! cluster_nodes_schedulable; then
			aba_progress "FAIL|su_nodes_ready"
			aba_progress "ERROR|Nodes are Ready but still unschedulable"
			aba_progress "NEXT|Check 'oc get nodes', then run aba rescue"
			aba_abort "Nodes are still unschedulable."
		fi
		aba_warn "Not all nodes are 'Ready' yet, but continuing ..."
	fi
fi

if cluster_all_nodes_ready; then
	aba_success "All nodes are ready!"
fi

aba_progress "DONE|su_nodes_ready"

aba_info "Note the certificate expiration date of this cluster ($cluster_name):"
aba_debug "Running: $OC -n openshift-kube-apiserver-operator get secret kube-apiserver-to-kubelet-signer"
echo_yellow $($OC -n openshift-kube-apiserver-operator get secret kube-apiserver-to-kubelet-signer -o jsonpath='{.metadata.annotations.auth\.openshift\.io/certificate-not-after}')

aba_debug "Running: $OC whoami --show-console"
console=$($OC whoami --show-console)/

_cluster_startup_console_ready() {
	aba_debug "Running: curl -skL $console (console ready check)"
	curl --retry 2 -skL "$console" | grep -q 'Red Hat OpenShift'
}

_cluster_startup_cos_ready() {
	aba_debug "Running: $OC get co --no-headers (cluster operators ready check)"
	$OC get co --no-headers | awk '{print $3,$5}' | grep -v '^True False$' | wc -l | grep -q '^0$'
}

aba_progress "START|su_console"
_console_ok=""
if ! curl -skL "$console" | grep -q 'Red Hat OpenShift'; then
	aba_success "The cluster will complete startup and become fully available shortly!"
	aba_info "Waiting for the console to become available at $console"
	if ! aba_wait_show "Waiting for OpenShift console (Ctrl-C to skip)" 5 300 _cluster_startup_console_ready; then
		aba_info "Console not ready yet, continuing ..."
	else
		aba_success "Cluster console is accessible at $console"
		_console_ok=1
	fi
else
	aba_success "Cluster console is accessible at $console"
	_console_ok=1
fi
aba_progress "DONE|su_console"

aba_progress "START|su_cos"
if ! _cluster_startup_cos_ready; then
	aba_info "Waiting for all cluster operators ..."
	if ! aba_wait_show "Waiting for all cluster operators (Ctrl-C to skip)" 5 300 _cluster_startup_cos_ready; then
		aba_info "Not all cluster operators are available yet. The cluster may still be settling."
		aba_progress "DONE|su_cos"
		exit 0
	fi
fi

aba_success "All cluster operators are fully available!"

# Re-check console if it wasn't ready earlier (may have come up during operator wait)
if [ -z "$_console_ok" ]; then
	if _cluster_startup_console_ready 2>/dev/null; then
		aba_success "Cluster console is accessible at $console"
	else
		aba_info "Console not accessible yet at $console -- it should appear shortly."
	fi
fi

aba_progress "DONE|su_cos"
aba_success "Cluster startup completed successfully."

exit 0

