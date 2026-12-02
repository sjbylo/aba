#!/bin/bash 
# Script to generate the agent-config.yaml file.  macs.conf file can be used to hold a list of addresses.

[ -n "${ABA_ROOT:-}" ] || { echo "Always run aba, abatui or make commands. Otherwise set/export ABA_ROOT first" >&2; exit 1; }
source "$ABA_ROOT/scripts/include_all.sh"

aba_debug "Starting: $0 $* in $PWD"

 

source <(normalize-aba-conf)
source <(normalize-cluster-conf)
export regcreds_dir=$HOME/.aba/mirror/${image_source:-mirror}
source <(normalize-mirror-conf)

verify-aba-conf || aba_abort "$_ABA_CONF_ERR"
verify-cluster-conf || exit 1
verify-mirror-conf || aba_abort "Invalid or incomplete mirror.conf. Check the errors above and fix mirror/mirror.conf."

##############
# Functions for manipulating IP addresses and CIDRs

# Function to convert an IP address to a numeric value
to_numeric() {
  local ip=$1
  local a b c d
  IFS='.' read -r a b c d <<< "$ip"
  echo $((a * 256 ** 3 + b * 256 ** 2 + c * 256 + d))
}

# Function to convert a numeric value back to an IP address
from_numeric() {
  local num=$1
  echo "$((num >> 24 & 255)).$((num >> 16 & 255)).$((num >> 8 & 255)).$((num & 255))"
}

# Function to calculate the first and last usable IPs in the CIDR range
calculate_cidr_range() {
  local cidr=$1
  local ip prefix
  IFS='/' read -r ip prefix <<< "$cidr"

  local ip_num=$(to_numeric "$ip")
  local mask=$((0xFFFFFFFF << (32 - prefix) & 0xFFFFFFFF))
  local network=$((ip_num & mask))
  local broadcast=$((network | ~mask & 0xFFFFFFFF))

  local first_usable=$((network + 1))
  local last_usable=$((broadcast - 1))

  echo "$first_usable $last_usable"
}

# Generate an array of IP addresses from a CIDR range
generate_ip_array() {
  local cidr=$1
  local start_ip=$2
  local count=$3

  # Calculate the CIDR range
  read -r first_usable last_usable <<< $(calculate_cidr_range "$cidr")

  # Convert the starting IP to a numeric value
  local current_ip=$(to_numeric "$start_ip")
  
  # Initialize IP array
  local -a ip_array=()

  for ((i = 0; i < count; i++)); do
    if ((current_ip > last_usable)); then
      echo "Reached the end of the CIDR range." >&2
      break
    fi
    ip_array+=("$(from_numeric "$current_ip")")
    current_ip=$(( current_ip + 1 ))
  done

  echo "${ip_array[@]}"
}

# Function to generate a random HEX digit
generate_random_hex() {
    printf "%x" $((RANDOM%16))
}

# Function to replace "#" with different random HEX digits
replace_hash_with_random_hex() {
    local input_string=$1
    local output_string=""

    for ((i=0; i<${#input_string}; i++)); do
        if [ "${input_string:i:1}" == "x" ] || [ "${input_string:i:1}" == "X" ]; then
            output_string+=$(generate_random_hex)
        else
            output_string+="${input_string:i:1}"
        fi
    done

    echo "$output_string"
}

# Replace any 'x" chars with random hex values
mac_prefix=$(replace_hash_with_random_hex "$mac_prefix")


# Set the rendezvous_ip to the first master's ip
num_nodes=$(( num_masters + num_workers ))
if [[ "$starting_ip" == *,* ]]; then
	# A starting_ip list names each node IP, masters first
	arr_ips=$(expand_starting_ips "$starting_ip" "$num_nodes") || exit 1
	export arr_ips
	export rendezvous_ip=${arr_ips%% *}
else
	if ! echo $starting_ip | grep -q -E '^([0-9]{1,3}\.){3}[0-9]{1,3}$'; then
		aba_abort "Starting IP address value: starting_ip [$starting_ip] is missing or invalid. Should be an IP address from within your machine CIDR ($machine_network/$prefix_length)."
	fi

	export rendezvous_ip=$starting_ip

	# Generate list of ip addresses from the CIDR and starting ip address
	export arr_ips=$(generate_ip_array "$machine_network/$prefix_length" "$starting_ip" "$num_nodes")
fi

# Create ports array
export arr_ports=$(echo $ports | tr "," " " | tr -s "[:space:]")

# Just to count the number of items
read -r -a arr <<< "$arr_ports"
num_ports=${#arr[@]}

aba_debug arr_ports=${arr_ports[@]}
aba_debug $(echo "$arr_ports" | wc -l)
aba_debug num_ports=${#arr_ports[@]}

aba_info "$num_ports port(s): ${arr_ports[@]}"

# Resolve MACs for agent-config.yaml (see macs_* policy in include_all.sh):
#
#   | Condition                                      | Action                                      |
#   |------------------------------------------------|---------------------------------------------|
#   | cluster.conf newer than agent-config.yaml     | Rebuild YAML (cluster.conf wins)           |
#   | macs has unique addrs + newer (or no YAML)     | Apply those MACs; pad shortfall w/ placeholder |
#   | macs empty, or agent-config newer than macs    | Keep agent-config.yaml (no wipe)            |
#   | platform=bm + missing MACs + no agent-config   | Write YAML with $BM_MAC_PLACEHOLDER          |
#   | platform=vmw|kvm + empty macs                  | Invent from mac_prefix (VMs)                |
#
# macs.conf is a shortcut for filling MACs. Bare metal always gets an
# agent-config.yaml so the user can edit it. Do NOT invent real-looking BM
# MACs (useless on physical NICs) — use an obvious placeholder instead.
#
# macs.conf / expected count — shared helpers (TUI stays dumb).
# Unknown BM MACs use $BM_MAC_PLACEHOLDER from include_all.sh (one definition).
expected_mac_count=$(macs_expected_count "$num_masters" "$num_workers" "$ports")
platform=${platform:-bm}

if [[ -s macs.conf ]]; then
	# macs.conf older than the YAML is not a reason to keep a stale topology.
	# cluster.conf newer than the YAML always rebuilds (SNO vs standard, IPs).
	if [ -f agent-config.yaml ] && ! macs_should_apply && ! cluster_conf_outranks_agent; then
		aba_info "Keeping existing agent-config.yaml — macs.conf will not replace it."
		exit 0
	fi

	# Check the whole file before truncating to the expected count.
	# head -n first would hide a repeated MAC that sits past the first slot,
	# and an empty list makes `printf | wc -l` look like one unique blank line.
	mapfile -t _mac_all < <(macs_list_from_file macs.conf)
	if [ "${#_mac_all[@]}" -eq 0 ]; then
		aba_abort "No valid MAC addresses in macs.conf. Expected lines like aa:bb:cc:dd:ee:ff."
	fi
	_all_count=${#_mac_all[@]}
	_all_uniq=$(printf '%s\n' "${_mac_all[@]}" | sort -u | wc -l)
	_all_uniq=${_all_uniq// /}
	if [ "$_all_uniq" -ne "$_all_count" ]; then
		aba_abort "Duplicate MAC addresses found in macs.conf! ($_all_count total, $_all_uniq unique)"
	fi
	if [ "$_all_count" -gt "$expected_mac_count" ]; then
		aba_warn "macs.conf has $_all_count MAC(s); this cluster needs $expected_mac_count. Using the first $expected_mac_count."
	fi

	mapfile -t mac_array < <(printf '%s\n' "${_mac_all[@]}" | head -n "$expected_mac_count")
	mac_count=${#mac_array[@]}

	if (( mac_count < expected_mac_count )); then
		aba_warn "macs.conf has $mac_count unique MAC(s); this cluster needs $expected_mac_count ($num_ports port(s) per node x $num_nodes nodes)."
		if [ "$platform" = "bm" ]; then
			aba_warn "Using those $mac_count MAC(s). Filling the remaining $(( expected_mac_count - mac_count )) slot(s) with placeholder $BM_MAC_PLACEHOLDER — replace them before the ISO is built."
			while [ "${#mac_array[@]}" -lt "$expected_mac_count" ]; do
				mac_array+=("$BM_MAC_PLACEHOLDER")
			done
		fi
	fi
	mac_list=$(printf "%s\n" "${mac_array[@]}")
elif [ "$platform" = "bm" ]; then
	# No real MACs yet. Still write agent-config.yaml so it can be edited.
	# macs.conf is optional — a shortcut that overwrites these when it should apply.
	if [ -f agent-config.yaml ] && ! cluster_conf_outranks_agent; then
		aba_info "macs.conf empty — keeping existing agent-config.yaml"
		exit 0
	fi
	aba_warn "No macs.conf — writing agent-config.yaml with placeholder MAC(s) $BM_MAC_PLACEHOLDER." \
		"Replace them in agent-config.yaml, or add real MACs to macs.conf (shortcut) and re-run."
	mac_list=$(
		for ((i=1; i <= expected_mac_count; i++)); do
			printf '%s\n' "$BM_MAC_PLACEHOLDER"
		done
	)
else
	# VMs only: auto-generate from mac_prefix (count includes multi-port bonding).
	mac_list=$(
		for ((i=1; i <= expected_mac_count; i++)); do
			[ "$i" -gt 255 ] && aba_abort "MAC address overflow: need $expected_mac_count addresses but last octet max is 255 (ff)"
			printf "%s%02x\n" "$mac_prefix" "$i"
		done
	)
fi

# scripts/j2 converts env vars starting with "arr_" into a python list which jinja2 can work with.
export arr_macs=$(echo "$mac_list" | tr "\n" " " | tr -s "[:space:]")

# Set up the dns server(s)
# scripts/j2 converts env vars starting with "arr_" into a python list which jinja2 can work with.
export arr_dns_servers=$(echo $dns_servers | tr "," " " | tr -s "[:space:]")
aba_info "Adding DNS server(s): $arr_dns_servers"

# NTP is configured via additionalNTPSources in the agent-config.yaml template (supported since OCP 4.15).
export arr_ntp_servers=$(echo $ntp_servers | tr "," " " | tr -s "[:space:]")
[ "$arr_ntp_servers" ] && aba_info "Adding NTP server(s): $arr_ntp_servers"

# --- Resolve disk_hint and bond_mode per node ---
# Build JSON dicts keyed by hostname for the Jinja templates.
_dh_json="{"
_bm_json="{"
_dh_first=true
_bm_first=true
_hint_errors=0
_hostnames=

for (( i=1; i<=num_nodes; i++ )); do
	if [ "$i" -le "$num_masters" ]; then
		_role=master
	else
		_role=worker
	fi
	_hostname=$(cluster_host_name "$i")
	if [ -n "$_hostnames" ]; then
		_hostnames="$_hostnames $_hostname"
	else
		_hostnames=$_hostname
	fi

	# Disk hint: full 3-level precedence (node > role > global)
	_dh_val=$(_resolve_node_setting disk_hint "$_hostname" "$_role")
	if [ "$_dh_val" ]; then
		_dh_parsed=$(_parse_disk_hint "$_dh_val") || {
			echo_red "Error: invalid disk_hint for $_hostname: $_dh_val" >&2
			_hint_errors=$(( _hint_errors + 1 ))
			continue
		}
		if ! $_dh_first; then _dh_json+=", "; fi
		_dh_first=false
		_dh_json+="\"$_hostname\": $_dh_parsed"
	fi

	# Bond mode: role + global only (per-node can be added later by
	# switching to _resolve_node_setting here)
	_bm_varname="bond_mode_${_role}"
	_bm_val="${!_bm_varname:-}"
	[ -z "$_bm_val" ] && _bm_val="${bond_mode:-}"
	if [ "$_bm_val" ]; then
		_validate_bond_mode "$_bm_val" || {
			echo_red "Error: invalid bond_mode for $_hostname: $_bm_val" >&2
			_hint_errors=$(( _hint_errors + 1 ))
			continue
		}
		if ! $_bm_first; then _bm_json+=", "; fi
		_bm_first=false
		_bm_json+="\"$_hostname\": \"$_bm_val\""
	fi
done

_dh_json+="}"
_bm_json+="}"

[ "$_hint_errors" -gt 0 ] && aba_abort "$_hint_errors disk_hint/bond_mode error(s) found. Fix cluster.conf and retry."

# Bond mode only applies when there's a bond (multiple ports)
if [ "$_bm_json" != "{}" ] && [ "$num_ports" -le 1 ]; then
	aba_abort "bond_mode is set but ports= has only one interface. Bond mode requires multiple ports."
fi

# Export as json_ prefixed vars for scripts/j2.
# arr_hostnames is the same list cluster_host_name built above. The templates
# print it. They do not apply the SNO rule themselves.
export arr_hostnames="$_hostnames"
export json_disk_hints="$_dh_json"
export json_bond_modes="$_bm_json"

[ "$_dh_json" != "{}" ] && aba_info "Disk hints: $json_disk_hints"
[ "$_bm_json" != "{}" ] && aba_info "Bond modes: $json_bond_modes"

# Use j2cli to render the templates
echo
aba_info Generating Agent-based configuration file: $PWD/agent-config.yaml 
echo

if [ $num_ports -gt 1 ]; then
	if [ "$vlan" ]; then
		# Multiple ports and vlan defined
		template_file=agent-config-vlan-bond.yaml.j2

		aba_info "Using vlan and bonding agent config template: templates/$template_file (ports=${arr_ports[@]} vlan=$vlan)"
	else
		# Multiple ports and no vlan
		template_file=agent-config-bond.yaml.j2

		aba_info "Using access mode bonding agent config template: templates/$template_file (ports=${arr_ports[@]})"
	fi
elif [ "$vlan" ]; then
	# Only one port and vlan defined
	template_file=agent-config-vlan.yaml.j2

	aba_info "Using vlan agent config template: templates/$template_file (ports=${arr_ports[@]} vlan=$vlan)"
else
	# Only one port no vlan defined
	template_file=agent-config.yaml.j2

	aba_info "Using standard agent config template: templates/$template_file (ports=${arr_ports[@]})"
fi

aba_debug "arr_dns_servers=${arr_dns_servers[@]}"
aba_debug "arr_ports=${arr_ports[@]}"
aba_debug "arr_ntp_servers=${arr_ntp_servers[@]}"
aba_debug "arr_macs=${arr_macs[@]}"

# Note that arr_ports, arr_ips, arr_dns_servers, arr_ntp_servers, arr_macs, mac_prefix, rendezvous_ip and others are exported vars and used by scripts/j2 
[ -s agent-config.yaml ] && cp agent-config.yaml agent-config.yaml.backup
"$ABA_ROOT/scripts/j2" "$ABA_ROOT/templates/$template_file" > agent-config.yaml

aba_success "$PWD/agent-config.yaml generated successfully!"

# Bare metal keeps this step open through the review ask in bm-ask-edit.sh.
if [ "$platform" != "bm" ]; then
	aba_progress "DONE|ci_config"
fi

