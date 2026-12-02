#!/bin/bash -e
# This script extracts the required values from the agent-config.yaml and the install-config.yaml files.

[ -n "${ABA_ROOT:-}" ] || { echo "Always run aba, abatui or make commands. Otherwise set/export ABA_ROOT first" >&2; exit 1; }
source "$ABA_ROOT/scripts/include_all.sh"

aba_debug "Starting: $0 $* in $PWD"

unset CLUSTER_NAME
unset BASE_DOMAIN
unset RENDEZVOUSIP
unset CP_REPLICAS
unset CP_NAMES
unset CP_MAC_ADDRS
unset CP_IP_ADDRESSES
unset WORKER_REPLICAS
unset PORTS_PER_NODE

unset WORKER_NAMES
unset WKR_MAC_ADDRS
unset WKR_IP_ADDR

# -----------------------------------------------------------------------------
# Phase 10 D-03: when bmc.conf is present with bmc_host_* entries, route the
# final exported CP_MAC_ADDRS / WKR_MAC_ADDRS through _bm_get_mac so operator-
# supplied mac_<node> wins over jq-extracted agent-config MACs, with
# .bmc-state.<node>::discovered_mac as the fallback. When bmc.conf is absent
# (D-17 INT-03 day-zero contract), the gate stays false and existing behavior
# is preserved verbatim.
# D-03 invariant: check-macs.sh consumes CP_MAC_ADDRS / WKR_MAC_ADDRS unchanged;
# ARP-cache conflict detection is unaffected.
# -----------------------------------------------------------------------------
_BMC_MAC_OVERRIDE_ACTIVE=false
if bmc_has_hosts; then
	_BMC_MAC_OVERRIDE_ACTIVE=true
	# _bm_get_mac (D-03) lives in bmc-mac-discovery.sh.
	[ -f "$ABA_ROOT/scripts/bmc-redfish.sh" ]         && source "$ABA_ROOT/scripts/bmc-redfish.sh"
	[ -f "$ABA_ROOT/scripts/bmc-adapter-generic.sh" ] && source "$ABA_ROOT/scripts/bmc-adapter-generic.sh"
	[ -f "$ABA_ROOT/scripts/bmc-mac-discovery.sh" ]   && source "$ABA_ROOT/scripts/bmc-mac-discovery.sh"
	# Populate mac_<node> + mac_discovery_<node> via normalize-bmc-conf so the
	# helper's operator-mac branch can see them. include_all.sh already provided
	# the normalize helper.
	normalize-bmc-conf >/dev/null
fi

yaml2json()
{
	python3 -c 'import yaml; import json; import sys; print(json.dumps(yaml.safe_load(sys.stdin)));'
}
# This fn() prints the macs out on a per node basis, just for display purposes
distribute_macs() {
	local macs="$1"
	local nodes="$2"
	local prefix="$3"

	# Convert string to array
	local mac_array=($macs)
	local -a addr
	for ((i=0; i<nodes; i++)); do
		addr[i]=""
	done

	ports=$(( ${#mac_array[@]} / nodes ))

	# A short list divides to 0 ports. The loop below uses that as a modulus.
	# An empty list is left for the missing-field checks later in this script.
	if [ "$ports" -eq 0 ]; then
		if [ "${#mac_array[@]}" -gt 0 ]; then
			aba_abort "Too few MAC addresses (${#mac_array[@]}) for $nodes nodes"
		fi
		return 0
	fi

	# Distribute MACs column-wise
	for ((i=0; i<${#mac_array[@]}; i++)); do
		pidx=$(( i % ports ))
		idx=$(( i % nodes ))
		if [ -z "${addr[pidx]}" ]; then
			addr[pidx]="${mac_array[i]}"
		else
			addr[pidx]="${addr[pidx]} ${mac_array[i]}"
		fi
	done

	# Print result
	for ((i=0; i<ports; i++)); do
		echo "export ${prefix}MAC_ADDR$((i+1))=\"${addr[i]}\""
	done
}

export MANIFEST_SRC_DIR=.

ICONF=$MANIFEST_SRC_DIR/install-config.yaml  
ACONF=$MANIFEST_SRC_DIR/agent-config.yaml  

# If the files don't exist, nothing to do but exit!
if [ ! -s "$ICONF" ] || [ ! -s "$ACONF" ]; then
	aba_abort \
		"One of the files $ICONF and/or $ACONF does not exist." \
		"Cannot parse cluster configuration. Are you running this in your 'cluster' directory? Try 'aba -d mycluster agentconf'"
fi

ICONF_TMP=$(yaml2json < "$ICONF")
ACONF_TMP=$(yaml2json < "$ACONF")

CLUSTER_NAME=$(echo "$ICONF_TMP" | jq -r .metadata.name)
[ "$CLUSTER_NAME" = "null" ] && CLUSTER_NAME=
echo export CLUSTER_NAME=$CLUSTER_NAME

BASE_DOMAIN=$(echo "$ICONF_TMP" | jq -r .baseDomain)
[ "$BASE_DOMAIN" = "null" ] && BASE_DOMAIN=
echo export BASE_DOMAIN=$BASE_DOMAIN

RENDEZVOUSIP=$(echo "$ACONF_TMP" | jq -r '.rendezvousIP')
[ "$RENDEZVOUSIP" = "null" ] && RENDEZVOUSIP=
echo export RENDEZVOUSIP=$RENDEZVOUSIP 

CP_REPLICAS=$(echo "$ICONF_TMP" | jq -r .controlPlane.replicas)
[ "$CP_REPLICAS" = "null" ] && CP_REPLICAS=
echo export CP_REPLICAS=$CP_REPLICAS

CP_NAMES=$(echo "$ACONF_TMP" | jq -r '.hosts[] | select( .role == "master" )| .hostname')
[ "$CP_NAMES" = "null" ] && CP_NAMES=
echo export CP_NAMES=\"$CP_NAMES\"

CP_MAC_ADDRS=$(echo "$ACONF_TMP" | jq -r '.hosts[] | select( .role == "master" ) | .interfaces[].macAddress')
[ "$CP_MAC_ADDRS" = "null" ] && CP_MAC_ADDRS=
echo export CP_MAC_ADDRS=\"$CP_MAC_ADDRS\"

CP_MAC_ADDRS_ARRAY=($CP_MAC_ADDRS)
# 0 is set, so the missing-count check below does not see it. expr would divide by it.
if [ "$CP_REPLICAS" = 0 ]; then
	aba_abort "Control Plane replica count .controlPlane.replicas must be at least 1"
fi
# A missing count is reported below. expr also exits 1 when the quotient is 0,
# which used to stop the script before that message or the short-list message.
if [ "$CP_REPLICAS" ]; then
	PORTS_PER_NODE=$(expr ${#CP_MAC_ADDRS_ARRAY[@]} / $CP_REPLICAS) || [ "$PORTS_PER_NODE" = "0" ]
	if [ "${#CP_MAC_ADDRS_ARRAY[@]}" -gt 0 ] && [ "$PORTS_PER_NODE" -eq 0 ]; then
		aba_abort "Too few MAC addresses (${#CP_MAC_ADDRS_ARRAY[@]}) for $CP_REPLICAS nodes"
	fi
	if [ "$PORTS_PER_NODE" -gt 0 ]; then
		echo export PORTS_PER_NODE=\"$PORTS_PER_NODE\"
		distribute_macs "$CP_MAC_ADDRS" "$CP_REPLICAS" "CP_"
	fi
fi

### CP_MAC_ADDR=`echo "$ACONF_TMP" | jq -r '.hosts[] | select( .role == "master" ) | .interfaces[].macAddress'`
### echo "$CP_MAC_ADDR" | grep -q "null" && CP_MAC_ADDR=
### echo export CP_MAC_ADDR=\"$CP_MAC_ADDR\"

### # If bonding is NOT used, then ignore eny errors here:
### CP_MAC_ADDR_2ND=`echo "$ACONF_TMP" | jq -r '.hosts[] | select( .role == "master" ) | .interfaces[1].macAddress'`
### echo "$CP_MAC_ADDR_2ND" | grep -q "null" && CP_MAC_ADDR_2ND=
### [ "$CP_MAC_ADDR_2ND" ] && echo export CP_MAC_ADDR_2ND=\"$CP_MAC_ADDR_2ND\"

CP_IP_ADDRESSES=$(echo "$ACONF_TMP" | jq -r '.hosts[] | select( .role == "master" ) | .networkConfig.interfaces[0].ipv4.address[0].ip')
[ "$CP_IP_ADDRESSES" = "null" ] && CP_IP_ADDRESSES=
echo export CP_IP_ADDRESSES=\"$CP_IP_ADDRESSES\"

WORKER_REPLICAS=$(echo "$ICONF_TMP" | jq -r .compute[0].replicas)
[ "$WORKER_REPLICAS" = "null" ] && WORKER_REPLICAS=
echo export WORKER_REPLICAS=$WORKER_REPLICAS

err=

if [ -n "$WORKER_REPLICAS" ] && [ "$WORKER_REPLICAS" -ne 0 ]; then
	WORKER_NAMES=$(echo "$ACONF_TMP" | jq -r '.hosts[] | select( .role == "worker" )| .hostname')
	[ "$WORKER_NAMES" = "null" ] && WORKER_NAMES=
	echo export WORKER_NAMES=\"$WORKER_NAMES\"

	WKR_MAC_ADDRS=$(echo "$ACONF_TMP" | jq -r '.hosts[] | select( .role == "worker" )| .interfaces[].macAddress')
	[ "$WKR_MAC_ADDRS" = "null" ] && WKR_MAC_ADDRS=
	echo export WKR_MAC_ADDRS=\"$WKR_MAC_ADDRS\"

	[ "$WKR_MAC_ADDRS" ] && distribute_macs "$WKR_MAC_ADDRS" "$WORKER_REPLICAS" "WKR_"

	#WKR_MAC_ADDR_2ND=`echo "$ACONF_TMP" | jq -r '.hosts[] | select( .role == "worker" )| .interfaces[1].macAddress'`
	#echo "$WKR_MAC_ADDR_2ND" | grep -q "null" && WKR_MAC_ADDR_2ND=
	#[ "$WKR_MAC_ADDR_2ND" ] && echo export WKR_MAC_ADDR_2ND=\"$WKR_MAC_ADDR_2ND\"

	WKR_IP_ADDR=$(echo "$ACONF_TMP" | jq -r '.hosts[] | select( .role == "worker" ) | .networkConfig.interfaces[0].ipv4.address[0].ip')
	[ "$WKR_IP_ADDR" = "null" ] && WKR_IP_ADDR=
	echo export WKR_IP_ADDR=\"$WKR_IP_ADDR\"

fi

export ASSETS_DIR=iso-agent-based
echo export ASSETS_DIR=$ASSETS_DIR

# -----------------------------------------------------------------------------
# Phase 10 D-03: helper-routing override. Must run AFTER both distribute_macs
# calls above (so the helper-derived value is the final exported one - last
# write wins in the sourced `echo export ...` output). Plan-checker
# revision-iteration-2 WARNING 2 explicitly calls this ordering out.
#
# Behavior:
#   - bmc.conf absent -> _BMC_MAC_OVERRIDE_ACTIVE=false; this block is a no-op
#     (D-17 INT-03 day-zero contract preserved).
#   - bmc.conf present with bmc_host_* -> rebuild CP_MAC_ADDRS / WKR_MAC_ADDRS
#     by iterating bmc.conf node names in declaration order and calling
#     _bm_get_mac (D-03 resolution: operator mac_<node> > sidecar
#     discovered_mac > hard-fail). master*/worker* node-name prefix decides
#     the CP vs WKR bucket; other patterns are ignored with a debug line.
# -----------------------------------------------------------------------------
if [ "$_BMC_MAC_OVERRIDE_ACTIVE" = "true" ]; then
	_new_cp=""
	_new_wkr=""
	while IFS= read -r _bmc_node; do
		[ -z "$_bmc_node" ] && continue
		_mac=$(_bm_get_mac "$_bmc_node") || aba_abort "Cannot resolve MAC for BMC node $_bmc_node (no operator mac_${_bmc_node} and no discovered_mac in .bmc-state.${_bmc_node})"
		case "$_bmc_node" in
			master*) _new_cp="$_new_cp $_mac" ;;
			worker*) _new_wkr="$_new_wkr $_mac" ;;
			*)       aba_debug "BMC: unrecognized node-name pattern $_bmc_node (not master*/worker*); leaving CP/WKR list unchanged for this node" ;;
		esac
	done < <(bmc_host_list)
	# Trim leading space.
	CP_MAC_ADDRS="${_new_cp# }"
	WKR_MAC_ADDRS="${_new_wkr# }"
	# Re-emit the export lines AFTER the original ones so they win.
	echo export CP_MAC_ADDRS=\"$CP_MAC_ADDRS\"
	[ "$WKR_MAC_ADDRS" ] && echo export WKR_MAC_ADDRS=\"$WKR_MAC_ADDRS\"
fi

# basic checks
[ ! "$CLUSTER_NAME" ] && echo_red "Cluster name .metadata.name missing in $ICONF" >&2 && err=1
[ ! "$BASE_DOMAIN" ] && echo_red "Base domain .baseDomain missing in $ICONF" >&2 && err=1
[ ! "$RENDEZVOUSIP" ] && echo_red "Rendezvous ip .rendezvousIP missing in $ACONF" >&2  && err=1
[ ! "$CP_REPLICAS" ] && echo_red "Control Plane replica count .controlPlane.replicas missing in $ICONF" >&2  && err=1
[ ! "$CP_NAMES" ] && echo_red "Control Plane names .hosts[].role.master.hostname missing in $ACONF" >&2  && err=1
[ ! "$CP_MAC_ADDRS" ] && echo_red "Control Plane mac addresses .hosts[].role.master.interfaces[0].macAddress missing in $ACONF" >&2  && err=1
[ ! "$CP_IP_ADDRESSES" ] && echo_red "Control Plane ip addresses .hosts[].role.master.networkConfig.interfaces[0].ipv4.address[0].ip missing in $ACONF" >&2  && err=1
[ ! "$WORKER_REPLICAS" ] && echo_red "Worker replica count .compute[0].replicas missing in $ICONF" >&2  && err=1

if [ -n "$WORKER_REPLICAS" ] && [ "$WORKER_REPLICAS" -ne 0 ]; then
	# basic checks
	[ ! "$WORKER_NAMES" ] && echo_red ".hosts[].role.worker.hostname missing in $ACONF" >&2 && err=1
	[ ! "$WKR_MAC_ADDRS" ] && echo_red ".hosts[].role.worker.interfaces[].macAddress missing in $ACONF" >&2 && err=1
	[ ! "$WKR_IP_ADDR" ] && echo_red ".hosts[].role.worker.networkConfig.interfaces[0].ipv4.address[0].ip missing in $ACONF" >&2 && err=1
fi

if [ "$err" ]; then
	aba_abort "Validation of values in files 'install-config.yaml' and/or 'agent-config.yaml' failed."
fi

exit 0
