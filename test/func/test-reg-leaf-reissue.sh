#!/bin/bash
# Install and start reissue a server certificate from the CA in the data directory.
# Unit test. No registry, no network, no sudo.

cd "$(dirname "$0")/../.." || exit 1
ROOT=$PWD
export ABA_ROOT=$ROOT

pass=0
fail=0
_ok() { pass=$((pass + 1)); printf '  PASS  %s\n' "$*"; }
_fail() { fail=$((fail + 1)); printf '  FAIL  %s\n' "$*"; }

WORK=$(mktemp -d "${TMPDIR:-/tmp}/aba-leaf-reissue.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
export HOME=$WORK/home
mkdir -p "$HOME" "$WORK/bin"

unset DEBUG_ABA _REG_COMMON_LOADED
# shellcheck disable=SC1091
source scripts/reg-common.sh
INFO_ABA=
set +e

_fp() { openssl x509 -in "$1" -noout -fingerprint -sha256 2>/dev/null | sed 's/.*=//'; }
_days() {
	local end
	end=$(openssl x509 -in "$1" -noout -enddate 2>/dev/null)
	end=$(date -d "${end#notAfter=}" +%s)
	echo $(( (end - $(date +%s)) / 86400 ))
}

# Replaces the real helper so a fingerprint mismatch does not call sudo.
trust_root_ca() { printf '%s\n' "$1" >> "$WORK/trust.log"; }

reg_host=leaf-a.example.com
reg_port=5443
reg_user=init
reg_pw='test-pw'
reg_url="https://$reg_host:$reg_port"

echo "=== docker ==="

reg_root=$WORK/docker
reg_ensure_server_leaf docker
d="$reg_root/data/.docker-certs"
ca_fp=$(_fp "$d/ca.crt")
leaf_fp=$(_fp "$d/registry.crt")
days=$(_days "$d/registry.crt")
if [ "$reg_leaf_reissued" = 1 ] \
	&& openssl verify -CAfile "$d/ca.crt" "$d/registry.crt" >/dev/null 2>&1 \
	&& openssl x509 -in "$d/ca.crt" -noout -subject 2>/dev/null | grep -q 'ABA-RegistryCA' \
	&& openssl x509 -in "$d/registry.crt" -noout -ext subjectAltName 2>/dev/null | grep -q 'DNS:leaf-a.example.com' \
	&& openssl pkey -in "$d/ca.key" -noout -text 2>/dev/null | grep -q '4096 bit' \
	&& openssl pkey -in "$d/registry.key" -noout -text 2>/dev/null | grep -q '4096 bit' \
	&& [ "$days" -ge 3640 ] && [ "$days" -le 3650 ] \
	&& [ ! -e "$d/registry.csr" ]; then
	_ok "docker creates a 4096 CA and a leaf for this host"
else
	_fail "docker create: reissued=$reg_leaf_reissued days=$days"
fi

reg_ensure_server_leaf docker
if [ "$reg_leaf_reissued" = 0 ] && [ "$(_fp "$d/ca.crt")" = "$ca_fp" ] && [ "$(_fp "$d/registry.crt")" = "$leaf_fp" ]; then
	_ok "docker leaves a matching leaf and its CA unchanged"
else
	_fail "docker match: reissued=$reg_leaf_reissued"
fi

rm -f "$d/ca.crt" "$d/ca.key"
reg_ensure_server_leaf docker
if [ "$reg_leaf_reissued" = 1 ] \
	&& [ "$(_fp "$d/ca.crt")" != "$ca_fp" ] \
	&& [ "$(_fp "$d/registry.crt")" != "$leaf_fp" ] \
	&& openssl verify -CAfile "$d/ca.crt" "$d/registry.crt" >/dev/null 2>&1 \
	&& openssl x509 -in "$d/registry.crt" -noout -ext subjectAltName 2>/dev/null | grep -q 'DNS:leaf-a.example.com'; then
	_ok "docker signs a new leaf when it has to create the CA"
else
	_fail "docker new CA left the old leaf: reissued=$reg_leaf_reissued"
fi
ca_fp=$(_fp "$d/ca.crt")
leaf_fp=$(_fp "$d/registry.crt")

reg_host=leaf-b.example.com
reg_ensure_server_leaf docker
if [ "$reg_leaf_reissued" = 1 ] \
	&& [ "$(_fp "$d/ca.crt")" = "$ca_fp" ] \
	&& [ "$(_fp "$d/registry.crt")" != "$leaf_fp" ] \
	&& openssl verify -CAfile "$d/ca.crt" "$d/registry.crt" >/dev/null 2>&1 \
	&& openssl x509 -in "$d/registry.crt" -noout -ext subjectAltName 2>/dev/null | grep -q 'DNS:leaf-b.example.com'; then
	_ok "docker reissues the leaf for the new host and keeps the CA"
else
	_fail "docker reissue: reissued=$reg_leaf_reissued ca_same=$([ "$(_fp "$d/ca.crt")" = "$ca_fp" ] && echo yes || echo no)"
fi

echo "=== quay ==="

reg_host=leaf-a.example.com
reg_root=$WORK/quay
mkdir -p "$reg_root/quay-rootCA" "$reg_root/quay-config"
openssl req -x509 -newkey rsa:2048 -nodes -sha256 -days 3650 -subj '/CN=test-ca' \
	-keyout "$reg_root/quay-rootCA/rootCA.key" -out "$reg_root/quay-rootCA/rootCA.pem" >/dev/null 2>&1
qtmp=$WORK/quay-leaf
reg_quay_issue_leaf "" 365 "$qtmp"
cp "$qtmp/ssl.cert" "$reg_root/quay-config/ssl.cert"
cp "$qtmp/ssl.key" "$reg_root/quay-config/ssl.key"
chmod 640 "$reg_root/quay-config/ssl.key"
ca_fp=$(sha256sum "$reg_root/quay-rootCA/rootCA.pem" "$reg_root/quay-rootCA/rootCA.key")
leaf_fp=$(_fp "$reg_root/quay-config/ssl.cert")

reg_ensure_server_leaf quay
if [ "$reg_leaf_reissued" = 0 ] && [ "$(_fp "$reg_root/quay-config/ssl.cert")" = "$leaf_fp" ] \
	&& [ "$(sha256sum "$reg_root/quay-rootCA/rootCA.pem" "$reg_root/quay-rootCA/rootCA.key")" = "$ca_fp" ]; then
	_ok "quay leaves a matching leaf and its CA unchanged"
else
	_fail "quay match: reissued=$reg_leaf_reissued"
fi

reg_host=leaf-b.example.com
before=$(find /tmp -maxdepth 1 -name 'aba-leaf.*' 2>/dev/null | wc -l)
reg_ensure_server_leaf quay
after=$(find /tmp -maxdepth 1 -name 'aba-leaf.*' 2>/dev/null | wc -l)
if [ "$reg_leaf_reissued" = 1 ] \
	&& [ "$(sha256sum "$reg_root/quay-rootCA/rootCA.pem" "$reg_root/quay-rootCA/rootCA.key")" = "$ca_fp" ] \
	&& [ "$(_fp "$reg_root/quay-config/ssl.cert")" != "$leaf_fp" ] \
	&& [ "$(grep -c 'BEGIN CERTIFICATE' "$reg_root/quay-config/ssl.cert")" = 2 ] \
	&& openssl verify -CAfile "$reg_root/quay-rootCA/rootCA.pem" "$reg_root/quay-config/ssl.cert" >/dev/null 2>&1 \
	&& openssl x509 -in "$reg_root/quay-config/ssl.cert" -noout -ext subjectAltName 2>/dev/null | grep -q 'DNS:leaf-b.example.com' \
	&& [ "$(stat -c '%a' "$reg_root/quay-config/ssl.key")" = 640 ] \
	&& [ "$before" = "$after" ]; then
	_ok "quay reissues a chain for the new host, keeps the CA, and removes the temp dir"
else
	_fail "quay reissue: reissued=$reg_leaf_reissued certs=$(grep -c 'BEGIN CERTIFICATE' "$reg_root/quay-config/ssl.cert" 2>/dev/null) mode=$(stat -c '%a' "$reg_root/quay-config/ssl.key" 2>/dev/null) tmp=$before/$after"
fi

printf '%s\n' "SERVER_HOSTNAME: leaf-a.example.com:${reg_port}" 'FEATURE_BUILD_SUPPORT: false' > "$reg_root/quay-config/config.yaml"
leaf_fp=$(_fp "$reg_root/quay-config/ssl.cert")
reg_ensure_server_leaf quay
if [ "$reg_leaf_reissued" = 1 ] \
	&& [ "$(_fp "$reg_root/quay-config/ssl.cert")" = "$leaf_fp" ] \
	&& grep -qx "SERVER_HOSTNAME: leaf-b.example.com:${reg_port}" "$reg_root/quay-config/config.yaml" \
	&& grep -qx 'FEATURE_BUILD_SUPPORT: false' "$reg_root/quay-config/config.yaml"; then
	_ok "quay sets SERVER_HOSTNAME to this host when the leaf already matches"
else
	_fail "quay hostname: reissued=$reg_leaf_reissued line=$(awk '/^SERVER_HOSTNAME:/{print}' "$reg_root/quay-config/config.yaml")"
fi
reg_ensure_server_leaf quay
if [ "$reg_leaf_reissued" = 0 ]; then
	_ok "quay leaves a matching SERVER_HOSTNAME unchanged"
else
	_fail "quay hostname match: reissued=$reg_leaf_reissued"
fi

cat > "$WORK/bin/podman" << 'EOF'
#!/bin/bash
printf '%s\n' "$*" >> "$ABA_LEAF_PODMAN"
exit 0
EOF
chmod +x "$WORK/bin/podman"
export ABA_LEAF_PODMAN=$WORK/podman.log
rm -f "$WORK/podman.log"
reg_host=leaf-b.example.com
PATH="$WORK/bin:$PATH" reg_quay_reissue_installed_leaf
if [ "$reg_leaf_reissued" = 0 ] && [ ! -s "$WORK/podman.log" ]; then
	_ok "quay install leaves a matching leaf and does not restart the pod"
else
	_fail "quay install match restarted: reissued=$reg_leaf_reissued podman=[$(cat "$WORK/podman.log" 2>/dev/null)]"
fi
rm -f "$WORK/podman.log"
reg_host=leaf-c.example.com
PATH="$WORK/bin:$PATH" reg_quay_reissue_installed_leaf
if [ "$reg_leaf_reissued" = 1 ] && grep -q 'pod restart quay-pod' "$WORK/podman.log"; then
	_ok "quay install restarts the pod after it rewrites the leaf"
else
	_fail "quay install reissue: reissued=$reg_leaf_reissued podman=[$(cat "$WORK/podman.log" 2>/dev/null)]"
fi

reg_root=$WORK/quay-missing
mkdir -p "$reg_root"
out=$(reg_ensure_server_leaf quay 2>&1) || rc=$?
if [ "${rc:-0}" -ne 0 ] && printf '%s\n' "$out" | grep -q 'not a file in the data directory'; then
	_ok "quay with no server certificate stops"
else
	_fail "quay missing: rc=${rc:-0} out=[$out]"
fi
unset rc
reg_quay_reissue_installed_leaf
rc=$?
if [ "$rc" -eq 0 ]; then
	_ok "quay install with no server certificate leaves the installer certificate alone"
else
	_fail "quay install missing: rc=$rc"
fi
unset rc

if ! reg_omr_local_supported; then
	echo "=== omr ==="
	_gate_name="func-omr-leaf-$$"
	_gate_dir="$ROOT/$_gate_name"
	rm -rf "$_gate_dir"
	_rc=0
	if ! "$ROOT/aba" -y mirror --name "$_gate_name" >/dev/null 2>&1; then
		_fail "could not create a mirror directory for aba install"
	else
		_out=$("$ROOT/aba" -y -d "$_gate_name" --vendor omr install 2>&1) || _rc=$?
		if [ "$_rc" -ne 0 ] \
			&& printf '%s\n' "$_out" | grep -F -q 'OMR 3 runs only on RHEL 9 or RHEL 10.' \
			&& [ ! -f "$_gate_dir/.available" ]; then
			_ok "aba install refuses OMR on this host"
		else
			_fail "aba install rc=$_rc available=$([ -f "$_gate_dir/.available" ] && echo yes || echo no) out=[${_out:-empty}]"
		fi
	fi
	rm -rf "$_gate_dir"
else
echo "=== omr ==="

reg_host=leaf-a.example.com
reg_root=$WORK/omr
reg_ensure_server_leaf omr
ca_fp=$(_fp "$reg_root/rootCA.pem")
leaf_fp=$(_fp "$reg_root/ssl.cert")
days=$(_days "$reg_root/ssl.cert")
if [ "$reg_leaf_reissued" = 1 ] \
	&& [ "$(stat -c '%a' "$reg_root/rootCA.key")" = 600 ] \
	&& [ "$(stat -c '%a' "$reg_root/ssl.key")" = 600 ] \
	&& openssl x509 -in "$reg_root/rootCA.pem" -noout -text 2>/dev/null | grep -q 'CA:TRUE' \
	&& openssl verify -CAfile "$reg_root/rootCA.pem" "$reg_root/ssl.cert" >/dev/null 2>&1 \
	&& openssl x509 -in "$reg_root/ssl.cert" -noout -ext subjectAltName 2>/dev/null | grep -q 'DNS:leaf-a.example.com' \
	&& [ "$days" -ge 3640 ] && [ "$days" -le 3650 ]; then
	_ok "omr creates a CA key (0600) and a leaf for this host"
else
	_fail "omr create: reissued=$reg_leaf_reissued key=$(stat -c '%a' "$reg_root/rootCA.key" 2>/dev/null) days=$days"
fi

reg_ensure_server_leaf omr
if [ "$reg_leaf_reissued" = 0 ] && [ "$(_fp "$reg_root/rootCA.pem")" = "$ca_fp" ] && [ "$(_fp "$reg_root/ssl.cert")" = "$leaf_fp" ]; then
	_ok "omr leaves a matching leaf and its CA unchanged"
else
	_fail "omr match: reissued=$reg_leaf_reissued"
fi

reg_host=leaf-b.example.com
reg_ensure_server_leaf omr
if [ "$reg_leaf_reissued" = 1 ] \
	&& [ "$(_fp "$reg_root/rootCA.pem")" = "$ca_fp" ] \
	&& [ "$(_fp "$reg_root/ssl.cert")" != "$leaf_fp" ] \
	&& openssl verify -CAfile "$reg_root/rootCA.pem" "$reg_root/ssl.cert" >/dev/null 2>&1 \
	&& openssl x509 -in "$reg_root/ssl.cert" -noout -ext subjectAltName 2>/dev/null | grep -q 'DNS:leaf-b.example.com'; then
	_ok "omr reissues the leaf for the new host and keeps the CA"
else
	_fail "omr reissue: reissued=$reg_leaf_reissued"
fi

# mirror-registry writes rootCA.pem and the leaf. It does not write rootCA.key.
_omr_vendor_tree() {
	local host="$1"
	local dest="$2"
	local cakey="$WORK/vendor-ca.key"
	mkdir -p "$dest"
	openssl req -x509 -newkey rsa:2048 -nodes -sha256 -days 3650 \
		-subj '/CN=vendor-ca' -addext 'basicConstraints=critical,CA:TRUE' \
		-keyout "$cakey" -out "$dest/rootCA.pem" >/dev/null 2>&1
	openssl req -new -newkey rsa:2048 -nodes -keyout "$dest/ssl.key" \
		-subj "/CN=$host" -addext "subjectAltName=DNS:$host" \
		-out "$WORK/vendor.csr" >/dev/null 2>&1
	openssl x509 -req -in "$WORK/vendor.csr" -CA "$dest/rootCA.pem" -CAkey "$cakey" \
		-set_serial 0x01 -days 3650 -sha256 -copy_extensions copy \
		-out "$dest/ssl.cert" >/dev/null 2>&1
	rm -f "$cakey" "$WORK/vendor.csr"
	chmod 600 "$dest/ssl.key"
}

reg_host=leaf-a.example.com
reg_root=$WORK/omr-vendor
_omr_vendor_tree leaf-a.example.com "$reg_root"
ca_fp=$(_fp "$reg_root/rootCA.pem")
leaf_fp=$(_fp "$reg_root/ssl.cert")
reg_ensure_server_leaf omr
if [ "$reg_leaf_reissued" = 0 ] \
	&& [ "$(_fp "$reg_root/rootCA.pem")" = "$ca_fp" ] \
	&& [ "$(_fp "$reg_root/ssl.cert")" = "$leaf_fp" ] \
	&& [ ! -e "$reg_root/rootCA.key" ]; then
	_ok "omr leaves a vendor CA in place when the leaf already names this host"
else
	_fail "omr vendor match: reissued=$reg_leaf_reissued key=$([ -e "$reg_root/rootCA.key" ] && echo yes || echo no)"
fi

reg_host=leaf-b.example.com
rc=0
out=$(reg_ensure_server_leaf omr 2>&1) || rc=$?
if [ "$rc" -ne 0 ] \
	&& printf '%s\n' "$out" | grep -q 'no rootCA.key' \
	&& [ "$(_fp "$reg_root/rootCA.pem")" = "$ca_fp" ] \
	&& [ "$(_fp "$reg_root/ssl.cert")" = "$leaf_fp" ] \
	&& [ ! -e "$reg_root/rootCA.key" ]; then
	_ok "omr refuses to replace a vendor CA when the leaf names another host"
else
	_fail "omr vendor mismatch: rc=$rc key=$([ -e "$reg_root/rootCA.key" ] && echo yes || echo no)"
fi
unset rc

echo "=== omr install passes the leaf ==="

cat > "$WORK/bin/mirror-registry" << 'EOF'
#!/bin/bash
printf '%s\n' "$*" > "$ABA_LEAF_ARGS"
dir=""
prev=""
for a in "$@"; do
	if [ "$prev" = "-data-dir" ]; then
		dir=$a
	fi
	prev=$a
done
# The real installer deletes the CA pem and leaves the key.
rm -f "$dir/rootCA.pem"
exit 0
EOF
chmod +x "$WORK/bin/mirror-registry"
cat > "$WORK/bin/ssh" << 'EOF'
#!/bin/bash
cmd=""
for a in "$@"; do cmd=$a; done
bash -c "$cmd"
EOF
chmod +x "$WORK/bin/ssh"

export ABA_LEAF_ARGS=$WORK/args
reg_host=leaf-a.example.com
reg_port=5445
reg_root=$WORK/omr-install
reg_url="https://$reg_host:$reg_port"
touch "$WORK/omr-image.tgz"

reg_ensure_server_leaf omr
ca_fp=$(_fp "$reg_root/rootCA.pem")
reg_omr_install_or_recover "$WORK/bin/mirror-registry" "$WORK/omr-image.tgz"
set +e
if grep -q -- '-ssl-cert' "$WORK/args" && grep -q -- '-ssl-key' "$WORK/args" \
	&& grep -q -- '-init-password-stdin' "$WORK/args" \
	&& grep -q -- "$reg_root/ssl.cert" "$WORK/args" \
	&& [ -s "$reg_root/ssl.cert" ] && [ -s "$reg_root/rootCA.key" ]; then
	_ok "fresh omr install is given -ssl-cert and -ssl-key"
else
	_fail "fresh omr install args: [$(cat "$WORK/args" 2>/dev/null)]"
fi
stash=$(shopt -s nullglob; echo /tmp/aba-omr-ca.*)
if [ "$(_fp "$reg_root/rootCA.pem")" = "$ca_fp" ] && [ -z "$stash" ]; then
	_ok "fresh omr install puts the CA back when the installer removes it"
else
	_fail "fresh omr install CA: fp=$(_fp "$reg_root/rootCA.pem") want=$ca_fp stash=$stash"
fi

mkdir -p "$reg_root/auth"
printf '%s\n' "$reg_pw" > "$reg_root/auth/admin-password"
reg_omr_install_or_recover "$WORK/bin/mirror-registry" "$WORK/omr-image.tgz"
set +e
if grep -q -- '-ssl-cert' "$WORK/args" && grep -q -- '-ssl-key' "$WORK/args" \
	&& ! grep -q -- '-init-password-stdin' "$WORK/args"; then
	_ok "existing-data omr install is given -ssl-cert and -ssl-key"
else
	_fail "existing omr install args: [$(cat "$WORK/args" 2>/dev/null)]"
fi
if [ "$(_fp "$reg_root/rootCA.pem")" = "$ca_fp" ]; then
	_ok "existing-data omr install puts the CA back when the installer removes it"
else
	_fail "existing omr install CA: fp=$(_fp "$reg_root/rootCA.pem") want=$ca_fp"
fi

mkdir -p "$WORK/remote"
cp "$WORK/bin/mirror-registry" "$WORK/remote/mirror-registry"
reg_root=$WORK/omr-remote
reg_ensure_server_leaf omr
ca_fp=$(_fp "$reg_root/rootCA.pem")
PATH="$WORK/bin:$PATH" reg_omr_install_or_recover unused "$WORK/omr-image.tgz" ssh "$WORK/remote"
set +e
if grep -q -- '-ssl-cert' "$WORK/args" && grep -q -- '-ssl-key' "$WORK/args" \
	&& grep -q -- '-init-password-stdin' "$WORK/args" \
	&& [ -s "$reg_root/ssl.cert" ]; then
	_ok "remote omr install is given -ssl-cert and -ssl-key"
else
	_fail "remote omr install args: [$(cat "$WORK/args" 2>/dev/null)]"
fi
stash=$(shopt -s nullglob; echo /tmp/aba-omr-ca.*)
if [ "$(_fp "$reg_root/rootCA.pem")" = "$ca_fp" ] && [ -z "$stash" ]; then
	_ok "remote omr install puts the CA back when the installer removes it"
else
	_fail "remote omr install CA: fp=$(_fp "$reg_root/rootCA.pem") want=$ca_fp stash=$stash"
fi
if grep -q 'reg_post_install "\$reg_root/rootCA.pem" "\$_OMR_VENDOR"' "$ROOT/scripts/reg-install-omr.sh" \
	&& ! grep -q '_omr_ca=' "$ROOT/scripts/reg-install-omr.sh"; then
	_ok "local omr install trusts rootCA.pem"
else
	_fail "local omr install does not trust rootCA.pem"
fi

echo "=== omr install clears a leftover service and retries ==="

# The installer exits after writing the unit. The next install finds that
# unit and refuses. Recovery uninstalls, keeps the data, and installs once.
cat > "$WORK/bin/mirror-registry" << 'EOF'
#!/bin/bash
printf '%s\n' "$*" >> "$ABA_LEAF_ARGS"
dir=""
prev=""
for a in "$@"; do
	if [ "$prev" = "-data-dir" ]; then
		dir=$a
	fi
	prev=$a
done
if [ "$1" = uninstall ]; then
	rm -f "$dir/quadlet"
	exit 0
fi
rm -f "$dir/rootCA.pem"
if [ -f "$dir/quadlet" ]; then
	echo "existing installation found at /etc/containers/systemd/quay.container"
	exit 1
fi
exit 0
EOF
chmod +x "$WORK/bin/mirror-registry"

reg_root=$WORK/omr-retry
reg_host=leaf-a.example.com
reg_port=5445
reg_url="https://$reg_host:$reg_port"
rm -f "$WORK/args"
reg_ensure_server_leaf omr
ca_fp=$(_fp "$reg_root/rootCA.pem")
mkdir -p "$reg_root/auth"
printf '%s\n' "$reg_pw" > "$reg_root/auth/admin-password"
touch "$reg_root/quadlet"
retry_rc=0
retry_out=$(reg_omr_install_or_recover "$WORK/bin/mirror-registry" "$WORK/omr-image.tgz" 2>&1) || retry_rc=$?
if [ "$retry_rc" -eq 0 ] \
	&& grep -q '^uninstall ' "$WORK/args" \
	&& [ ! -e "$reg_root/quadlet" ] \
	&& [ "$(_fp "$reg_root/rootCA.pem")" = "$ca_fp" ] \
	&& printf '%s\n' "$retry_out" | grep -q 'left the service in place'; then
	_ok "existing unit: uninstall, keep data, install once"
else
	_fail "existing unit retry: rc=$retry_rc quadlet=$([ -e "$reg_root/quadlet" ] && echo yes || echo no) args=[$(cat "$WORK/args" 2>/dev/null)]"
fi
stash=$(shopt -s nullglob; echo /tmp/aba-omr-ca.*)
if [ -z "$stash" ]; then
	_ok "existing unit retry removes the CA stash"
else
	_fail "existing unit retry left stash: $stash"
fi

cat > "$WORK/bin/mirror-registry" << 'EOF'
#!/bin/bash
printf '%s\n' "$*" >> "$ABA_LEAF_ARGS"
dir=""
prev=""
for a in "$@"; do
	if [ "$prev" = "-data-dir" ]; then
		dir=$a
	fi
	prev=$a
done
if [ "$1" = uninstall ]; then
	rm -f "$dir/quadlet"
	exit 0
fi
rm -f "$dir/rootCA.pem"
if [ ! -f "$dir/started-once" ]; then
	touch "$dir/quadlet" "$dir/started-once"
	echo "start service: exit status 1"
	exit 1
fi
exit 0
EOF
rm -f "$WORK/args" "$reg_root/quadlet" "$reg_root/started-once"
retry_rc=0
retry_out=$(reg_omr_install_or_recover "$WORK/bin/mirror-registry" "$WORK/omr-image.tgz" 2>&1) || retry_rc=$?
if [ "$retry_rc" -eq 0 ] \
	&& grep -q '^uninstall ' "$WORK/args" \
	&& [ ! -e "$reg_root/quadlet" ] \
	&& [ "$(_fp "$reg_root/rootCA.pem")" = "$ca_fp" ]; then
	_ok "failed start: uninstall, keep data, install once"
else
	_fail "failed start retry: rc=$retry_rc quadlet=$([ -e "$reg_root/quadlet" ] && echo yes || echo no)"
fi

cat > "$WORK/bin/mirror-registry" << 'EOF'
#!/bin/bash
printf '%s\n' "$*" >> "$ABA_LEAF_ARGS"
if [ "$1" = uninstall ]; then
	exit 0
fi
echo "pull access denied"
exit 1
EOF
rm -f "$WORK/args"
retry_rc=0
reg_omr_install_or_recover "$WORK/bin/mirror-registry" "$WORK/omr-image.tgz" >/dev/null 2>&1 || retry_rc=$?
if [ "$retry_rc" -ne 0 ] && ! grep -q '^uninstall ' "$WORK/args"; then
	_ok "an unrelated install failure does not uninstall"
else
	_fail "unrelated failure: rc=$retry_rc args=[$(cat "$WORK/args" 2>/dev/null)]"
fi

fi

echo "=== regcreds and a running registry ==="

reg_root=$WORK/docker
reg_host=leaf-b.example.com
regcreds_dir=$WORK/regcreds
mkdir -p "$regcreds_dir"
cp "$reg_root/data/.docker-certs/ca.crt" "$regcreds_dir/rootCA.pem"
rm -f "$WORK/trust.log"
_reg_sync_regcreds_ca docker
if [ ! -s "$WORK/trust.log" ] && [ "$(_fp "$regcreds_dir/rootCA.pem")" = "$(_fp "$reg_root/data/.docker-certs/ca.crt")" ]; then
	_ok "a saved CA with the same fingerprint is left alone"
else
	_fail "ca match updated trust: [$(cat "$WORK/trust.log" 2>/dev/null)]"
fi

openssl req -x509 -newkey rsa:2048 -nodes -sha256 -days 30 -subj '/CN=other' \
	-keyout "$WORK/other.key" -out "$regcreds_dir/rootCA.pem" >/dev/null 2>&1
rm -f "$WORK/trust.log"
_reg_sync_regcreds_ca docker
if [ "$(_fp "$regcreds_dir/rootCA.pem")" = "$(_fp "$reg_root/data/.docker-certs/ca.crt")" ] \
	&& [ "$(cat "$WORK/trust.log" 2>/dev/null)" = "$regcreds_dir/rootCA.pem" ]; then
	_ok "a different saved CA is replaced from the data directory"
else
	_fail "ca sync: trust=[$(cat "$WORK/trust.log" 2>/dev/null)]"
fi

# Port check is a connect, not ss. This timeout stands in for an open port.
cat > "$WORK/bin/timeout" << 'EOF'
#!/bin/bash
exit 0
EOF
chmod +x "$WORK/bin/timeout"
cat > "$WORK/bin/podman" << 'EOF'
#!/bin/bash
printf '%s\n' "$*" >> "$ABA_LEAF_PODMAN"
exit 1
EOF
chmod +x "$WORK/bin/podman"
export ABA_LEAF_PODMAN=$WORK/podman.log
rm -f "$WORK/podman.log"
leaf_fp=$(_fp "$reg_root/data/.docker-certs/registry.crt")
reg_port=5443
INFO_ABA=1
out=$(PATH="$WORK/bin:$PATH" reg_start_vendor docker 2>&1) || rc=$?
if [ "${rc:-0}" -eq 0 ] && [ ! -s "$WORK/podman.log" ] \
	&& [ "$(_fp "$reg_root/data/.docker-certs/registry.crt")" = "$leaf_fp" ] \
	&& printf '%s\n' "$out" | grep -q 'already running'; then
	_ok "start leaves a running registry untouched"
else
	_fail "start while up: rc=${rc:-0} podman=[$(cat "$WORK/podman.log" 2>/dev/null)] out=[$out]"
fi
unset rc

# Port stays open, but the leaf names another host. Start must reload it.
rm -f "$WORK/podman.log"
reg_host=leaf-d.example.com
cat > "$WORK/bin/podman" << 'EOF'
#!/bin/bash
printf '%s\n' "$*" >> "$ABA_LEAF_PODMAN"
exit 0
EOF
out=$(PATH="$WORK/bin:$PATH" reg_start_vendor docker 2>&1) || rc=$?
if [ "${rc:-0}" -eq 0 ] \
	&& openssl x509 -in "$reg_root/data/.docker-certs/registry.crt" -noout -ext subjectAltName 2>/dev/null | grep -q 'DNS:leaf-d.example.com' \
	&& grep -q 'restart registry-5443' "$WORK/podman.log"; then
	_ok "start restarts a running registry after it reissues the leaf"
else
	_fail "start while up with the wrong name: rc=${rc:-0} podman=[$(cat "$WORK/podman.log" 2>/dev/null)]"
fi
unset rc

# Port closed on the first connect, open after start.
cat > "$WORK/bin/timeout" << 'EOF'
#!/bin/bash
n=0
[ -f "$ABA_SS_COUNT" ] && n=$(cat "$ABA_SS_COUNT")
n=$((n + 1))
printf '%s\n' "$n" > "$ABA_SS_COUNT"
if [ "$n" -eq 1 ]; then
	exit 1
fi
exit 0
EOF
cat > "$WORK/bin/podman" << 'EOF'
#!/bin/bash
printf '%s\n' "$*" >> "$ABA_LEAF_PODMAN"
exit 0
EOF
export ABA_SS_COUNT=$WORK/ss.count
rm -f "$WORK/ss.count" "$WORK/podman.log"
reg_host=leaf-c.example.com
ca_fp=$(_fp "$reg_root/data/.docker-certs/ca.crt")
out=$(PATH="$WORK/bin:$PATH" reg_start_vendor docker 2>&1) || rc=$?
if [ "${rc:-0}" -eq 0 ] \
	&& [ "$(_fp "$reg_root/data/.docker-certs/ca.crt")" = "$ca_fp" ] \
	&& openssl x509 -in "$reg_root/data/.docker-certs/registry.crt" -noout -ext subjectAltName 2>/dev/null | grep -q 'DNS:leaf-c.example.com' \
	&& grep -q 'start registry-5443' "$WORK/podman.log"; then
	_ok "start reissues a leaf for this host, then starts the registry"
else
	_fail "start while down: rc=${rc:-0} podman=[$(cat "$WORK/podman.log" 2>/dev/null)] san=[$(openssl x509 -in "$reg_root/data/.docker-certs/registry.crt" -noout -ext subjectAltName 2>/dev/null)]"
fi

# ss lists nothing. The first connect is open, so stop must run podman.
# The next connect is closed, so the wait after stop returns.
cat > "$WORK/bin/ss" << 'EOF'
#!/bin/bash
printf '%s\n' "ss $*" >> "$ABA_LEAF_PODMAN"
exit 0
EOF
chmod +x "$WORK/bin/ss"
cat > "$WORK/bin/timeout" << 'EOF'
#!/bin/bash
n=0
[ -f "$ABA_SS_COUNT" ] && n=$(cat "$ABA_SS_COUNT")
n=$((n + 1))
printf '%s\n' "$n" > "$ABA_SS_COUNT"
if [ "$n" -eq 1 ]; then
	exit 0
fi
exit 1
EOF
cat > "$WORK/bin/podman" << 'EOF'
#!/bin/bash
printf '%s\n' "$*" >> "$ABA_LEAF_PODMAN"
exit 0
EOF
rm -f "$WORK/ss.count" "$WORK/podman.log"
reg_port=5443
out=$(PATH="$WORK/bin:$PATH" reg_stop_vendor docker 2>&1) || rc=$?
if [ "${rc:-0}" -eq 0 ] \
	&& grep -q 'stop registry-5443' "$WORK/podman.log" \
	&& ! grep -q '^ss ' "$WORK/podman.log" \
	&& ! printf '%s\n' "$out" | grep -q 'already stopped'; then
	_ok "stop connects and stops a registry that ss does not list"
else
	_fail "stop while published: rc=${rc:-0} podman=[$(cat "$WORK/podman.log" 2>/dev/null)] out=[$out]"
fi
unset rc

echo "=== stale port ==="

# Connect succeeds. ss is on PATH and would have been the old check.
# The report must still say the port is up, and ss must not be called.
cat > "$WORK/bin/timeout" << 'EOF'
#!/bin/bash
exit 0
EOF
cat > "$WORK/bin/ss" << 'EOF'
#!/bin/bash
printf '%s\n' "ss $*" >> "$ABA_LEAF_PODMAN"
exit 0
EOF
cat > "$WORK/bin/podman" << 'EOF'
#!/bin/bash
exit 1
EOF
chmod +x "$WORK/bin/timeout" "$WORK/bin/ss" "$WORK/bin/podman"
: > "$WORK/podman.log"
unset REG_DELETE_DATA
reg_port=5443
reg_root=$WORK/docker
rc=0
report=$(set -e; PATH="$WORK/bin:$PATH" reg_stale_report docker 2>"$WORK/stale.err") || rc=$?
if [ "$rc" -eq 0 ] \
	&& printf '%s\n' "$report" | grep -q 'Port 5443 still listening' \
	&& ! grep -q '^ss ' "$WORK/podman.log"; then
	_ok "a connect with no ss entry is still a listening port"
else
	_fail "stale while published: rc=$rc report=[$report] ss=[$(cat "$WORK/podman.log" 2>/dev/null)] err=[$(cat "$WORK/stale.err" 2>/dev/null)]"
fi
unset rc

# Connection refused is a free port. The report stays empty of that line.
cat > "$WORK/bin/timeout" << 'EOF'
#!/bin/bash
exit 1
EOF
rm -f "$WORK/podman.log" "$WORK/stale.err"
rc=0
report=$(set -e; PATH="$WORK/bin:$PATH" reg_stale_report docker 2>"$WORK/stale.err") || rc=$?
if [ "$rc" -eq 0 ] && ! printf '%s\n' "$report" | grep -q 'still listening'; then
	_ok "a refused connect is not a listening port"
else
	_fail "stale while closed: rc=$rc report=[$report]"
fi
unset rc

# A hung connect is not "gone". The probe aborts.
cat > "$WORK/bin/timeout" << 'EOF'
#!/bin/bash
exit 124
EOF
rm -f "$WORK/stale.err"
rc=0
( set -e; PATH="$WORK/bin:$PATH" reg_stale_report docker ) >"$WORK/stale.out" 2>"$WORK/stale.err" || rc=$?
if [ "$rc" -ne 0 ] && grep -q 'Registry probe failed (port 5443, rc=124)' "$WORK/stale.err"; then
	_ok "a connect timeout aborts the stale report"
else
	_fail "stale timeout: rc=$rc err=[$(cat "$WORK/stale.err" 2>/dev/null)]"
fi
unset rc

# A TIME_WAIT socket is not a listen socket. Bind still fails until it is gone.
cat > "$WORK/bin/ss" << 'EOF'
#!/bin/bash
echo "TIME-WAIT 0 0 127.0.0.1:5445 127.0.0.1:1"
exit 0
EOF
chmod +x "$WORK/bin/ss"
if ! PATH="$WORK/bin:$PATH" _reg_port_bindable "" 5445; then
	_ok "a TIME_WAIT socket means the port is not bindable"
else
	_fail "TIME_WAIT socket was treated as bindable"
fi
cat > "$WORK/bin/ss" << 'EOF'
#!/bin/bash
exit 0
EOF
if PATH="$WORK/bin:$PATH" _reg_port_bindable "" 5445; then
	_ok "an empty TCP table means the port is bindable"
else
	_fail "empty TCP table was treated as not bindable"
fi

echo "Results: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
