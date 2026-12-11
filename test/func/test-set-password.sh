#!/bin/bash
# aba setpassword hashes stdin with htpasswd and JSON-patches the kubeadmin secret.
# No cluster is contacted: oc and the API port are local stand-ins.

set -eo pipefail

cd "$(dirname "$0")/../.."
export ABA_ROOT=$PWD

pass=0
fail=0
_pass() { pass=$(( pass + 1 )); printf '  PASS  %s\n' "$*"; }
_fail() { fail=$(( fail + 1 )); printf '  FAIL  %s\n' "$*"; }

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# Distinctive so a leak into the patch or the log is obvious. Not printed on failure.
pw='setpassword-func-test-secret'

bindir=$work/bin
mkdir -p "$bindir"
cat > "$bindir/oc" <<'EOF'
#!/bin/bash
if [ "$1" = "config" ]; then
	printf 'https://127.0.0.1:%s\n' "$API_PORT"
	exit 0
fi
prev=
for a in "$@"; do
	if [ "$prev" = "-p" ]; then
		printf '%s' "$a" > "$OC_PATCH"
		exit 0
	fi
	prev=$a
done
echo "unexpected oc args: $*" >&2
exit 1
EOF
chmod 755 "$bindir/oc"

python3 - "$work/port" <<'PY' &
import socket, sys, time
path = sys.argv[1]
s = socket.socket()
s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind(("127.0.0.1", 0))
s.listen(5)
open(path, "w").write(str(s.getsockname()[1]))
# use_cluster_auth probes the API, then setpassword probes again.
got = 0
s.settimeout(15)
while got < 4:
    try:
        c, _ = s.accept()
        c.close()
        got += 1
        s.settimeout(1)
    except socket.timeout:
        break
    except OSError:
        break
PY
listener=$!
for _ in 1 2 3 4 5 6 7 8 9 10; do
	[ -s "$work/port" ] && break
	sleep 0.1
done
port=$(cat "$work/port")

cluster=$work/pwtest
mkdir -p "$cluster/iso-agent-based/auth" "$work/home/.aba/clusters/pwtest.example.com"
printf '%s\n' 'cluster_name=pwtest' 'base_domain=example.com' > "$cluster/cluster.conf"
printf '%s\n' 'apiVersion: v1' 'kind: Config' > "$cluster/iso-agent-based/auth/kubeconfig"
printf '%s\n' 'old-password' > "$cluster/iso-agent-based/auth/kubeadmin-password"

export HOME=$work/home
export PATH="$bindir:$PATH"
export API_PORT=$port
export OC_PATCH=$work/patch.json

set +e
out=$(cd "$cluster" && printf '%s' "$pw" | "$ABA_ROOT/scripts/cluster-set-password.sh" 2>&1)
rc=$?
set -e

if [ "$rc" -eq 0 ] && printf '%s\n' "$out" | grep -q 'kubeadmin password updated'; then
	_pass "setpassword reports success"
else
	_fail "setpassword reports success (rc=$rc)"
fi

if ! printf '%s\n' "$out" | grep -qF -- "$pw"; then
	_pass "password is not printed"
else
	_fail "password is not printed"
fi

if [ -s "$OC_PATCH" ]; then
	python3 - "$OC_PATCH" "$work/ht" <<'PY'
import base64, json, pathlib, sys
patch = json.loads(pathlib.Path(sys.argv[1]).read_text())
op = patch[0]
assert op["op"] == "replace", op
assert op["path"] == "/data/kubeadmin", op
raw = base64.b64decode(op["value"])
pathlib.Path(sys.argv[2]).write_text("kubeadmin:" + raw.decode() + "\n")
PY
	if htpasswd -vb "$work/ht" kubeadmin "$pw" >/dev/null 2>&1; then
		_pass "secret value is a bcrypt hash of the stdin password"
	else
		_fail "secret value is a bcrypt hash of the stdin password"
	fi
else
	_fail "oc patch was not recorded"
fi

want=$work/want
printf '%s\n' "$pw" > "$want"
if cmp -s "$want" "$cluster/iso-agent-based/auth/kubeadmin-password" \
	&& cmp -s "$want" "$work/home/.aba/clusters/pwtest.example.com/kubeadmin-password"; then
	_pass "local kubeadmin-password files match stdin"
else
	_fail "local kubeadmin-password files match stdin"
fi

mode=$(stat -c %a "$cluster/iso-agent-based/auth/kubeadmin-password")
if [ "$mode" = "600" ]; then
	_pass "local password file is mode 600"
else
	_fail "local password file is mode 600 (mode=$mode)"
fi

# Empty stdin must not patch.
rm -f "$OC_PATCH"
set +e
empty_out=$(cd "$cluster" && printf '' | "$ABA_ROOT/scripts/cluster-set-password.sh" 2>&1)
empty_rc=$?
set -e
if [ "$empty_rc" -ne 0 ] && printf '%s\n' "$empty_out" | grep -q 'No password on standard input' && [ ! -s "$OC_PATCH" ]; then
	_pass "empty stdin is refused"
else
	_fail "empty stdin is refused (rc=$empty_rc)"
fi

# OpenShift kubeadmin rejects under 23 bytes. Must not reach the cluster.
shortpw='abcdefghij1234567890ab'
rm -f "$OC_PATCH"
set +e
short_out=$(cd "$cluster" && printf '%s' "$shortpw" | "$ABA_ROOT/scripts/cluster-set-password.sh" 2>&1)
short_rc=$?
set -e
if [ "$short_rc" -ne 0 ] && printf '%s\n' "$short_out" | grep -q 'at least 23 characters' \
	&& ! printf '%s\n' "$short_out" | grep -qF -- "$shortpw" && [ ! -s "$OC_PATCH" ]; then
	_pass "password under 23 characters is refused"
else
	_fail "password under 23 characters is refused (rc=$short_rc)"
fi

if grep -q 'cluster-set-password.sh' scripts/aba.sh \
	&& grep -q 'setpassword)' scripts/aba.sh; then
	_pass "aba dispatches setpassword"
else
	_fail "aba dispatches setpassword"
fi

wait "$listener" 2>/dev/null || true

echo
echo "Results: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
