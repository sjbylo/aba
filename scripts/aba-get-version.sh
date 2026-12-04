#!/bin/bash 
# Fetch and set ocp versions

# Mirror path uses uname (x86_64, s390x), not the Go name include_all stores in ARCH.
_machine_arch=$(uname -m)
[ -n "${ABA_ROOT:-}" ] || { echo "Always run aba, abatui or make commands. Otherwise set/export ABA_ROOT first" >&2; exit 1; }
source "$ABA_ROOT/scripts/include_all.sh"

aba_debug "Starting: $0 $* in $PWD"

if [ ! -f aba.conf ]; then
	cp templates/aba.conf .
fi
source <(normalize-aba-conf)
ocp_major="$(ocp_major_of "${ocp_version:-}")"
ocp_major="${ocp_major:-4}"

verify-aba-conf || aba_abort "$_ABA_CONF_ERR"

# Include aba bin path and common scripts
export PATH=$PWD/bin:$PATH

##cat others/message.txt

############
# Determine OpenShift version 

export tmp_dir=$(mktemp -d "$ABA_TMP/ver-XXXX")

aba_info -n "Looking up OpenShift release versions ..."

if ! curl --connect-timeout 10 --retry 8 -sL https://mirror.openshift.com/pub/openshift-v${ocp_major:-4}/$_machine_arch/clients/ocp/stable/release.txt > $tmp_dir/.release.txt; then
	aba_abort "Cannot access https://mirror.openshift.com. Ensure you have Internet access to download the needed images."
fi

## Get the latest stable OpenShift version number, e.g. 4.14.6
stable_ver=$(grep -E -o "Version: +[0-9]+\.[0-9]+\.[0-9]+" "$tmp_dir/.release.txt" | awk '{print $2}')
default_ver=$stable_ver

# Extract the previous stable point version, e.g. 4.13.23
major_ver=$(echo $stable_ver | grep ^[0-9] | cut -d\. -f1)
stable_ver_point=$(( $(echo $stable_ver | grep ^[0-9] | cut -d\. -f2) - 1 ))
[ "$stable_ver_point" ] && \
	stable_ver_prev=$(grep -oE "${major_ver}\.${stable_ver_point}\.[0-9]+" "$tmp_dir/.release.txt" | tail -n 1)

# Determine any already installed tool versions
which openshift-install >/dev/null 2>&1 && cur_ver=$(openshift-install version | grep ^openshift-install | grep -E -o "[0-9]+\.[0-9]+\.[0-9]+")

# If openshift-install is already installed, then offer that version also
[ "$cur_ver" ] && or_ret="or [current version] " && default_ver=$cur_ver

[ "$TERM" ] && tput el1
[ "$TERM" ] && tput cr
sleep 0.5

target_ver=
#while true
#do
	# Exit loop if release version exists
	if echo "$target_ver" | grep -E -q "^[0-9]+\.[0-9]+\.[0-9]+"; then
		if probe_host "https://mirror.openshift.com/pub/openshift-v${ocp_major:-4}/$_machine_arch/clients/ocp/$target_ver/release.txt" "release version $target_ver"; then
			break
		else
			echo "Error: Failed to find release $target_ver"
		fi
	fi

	#[ "$stable_ver" ] && or_s="$stable_ver"
	#[ "$stable_ver_prev" ] && or_p="$stable_ver_prev"

	[ "$stable_ver" ] && echo "Latest current version: $stable_ver"
	[ "$stable_ver_prev" ] && echo "Latest previous version: $stable_ver_prev"
	[ "$default_ver" ] && echo "Version installed: $default_ver"
#	echo "Current available versions: $or_s$or_p$or_ret "
#	echo ": $or_s$or_p$or_ret "

	#read target_ver
	#[ ! "$target_ver" ] && target_ver=$default_ver          # use default
	#[ "$target_ver" = "l" ] && target_ver=$stable_ver       # latest
	#[ "$target_ver" = "p" ] && target_ver=$stable_ver_prev  # previous latest
#done

#echo 

# Update the conf file
#sed -i "s/ocp_version=[^ \t]*/ocp_version=$target_ver/g" aba.conf
#replace-value-conf aba.conf ocp_version $target_ver

