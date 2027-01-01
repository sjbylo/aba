#!/bin/bash
# Test: aba options write the setting they claim, and nowhere else.
#
# Every run uses a throwaway repo and a throwaway HOME. Bastion aba.conf,
# mirror/mirror.conf, and ~/bin/aba are hashed first and must be unchanged
# at the end. A flag that needs a mirror or a cluster is pointed at a
# directory inside the throwaway repo.
#
# -v 1.1.1 does not write ocp_version: aba refuses a version the channel
# graph does not list. --upgrade-to 5.0.9 does not write mirror.conf when
# the planted graph has no path from the configured version. A target that
# was already stored stays.
# -v with no value prints the aba version and does not touch aba.conf.
# -v <configured version> writes that version. The graph is read from a
# copy of the cache, so this does not download.

cd "$(dirname "$0")/../.." || exit 1
ROOT=$PWD

pass=0
fail=0
_pass() { pass=$(( pass + 1 )); printf '  \033[32mPASS\033[0m  %s\n' "$*"; }
_fail() { fail=$(( fail + 1 )); printf '  \033[31mFAIL\033[0m  %s\n' "$*"; }

ORIG_HOME=$HOME
WORK=$(mktemp -d "${TMPDIR:-/tmp}/aba-flag-effects.XXXXXX")
SANDBOX_HOME=$WORK/home
REPO=$WORK/repo
SECRET=$WORK/pull-secret.json
KEY1=$WORK/id_rsa
KEY2=$WORK/id_rsa2
VMW=$WORK/vmware.src
KVM=$WORK/kvm.src

_val() {
	local file=$1 key=$2
	grep -E "^${key}=" "$file" 2>/dev/null | head -1 | sed 's/[[:space:]]*#.*//' | cut -d= -f2-
}

_hash() { sha256sum "$1" 2>/dev/null | awk '{print $1}'; }

H_ABA=$(_hash "$ROOT/aba.conf")
H_MIRROR=$(_hash "$ROOT/mirror/mirror.conf")
H_BIN=$(_hash "$ORIG_HOME/bin/aba")

cleanup() {
	# Put bastion files back if a flag escaped the sandbox.
	if [ -n "$H_ABA" ] && [ "$(_hash "$ROOT/aba.conf")" != "$H_ABA" ]; then
		cp -f "$WORK/guard/aba.conf" "$ROOT/aba.conf"
	fi
	if [ -n "$H_MIRROR" ] && [ -f "$ROOT/mirror/mirror.conf" ] && [ "$(_hash "$ROOT/mirror/mirror.conf")" != "$H_MIRROR" ]; then
		cp -f "$WORK/guard/mirror.conf" "$ROOT/mirror/mirror.conf"
	fi
	if [ -n "$H_BIN" ] && [ "$(_hash "$ORIG_HOME/bin/aba")" != "$H_BIN" ]; then
		cp -f "$WORK/guard/bin-aba" "$ORIG_HOME/bin/aba"
		chmod 755 "$ORIG_HOME/bin/aba"
	fi
	rm -rf "$WORK"
}
trap cleanup EXIT

mkdir -p "$WORK/guard" "$SANDBOX_HOME/.aba" "$REPO/mirror" "$REPO/cluster" "$REPO/cli" "$WORK/regdata"
[ -f "$ROOT/aba.conf" ] && cp -f "$ROOT/aba.conf" "$WORK/guard/aba.conf"
[ -f "$ROOT/mirror/mirror.conf" ] && cp -f "$ROOT/mirror/mirror.conf" "$WORK/guard/mirror.conf"
[ -f "$ORIG_HOME/bin/aba" ] && cp -f "$ORIG_HOME/bin/aba" "$WORK/guard/bin-aba"

# Real script bodies, so `pwd -P` inside aba stays in the sandbox.
cp -a "$ROOT/scripts" "$REPO/scripts"
cp -f "$ROOT/Makefile" "$REPO/Makefile"
cp -f "$ROOT/VERSION" "$REPO/VERSION"
ln -s "$ROOT/others" "$REPO/others"
ln -s "$ROOT/templates" "$REPO/templates"
ln -s "$ROOT/tui" "$REPO/tui"
ln -s "$ROOT/tools" "$REPO/tools"
ln -s "$ROOT/cli/Makefile" "$REPO/cli/Makefile"
ln -s "$ROOT/templates/Makefile.mirror" "$REPO/mirror/Makefile"
ln -s "$ROOT/templates/Makefile.cluster" "$REPO/cluster/Makefile"

if [ -f "$ROOT/aba.conf" ]; then
	cp -f "$ROOT/aba.conf" "$REPO/aba.conf"
else
	printf '%s\n' 'ocp_channel=fast' 'ocp_version=4.22.22' 'ask=false' 'editor=vi' >"$REPO/aba.conf"
fi
# Flag writes under test are OpenShift (--upgrade-to, --to X.Y.Z).
# A checkout aba.conf may set distribution=okd, which rejects both, and
# its version string is not a valid OpenShift version.
if grep -q '^distribution=' "$REPO/aba.conf"; then
	sed -i 's/^distribution=.*/distribution=ocp/' "$REPO/aba.conf"
else
	printf 'distribution=ocp\n' >>"$REPO/aba.conf"
fi
if grep -q '^ocp_version=' "$REPO/aba.conf"; then
	sed -i 's/^ocp_version=.*/ocp_version=4.22.22/' "$REPO/aba.conf"
else
	echo 'ocp_version=4.22.22' >>"$REPO/aba.conf"
fi

cat >"$REPO/mirror/mirror.conf" << 'EOF'
reg_host=registry.example.com
reg_port=8443
reg_path=
reg_user=init
reg_pw=initpw
reg_vendor=docker
data_dir=/var/tmp/aba-flag-data
reg_ssh_key=
reg_ssh_user=
ocp_upgrade_to=
EOF
printf '%s\n' '# sandbox cluster' >"$REPO/cluster/cluster.conf"
touch -d '2 minutes ago' "$REPO/mirror/.init"
touch "$REPO/mirror/mirror.conf"

printf '%s\n' '{"auths":{}}' >"$SECRET"
: >"$KEY1"
: >"$KEY2"
printf '%s\n' 'vmware-flag-test' >"$VMW"
printf '%s\n' 'kvm-flag-test' >"$KVM"

# Reuse the bastion graph cache and completed download tasks so -v does
# not fetch Cincinnati or start catalog downloads.
if [ -d "$ORIG_HOME/.aba/cache" ]; then
	cp -a "$ORIG_HOME/.aba/cache" "$SANDBOX_HOME/.aba/cache"
fi
if [ -d "$ORIG_HOME/.aba/runner" ]; then
	cp -a "$ORIG_HOME/.aba/runner" "$SANDBOX_HOME/.aba/runner"
	find "$SANDBOX_HOME/.aba/runner" -name exit -exec touch {} +
fi

SNAP_ABA=$WORK/snap-aba.conf
SNAP_MIRROR=$WORK/snap-mirror.conf
SNAP_CLUSTER=$WORK/snap-cluster.conf
cp -f "$REPO/aba.conf" "$SNAP_ABA"
cp -f "$REPO/mirror/mirror.conf" "$SNAP_MIRROR"
cp -f "$REPO/cluster/cluster.conf" "$SNAP_CLUSTER"
: >"$WORK/covered"

VER=$(_val "$SNAP_ABA" ocp_version)
ABA_VER=$(sed -n 's/^ABA_VERSION=//p' "$REPO/scripts/aba.sh" | head -1)

_reset() {
	cp -f "$SNAP_ABA" "$REPO/aba.conf"
	cp -f "$SNAP_MIRROR" "$REPO/mirror/mirror.conf"
	cp -f "$SNAP_CLUSTER" "$REPO/cluster/cluster.conf"
	rm -f "$REPO/vmware.conf" "$REPO/kvm.conf" "$REPO/cluster/vmware.conf" "$REPO/cluster/kvm.conf"
}

_prep=
_ask_true() { sed -i -E 's/^ask=.*/ask=true/' "$REPO/aba.conf"; }

_invoke() {
	local _a
	_reset
	if [ -n "${_prep:-}" ]; then
		"$_prep"
		_prep=
	fi
	(
		cd "$REPO" || exit 97
		env -u ABA_ROOT \
			HOME="$SANDBOX_HOME" \
			ABA_DO_NOT_UPDATE=1 \
			ABA_CACHE_TTL=10000h \
			timeout 40 "$REPO/scripts/aba.sh" "$@"
	) >"$WORK/out" 2>"$WORK/err"
	printf '%s\n' "$?" >"$WORK/rc"
	for _a in "$@"; do
		case "$_a" in
			--*|-[A-Za-z]) printf '%s\n' "$_a" >>"$WORK/covered" ;;
		esac
	done
}

_rc() { cat "$WORK/rc"; }

_show_err() { sed -n '1,10p' "$WORK/err" | sed 's/^/    /'; }

_run() {
	local desc=$1
	shift
	_invoke "$@"
	if [ "$(_rc)" -ne 0 ]; then
		_fail "$desc (exit $(_rc))"
		_show_err
		return 1
	fi
	return 0
}

_expect() {
	local file=$1 key=$2 exp=$3 got
	got=$(_val "$file" "$key")
	if [ "$got" = "$exp" ]; then
		_pass "$key=$exp"
	else
		_fail "$key expected [$exp] got [$got]"
	fi
}

_unchanged() {
	local desc=$1
	if cmp -s "$SNAP_ABA" "$REPO/aba.conf" \
		&& cmp -s "$SNAP_MIRROR" "$REPO/mirror/mirror.conf" \
		&& cmp -s "$SNAP_CLUSTER" "$REPO/cluster/cluster.conf" \
		&& [ ! -f "$REPO/vmware.conf" ] && [ ! -f "$REPO/kvm.conf" ]; then
		_pass "$desc leaves config unchanged"
	else
		_fail "$desc changed a config file"
	fi
}

_same() {
	local desc=$1
	shift
	if _run "$desc" "$@"; then
		_unchanged "$desc"
	fi
}

echo "=== aba flag effects (sandbox) ==="

# --- version ---------------------------------------------------------------
if _run "--aba-version" --aba-version; then
	if grep -q "version $ABA_VER" "$WORK/out"; then
		_pass "--aba-version prints $ABA_VER"
	else
		_fail "--aba-version output did not contain version $ABA_VER"
	fi
	_unchanged "--aba-version"
fi

if _run "-v alone" -v; then
	if grep -q "version $ABA_VER" "$WORK/out"; then
		_pass "-v alone prints version $ABA_VER"
	else
		_fail "-v alone output did not contain version $ABA_VER"
	fi
	_unchanged "-v alone"
fi

_invoke -v 1.1.1 --help
if [ "$(_rc)" -ne 0 ] && [ "$(_val "$REPO/aba.conf" ocp_version)" = "$VER" ]; then
	_pass "-v 1.1.1 is rejected and ocp_version stays $VER"
else
	_fail "-v 1.1.1 should be rejected without writing ocp_version (exit $(_rc))"
	_show_err
fi

if [ -n "$VER" ]; then
	if _run "--version $VER" --version "$VER" --help; then
		_expect "$REPO/aba.conf" ocp_version "$VER"
	fi
	# -v is parsed before -c. The letter f must already mean fast, or the
	# version is looked up on a channel named "f".
	if _run "-v before -c f" -v "$VER" -c f --help; then
		_expect "$REPO/aba.conf" ocp_channel fast
		_expect "$REPO/aba.conf" ocp_version "$VER"
	fi
	# l is a version word, not a channel. -v must not look that name up.
	# _invoke restores the snapshot first, so the baseline is the snapshot.
	_ch_before=$(_val "$SNAP_ABA" ocp_channel)
	_ver_before=$(_val "$SNAP_ABA" ocp_version)
	_invoke -v l -c l --help
	if [ "$(_rc)" -ne 0 ] \
		&& grep -q 'wrong value \[l\] after option -c' "$WORK/err" \
		&& ! grep -q 'Failed after 3 attempts: curl' "$WORK/err" \
		&& [ "$(_val "$REPO/aba.conf" ocp_channel)" = "$_ch_before" ] \
		&& [ "$(_val "$REPO/aba.conf" ocp_version)" = "$_ver_before" ]
	then
		_pass "-c l is rejected before a version lookup"
	else
		_fail "-c l should be rejected before a version lookup (exit $(_rc))"
		_show_err
	fi
else
	_fail "aba.conf has no ocp_version to round-trip"
fi

# --- aba.conf --------------------------------------------------------------
if _run "aba.conf long flags" \
	--channel candidate \
	--base-domain Lab.Example \
	--machine-network 10.8.0.0/16 \
	--dns 10.1.0.8 10.1.0.9 \
	--ntp time.example.com \
	--gateway 10.8.0.1 \
	--platform kvm \
	--op-sets virt \
	--ops local-storage-operator \
	--verify off \
	--excl-platform true \
	--editor vi \
	--pull-secret "$SECRET" \
	--ask \
	--help
then
	_expect "$REPO/aba.conf" ocp_channel candidate
	_expect "$REPO/aba.conf" domain lab.example
	_expect "$REPO/aba.conf" machine_network 10.8.0.0/16
	_expect "$REPO/aba.conf" dns_servers 10.1.0.8,10.1.0.9
	_expect "$REPO/aba.conf" ntp_servers time.example.com
	_expect "$REPO/aba.conf" next_hop_address 10.8.0.1
	_expect "$REPO/aba.conf" platform kvm
	_expect "$REPO/aba.conf" op_sets virt
	_expect "$REPO/aba.conf" ops local-storage-operator
	_expect "$REPO/aba.conf" verify_conf off
	_expect "$REPO/aba.conf" excl_platform true
	_expect "$REPO/aba.conf" editor vi
	_expect "$REPO/aba.conf" pull_secret_file "$SECRET"
	_expect "$REPO/aba.conf" ask true
fi

# -d is removed before --ops reads its names. The placeholder keeps sync
# as the command. --help exits before make runs the mirror.
if _run "ops stops at -d and sync is the command" \
	--ops group-sync-operator -d mirror --dummy-not-used-opt sync --help
then
	_expect "$REPO/aba.conf" ops group-sync-operator
	if grep -q "Operator 'sync'" "$WORK/err"; then
		_fail "sync was parsed as an operator name"
	else
		_pass "sync was not stored as an operator"
	fi
fi

if _run "op-sets stops at -d and sync is the command" \
	--op-sets virt -d mirror sync --help
then
	_expect "$REPO/aba.conf" op_sets virt
fi

if _run "aba.conf short flags" \
	-c stable \
	-b Example.ORG \
	-M 10.9.0.0/20 \
	-N 10.2.0.8 \
	-T 10.2.0.9 \
	--gateway-ip 10.9.0.1 \
	-g 10.4.0.1 \
	-p bm \
	-P all \
	-O quay-operator \
	--verify conf \
	--excl-platform false \
	-e vi \
	-S "$SECRET" \
	-a \
	--domain example.com \
	--help
then
	_expect "$REPO/aba.conf" ocp_channel stable
	_expect "$REPO/aba.conf" domain example.com
	_expect "$REPO/aba.conf" machine_network 10.9.0.0/20
	_expect "$REPO/aba.conf" dns_servers 10.2.0.8
	_expect "$REPO/aba.conf" ntp_servers 10.2.0.9
	_expect "$REPO/aba.conf" next_hop_address 10.4.0.1
	_expect "$REPO/aba.conf" platform bm
	_expect "$REPO/aba.conf" op_sets all
	_expect "$REPO/aba.conf" ops quay-operator
	_expect "$REPO/aba.conf" verify_conf conf
	_expect "$REPO/aba.conf" excl_platform false
	_expect "$REPO/aba.conf" ask true
fi

if _run "--interactive" --interactive --help; then
	_expect "$REPO/aba.conf" ask true
fi

_prep=_ask_true
if _run "--noask" --noask --help; then
	_expect "$REPO/aba.conf" ask false
fi

_prep=_ask_true
if _run "--yes-permanent" --yes-permanent --help; then
	_expect "$REPO/aba.conf" ask false
fi

_prep=_ask_true
if _run "-Y" -Y --help; then
	_expect "$REPO/aba.conf" ask false
fi

# --- mirror.conf -----------------------------------------------------------
if _run "mirror.conf long flags" --dir mirror \
	--reg-user flaguser \
	--reg-port 8445 \
	--vendor docker \
	--data-dir "$WORK/regdata" \
	--reg-host registry.example.com \
	--reg-ssh-key "$KEY1" \
	--reg-ssh-user flagssh \
	--reg-path mirrorpath \
	--reg-password 'FlagPass.1' \
	--help
then
	_expect "$REPO/mirror/mirror.conf" reg_user flaguser
	_expect "$REPO/mirror/mirror.conf" reg_port 8445
	_expect "$REPO/mirror/mirror.conf" reg_vendor docker
	_expect "$REPO/mirror/mirror.conf" data_dir "$WORK/regdata"
	_expect "$REPO/mirror/mirror.conf" reg_host registry.example.com
	_expect "$REPO/mirror/mirror.conf" reg_ssh_key "$KEY1"
	_expect "$REPO/mirror/mirror.conf" reg_ssh_user flagssh
	_expect "$REPO/mirror/mirror.conf" reg_path /mirrorpath
	_expect "$REPO/mirror/mirror.conf" reg_pw "'FlagPass.1'"
fi

# A target with no path must not be stored. The graph is planted so this
# does not depend on the live Cincinnati cache.
_plant_nopath_graph() {
	local ch ver
	ch=$(_val "$REPO/aba.conf" ocp_channel)
	ver=$(_val "$REPO/aba.conf" ocp_version)
	[ -n "$ch" ] || ch=stable
	[ -n "$ver" ] || ver=4.22.22
	mkdir -p "$SANDBOX_HOME/.aba/cache"
	# Both versions are nodes and there is no edge, so the refusal is
	# "no path" rather than "source is not in the channel".
	printf '%s\n' "{\"nodes\":[{\"version\":\"$ver\"},{\"version\":\"5.0.9\"}],\"edges\":[]}" \
		>"$SANDBOX_HOME/.aba/cache/graph_ocp_${ch}-5.0_amd64.json"
}
_prep=_plant_nopath_graph
_invoke -d mirror --upgrade-to 5.0.9
if [ "$(_rc)" -eq 0 ]; then
	_fail "--upgrade-to 5.0.9 should abort (no path)"
	_show_err
else
	_pass "--upgrade-to 5.0.9 aborts when there is no path"
fi
_expect "$REPO/mirror/mirror.conf" ocp_upgrade_to ""

# A mirror directory with no mirror.conf is created, then the bad target
# is still refused. The created file must not record the target.
_no_mirror_conf() {
	_plant_nopath_graph
	rm -f "$REPO/mirror/mirror.conf"
}
_prep=_no_mirror_conf
_invoke -d mirror --upgrade-to 5.0.9
if [ "$(_rc)" -eq 0 ]; then
	_fail "--upgrade-to should abort when the target has no path"
	_show_err
else
	_pass "--upgrade-to aborts after creating mirror.conf"
fi
if [ -s "$REPO/mirror/mirror.conf" ]; then
	_pass "missing mirror.conf was created"
else
	_fail "mirror.conf was not created"
fi
_expect "$REPO/mirror/mirror.conf" ocp_upgrade_to ""

# A stored target stays when the new one has no path.
_keep_prior_target() {
	_plant_nopath_graph
	sed -i 's/^ocp_upgrade_to=.*/ocp_upgrade_to=4.22.21/' "$REPO/mirror/mirror.conf"
}
_prep=_keep_prior_target
_invoke -d mirror --upgrade-to 5.0.9
if [ "$(_rc)" -eq 0 ]; then
	_fail "--upgrade-to 5.0.9 should keep the stored target"
	_show_err
elif grep -q 'No upgrade path' "$WORK/err"; then
	_pass "--upgrade-to 5.0.9 aborts with no path"
else
	_fail "--upgrade-to 5.0.9 aborted without the no-path message"
	_show_err
fi
_expect "$REPO/mirror/mirror.conf" ocp_upgrade_to 4.22.21

if _run "mirror.conf short flags" -d mirror \
	-u aliasuser \
	-H mirror.example.com \
	-k "$KEY2" \
	-U aliasssh \
	--help
then
	_expect "$REPO/mirror/mirror.conf" reg_user aliasuser
	_expect "$REPO/mirror/mirror.conf" reg_host mirror.example.com
	_expect "$REPO/mirror/mirror.conf" reg_ssh_key "$KEY2"
	_expect "$REPO/mirror/mirror.conf" reg_ssh_user aliasssh
fi

if _run "--mirror-hostname" --dir mirror --mirror-hostname host3.example.com --help; then
	_expect "$REPO/mirror/mirror.conf" reg_host host3.example.com
fi

_invoke --reg-port 9 --help
if [ "$(_rc)" -ne 0 ]; then
	_pass "--reg-port outside a mirror directory is rejected"
	_unchanged "--reg-port outside a mirror directory"
else
	_fail "--reg-port outside a mirror directory was accepted"
fi

# A registered or installed registry locks vendor and port. Same value is allowed.
_prep_locked_reg() {
	mkdir -p "$SANDBOX_HOME/.aba/mirror/mirror"
	cat >"$SANDBOX_HOME/.aba/mirror/mirror/state.sh" <<EOF
reg_vendor=$1
reg_host=con4.example.com
reg_port=$2
EOF
}
_prep=_prep_locked_existing
_prep_locked_existing() { _prep_locked_reg existing 9444; }

_invoke --dir mirror --vendor docker --help
if [ "$(_rc)" -ne 0 ] && grep -q 'unregister' "$WORK/err" && grep -q 'reg_vendor is locked' "$WORK/err"; then
	_pass "--vendor refused while a registry is registered"
	_unchanged "--vendor while registered"
else
	_fail "--vendor while registered (exit $(_rc))"
	_show_err
fi

_prep=_prep_locked_existing
_invoke --dir mirror --reg-port 5002 --help
if [ "$(_rc)" -ne 0 ] && grep -q 'unregister' "$WORK/err" && grep -q 'reg_port is locked to' "$WORK/err"; then
	_pass "--reg-port refused while a registry is registered"
	_unchanged "--reg-port while registered"
else
	_fail "--reg-port while registered (exit $(_rc))"
	_show_err
fi

_prep=_prep_locked_existing
if _run "--reg-port same as registered state" --dir mirror --reg-port 9444 --help; then
	_expect "$REPO/mirror/mirror.conf" reg_port 9444
fi

_prep_locked_docker() { _prep_locked_reg docker 8443; }
_prep=_prep_locked_docker
_invoke --dir mirror --vendor quay --help
if [ "$(_rc)" -ne 0 ] && grep -q 'uninstall' "$WORK/err" && grep -q 'reg_vendor is locked' "$WORK/err"; then
	_pass "--vendor refused while a registry is installed"
	_unchanged "--vendor while installed"
else
	_fail "--vendor while installed (exit $(_rc))"
	_show_err
fi

rm -rf "$SANDBOX_HOME/.aba/mirror/mirror"

_invoke --dir mirror --data-dir relative --help
if [ "$(_rc)" -ne 0 ] && cmp -s "$SNAP_MIRROR" "$REPO/mirror/mirror.conf"; then
	_pass "--data-dir relative is rejected"
else
	_fail "--data-dir relative should be rejected without writing mirror.conf"
fi

# --- cluster.conf ----------------------------------------------------------
if _run "cluster.conf long flags" --dir cluster \
	--mcpu 8 \
	--mmem 16 \
	--wcpu 4 \
	--wmem 32 \
	--api-vip 10.0.0.8 \
	--ingress-vip 10.0.0.9 \
	--starting-ip 10.0.0.20 \
	--ports eth0 \
	--vlan 100 \
	--mac-prefix '52:54:00:xx:xx:' \
	--host-prefix 24 \
	--master-prefix mst \
	--worker-prefix wrk \
	--ssh-key "$KEY1" \
	--image-source proxy \
	--num-workers 5 \
	--num-masters 3 \
	--disk-hint /dev/sda \
	--bond-mode active-backup \
	--data-disk 100 \
	--help
then
	C=$REPO/cluster/cluster.conf
	_expect "$C" master_cpu_count 8
	_expect "$C" master_mem 16
	_expect "$C" worker_cpu_count 4
	_expect "$C" worker_mem 32
	_expect "$C" api_vip 10.0.0.8
	_expect "$C" ingress_vip 10.0.0.9
	_expect "$C" starting_ip 10.0.0.20
	_expect "$C" ports eth0
	_expect "$C" vlan 100
	_expect "$C" mac_prefix '52:54:00:xx:xx:'
	_expect "$C" hostPrefix 24
	_expect "$C" master_prefix mst
	_expect "$C" worker_prefix wrk
	_expect "$C" ssh_key_file "$KEY1"
	_expect "$C" image_source proxy
	_expect "$C" num_workers 5
	_expect "$C" num_masters 3
	_expect "$C" disk_hint /dev/sda
	_expect "$C" bond_mode active-backup
	_expect "$C" data_disk 100
fi

if _run "cluster.conf short and alias flags" --dir cluster \
	--master-cpu 9 \
	--master-memory 17 \
	--worker-cpu 5 \
	--worker-memory 33 \
	-A 10.0.0.08 \
	-G 10.0.0.19 \
	-i 10.0.0.21 \
	--disk-hint-master /dev/nvme0n1 \
	--disk-hint-worker /dev/sdb \
	--bond-mode-master 802.3ad \
	--bond-mode-worker balance-xor \
	--data-disk-gb 110 \
	-W 6 \
	--help
then
	C=$REPO/cluster/cluster.conf
	_expect "$C" master_cpu_count 9
	_expect "$C" master_mem 17
	_expect "$C" worker_cpu_count 5
	_expect "$C" worker_mem 33
	_expect "$C" api_vip 10.0.0.8
	_expect "$C" ingress_vip 10.0.0.19
	_expect "$C" starting_ip 10.0.0.21
	_expect "$C" disk_hint_master /dev/nvme0n1
	_expect "$C" disk_hint_worker /dev/sdb
	_expect "$C" bond_mode_master 802.3ad
	_expect "$C" bond_mode_worker balance-xor
	_expect "$C" data_disk 110
	_expect "$C" num_workers 6
fi

if _run "--mirror-name" --dir cluster --mirror-name enclave1 --help; then
	_expect "$REPO/cluster/cluster.conf" image_source enclave1
fi
if _run "--int-connection default" --dir cluster --int-connection --help; then
	_expect "$REPO/cluster/cluster.conf" image_source mirror
fi
if _run "-I p" --dir cluster -I p --help; then
	_expect "$REPO/cluster/cluster.conf" image_source proxy
fi

if _run "--vmware" --vmware "$VMW" --help; then
	cmp -s "$VMW" "$REPO/vmware.conf" && _pass "--vmware copies the file" || _fail "--vmware file mismatch"
fi
if _run "--vmw" --vmw "$VMW" --help; then
	cmp -s "$VMW" "$REPO/vmware.conf" && _pass "--vmw copies the file" || _fail "--vmw file mismatch"
fi
if _run "-V" -V "$VMW" --help; then
	cmp -s "$VMW" "$REPO/vmware.conf" && _pass "-V copies the file" || _fail "-V file mismatch"
fi
if _run "--kvm" --kvm "$KVM" --help; then
	cmp -s "$KVM" "$REPO/kvm.conf" && _pass "--kvm copies the file" || _fail "--kvm file mismatch"
fi
if _run "-K" -K "$KVM" --help; then
	cmp -s "$KVM" "$REPO/kvm.conf" && _pass "-K copies the file" || _fail "-K file mismatch"
fi

# Flags that only select make behaviour. --help exits before make runs,
# so the effect we can see is: accepted, and no config file changes.
_same "behaviour switches" \
	--quiet --info --debug --light --lite --delete-data \
	--yes --shell --force --wait --workers --masters --start \
	--dry-run --validate --skip-day2 --allow-not-recommended \
	--primed --all --retry 2 --help

_same "short behaviour switches" -q -D -f -w -y -r 4 -h

_same "make arguments" \
	--out "$WORK/bundleout" \
	-o "$WORK/bundleout" \
	--cmd get \
	--to 1.2.3 \
	--pull-secret-mirror "$SECRET" \
	--ca-cert "$SECRET" \
	cluster --name flagcl -n flagcl2 -t sno --type compact --step save -s save \
	--help

_invoke --pull-secret-mirror "$WORK/no-such-secret" --help
if [ "$(_rc)" -ne 0 ]; then
	_pass "--pull-secret-mirror missing file is rejected"
else
	_fail "--pull-secret-mirror missing file was accepted"
fi

_invoke --ca-cert "$WORK/no-such-ca" --help
if [ "$(_rc)" -ne 0 ]; then
	_pass "--ca-cert missing file is rejected"
else
	_fail "--ca-cert missing file was accepted"
fi

# A missing -d name with a state backup is recreated at that path.
mkdir -p "$SANDBOX_HOME/.aba/clusters/ghost.example.com/backup"
printf '%s\n' 'cluster_name=ghost' 'base_domain=example.com' >"$SANDBOX_HOME/.aba/clusters/ghost.example.com/state.sh"
printf '%s\n' 'cluster_name=ghost' >"$SANDBOX_HOME/.aba/clusters/ghost.example.com/backup/cluster.conf"
_invoke --dir ghost info
if [ -s "$REPO/ghost/cluster.conf" ] && grep -qx 'cluster_name=ghost' "$REPO/ghost/cluster.conf"; then
	_pass "--dir missing cluster is recreated from its state backup"
else
	_fail "--dir missing cluster was not recreated from state"
	_show_err
fi
_invoke --dir no-such-cluster-name info
if [ "$(_rc)" -ne 0 ] && [ ! -d "$REPO/no-such-cluster-name" ]; then
	_pass "--dir missing name with no backup aborts"
else
	_fail "--dir missing name with no backup rc=$(_rc)"
fi
# From a mirror dir the same backup must not create mirror/<name>.
mkdir -p "$SANDBOX_HOME/.aba/clusters/sidecluster.example.com/backup"
printf '%s\n' 'cluster_name=sidecluster' 'base_domain=example.com' >"$SANDBOX_HOME/.aba/clusters/sidecluster.example.com/state.sh"
printf '%s\n' 'cluster_name=sidecluster' >"$SANDBOX_HOME/.aba/clusters/sidecluster.example.com/backup/cluster.conf"
(
	cd "$REPO/mirror" || exit 97
	env -u ABA_ROOT HOME="$SANDBOX_HOME" ABA_DO_NOT_UPDATE=1 ABA_CACHE_TTL=10000h \
		timeout 40 "$REPO/scripts/aba.sh" --dir sidecluster info
) >"$WORK/out" 2>"$WORK/err"
printf '%s\n' "$?" >"$WORK/rc"
if [ "$(_rc)" -ne 0 ] && [ ! -d "$REPO/mirror/sidecluster" ] && [ ! -d "$REPO/sidecluster" ]; then
	_pass "--dir from a mirror dir does not recreate a cluster there"
else
	_fail "--dir from a mirror dir rc=$(_rc) mirror/sidecluster=$(test -d "$REPO/mirror/sidecluster" && echo yes || echo no)"
	_show_err
fi

# image add: repo root writes the repo file. A mirror directory writes its own.
_invoke image add registry.redhat.io/ubi9/ubi:latest
if [ "$(_rc)" -eq 0 ] && grep -qxF 'registry.redhat.io/ubi9/ubi:latest' "$REPO/images.conf"; then
	_pass "image add from the repo root writes images.conf"
else
	_fail "image add from the repo root did not write images.conf"
fi
(
	cd "$REPO/mirror" || exit 97
	env -u ABA_ROOT HOME="$SANDBOX_HOME" ABA_DO_NOT_UPDATE=1 ABA_CACHE_TTL=10000h \
		timeout 40 "$REPO/scripts/aba.sh" image add docker.io/library/nginx:latest
) >"$WORK/out" 2>"$WORK/err"
printf '%s\n' "$?" >"$WORK/rc"
if [ "$(_rc)" -eq 0 ] && grep -qxF 'docker.io/library/nginx:latest' "$REPO/mirror/images.conf" \
	&& ! grep -qxF 'docker.io/library/nginx:latest' "$REPO/images.conf"; then
	_pass "image add inside a mirror dir writes that images.conf"
else
	_fail "image add inside a mirror dir wrote the wrong images.conf"
	_show_err
fi
(
	cd "$REPO/mirror" || exit 97
	env -u ABA_ROOT HOME="$SANDBOX_HOME" ABA_DO_NOT_UPDATE=1 ABA_CACHE_TTL=10000h \
		timeout 40 "$REPO/scripts/aba.sh" -d mirror image add docker.io/library/nginx:latest
) >"$WORK/out" 2>"$WORK/err"
printf '%s\n' "$?" >"$WORK/rc"
if [ "$(_rc)" -ne 0 ]; then
	_pass "-d mirror from inside the mirror dir is rejected"
else
	_fail "-d mirror from inside the mirror dir was accepted"
fi

# --image and --image-set write the one selected images.conf and stop
# when no command follows. A bad ref writes nothing.
rm -f "$REPO/images.conf" "$REPO/mirror/images.conf"
_invoke --image quay.io/acme/api:1.2 --image quay.io/acme/worker:4.0
if [ "$(_rc)" -eq 0 ] \
	&& [ "$(grep -cxF 'quay.io/acme/api:1.2' "$REPO/images.conf")" -eq 1 ] \
	&& [ "$(grep -cxF 'quay.io/acme/worker:4.0' "$REPO/images.conf")" -eq 1 ]; then
	_pass "--image appends each ref to the repo images.conf"
else
	_fail "--image append rc=$(_rc)"
	_show_err
fi
_invoke --image quay.io/acme/api:1.2 --image quay.io/acme/worker:4.0
if [ "$(_rc)" -eq 0 ] \
	&& [ "$(grep -cxF 'quay.io/acme/api:1.2' "$REPO/images.conf")" -eq 1 ] \
	&& [ "$(grep -cxF 'quay.io/acme/worker:4.0' "$REPO/images.conf")" -eq 1 ]; then
	_pass "--image does not duplicate a ref already present"
else
	_fail "--image dedupe rc=$(_rc)"
fi
rm -f "$REPO/images.conf"
_invoke --img quay.io/acme/api:1.2
if [ "$(_rc)" -eq 0 ] && grep -qxF 'quay.io/acme/api:1.2' "$REPO/images.conf"; then
	_pass "--img writes the same images.conf line as --image"
else
	_fail "--img rc=$(_rc)"
	_show_err
fi
printf '%s\n' 'registry.redhat.io/ubi9/ubi:latest' >"$REPO/images.conf"
_invoke --image notvalid
if [ "$(_rc)" -ne 0 ] && [ "$(cat "$REPO/images.conf")" = "registry.redhat.io/ubi9/ubi:latest" ]; then
	_pass "a bad --image ref leaves images.conf unchanged"
else
	_fail "bad --image ref rc=$(_rc)"
	_show_err
fi
_invoke --image
if [ "$(_rc)" -ne 0 ] && [ "$(cat "$REPO/images.conf")" = "registry.redhat.io/ubi9/ubi:latest" ]; then
	_pass "--image with no value is rejected"
else
	_fail "--image with no value rc=$(_rc)"
fi
rm -f "$REPO/images.conf" "$REPO/mirror/images.conf"
_invoke -d mirror --image docker.io/library/nginx:latest
if [ "$(_rc)" -eq 0 ] && grep -qxF 'docker.io/library/nginx:latest' "$REPO/mirror/images.conf" \
	&& [ ! -f "$REPO/images.conf" ]; then
	_pass "-d mirror --image writes mirror/images.conf only"
else
	_fail "-d mirror --image rc=$(_rc) repo=$(test -f "$REPO/images.conf" && echo yes || echo no)"
	_show_err
fi
_invoke -d mirror image list
if [ "$(_rc)" -eq 0 ] && grep -q 'docker.io/library/nginx:latest' "$WORK/out"; then
	_pass "image list uses the same mirror file as --image"
else
	_fail "image list did not show the mirror image rc=$(_rc)"
	_show_err
fi
rm -f "$REPO/images.conf" "$REPO/mirror/images.conf"
_invoke --image-set virt
if [ "$(_rc)" -eq 0 ] && grep -q '^# image-set: virt$' "$REPO/images.conf" \
	&& grep -qxF 'registry.redhat.io/rhel9/rhel-guest-image:latest' "$REPO/images.conf"; then
	_pass "--image-set virt writes the virt marker block"
else
	_fail "--image-set virt rc=$(_rc)"
	_show_err
fi
_invoke --img-set virt
if [ "$(_rc)" -eq 0 ] && [ "$(grep -c '^# image-set: virt$' "$REPO/images.conf")" -eq 1 ]; then
	_pass "--img-set virt replaces the same block"
else
	_fail "--img-set virt rc=$(_rc) markers=$(grep -c '^# image-set: virt$' "$REPO/images.conf" 2>/dev/null || echo 0)"
	_show_err
fi
rm -f "$REPO/images.conf" "$REPO/mirror/data/imageset-config.yaml"
_chan=$(_val "$SNAP_ABA" ocp_channel)
_invoke --channel "$_chan" --version "$VER" --op-sets virt --image quay.io/acme/api:1.2 --image-set virt
if [ "$(_rc)" -eq 0 ] \
	&& grep -qxF 'quay.io/acme/api:1.2' "$REPO/images.conf" \
	&& grep -q '^# image-set: virt$' "$REPO/images.conf" \
	&& grep -q "^op_sets=virt" "$REPO/aba.conf" \
	&& grep -q "^ocp_channel=$_chan" "$REPO/aba.conf" \
	&& grep -q "^ocp_version=$VER" "$REPO/aba.conf" \
	&& [ ! -f "$REPO/mirror/data/imageset-config.yaml" ]; then
	_pass "release, operators, --image, and --image-set write config and do not start a sync"
else
	_fail "combined flags rc=$(_rc) channel=$_chan version=$VER"
	_show_err
fi
rm -f "$REPO/images.conf"
_invoke --image quay.io/acme/api:1.2 info
if grep -qxF 'quay.io/acme/api:1.2' "$REPO/images.conf" \
	&& ! grep -qxF 'info' "$REPO/images.conf" \
	&& ! grep -q 'Invalid image reference: info' "$WORK/err"; then
	_pass "the word after --image stays the command"
else
	_fail "command after --image was treated as an image rc=$(_rc)"
	_show_err
fi
rm -f "$REPO/images.conf" "$REPO/mirror/images.conf"
_invoke --imageset-import virt
if [ "$(_rc)" -ne 0 ] && [ ! -f "$REPO/images.conf" ]; then
	_pass "--imageset-import is the user image set file, not a curated set"
else
	_fail "--imageset-import virt rc=$(_rc)"
	_show_err
fi

# --images takes every following ref and stops before a word that is not one.
# `info` stands in for `isc`: same stop, and it does not download catalogs.
rm -f "$REPO/images.conf"
_invoke --images quay.io/acme/api:1.2 quay.io/acme/worker:4.0 info
if grep -qxF 'quay.io/acme/api:1.2' "$REPO/images.conf" \
	&& grep -qxF 'quay.io/acme/worker:4.0' "$REPO/images.conf" \
	&& ! grep -qxF 'info' "$REPO/images.conf" \
	&& ! grep -q 'Invalid image reference' "$WORK/err"; then
	_pass "--images writes each ref and leaves the command"
else
	_fail "--images list rc=$(_rc)"
	_show_err
fi
rm -f "$REPO/images.conf"
_invoke --images quay.io/acme/api:1.2 --image quay.io/acme/worker:4.0
if [ "$(_rc)" -eq 0 ] \
	&& grep -qxF 'quay.io/acme/api:1.2' "$REPO/images.conf" \
	&& grep -qxF 'quay.io/acme/worker:4.0' "$REPO/images.conf"; then
	_pass "--images leaves the next flag for the parser"
else
	_fail "--images then --image rc=$(_rc)"
	_show_err
fi
rm -f "$REPO/images.conf"
_invoke --imgs quay.io/acme/api:1.2
if [ "$(_rc)" -eq 0 ] && grep -qxF 'quay.io/acme/api:1.2' "$REPO/images.conf"; then
	_pass "--imgs writes the same images.conf line as --image"
else
	_fail "--imgs rc=$(_rc)"
	_show_err
fi
printf '%s\n' 'registry.redhat.io/ubi9/ubi:latest' >"$REPO/images.conf"
_invoke --images
if [ "$(_rc)" -ne 0 ] && [ "$(cat "$REPO/images.conf")" = "registry.redhat.io/ubi9/ubi:latest" ]; then
	_pass "--images with no ref is rejected and does not clear images.conf"
else
	_fail "--images with no ref rc=$(_rc)"
	_show_err
fi
_invoke --images notvalid
if [ "$(_rc)" -ne 0 ] && [ "$(cat "$REPO/images.conf")" = "registry.redhat.io/ubi9/ubi:latest" ] \
	&& ! grep -q 'Invalid image reference' "$WORK/err"; then
	_pass "--images stops before a non-ref and does not abort as a bad image"
else
	_fail "--images notvalid rc=$(_rc)"
	_show_err
fi
rm -f "$REPO/images.conf"
_invoke --image-sets virt ocp
if [ "$(_rc)" -eq 0 ] && grep -q '^# image-set: virt$' "$REPO/images.conf" \
	&& grep -q '^# image-set: ocp$' "$REPO/images.conf"; then
	_pass "--image-sets writes each curated set"
else
	_fail "--image-sets rc=$(_rc)"
	_show_err
fi
rm -f "$REPO/images.conf"
_invoke --img-sets virt ocp info
if grep -q '^# image-set: virt$' "$REPO/images.conf" \
	&& grep -q '^# image-set: ocp$' "$REPO/images.conf" \
	&& ! grep -q "Failed to add image set 'info'" "$WORK/err"; then
	_pass "--img-sets leaves a non-set as the command"
else
	_fail "--img-sets command rc=$(_rc)"
	_show_err
fi
printf '%s\n' '# keep' >"$REPO/images.conf"
_invoke --img-sets
if [ "$(_rc)" -ne 0 ] && [ "$(cat "$REPO/images.conf")" = "# keep" ]; then
	_pass "--img-sets with no set is rejected and does not clear images.conf"
else
	_fail "--img-sets with no set rc=$(_rc)"
	_show_err
fi
rm -f "$REPO/images.conf"
_invoke --img-sets virt notaset
if grep -q '^# image-set: virt$' "$REPO/images.conf" \
	&& ! grep -q "Failed to add image set 'notaset'" "$WORK/err"; then
	_pass "--img-sets stops before an unknown set instead of rejecting it"
else
	_fail "--img-sets unknown rc=$(_rc)"
	_show_err
fi

# --op and --op-set take one value and replace ops= / op_sets= for this run.
# A bad name writes nothing. The word after the flag stays the command.
_seed_ops() { sed -i -E 's/^ops=.*/ops=old-operator/' "$REPO/aba.conf"; }
_seed_sets() { sed -i -E 's/^op_sets=.*/op_sets=virt/' "$REPO/aba.conf"; }
_prep=_seed_ops
_invoke --op local-storage-operator --op web-terminal
if [ "$(_rc)" -eq 0 ] && [ "$(_val "$REPO/aba.conf" ops)" = "local-storage-operator,web-terminal" ] \
	&& cmp -s "$SNAP_MIRROR" "$REPO/mirror/mirror.conf"; then
	_pass "--op replaces ops= with each flag, in order"
else
	_fail "--op list rc=$(_rc) ops=$(_val "$REPO/aba.conf" ops)"
	_show_err
fi
_prep=_seed_ops
_invoke --op
if [ "$(_rc)" -ne 0 ] && [ "$(_val "$REPO/aba.conf" ops)" = "old-operator" ]; then
	_pass "--op with no value is rejected"
else
	_fail "--op with no value rc=$(_rc) ops=$(_val "$REPO/aba.conf" ops)"
	_show_err
fi
_prep=_seed_ops
_invoke --op Not_Valid
if [ "$(_rc)" -ne 0 ] && [ "$(_val "$REPO/aba.conf" ops)" = "old-operator" ]; then
	_pass "a bad --op name leaves ops= unchanged"
else
	_fail "bad --op rc=$(_rc) ops=$(_val "$REPO/aba.conf" ops)"
	_show_err
fi
_prep=_seed_ops
_invoke --op cluster-logging:stable-6.6 --op web-terminal
if [ "$(_rc)" -eq 0 ] && [ "$(_val "$REPO/aba.conf" ops)" = "cluster-logging:stable-6.6,web-terminal" ]; then
	_pass "--op name:channel is written as typed"
else
	_fail "--op name:channel rc=$(_rc) ops=$(_val "$REPO/aba.conf" ops)"
	_show_err
fi
_prep=_seed_ops
_invoke --op cluster-logging:
if [ "$(_rc)" -ne 0 ] && [ "$(_val "$REPO/aba.conf" ops)" = "old-operator" ]; then
	_pass "--op with an empty channel leaves ops= unchanged"
else
	_fail "--op empty channel rc=$(_rc) ops=$(_val "$REPO/aba.conf" ops)"
	_show_err
fi
_invoke --op local-storage-operator info
if [ "$(_val "$REPO/aba.conf" ops)" = "local-storage-operator" ] \
	&& ! grep -q "invalid operator name 'info'" "$WORK/err"; then
	_pass "the word after --op stays the command"
else
	_fail "command after --op was treated as an operator rc=$(_rc) ops=$(_val "$REPO/aba.conf" ops)"
	_show_err
fi
_invoke -d mirror --op local-storage-operator
if [ "$(_rc)" -eq 0 ] && [ "$(_val "$REPO/aba.conf" ops)" = "local-storage-operator" ] \
	&& cmp -s "$SNAP_MIRROR" "$REPO/mirror/mirror.conf"; then
	_pass "-d mirror --op writes aba.conf, not mirror.conf"
else
	_fail "-d --op rc=$(_rc) ops=$(_val "$REPO/aba.conf" ops)"
	_show_err
fi
_prep=_seed_sets
_invoke --op-set virt --op-set ocp
if [ "$(_rc)" -eq 0 ] && [ "$(_val "$REPO/aba.conf" op_sets)" = "virt,ocp" ]; then
	_pass "--op-set replaces op_sets= with each flag, in order"
else
	_fail "--op-set list rc=$(_rc) op_sets=$(_val "$REPO/aba.conf" op_sets)"
	_show_err
fi
_prep=_seed_sets
_invoke --op-set
if [ "$(_rc)" -ne 0 ] && [ "$(_val "$REPO/aba.conf" op_sets)" = "virt" ]; then
	_pass "--op-set with no value is rejected"
else
	_fail "--op-set with no value rc=$(_rc) op_sets=$(_val "$REPO/aba.conf" op_sets)"
	_show_err
fi
_prep=_seed_sets
_invoke --op-set nosuch-set
if [ "$(_rc)" -ne 0 ] && [ "$(_val "$REPO/aba.conf" op_sets)" = "virt" ]; then
	_pass "an unknown --op-set leaves op_sets= unchanged"
else
	_fail "unknown --op-set rc=$(_rc) op_sets=$(_val "$REPO/aba.conf" op_sets)"
	_show_err
fi
_invoke --op-sets virt --op-set ocp
if [ "$(_rc)" -eq 0 ] && [ "$(_val "$REPO/aba.conf" op_sets)" = "virt,ocp" ]; then
	_pass "--op-set appends to the --op-sets list in the same command"
else
	_fail "--op-sets then --op-set rc=$(_rc) op_sets=$(_val "$REPO/aba.conf" op_sets)"
	_show_err
fi
_invoke --op-set virt --op-sets ocp
if [ "$(_rc)" -eq 0 ] && [ "$(_val "$REPO/aba.conf" op_sets)" = "ocp" ]; then
	_pass "--op-sets replaces names already given with --op-set"
else
	_fail "--op-set then --op-sets rc=$(_rc) op_sets=$(_val "$REPO/aba.conf" op_sets)"
	_show_err
fi
_prep=_seed_sets
_invoke --op-sets
if [ "$(_rc)" -eq 0 ] && [ -z "$(_val "$REPO/aba.conf" op_sets)" ]; then
	_pass "--op-sets with no name still clears op_sets="
else
	_fail "--op-sets clear rc=$(_rc) op_sets=$(_val "$REPO/aba.conf" op_sets)"
	_show_err
fi

# The long names are the same flags. A list still stops only at the next flag.
_invoke --operator local-storage-operator
if [ "$(_rc)" -eq 0 ] && [ "$(_val "$REPO/aba.conf" ops)" = "local-storage-operator" ]; then
	_pass "--operator is --op"
else
	_fail "--operator rc=$(_rc) ops=$(_val "$REPO/aba.conf" ops)"
	_show_err
fi
_invoke --operators local-storage-operator web-terminal
if [ "$(_rc)" -eq 0 ] && [ "$(_val "$REPO/aba.conf" ops)" = "local-storage-operator,web-terminal" ]; then
	_pass "--operators is --ops"
else
	_fail "--operators rc=$(_rc) ops=$(_val "$REPO/aba.conf" ops)"
	_show_err
fi
_invoke --operators web-terminal isc
if [ "$(_rc)" -eq 0 ] && [ "$(_val "$REPO/aba.conf" ops)" = "web-terminal,isc" ]; then
	_pass "--operators still stores a following command name"
else
	_fail "--operators isc rc=$(_rc) ops=$(_val "$REPO/aba.conf" ops)"
	_show_err
fi
_invoke --operators local-storage-operator --operator web-terminal
if [ "$(_rc)" -eq 0 ] && [ "$(_val "$REPO/aba.conf" ops)" = "local-storage-operator,web-terminal" ]; then
	_pass "--operator appends to --operators in the same command"
else
	_fail "--operators then --operator rc=$(_rc) ops=$(_val "$REPO/aba.conf" ops)"
	_show_err
fi
_invoke --operator web-terminal --operators local-storage-operator
if [ "$(_rc)" -eq 0 ] && [ "$(_val "$REPO/aba.conf" ops)" = "local-storage-operator" ]; then
	_pass "--operators replaces names already given with --operator"
else
	_fail "--operator then --operators rc=$(_rc) ops=$(_val "$REPO/aba.conf" ops)"
	_show_err
fi
_invoke --operator-set virt
if [ "$(_rc)" -eq 0 ] && [ "$(_val "$REPO/aba.conf" op_sets)" = "virt" ]; then
	_pass "--operator-set is --op-set"
else
	_fail "--operator-set rc=$(_rc) op_sets=$(_val "$REPO/aba.conf" op_sets)"
	_show_err
fi
_invoke --operator-sets virt ocp
if [ "$(_rc)" -eq 0 ] && [ "$(_val "$REPO/aba.conf" op_sets)" = "virt,ocp" ]; then
	_pass "--operator-sets is --op-sets"
else
	_fail "--operator-sets rc=$(_rc) op_sets=$(_val "$REPO/aba.conf" op_sets)"
	_show_err
fi
_invoke --operator-sets virt --operator-set ocp
if [ "$(_rc)" -eq 0 ] && [ "$(_val "$REPO/aba.conf" op_sets)" = "virt,ocp" ]; then
	_pass "--operator-set appends to --operator-sets in the same command"
else
	_fail "--operator-sets then --operator-set rc=$(_rc) op_sets=$(_val "$REPO/aba.conf" op_sets)"
	_show_err
fi

# --arch is this command only. It is not stored. Help exits before make.
_same "--arch on bundle" --arch s390x bundle --help
_invoke --arch s390x
if [ "$(_rc)" -ne 0 ] && grep -q 'applies to bundle, save, and sync' "$WORK/err"; then
	_pass "--arch without bundle, save, or sync is rejected"
else
	_fail "--arch without a mirror command rc=$(_rc)"
	_show_err
fi

# --- every parser flag was exercised ---------------------------------------
grep -oE '"-{1,2}[A-Za-z][A-Za-z0-9-]*"' "$REPO/scripts/aba.sh" | tr -d '"' | sort -u >"$WORK/parser"
sort -u "$WORK/covered" >"$WORK/covered.u"
missing=$(comm -23 "$WORK/parser" "$WORK/covered.u")
if [ -z "$missing" ]; then
	_pass "every flag named in scripts/aba.sh was exercised"
else
	_fail "flags never passed to aba:"
	printf '    %s\n' $missing
fi

# --- bastion files ---------------------------------------------------------
if [ -n "$H_ABA" ]; then
	if [ "$(_hash "$ROOT/aba.conf")" = "$H_ABA" ]; then
		_pass "bastion aba.conf unchanged"
	else
		_fail "bastion aba.conf was modified"
	fi
fi
if [ -n "$H_MIRROR" ]; then
	if [ "$(_hash "$ROOT/mirror/mirror.conf")" = "$H_MIRROR" ]; then
		_pass "bastion mirror.conf unchanged"
	else
		_fail "bastion mirror.conf was modified"
	fi
fi
if [ -n "$H_BIN" ]; then
	if [ "$(_hash "$ORIG_HOME/bin/aba")" = "$H_BIN" ]; then
		_pass "bastion ~/bin/aba unchanged"
	else
		_fail "bastion ~/bin/aba was modified"
	fi
fi

echo
echo "Results: $pass passed, $fail failed"
exit "$fail"
