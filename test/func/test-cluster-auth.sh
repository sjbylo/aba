#!/bin/bash
# Cluster oc commands use a private kubeconfig whose context is the install
# certificate. Detection does not run unless an install was started.
# No cluster is contacted: oc and the API check are local stand-ins.

set -eo pipefail

cd "$(dirname "$0")/../.."
export ABA_ROOT=$PWD

pass=0
fail=0
_pass() { pass=$(( pass + 1 )); printf '  PASS  %s\n' "$*"; }
_fail() { fail=$(( fail + 1 )); printf '  FAIL  %s\n' "$*"; }

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

export HOME=$work/home
mkdir -p "$HOME"
bindir=$work/bin
mkdir -p "$bindir"
export OC_LOG=$work/oc.log
cat > "$bindir/oc" << 'EOF'
#!/bin/bash
printf '%s\n' "$*" >> "$OC_LOG"
if [ "$1" = config ] && [ "$2" = get-contexts ]; then
	grep -q 'name: admin' "$KUBECONFIG" && echo admin
	exit 0
fi
if [ "$1" = config ] && [ "$2" = use-context ]; then
	sed -i 's/^current-context:.*/current-context: admin/' "$KUBECONFIG"
	exit 0
fi
if [ "$1" = whoami ]; then
	grep -q '^auth: bad$' "$KUBECONFIG" && exit 1
	echo system:admin
	exit 0
fi
if [ "$1" = version ]; then
	[ "${OC_VERSION_OK:-}" = 1 ] && exit 0
	exit 1
fi
exit 0
EOF
chmod 755 "$bindir/oc"
export PATH="$bindir:$PATH"

source "$ABA_ROOT/scripts/include_all.sh"

# Exit status stand-in for cluster_api_reachable: 0 is up, 1 is down.
_api_rc=1
cluster_api_reachable() { return "$_api_rc"; }

_write_kc() {
	local path="$1" ctx="$2" auth="$3"
	mkdir -p "$(dirname "$path")"
	cat > "$path" << EOF
current-context: $ctx
contexts:
- name: admin
- name: kube:admin
auth: $auth
EOF
}

# --- private copy selects admin and does not touch the stored file ---
c1=$work/c1
mkdir -p "$c1"
_write_kc "$c1/iso-agent-based/auth/kubeconfig" "kube:admin" live
src_sum=$(cksum "$c1/iso-agent-based/auth/kubeconfig")
_api_rc=1
(
	cd "$c1"
	use_cluster_auth --keep
	printf '%s\n' "$KUBECONFIG" > "$work/kc1"
	use_cluster_auth --keep
	printf '%s\n' "$KUBECONFIG" > "$work/kc1b"
)
kc1=$(cat "$work/kc1")
kc1b=$(cat "$work/kc1b")
mode=$(stat -c %a "$kc1")
ctx=$(grep '^current-context:' "$kc1" | awk '{print $2}')
if [ "$kc1" = "$c1/iso-agent-based/kubeconfig" ] && [ "$kc1b" = "$kc1" ] \
	&& [ "$mode" = 600 ] && [ "$ctx" = admin ] \
	&& [ "$(cksum "$c1/iso-agent-based/auth/kubeconfig")" = "$src_sum" ] \
	&& grep -q '^auth: live$' "$kc1"; then
	_pass "shell kubeconfig is the same cluster file, mode 600, stored file unchanged"
else
	_fail "shell kubeconfig is the same cluster file, mode 600, stored file unchanged"
fi
# A fresh process has no EXIT trap, so the hidden copy is removed on exit.
# The test harness already has one, and that blocks the cleanup trap.
kc_hidden=$(bash --noprofile --norc -c '
	set -e
	source "$ABA_ROOT/scripts/include_all.sh"
	cluster_api_reachable() { return 1; }
	cd "$1"
	use_cluster_auth
	printf "%s\n" "$KUBECONFIG"
' bash "$c1")
if [ ! -f "$kc_hidden" ] && [[ "$kc_hidden" == "$HOME/.aba/tmp/"* ]] \
	&& [ "$(stat -c %a "$HOME/.aba/tmp")" = 700 ] \
	&& [ -f "$c1/iso-agent-based/kubeconfig" ]; then
	_pass "hidden copy is removed and the cluster file stays"
else
	_fail "hidden copy is removed and the cluster file stays"
fi

# A non-keep copy arms an EXIT trap for that path only. aba shell's --keep
# file in the same process must still be there after the process exits.
(
	cd "$c1"
	use_cluster_auth
	release_cluster_auth
	use_cluster_auth --keep
	printf '%s\n' "$KUBECONFIG" > "$work/kept"
)
kept=$(cat "$work/kept")
if [ -f "$kept" ] && grep -q '^auth: live$' "$kept"; then
	_pass "aba shell copy survives the exit trap of an earlier working copy"
else
	_fail "aba shell copy survives the exit trap of an earlier working copy"
fi

# --- API down: do not replace the copy with auth.backup ---
c2=$work/c2
mkdir -p "$c2"
_write_kc "$c2/iso-agent-based/auth/kubeconfig" "kube:admin" live
_write_kc "$c2/iso-agent-based/auth.backup/kubeconfig" admin backup
_api_rc=1
(
	cd "$c2"
	use_cluster_auth --keep
	printf '%s\n' "$KUBECONFIG" > "$work/kc2"
)
kc2=$(cat "$work/kc2")
if grep -q '^auth: live$' "$kc2" && ! grep -q '^auth: backup$' "$kc2"; then
	_pass "API down does not switch to auth.backup"
else
	_fail "API down does not switch to auth.backup"
fi

# Startup arms the copy while the API is down, then retries once it is up.
c2b=$work/c2b
mkdir -p "$c2b"
_write_kc "$c2b/iso-agent-based/auth/kubeconfig" "kube:admin" bad
_write_kc "$c2b/iso-agent-based/auth.backup/kubeconfig" admin good
_api_rc=1
(
	cd "$c2b"
	use_cluster_auth --keep
	printf '%s\n' "$KUBECONFIG" > "$work/kc2b"
)
kc2b=$(cat "$work/kc2b")
if ! grep -q '^auth: bad$' "$kc2b"; then
	_fail "backup is tried again after the API comes up"
else
	_api_rc=0
	( cd "$c2b" && _aba_auth_try_backup "$kc2b" )
	if ! grep -q '^auth: bad$' "$kc2b" && grep -q '^auth: good$' "$kc2b" \
		&& grep -q '^current-context: admin$' "$kc2b"; then
		_pass "backup is tried again after the API comes up"
	else
		_fail "backup is tried again after the API comes up"
	fi
fi

# --- API up and the certificate is rejected: use auth.backup once ---
c3=$work/c3
mkdir -p "$c3"
_write_kc "$c3/iso-agent-based/auth/kubeconfig" "kube:admin" bad
_write_kc "$c3/iso-agent-based/auth.backup/kubeconfig" admin good
bad_sum=$(cksum "$c3/iso-agent-based/auth/kubeconfig")
_api_rc=0
(
	cd "$c3"
	use_cluster_auth --keep
	printf '%s\n' "$KUBECONFIG" > "$work/kc3"
)
kc3=$(cat "$work/kc3")
if grep -q '^auth: good$' "$kc3" && grep -q '^current-context: admin$' "$kc3" \
	&& [ "$(cksum "$c3/iso-agent-based/auth/kubeconfig")" = "$bad_sum" ]; then
	_pass "rejected admin certificate falls back to auth.backup"
else
	_fail "rejected admin certificate falls back to auth.backup"
fi

# aba shell prints the installer file. It does not ask the API whether to swap.
c3s=$work/c3s
mkdir -p "$c3s"
_write_kc "$c3s/iso-agent-based/auth/kubeconfig" "kube:admin" bad
_write_kc "$c3s/iso-agent-based/auth.backup/kubeconfig" admin good
bad_sum=$(cksum "$c3s/iso-agent-based/auth/kubeconfig")
_api_rc=0
: > "$OC_LOG"
(
	cd "$c3s"
	use_cluster_auth --keep --no-api
	printf '%s\n' "$KUBECONFIG" > "$work/kc3s"
)
kc3s=$(cat "$work/kc3s")
if grep -q '^auth: bad$' "$kc3s" && ! grep -q '^auth: good$' "$kc3s" \
	&& grep -q '^current-context: admin$' "$kc3s" \
	&& [ "$(cksum "$c3s/iso-agent-based/auth/kubeconfig")" = "$bad_sum" ] \
	&& ! grep -q whoami "$OC_LOG"; then
	_pass "aba shell does not contact the API"
else
	_fail "aba shell does not contact the API"
fi

# --- aba login must not aim oc login at a stored kubeconfig ---
clogin=$work/login
mkdir -p "$clogin/iso-agent-based/auth"
printf '%s\n' 'cluster_name=logintest' 'base_domain=example.com' > "$clogin/cluster.conf"
printf '%s\n' 'login-test-secret' > "$clogin/iso-agent-based/auth/kubeadmin-password"
_write_kc "$clogin/iso-agent-based/auth/kubeconfig" admin live
stored="$clogin/iso-agent-based/auth/kubeconfig"
out=$(cd "$clogin" && KUBECONFIG="$stored" "$ABA_ROOT/scripts/show-cluster-login.sh")
if printf '%s\n' "$out" | grep -q -- "--kubeconfig $HOME/.kube/config" \
	&& ! printf '%s\n' "$out" | grep -q 'iso-agent-based/auth/kubeconfig' \
	&& ! printf '%s\n' "$out" | grep -q '.aba/clusters/'; then
	_pass "aba login redirects a stored KUBECONFIG to ~/.kube/config"
else
	_fail "aba login redirects a stored KUBECONFIG to ~/.kube/config"
fi
out=$(cd "$clogin" && env -u KUBECONFIG "$ABA_ROOT/scripts/show-cluster-login.sh")
if ! printf '%s\n' "$out" | grep -q -- '--kubeconfig'; then
	_pass "aba login with no KUBECONFIG does not set --kubeconfig"
else
	_fail "aba login with no KUBECONFIG does not set --kubeconfig"
fi
mkdir -p "$HOME/.aba/tmp"
priv=$HOME/.aba/tmp/kept.kubeconfig
cp "$stored" "$priv"
out=$(cd "$clogin" && KUBECONFIG="$priv" "$ABA_ROOT/scripts/show-cluster-login.sh")
if ! printf '%s\n' "$out" | grep -q -- '--kubeconfig'; then
	_pass "aba login keeps a private working copy as the target"
else
	_fail "aba login keeps a private working copy as the target"
fi
out=$(cd "$clogin" && KUBECONFIG=iso-agent-based/auth/kubeconfig "$ABA_ROOT/scripts/show-cluster-login.sh")
if printf '%s\n' "$out" | grep -q -- "--kubeconfig $HOME/.kube/config" \
	&& ! printf '%s\n' "$out" | grep -q -- '--kubeconfig iso-agent-based'; then
	_pass "aba login redirects a relative stored KUBECONFIG"
else
	_fail "aba login redirects a relative stored KUBECONFIG"
fi
cp "$stored" "$clogin/iso-agent-based/kubeconfig"
out=$(cd "$clogin" && KUBECONFIG=iso-agent-based/kubeconfig "$ABA_ROOT/scripts/show-cluster-login.sh")
if ! printf '%s\n' "$out" | grep -q -- '--kubeconfig'; then
	_pass "aba login writes the cluster kubeconfig the shell prints"
else
	_fail "aba login writes the cluster kubeconfig the shell prints"
fi

# --- previous ISO kubeconfig is removed; the live auth.backup stays ---
c4=$work/c4
mkdir -p "$c4/iso-agent-based.backup/auth" "$c4/iso-agent-based.backup/auth.backup" "$c4/iso-agent-based/auth.backup"
echo old1 > "$c4/iso-agent-based.backup/auth/kubeconfig"
echo old2 > "$c4/iso-agent-based.backup/auth.backup/kubeconfig"
echo keep > "$c4/iso-agent-based/auth.backup/kubeconfig"
echo iso > "$c4/iso-agent-based.backup/agent.iso"
( cd "$c4" && remove_previous_iso_kubeconfig )
if [ ! -f "$c4/iso-agent-based.backup/auth/kubeconfig" ] \
	&& [ ! -f "$c4/iso-agent-based.backup/auth.backup/kubeconfig" ] \
	&& [ "$(cat "$c4/iso-agent-based/auth.backup/kubeconfig")" = keep ] \
	&& [ "$(cat "$c4/iso-agent-based.backup/agent.iso")" = iso ]; then
	_pass "previous ISO kubeconfig is removed and the live backup stays"
else
	_fail "previous ISO kubeconfig is removed and the live backup stays"
fi

# --- no .install-started: do not probe and do not stamp ---
c5=$work/c5
mkdir -p "$c5/iso-agent-based/auth"
_write_kc "$c5/iso-agent-based/auth/kubeconfig" admin live
before=$(find "$HOME/.aba/tmp" -type f | wc -l)
set +e
auto_complete_install "$c5"
aci_rc=$?
set -e
after=$(find "$HOME/.aba/tmp" -type f | wc -l)
if [ "$aci_rc" -ne 0 ] && [ ! -f "$c5/.install-complete" ] && [ "$before" = "$after" ]; then
	_pass "auto_complete_install does nothing without .install-started"
else
	_fail "auto_complete_install does nothing without .install-started (rc=$aci_rc)"
fi

# --- .install-started and a ready cluster: stamp, delete, drop the working copy ---
c6=$work/c6
mkdir -p "$c6/iso-agent-based/auth" "$c6/iso-agent-based.backup/auth" "$c6/iso-agent-based/auth.backup"
_write_kc "$c6/iso-agent-based/auth/kubeconfig" admin live
echo old > "$c6/iso-agent-based.backup/auth/kubeconfig"
echo keep > "$c6/iso-agent-based/auth.backup/kubeconfig"
touch "$c6/.install-started"
before=$(find "$HOME/.aba/tmp" -type f | wc -l)
set +e
(
	cluster_is_ready() { return 0; }
	externalize_cluster_state() { return 0; }
	export OC_VERSION_OK=1
	_api_rc=0
	auto_complete_install "$c6"
)
aci_rc=$?
set -e
if [ "$aci_rc" -eq 0 ] && [ -f "$c6/.install-complete" ] \
	&& [ ! -f "$c6/iso-agent-based.backup/auth/kubeconfig" ] \
	&& [ "$(cat "$c6/iso-agent-based/auth.backup/kubeconfig")" = keep ] \
	&& [ "$(find "$HOME/.aba/tmp" -type f | wc -l)" = "$before" ]; then
	_pass "a ready install is marked complete and the working copy is removed"
else
	_fail "a ready install is marked complete and the working copy is removed (rc=$aci_rc)"
fi

# --- static: one deletion helper, no second finish, mon records the marker ---
if grep -q 'remove_previous_iso_kubeconfig' scripts/monitor-install.sh \
	&& grep -q 'remove_previous_iso_kubeconfig' scripts/include_all.sh \
	&& ! grep -q '_post_check_install' scripts/aba.sh \
	&& ! grep -q 'certificates have expired' scripts/cluster-startup.sh \
	&& grep -q '^\.install-started: iso$' templates/Makefile.cluster \
	&& awk '/^mon:/{p=1; next} p && /^[^[:space:]#]/{exit} p' templates/Makefile.cluster | grep -q 'touch .install-started' \
	&& ! awk '/^iso:/{p=1; next} p && /^[^[:space:]#]/{exit} p' templates/Makefile.cluster | grep -q 'install-started'; then
	_pass "finish paths share the deletion helper and mon records .install-started"
else
	_fail "finish paths share the deletion helper and mon records .install-started"
fi

sd=$(awk '/^[[:space:]]*shutdown\)/ {p=1} p {print} p && /^[[:space:]]*;;/ {exit}' scripts/aba.sh)
if printf '%s\n' "$sd" | grep -q 'cluster-graceful-shutdown.sh' \
	&& ! printf '%s\n' "$sd" | grep -q 'auto_complete_install'; then
	_pass "shutdown does not finish the install after the cluster is down"
else
	_fail "shutdown does not finish the install after the cluster is down"
fi

echo
if [ "$fail" -eq 0 ]; then
	echo "PASS  test-cluster-auth.sh ($pass)"
	exit 0
fi
echo "FAIL  test-cluster-auth.sh ($fail failed, $pass passed)"
exit 1
