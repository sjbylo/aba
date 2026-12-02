#!/bin/bash
# Wait for the Agent REST API (port 8090) on the rendezvous node.
# Timing cushion so openshift-install wait-for does not start before the
# agent is up (avoids noisy early errors after same-session VM/BMC power-on).
#
# Called from the .agent-wait-done Make stamp (and `make agent`), not from
# 'aba mon' / monitor-install.sh. Make touches .agent-wait-done when this
# script returns, so a later install does not probe port 8090 again.
# The stamp is removed when the VMs are recreated.
#
# Skip: platform=bm with no BMC nodes (manual boot). Operators often return
# to the TUI/CLI long after 8090 is gone; waiting up to 5m is useless then.
# Keep the wait for vmw/kvm and for BM after BMC auto-boot (bmc.conf).
#
# If this script runs after the node has already left the agent, the probe
# uses the full timeout and then returns. That return still writes the stamp.

[ -n "${ABA_ROOT:-}" ] || { echo "Always run aba, abatui or make commands. Otherwise set/export ABA_ROOT first" >&2; exit 1; }
source "$ABA_ROOT/scripts/include_all.sh"

aba_debug "Starting: $0 $* in $PWD"

trap - ERR  # We don't want to catch on error. error handling added below.

if [ ! "$CLUSTER_NAME" ]; then
	"$ABA_ROOT/scripts/cluster-config-check.sh" || exit 1
	eval "$($ABA_ROOT/scripts/cluster-config.sh "$@")" || exit 1
fi

source <(normalize-aba-conf)
platform=${platform:-bm}

# Manual BM: no same-session power-on race — skip straight to monitor.
if [ "$platform" = "bm" ] && ! bmc_has_hosts; then
	aba_debug "wait-agent-up: skip (platform=bm, no BMC auto-boot)"
	exit 0
fi

[ ! -f "$ASSETS_DIR/rendezvousIP" ] && aba_abort "$ASSETS_DIR/rendezvousIP file missing.  Run 'aba iso' to create it."
grep -E -q "^[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}$" "$ASSETS_DIR/rendezvousIP" || exit 0 # Ignore if not an IP

aba_info =================================================================================

# Wait for the Agent port to become alive on the rendezvous node0...
if [ ! -f .install-complete ]; then
	AGENT_IP=$(cat "$ASSETS_DIR/rendezvousIP")
	AGENT_PORT=8090
	agent_url="http://$AGENT_IP:$AGENT_PORT/"

	if [ "$no_proxy" ]; then
		no_proxy="$AGENT_IP,$no_proxy"
	elif [ "${http_proxy:-}${https_proxy:-}" ]; then
		no_proxy="$AGENT_IP"
	fi
	[ "$no_proxy" ] && aba_debug "Using: no_proxy=$no_proxy"

	# Agent returns 4xx when alive (API endpoints return 404 at root)
	_agent_is_alive() {
		local code
		code=$(curl --connect-timeout 10 -s -o /dev/null -w "%{http_code}" --max-time 3 "$agent_url") || return 1
		[[ $code =~ ^4..$ ]]
	}

	# This probe is part of Monitor installation, and it runs before
	# monitor-install.sh. Start the step now so the row is In Progress
	# during the wait. That script sends START|ci_mon again; a second
	# START while the step is not Done stays In Progress.
	aba_progress "START|ci_mon"

	if aba_wait_show "Waiting for Agent at $agent_url" 8 300 _agent_is_alive; then
		aba_success "Agent alive!"
		sleep 8
		exit 0
	fi

	echo_red "[ABA] Agent not detected"
	sleep 8
fi


