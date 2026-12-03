#!/bin/bash 
# This will run the 'wait-for' command and output next steps after ocp installation

[ -n "${ABA_ROOT:-}" ] || { echo "Always run aba, abatui or make commands. Otherwise set/export ABA_ROOT first" >&2; exit 1; }
source "$ABA_ROOT/scripts/include_all.sh"

aba_debug "Starting: $0 $* in $PWD"

trap - ERR  # We don't want to catch on error. error handling added below. 

if [ ! "$CLUSTER_NAME" ]; then
	"$ABA_ROOT/scripts/cluster-config-check.sh" || exit 1
	eval "$($ABA_ROOT/scripts/cluster-config.sh "$@")" || exit 1
fi

aba_info "================================================================================="

opts=
[ "$DEBUG_ABA" ] && opts="--log-level debug"

[ ! -f "$ASSETS_DIR/rendezvousIP" ] && aba_abort "$ASSETS_DIR/rendezvousIP file missing.  Run 'aba iso' to create it."

[ "$no_proxy" ] && no_proxy="$(cat "$ASSETS_DIR/rendezvousIP"),$no_proxy"   # Needed since we're using the IP address to access
[ "$no_proxy" ] && aba_debug "Using: no_proxy=$no_proxy  opts=$opts"

# Ensure openshift-install is available (wait for background download/install)
if ! ensure_openshift_install >/dev/null; then
	error_msg=$(get_task_error "$TASK_INST_OPENSHIFT_INSTALL")
	aba_abort "Failed to install openshift-install:\n$error_msg"
fi

exec_cmd="openshift-install agent wait-for bootstrap-complete --dir $ASSETS_DIR $opts"
echo_yellow "[ABA] Running: $exec_cmd"
aba_debug "Running: $exec_cmd"
$exec_cmd
ret=$?
aba_debug openshift-install returned: $ret 

# All exit codes of openshift-install from source file: cmd/openshift-install/create.go
# Declare an associative array with exit codes as keys
declare -A wait_for_exit_reasons=(
    [3]="Installation configuration error"
    [4]="Infrastructure failed"
    [5]="Bootstrap failed"
    [6]="Install failed"
    [7]="Operator stability failed"
    [8]="Interrupted"
)

# ret = 8 means openshift-install was interrupted (e.g. Ctrl-c). Stay quiet, but
# exit non-zero so Make does not create .bootstrap-complete.
if ! exit_unless_install_finished "$ret"; then
	echo_red "[ABA] Something went wrong with the bootstrap.  Fix the problem and try again!" >&2
	[ "${wait_for_exit_reasons[$ret]}" ] && echo_yellow "[ABA] Reason: '${wait_for_exit_reasons[$ret]} ($ret)'" || echo_yellow "[ABA] Reason: 'Unknown ($ret)'"

	exit $ret
fi

