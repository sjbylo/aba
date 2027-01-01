#!/bin/bash
# Functional test: VIP collision detection and auto-allocation in resolve-vips.sh
#
# Tests that ABA correctly detects and rejects invalid VIP configurations
# for multi-node clusters (standard/compact), including:
#   - api_vip == ingress_vip
#   - VIP inside node IP range
#   - Subnet-wrapping edge cases
#   - SNO bypass (VIP checks should not apply)
#   - Valid configurations (should pass VIP checks)
#   - Auto-allocation (ABA-managed DNS)
#
# Prerequisites: aba installed, aba.conf configured with a valid domain.
# Does NOT require a mirror, DNS, or vCenter — uses verify_conf=conf.

set -euo pipefail

export ABA_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ABA_ROOT"
source scripts/include_all.sh

# The auto-allocation cases edit the dnsmasq marker. A password prompt
# sits until sudo gives up, and the rest of the suite sees that as a failure.
if ! sudo -n true; then
	echo "sudo -n failed: passwordless sudo is required to edit the dnsmasq marker"
	exit 1
fi

_pass=0
_fail=0
_total=0

# All test dirs live under a single tmpdir — one rm cleans everything,
# even if the test is interrupted.
_test_tmpdir=$(mktemp -d)

_cleanup() {
	rm -rf "$_test_tmpdir"
}
trap _cleanup EXIT

# Save and restore verify_conf setting
# Extract just the value, stripping trailing tabs/spaces and comments
_orig_verify_conf=$(grep '^verify_conf=' aba.conf 2>/dev/null | head -1 \
	| sed 's/^verify_conf=//; s/[[:space:]].*//; s/#.*//')

# Save the real dnsmasq marker so tests can toggle it without destroying content
_dns_marker="/etc/dnsmasq.d/aba-upstream.conf"
_dns_backup=""
if sudo test -f "$_dns_marker"; then
	_dns_backup=$(mktemp)
	sudo cp -p "$_dns_marker" "$_dns_backup"
fi

_restore_verify_conf() {
	local _val="${_orig_verify_conf:-all}"
	replace-value-conf -n verify_conf -v "$_val" -f aba.conf 2>/dev/null || true
}
_restore_dns_marker() {
	if [ -n "$_dns_backup" ] && [ -f "$_dns_backup" ]; then
		sudo cp -p "$_dns_backup" "$_dns_marker"
	fi
}
trap '_restore_verify_conf; _restore_dns_marker; sudo rm -f "$_dns_backup" 2>/dev/null; _cleanup' EXIT

# Skip DNS checks — we only want to test VIP validation logic
replace-value-conf -n verify_conf -v conf -f aba.conf

# Helper: create a cluster dir with proper ABA structure, inject VIP config,
# then run resolve-vips.sh.  Checks the output for expected error messages.
_test_vip() {
	local test_name="$1"
	local starting_ip="$2"
	local api_vip="$3"
	local ingress_vip="$4"
	local num_masters="${5:-3}"
	local num_workers="${6:-2}"
	local expect_fail="${7:-1}"  # 1=expect abort, 0=expect pass
	local expect_msg="${8:-}"
	local vconf="${9:-conf}"     # off: skip verify-cluster-conf, reach the resolve-vips.sh check

	_total=$(( _total + 1 ))

	local cname="viptest$_total"
	local cdir="$_test_tmpdir/$cname"

	# Clean up any previous run
	[ -d "$cdir" ] && rm -rf "$cdir"

	# Create a proper cluster dir via make init (sets up symlinks)
	mkdir -p "$cdir"
	cd "$cdir"
	ln -fs "$ABA_ROOT/templates/Makefile.cluster" Makefile
	ln -fs "$ABA_ROOT/scripts" scripts
	ln -fs "$ABA_ROOT/templates" templates
	ln -fs "$ABA_ROOT/cli" cli
	ln -fs "$ABA_ROOT/aba.conf" "$_test_tmpdir/aba.conf"

	# Write cluster.conf with the test values
	source <(normalize-aba-conf)
	cat > cluster.conf <<-EOF
	cluster_name=$cname
	base_domain=${domain:-example.com}
	api_vip=$api_vip
	ingress_vip=$ingress_vip
	starting_ip=$starting_ip
	num_masters=$num_masters
	num_workers=$num_workers
	machine_network=10.0.0.0
	prefix_length=20
	next_hop_address=10.0.15.254
	dns_servers=10.0.1.8
	hostPrefix=23
	mac_prefix=00:50:56:2x:xx:
	master_prefix=master
	worker_prefix=worker
	ssh_key_file=~/.ssh/id_rsa
	image_source=mirror
	ports=ens160
	master_cpu_count=10
	master_mem=20
	worker_cpu_count=5
	worker_mem=10
	data_disk=500
	EOF

	# Ensure mirror.conf exists (verify-config sources it)
	[ -f mirror.conf ] || touch mirror.conf

	# verify_conf is read from the repo aba.conf. The test-wide value is conf.
	if [ "$vconf" != "conf" ]; then
		replace-value-conf -n verify_conf -v "$vconf" -f "$ABA_ROOT/aba.conf"
	fi

	local output="" rc=0
	output=$(ABA_ROOT="$ABA_ROOT" scripts/resolve-vips.sh 2>&1) || rc=$?

	if [ "$vconf" != "conf" ]; then
		replace-value-conf -n verify_conf -v conf -f "$ABA_ROOT/aba.conf"
	fi

	cd "$ABA_ROOT"

	if [ "$expect_fail" = "1" ]; then
		if [ "$rc" -ne 0 ]; then
			if [ -n "$expect_msg" ] && ! echo "$output" | grep -qF "$expect_msg"; then
				echo "FAIL: $test_name — aborted but wrong message"
				echo "  Expected: $expect_msg"
				echo "  Got: $(echo "$output" | tail -5)"
				_fail=$(( _fail + 1 ))
			else
				echo "PASS: $test_name"
				_pass=$(( _pass + 1 ))
			fi
		else
			echo "FAIL: $test_name — expected abort but resolve-vips passed!"
			_fail=$(( _fail + 1 ))
		fi
	else
		if [ "$rc" -eq 0 ]; then
			echo "PASS: $test_name"
			_pass=$(( _pass + 1 ))
		else
			# Check if it failed on VIP collision or a starting_ip list error
			# (our code) vs other (acceptable)
			if echo "$output" | grep -qE 'cannot be the same address|falls within the node IP range|is a node IP|starting_ip.*(is invalid|lists)'; then
				echo "FAIL: $test_name — VIP check wrongly rejected valid config!"
				echo "  Output: $(echo "$output" | tail -5)"
				_fail=$(( _fail + 1 ))
			else
				# Failed on something else — VIP checks passed, which is what we test
				echo "PASS: $test_name (VIP checks OK; failed later — expected)"
				_pass=$(( _pass + 1 ))
			fi
		fi
	fi
}

echo "=== VIP Collision Detection Tests ==="
echo ""

# -----------------------------------------------------------------------
# Tests that SHOULD fail (bad VIP configs)
# -----------------------------------------------------------------------

_test_vip "api_vip == ingress_vip" \
	10.0.2.100  10.0.2.90  10.0.2.90  3 2  1  "cannot be the same address"

_test_vip "api_vip == starting_ip (first node)" \
	10.0.2.100  10.0.2.100  10.0.2.91  3 2  1  "falls within the node IP range"

_test_vip "api_vip inside node range (middle)" \
	10.0.2.100  10.0.2.102  10.0.2.91  3 2  1  "falls within the node IP range"

_test_vip "api_vip == last node IP (3m+2w=5, last=.104)" \
	10.0.2.100  10.0.2.104  10.0.2.91  3 2  1  "falls within the node IP range"

_test_vip "ingress_vip inside node range" \
	10.0.2.100  10.0.2.90  10.0.2.101  3 2  1  "falls within the node IP range"

_test_vip "both VIPs inside node range" \
	10.0.2.100  10.0.2.101  10.0.2.102  3 2  1  "falls within the node IP range"

# Edge case: IP range wraps across /24 boundary
# starting_ip=10.0.0.253, 5 nodes → range 10.0.0.253 to 10.0.1.1
_test_vip "VIP in wrapped range (253+5, VIP=10.0.1.1)" \
	10.0.0.253  10.0.1.1  10.0.0.240  3 2  1  "falls within the node IP range"

# Compact cluster (3 masters, 0 workers)
_test_vip "compact: api_vip == ingress_vip" \
	10.0.2.100  10.0.2.90  10.0.2.90  3 0  1  "cannot be the same address"

_test_vip "compact: api_vip in node range (3m, last=.102)" \
	10.0.2.100  10.0.2.101  10.0.2.91  3 0  1  "falls within the node IP range"

# -----------------------------------------------------------------------
# Tests that SHOULD pass (valid VIP configs)
# -----------------------------------------------------------------------

_test_vip "VIPs before node range" \
	10.0.2.100  10.0.2.90  10.0.2.91  3 2  0

_test_vip "VIPs after node range (3m+2w=5, first free=.105)" \
	10.0.2.100  10.0.2.110  10.0.2.111  3 2  0

_test_vip "VIPs just outside range (one below, one above)" \
	10.0.2.100  10.0.2.99  10.0.2.105  3 2  0

_test_vip "SNO: api_vip == ingress_vip is fine" \
	10.0.2.100  10.0.2.100  10.0.2.100  1 0  0

_test_vip "SNO: VIP == starting_ip is fine" \
	10.0.2.100  10.0.2.100  10.0.2.100  1 0  0

# Wrap edge case: valid VIP outside wrapped range
# starting_ip=10.0.0.253, 5 nodes → range ends at 10.0.1.1, VIP=10.0.1.3 is safe
_test_vip "VIP outside wrapped range (253+5, VIP=10.0.1.3)" \
	10.0.0.253  10.0.1.3  10.0.0.240  3 2  0

# starting_ip list: nodes .100-.102 and .110-.111, the gap between them is free
_test_vip "list: VIPs in the gap between listed node IPs" \
	10.0.2.100,101,102,10.0.2.110,111  10.0.2.105  10.0.2.106  3 2  0

_test_vip "list: api_vip == a listed worker IP" \
	10.0.2.100,101,102,10.0.2.110,111  10.0.2.111  10.0.2.106  3 2  1  "api_vip (10.0.2.111) is a node IP in starting_ip"

_test_vip "list: ingress_vip == a listed master IP" \
	10.0.2.100,101,102,10.0.2.110,111  10.0.2.105  10.0.2.101  3 2  1  "ingress_vip (10.0.2.101) is a node IP in starting_ip"

_test_vip "list: wrong node count" \
	10.0.2.100,101,102,10.0.2.110  10.0.2.105  10.0.2.106  3 2  1  "lists 4 address(es) but the cluster has 5 node(s)"

# verify_conf=off skips verify-cluster-conf, so only the check in
# resolve-vips.sh can catch this (its message ends with "!")
_test_vip "verify_conf=off: api_vip == a listed worker IP" \
	10.0.2.100,101,102,10.0.2.110,111  10.0.2.111  10.0.2.106  3 2  1 \
	"api_vip (10.0.2.111) is a node IP in starting_ip!"  off

# SNO exits early in resolve-vips.sh; a bad list must still stop it first
_test_vip "verify_conf=off: SNO with a starting_ip list" \
	10.0.2.100,101  ""  ""  1 0  1 \
	"lists 2 address(es) but the cluster has 1 node(s)"  off

# -----------------------------------------------------------------------
# Auto-allocation tests
# -----------------------------------------------------------------------
# These test resolve-vips.sh's VIP auto-allocation when:
#   - VIPs are empty in cluster.conf
#   - ABA manages DNS (dnsmasq marker exists) or not
#   - starting_ip is at various positions in the subnet

echo ""
echo "=== VIP Auto-Allocation Tests ==="
echo ""

# Helper: run resolve-vips with empty VIPs, optionally with ABA dnsmasq marker.
# Checks whether VIPs were auto-allocated and written to cluster.conf.
_test_auto_alloc() {
	local test_name="$1"
	local starting_ip="$2"
	local num_masters="${3:-3}"
	local num_workers="${4:-2}"
	local machine_net="${5:-10.0.0.0}"
	local prefix_len="${6:-20}"
	local aba_dns="${7:-1}"          # 1=simulate ABA-managed DNS, 0=external
	local expect_fail="${8:-0}"      # 1=expect abort, 0=expect auto-alloc
	local expect_api="${9:-}"        # expected api_vip (empty = just check non-empty)
	local expect_ing="${10:-}"       # expected ingress_vip
	local preset_api="${11:-}"       # VIP already set before resolve (empty = unset)
	local preset_ing="${12:-}"

	_total=$(( _total + 1 ))

	local cname="autotest$_total"
	local cdir="$_test_tmpdir/$cname"

	[ -d "$cdir" ] && rm -rf "$cdir"

	mkdir -p "$cdir"
	cd "$cdir"
	ln -fs "$ABA_ROOT/templates/Makefile.cluster" Makefile
	ln -fs "$ABA_ROOT/scripts" scripts
	ln -fs "$ABA_ROOT/templates" templates
	ln -fs "$ABA_ROOT/cli" cli
	ln -fs "$ABA_ROOT/aba.conf" "$_test_tmpdir/aba.conf"

	source <(normalize-aba-conf)
	cat > cluster.conf <<-EOF
	cluster_name=$cname
	base_domain=${domain:-example.com}
	api_vip=$preset_api
	ingress_vip=$preset_ing
	starting_ip=$starting_ip
	num_masters=$num_masters
	num_workers=$num_workers
	machine_network=$machine_net
	prefix_length=$prefix_len
	next_hop_address=10.0.15.254
	dns_servers=10.0.1.8
	hostPrefix=23
	mac_prefix=00:50:56:2x:xx:
	master_prefix=master
	worker_prefix=worker
	ssh_key_file=~/.ssh/id_rsa
	image_source=mirror
	ports=ens160
	master_cpu_count=10
	master_mem=20
	worker_cpu_count=5
	worker_mem=10
	data_disk=500
	EOF

	[ -f mirror.conf ] || touch mirror.conf

	# Toggle ABA-managed DNS marker for this test case
	if [ "$aba_dns" = "1" ]; then
		sudo mkdir -p /etc/dnsmasq.d
		if [ -n "$_dns_backup" ] && [ -f "$_dns_backup" ]; then
			sudo cp -p "$_dns_backup" "$_dns_marker"
		else
			sudo touch "$_dns_marker"
		fi
	else
		sudo rm -f "$_dns_marker"
	fi

	local output="" rc=0
	output=$(ABA_ROOT="$ABA_ROOT" scripts/resolve-vips.sh 2>&1) || rc=$?

	cd "$ABA_ROOT"

	if [ "$expect_fail" = "1" ]; then
		if [ "$rc" -ne 0 ]; then
			echo "PASS: $test_name (correctly aborted)"
			_pass=$(( _pass + 1 ))
		else
			echo "FAIL: $test_name — expected abort but passed!"
			_fail=$(( _fail + 1 ))
		fi
	else
		if [ "$rc" -ne 0 ]; then
			# Check if it failed on auto-allocation vs other
			if echo "$output" | grep -qE 'Cannot auto-allocate|Missing DNS record'; then
				echo "FAIL: $test_name — auto-allocation failed: $(echo "$output" | grep -E 'Cannot|Missing' | head -1)"
				_fail=$(( _fail + 1 ))
			else
				echo "PASS: $test_name (auto-alloc OK; failed later — expected)"
				_pass=$(( _pass + 1 ))
			fi
		else
			echo "PASS: $test_name"
			_pass=$(( _pass + 1 ))
		fi

		# Verify the allocated VIPs if expected values given
		if [ -n "$expect_api" ] && [ -f "$cdir/cluster.conf" ]; then
			local got_api got_ing
			got_api=$(grep '^api_vip=' "$cdir/cluster.conf" | head -1 | sed 's/api_vip=//; s/[[:space:]].*//')
			got_ing=$(grep '^ingress_vip=' "$cdir/cluster.conf" | head -1 | sed 's/ingress_vip=//; s/[[:space:]].*//')
			if [ "$got_api" != "$expect_api" ] || [ "$got_ing" != "$expect_ing" ]; then
				echo "  FAIL: expected api=$expect_api ing=$expect_ing, got api=$got_api ing=$got_ing"
				_fail=$(( _fail + 1 ))
				_pass=$(( _pass - 1 ))
			fi
		fi
	fi
}

# --- Auto-alloc "before" (normal case) ---
# starting_ip=10.0.2.100, 5 nodes → api=10.0.2.98, ing=10.0.2.99
_test_auto_alloc "auto-alloc: before starting_ip (normal)" \
	10.0.2.100  3 2  10.0.0.0 20  1  0  10.0.2.98  10.0.2.99

# --- Auto-alloc "before" near bottom but still in subnet ---
# starting_ip=10.0.0.5, 5 nodes → api=10.0.0.3, ing=10.0.0.4 (still in 10.0.0.0/20)
_test_auto_alloc "auto-alloc: before, near bottom of subnet" \
	10.0.0.5  3 2  10.0.0.0 20  1  0  10.0.0.3  10.0.0.4

# --- Auto-alloc "after" fallback (starting_ip at very bottom) ---
# starting_ip=10.0.0.1, 5 nodes → before=9.255.255.255 (out of subnet!)
# fallback: after last node +10 = 10.0.0.1+5+10=10.0.0.16, ing=10.0.0.17
_test_auto_alloc "auto-alloc: fallback to after (starting_ip near bottom)" \
	10.0.0.1  3 2  10.0.0.0 20  1  0  10.0.0.16  10.0.0.17

# --- Auto-alloc "after" fallback (starting_ip=x.x.x.2) ---
# starting_ip=10.0.0.2 → before: api=10.0.0.0 (network addr, <= net_int) → fallback
# after: 10.0.0.2+5+10=10.0.0.17, ing=10.0.0.18
_test_auto_alloc "auto-alloc: fallback to after (starting_ip=.2)" \
	10.0.0.2  3 2  10.0.0.0 20  1  0  10.0.0.17  10.0.0.18

# One VIP already set must stay. Only the empty one is filled.
# starting_ip=10.0.1.201 on 10.0.0.0/20 → candidates api=10.0.1.199 ing=10.0.1.200
_test_auto_alloc "auto-alloc: keep set api_vip, fill ingress only" \
	10.0.1.201  3 2  10.0.0.0 20  1  0  10.0.1.50  10.0.1.200  10.0.1.50

# --- starting_ip list: both rules skip listed node IPs ---
# Nodes .100-.102 and .98-.99: "before" steps down past .99 and .98: api=.96, ing=.97
_test_auto_alloc "auto-alloc list: before skips listed node IPs" \
	10.0.2.100,101,102,10.0.2.98,99  3 2  10.0.0.0 20  1  0  10.0.2.96  10.0.2.97

# Nodes .2-.4 and .17-.18: "before" leaves the subnet, "after" = .2+5+10 = .17
# steps up past .17 and .18: api=.19, ing=.20
_test_auto_alloc "auto-alloc list: after skips listed node IPs" \
	10.0.0.2,3,4,10.0.0.17,18  3 2  10.0.0.0 20  1  0  10.0.0.19  10.0.0.20

# --- No ABA-managed DNS → should abort ---
_test_auto_alloc "auto-alloc: abort when external DNS (no dnsmasq marker)" \
	10.0.2.100  3 2  10.0.0.0 20  0  1

# --- SNO with empty VIPs should NOT auto-allocate (SNO doesn't need VIPs) ---
# Use _test_vip for this since SNO skips VIP checks entirely
# (already covered by existing tests above)

# Restore the real dnsmasq marker content (trap handler also restores on abnormal exit)
_restore_dns_marker

# -----------------------------------------------------------------------
# Summary
# -----------------------------------------------------------------------
echo ""
echo "=== Results: $_pass passed, $_fail failed (of $_total) ==="
echo ""

[ "$_fail" -gt 0 ] && exit 1
exit 0
