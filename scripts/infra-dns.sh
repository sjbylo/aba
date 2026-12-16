#!/bin/bash
# infra-dns.sh -- Manage DNS records in ABA's dnsmasq.
#
# Called automatically by:
#   - Makefile.cluster (.infra-dns target) during install → add-cluster
#   - aba.sh delete flow → remove-cluster
#   - Makefile.mirror (.available target) → add-mirror
#   - reg-uninstall.sh → remove-mirror
#
# All commands are no-ops if ABA's dnsmasq marker does not exist.
# This script is NOT intended for direct user invocation.
#
# Usage:
#   scripts/infra-dns.sh add-cluster            (reads cluster.conf from CWD)
#   scripts/infra-dns.sh remove-cluster <name>
#   scripts/infra-dns.sh add-mirror             (reads mirror.conf from CWD)
#   scripts/infra-dns.sh remove-mirror
#   scripts/infra-dns.sh check

set -eo pipefail

[ -n "${ABA_ROOT:-}" ] || { echo "Always run aba, abatui or make commands. Otherwise set/export ABA_ROOT first" >&2; exit 1; }
source "$ABA_ROOT/scripts/include_all.sh"
aba_debug "Starting: $0 $* in $PWD"

# Snippets in /etc/dnsmasq.d are often mode 600, so a non-root read cannot
# see them. One root shell compares and leaves dnsmasq alone when the
# addresses are already the ones we would write.
# $1 path. $2 file body, without a trailing newline.
_infra_dns_apply() {
	local conf="$1"
	local body="$2"
	local result
	aba_tui_sudo_ready
	result=$(printf '%s\n' "$body" | $SUDO bash -c '
		conf=$1
		# mktemp in /tmp is user_tmp_t, and mv keeps that label. dnsmasq cannot
		# read it, so a restart then refuses every lookup. A file created next
		# to the snippet is dnsmasq_etc_t. A leading dot is ignored until rename.
		tmp=$(mktemp "$(dirname "$conf")/.aba-dns.XXXXXX")
		cat > "$tmp"
		if cmp -s "$tmp" "$conf"; then
			rm -f "$tmp"
			printf "%s\n" same
			exit 0
		fi
		mv -f "$tmp" "$conf" || { rm -f "$tmp"; exit 1; }
		systemctl reset-failed dnsmasq >/dev/null 2>&1 || true
		systemctl restart dnsmasq >/dev/null 2>&1 || true
		printf "%s\n" updated
	' _ "$conf")
	if [ "$result" = "same" ]; then
		aba_debug "DNS records already match $conf"
	fi
}

_MARKER="/etc/dnsmasq.d/aba-upstream.conf"

case "${1:-}" in
	add-cluster)
		# Install reaches DNS before install-config.yaml. Keep Generate configs
		# open if resolve-vips was already stamped and did not send START.
		aba_progress "START|ci_config"
		# No-op if ABA doesn't own dnsmasq
		[ -f "$_MARKER" ] || exit 0

		source <(normalize-cluster-conf)

		cluster_name="${cluster_name:-}"
		base_domain="${base_domain:-}"
		[ -z "$cluster_name" ] && aba_abort "infra-dns.sh add-cluster: cluster_name not set in cluster.conf"
		[ -z "$base_domain" ] && aba_abort "infra-dns.sh add-cluster: base_domain not set in cluster.conf"

		# Determine IPs for DNS records.
		# .resolve-vips runs first and fills api_vip/ingress_vip for a multi-node
		# cluster. SNO ignores those fields: both names point at starting_ip.
		# verify-config.sh runs after this script and checks the records.
		if [ "${num_masters:-}" = "1" ] && [ "${num_workers:-0}" = "0" ]; then
			[ -n "${starting_ip:-}" ] || aba_abort "infra-dns.sh add-cluster: starting_ip is not set for single-node cluster."
			api_ip="$starting_ip"
			apps_ip="$starting_ip"
		elif [ "${api_vip:-}" ] && [ "${ingress_vip:-}" ]; then
			api_ip="$api_vip"
			apps_ip="$ingress_vip"
		else
			aba_abort "infra-dns.sh add-cluster: api_vip and ingress_vip not set in cluster.conf." \
				"Set api_vip and ingress_vip in cluster.conf."
		fi

		_conf="/etc/dnsmasq.d/aba-${cluster_name}.${base_domain}.conf"

		_infra_dns_apply "$_conf" "address=/api.${cluster_name}.${base_domain}/${api_ip}
address=/.apps.${cluster_name}.${base_domain}/${apps_ip}"
		systemctl is-active --quiet dnsmasq 2>/dev/null || \
			aba_warn "Failed to restart dnsmasq. Check: systemctl status dnsmasq"
		aba_info "DNS records added for cluster ${cluster_name}.${base_domain} (ABA auto-DNS via dnsmasq, ${_conf})"
		aba_info "  api.${cluster_name}.${base_domain} → ${api_ip}, *.apps.${cluster_name}.${base_domain} → ${apps_ip}"
		;;

	remove-cluster)
		# No-op if ABA doesn't own dnsmasq
		[ -f "$_MARKER" ] || exit 0

		local_name="${2:-}"
		local_domain="${3:-}"
		[ -z "$local_name" ] && exit 0
		[ -z "$local_domain" ] && exit 0

		_conf="/etc/dnsmasq.d/aba-${local_name}.${local_domain}.conf"
		[ -f "$_conf" ] || exit 0

		aba_sudo bash -c "rm -f '$_conf'; systemctl reset-failed dnsmasq 2>/dev/null; systemctl restart dnsmasq || true"
		systemctl is-active --quiet dnsmasq 2>/dev/null || \
			aba_warn "Failed to restart dnsmasq. Check: systemctl status dnsmasq"
		aba_info "DNS records removed for cluster ${local_name}.${local_domain} (ABA auto-DNS via dnsmasq, was ${_conf})"
		;;

	add-mirror)
		# No-op if ABA doesn't own dnsmasq
		[ -f "$_MARKER" ] || exit 0

		source <(normalize-mirror-conf)

		reg_host="${reg_host:-}"
		[ -z "$reg_host" ] && exit 0

		# A-record IP must be reachable from cluster nodes (lab NIC), not the
		# mgmt/default-route NIC. _pick_install_iface prefers next_hop /
		# machine_network; see that helper's header comment in include_all.sh.
		local_iface=$(_pick_install_iface 2>/dev/null || true)
		if [ -n "$local_iface" ]; then
			mirror_ip=$(ip -o -4 addr show dev "$local_iface" 2>/dev/null | awk '{print $4}' | cut -d/ -f1 | head -1)
		fi
		[ -z "${mirror_ip:-}" ] && exit 0

		_conf="/etc/dnsmasq.d/aba-mirror.conf"

		_infra_dns_apply "$_conf" "address=/${reg_host}/${mirror_ip}"
		systemctl is-active --quiet dnsmasq 2>/dev/null || \
			aba_warn "Failed to restart dnsmasq. Check: systemctl status dnsmasq"
		aba_info "DNS record added for mirror registry (ABA auto-DNS via dnsmasq, ${_conf})"
		aba_info "  ${reg_host} → ${mirror_ip}"
		;;

	remove-mirror)
		# No-op if ABA doesn't own dnsmasq
		[ -f "$_MARKER" ] || exit 0

		_conf="/etc/dnsmasq.d/aba-mirror.conf"
		[ -f "$_conf" ] || exit 0

		aba_sudo bash -c "rm -f '$_conf'; systemctl reset-failed dnsmasq 2>/dev/null; systemctl restart dnsmasq || true"
		systemctl is-active --quiet dnsmasq 2>/dev/null || \
			aba_warn "Failed to restart dnsmasq. Check: systemctl status dnsmasq"
		aba_info "DNS record removed for mirror registry (ABA auto-DNS via dnsmasq, was ${_conf})"
		;;

	check)
		# Verify dnsmasq is running (used by preflight)
		[ -f "$_MARKER" ] || exit 0

		if ! systemctl is-active --quiet dnsmasq 2>/dev/null; then
			aba_abort "ABA dnsmasq marker exists but dnsmasq is not running." \
				"Start it: sudo systemctl start dnsmasq" \
				"Or remove ABA DNS: tools/remove-dns.sh"
		fi

		if ! ss -ulnp | grep -q ':53 ' && ! ss -tlnp | grep -q ':53 '; then
			aba_abort "dnsmasq is active but port 53 is not listening." \
				"Check: journalctl -u dnsmasq"
		fi
		;;

	*)
		echo "Usage: $ABA_ROOT/scripts/infra-dns.sh {add-cluster|remove-cluster <name> <domain>|add-mirror|remove-mirror|check}" >&2
		exit 1
		;;
esac
