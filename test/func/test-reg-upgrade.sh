#!/bin/bash
# aba -d mirror upgrade: registry upgrade with a renewed Quay leaf cert.
#
# Unit tests. No registry, no network, no sudo. The vendor scripts run in a
# throwaway HOME with ssh, make, sudo, and mirror-registry stubbed.

cd "$(dirname "$0")/../.." || exit 1
ROOT=$PWD
export ABA_ROOT=$ROOT

pass=0
fail=0
_ok() { pass=$((pass + 1)); printf '  PASS  %s\n' "$*"; }
_fail() { fail=$((fail + 1)); printf '  FAIL  %s\n' "$*"; }

WORK=$(mktemp -d "${TMPDIR:-/tmp}/aba-reg-upgrade.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
export HOME=$WORK/home
mkdir -p "$HOME"

unset _REG_COMMON_LOADED
# shellcheck disable=SC1091
source scripts/reg-common.sh
INFO_ABA=

echo "=== empty ABA_ROOT ==="

for s in reg-upgrade.sh reg-upgrade-quay.sh reg-upgrade-quay-remote.sh; do
	err=$(env -u ABA_ROOT bash "$ROOT/scripts/$s" 2>&1 || true)
	if printf '%s\n' "$err" | grep -q 'set/export ABA_ROOT first'; then
		_ok "$s refuses an empty ABA_ROOT"
	else
		_fail "$s empty ABA_ROOT: [$err]"
	fi
done

echo "=== reg_leaf_days ==="

now=1800000000
day=86400

if reg_leaf_days $(( now + 10 * day )) "$now" >/dev/null; then
	_fail "CA with 10 days left is accepted"
else
	_ok "CA with 10 days left stops"
fi
if reg_leaf_days $(( now + 30 * day )) "$now" >/dev/null; then
	_fail "CA with 30 days left is accepted"
else
	_ok "CA with 30 days left stops"
fi
if reg_leaf_days $(( now - day )) "$now" >/dev/null; then
	_fail "an expired CA is accepted"
else
	_ok "an expired CA stops"
fi

out=$(reg_leaf_days $(( now + 31 * day )) "$now")
if [ "$out" = 30 ]; then _ok "CA with 31 days left gives a 30 day leaf"; else _fail "31 days gave [$out]"; fi
out=$(reg_leaf_days $(( now + 200 * day )) "$now")
if [ "$out" = 199 ]; then _ok "CA with 200 days left gives a 199 day leaf"; else _fail "200 days gave [$out]"; fi
out=$(reg_leaf_days $(( now + 3650 * day )) "$now")
if [ "$out" = 365 ]; then _ok "CA with 3650 days left gives a 365 day leaf"; else _fail "3650 days gave [$out]"; fi

echo "=== reg_quay_check_ca / reg_quay_issue_leaf ==="

_make_ca() {
	local dir="$1" days="$2"
	mkdir -p "$dir/quay-rootCA"
	openssl req -x509 -newkey rsa:2048 -nodes -sha256 -days "$days" -subj '/CN=test-ca' \
		-keyout "$dir/quay-rootCA/rootCA.key" -out "$dir/quay-rootCA/rootCA.pem" >/dev/null 2>&1
}

reg_host=registry.example.com

# ssh stub: run the remote script locally so openssl rand runs there.
mkdir -p "$WORK/bin"
cat > "$WORK/bin/ssh" <<'EOF'
#!/bin/bash
cmd=""
for a in "$@"; do cmd=$a; done
case "$cmd" in
	true) exit 0 ;;
	*) bash -c "$cmd" ;;
esac
EOF
chmod +x "$WORK/bin/ssh"

_leaf_suite() {
	local label="$1" ssh_cmd="$2"
	local ca_sha leaf text serial1 serial2 out rc end

	reg_root="$WORK/$label/quay-install"
	_make_ca "$reg_root" 3650
	ca_sha=$(sha256sum "$reg_root/quay-rootCA/rootCA.pem" "$reg_root/quay-rootCA/rootCA.key")

	rm -f "$WORK/days"
	( PATH="$WORK/bin:$PATH" reg_quay_check_ca "$ssh_cmd" && echo "$leaf_days" > "$WORK/days" ) 2>/dev/null
	if [ "$(cat "$WORK/days" 2>/dev/null)" = 365 ]; then _ok "$label: 10 year CA gives leaf_days=365"; else _fail "$label: leaf_days=[$(cat "$WORK/days" 2>/dev/null)]"; fi

	leaf="$WORK/$label/leaf"
	if PATH="$WORK/bin:$PATH" reg_quay_issue_leaf "$ssh_cmd" 365 "$leaf" >/dev/null 2>&1; then
		_ok "$label: leaf issued"
	else
		_fail "$label: reg_quay_issue_leaf failed"
	fi
	if openssl verify -CAfile "$reg_root/quay-rootCA/rootCA.pem" "$leaf/ssl.cert" >/dev/null 2>&1; then
		_ok "$label: leaf verifies against the existing CA"
	else
		_fail "$label: leaf does not verify against the CA"
	fi
	text=$(openssl x509 -in "$leaf/ssl.cert" -noout -text 2>/dev/null)
	end=$(openssl x509 -in "$leaf/ssl.cert" -noout -enddate 2>/dev/null)
	end=$(date -d "${end#notAfter=}" +%s)
	if printf '%s\n' "$text" | grep -q "DNS:$reg_host" \
		&& printf '%s\n' "$text" | grep -q 'TLS Web Server Authentication' \
		&& printf '%s\n' "$text" | grep -q 'CA:FALSE' \
		&& printf '%s\n' "$text" | grep -q 'CN=test-ca' \
		&& [ "$(( (end - $(date +%s)) / 86400 ))" -ge 360 ] \
		&& [ "$(( (end - $(date +%s)) / 86400 ))" -le 366 ]; then
		_ok "$label: leaf has SAN, serverAuth, CA:FALSE, the CA issuer, and about 365 days"
	else
		_fail "$label: leaf extensions or lifetime are wrong"
	fi
	if [ "$(ls -A "$leaf" | tr '\n' ' ')" = "ssl.cert ssl.key " ] && [ "$(stat -c '%a' "$leaf/ssl.key")" = 600 ]; then
		_ok "$label: out dir holds only ssl.cert and ssl.key (0600)"
	else
		_fail "$label: out dir: [$(ls -A "$leaf" | tr '\n' ' ')] key mode $(stat -c '%a' "$leaf/ssl.key" 2>/dev/null)"
	fi
	if [ "$ca_sha" = "$(sha256sum "$reg_root/quay-rootCA/rootCA.pem" "$reg_root/quay-rootCA/rootCA.key")" ] \
		&& [ ! -e "$reg_root/quay-rootCA/rootCA.srl" ]; then
		_ok "$label: CA dir is unchanged (no .srl)"
	else
		_fail "$label: CA dir was changed"
	fi
	serial1=$(openssl x509 -in "$leaf/ssl.cert" -noout -serial 2>/dev/null)
	PATH="$WORK/bin:$PATH" reg_quay_issue_leaf "$ssh_cmd" 365 "$WORK/$label/leaf2" >/dev/null 2>&1
	serial2=$(openssl x509 -in "$WORK/$label/leaf2/ssl.cert" -noout -serial 2>/dev/null)
	if [ -n "$serial2" ] && [ "$serial1" != "$serial2" ]; then _ok "$label: each leaf gets a new serial"; else _fail "$label: serial repeated [$serial1]"; fi

	reg_root="$WORK/$label/missing"
	out=$( ( PATH="$WORK/bin:$PATH" reg_quay_check_ca "$ssh_cmd" ) 2>&1 )
	rc=$?
	if [ "$rc" -ne 0 ] && printf '%s\n' "$out" | grep -q 'Cannot read the Quay CA' && [ ! -e "$reg_root/leaf/ssl.cert" ]; then
		_ok "$label: unreadable CA stops and does not create a leaf"
	else
		_fail "$label: unreadable CA: rc=$rc out=[$out]"
	fi

	reg_root="$WORK/$label/quay-short"
	_make_ca "$reg_root" 10
	out=$( ( PATH="$WORK/bin:$PATH" reg_quay_check_ca "$ssh_cmd" ) 2>&1 )
	rc=$?
	if [ "$rc" -ne 0 ] && printf '%s\n' "$out" | grep -q 'Quay CA expires on'; then
		_ok "$label: CA with 10 days left stops with the expiry message"
	else
		_fail "$label: short CA: rc=$rc out=[$out]"
	fi
}

_leaf_suite local ""
_leaf_suite remote ssh

echo "=== reg_quay_installer_key ==="

khome="$WORK/keyhome"
mkdir -p "$khome"
( HOME="$khome" reg_quay_installer_key; reg_quay_installer_key ) >/dev/null 2>&1
if [ -s "$khome/.ssh/quay_installer" ] && [ "$(grep -c . "$khome/.ssh/authorized_keys" 2>/dev/null)" = 1 ] \
	&& [ "$(stat -c '%a' "$khome/.ssh")" = 700 ]; then
	_ok "quay_installer key created once and authorized"
else
	_fail "installer key: [$(ls -la "$khome/.ssh" 2>&1 | tr '\n' ' ')]"
fi

echo "=== _reg_fetch_ca / reg_post_upgrade ==="

regcreds_dir="$WORK/regcreds"
mkdir -p "$regcreds_dir"
echo 'OLD-CA' > "$regcreds_dir/rootCA.pem"
printf '#!/bin/bash\nexit 255\n' > "$WORK/bin/ssh-fail"
chmod +x "$WORK/bin/ssh-fail"
cp "$WORK/bin/ssh" "$WORK/bin/ssh.good"
cp "$WORK/bin/ssh-fail" "$WORK/bin/ssh"
out=$(PATH="$WORK/bin:$PATH" _reg_fetch_ca "u@h:/x/rootCA.pem" --ssh 2>&1)
rc=$?
cp "$WORK/bin/ssh.good" "$WORK/bin/ssh"
if [ "$rc" -ne 0 ] && [ "$(cat "$regcreds_dir/rootCA.pem")" = OLD-CA ] && [ ! -e "$regcreds_dir/rootCA.pem.tmp" ]; then
	_ok "a failed CA fetch keeps the current rootCA.pem"
else
	_fail "failed fetch: rc=$rc ca=[$(cat "$regcreds_dir/rootCA.pem")] out=[$out]"
fi

printf '%s\n' reg_status=installed reg_vendor=quay reg_running=false last_action=load \
	"last_action_at='2026-01-02 03:04:05'" "reg_installed_at='2026-01-01 00:00:00'" > "$regcreds_dir/state.sh"
echo 'NEW-CA' > "$WORK/ca-src.pem"
(
	trust_root_ca() { echo "TRUST:$1" > "$WORK/trust.log"; }
	reg_post_upgrade "$WORK/ca-src.pem"
) >/dev/null 2>&1
if grep -qx 'reg_running=true' "$regcreds_dir/state.sh" \
	&& grep -qx 'last_action=load' "$regcreds_dir/state.sh" \
	&& grep -qx "last_action_at='2026-01-02 03:04:05'" "$regcreds_dir/state.sh" \
	&& grep -qx "reg_installed_at='2026-01-01 00:00:00'" "$regcreds_dir/state.sh"; then
	_ok "post_upgrade sets reg_running=true and keeps last_action and reg_installed_at"
else
	_fail "post_upgrade state: [$(tr '\n' ' ' < "$regcreds_dir/state.sh")]"
fi
if [ "$(cat "$regcreds_dir/rootCA.pem")" = NEW-CA ] && grep -qx "TRUST:$regcreds_dir/rootCA.pem" "$WORK/trust.log"; then
	_ok "post_upgrade stores and trusts the CA"
else
	_fail "post_upgrade CA: [$(cat "$regcreds_dir/rootCA.pem")] trust=[$(cat "$WORK/trust.log" 2>/dev/null)]"
fi

echo "=== reg_quay_prepare_tarball ==="

tb="mirror-registry-$ARCH.tar.gz"
_prep() {
	(
		mkdir -p "$1/named"
		cd "$1/named" || exit 97
		ABA_ROOT=$1
		run_once() { return 1; }
		make() { echo "PIN=${QUAY_PIN_ANY_VENDOR:-} $*" >> make.log; return 2; }
		reg_quay_prepare_tarball
	) 2>&1
}

mkdir -p "$WORK/tb-missing"
out=$(_prep "$WORK/tb-missing")
rc=$?
if [ "$ARCH" = arm64 ]; then
	want='no Quay mirror-registry for aarch64'
else
	want="Copy $tb from the connected host into $WORK/tb-missing/mirror/quay/"
fi
if [ "$rc" -ne 0 ] && printf '%s\n' "$out" | grep -q "$want"; then
	_ok "missing tarball stops with the copy message"
else
	_fail "missing tarball: rc=$rc out=[$out]"
fi
if grep -qx 'PIN=1 --no-print-directory download-quay-tarball' "$WORK/tb-missing/named/make.log"; then
	_ok "download runs with QUAY_PIN_ANY_VENDOR=1"
else
	_fail "make call: [$(cat "$WORK/tb-missing/named/make.log" 2>/dev/null)]"
fi

if [ "$ARCH" != arm64 ]; then
	mkdir -p "$WORK/tb-src3" "$WORK/tb-v3/mirror/quay"
	echo omr > "$WORK/tb-src3/mirror-registry"
	tar czf "$WORK/tb-v3/mirror/quay/$tb" -C "$WORK/tb-src3" mirror-registry
	out=$(_prep "$WORK/tb-v3")
	rc=$?
	if [ "$rc" -ne 0 ] && printf '%s\n' "$out" | grep -q 'not the pinned 2.x'; then
		_ok "tarball without execution-environment.tar stops"
	else
		_fail "3.x tarball: rc=$rc out=[$out]"
	fi

	mkdir -p "$WORK/tb-src2" "$WORK/tb-v2/mirror/quay"
	echo new > "$WORK/tb-src2/mirror-registry"
	echo ee > "$WORK/tb-src2/execution-environment.tar"
	tar czf "$WORK/tb-v2/mirror/quay/$tb" -C "$WORK/tb-src2" mirror-registry execution-environment.tar
	mkdir -p "$WORK/tb-v2/named"
	echo old > "$WORK/tb-v2/named/mirror-registry"
	out=$(_prep "$WORK/tb-v2")
	rc=$?
	if [ "$rc" -eq 0 ] && [ "$(cat "$WORK/tb-v2/named/mirror-registry")" = old ]; then
		_ok "2.x tarball in mirror/quay/ passes, and the helper does not extract it"
	else
		_fail "2.x tarball: rc=$rc out=[$out]"
	fi
fi

echo "=== upgrade plan order ==="

_pf=$(mktemp)
ABA_ROOT=$ROOT ABA_PROGRESS_FIFO="$_pf" bash "$ROOT/scripts/progress-plan.sh" upgrade >/dev/null 2>&1
got=$(grep '^PLAN|' "$_pf" | cut -d'|' -f2 | tr '\n' ' ')
rm -f "$_pf"
if [ "$got" = "reg_config reg_download reg_cert reg_upgrade reg_postcfg reg_verify " ]; then
	_ok "upgrade plan ids are in order"
else
	_fail "upgrade plan ids: [$got]"
fi

echo "=== dispatcher ==="

REPO=$WORK/repo
mkdir -p "$REPO"
cp -a "$ROOT/scripts" "$REPO/scripts"
cp -f "$ROOT/Makefile" "$REPO/Makefile"
ln -s "$ROOT/others" "$REPO/others"
ln -s "$ROOT/templates" "$REPO/templates"
printf '%s\n' 'distribution=ocp' 'ask=false' 'verify_conf=off' > "$REPO/aba.conf"
for s in reg-upgrade-quay reg-upgrade-quay-remote cluster-upgrade; do
	printf '#!/bin/bash\necho "STUB:%s"\n' "$s" > "$REPO/scripts/$s.sh"
	chmod +x "$REPO/scripts/$s.sh"
done
cat > "$WORK/bin/make" <<EOF
#!/bin/bash
echo "\$PWD|\$*" >> "$WORK/make-aba.log"
exit 0
EOF
chmod +x "$WORK/bin/make"

SB=$WORK/disp-home
MIRROR=$REPO/m
mkdir -p "$MIRROR"
echo '# Mirror Makefile  # DO NOT remove this line!' > "$MIRROR/Makefile"
STATE=$SB/.aba/mirror/m/state.sh

_dispatch() {
	(
		cd "$MIRROR" || exit 97
		env HOME="$SB" ABA_ROOT="$REPO" timeout 20 "$REPO/scripts/reg-upgrade.sh"
	) 2>&1
}
_state() {
	mkdir -p "$(dirname "$STATE")"
	printf '%s\n' "$@" > "$STATE"
}

rm -f "$STATE"
out=$(_dispatch)
rc=$?
if [ "$rc" -ne 0 ] && printf '%s\n' "$out" | grep -q 'not installed'; then _ok "no state.sh stops: not installed"; else _fail "no state: rc=$rc out=[$out]"; fi

_state reg_status=installing reg_vendor=quay reg_ssh_key=
out=$(_dispatch)
rc=$?
if [ "$rc" -ne 0 ] && printf '%s\n' "$out" | grep -q 'not installed'; then _ok "reg_status=installing stops"; else _fail "installing: rc=$rc out=[$out]"; fi

_state reg_vendor=quay reg_ssh_key= reg_root_opts=x
out=$(_dispatch)
if printf '%s\n' "$out" | grep -qx 'STUB:reg-upgrade-quay'; then _ok "missing reg_status counts as installed"; else _fail "missing status: [$out]"; fi

_state reg_vendor=existing reg_host=r.example.com
out=$(_dispatch)
rc=$?
if [ "$rc" -ne 0 ] && printf '%s\n' "$out" | grep -q 'not installed by ABA'; then _ok "existing registry stops"; else _fail "existing: rc=$rc out=[$out]"; fi

for v in omr docker; do
	_state reg_status=installed "reg_vendor=$v" reg_ssh_key=
	out=$(_dispatch)
	rc=$?
	if [ "$rc" -ne 0 ] && printf '%s\n' "$out" | grep -q 'not supported yet'; then _ok "$v stops: not supported yet"; else _fail "$v: rc=$rc out=[$out]"; fi
done

_state reg_status=installed reg_vendor=nope reg_ssh_key=
out=$(_dispatch)
rc=$?
if [ "$rc" -ne 0 ] && printf '%s\n' "$out" | grep -q 'Unknown registry vendor'; then _ok "unknown vendor stops"; else _fail "unknown: rc=$rc out=[$out]"; fi

_state reg_status=installed reg_vendor=quay reg_ssh_key= reg_root_opts=
out=$(_dispatch)
rc=$?
if [ "$rc" -ne 0 ] && printf '%s\n' "$out" | grep -q 'no reg_root_opts'; then _ok "quay without reg_root_opts stops"; else _fail "no root opts: rc=$rc out=[$out]"; fi

_state reg_status=installed reg_vendor=quay reg_ssh_key= reg_root_opts=x
out=$(_dispatch)
if printf '%s\n' "$out" | grep -qx 'STUB:reg-upgrade-quay'; then _ok "local quay runs reg-upgrade-quay.sh"; else _fail "local quay: [$out]"; fi

_state reg_status=installed reg_vendor=quay reg_ssh_key=/home/u/.ssh/id_rsa reg_root_opts=x
out=$(_dispatch)
if printf '%s\n' "$out" | grep -qx 'STUB:reg-upgrade-quay-remote'; then _ok "remote quay runs reg-upgrade-quay-remote.sh"; else _fail "remote quay: [$out]"; fi

echo "=== aba routing ==="

: > "$WORK/make-aba.log"
out=$(cd "$REPO" && env HOME="$SB" PATH="$WORK/bin:$PATH" ABA_DO_NOT_UPDATE=1 timeout 40 "$REPO/scripts/aba.sh" -d "$MIRROR" upgrade </dev/null 2>&1)
if grep -q "|-sC $MIRROR upgrade$" "$WORK/make-aba.log" && ! printf '%s\n' "$out" | grep -q 'STUB:cluster-upgrade'; then
	_ok "aba -d mirror upgrade runs make -sC in the mirror dir"
else
	_fail "mirror upgrade: make.log=[$(cat "$WORK/make-aba.log")] out=[$(printf '%s\n' "$out" | tail -5)]"
fi

for flag in "--to 4.22.0" "--dry-run" "--skip-day2" "--allow-not-recommended" "--shell" "--wait" "--force"; do
	: > "$WORK/make-aba.log"
	# shellcheck disable=SC2086
	out=$(cd "$REPO" && env HOME="$SB" PATH="$WORK/bin:$PATH" ABA_DO_NOT_UPDATE=1 timeout 40 "$REPO/scripts/aba.sh" -d "$MIRROR" upgrade $flag </dev/null 2>&1)
	rc=$?
	if [ "$rc" -ne 0 ] && printf '%s\n' "$out" | grep -q 'apply to cluster upgrade only' && ! grep -q 'upgrade$' "$WORK/make-aba.log"; then
		_ok "aba -d mirror upgrade $flag stops before make"
	else
		_fail "flag $flag: rc=$rc make=[$(cat "$WORK/make-aba.log")] out=[$(printf '%s\n' "$out" | tail -3)]"
	fi
done

CLUSTER=$REPO/sno
mkdir -p "$CLUSTER"
echo '# Cluster Makefile' > "$CLUSTER/Makefile"
printf '%s\n' 'cluster_name=sno' 'base_domain=example.com' > "$CLUSTER/cluster.conf"
: > "$WORK/make-aba.log"
out=$(cd "$REPO" && env HOME="$SB" PATH="$WORK/bin:$PATH" ABA_DO_NOT_UPDATE=1 timeout 40 "$REPO/scripts/aba.sh" -d "$CLUSTER" upgrade </dev/null 2>&1)
if printf '%s\n' "$out" | grep -q 'STUB:cluster-upgrade' && ! grep -q 'upgrade$' "$WORK/make-aba.log"; then
	_ok "aba -d <cluster> upgrade still runs cluster-upgrade.sh"
else
	_fail "cluster upgrade: make=[$(cat "$WORK/make-aba.log")] out=[$(printf '%s\n' "$out" | tail -8)]"
fi

help_out=$(cd "$REPO" && env HOME="$SB" PATH="$WORK/bin:$PATH" ABA_DO_NOT_UPDATE=1 timeout 40 "$REPO/scripts/aba.sh" -d "$MIRROR" upgrade --help </dev/null 2>/dev/null)
if printf '%s\n' "$help_out" | grep -q 'aba \[-d mirror\] upgrade' && ! printf '%s\n' "$help_out" | grep -q 'Upgrade a cluster'; then
	_ok "aba -d mirror upgrade --help prints help-mirror.txt"
else
	_fail "mirror upgrade --help did not print help-mirror.txt"
fi
help_out=$(cd "$REPO" && env HOME="$SB" PATH="$WORK/bin:$PATH" ABA_DO_NOT_UPDATE=1 timeout 40 "$REPO/scripts/aba.sh" -d "$CLUSTER" upgrade --help </dev/null 2>/dev/null)
if printf '%s\n' "$help_out" | grep -q 'upgrade --to' && ! printf '%s\n' "$help_out" | grep -q 'aba \[-d mirror\] upgrade'; then
	_ok "aba -d <cluster> upgrade --help still prints help-cluster.txt"
else
	_fail "cluster upgrade --help did not print help-cluster.txt"
fi

mkdir -p "$REPO/other"
out=$(cd "$REPO" && env HOME="$SB" PATH="$WORK/bin:$PATH" ABA_DO_NOT_UPDATE=1 timeout 40 "$REPO/scripts/aba.sh" -d "$REPO/other" upgrade </dev/null 2>&1)
if printf '%s\n' "$out" | grep -q 'Not in a cluster directory'; then
	_ok "a dir that is neither mirror nor cluster still gets the cluster guard"
else
	_fail "other dir: [$(printf '%s\n' "$out" | tail -3)]"
fi

echo "=== stubbed local and remote upgrade ==="

# Real vendor scripts, stubbed commands. mirror-registry exits 1 so the
# script never reaches the registry probe.
cat > "$WORK/bin/sudo" <<'EOF'
#!/bin/bash
exit 0
EOF
cat > "$WORK/bin/podman" <<'EOF'
#!/bin/bash
exit 0
EOF
cat > "$WORK/bin/scp" <<'EOF'
#!/bin/bash
src="" dest="" prev=""
for a in "$@"; do
	case "$prev" in
		-i|-F) prev=""; continue ;;
	esac
	case "$a" in
		-i|-F) prev=$a; continue ;;
		*)
			if [ -z "$src" ]; then src=$a; else dest=$a; fi
			;;
	esac
done
dest="${dest#*:}"
mkdir -p "$dest"
cp "$src" "$dest/"
EOF
cat > "$WORK/bin/openssl" <<'EOF'
#!/bin/bash
if [[ " $* " == *" s_client "* ]]; then
	if [ "${FAIL_SCLIENT:-}" = 1 ]; then
		exit 1
	fi
	cat "$STUB_LEAF"
	exit 0
fi
exec /usr/bin/openssl "$@"
EOF
chmod +x "$WORK/bin/sudo" "$WORK/bin/podman" "$WORK/bin/scp" "$WORK/bin/openssl"

# A served leaf the snapshot stub returns.
openssl req -x509 -newkey rsa:2048 -nodes -sha256 -days 30 -subj '/CN=old-leaf' \
	-keyout "$WORK/old.key" -out "$WORK/old.pem" >/dev/null 2>&1

_installer_tar() {
	local dest="$1"
	mkdir -p "$WORK/tar-src"
	cat > "$WORK/tar-src/mirror-registry" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" > "$MIRROR_LOG"
if [ "${MIRROR_FAIL:-}" = 1 ]; then
	exit 1
fi
exit 0
EOF
	chmod +x "$WORK/tar-src/mirror-registry"
	echo ee > "$WORK/tar-src/execution-environment.tar"
	tar czf "$dest" -C "$WORK/tar-src" mirror-registry execution-environment.tar
}

_run_vendor() {
	local script="$1" ask="$2" name="$3"
	local dir="$WORK/run-$name"
	local home="$WORK/home-$name"
	local credname
	credname=$(basename "$dir")
	mkdir -p "$dir" "$home/.aba/mirror/$credname" "$WORK/root-$name/quay-rootCA"
	_make_ca "$WORK/root-$name" 3650
	printf '%s\n' "ask=$ask" 'verify_conf=off' 'distribution=ocp' > "$WORK/aba-$name.conf"
	# The script reads $ABA_ROOT/aba.conf. Point the root at a tree whose
	# scripts are the real ones and whose mirror/quay holds the test tarball.
	local root="$WORK/rootfs-$name"
	mkdir -p "$root/mirror/quay"
	ln -s "$ROOT/scripts" "$root/scripts"
	ln -s "$ROOT/templates" "$root/templates"
	ln -s "$ROOT/others" "$root/others"
	cp "$WORK/aba-$name.conf" "$root/aba.conf"
	cp "$ROOT/Makefile" "$root/Makefile"
	_installer_tar "$root/mirror/quay/mirror-registry-$ARCH.tar.gz"
	printf '%s\n' 'reg_host=registry.example.com' 'reg_port=8443' 'reg_vendor=quay' > "$dir/mirror.conf"
	{
		echo reg_status=installed
		echo reg_vendor=quay
		echo reg_host=registry.example.com
		echo reg_port=8443
		echo reg_user=init
		echo "reg_pw='s3cret-pw'"
		echo "reg_root=$WORK/root-$name"
		echo "reg_root_opts='--quayRoot $WORK/root-$name'"
		echo reg_running=false
		echo last_action=load
		if [ "$script" = reg-upgrade-quay-remote.sh ]; then
			echo reg_ssh_key=/tmp/not-a-real-key
			echo reg_ssh_user=testuser
		else
			echo reg_ssh_key=
		fi
	} > "$home/.aba/mirror/$credname/state.sh"
	local fifo="$WORK/fifo-$name"
	: > "$fifo"
	(
		cd "$dir" || exit 97
		export HOME="$home" ABA_ROOT="$root" PATH="$WORK/bin:$PATH"
		export STUB_LEAF="$WORK/old.pem" MIRROR_LOG="$WORK/mlog-$name" MIRROR_FAIL=1
		export ABA_PROGRESS_FIFO="$fifo"
		# shellcheck disable=SC2086
		timeout 40 "$ROOT/scripts/$script"
	) 2>&1
}

out=$(_run_vendor reg-upgrade-quay.sh false local-fail)
rc=$?
if [ "$rc" -ne 0 ] && grep -q 'FAIL|reg_upgrade' "$WORK/fifo-local-fail" \
	&& grep -qx 'reg_running=false' "$WORK/home-local-fail/.aba/mirror/run-local-fail/state.sh" \
	&& [ -f "$WORK/run-local-fail/mirror-registry" ] && [ -f "$WORK/run-local-fail/execution-environment.tar" ] \
	&& [ ! -f "$WORK/rootfs-local-fail/mirror/quay/mirror-registry" ] \
	&& grep -q -- '--sslCert' "$WORK/mlog-local-fail" && grep -q -- '--sslKey' "$WORK/mlog-local-fail" \
	&& ! grep -q 's3cret-pw' "$WORK/mlog-local-fail" \
	&& openssl x509 -in "$WORK/home-local-fail/.aba/mirror/run-local-fail/leaf.pem.prev" -noout >/dev/null 2>&1; then
	_ok "local upgrade extracts in the mirror dir, snapshots the leaf, then a failed mirror-registry leaves reg_running"
else
	_fail "local fail: rc=$rc out=[$(printf '%s\n' "$out" | tail -6)]"
fi

export FAIL_SCLIENT=1
out=$(_run_vendor reg-upgrade-quay.sh false local-nosnap)
rc=$?
unset FAIL_SCLIENT
if [ "$rc" -ne 0 ] && printf '%s\n' "$out" | grep -q 'Continuing without a snapshot' \
	&& [ ! -e "$WORK/home-local-nosnap/.aba/mirror/run-local-nosnap/leaf.pem.prev" ] \
	&& [ -s "$WORK/mlog-local-nosnap" ]; then
	_ok "a failed snapshot warns and the upgrade command still runs"
else
	_fail "no snapshot: rc=$rc out=[$(printf '%s\n' "$out" | tail -6)]"
fi

out=$(printf 'n\n' | _run_vendor reg-upgrade-quay.sh true local-no)
rc=$?
if [ "$rc" -ne 0 ] && [ ! -e "$WORK/run-local-no/mirror-registry" ] && [ ! -e "$WORK/mlog-local-no" ]; then
	_ok "answering no stops before extract and before mirror-registry"
else
	_fail "answer no: rc=$rc extracted=$([ -e "$WORK/run-local-no/mirror-registry" ] && echo yes || echo no)"
fi

out=$(_run_vendor reg-upgrade-quay-remote.sh false remote-fail)
rc=$?
left=$(find /tmp/.aba-testuser -name 'reg-upgrade-*' 2>/dev/null | head -3)
if [ "$rc" -ne 0 ] && grep -q 'FAIL|reg_upgrade' "$WORK/fifo-remote-fail" \
	&& [ -z "$left" ] && grep -q -- '--sslCert' "$WORK/mlog-remote-fail"; then
	_ok "remote upgrade removes its temp dir when mirror-registry fails"
else
	_fail "remote fail: rc=$rc left=[$left] out=[$(printf '%s\n' "$out" | tail -6)]"
fi

echo "Results: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
