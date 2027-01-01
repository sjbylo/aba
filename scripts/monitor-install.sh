#!/bin/bash
# =============================================================================
# INTENT:      Monitor agent-based OpenShift install and report completion.
#              On success, externalize cluster state to ~/.aba/clusters/<name>/
#              (auth, config backups, state.sh) per ADR-007.
# CALLED BY:   Makefile.cluster (.install-complete, mon targets)
# CWD:         Cluster directory (e.g. ~/aba/sno/)
# REQUIRES:    include_all.sh, cluster-config.sh, openshift-install
# PRODUCES:    ~/.aba/clusters/<name>/state.sh (cluster identity)
#              ~/.aba/clusters/<name>/kubeconfig, kubeadmin-password (auth)
#              ~/.aba/clusters/<name>/backup/ (cluster.conf, YAMLs, macs.conf)
#              clusterstate symlink in cluster dir (human convenience)
# SIDE EFFECTS: Trusts nothing. Exits non-zero on install failure.
# IDEMPOTENT:  Yes (re-running overwrites state dir safely)
# ENV:         CLUSTER_NAME, BASE_DOMAIN, CP_NAMES, WORKER_NAMES (from cluster-config.sh)
#              platform (from aba.conf via Makefile)
# =============================================================================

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

[ "$no_proxy" ] && no_proxy="$(cat $ASSETS_DIR/rendezvousIP),$no_proxy"   # Needed since we're using the IP address to access
[ "$no_proxy" ] && aba_debug "Using: no_proxy=$no_proxy  opts=$opts"

# Agent wait is NOT here. It is the .agent-wait-done stamp, and only a missing
# or stale stamp runs it. Standalone 'aba mon' must go straight to
# openshift-install monitor: port 8090 is often already gone after bootstrap.
# A full install already planned this id. Standalone mon has no Makefile
# plan, so declare the one step here or the progress dialog has nothing to show.
aba_progress "PLAN|ci_mon|Monitor installation|70"
aba_progress "START|ci_mon"

# Ensure openshift-install is available (wait for background download/install)
if ! ensure_openshift_install >/dev/null; then
	error_msg=$(get_task_error "$TASK_INST_OPENSHIFT_INSTALL")
	aba_progress "FAIL|ci_mon"
	aba_abort "Failed to install openshift-install:\n$error_msg"
fi

exec_cmd="openshift-install agent wait-for install-complete --dir $ASSETS_DIR $opts"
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
# exit non-zero so Make does not create .install-complete.
if ! exit_unless_install_finished "$ret"; then
	aba_progress "FAIL|ci_mon"
	echo_red "[ABA] Something went wrong with the installation." >&2
	[ "${wait_for_exit_reasons[$ret]}" ] && echo_yellow "[ABA] Reason: '${wait_for_exit_reasons[$ret]} ($ret)'" || echo_yellow "[ABA] Reason: 'Unknown ($ret)'"
	echo_yellow "[ABA] The cluster may need more time. Re-run the same command to resume monitoring, example: $(aba_cmd mon)."
	if [ $ret -eq 6 ] || [ $ret -eq 7 ]; then
		echo_yellow "[ABA] Stuck pods may be blocking progress. Run '$(aba_cmd unstick)' to detect and restart them."
	fi
	echo_yellow "[ABA] If the problem persists, check the output above for clues."
	if [ "$ret" -eq 6 ] || [ "$ret" -eq 7 ]; then
		aba_progress "NEXT|$(aba_cmd unstick)"
	else
		aba_progress "NEXT|$(aba_cmd mon)"
	fi

	exit $ret
fi

aba_progress "DONE|ci_mon"

# Phase 6 BMC-06 + BMC-07: post-install cleanup - disable boot override + eject media.
# Platform-gated; best-effort (scripts/bmc-unmount.sh exits 0 always per D-13).
# $platform is available here via the include_all.sh / normalize-aba-conf chain.
# Trailing `|| true` handles three failure modes W6:
#   (1) non-bm platform (short-circuit on `[ "$platform" = "bm" ]`),
#   (2) absent bmc.conf (short-circuit on `[ -f bmc.conf ]`),
#   (3) scripts/bmc-unmount.sh non-zero (D-13 says never; belt+braces).
[ "$platform" = "bm" ] && [ -f bmc.conf ] && "$ABA_ROOT/scripts/bmc-unmount.sh" || true

# --- Externalize cluster state (ADR-007) ---
externalize_cluster_state
remove_previous_iso_kubeconfig

source <(normalize-aba-conf)
source <(normalize-cluster-conf)
export regcreds_dir=$HOME/.aba/mirror/${image_source:-mirror}

show_cluster_summary

if [ ! -f ~/.aba_first_cluster_success ]; then
	_bdr=$(printf '═%.0s' $(seq 1 64))
	_g=$(tput setaf 10 2>/dev/null)
	_r=$(tput sgr0 2>/dev/null)
	_boxl() { printf "  ${_g}║${_r}  %-62s${_g}║${_r}" "$1"; }
	_boxc() { printf "  ${_g}║${_r}  $(tput setaf "$1" 2>/dev/null)%-62s${_r}${_g}║${_r}" "$2"; }
	echo
	echo_bright_green  "  ╔${_bdr}╗"
	echo               "$(_boxl '')"
	echo               "$(_boxc 15 'Congratulations!')"
	echo               "$(_boxc 15 "You've installed your first OpenShift cluster using ABA!")"
	echo               "$(_boxl '')"
	echo               "$(_boxc 15 'Please consider giving our project a star to let us know:')"
	echo               "$(_boxc 14 'https://github.com/sjbylo/aba')"
	echo               "$(_boxl '')"
	echo               "$(_boxc 11 'Thank you! :)')"
	echo               "$(_boxl '')"
	echo_bright_green  "  ╚${_bdr}╝"
	echo

	touch ~/.aba_first_cluster_success
fi

case "${image_source:-}" in
	direct|proxy)
		aba_progress "THEN|$(aba_cmd login)"
		;;
	*)
		aba_progress "THEN|$(aba_cmd day2)"
		;;
esac

exit 0
