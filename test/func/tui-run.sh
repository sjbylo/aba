#!/bin/bash
# Run a command from a tmux session on the TUI test host.
#
# The process lives in tmux on the host. This script starts that session
# and reconnects to read the log. A dropped SSH does not stop the process.
# The session name is tui, not tui-test, so a live suite in tui-test
# is left alone.
#
# Usage:
#   test/func/tui-run.sh [--host HOST] [--session NAME] [--detach] -- COMMAND...
#
# COMMAND runs in ~/aba on the host. The TUI pane stays tui-test.
# This script refuses to start a test-tui-* command while that suite is
# already running on this machine. --detach returns once the session is up.

set -u

HOST="${TUI_TEST_HOST:-conno.example.com}"
SESSION="tui"
LOG="/tmp/tui.log"
RCFILE="/tmp/tui.rc"
SSH_CFG="${HOME}/.aba/ssh.conf"
MAX_SSH=6
DETACH=0

while [ $# -gt 0 ]; do
	case "$1" in
		--host) HOST="$2"; shift 2 ;;
		--session) SESSION="$2"; shift 2 ;;
		--detach) DETACH=1; shift ;;
		--) shift; break ;;
		*) break ;;
	esac
done

if [ $# -eq 0 ]; then
	echo "Usage: $0 [--host HOST] [--session NAME] -- COMMAND..." >&2
	exit 2
fi
if [ "$SESSION" = "tui-test" ]; then
	echo "Refusing session tui-test. That pane belongs to the live suite." >&2
	exit 2
fi

case "$*" in
	*test-tui-*)
		# Match the suite process, not this launcher's own command line.
		if pgrep -f '/bin/bash test/func/test-tui-all.sh' >/dev/null 2>&1; then
			echo "A TUI suite is already running here. Not starting another." >&2
			exit 1
		fi
		;;
esac

# Dropped SSH is exit 255. A command that ran and failed is not retried.
ssh_try() {
	local _out _rc=0 _try=1
	while [ "$_try" -le "$MAX_SSH" ]; do
		_rc=0
		_out=$(ssh -n -F "$SSH_CFG" -o BatchMode=yes -o ConnectTimeout=30 \
			-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
			-o LogLevel=ERROR "$HOST" "$@" 2>&1) || _rc=$?
		if [ "$_rc" -ne 255 ]; then
			printf '%s\n' "$_out"
			return "$_rc"
		fi
		echo "  (SSH attempt $_try/$MAX_SSH to $HOST failed, retrying)" >&2
		_try=$(( _try + 1 ))
		[ "$_try" -le "$MAX_SSH" ] && sleep 15
	done
	printf '%s\n' "$_out"
	return "$_rc"
}

_cmd=$(mktemp)
cat > "$_cmd" <<EOF
#!/bin/bash
cd "\$HOME/aba" || exit 1
$*
echo \$? > $RCFILE
EOF

_try=1
_copied=0
while [ "$_try" -le "$MAX_SSH" ]; do
	if ssh -F "$SSH_CFG" -o BatchMode=yes -o ConnectTimeout=30 \
		-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
		-o LogLevel=ERROR "$HOST" "cat > /tmp/tui-cmd.sh && chmod +x /tmp/tui-cmd.sh" < "$_cmd"; then
		_copied=1
		break
	fi
	echo "  (SSH attempt $_try/$MAX_SSH to $HOST failed, retrying)" >&2
	_try=$(( _try + 1 ))
	[ "$_try" -le "$MAX_SSH" ] && sleep 15
done
rm -f "$_cmd"
if [ "$_copied" -ne 1 ]; then
	echo "Could not copy the command to $HOST" >&2
	exit 1
fi

# '=' is an exact session name. A bare "tui" also matches "tui-test".
ssh_try "tmux kill-session -t '=$SESSION' 2>/dev/null; rm -f '$LOG' '$RCFILE'; true" >/dev/null || true
if ! ssh_try "tmux new-session -d -s '$SESSION' 'bash /tmp/tui-cmd.sh > $LOG 2>&1'"; then
	echo "Could not start tmux session $SESSION on $HOST" >&2
	exit 1
fi

if [ "$DETACH" -eq 1 ]; then
	echo "Started $SESSION on $HOST. Log: $LOG  rc: $RCFILE"
	exit 0
fi

# Session gone (tmux exit 1) means the command finished. Exit 255 means
# SSH is still down; keep waiting so a blip is not treated as the end.
while true; do
	_rc=0
	ssh_try "tmux has-session -t '=$SESSION'" >/dev/null || _rc=$?
	if [ "$_rc" -eq 0 ]; then
		sleep 2
		continue
	fi
	if [ "$_rc" -eq 255 ]; then
		sleep 15
		continue
	fi
	break
done

echo "=== $HOST tmux $SESSION ==="
ssh_try "cat '$LOG'"
_rc=$(ssh_try "cat '$RCFILE'" 2>/dev/null | tail -n 1)
case "$_rc" in
	''|*[!0-9]*) exit 1 ;;
	*) exit "$_rc" ;;
esac
