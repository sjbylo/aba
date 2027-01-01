#!/bin/bash
# bm-sim-delete.sh -- Power off and destroy the vSphere VMs for a BM sim cluster.
#
# INTENT:    Companion to tools/bm-sim-boot.sh. The BM install path does not
#            create these VMs, so they are removed out of band.
# CALLED BY: Developer / tester, and the bm-mac-matrix suite. Never by Make.
# CWD:       Any.
# REQUIRES:  vmware.conf in the cluster dir, else the repo vmware.conf, else
#            ~/aba/vmware.conf. A missing cluster directory still uses the
#            repo file. govc on PATH or in ~/bin.
# PRODUCES:  Nothing. The named VMs and their vCenter folder are gone.
# SIDE EFFECTS: Does NOT touch Make stamps, the cluster directory, or DNS.
# IDEMPOTENT: Yes. Missing VMs are success. A failed govc inventory
# search is not "no VMs" and exits non-zero.
#
# Usage:
#   tools/bm-sim-delete.sh                 # cluster dir = cwd
#   tools/bm-sim-delete.sh ocp             # dir, or a name if that dir is gone
#   tools/bm-sim-delete.sh /path/to/ocp

usage() {
	sed -n '2,18p' "$0" | sed 's/^# \?//'
	exit "${1:-0}"
}

case "${1:-}" in
	-h|--help) usage 0 ;;
esac

ABA_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export PATH="${HOME}/bin:${PATH}"

CLUSTER_NAME=""
CLUSTER_DIR=""
VMWARE_CONF=""

# Cluster file wins. Otherwise the repo file, then ~/aba, including after
# the cluster directory has been removed.
_pick_vmware_conf() {
	local dir="${1:-}"
	if [ -n "$dir" ] && [ -s "$dir/vmware.conf" ]; then
		VMWARE_CONF="$dir/vmware.conf"
		return 0
	fi
	if [ -s "$ABA_ROOT/vmware.conf" ]; then
		VMWARE_CONF="$ABA_ROOT/vmware.conf"
		return 0
	fi
	if [ -s "${HOME}/aba/vmware.conf" ]; then
		VMWARE_CONF="${HOME}/aba/vmware.conf"
		return 0
	fi
	return 1
}

if [ -z "${1:-}" ]; then
	if [ -f cluster.conf ]; then
		CLUSTER_DIR="$PWD"
		CLUSTER_NAME="$(basename "$PWD")"
	else
		echo "Error: not a cluster directory (no cluster.conf)." >&2
		echo "Usage: tools/bm-sim-delete.sh [CLUSTER_DIR|CLUSTER_NAME]" >&2
		exit 1
	fi
elif [ -d "$1" ]; then
	CLUSTER_DIR="$(cd "$1" && pwd)"
	CLUSTER_NAME="$(basename "$CLUSTER_DIR")"
elif [ -d "$ABA_ROOT/$1" ]; then
	CLUSTER_DIR="$(cd "$ABA_ROOT/$1" && pwd)"
	CLUSTER_NAME="$(basename "$CLUSTER_DIR")"
else
	# Dir already removed. The name is enough to find the VMs.
	CLUSTER_NAME="$(basename "$1")"
fi

if ! _pick_vmware_conf "$CLUSTER_DIR"; then
	if [ -n "$CLUSTER_DIR" ]; then
		echo "Error: vmware.conf missing in $CLUSTER_DIR and in $ABA_ROOT" >&2
	else
		echo "Error: vmware.conf missing in $ABA_ROOT" >&2
	fi
	echo "Run 'aba vmw' first (needed even for BM sim)." >&2
	exit 1
fi

set -a
# shellcheck disable=SC1090
source "$VMWARE_CONF"
set +a

if ! command -v govc >/dev/null 2>&1; then
	echo "Error: govc not on PATH (looked in \$PATH and ~/bin)" >&2
	exit 1
fi

# Template defaults (GOVC_DATACENTER=Datacenter, GOVC_CLUSTER=Cluster) make
# govc about and govc find fail on standalone ESXi. An empty find used to
# exit 0, so the VMs stayed up and the next cluster saw their IPs as in use.
# Same reason normalize-vmware-conf clears these before HostAgent detection.
_saved_dc="${GOVC_DATACENTER:-}"
_saved_cl="${GOVC_CLUSTER:-}"
unset GOVC_DATACENTER GOVC_CLUSTER
if ! _about=$(govc about 2>&1); then
	echo "Error: govc about failed; refusing to treat that as no VMs" >&2
	printf '%s\n' "$_about" >&2
	exit 1
fi
if ! printf '%s\n' "$_about" | grep -q "^API type:.*HostAgent$"; then
	GOVC_DATACENTER="$_saved_dc"
	GOVC_CLUSTER="$_saved_cl"
	export GOVC_DATACENTER GOVC_CLUSTER
fi

echo "[ABA] BM sim: delete VMs for $CLUSTER_NAME"

_find_out=$(mktemp)
_find_err=$(mktemp)
if ! govc find / -type m >"$_find_out" 2>"$_find_err"; then
	echo "Error: govc find failed; refusing to treat that as no VMs" >&2
	cat "$_find_err" >&2
	rm -f "$_find_out" "$_find_err"
	exit 1
fi
rm -f "$_find_err"

found=0
while IFS= read -r vm; do
	[ -n "$vm" ] || continue
	base=$(basename "$vm")
	case "$base" in
		"$CLUSTER_NAME"|"$CLUSTER_NAME"-*)
			found=1
			echo "[ABA] BM sim: power off $vm"
			# Already powered off is fine. A destroy that fails is not.
			govc vm.power -off -force "$vm" || true
			echo "[ABA] BM sim: destroy $vm"
			if ! govc vm.destroy "$vm"; then
				echo "Error: destroy failed for $vm" >&2
				rm -f "$_find_out"
				exit 1
			fi
			;;
	esac
done < "$_find_out"
rm -f "$_find_out"

if [ -n "${VC_FOLDER:-}" ]; then
	govc object.destroy "${VC_FOLDER}/${CLUSTER_NAME}" >/dev/null 2>&1 || true
fi

if [ "$found" -eq 0 ]; then
	echo "[ABA] BM sim: no VMs named ${CLUSTER_NAME} or ${CLUSTER_NAME}-*"
fi

echo "[ABA] BM sim: delete done for $CLUSTER_NAME"
exit 0
