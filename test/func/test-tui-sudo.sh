#!/bin/bash
# Progress runs abort when sudo would ask for a password.
# A firewall port and a DNS record that are already correct are not rewritten.

cd "$(dirname "$0")/../.." || exit 1
ROOT=$PWD
export ABA_ROOT=$ROOT
unset ABA_PROGRESS_FIFO

pass=0
fail=0
_pass() { pass=$(( pass + 1 )); printf '  \033[32mPASS\033[0m  %s\n' "$*"; }
_fail() { fail=$(( fail + 1 )); printf '  \033[31mFAIL\033[0m  %s\n' "$*"; }

WORK=$(mktemp -d /tmp/aba-tui-sudo.XXXXXX)
export WORK
trap 'rm -rf "$WORK"' EXIT

# shellcheck source=scripts/reg-common.sh
source "$ROOT/scripts/reg-common.sh"
aba_abort() { printf 'ABORT:%s\n' "$*"; exit 9; }

mkdir -p "$WORK/bin" "$WORK/rootbin"
cat > "$WORK/bin/sudo" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" >> "$WORK/sudo.log"
exit 1
EOF
cat > "$WORK/rootbin/id" <<'EOF'
#!/bin/bash
if [ "$1" = "-u" ]; then
	printf '%s\n' 0
	exit 0
fi
exec /usr/bin/id "$@"
EOF
cat > "$WORK/bin/firewall-cmd" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" >> "$WORK/fw.log"
case "$1" in
--query-port=*)
	[ -f "$WORK/already" ] && exit 0
	exit 1
	;;
*)
	exit 0
	;;
esac
EOF
cat > "$WORK/bin/systemctl" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" >> "$WORK/sc.log"
exit 0
EOF
chmod +x "$WORK/bin/sudo" "$WORK/rootbin/id" "$WORK/bin/firewall-cmd" "$WORK/bin/systemctl"

# The command line must not call sudo just to see if it works.
: > "$WORK/sudo.log"
(
	PATH="$WORK/bin:$PATH"
	hash -r
	unset ABA_PROGRESS_FIFO
	aba_tui_sudo_ready
)
if [ $? -eq 0 ] && [ ! -s "$WORK/sudo.log" ]; then
	_pass "command line does not test sudo"
else
	_fail "command line tested sudo or did not return 0"
fi

out=$(
	PATH="$WORK/bin:$PATH"
	hash -r
	unset ABA_PROGRESS_FIFO
	aba_tui_sudo_ready --now
	printf '%s\n' "after:$?"
)
if [ "$out" = "after:1" ]; then
	_pass "progress launcher returns when sudo needs a password"
else
	_fail "progress launcher should return 1, got: $out"
fi

out=$(
	PATH="$WORK/bin:$PATH"
	hash -r
	export ABA_PROGRESS_FIFO="$WORK/fifo"
	aba_tui_sudo_ready
	printf '%s\n' SURVIVED
) && rc=0 || rc=$?
if [ "$rc" -eq 9 ] && printf '%s\n' "$out" | grep -q 'Passwordless sudo' && ! printf '%s\n' "$out" | grep -q SURVIVED; then
	_pass "progress command aborts when sudo needs a password"
else
	_fail "progress command should abort (rc=$rc): $out"
fi

cat > "$WORK/bin/sudo" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" >> "$WORK/sudo.log"
exit 0
EOF
chmod +x "$WORK/bin/sudo"
: > "$WORK/sudo.log"
out=$(
	PATH="$WORK/bin:/usr/bin:/bin"
	hash -r
	export ABA_PROGRESS_FIFO="$WORK/fifo"
	aba_tui_sudo_ready
	printf '%s\n' OK
)
if [ "$out" = "OK" ] && grep -q -- '-n true' "$WORK/sudo.log"; then
	_pass "progress command continues when sudo -n works"
else
	_fail "working sudo should let the progress command continue: $out"
fi

# Root is checked before sudo, so a uid of 0 must not call a failing sudo.
cat > "$WORK/bin/sudo" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" >> "$WORK/sudo.log"
exit 1
EOF
chmod +x "$WORK/bin/sudo"
: > "$WORK/sudo.log"
out=$(
	PATH="$WORK/rootbin:$WORK/bin:/usr/bin:/bin"
	hash -r
	export ABA_PROGRESS_FIFO="$WORK/fifo"
	aba_tui_sudo_ready
	printf '%s\n' OK
)
if [ "$out" = "OK" ] && [ ! -s "$WORK/sudo.log" ]; then
	_pass "root skips the sudo test"
else
	_fail "root should skip sudo, got: $out"
fi

# Firewall: already open means no reload, and the caller must not treat it as our change.
reg_port=8443
eval "$(sed -n 's/^	local add_live=/add_live=/p' "$ROOT/scripts/reg-common.sh")"
touch "$WORK/already"
: > "$WORK/fw.log"
out=$(
	SUDO=
	PATH="$WORK/bin:/usr/bin:/bin"
	hash -r
	unset ABA_PROGRESS_FIFO
	_reg_fw_root "" "$add_live"
)
if [ "$out" = "same" ] && grep -q -- '--query-port=8443/tcp' "$WORK/fw.log" && ! grep -q -- '--reload' "$WORK/fw.log"; then
	_pass "open firewall skips the reload when the port is already open"
else
	_fail "already-open port should skip reload, got: $out / $(tr '\n' ' ' < "$WORK/fw.log")"
fi

rm -f "$WORK/already"
: > "$WORK/fw.log"
out=$(
	SUDO=
	PATH="$WORK/bin:/usr/bin:/bin"
	hash -r
	unset ABA_PROGRESS_FIFO
	_reg_fw_root "" "$add_live"
)
if [ "$out" = "updated" ] && grep -q -- '--add-port=8443/tcp' "$WORK/fw.log" && grep -q -- '--reload' "$WORK/fw.log"; then
	_pass "closed firewall port is added and reloaded"
else
	_fail "closed port should be added, got: $out / $(tr '\n' ' ' < "$WORK/fw.log")"
fi

# The remote command is the same script, quoted so || is not eaten locally.
quoted=$(printf '%q' "$add_live")
touch "$WORK/already"
: > "$WORK/fw.log"
out=$(
	PATH="$WORK/bin:/usr/bin:/bin"
	hash -r
	bash -c "bash -c $quoted"
)
if [ "$out" = "same" ] && ! grep -q -- '--reload' "$WORK/fw.log"; then
	_pass "remote firewall script keeps the query and the reload together"
else
	_fail "quoted remote script broke, got: $out"
fi

eval "$(sed -n '/^_infra_dns_apply()/,/^}/p' "$ROOT/scripts/infra-dns.sh")"
body=$'address=/api.t.example.com/10.1.1.1\naddress=/.apps.t.example.com/10.1.1.1'
conf="$WORK/zone.conf"
: > "$WORK/sc.log"
(
	SUDO=
	PATH="$WORK/bin:/usr/bin:/bin"
	hash -r
	unset ABA_PROGRESS_FIFO
	_infra_dns_apply "$conf" "$body"
)
if grep -q 'address=/api.t.example.com/10.1.1.1' "$conf" && grep -q 'restart dnsmasq' "$WORK/sc.log"; then
	_pass "new DNS record is written and dnsmasq restarts"
else
	_fail "new DNS record was not written"
fi
chmod 600 "$conf"
: > "$WORK/sc.log"
(
	SUDO=
	PATH="$WORK/bin:/usr/bin:/bin"
	hash -r
	unset ABA_PROGRESS_FIFO
	_infra_dns_apply "$conf" "$body"
)
if [ ! -s "$WORK/sc.log" ] && grep -q 'address=/api.t.example.com/10.1.1.1' "$conf"; then
	_pass "matching DNS record does not restart dnsmasq"
else
	_fail "matching DNS record restarted dnsmasq: $(cat "$WORK/sc.log")"
fi

if grep -q 'sudo systemctl is-active quay.service' "$ROOT/scripts/reg-common.sh"; then
	_fail "quay active check still uses sudo"
else
	_pass "quay active check does not use sudo"
fi
if grep -q 'sudo systemctl stop quay.service' "$ROOT/scripts/reg-common.sh" \
	&& grep -q 'iptables -C INPUT -p tcp --dport ${reg_port} -j ACCEPT >/dev/null 2>&1 && iptables -D' "$ROOT/scripts/reg-common.sh"; then
	_pass "quay stop still uses sudo, and iptables close checks the rule first"
else
	_fail "quay stop or iptables close lost the root command"
fi

echo ""
echo "Results: $pass passed, $fail failed"
exit "$fail"
