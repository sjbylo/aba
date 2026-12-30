#!/bin/bash
# =============================================================================
# E2E Test Framework v2 -- Infrastructure Setup
# =============================================================================
# Replaces clone-and-check suite and create_pools orchestration.
# Called by run.sh before test dispatch. Also usable standalone.
#
# Responsibilities:
#   1. Ensure golden VM (template -> golden -> snapshot)
#   2. Clone conN/disN from golden (reuse if exist + SSH works)
#   3. Configure all VMs (network, DNS, firewall, users, etc.)
#   4. Create pool-ready snapshots
#   5. Install ABA on each conN (git clone + ./install)
#
# Reuse-first: only destroys/recreates when explicitly told to.
#
# Usage:
#   setup-infra.sh --pool-list 1,2,3 [-G] [-R]
#   setup-infra.sh --pool-list 2 [--recreate-golden] [--recreate-vms]
#
# Xtrace output goes to logs/setup-infra-trace.log for debugging.
# Terminal shows progress-only stdout.
# =============================================================================

set -u
# Xtrace is enabled below (after --verify early-exit) and redirected to a log
# file via BASH_XTRACEFD so the terminal only sees progress output.
PS4='+ ${BASH_SOURCE##*/}:${LINENO} '

_INFRA_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
_ABA_ROOT="$(cd "$_INFRA_DIR/../.." && pwd)"

# Source libraries
source "$_INFRA_DIR/lib/constants.sh"
source "$_INFRA_DIR/lib/config-helpers.sh"
source "$_INFRA_DIR/lib/vm-ops.sh"
source "$_INFRA_DIR/lib/remote.sh"

# Source config.env
if [ -f "$_INFRA_DIR/config.env" ]; then
	source "$_INFRA_DIR/config.env"
fi

# Source VMware credentials for framework VM operations (always vCenter).
# --vmware-conf override is only for suites/ABA, not for pool management.
_vmconf="$HOME/.vmware.conf"
if [ -f "$_vmconf" ]; then
	set -a; source "$_vmconf"; set +a
else
	echo "ERROR: VMware config not found: $_vmconf" >&2
	exit 1
fi

# A vCenter datacenter or cluster name makes govc vm.info return nothing on
# standalone ESXi, so an existing golden looks missing and gets rebuilt.
_api_type=$(govc about -json 2>/dev/null | python3 -c 'import json,sys; print(json.load(sys.stdin).get("about",{}).get("apiType",""))' 2>/dev/null || true)
if [ "$_api_type" = "HostAgent" ]; then
	unset GOVC_DATACENTER GOVC_CLUSTER
fi

# --- Require govc (fail fast; use ABA ensure_govc when available) ------------
_ensure_govc() {
	if command -v govc >/dev/null; then
		return 0
	fi
	if [ -f "$_ABA_ROOT/scripts/include_all.sh" ]; then
		# shellcheck source=../../scripts/include_all.sh
		export ABA_ROOT="$_ABA_ROOT"
		source "$_ABA_ROOT/scripts/include_all.sh"
		if ensure_govc; then
			return 0
		fi
		echo "ERROR: govc installation failed." >&2
		exit 1
	fi
	echo "ERROR: govc not found. Install govc (e.g. from ABA: ensure_govc) or add it to PATH." >&2
	exit 1
}
_ensure_govc

# =============================================================================
# Reusable VM configuration functions
# =============================================================================

_verify_con_vm() {
	local vm="$1" user="$2"

	local pool_num="${vm#con}"
	local _con_vlan="${VM_CLONE_VLAN_IPS[$vm]%%/*}"
	local _dis_vm="dis${pool_num}"
	local _dis_vlan="${VM_CLONE_VLAN_IPS[$_dis_vm]%%/*}"
	local _domain
	_domain="$(pool_domain "$pool_num")"
	local _con_ip
	_con_ip="$(pool_con_ip "$pool_num")"
	local _ntp="${NTP_SERVER:-10.0.1.8}"
	local _tz="${TIMEZONE:-Asia/Singapore}"
	local _bastion_fp
	_bastion_fp="$(ssh-keygen -l -f ~/.ssh/id_rsa.pub | awk '{print $2}')"

	echo "  [$vm] Verifying ..."
	cat <<-VERIFY | _essh "${user}@${vm}" -- sudo bash
		set -e
		_fail() { printf "  \033[1;31mFAIL: %s\033[0m\n" "\$*"; exit 1; }

		# --- Identity ---
		hostname | grep -q "^${vm}\$" || _fail "hostname \$(hostname) != ${vm}"
		echo "  PASS: hostname ${vm}"

		timedatectl | grep -q "${_tz}" || _fail "timezone not ${_tz}"
		echo "  PASS: timezone ${_tz}"

		# --- Network ---
		ip addr show ens224.10 | grep -q "${_con_vlan}" || _fail "VLAN IP ${_con_vlan} not on ens224.10"
		echo "  PASS: VLAN IP ${_con_vlan} on ens224.10"

		ip route | grep -q "^default.*ens256" || _fail "default route not via ens256"
		echo "  PASS: default route via ens256"

		for _iface in ens192 ens224 ens224.10 ens256; do
			_mtu=\$(ip link show \$_iface | grep -o 'mtu [0-9]*' | awk '{print \$2}')
			[ "\$_mtu" = "1500" ] || _fail "\$_iface MTU is \$_mtu (expected 1500)"
		done
		echo "  PASS: MTU 1500 on all interfaces (incl. ens256)"

		nmcli -g ipv4.ignore-auto-dns connection show ens256 | grep -q yes || _fail "ens256 ignore-auto-dns"
		echo "  PASS: ens256 ignore-auto-dns"

		# --- Firewall / NAT ---
		systemctl is-active --quiet firewalld || _fail "firewalld not active"
		echo "  PASS: firewalld active"

		[ "\$(cat /proc/sys/net/ipv4/ip_forward)" = "1" ] || _fail "ip_forward=0"
		echo "  PASS: ip_forward=1"

		firewall-cmd --query-masquerade > /dev/null || _fail "masquerade not enabled"
		echo "  PASS: masquerade enabled"

		firewall-cmd --list-services | grep -q dns || _fail "dns not in firewall"
		echo "  PASS: firewall dns service"

		# No stale test ports (only pool registry ${POOL_REG_PORT}/tcp and ssh 22/tcp expected)
		_stale=\$(firewall-cmd --list-ports | tr ' ' '\n' | grep -vE '^(${POOL_REG_PORT}/tcp|22/tcp)?\$' || true)
		[ -z "\$_stale" ] || _fail "stale firewall ports: \$_stale"
		echo "  PASS: no stale firewall ports"

		# --- DNS / dnsmasq ---
		systemctl is-active --quiet dnsmasq || _fail "dnsmasq not active"
		echo "  PASS: dnsmasq active"

		dig +short google.com @127.0.0.1 | head -1 | grep -q . || _fail "DNS @127.0.0.1 -> google.com"
		echo "  PASS: DNS @127.0.0.1 -> google.com"

		dig +short google.com @${_con_ip} | head -1 | grep -q . || _fail "DNS @${_con_ip} -> google.com"
		echo "  PASS: DNS @${_con_ip} -> google.com (lab IP)"

		dig +short google.com @${_con_vlan} | head -1 | grep -q . || _fail "DNS @${_con_vlan} -> google.com"
		echo "  PASS: DNS @${_con_vlan} -> google.com (disN path)"

		grep -q "nameserver ${_con_ip}" /etc/resolv.conf || _fail "resolv.conf not ${_con_ip}"
		echo "  PASS: resolv.conf -> ${_con_ip}"

		nmcli -g ipv4.ignore-auto-dns connection show ens192 | grep -q yes || _fail "ens192 ignore-auto-dns not set"
		echo "  PASS: ens192 ignore-auto-dns"

		_nm_dns=\$(nmcli -g ipv4.dns connection show ens192)
		echo "\${_nm_dns}" | grep -q "${_con_ip}" || _fail "ens192 ipv4.dns is \${_nm_dns}, expected ${_con_ip}"
		echo "  PASS: ens192 ipv4.dns -> ${_con_ip}"

		test -f /etc/NetworkManager/conf.d/no-dns.conf || _fail "NM dns=none missing"
		echo "  PASS: NM dns=none"

		# --- Time / NTP server ---
		systemctl is-active --quiet chronyd || _fail "chronyd not active"
		echo "  PASS: chronyd active"

		grep -q "^allow 10.0.0.0/20" /etc/chrony.conf || _fail "chrony.conf missing allow 10.0.0.0/20"
		echo "  PASS: chrony.conf allows 10.0.0.0/20"

		firewall-cmd --query-service=ntp > /dev/null || _fail "NTP service not in firewall"
		echo "  PASS: firewall NTP service open"

		for _try in 1 2 3 4 5; do
			ping -c 1 -W 3 ${_ntp} > /dev/null && break
			[ "\$_try" -eq 5 ] && _fail "NTP server ${_ntp} unreachable"
			sleep 5
		done
		echo "  PASS: NTP server ${_ntp} reachable"

		# --- SSH keys ---
		grep -q "^ClientAliveInterval" /etc/ssh/sshd_config || _fail "sshd ClientAliveInterval"
		echo "  PASS: sshd ClientAliveInterval"

		test -f /home/${user}/.ssh/id_rsa || _fail "${user} SSH private key missing"
		test -f /home/${user}/.ssh/id_rsa.pub || _fail "${user} SSH public key missing"
		test -f /home/${user}/.ssh/authorized_keys || _fail "${user} authorized_keys missing"
		echo "  PASS: ${user} SSH keypair + authorized_keys"

		test -f /root/.ssh/id_rsa || _fail "root SSH private key missing"
		test -f /root/.ssh/id_rsa.pub || _fail "root SSH public key missing"
		test -f /root/.ssh/authorized_keys || _fail "root authorized_keys missing"
		echo "  PASS: root SSH keypair + authorized_keys"

		# Root and user must share the same keypair
		_root_fp=\$(ssh-keygen -l -f /root/.ssh/id_rsa.pub | awk '{print \$2}')
		_user_fp=\$(ssh-keygen -l -f /home/${user}/.ssh/id_rsa.pub | awk '{print \$2}')
		[ "\$_root_fp" = "\$_user_fp" ] || _fail "root and ${user} have different SSH keys (root=\$_root_fp ${user}=\$_user_fp)"
		echo "  PASS: root and ${user} share same SSH key"

		# Keys must originate from bastion (not a self-generated golden VM key)
		[ "\$_root_fp" = "${_bastion_fp}" ] || _fail "VM key (\$_root_fp) != bastion key (${_bastion_fp})"
		echo "  PASS: SSH key matches bastion"

		# Verify self-SSH works for both users
		_who=\$(sudo -u ${user} ssh -o BatchMode=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null ${user}@localhost whoami < /dev/null) && [ "\$_who" = "${user}" ] || _fail "${user} self-SSH failed (got: \$_who)"
		echo "  PASS: ${user} self-SSH"

		_who=\$(ssh -o BatchMode=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null root@localhost whoami < /dev/null) && [ "\$_who" = "root" ] || _fail "root self-SSH failed (got: \$_who)"
		echo "  PASS: root self-SSH"

		# --- Users / environment ---
		id testy >/dev/null || _fail "testy user missing"
		echo "  PASS: testy user exists"

		sudo -u testy sudo -n whoami | grep -q root || _fail "testy cannot sudo"
		echo "  PASS: testy sudo"

		test -f /home/${user}/.ssh/testy_rsa || _fail "testy_rsa key missing"
		echo "  PASS: testy_rsa key"

		sudo -u ${user} ssh -i /home/${user}/.ssh/testy_rsa -o BatchMode=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null testy@localhost whoami < /dev/null 2>&1 | grep -q testy || _fail "testy SSH (local) failed"
		echo "  PASS: testy SSH (local)"

		grep -q "ABA_TESTING=1" /etc/environment || _fail "ABA_TESTING not set"
		echo "  PASS: ABA_TESTING=1"

		# --- Installed software ---
		test -x /home/${user}/bin/aba || _fail "aba not installed"
		echo "  PASS: aba installed"

		test -d /home/${user}/aba || _fail "~/aba not present"
		echo "  PASS: ~/aba exists"

		command -v rsync > /dev/null || _fail "rsync not installed"
		echo "  PASS: rsync installed"

		# --- Files ---
		test -s /home/${user}/.vmware.conf || _fail "vmware.conf missing"
		echo "  PASS: vmware.conf"
		test -s /root/.vmware.conf || _fail "root vmware.conf missing"
		echo "  PASS: root vmware.conf"
		if test -s /home/${user}/.kvm.conf; then
			echo "  PASS: kvm.conf"
			test -s /root/.kvm.conf || echo "  WARN: root kvm.conf missing"
		else
			echo "  SKIP: kvm.conf (not deployed)"
		fi

		test -f /home/${user}/.pull-secret.json || _fail "pull-secret missing (${user})"
		echo "  PASS: pull-secret (${user})"
		test -f /root/.pull-secret.json || _fail "pull-secret missing (root)"
		echo "  PASS: pull-secret (root)"

		test -f /home/${user}/.proxy-set.sh || _fail "proxy-set.sh missing (${user})"
		test -f /home/${user}/.proxy-unset.sh || _fail "proxy-unset.sh missing (${user})"
		echo "  PASS: proxy scripts (${user})"
		test -f /root/.proxy-set.sh || _fail "proxy-set.sh missing (root)"
		test -f /root/.proxy-unset.sh || _fail "proxy-unset.sh missing (root)"
		echo "  PASS: proxy scripts (root)"

		# --- Disk space ---
		_root_pct=\$(df / --output=pcent | tail -1 | tr -d ' %')
		[ "\$_root_pct" -lt 80 ] || _fail "/ is \${_root_pct}% full (>80% threshold)"
		echo "  PASS: / disk usage \${_root_pct}%"

		# --- Podman clean ---
		# Pool registry runs as ${user} with images, containers, and port ${POOL_REG_PORT}
		if [ -d $POOL_REG_DIR ]; then
			echo "  SKIP: podman/port checks for ${user} (pool registry present)"
		else
			! sudo -u ${user} podman ps -q | grep -q . || _fail "running containers (${user})"
			echo "  PASS: no running containers (${user})"
			# Connection refused (exit 1) is the only free port. Same connect
			# as e2e_cmd_port_open: ss misses a netavark publish.
			_prc=0
			$(e2e_cmd_port_open "${POOL_REG_PORT}") || _prc=\$?
			[ "\$_prc" -eq 1 ] || _fail "port ${POOL_REG_PORT} in use"
			echo "  PASS: port ${POOL_REG_PORT} free"
		fi
		! podman ps -q | grep -q . || _fail "running containers (root)"
		echo "  PASS: no running containers (root)"

		echo "  [$vm] All checks PASSED"
	VERIFY
}

_configure_con_vm() {
	local vm="$1" user="$2"

	_vm_annotate "$vm" "Configuring: network and firewall"
	_vm_wait_ssh "$vm" "$user"
	_vm_setup_ssh_keys "$vm" "$user"
	_vm_setup_network "$vm" "$user" "$vm"
	_vm_setup_firewall "$vm" "$user"
	_vm_setup_dnsmasq "$vm" "$user" "$vm"
	_vm_annotate "$vm" "Configuring: dnf update"
	local _update_rc=0
	_vm_dnf_update_pool "$vm" "$user" || _update_rc=$?
	[ "$_update_rc" -eq 1 ] && return 1
	[ "$_update_rc" -eq 0 ] && _vm_wait_ssh "$vm" "$user"
	_vm_annotate "$vm" "Configuring: cleanup and ABA install"
	_vm_cleanup_caches "$vm" "$user"
	_vm_cleanup_podman "$vm" "$user"
	_vm_cleanup_home "$vm" "$user"
	_vm_setup_vmware_conf "$vm" "$user"
	_vm_setup_kvm_conf "$vm" "$user"
	_vm_deploy_pull_secret "$vm" "$user"
	_vm_create_test_user "$vm" "$user"
	_vm_set_aba_testing "$vm" "$user"
	_vm_install_aba "$vm" "$user"

	_vm_annotate "$vm" "Verifying"
	_verify_con_vm "$vm" "$user"

	_vm_annotate "$vm" "Configured -- awaiting pool-ready snapshot"
	echo "  $vm configured."
}

_configure_dis_vm() {
	local vm="$1" user="$2" con_vm="$3"

	_vm_annotate "$vm" "Configuring: dnf update (direct internet)"
	_vm_wait_ssh "$vm" "$user"

	local _update_rc=0
	_vm_dnf_update_pool "$vm" "$user" || _update_rc=$?
	[ "$_update_rc" -eq 1 ] && return 1
	[ "$_update_rc" -eq 0 ] && _vm_wait_ssh "$vm" "$user"

	_vm_annotate "$vm" "Configuring: network (switching to VLAN)"
	_vm_setup_network "$vm" "$user" "$vm"
	_vm_setup_firewall "$vm" "$user"

	echo "  [$vm] Waiting for internet via $con_vm NAT ..."
	local waited=0
	while ! _essh "${user}@${vm}" -- "ping -c1 -W3 8.8.8.8" >/dev/null; do
		sleep 5
		waited=$(( waited + 5 ))
		if [ $waited -ge 300 ]; then
			echo "  [$vm] ERROR: No internet after ${waited}s (is $con_vm NAT/dnsmasq up?)" >&2
			return 1
		fi
	done
	[ "$waited" -gt 0 ] && echo "  [$vm] Internet reachable (waited ${waited}s)"

	_vm_annotate "$vm" "Configuring: cleanup and air-gap setup"
	_vm_cleanup_caches "$vm" "$user"
	_vm_cleanup_podman "$vm" "$user"
	_vm_cleanup_home "$vm" "$user"
	_vm_setup_vmware_conf "$vm" "$user"
	_vm_setup_kvm_conf "$vm" "$user"
	_vm_remove_pull_secret "$vm" "$user"
	_vm_disable_proxy_autoload "$vm" "$user"
	_vm_create_test_user "$vm" "$user"
	_vm_set_aba_testing "$vm" "$user"
	_vm_disconnect_internet "$vm" "$user"

	_vm_annotate "$vm" "Verifying: NTP sync"
	echo "  [$vm] Verifying NTP sync (server: ${NTP_SERVER:-10.0.1.8}) ..."
	local _ntp_synced=0
	for ((_ntp=0; _ntp<20; _ntp++)); do
		if _essh "${user}@${vm}" -- "chronyc sources" | grep "^\^\*.*${NTP_SERVER:-10.0.1.8}"; then
			echo "  [$vm] NTP synced to ${NTP_SERVER:-10.0.1.8}."
			_ntp_synced=1
			break
		fi
		sleep 5
	done
	if [ "$_ntp_synced" -eq 0 ]; then
		echo "  [$vm] ERROR: NTP failed to sync to ${NTP_SERVER:-10.0.1.8} after 100s" >&2
		return 1
	fi

	_vm_annotate "$vm" "Verifying"
	_verify_dis_vm "$vm" "$user" "$con_vm"

	_vm_annotate "$vm" "Configured -- awaiting pool-ready snapshot"
	echo "  $vm configured."
}

_verify_dis_vm() {
	local vm="$1" user="$2" con_vm="$3"

	local pool_num="${vm#dis}"
	local _dis_vlan="${VM_CLONE_VLAN_IPS[$vm]%%/*}"
	local _con_vlan="${VM_CLONE_VLAN_IPS[$con_vm]%%/*}"
	local _domain
	_domain="$(pool_domain "$pool_num")"
	local _con_lab_ip
	_con_lab_ip="$(pool_con_ip "$pool_num")"
	local _ntp="${NTP_SERVER:-10.0.1.8}"
	local _base_domain="${VM_BASE_DOMAIN:-example.com}"
	local _tz="${TIMEZONE:-Asia/Singapore}"
	local _dis_lab_ip
	_dis_lab_ip="$(pool_dis_ip "$pool_num")"
	local _bastion_fp
	_bastion_fp="$(ssh-keygen -l -f ~/.ssh/id_rsa.pub | awk '{print $2}')"

	echo "  [$vm] Verifying ..."
	cat <<-VERIFY | _essh "${user}@${vm}" -- sudo bash
		set -e
		_fail() { printf "  \033[1;31mFAIL: %s\033[0m\n" "\$*"; exit 1; }

		# --- Identity ---
		hostname | grep -q "^${vm}\$" || _fail "hostname \$(hostname) != ${vm}"
		echo "  PASS: hostname ${vm}"

		timedatectl | grep -q "${_tz}" || _fail "timezone not ${_tz}"
		echo "  PASS: timezone ${_tz}"

		# --- Network (disconnected) ---
		ip addr show ens224.10 | grep -q "${_dis_vlan}" || _fail "VLAN IP ${_dis_vlan} not on ens224.10"
		echo "  PASS: VLAN IP ${_dis_vlan} on ens224.10"

		! ping -c 1 -W 3 8.8.8.8 >/dev/null || _fail "internet still reachable (should be air-gapped)"
		echo "  PASS: no internet (disconnected)"

		for _iface in ens192 ens224 ens224.10 ens256; do
			_mtu=\$(ip link show \$_iface | grep -o 'mtu [0-9]*' | awk '{print \$2}')
			[ "\$_mtu" = "1500" ] || _fail "\$_iface MTU is \$_mtu (expected 1500)"
		done
		echo "  PASS: MTU 1500 on all interfaces (incl. ens256)"

		# --- VLAN connectivity ---
		_vlan_ok=0
		for _try in \$(seq 1 40); do
			if ping -c 1 -W 3 ${_con_vlan} >/dev/null; then _vlan_ok=1; break; fi
			sleep 3
		done
		[ "\$_vlan_ok" -eq 1 ] || _fail "cannot ping con VLAN ${_con_vlan} after 120s"
		echo "  PASS: VLAN ping to ${con_vm} (${_con_vlan})"

		# --- Firewall / NAT ---
		systemctl is-active --quiet firewalld || _fail "firewalld not active"
		echo "  PASS: firewalld active"

		[ "\$(cat /proc/sys/net/ipv4/ip_forward)" = "1" ] || _fail "ip_forward=0"
		echo "  PASS: ip_forward=1"

		firewall-cmd --query-masquerade > /dev/null || _fail "masquerade not enabled"
		echo "  PASS: masquerade enabled"

		# No test ports should be present on disN at baseline (keep 22/tcp if present)
		_stale=\$(firewall-cmd --list-ports | tr ' ' '\n' | grep -vE '^(22/tcp)?\$' || true)
		[ -z "\$_stale" ] || _fail "stale firewall ports: \$_stale"
		echo "  PASS: no stale firewall ports"

		# --- DNS resolution ---
		grep -q "nameserver ${_con_vlan}" /etc/resolv.conf || _fail "resolv.conf not ${_con_vlan}"
		echo "  PASS: resolv.conf -> ${_con_vlan}"

		test -f /etc/NetworkManager/conf.d/no-dns.conf || _fail "NM dns=none missing"
		echo "  PASS: NM dns=none"

		for _try in 1 2 3 4 5; do
			getent hosts ${con_vm}.${_base_domain} | grep -q "${_con_lab_ip}" && break
			[ "\$_try" -eq 5 ] && _fail "cannot resolve ${con_vm}.${_base_domain} -> ${_con_lab_ip}"
			sleep 5
		done
		echo "  PASS: DNS ${con_vm}.${_base_domain} -> ${_con_lab_ip}"

		for _try in 1 2 3 4 5; do
			getent hosts ${vm}.${_base_domain} | grep -q "${_dis_lab_ip}" && break
			[ "\$_try" -eq 5 ] && _fail "cannot resolve ${vm}.${_base_domain} -> ${_dis_lab_ip}"
			sleep 5
		done
		echo "  PASS: DNS ${vm}.${_base_domain} -> ${_dis_lab_ip}"

		# --- Lab connectivity ---
		for _try in 1 2 3 4 5; do
			ping -c 1 -W 3 ${_ntp} > /dev/null && break
			[ "\$_try" -eq 5 ] && _fail "lab server ${_ntp} unreachable via ens192"
			sleep 5
		done
		echo "  PASS: lab server ${_ntp} reachable"

		# --- Time / NTP server ---
		systemctl is-active --quiet chronyd || _fail "chronyd not active"
		echo "  PASS: chronyd active"

		grep -q "^allow 10.0.0.0/20" /etc/chrony.conf || _fail "chrony.conf missing allow 10.0.0.0/20"
		echo "  PASS: chrony.conf allows 10.0.0.0/20"

		firewall-cmd --query-service=ntp > /dev/null || _fail "NTP service not in firewall"
		echo "  PASS: firewall NTP service open"

		# --- SSH keys ---
		grep -q "^ClientAliveInterval" /etc/ssh/sshd_config || _fail "sshd ClientAliveInterval"
		echo "  PASS: sshd ClientAliveInterval"

		test -f /home/${user}/.ssh/id_rsa || _fail "${user} SSH private key missing"
		test -f /home/${user}/.ssh/id_rsa.pub || _fail "${user} SSH public key missing"
		test -f /home/${user}/.ssh/authorized_keys || _fail "${user} authorized_keys missing"
		echo "  PASS: ${user} SSH keypair + authorized_keys"

		test -f /root/.ssh/id_rsa || _fail "root SSH private key missing"
		test -f /root/.ssh/id_rsa.pub || _fail "root SSH public key missing"
		test -f /root/.ssh/authorized_keys || _fail "root authorized_keys missing"
		echo "  PASS: root SSH keypair + authorized_keys"

		# Root and user must share the same keypair
		_root_fp=\$(ssh-keygen -l -f /root/.ssh/id_rsa.pub | awk '{print \$2}')
		_user_fp=\$(ssh-keygen -l -f /home/${user}/.ssh/id_rsa.pub | awk '{print \$2}')
		[ "\$_root_fp" = "\$_user_fp" ] || _fail "root and ${user} have different SSH keys (root=\$_root_fp ${user}=\$_user_fp)"
		echo "  PASS: root and ${user} share same SSH key"

		# Keys must originate from bastion (not a self-generated golden VM key)
		[ "\$_root_fp" = "${_bastion_fp}" ] || _fail "VM key (\$_root_fp) != bastion key (${_bastion_fp})"
		echo "  PASS: SSH key matches bastion"

		# Verify self-SSH works for both users
		_who=\$(sudo -u ${user} ssh -o BatchMode=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null ${user}@localhost whoami < /dev/null) && [ "\$_who" = "${user}" ] || _fail "${user} self-SSH failed (got: \$_who)"
		echo "  PASS: ${user} self-SSH"

		_who=\$(ssh -o BatchMode=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null root@localhost whoami < /dev/null) && [ "\$_who" = "root" ] || _fail "root self-SSH failed (got: \$_who)"
		echo "  PASS: root self-SSH"

		# --- VLAN SSH connectivity (dis -> con, proves cross-VM SSH works) ---
		sudo -u ${user} ssh -o BatchMode=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null ${user}@${_con_vlan} hostname < /dev/null 2>&1 | grep -q "${con_vm}" || _fail "${user}@${vm} -> ${user}@${con_vm} SSH via VLAN failed"
		echo "  PASS: ${user}@${vm} -> ${user}@${con_vm} SSH via VLAN"

		ssh -o BatchMode=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null root@${_con_vlan} hostname < /dev/null 2>&1 | grep -q "${con_vm}" || _fail "root@${vm} -> root@${con_vm} SSH via VLAN failed"
		echo "  PASS: root@${vm} -> root@${con_vm} SSH via VLAN"

		# --- Users / environment ---
		id testy >/dev/null || _fail "testy user missing"
		echo "  PASS: testy user exists"

		sudo -u testy sudo -n whoami | grep -q root || _fail "testy cannot sudo"
		echo "  PASS: testy sudo"

		test -f /home/${user}/.ssh/testy_rsa || _fail "testy_rsa key missing"
		echo "  PASS: testy_rsa key"

		sudo -u ${user} ssh -i /home/${user}/.ssh/testy_rsa -o BatchMode=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null testy@localhost whoami < /dev/null 2>&1 | grep -q testy || _fail "testy SSH (local) failed"
		echo "  PASS: testy SSH (local)"

		grep -q "ABA_TESTING=1" /etc/environment || _fail "ABA_TESTING not set"
		echo "  PASS: ABA_TESTING=1"

		# --- Files ---
		test -s /home/${user}/.vmware.conf || _fail "vmware.conf missing"
		echo "  PASS: vmware.conf"
		test -s /root/.vmware.conf || _fail "root vmware.conf missing"
		echo "  PASS: root vmware.conf"
		if test -s /home/${user}/.kvm.conf; then
			echo "  PASS: kvm.conf"
			test -s /root/.kvm.conf || echo "  WARN: root kvm.conf missing"
		else
			echo "  SKIP: kvm.conf (not deployed)"
		fi

		! test -f /home/${user}/.pull-secret.json || _fail "pull-secret still exists on disN"
		echo "  PASS: pull-secret removed"

		! grep -q "^source.*proxy-set" /home/${user}/.bashrc || _fail "proxy still in .bashrc"
		echo "  PASS: proxy disabled"

		# disN should NOT have ABA pre-installed (suites transfer it)
		! test -d /home/${user}/aba/.git || _fail "~/aba repo exists on disN (should be clean)"
		echo "  PASS: no pre-installed ABA repo"

		command -v rsync > /dev/null || _fail "rsync not installed"
		echo "  PASS: rsync installed"

		# --- Disk space ---
		_root_pct=\$(df / --output=pcent | tail -1 | tr -d ' %')
		[ "\$_root_pct" -lt 80 ] || _fail "/ is \${_root_pct}% full (>80% threshold)"
		echo "  PASS: / disk usage \${_root_pct}%"

		# --- No running containers ---
		! podman ps -q | grep -q . || _fail "running containers (root)"
		echo "  PASS: no running containers (root)"
		! sudo -u ${user} podman ps -q | grep -q . || _fail "running containers (${user})"
		echo "  PASS: no running containers (${user})"

		# --- No service on registry port ---
		# Connection refused (exit 1) is the only free port. Same connect
		# as e2e_cmd_port_open: ss misses a netavark publish.
		_prc=0
		$(e2e_cmd_port_open 8443) || _prc=\$?
		[ "\$_prc" -eq 1 ] || _fail "port 8443 in use"
		echo "  PASS: port 8443 free"

		echo "  [$vm] All checks PASSED"
	VERIFY
}

# =============================================================================
# Normal flow: parse arguments
# =============================================================================

_POOL_LIST_CSV=""
_RECREATE_GOLDEN=""
_RECREATE_VMS=""
_VERIFY_ONLY=""
_YES=""
_POOLS_FILE="$_INFRA_DIR/pools.conf"

while [ $# -gt 0 ]; do
	case "$1" in
		--pool-list)          _POOL_LIST_CSV="$2"; shift 2 ;;
		-G|--recreate-golden) _RECREATE_GOLDEN=1; shift ;;
		-R|--recreate-vms)    _RECREATE_VMS=1; shift ;;
		--verify)             _VERIFY_ONLY=1; shift ;;
		-y|--yes)             _YES=1; shift ;;
		--pools-file)         _POOLS_FILE="$2"; shift 2 ;;
		*) echo "setup-infra.sh: unknown flag: $1" >&2; exit 1 ;;
	esac
done

# Build pool array from --pool-list (comma-separated, e.g. "1,3,4" or "2")
if [ -n "$_POOL_LIST_CSV" ]; then
	IFS=',' read -ra _POOL_ARRAY <<< "$_POOL_LIST_CSV"
else
	_POOL_ARRAY=(1)
fi

_confirm() {
	local msg="$1"
	if [ -n "$_YES" ]; then
		echo "$msg Y (auto)"
		return 0
	fi
	echo -n "$msg " > /dev/tty
	read -r answer < /dev/tty
	case "${answer:-Y}" in
		[Yy]*) return 0 ;;
		*) return 1 ;;
	esac
}

# --- Parse per-pool overrides from pools.conf --------------------------------

declare -A _pool_datastores=()
declare -A _pool_folders=()

if [ -f "$_POOLS_FILE" ]; then
	while IFS= read -r _line; do
		[[ "$_line" =~ ^[[:space:]]*# ]] && continue
		[[ -z "${_line// }" ]] && continue
		local_pnum="" ; local_pds="" ; local_pfolder=""
		for _token in $_line; do
			case "$_token" in
				POOL_NUM=*)     local_pnum="${_token#POOL_NUM=}" ;;
				VM_DATASTORE=*) local_pds="${_token#VM_DATASTORE=}" ;;
				VC_FOLDER=*)    local_pfolder="${_token#VC_FOLDER=}" ;;
			esac
		done
		if [ -n "$local_pnum" ]; then
			[ -n "$local_pds" ] && _pool_datastores[$local_pnum]="$local_pds"
			[ -n "$local_pfolder" ] && _pool_folders[$local_pnum]="$local_pfolder"
		fi
	done < "$_POOLS_FILE"
fi

# --- Derived variables -------------------------------------------------------

_RHEL_VER="${INT_BASTION_RHEL_VER:-rhel8}"
_VM_TEMPLATE="${VM_TEMPLATES[$_RHEL_VER]:-aba-e2e-template-$_RHEL_VER}"
_GOLDEN_NAME="aba-e2e-golden-${_RHEL_VER}"
_BASE_FOLDER="${VC_FOLDER:-/Datacenter/vm/aba-e2e}"
# Golden VM always goes under aba-e2e/golden (even when VC_FOLDER is e.g. abatesting for pools)
_VC_PARENT="${_BASE_FOLDER%/*}"
_GOLDEN_FOLDER="${_VC_PARENT}/aba-e2e/golden"
# On standalone ESXi, folder paths are flat (/ha-datacenter/vm/) and folder.create is unsupported.
_IS_ESXI=""
if _is_esxi; then
	_IS_ESXI=1
	_GOLDEN_FOLDER=""
fi
_SNAPSHOT_NAME="pool-ready"
_LOG_DIR="$_INFRA_DIR/logs"

mkdir -p "$_LOG_DIR"

# Kill all background children on exit/signal (prevents orphan setup-infra.sh
# subshells and their SSH sessions from running after run.sh is killed).
_cleanup_children() {
	local _pids
	_pids=$(jobs -p) || true
	if [ -n "$_pids" ]; then
		kill $_pids || true
		wait || true
	fi
}

# The golden VM is only needed while it is built and while pool VMs are
# cloned from it. A build that stops before the snapshot step used to leave
# aba-e2e-golden-* powered on. Shut it off when this script is finished.
_golden_power_off() {
	local _wait="${1:-0}"
	local _state _tries

	[ -n "${_GOLDEN_NAME:-}" ] || return 0
	vm_exists "$_GOLDEN_NAME" || return 0
	_tries=0
	while true; do
		_state=$(govc vm.info "$_GOLDEN_NAME" 2>/dev/null | awk '/Power state:/{print $NF; exit}') || true
		[ "$_state" = "poweredOff" ] && return 0
		if [ "$_tries" -ge "$_wait" ]; then
			break
		fi
		sleep 2
		_tries=$(( _tries + 1 ))
	done
	echo "  Powering off $_GOLDEN_NAME ..."
	govc vm.power -off "$_GOLDEN_NAME" || true
}

_golden_uuid() {
	govc vm.info -json "$_GOLDEN_NAME" 2>/dev/null | python3 -c 'import json,sys; print(json.load(sys.stdin)["virtualMachines"][0]["config"]["uuid"])'
}

_on_exit() {
	_cleanup_children
	# Only the process that powered this golden on may shut it off. A failed
	# pool configure used to power off a newer golden of the same name.
	if [ -n "${_GOLDEN_UUID:-}" ]; then
		local _now
		_now=$(_golden_uuid) || _now=""
		if [ -n "$_now" ] && [ "$_now" = "$_GOLDEN_UUID" ]; then
			_golden_power_off
		fi
	fi
}
trap '_cleanup_children' INT TERM HUP
trap '_on_exit' EXIT

# =============================================================================
# --verify: run post-config checks on all pools, skip infra setup
# =============================================================================

if [ -n "$_VERIFY_ONLY" ]; then
	echo ""
	echo "=== Verifying pool(s) ${_POOL_ARRAY[*]} ==="
	declare -a _ver_pids=() _ver_labels=() _ver_logs=()
	_ver_failed=0

	for i in "${_POOL_ARRAY[@]}"; do
		user="$VM_DEFAULT_USER"
		con_vm="con${i}"
		dis_vm="dis${i}"

		con_log="$_LOG_DIR/verify-${con_vm}.log"
		dis_log="$_LOG_DIR/verify-${dis_vm}.log"

		(
			set -e
			_verify_con_vm "$con_vm" "$user"
		) > "$con_log" 2>&1 &
		_ver_pids+=($!)
		_ver_labels+=("$con_vm")
		_ver_logs+=("$con_log")

		(
			set -e
			_verify_dis_vm "$dis_vm" "$user" "$con_vm"
		) > "$dis_log" 2>&1 &
		_ver_pids+=($!)
		_ver_labels+=("$dis_vm")
		_ver_logs+=("$dis_log")
	done

	# Print each VM's results as soon as it completes; track per-VM status
	declare -a _ver_results=()
	for idx in "${!_ver_pids[@]}"; do
		if wait "${_ver_pids[$idx]}"; then
			_ver_results+=("OK")
			echo ""
			echo "  --- ${_ver_labels[$idx]}: OK ---"
		else
			_ver_results+=("FAILED")
			_ver_failed=1
			echo ""
			printf "  --- ${_ver_labels[$idx]}: \033[1;31mFAILED\033[0m ---\n"
		fi
		cat "${_ver_logs[$idx]}"
	done

	# Summary table with failure reasons
	echo ""
	echo "=== Summary ==="
	for idx in "${!_ver_pids[@]}"; do
		if [ "${_ver_results[$idx]}" = "OK" ]; then
			printf "  %-12s OK\n" "${_ver_labels[$idx]}"
		else
			_reasons=$(sed 's/\x1b\[[0-9;]*m//g' "${_ver_logs[$idx]}" | grep -oP 'FAIL: \K.*' | paste -sd ', ' -)
			printf "  %-12s \033[1;31mFAILED\033[0m  %s\n" "${_ver_labels[$idx]}" "$_reasons"
		fi
	done
	echo ""

	if [ "$_ver_failed" -ne 0 ]; then
		printf "\033[1;31mFATAL: Verification failed on one or more pools\033[0m\n" >&2
		exit 1
	fi
	echo "=== All pools verified OK ==="
	exit 0
fi

# Redirect xtrace to a log file for debugging (terminal shows progress only).
# BASH_XTRACEFD sends only xtrace to fd 3; stderr stays on terminal for errors.
_TRACE_LOG="$_LOG_DIR/setup-infra-trace.log"
exec 3>>"$_TRACE_LOG"
BASH_XTRACEFD=3
set -x

echo ""
echo "=== E2E Infrastructure Setup ==="
echo "  Pools: ${_POOL_ARRAY[*]}"
echo "  RHEL: $_RHEL_VER"
echo "  Golden: $_GOLDEN_NAME"
echo "  Template: $_VM_TEMPLATE"
echo "  Base folder: $_BASE_FOLDER"
echo "  Golden folder: $_GOLDEN_FOLDER"
echo ""

# =============================================================================
# Phase 0: Golden VM
# =============================================================================

_prepare_golden() {
	local snapshot_name="golden-ready"

	echo "=== Phase 0: Preparing golden VM ($_GOLDEN_NAME) ==="

	if [ -n "$_RECREATE_GOLDEN" ]; then
		echo "  -G/--recreate-golden: destroying existing golden VM ..."
		if vm_exists "$_GOLDEN_NAME"; then
			govc vm.power -off "$_GOLDEN_NAME" || true
			govc vm.destroy "$_GOLDEN_NAME"
		fi
	fi

	if vm_exists "$_GOLDEN_NAME"; then
		if govc snapshot.tree -vm "$_GOLDEN_NAME" 2>&1 | grep -q "$snapshot_name"; then
			echo "  Golden VM exists with '$snapshot_name' snapshot -- reusing."
			echo "  (Use -G/--recreate-golden to force rebuild)"
			echo "=== Phase 0 complete ==="
			return 0
		fi
		echo ""
		echo "  Golden VM '$_GOLDEN_NAME' exists but has no '$snapshot_name' snapshot."
		echo "  A previous golden build likely did not complete successfully."
		echo ""
		if _confirm "  Destroy and rebuild from template? (Y/n)"; then
			echo "  Destroying golden VM ..."
			govc vm.power -off "$_GOLDEN_NAME" || true
			govc vm.destroy "$_GOLDEN_NAME"
		else
			echo "  Aborted." >&2
			return 1
		fi
	fi

	echo "  Cloning from template: $_VM_TEMPLATE ..."

	if [ -z "$_IS_ESXI" ]; then
		govc folder.create "${_VC_PARENT}/aba-e2e" || true
		govc folder.create "$_GOLDEN_FOLDER" || true
	fi
	clone_vm "$_VM_TEMPLATE" "$_GOLDEN_NAME" "$_GOLDEN_FOLDER" "" "no" || return 1
	_vm_ensure_3nics "$_GOLDEN_NAME" || return 1
	echo "  Powering on clone '$_GOLDEN_NAME' ..."
	govc vm.power -on "$_GOLDEN_NAME" || true
	_GOLDEN_UUID=$(_golden_uuid) || _GOLDEN_UUID=""
	sleep "${VM_BOOT_DELAY:-8}"
	_vm_annotate "$_GOLDEN_NAME" "Cloned from $_VM_TEMPLATE -- booting"

	local ip
	ip=$(govc vm.ip -wait 5m "$_GOLDEN_NAME") || return 1
	echo "  Golden VM IP: $ip"

	local user="$VM_DEFAULT_USER"
	_vm_wait_ssh "$ip" "$user" || return 1
	_vm_annotate "$_GOLDEN_NAME" "Configuring: SSH keys and network"
	_vm_setup_ssh_keys "$ip" "$user" || return 1
	_vm_wait_ssh "$ip" "$user" || return 1
	_vm_fix_mtu "$ip" "$user" || return 1
	_vm_setup_default_route "$ip" "$user" || return 1
	_vm_fix_proxy_noproxy "$ip" "$user" || return 1
	_vm_disable_proxy_autoload "$ip" "$user" || return 1
	_vm_setup_firewall "$ip" "$user" || return 1
	_vm_wait_ssh "$ip" "$user" || return 1
	_vm_annotate "$_GOLDEN_NAME" "Configuring: installing packages"
	_vm_install_packages "$ip" "$user" || return 1
	_vm_setup_time "$ip" "$user" || return 1
	_vm_annotate "$_GOLDEN_NAME" "Configuring: dnf update (may reboot)"
	_vm_dnf_update "$ip" "$user" || return 1
	_vm_wait_ssh "$ip" "$user" || return 1
	_vm_annotate "$_GOLDEN_NAME" "Configuring: cleanup and user provisioning"
	_vm_cleanup_caches "$ip" "$user" || return 1
	_vm_cleanup_podman "$ip" "$user" || return 1
	_vm_cleanup_home "$ip" "$user" || return 1
	_vm_deploy_pull_secret "$ip" "$user" || return 1
	_vm_deploy_proxy_scripts "$ip" "$user" || return 1
	_vm_create_test_user_and_key_on_host "$ip" "$user" || return 1
	_vm_deploy_tmux_conf "$ip" "$user" || return 1
	_vm_provision_root_user "$ip" "$user" || return 1
	_vm_set_aba_testing "$ip" "$user" || return 1
	_vm_annotate "$_GOLDEN_NAME" "Verifying golden VM"
	_vm_verify_golden "$ip" "$user" || return 1

	_vm_annotate "$_GOLDEN_NAME" "Removing subscription identity before snapshot"
	_vm_release_subscription "$ip" "$user" || return 1
	_vm_annotate "$_GOLDEN_NAME" "Shutting down for snapshot"
	_essh "${user}@${ip}" -- "sudo systemctl enable expand-root.service" || true
	_essh "${user}@${ip}" -- "sudo rm -f /var/lib/expand-root.done" || true
	# Guest shutdown in the background. _essh is a function, so timeout
	# cannot wrap it, and a hung ssh used to block the power-off below.
	local _guest_off
	_essh "${user}@${ip}" -- "sudo poweroff" || true &
	_guest_off=$!

	echo "  Waiting for golden VM to power off ..."
	_golden_power_off 30
	kill "$_guest_off" 2>/dev/null || true
	wait "$_guest_off" 2>/dev/null || true
	govc snapshot.create -vm "$_GOLDEN_NAME" "golden-ready" || return 1
	_vm_annotate "$_GOLDEN_NAME" "Ready (golden-ready snapshot created) | OS: $_RHEL_VER"

	echo "  Golden VM created and snapshotted."
	echo "=== Phase 0 complete ==="
}

_golden_log="$_LOG_DIR/create-golden.log"
echo "  Preparing golden VM ... (log: $_golden_log)"
if _prepare_golden >> "$_golden_log" 2>&1; then
	echo "  Golden VM ready."
else
	echo "  FAILED -- see $_golden_log" >&2
	tail -20 "$_golden_log" >&2
	exit 1
fi

# =============================================================================
# Phase 1: Clone conN and disN
# =============================================================================

echo ""
echo "=== Phase 1: Ensure conN/disN VMs (pools ${_POOL_ARRAY[*]}) ==="

if ! govc snapshot.tree -vm "$_GOLDEN_NAME" | grep "golden-ready"; then
	echo "FATAL: golden VM '$_GOLDEN_NAME' has no 'golden-ready' snapshot -- cannot clone pool VMs" >&2
	exit 1
fi

_vm_needs_clone() {
	local vm_name="$1"
	if [ -n "$_RECREATE_VMS" ]; then
		echo "recreate"
		return
	fi
	if ! vm_exists "$vm_name" > /dev/null; then
		echo "missing"
		return
	fi
	local user="$VM_DEFAULT_USER"
	local host="${vm_name}.${VM_BASE_DOMAIN:-example.com}"
	if _essh -o BatchMode=yes -o ConnectTimeout=10 "${user}@${host}" -- "date" > /dev/null; then
		echo "ok"
		return
	fi
	if govc snapshot.tree -vm "$vm_name" | grep "$_SNAPSHOT_NAME" > /dev/null; then
		echo "revert"
		return
	fi
	echo "broken"
}

_clone_failed=0

# Clone con + dis for each pool in a single interleaved wave.  All clone
# jobs run concurrently (backgrounded) so con and dis VMs for every pool
# are cloned in parallel, saving one full clone cycle compared to the
# previous two-pass approach (all conN first, then all disN).
declare -a _clone_pids=()
declare -a _clone_labels=()

echo "  --- Cloning pool VMs (pools ${_POOL_ARRAY[*]}) ---"

for i in "${_POOL_ARRAY[@]}"; do
	pool_folder="${_pool_folders[$i]:-${_BASE_FOLDER}/pool${i}}"
	pool_ds="${_pool_datastores[$i]:-$VM_DATASTORE}"
	pool_log="$_LOG_DIR/create-pool${i}.log"
	> "$pool_log"

	[ -z "$_IS_ESXI" ] && govc folder.create "$pool_folder" || true

	for prefix in con dis; do
		vm_name="${prefix}${i}"
		# _vm_needs_clone returns one of:
		#   ok       -- VM exists and SSH works, reuse as-is
		#   revert   -- VM exists, SSH down, but pool-ready snapshot exists
		#   broken   -- VM exists, SSH down, no pool-ready snapshot
		#   missing  -- VM does not exist in vCenter
		#   recreate -- --recreate-vms flag forces a fresh clone
		status=$(_vm_needs_clone "$vm_name")

		case "$status" in
			ok)
				echo "  $vm_name: exists + SSH OK -- reusing"
				;;
			revert)
				echo "  $vm_name: exists but SSH failed -- reverting to $_SNAPSHOT_NAME"
				govc snapshot.revert -vm "$vm_name" "$_SNAPSHOT_NAME" || { echo "ERROR: revert $vm_name failed" >&2; _clone_failed=1; continue; }
				govc vm.power -on "$vm_name" || true
				# After revert, re-add the bastion's SSH key to the user account.
				# The pool-ready snapshot only has root's authorized_keys; the user
				# key was added later.  Wait for SSH then fix user keys.
				_revert_host="${vm_name}.${VM_BASE_DOMAIN:-example.com}"
				_revert_user="$VM_DEFAULT_USER"
				echo "  $vm_name: waiting for SSH after revert ..."
				if _vm_wait_ssh "$_revert_host" "$_revert_user" \
					|| _vm_wait_ssh "$_revert_host" "root"; then
					_vm_setup_ssh_keys "$_revert_host" "$_revert_user" \
						|| echo "  $vm_name: WARNING: could not set up SSH keys after revert"
					# Remove stale firewall ports that may have been baked into the snapshot
					_vm_setup_firewall "$_revert_host" "$_revert_user" \
						|| echo "  $vm_name: WARNING: firewall reset failed after revert"
					# Kill stale oc-mirror (holds port 55000)
					_essh "${_revert_user}@${_revert_host}" "pkill -f 'oc-mirror' || true"
				else
					echo "  $vm_name: WARNING: SSH still down after revert"
				fi
				;;
			broken)
				echo "  $vm_name: broken (SSH down, no '$_SNAPSHOT_NAME' snapshot)"
				if _confirm "  Replace $vm_name? (Y/n)"; then
					govc vm.power -off "$vm_name" || true
					govc vm.destroy "$vm_name" || true
					VM_DATASTORE="$pool_ds" clone_vm "$_GOLDEN_NAME" "$vm_name" "$pool_folder" "golden-ready" >> "$pool_log" 2>&1 &
					_clone_pids+=($!)
					_clone_labels+=("clone $vm_name (was broken)")
				else
					echo "  Skipping $vm_name."
					_clone_failed=1
				fi
				;;
			missing|recreate)
				echo "  $vm_name: $status -- cloning from $_GOLDEN_NAME ..."
				if vm_exists "$vm_name"; then
					govc vm.power -off "$vm_name" || true
					govc vm.destroy "$vm_name" || true
				fi
				VM_DATASTORE="$pool_ds" clone_vm "$_GOLDEN_NAME" "$vm_name" "$pool_folder" "golden-ready" >> "$pool_log" 2>&1 &
				_clone_pids+=($!)
				_clone_labels+=("clone $vm_name")
				;;
		esac
	done
done

# Wait for ALL clones (con + dis across all pools)
for idx in "${!_clone_pids[@]}"; do
	if wait "${_clone_pids[$idx]}"; then
		echo "  OK: ${_clone_labels[$idx]}"
	else
		echo "  FAILED: ${_clone_labels[$idx]} (exit=$?)" >&2
		_clone_failed=1
	fi
done
unset _clone_pids _clone_labels

if [ "$_clone_failed" -ne 0 ]; then
	echo "FATAL: Some VM clones failed" >&2
	exit 1
fi

echo "=== Phase 1 complete ==="

# =============================================================================
# Phase 2: Configure VMs (parallel per pool)
# =============================================================================

echo ""
echo "=== Phase 2: Configure VMs ==="

declare -a _cfg_pids=()
declare -a _cfg_labels=()
declare -a _cfg_logs=()
_cfg_failed=0

_stagger=""
for i in "${_POOL_ARRAY[@]}"; do
	# Stagger pool configuration starts by 5s to avoid triggering Red Hat CDN
	# rate limiting -- multiple pools running subscription-manager refresh and
	# dnf update simultaneously caused HTTP 429 responses from the CDN.
	[ -n "$_stagger" ] && sleep 5
	_stagger=1

	pool_folder="${_pool_folders[$i]:-${_BASE_FOLDER}/pool${i}}"
	con_log="$_LOG_DIR/create-pool${i}-con.log"
	dis_log="$_LOG_DIR/create-pool${i}-dis.log"
	user="$VM_DEFAULT_USER"
	con_vm="con${i}"
	dis_vm="dis${i}"

	if govc snapshot.tree -vm "$con_vm" 2>&1 | grep -q "$_SNAPSHOT_NAME" \
	   && govc snapshot.tree -vm "$dis_vm" 2>&1 | grep -q "$_SNAPSHOT_NAME"; then
		if [ -z "$_RECREATE_VMS" ]; then
			echo "  $con_vm + $dis_vm: pool-ready snapshot exists -- skipping config"
			continue
		fi
	fi

	echo "  Configuring pool $i ($con_vm + $dis_vm) ..."
	echo "    Logs: $con_log |  $dis_log"

	# con and dis configure in parallel within each pool.  dis has a built-in
	# retry loop ("Waiting for internet via con NAT") that blocks until con's
	# dnsmasq/firewall is up, so no explicit serialization is needed.
	# Pools also run in parallel with each other.
	# Xtrace stays on fd 3 (trace log); per-command redirects capture
	# stdout/stderr to per-pool logs.
	(
		set -ex
		export VC_FOLDER="$pool_folder"
		_configure_con_vm "$con_vm" "$user" >> "$con_log" 2>&1 &
		_con_pid=$!
		_configure_dis_vm "$dis_vm" "$user" "$con_vm" >> "$dis_log" 2>&1 &
		_dis_pid=$!
		_rc=0
		wait "$_con_pid" || _rc=$?
		wait "$_dis_pid" || _rc=$?
		exit "$_rc"
	) &
	_cfg_pids+=($!)
	_cfg_labels+=("configure pool $i ($con_vm + $dis_vm)")
	_cfg_logs+=("$con_log" "$dis_log")
done

for idx in "${!_cfg_pids[@]}"; do
	if wait "${_cfg_pids[$idx]}"; then
		echo "  OK: ${_cfg_labels[$idx]}"
	else
		echo "  FAILED: ${_cfg_labels[$idx]} (exit=$?)" >&2
		_cfg_failed=1
	fi
done

if [ "$_cfg_failed" -ne 0 ]; then
	echo "FATAL: VM configuration failed" >&2
	exit 1
fi

echo "=== Phase 2 complete ==="

# =============================================================================
# Phase 3: Create pool-ready snapshots
# =============================================================================

echo ""
echo "=== Phase 3: Create pool-ready snapshots ==="

_snapshot_vms=()
for i in "${_POOL_ARRAY[@]}"; do
	for prefix in con dis; do
		vm_name="${prefix}${i}"
		if govc snapshot.tree -vm "$vm_name" 2>&1 | grep -q "$_SNAPSHOT_NAME"; then
			if [ -z "$_RECREATE_VMS" ]; then
				echo "  $vm_name: $_SNAPSHOT_NAME already exists -- skipping"
				continue
			fi
		fi
		# Remove expand-root marker so the service re-runs after revert
		# (govc vm.disk.change resizes the vDisk but the partition stays
		# at the golden's original size until expand-root grows it)
		_essh "${VM_DEFAULT_USER}@${vm_name}.${VM_BASE_DOMAIN}" \
			"sudo rm -f /var/lib/expand-root.done" || true
		echo "  Shutting down $vm_name ..."
		govc vm.power -s -force "$vm_name" &
		_snapshot_vms+=("$vm_name")
	done
done

if [ ${#_snapshot_vms[@]} -gt 0 ]; then
	wait

	# Poll each VM until it reaches poweredOff state (replaces blind sleep 15).
	echo "  Waiting for VMs to power off ..."
	_pw_state=""
	for vm_name in "${_snapshot_vms[@]}"; do
		_pw_tries=0
		while [ "$_pw_tries" -lt 30 ]; do
			_pw_state=$(govc vm.info "$vm_name" | awk '/Power state:/{print $NF}') || true
			[ "$_pw_state" = "poweredOff" ] && break
			sleep 2
			_pw_tries=$(( _pw_tries + 1 ))
		done
		if [ "$_pw_state" != "poweredOff" ]; then
			echo "  WARNING: $vm_name not powered off after 60s -- forcing off" >&2
			govc vm.power -off "$vm_name" || true
		fi
	done

	# Snapshot VMs in parallel with 5s stagger to avoid overwhelming
	# vCenter/storage I/O with concurrent snapshot operations.
	declare -a _snap_pids=()
	declare -a _snap_labels=()
	_snap_failed=0

	for vm_name in "${_snapshot_vms[@]}"; do
		echo "  Creating snapshot '$_SNAPSHOT_NAME' on $vm_name ..."
		(
			govc snapshot.create -vm "$vm_name" "$_SNAPSHOT_NAME" \
				|| { echo "ERROR: snapshot $vm_name failed" >&2; exit 1; }
			_vm_annotate "$vm_name" "Ready (pool-ready snapshot created) | OS: $_RHEL_VER"
			echo "  Powering on $vm_name ..."
			govc vm.power -on "$vm_name"
		) &
		_snap_pids+=($!)
		_snap_labels+=("$vm_name")
		sleep 5
	done

	for idx in "${!_snap_pids[@]}"; do
		if ! wait "${_snap_pids[$idx]}"; then
			echo "  FAILED: snapshot ${_snap_labels[$idx]}" >&2
			_snap_failed=1
		fi
	done

	if [ "$_snap_failed" -ne 0 ]; then
		echo "FATAL: Some snapshots failed" >&2
		exit 1
	fi
fi

echo "=== Phase 3 complete ==="

echo ""
echo "=== Infrastructure ready: ${#_POOL_ARRAY[@]} pool(s) (${_POOL_ARRAY[*]}) ==="
echo ""
