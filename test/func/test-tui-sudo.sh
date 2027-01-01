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

WORK=$(mktemp -d "${TMPDIR:-/tmp}/aba-tui-sudo.XXXXXX")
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

out=$(
	SUDO=
	PATH="$WORK/bin:/usr/bin:/bin"
	hash -r
	unset ABA_PROGRESS_FIFO
	INFO_ABA=1
	reg_port=8443
	_reg_fw_opened=x
	reg_open_firewall
	printf '\nflag:%s\n' "${_reg_fw_opened}"
)
if printf '%s\n' "$out" | grep -q 'Firewall port 8443 is already open and was left alone.' \
	&& printf '%s\n' "$out" | grep -q 'flag:' \
	&& ! printf '%s\n' "$out" | grep -q 'flag:1' \
	&& ! printf '%s\n' "$out" | grep -q 'Opening firewall'; then
	_pass "already-open port says it was left alone"
else
	_fail "already-open port message: $out"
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

# --- sudo setup offer. Nothing here writes a real sudoers file. ---

text=$(aba_sudo_offer_text)
tui_text=$(aba_sudo_offer_tui_text)
if printf '%s\n' "$text" | grep -q 'run as a user or as root' \
	&& printf '%s\n' "$text" | grep -q 'firewall ports and DNS' \
	&& printf '%s\n' "$text" | grep -q 'Passwordless sudo is recommended' \
	&& printf '%s\n' "$tui_text" | grep -q 'abatui can be run as a user or as root' \
	&& printf '%s\n' "$tui_text" | grep -q 'sudo is the program that asks for it' \
	&& printf '%s\n' "$tui_text" | grep -q 'cannot show that prompt' \
	&& ! printf '%s\n' "$text" | grep -q 'abatui can be run'; then
	_pass "aba and the TUI each have their own sudo paragraph"
else
	_fail "offer text is missing a required sentence"
fi
_long=
while IFS= read -r _line; do
	[ "${#_line}" -le 60 ] || _long="$_line"
done <<EOF
$text
$tui_text
EOF
if [ -z "$_long" ]; then
	_pass "sudo paragraphs stay within 60 characters"
else
	_fail "sudo paragraph line is longer than 60: $_long"
fi

if [ "$(aba_sudo_passwordless_text steve)" = "steve ALL=(ALL) NOPASSWD:ALL" ] \
	&& [ "$(aba_sudo_passwordless_path steve)" = "/etc/sudoers.d/steve" ]; then
	_pass "passwordless drop-in is one replaced rule"
else
	_fail "passwordless body or path is wrong"
fi
if [ "$(aba_sudo_timeout_text steve 480)" = "$(printf 'Defaults:steve timestamp_type=global\nDefaults:steve timestamp_timeout=480')" ] \
	&& [ "$(aba_sudo_timeout_path steve)" = "/etc/sudoers.d/steve-timeout" ]; then
	_pass "timeout drop-in is per user and global"
else
	_fail "timeout body or path is wrong"
fi
if [ "$(aba_sudo_hours_to_minutes 5)" = 300 ] && [ "$(aba_sudo_hours_to_minutes 8)" = 480 ] \
	&& [ "$(aba_sudo_hours_to_minutes 08)" = 480 ] && [ "$(aba_sudo_hours_to_minutes 3)" = 180 ] \
	&& [ "$(aba_sudo_minutes_phrase 1)" = "1 minute" ] && [ "$(aba_sudo_minutes_phrase 300)" = "5 hours" ] \
	&& [ "$(aba_sudo_minutes_phrase 60)" = "1 hour" ] && [ "$(aba_sudo_minutes_phrase -1)" = "until reboot" ]; then
	_pass "hours convert to minutes"
else
	_fail "hours did not convert"
fi
if aba_sudo_hours_to_minutes 0 >/dev/null || aba_sudo_hours_to_minutes '' >/dev/null \
	|| aba_sudo_hours_to_minutes 9.5 >/dev/null || aba_sudo_hours_to_minutes 10000 >/dev/null; then
	_fail "bad hour values were accepted"
else
	_pass "zero, empty, fractional, and huge hour values are rejected"
fi
if aba_sudo_name_ok steve && ! aba_sudo_name_ok 'steve.admin' && ! aba_sudo_name_ok 'steve~' \
	&& ! aba_sudo_name_ok 'steve user'; then
	_pass "sudoers file name rejects '.' and '~'"
else
	_fail "account name check is wrong"
fi

printf 'ask=false\n' > "$WORK/ask.conf"
printf 'ask=0\n' > "$WORK/ask0.conf"
printf 'ask=\n' > "$WORK/askblank.conf"
printf 'ask=true\n' > "$WORK/asktrue.conf"
printf 'domain=example.com\n' > "$WORK/askmissing.conf"
if aba_sudo_ask_off "$WORK/ask.conf" && aba_sudo_ask_off "$WORK/ask0.conf" \
	&& aba_sudo_ask_off "$WORK/askblank.conf" && ! aba_sudo_ask_off "$WORK/asktrue.conf" \
	&& ! aba_sudo_ask_off "$WORK/askmissing.conf"; then
	_pass "ask=false, ask=0, and a blank ask skip the offer"
else
	_fail "ask= detection is wrong"
fi
if aba_sudo_flags_skip -y && aba_sudo_flags_skip --yes && aba_sudo_flags_skip --noask \
	&& aba_sudo_flags_skip -Y && ! aba_sudo_flags_skip save; then
	_pass "-y and --noask skip the offer"
else
	_fail "flag skip is wrong"
fi

cat > "$WORK/bin/sudo" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" >> "$WORK/sudo.log"
if [ "$1" = "-n" ]; then
	if [ -f "$WORK/sudo-list" ]; then
		cat "$WORK/sudo-list"
		exit 0
	fi
	if [ -f "$WORK/sudo-n-true" ] && printf '%s\n' "$*" | grep -q true; then
		exit 0
	fi
	if [ "${2:-}" = "cat" ]; then
		shift 2
		[ "${1:-}" = "--" ] && shift
		base=$(basename -- "$1")
		if [ -f "$WORK/etc/$base" ]; then
			cat "$WORK/etc/$base"
			exit 0
		fi
		echo "cat: $1: No such file or directory" >&2
		exit 1
	fi
	echo "sudo: a password is required" >&2
	exit 1
fi
if [ "$1" != "-S" ]; then
	echo "unexpected sudo: $*" >&2
	exit 1
fi
shift
if [ "${1:-}" = "-k" ]; then
	shift
fi
if [ "${1:-}" = "-p" ]; then
	shift 2
fi
IFS= read -r pw || true
printf '%s\n' "$pw" >> "$WORK/sudo.pw"
if [ "$pw" != "${ABA_TEST_PW:-secret}" ]; then
	echo "sudo: 1 incorrect password attempt" >&2
	exit 1
fi
if [ "${1:-}" = "-v" ]; then
	printf '%s\n' remembered >> "$WORK/ticket"
	exit 0
fi
if [ "${1:-}" = "rm" ]; then
	shift
	[ "${1:-}" = "-f" ] && shift
	[ "${1:-}" = "--" ] && shift
	base=$(basename -- "$1")
	rm -f "$WORK/etc/$base"
	exit 0
fi
if [ "${1:-}" = "cat" ]; then
	shift
	[ "${1:-}" = "--" ] && shift
	base=$(basename -- "$1")
	if [ -f "$WORK/etc/$base" ]; then
		cat "$WORK/etc/$base"
		exit 0
	fi
	echo "cat: $1: No such file or directory" >&2
	exit 1
fi
if [ "${1:-}" = "sh" ]; then
	dest="${!#}"
	tmp="${@: -2:1}"
	if [ -f "$WORK/fail-write" ]; then
		echo "install: cannot create regular file '$dest': Read-only file system" >&2
		exit 1
	fi
	visudo_bin=$(command -v visudo || true)
	[ -x /usr/sbin/visudo ] && visudo_bin=/usr/sbin/visudo
	if [ -z "$visudo_bin" ] || ! "$visudo_bin" -cf "$tmp"; then
		exit 1
	fi
	mkdir -p "$WORK/etc"
	base=$(basename -- "$dest")
	install -m 400 "$tmp" "$WORK/etc/$base"
	printf '%s\n' "$dest" > "$WORK/etc/$base.path"
	exit 0
fi
echo "unexpected sudo command: $*" >&2
exit 1
EOF
chmod +x "$WORK/bin/sudo"

mins=$(PATH="$WORK/bin:$PATH" hash -r; PATH="$WORK/bin:$PATH" aba_sudo_timestamp_minutes)
if [ "$mins" = 5 ]; then
	_pass "the timeout question uses sudo's 5 minute default"
else
	_fail "timestamp default should be 5 minutes when sudo -V does not print one"
fi

# A live timestamp can make sudo -n true succeed. That is not a NOPASSWD rule.
printf '%s\n' '(ALL) ALL' > "$WORK/sudo-list"
touch "$WORK/sudo-n-true"
(
	PATH="$WORK/bin:$PATH"
	hash -r
	aba_sudo_has_nopasswd
) && nop=0 || nop=$?
rm -f "$WORK/sudo-n-true"
if [ "$nop" -ne 0 ]; then
	_pass "a timestamp is not treated as passwordless sudo"
else
	_fail "sudo -n true was treated as a NOPASSWD rule"
fi

printf '%s\n' '(ALL) NOPASSWD: ALL' > "$WORK/sudo-list"
(
	PATH="$WORK/bin:$PATH"
	hash -r
	aba_sudo_has_nopasswd
) && nop=0 || nop=$?
if [ "$nop" -eq 0 ]; then
	_pass "NOPASSWD: ALL is the skip test"
else
	_fail "NOPASSWD: ALL was not recognized"
fi
rm -f "$WORK/sudo-list"

# A timeout already at least 3 hours skips aba and ./install. The TUI still asks.
mkdir -p "$WORK/etc"
_timeout_file() {
	printf '%s\n' 'Defaults:steve timestamp_type=global' "Defaults:steve timestamp_timeout=$1" > "$WORK/etc/steve-timeout"
}
_timeout_file 180
(
	PATH="$WORK/bin:$PATH"
	hash -r
	aba_sudo_timeout_is_long steve
) && long=0 || long=$?
_timeout_file 179
(
	PATH="$WORK/bin:$PATH"
	hash -r
	aba_sudo_timeout_is_long steve
) && short=0 || short=$?
_timeout_file -1
(
	PATH="$WORK/bin:$PATH"
	hash -r
	aba_sudo_timeout_is_long steve
) && never=0 || never=$?
_timeout_file 10
(
	PATH="$WORK/bin:$PATH"
	hash -r
	aba_sudo_timeout_is_long steve
) && ten=0 || ten=$?
if [ "$long" -eq 0 ] && [ "$short" -ne 0 ] && [ "$never" -eq 0 ] && [ "$ten" -ne 0 ]; then
	_pass "a timeout of at least 3 hours is already long"
else
	_fail "timeout length check long=$long short=$short never=$never ten=$ten"
fi

_timeout_file 300
: > "$WORK/sudo.log"
python3 - <<'PY'
import errno, os, pty, select, time, sys
root = os.environ.get("ROOT") or os.environ["ABA_ROOT"]
work = os.environ["WORK"]
os.environ["ROOT"] = root
os.environ["WORK"] = work
os.environ["PATH"] = work + "/bin:/usr/sbin:/usr/bin:/bin"
script = r'''
source "$ROOT/scripts/sudo-offer.sh"
aba_sudo_offer
echo EXIT:$?
'''
pid, fd = pty.fork()
if pid == 0:
    os.execvp("bash", ["bash", "-c", script])
buf = b""
deadline = time.time() + 5

def pull():
    global buf
    try:
        chunk = os.read(fd, 4096)
    except OSError as exc:
        if exc.errno == errno.EIO:
            return False
        raise
    if not chunk:
        return False
    buf += chunk
    return True

while time.time() < deadline:
    ready, _, _ = select.select([fd], [], [], 0.2)
    if ready and not pull():
        break
    if b"EXIT:" in buf:
        break
os.close(fd)
try:
    os.kill(pid, 15)
except OSError:
    pass
os.waitpid(pid, 0)
text = buf.decode("utf-8", "replace")
sys.stderr.write(text)
if "EXIT:0" not in text or "(y/n)" in text:
    sys.exit(1)
PY
if [ $? -eq 0 ] && ! grep -q visudo "$WORK/sudo.log"; then
	_pass "aba skips the questions when the timeout is already 5 hours"
else
	_fail "a long timeout should skip the aba questions"
fi

: > "$WORK/sudo.log"
python3 - <<'PY'
import errno, os, pty, select, time, sys
root = os.environ.get("ROOT") or os.environ["ABA_ROOT"]
work = os.environ["WORK"]
os.environ["ROOT"] = root
os.environ["WORK"] = work
os.environ["PATH"] = work + "/bin:/usr/sbin:/usr/bin:/bin"
script = r'''
source "$ROOT/scripts/sudo-offer.sh"
aba_sudo_offer --tui
echo EXIT:$?
'''
pid, fd = pty.fork()
if pid == 0:
    os.execvp("bash", ["bash", "-c", script])
buf = b""
sent = False
deadline = time.time() + 8

def pull():
    global buf
    try:
        chunk = os.read(fd, 4096)
    except OSError as exc:
        if exc.errno == errno.EIO:
            return False
        raise
    if not chunk:
        return False
    buf += chunk
    return True

while time.time() < deadline:
    ready, _, _ = select.select([fd], [], [], 0.2)
    if ready and not pull():
        break
    if (not sent) and b"(y/n) [y]:" in buf:
        os.write(fd, b"n\n")
        sent = True
        buf = buf.replace(b"(y/n) [y]:", b"", 1)
    elif sent and b"EXIT:" not in buf and b"(y/n) [y]:" in buf:
        os.write(fd, b"n\n")
        buf = buf.replace(b"(y/n) [y]:", b"", 1)
    if sent and b"EXIT:" in buf:
        break
os.close(fd)
try:
    os.kill(pid, 15)
except OSError:
    pass
os.waitpid(pid, 0)
text = buf.decode("utf-8", "replace")
sys.stderr.write(text)
if "EXIT:0" not in text or not sent or "was not changed" not in text or "to 5 hours" in text:
    sys.exit(1)
if "Continuing. The sudo timeout lasts" not in text:
    sys.exit(1)
PY
if [ $? -eq 0 ] && ! grep -q visudo "$WORK/sudo.log"; then
	_pass "the TUI asks, then continues, when the timeout is already long"
else
	_fail "a long timeout should continue after no, with a warning"
fi

# Under 30 minutes, no then no still stops the TUI.
_timeout_file 10
: > "$WORK/sudo.log"
python3 - <<'PY'
import errno, os, pty, select, time, sys
root = os.environ.get("ROOT") or os.environ["ABA_ROOT"]
work = os.environ["WORK"]
os.environ["ROOT"] = root
os.environ["WORK"] = work
os.environ["PATH"] = work + "/bin:/usr/sbin:/usr/bin:/bin"
script = r'''
source "$ROOT/scripts/sudo-offer.sh"
aba_sudo_offer --tui
echo EXIT:$?
'''
pid, fd = pty.fork()
if pid == 0:
    os.execvp("bash", ["bash", "-c", script])
buf = b""
sent = 0
deadline = time.time() + 8

def pull():
    global buf
    try:
        chunk = os.read(fd, 4096)
    except OSError as exc:
        if exc.errno == errno.EIO:
            return False
        raise
    if not chunk:
        return False
    buf += chunk
    return True

while time.time() < deadline:
    ready, _, _ = select.select([fd], [], [], 0.2)
    if ready and not pull():
        break
    if b"(y/n) [y]:" in buf and sent < 2:
        os.write(fd, b"n\n")
        sent += 1
        buf = buf.replace(b"(y/n) [y]:", b"", 1)
    if sent >= 2 and b"EXIT:" in buf:
        break
os.close(fd)
try:
    os.kill(pid, 15)
except OSError:
    pass
os.waitpid(pid, 0)
text = buf.decode("utf-8", "replace")
sys.stderr.write(text)
if "EXIT:1" not in text or sent != 2 or "under 30 minutes" not in text or "10 minutes" not in text:
    sys.exit(1)
PY
if [ $? -eq 0 ] && ! grep -q visudo "$WORK/sudo.log"; then
	_pass "the TUI stops when the timeout is under 30 minutes"
else
	_fail "a timeout under 30 minutes should stop the TUI"
fi

_timeout_file 300
touch "$WORK/sudo-n-true"
: > "$WORK/sudo.log"
python3 - <<'PY'
import errno, os, pty, select, time, sys
root = os.environ.get("ROOT") or os.environ["ABA_ROOT"]
work = os.environ["WORK"]
os.environ["ROOT"] = root
os.environ["WORK"] = work
os.environ["PATH"] = work + "/bin:/usr/sbin:/usr/bin:/bin"
script = r'''
source "$ROOT/scripts/sudo-offer.sh"
aba_sudo_offer --tui
echo EXIT:$?
'''
pid, fd = pty.fork()
if pid == 0:
    os.execvp("bash", ["bash", "-c", script])
buf = b""
deadline = time.time() + 5

def pull():
    global buf
    try:
        chunk = os.read(fd, 4096)
    except OSError as exc:
        if exc.errno == errno.EIO:
            return False
        raise
    if not chunk:
        return False
    buf += chunk
    return True

while time.time() < deadline:
    ready, _, _ = select.select([fd], [], [], 0.2)
    if ready and not pull():
        break
    if b"EXIT:" in buf:
        break
os.close(fd)
try:
    os.kill(pid, 15)
except OSError:
    pass
os.waitpid(pid, 0)
text = buf.decode("utf-8", "replace")
sys.stderr.write(text)
if "EXIT:0" not in text or "(y/n)" in text or "Password-protected sudo is configured." not in text:
    sys.exit(1)
if "Please note that Passwordless sudo is recommended!" not in text:
    sys.exit(1)
if "not asking for your password" in text or "cannot show a password prompt." in text:
    sys.exit(1)
PY
_py=$?
rm -f "$WORK/sudo-n-true"
if [ "$_py" -eq 0 ] && ! grep -q visudo "$WORK/sudo.log"; then
	_pass "the TUI skips and warns when the timeout is long and sudo works"
else
	_fail "the TUI should warn and skip when sudo already works"
fi
rm -f "$WORK/etc/steve-timeout"

# No terminal: do not ask and do not write.
: > "$WORK/sudo.log"
(
	PATH="$WORK/bin:$PATH"
	hash -r
	aba_sudo_offer
) </dev/null
if [ $? -eq 0 ] && ! grep -q visudo "$WORK/sudo.log"; then
	_pass "no terminal skips the offer"
else
	_fail "no terminal should skip without writing"
fi

# Root skips before sudo.
cat > "$WORK/rootbin/id" <<'EOF'
#!/bin/bash
case "${1:-}" in
-u) printf '%s\n' 0 ;;
-un) printf '%s\n' root ;;
*) exec /usr/bin/id "$@" ;;
esac
EOF
chmod +x "$WORK/rootbin/id"
: > "$WORK/sudo.log"
if grep -q 'rc:0' <<< "$(
	PATH="$WORK/rootbin:$WORK/bin:$PATH"
	hash -r
	aba_sudo_offer >/dev/null
	printf '%s\n' "rc:$?"
)" && ! grep -q . "$WORK/sudo.log"; then
	_pass "root skips the offer"
else
	_fail "root should skip without calling sudo"
fi

# Unsafe account name.
cat > "$WORK/bin/id" <<'EOF'
#!/bin/bash
case "${1:-}" in
-u) printf '%s\n' 1000 ;;
-un) printf '%s\n' 'steve.admin' ;;
*) exec /usr/bin/id "$@" ;;
esac
EOF
chmod +x "$WORK/bin/id"
: > "$WORK/sudo.log"
out=$(
	PATH="$WORK/bin:$PATH"
	hash -r
	aba_sudo_offer 2>&1
	printf '\nrc:%s\n' "$?"
)
if printf '%s\n' "$out" | grep -q 'rc:2' && printf '%s\n' "$out" | grep -q "cannot be used as a" \
	&& ! grep -q visudo "$WORK/sudo.log"; then
	_pass "a name containing '.' is refused and nothing is written"
else
	_fail "unsafe account name was not refused: $out"
fi
rm -f "$WORK/bin/id"

# Direct write: good password, bad password, read-only, bad syntax.
mkdir -p "$WORK/etc"
: > "$WORK/sudo.log"
: > "$WORK/sudo.pw"
(
	PATH="$WORK/bin:/usr/sbin:/usr/bin:/bin"
	hash -r
	export ABA_TEST_PW=secret
	aba_sudo_install_dropin /etc/sudoers.d/steve "$(aba_sudo_passwordless_text steve)" secret
)
if [ $? -eq 0 ] && [ "$(cat "$WORK/etc/steve")" = "steve ALL=(ALL) NOPASSWD:ALL" ] \
	&& [ "$(stat -c %a "$WORK/etc/steve")" = 400 ] \
	&& grep -q 'visudo -cf' "$WORK/sudo.log" && grep -q -- '-S -k -p' "$WORK/sudo.log" \
	&& ! grep -q secret "$WORK/sudo.log" && grep -qx secret "$WORK/sudo.pw"; then
	_pass "passwordless file is checked, installed mode 400, and the password stays off the command line"
else
	_fail "passwordless install failed: $(ls -l "$WORK/etc" 2>/dev/null) log=$(tr '\n' ' ' < "$WORK/sudo.log")"
fi

: > "$WORK/sudo.log"
out=$(
	PATH="$WORK/bin:/usr/sbin:/usr/bin:/bin"
	hash -r
	export ABA_TEST_PW=secret
	aba_sudo_install_dropin /etc/sudoers.d/steve "$(aba_sudo_passwordless_text steve)" nope
	printf '\nrc:%s\n' "$?"
)
if printf '%s\n' "$out" | grep -q 'rc:4' && ! printf '%s\n' "$out" | grep -q 'Could not write'; then
	_pass "a wrong password can be typed again"
else
	_fail "wrong password should return 4 without the write-failure message: $out"
fi

: > "$WORK/sudo.log"
touch "$WORK/fail-write"
out=$(
	PATH="$WORK/bin:/usr/sbin:/usr/bin:/bin"
	hash -r
	export ABA_TEST_PW=secret
	aba_sudo_install_dropin /etc/sudoers.d/steve "$(aba_sudo_passwordless_text steve)" secret 2>&1
	printf '\nrc:%s\n' "$?"
)
rm -f "$WORK/fail-write"
if printf '%s\n' "$out" | grep -q 'rc:2' && printf '%s\n' "$out" | grep -q 'Could not write /etc/sudoers.d/steve' \
	&& printf '%s\n' "$out" | grep -q 'Read-only file system'; then
	_pass "a rejected write names the file and the reason"
else
	_fail "rejected write should name the file and the reason: $out"
fi

: > "$WORK/sudo.log"
rm -f "$WORK/etc/bad"
out=$(
	PATH="$WORK/bin:/usr/sbin:/usr/bin:/bin"
	hash -r
	export ABA_TEST_PW=secret
	aba_sudo_install_dropin /etc/sudoers.d/bad 'this is not sudoers' secret
	printf '\nrc:%s\n' "$?"
)
if printf '%s\n' "$out" | grep -q 'rc:2' && [ ! -f "$WORK/etc/bad" ]; then
	_pass "visudo rejects a bad file before it is installed"
else
	_fail "bad sudoers syntax should not be installed: $out"
fi

# No to passwordless, yes to 5 hours. An existing NOPASSWD file stays and wins.
rm -f "$WORK/etc/steve" "$WORK/etc/steve-timeout"
printf '%s\n' 'steve ALL=(ALL) NOPASSWD:ALL' 'steve ALL=(ALL) /bin/extra' > "$WORK/etc/steve"
printf '%s\n' 'Defaults:steve timestamp_type=global' 'Defaults:steve timestamp_timeout=1' > "$WORK/etc/steve-timeout"
cp "$WORK/etc/steve" "$WORK/steve.before"
: > "$WORK/sudo.log"
: > "$WORK/sudo.pw"
rm -f "$WORK/ticket"
python3 - <<'PY'
import errno, os, pty, select, time, sys
root = os.environ.get("ROOT") or os.environ["ABA_ROOT"]
work = os.environ["WORK"]
os.environ["ROOT"] = root
os.environ["WORK"] = work
os.environ["PATH"] = work + "/bin:/usr/sbin:/usr/bin:/bin"
os.environ["ABA_TEST_PW"] = "secret"
script = r'''
source "$ROOT/scripts/sudo-offer.sh"
aba_sudo_offer
echo EXIT:$?
'''
steps = [(b"(y/n) [y]:", b"n\n"), (b"(y/n) [y]:", b"y\n"), (b"Your password:", b"secret\n")]
pid, fd = pty.fork()
if pid == 0:
    os.execvp("bash", ["bash", "-c", script])
buf = b""
deadline = time.time() + 8

def pull():
    global buf
    try:
        chunk = os.read(fd, 4096)
    except OSError as exc:
        if exc.errno == errno.EIO:
            return False
        raise
    if not chunk:
        return False
    buf += chunk
    return True

while time.time() < deadline and steps:
    ready, _, _ = select.select([fd], [], [], 0.2)
    if ready and not pull():
        break
    if steps and steps[0][0] in buf:
        os.write(fd, steps[0][1])
        buf = buf.replace(steps[0][0], b"", 1)
        steps.pop(0)
while time.time() < deadline:
    ready, _, _ = select.select([fd], [], [], 0.2)
    if not ready:
        if b"EXIT:" in buf or not steps:
            if b"EXIT:" in buf:
                break
        continue
    if not pull():
        break
os.close(fd)
try:
    os.kill(pid, 15)
except OSError:
    pass
os.waitpid(pid, 0)
text = buf.decode("utf-8", "replace")
sys.stderr.write(text)
if steps or "EXIT:0" not in text or "rule wins" not in text or "1 minute" not in text or "5 hours" not in text:
    sys.exit(1)
PY
if [ $? -eq 0 ] \
	&& grep -q 'timestamp_timeout=300' "$WORK/etc/steve-timeout" \
	&& cmp -s "$WORK/etc/steve" "$WORK/steve.before" \
	&& [ "$(cat "$WORK/ticket")" = remembered ]; then
	_pass "answering no then yes writes a 5 hour timeout and leaves the passwordless file"
else
	_fail "timeout answer failed: timeout=$(cat "$WORK/etc/steve-timeout" 2>/dev/null) ticket=$(cat "$WORK/ticket" 2>/dev/null)"
fi

# Wrong password, then the right one, on the text menu (install and aba).
cat > "$WORK/bin/dialog" <<'EOF'
#!/bin/bash
exit 255
EOF
chmod +x "$WORK/bin/dialog"
rm -rf "$WORK/etc"
mkdir -p "$WORK/etc"
: > "$WORK/sudo.log"
: > "$WORK/sudo.pw"
# pty.fork makes the slave the controlling terminal, so /dev/tty is that menu.
python3 - <<'PY'
import errno, os, pty, select, time, sys
root = os.environ.get("ROOT") or os.environ["ABA_ROOT"]
work = os.environ["WORK"]
os.environ["ROOT"] = root
os.environ["WORK"] = work
os.environ["PATH"] = work + "/bin:/usr/sbin:/usr/bin:/bin"
os.environ["ABA_TEST_PW"] = "secret"
script = r'''
source "$ROOT/scripts/sudo-offer.sh"
aba_sudo_offer
echo EXIT:$?
'''
steps = [(b"(y/n) [y]:", b"\n"), (b"Your password:", b"nope\n"), (b"Quit:", b"1\n"), (b"Your password:", b"secret\n")]
pid, fd = pty.fork()
if pid == 0:
    os.execvp("bash", ["bash", "-c", script])
buf = b""
deadline = time.time() + 8

def pull():
    global buf
    try:
        chunk = os.read(fd, 4096)
    except OSError as exc:
        if exc.errno == errno.EIO:
            return False
        raise
    if not chunk:
        return False
    buf += chunk
    return True

while time.time() < deadline and steps:
    ready, _, _ = select.select([fd], [], [], 0.2)
    if ready and not pull():
        break
    if steps and steps[0][0] in buf:
        os.write(fd, steps[0][1])
        buf = buf.replace(steps[0][0], b"", 1)
        steps.pop(0)
while time.time() < deadline:
    ready, _, _ = select.select([fd], [], [], 0.2)
    if not ready:
        if b"EXIT:" in buf or not steps:
            if b"EXIT:" in buf:
                break
        continue
    if not pull():
        break
os.close(fd)
try:
    os.kill(pid, 15)
except OSError:
    pass
os.waitpid(pid, 0)
text = buf.decode("utf-8", "replace")
sys.stderr.write(text)
if steps or "EXIT:0" not in text:
    sys.exit(1)
PY
if [ $? -eq 0 ] && [ -f "$WORK/etc/steve" ] && [ "$(cat "$WORK/etc/steve")" = "steve ALL=(ALL) NOPASSWD:ALL" ] \
	&& grep -qx nope "$WORK/sudo.pw" && grep -qx secret "$WORK/sudo.pw"; then
	_pass "text menu accepts a second password after a wrong one"
else
	_fail "text menu retry failed file=$(cat "$WORK/etc/steve" 2>/dev/null)"
fi

# The TUI startup list would hide the write result. Wait for Enter. aba does not.
rm -rf "$WORK/etc"
mkdir -p "$WORK/etc"
printf '%s\n' 'Defaults:steve timestamp_timeout=300' > "$WORK/etc/steve-timeout"
rm -f "$WORK/sudo-n-true"
: > "$WORK/sudo.log"
: > "$WORK/sudo.pw"
python3 - <<'PY'
import errno, os, pty, select, time, sys
root = os.environ.get("ROOT") or os.environ["ABA_ROOT"]
work = os.environ["WORK"]
os.environ["ROOT"] = root
os.environ["WORK"] = work
os.environ["PATH"] = work + "/bin:/usr/sbin:/usr/bin:/bin"
os.environ["ABA_TEST_PW"] = "secret"
script = r'''
source "$ROOT/scripts/sudo-offer.sh"
aba_sudo_offer --tui
echo EXIT:$?
'''
steps = [(b"(y/n) [y]:", b"y\n"), (b"Your password:", b"secret\n"), (b"Hit ENTER to continue:", b"\n")]
pid, fd = pty.fork()
if pid == 0:
    os.execvp("bash", ["bash", "-c", script])
buf = b""
deadline = time.time() + 8

def pull():
    global buf
    try:
        chunk = os.read(fd, 4096)
    except OSError as exc:
        if exc.errno == errno.EIO:
            return False
        raise
    if not chunk:
        return False
    buf += chunk
    return True

while time.time() < deadline and steps:
    ready, _, _ = select.select([fd], [], [], 0.2)
    if ready and not pull():
        break
    if steps and steps[0][0] in buf:
        os.write(fd, steps[0][1])
        buf = buf.replace(steps[0][0], b"", 1)
        steps.pop(0)
while time.time() < deadline:
    ready, _, _ = select.select([fd], [], [], 0.2)
    if not ready:
        if b"EXIT:" in buf or not steps:
            if b"EXIT:" in buf:
                break
        continue
    if not pull():
        break
os.close(fd)
try:
    os.kill(pid, 15)
except OSError:
    pass
os.waitpid(pid, 0)
text = buf.decode("utf-8", "replace")
sys.stderr.write(text)
if steps or "EXIT:0" not in text or "Wrote" not in text or "does not use that timeout" not in text:
    sys.exit(1)
PY
if [ $? -eq 0 ] && [ -f "$WORK/etc/steve" ] && [ ! -f "$WORK/etc/steve-timeout" ]; then
	_pass "the TUI waits for Enter after it writes a sudoers file"
else
	_fail "the TUI should wait for Enter after writing and remove the timeout file"
fi

# No, then no, on aba continues and writes nothing. The TUI test above stops.
rm -f "$WORK/etc/steve"
: > "$WORK/sudo.log"
python3 - <<'PY'
import errno, os, pty, select, time, sys
root = os.environ.get("ROOT") or os.environ["ABA_ROOT"]
work = os.environ["WORK"]
os.environ["ROOT"] = root
os.environ["WORK"] = work
os.environ["PATH"] = work + "/bin:/usr/sbin:/usr/bin:/bin"
script = r'''
source "$ROOT/scripts/sudo-offer.sh"
aba_sudo_offer
echo EXIT:$?
'''
pid, fd = pty.fork()
if pid == 0:
    os.execvp("bash", ["bash", "-c", script])
buf = b""
sent = False
deadline = time.time() + 8

def pull():
    global buf
    try:
        chunk = os.read(fd, 4096)
    except OSError as exc:
        if exc.errno == errno.EIO:
            return False
        raise
    if not chunk:
        return False
    buf += chunk
    return True

while time.time() < deadline:
    ready, _, _ = select.select([fd], [], [], 0.2)
    if ready and not pull():
        break
    if (not sent) and b"(y/n) [y]:" in buf:
        os.write(fd, b"n\n")
        sent = True
        buf = buf.replace(b"(y/n) [y]:", b"", 1)
    elif sent and b"EXIT:" not in buf and b"(y/n) [y]:" in buf:
        os.write(fd, b"n\n")
        buf = buf.replace(b"(y/n) [y]:", b"", 1)
    if sent and b"EXIT:" in buf:
        break
os.close(fd)
try:
    os.kill(pid, 15)
except OSError:
    pass
os.waitpid(pid, 0)
text = buf.decode("utf-8", "replace")
sys.stderr.write(text)
if "EXIT:0" not in text or "Continuing without passwordless sudo" not in text:
    sys.exit(1)
PY
if [ $? -eq 0 ] && [ ! -f "$WORK/etc/steve" ] && ! grep -q visudo "$WORK/sudo.log"; then
	_pass "no then no continues on aba and writes nothing"
else
	_fail "no then no should continue on aba without writing"
fi

if ! grep -q 'aba_sudo_offer' "$ROOT/tui/v2/tui-progress.sh" \
	&& grep -q 'aba_sudo_offer_or_warn' "$ROOT/scripts/aba.sh" \
	&& grep -q 'aba_sudo_offer --tui' "$ROOT/tui/v2/abatui2.sh" \
	&& ! grep -q -- '--dialog' "$ROOT/tui/v2/abatui2.sh" \
	&& grep -q 'aba_sudo_offer' "$ROOT/install" \
	&& ! grep -q 'aba_sudo_offer' "$ROOT/scripts/include_all.sh"; then
	_offer_line=$(grep -n 'aba_sudo_offer --tui' "$ROOT/tui/v2/abatui2.sh" | head -1 | cut -d: -f1)
	_init_line=$(grep -n 'Initializing ABA TUI v2' "$ROOT/tui/v2/abatui2.sh" | head -1 | cut -d: -f1)
	# The call, not the function definition. Curl has no scripts/ until this returns.
	_clone_line=$(grep -n '^[[:space:]]*download_repo$' "$ROOT/install" | head -1 | cut -d: -f1)
	_install_offer=$(grep -n 'aba_sudo_offer ||' "$ROOT/install" | head -1 | cut -d: -f1)
	if [ -n "$_offer_line" ] && [ -n "$_init_line" ] && [ "$_offer_line" -lt "$_init_line" ] \
		&& [ -n "$_clone_line" ] && [ -n "$_install_offer" ] && [ "$_install_offer" -gt "$_clone_line" ] \
		&& grep -q 'source scripts/sudo-offer.sh' "$ROOT/install"; then
		_pass "install and aba offer on a terminal, and abatui asks before the startup list"
	else
		_fail "abatui asks after the startup list, or install asks before the clone"
	fi
else
	_fail "a call site is missing, or the TUI still asks inside a dialog"
fi
if grep -q 'aba_sudo_offer' "$ROOT/scripts/include_all.sh"; then
	_fail "include_all should only load the offer, not call it"
fi
# The source line contains the filename, not a call. Guard the mid-run path.
if grep -n 'aba_sudo_offer' "$ROOT/scripts/include_all.sh" | grep -v 'sudo-offer.sh' | grep -q .; then
	_fail "a progress command must not offer to rewrite sudoers"
else
	_pass "a progress command does not offer again"
fi

echo ""
echo "Results: $pass passed, $fail failed"
exit "$fail"
