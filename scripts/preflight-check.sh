#!/bin/bash -e
# Pre-flight validation: DNS/NTP reachability + IP conflict detection
# Runs from cluster directory before ISO generation.
# Designed for extensibility: platform-specific vSphere and BMC checks can source and extend.

[ -n "${ABA_ROOT:-}" ] || { echo "Always run aba, abatui or make commands. Otherwise set/export ABA_ROOT first" >&2; exit 1; }
source "$ABA_ROOT/scripts/include_all.sh"
aba_debug "Starting: $0 $* in $PWD"

aba_progress "START|ci_preflight"

source <(normalize-aba-conf)
source <(normalize-cluster-conf)
verify-aba-conf || aba_abort "$_ABA_CONF_ERR"
verify-cluster-conf || exit 1

# Error/warning counters (accessible to extensions)
_preflight_warnings=0
_preflight_errors=0

preflight_check_dns() {
	[ ! "$dns_servers" ] && aba_info "No DNS servers configured, skipping DNS check" && return

	local servers
	servers=$(echo "$dns_servers" | tr ',' ' ')
	local total=0
	local failed=0

	for ip in $servers; do
		total=$((total + 1))
		# Self-referencing query — works in air-gapped environments (no internet needed)
		local _dig_err
		if _dig_err=$(dig @"$ip" +time=3 +tries=1 version.bind chaos txt 2>&1 >/dev/null); then
			aba_success "DNS server $ip is reachable"
		else
			aba_warn "DNS server $ip is not reachable"
			aba_debug "dig @$ip failed: $_dig_err"
			failed=$((failed + 1))
			_preflight_warnings=$((_preflight_warnings + 1))
		fi
	done

	# Guard: no tokens produced (e.g. dns_servers was commas/spaces only)
	[ $total -eq 0 ] && aba_info "No valid DNS server entries found, skipping DNS check" && return

	# If ALL DNS servers unreachable, escalate to error
	if [ $failed -eq $total ]; then
		_preflight_errors=$((_preflight_errors + 1))
		# Undo the warnings that were already counted, replace with single error
		_preflight_warnings=$((_preflight_warnings - failed))
		aba_error "All $total DNS server(s) are unreachable!"
	fi

	# Verify cluster DNS can resolve the registry hostname (if mirror-based)
	local _reg_host=""
	if [ -f "${image_source:-mirror}/mirror.conf" ]; then
		_reg_host=$(source <(normalize-mirror-conf) && echo "$reg_host") 2>/dev/null || true
	fi
	if [ -n "$_reg_host" ]; then
		local _resolved=0
		for ip in $servers; do
			local _reg_ip
			_reg_ip=$(dig +short +time=5 +tries=1 "@$ip" "$_reg_host" 2>/dev/null \
				| grep -v '^;;' | grep -Eo '([0-9]{1,3}\.){3}[0-9]{1,3}' | head -1) || true
			if [ -n "$_reg_ip" ]; then
				aba_success "DNS server $ip resolves registry '$_reg_host' -> $_reg_ip"
				_resolved=1
			else
				aba_warn "DNS server $ip cannot resolve registry hostname '$_reg_host'"
				_preflight_warnings=$((_preflight_warnings + 1))
			fi
		done
		if [ "$_resolved" = 0 ]; then
			aba_warn "No cluster DNS server resolved registry '$_reg_host' from this host"
			_preflight_warnings=$((_preflight_warnings + 1))
			# Help the user understand the discrepancy: bastion may resolve
			# the registry via its own DNS/hosts, but cluster nodes won't.
			local _local_ip _bastion_ip
			_local_ip=$(getent hosts "$_reg_host" 2>/dev/null | awk '{print $1}' | head -1) || true
			_bastion_ip=$(hostname -I 2>/dev/null | awk '{print $1}') || true
			if [ -n "$_local_ip" ] && [ -n "$_bastion_ip" ]; then
				aba_info "'$_reg_host' resolves locally (-> $_bastion_ip) but not via cluster DNS ($(echo $servers | tr ' ' ','))"
				if [ -f /etc/dnsmasq.d/aba-upstream.conf ]; then
					# ABA auto-DNS is active — we know bastion runs dnsmasq
					aba_info "ABA auto-DNS (dnsmasq) is active and resolves '$_reg_host' on this host"
					aba_info "To use it, set dns_servers=$_bastion_ip in cluster.conf"
					aba_info "If you intend to use $(echo $servers | tr ' ' ','), add a DNS record for '$_reg_host' there"
				else
					# No auto-DNS — probe whether bastion serves DNS
					local _bastion_dns
					_bastion_dns=$(dig +short +time=2 +tries=1 "@$_bastion_ip" "$_reg_host" 2>/dev/null \
						| grep -Eo '([0-9]{1,3}\.){3}[0-9]{1,3}' | head -1) || true
					if [ -n "$_bastion_dns" ]; then
						aba_info "Bastion runs DNS and resolves '$_reg_host' — set dns_servers=$_bastion_ip in cluster.conf"
					else
						aba_info "Add a DNS record for '$_reg_host' to the cluster DNS server at $(echo $servers | tr ' ' ',')"
					fi
				fi
			fi
		fi
	fi
}

preflight_check_ntp() {
	[ ! "$ntp_servers" ] && aba_info "No NTP servers configured, skipping NTP check" && return

	local servers
	servers=$(echo "$ntp_servers" | tr ',' ' ')
	local total=0
	local failed=0

	# Determine NTP probe method once, before iterating servers
	local ntp_method="udp"
	command -v chronyd >/dev/null 2>&1 && ntp_method="chronyd"

	for host in $servers; do
		total=$((total + 1))
		if [ "$ntp_method" = "chronyd" ]; then
			# chronyd -Q queries without changing system clock, no root needed
			local _chrony_out
			_chrony_out=$(timeout 5 chronyd -Q "server $host iburst" 2>&1) && {
				aba_success "NTP server $host is reachable"
				aba_debug "chronyd -Q $host: $_chrony_out"
			} || {
				aba_warn "NTP server $host is not reachable"
				aba_debug "chronyd -Q $host failed: $_chrony_out"
				failed=$((failed + 1))
				_preflight_warnings=$((_preflight_warnings + 1))
			}
		else
			# Fallback: UDP port check
			local _udp_err
			if _udp_err=$(timeout 3 bash -c "echo >/dev/udp/$host/123" 2>&1); then
				aba_success "NTP server $host is reachable (UDP port 123)"
			else
				aba_warn "NTP server $host is not reachable"
				aba_debug "UDP probe $host:123 failed: $_udp_err"
				failed=$((failed + 1))
				_preflight_warnings=$((_preflight_warnings + 1))
			fi
		fi
	done

	# Guard: no tokens produced (e.g. ntp_servers was commas/spaces only)
	[ $total -eq 0 ] && aba_info "No valid NTP server entries found, skipping NTP check" && return

	# If ALL NTP servers unreachable, escalate to error
	if [ $failed -eq $total ]; then
		_preflight_errors=$((_preflight_errors + 1))
		_preflight_warnings=$((_preflight_warnings - failed))
		aba_error "All $total NTP server(s) are unreachable!"
	fi
}

preflight_check_ip_conflicts() {
	[ ! "$starting_ip" ] && aba_info "No starting_ip configured, skipping IP conflict check" && return
	[ ! "$num_masters" ] && return

	local num_nodes=$((num_masters + ${num_workers:-0}))
	local -a cluster_ips=()

	# Collect VIP addresses (skip for SNO)
	if [ $num_masters -ne 1 ] || [ "${num_workers:-0}" -ne 0 ]; then
		[ "$api_vip" ] && cluster_ips+=("$api_vip")
		[ "$ingress_vip" ] && cluster_ips+=("$ingress_vip")
	fi

	# Collect node IPs: sequential from starting_ip, or each IP of a starting_ip list
	if [[ "$starting_ip" == *,* ]]; then
		local _node_list
		local -a _node_arr
		# verify-cluster-conf has already rejected a bad list
		_node_list=$(expand_starting_ips "$starting_ip" "$num_nodes") || return
		read -ra _node_arr <<< "$_node_list"
		cluster_ips+=("${_node_arr[@]}")
	else
		local current_int
		current_int=$(ip_to_int "$starting_ip")
		for ((i = 0; i < num_nodes; i++)); do
			cluster_ips+=("$(int_to_ip $current_int)")
			current_int=$((current_int + 1))
		done
	fi

	# Get bastion's own IPs to skip them
	local bastion_ips
	bastion_ips=$(hostname -I 2>/dev/null || true)

	# Determine IP conflict detection method: arping (Layer 2, can't be firewalled) preferred over ping (ICMP)
	local ip_check_method="ping"
	if command -v arping >/dev/null 2>&1; then
		ip_check_method="arping"
	fi
	aba_info "Checking IP conflicts using $ip_check_method"

	local conflicts=0
	local arping_rc=0
	local arping_err=""
	for ip in "${cluster_ips[@]}"; do
		# Skip bastion's own IPs
		if echo "$bastion_ips" | grep -qw "$ip" 2>/dev/null; then
			aba_debug "Skipping bastion IP $ip"
			continue
		fi

		if [ "$ip_check_method" = "arping" ]; then
			# arping can't reliably auto-detect the outgoing interface on multi-homed
			# hosts (multiple NICs/VLANs), so use 'ip route get' to determine it.
			local iface=""
			iface=$(ip route get "$ip" 2>/dev/null | grep -oP 'dev \K\S+' | head -1)

			if [ -z "$iface" ]; then
				aba_debug "Could not determine interface for $ip, falling back to ping"
				if ping -c 1 -W 2 "$ip" >/dev/null 2>&1; then
					aba_error "IP conflict: $ip is already in use!"
					_preflight_errors=$((_preflight_errors + 1))
					conflicts=$((conflicts + 1))
				else
					aba_debug "IP $ip is available"
				fi
				continue
			fi

			aba_debug "Using interface $iface for arping $ip"
			arping_err=$(arping -c 1 -w 2 -I "$iface" "$ip" 2>&1 >/dev/null) && arping_rc=0 || arping_rc=$?
			if [ $arping_rc -eq 0 ]; then
				aba_error "IP conflict: $ip is already in use!"
				_preflight_errors=$((_preflight_errors + 1))
				conflicts=$((conflicts + 1))
			elif echo "$arping_err" | grep -qi "permission\|operation not permitted\|setuid\|socket\|invalid option\|device" 2>/dev/null; then
				# arping can fail for reasons other than "no reply" (permissions, missing device);
				# fall back to ping for this and all subsequent IPs
				aba_warn "arping failed ($arping_err), falling back to ping"
				ip_check_method="ping"
				if ping -c 1 -W 2 "$ip" >/dev/null 2>&1; then
					aba_error "IP conflict: $ip is already in use!"
					_preflight_errors=$((_preflight_errors + 1))
					conflicts=$((conflicts + 1))
				else
					aba_debug "IP $ip is available"
				fi
			else
				aba_debug "IP $ip is available"
			fi
		else
			if ping -c 1 -W 2 "$ip" >/dev/null 2>&1; then
				aba_error "IP conflict: $ip is already in use!"
				_preflight_errors=$((_preflight_errors + 1))
				conflicts=$((conflicts + 1))
			else
				aba_debug "IP $ip is available"
			fi
		fi
	done

	if [ $conflicts -eq 0 ]; then
		aba_success "No IP conflicts detected for $num_nodes node(s)"
	fi
}

# Run all platform-agnostic checks
if [ "$verify_conf" = "conf" ] || [ "$verify_conf" = "off" ]; then
	aba_info "verify_conf=$verify_conf: skipping network checks (DNS, NTP, IP conflicts)"
else
	preflight_check_dns
	preflight_check_ntp
	preflight_check_ip_conflicts

	# Hook for platform-specific extensions (vSphere preflight checks)
	if [ "$platform" = "vmw" ] && [ -f "$ABA_ROOT/scripts/preflight-check-vsphere.sh" ]; then
		source "$ABA_ROOT/scripts/preflight-check-vsphere.sh"
		preflight_check_vsphere
	fi

	# Hook for platform-specific bare-metal preflight extensions
	if [ "$platform" = "bm" ] && [ -f "$ABA_ROOT/scripts/preflight-check-bm.sh" ]; then
		source "$ABA_ROOT/scripts/preflight-check-bm.sh"
		preflight_check_bm
	fi
fi

# Summary
if [ $_preflight_errors -gt 0 ]; then
	aba_info "To skip network and vSphere checks, run: aba --verify conf (see aba.conf)"
	aba_progress "FAIL|ci_preflight"
	aba_abort "Pre-flight failed: $_preflight_errors error(s), $_preflight_warnings warning(s)"
fi
if [ $_preflight_warnings -gt 0 ]; then
	aba_warn "Pre-flight completed with $_preflight_warnings warning(s)"
	aba_info "To skip network and vSphere checks, run: aba --verify conf (see aba.conf)"
	sleep 2
fi
aba_success "Pre-flight validation passed"
aba_progress "DONE|ci_preflight"

exit 0
