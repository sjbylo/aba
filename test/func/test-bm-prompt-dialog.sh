#!/bin/bash
# The progress yes/no must keep the ask's line breaks.
# dialog collapses real newlines into one paragraph unless --cr-wrap.

cd "$(dirname "$0")/../.." || exit 1

pass=0
fail=0
_pass() { pass=$(( pass + 1 )); printf "  \033[32mPASS\033[0m  %s\n" "$*"; }
_fail() { fail=$(( fail + 1 )); printf "  \033[31mFAIL\033[0m  %s\n" "$*"; }

echo "=== BM prompt dialog keeps line breaks ==="

if awk '/^_tp_handle_prompt\(\)/{p=1} p&&/--cr-wrap/&&/--no-collapse/{found=1} p&&/^_tp_[a-z]/&&!/^_tp_handle_prompt/{exit} END{exit !found}' tui/v2/tui-progress.sh; then
	_pass "prompt dialog uses --cr-wrap and --no-collapse"
else
	_fail "prompt dialog must pass --cr-wrap and --no-collapse"
fi

if ! command -v dialog >/dev/null || ! command -v tmux >/dev/null; then
	_fail "dialog and tmux are required to check the prompt layout"
	echo ""
	echo "Results: $pass passed, $fail failed"
	exit "$fail"
fi

_sock="aba-dlg-$$"
_text=$'Boot servers from the agent ISO, then continue.\n\nISO file:\n  /tmp/agent.x86_64.iso\n\n  - USB:  sudo dd if=/tmp/agent.x86_64.iso\n          of=/dev/sdX bs=4M conv=fsync status=progress\n'
# shellcheck disable=SC1091
source tui/v2/tui-progress.sh
_colored=$(_tp_color_alerts "$_text")
if printf '%s' "$_colored" | grep -qF '\Zb/tmp/agent.x86_64.iso\Zn' \
	&& ! printf '%s' "$_colored" | grep -qF 'dd if=\Zb'; then
	_pass "ISO path line is bold; the dd command stays plain"
else
	_fail "ISO path line was not wrapped in dialog bold"
	printf '%s\n' "$_colored"
fi

_mac=$'MAC addresses (macs.conf): present, READY\n  WARN: too few: have 2, need 6\n  ERROR: duplicate MAC(s)\nmacs.conf: missing/empty — NOT READY\nmacs.conf: present, PARTIAL (1/2)'
_mac_c=$(_tp_color_alerts "$_mac")
if printf '%s\n' "$_mac_c" | grep -qF 'present, \Z2\ZbREADY\Zn'; then
	_pass "READY is green"
else
	_fail "READY was not painted green"
	printf '%s\n' "$_mac_c"
fi
if printf '%s\n' "$_mac_c" | grep -qF $'\\Z3  WARN: too few'; then
	_pass "WARN line is amber"
else
	_fail "WARN line was not painted amber"
	printf '%s\n' "$_mac_c"
fi
if printf '%s\n' "$_mac_c" | grep -qF $'\\Z1  ERROR: duplicate'; then
	_pass "ERROR line stays red"
else
	_fail "ERROR line was not painted red"
	printf '%s\n' "$_mac_c"
fi
# The READY inside NOT READY must stay part of the red phrase.
if printf '%s\n' "$_mac_c" | grep -qF '\Z1NOT READY\Zn' \
	&& ! printf '%s\n' "$_mac_c" | grep -qF '\Z2\ZbREADY\Zn (need'; then
	_pass "NOT READY stays red, not green"
else
	_fail "NOT READY was split or painted green"
	printf '%s\n' "$_mac_c"
fi
if printf '%s\n' "$_mac_c" | grep -qF 'present, \Z3PARTIAL\Zn'; then
	_pass "PARTIAL is amber"
else
	_fail "PARTIAL was not painted amber"
	printf '%s\n' "$_mac_c"
fi
_yn=$'Yes: the servers are on.\nNo: stop this run.'
_yn_c=$(_tp_color_alerts "$_yn")
if printf '%s\n' "$_yn_c" | grep -qF '\ZbYes:\Zn' \
	&& printf '%s\n' "$_yn_c" | grep -qF '\ZbNo:\Zn'; then
	_pass "Yes: and No: labels are bold"
else
	_fail "Yes: and No: labels were not bold"
	printf '%s\n' "$_yn_c"
fi
tmux -L "$_sock" kill-session -t dlg 2>/dev/null || true
tmux -L "$_sock" new-session -d -x 100 -y 36 -s dlg "dialog --colors --cr-wrap --no-collapse --yesno $(printf '%q' "$_colored") 0 0"
sleep 0.6
_scr=$(tmux -L "$_sock" capture-pane -t dlg -p)
_esc=$(tmux -L "$_sock" capture-pane -t dlg -e -p)
tmux -L "$_sock" kill-session -t dlg 2>/dev/null || true

if echo "$_scr" | grep -q 'ISO file:' && ! echo "$_scr" | grep -q 'continue.*ISO file:'; then
	_pass "ISO file label is on its own line"
else
	_fail "ISO file label was folded into the paragraph"
	echo "$_scr"
fi
if echo "$_scr" | grep -q 'of=/dev/sdX'; then
	_pass "dd target stays whole"
else
	_fail "of=/dev/sdX was split or missing"
	echo "$_scr"
fi
# dialog --colors \Zb is ncurses bold (SGR 1) on that path.
if printf '%s' "$_esc" | grep -q $'\033\[1m/tmp/agent.x86_64.iso'; then
	_pass "rendered ISO path is bold"
else
	_fail "rendered ISO path is not bold"
	printf '%s\n' "$_esc"
fi

# View is only the bare-metal MAC ask, and only when that path is a directory.
_pdir=$(mktemp -d)
touch "$_pdir/agent-config.yaml"
_ptext=$'======== Bare-metal MAC check ========\n\nstandard | 3 masters\n\nagent-config.yaml: '"$_pdir"$'/agent-config.yaml\n'
_got=$(_tp_bm_config_dir "$_ptext" || true)
if [ "$_got" = "$_pdir" ]; then
	_pass "MAC ask resolves the config directory"
else
	_fail "MAC ask did not resolve the config directory (got: $_got)"
fi
if _tp_bm_config_dir $'agent-config.yaml: '"$_pdir"'/agent-config.yaml' >/dev/null; then
	_fail "a path without the MAC heading must not offer View"
else
	_pass "a path without the MAC heading has no View"
fi
if _tp_bm_config_dir $'======== Bare-metal MAC check ========\nagent-config.yaml: agent-config.yaml\n' >/dev/null; then
	_fail "a relative agent-config path must not be opened"
else
	_pass "a relative agent-config path is rejected"
fi
if _tp_bm_config_dir $'======== Bare-metal MAC check ========\nagent-config.yaml: /no/such/bm-view-dir/agent-config.yaml\n' >/dev/null; then
	_fail "a missing directory must not offer View"
else
	_pass "a missing directory is rejected"
fi
rm -rf "$_pdir"

# Drive the real dlg() path, including the TUI stderr redirect, and open both files.
_viewdir=$(mktemp -d)
printf 'AGENT-MARKER-bm-view\n' > "$_viewdir/agent-config.yaml"
printf 'INSTALL-MARKER-bm-view\n' > "$_viewdir/install-config.yaml"
_fifo="$_viewdir/in"
_answer="$_viewdir/answer"
_done="$_viewdir/done"
mkfifo "$_fifo"
cat > "$_viewdir/prompt" <<EOF
======== Bare-metal MAC check ========

MAC addresses (macs.conf): present, READY
standard | 3 masters

agent-config.yaml: $_viewdir/agent-config.yaml

Are the MAC addresses correct?
EOF
cat > "$_viewdir/drive.sh" <<'EOF'
#!/bin/bash
cd "$ABA_ROOT" || exit 1
exec 99>/dev/null
export ABA_TUI_FLOCK_FD=99
# shellcheck disable=SC1091
source scripts/include_all.sh
# shellcheck disable=SC1091
source tui/v2/tui-lib.sh
# shellcheck disable=SC1091
source tui/v2/tui-progress.sh
_tui_redirect_init
exec 8<>"$BM_FIFO"
_tp_input_fifo="$BM_FIFO"
_tp_handle_prompt "$(cat "$BM_PROMPT")|y"
_rc=$?
_ans=""
IFS= read -r -n 2 -u 8 _ans || true
printf '%s' "$_ans" > "$BM_ANSWER"
printf '%s\n' "$_rc" > "$BM_DONE"
EOF
chmod +x "$_viewdir/drive.sh"
tmux -L "$_sock" kill-session -t dlg 2>/dev/null || true
tmux -L "$_sock" new-session -d -x 100 -y 36 -s dlg \
	"ABA_ROOT='$PWD' BM_FIFO='$_fifo' BM_PROMPT='$_viewdir/prompt' BM_ANSWER='$_answer' BM_DONE='$_done' bash '$_viewdir/drive.sh'"

_wait_pane() {
	local _pat=$1 _i _scr
	for _i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30; do
		_scr=$(tmux -L "$_sock" capture-pane -t dlg -p 2>/dev/null || true)
		if printf '%s\n' "$_scr" | grep -q "$_pat"; then
			printf '%s\n' "$_scr"
			return 0
		fi
		sleep 0.25
	done
	tmux -L "$_sock" capture-pane -t dlg -p 2>/dev/null || true
	return 1
}
_keys() { tmux -L "$_sock" send-keys -t dlg "$@"; }

_scr=""
if _scr=$(_wait_pane 'Are the MAC addresses correct?'); then
	if printf '%s\n' "$_scr" | grep -q 'View'; then
		_pass "MAC ask shows a View button"
	else
		_fail "MAC ask has no View button"
		printf '%s\n' "$_scr"
	fi
else
	_fail "MAC ask dialog did not appear"
	printf '%s\n' "$_scr"
fi

# Yes, No, then View. Enter on Yes would answer the question.
_keys Right Right Enter
if _scr=$(_wait_pane 'install-config.yaml'); then
	_pass "View opens the file menu"
else
	_fail "View did not open the file menu"
	printf '%s\n' "$_scr"
fi
if [ -f "$_answer" ]; then
	_fail "View wrote an answer before a file was opened"
else
	_pass "View has not answered Yes or No"
fi

_keys Enter
if _scr=$(_wait_pane 'AGENT-MARKER-bm-view'); then
	_pass "agent-config.yaml is shown"
else
	_fail "agent-config.yaml was not shown"
	printf '%s\n' "$_scr"
fi
_keys Tab Enter
if _scr=$(_wait_pane 'Open a file'); then
	_pass "OK returns to the file menu"
else
	_fail "OK did not return to the file menu"
	printf '%s\n' "$_scr"
fi
_keys Down Enter
if _scr=$(_wait_pane 'INSTALL-MARKER-bm-view'); then
	_pass "install-config.yaml is shown"
else
	_fail "install-config.yaml was not shown"
	printf '%s\n' "$_scr"
fi
_keys Tab Enter
if _scr=$(_wait_pane 'Open a file'); then
	_pass "OK returns to the file menu after install-config"
else
	_fail "OK did not return to the file menu after install-config"
	printf '%s\n' "$_scr"
fi
_keys Escape
if _scr=$(_wait_pane 'Are the MAC addresses correct?'); then
	_pass "Back returns to the MAC question"
else
	_fail "Back did not return to the MAC question"
	printf '%s\n' "$_scr"
fi
if [ -f "$_answer" ]; then
	_fail "browsing the files answered the question"
else
	_pass "browsing the files left the question unanswered"
fi

_keys Enter
_i=0
while [ ! -f "$_answer" ] && [ "$_i" -lt 20 ]; do
	sleep 0.25
	_i=$((_i + 1))
done
if [ -f "$_answer" ] && [ "$(cat "$_answer")" = $'y\r' ] && [ "$(cat "$_done" 2>/dev/null)" = "0" ]; then
	_pass "Yes after View still answers y"
else
	_fail "Yes after View did not answer y (answer=$(cat "$_answer" 2>/dev/null) rc=$(cat "$_done" 2>/dev/null))"
	tmux -L "$_sock" capture-pane -t dlg -p 2>/dev/null || true
fi

# A different ask must stay Yes/No. View is not added to every prompt.
tmux -L "$_sock" kill-session -t dlg 2>/dev/null || true
_bootfifo="$_viewdir/boot-in"
_bootanswer="$_viewdir/boot-answer"
_bootdone="$_viewdir/boot-done"
mkfifo "$_bootfifo"
printf '%s\n' 'Boot servers from the agent ISO, then continue.' > "$_viewdir/boot-prompt"
tmux -L "$_sock" new-session -d -x 100 -y 36 -s dlg \
	"ABA_ROOT='$PWD' BM_FIFO='$_bootfifo' BM_PROMPT='$_viewdir/boot-prompt' BM_ANSWER='$_bootanswer' BM_DONE='$_bootdone' bash '$_viewdir/drive.sh'"
if _scr=$(_wait_pane 'Boot servers from the agent ISO'); then
	if printf '%s\n' "$_scr" | grep -q 'View'; then
		_fail "a non-MAC ask must not show View"
		printf '%s\n' "$_scr"
	else
		_pass "a non-MAC ask has no View button"
	fi
else
	_fail "non-MAC ask dialog did not appear"
	printf '%s\n' "$_scr"
fi
_keys Enter
_i=0
while [ ! -f "$_bootanswer" ] && [ "$_i" -lt 20 ]; do
	sleep 0.25
	_i=$((_i + 1))
done
if [ -f "$_bootanswer" ] && [ "$(cat "$_bootanswer")" = $'y\r' ]; then
	_pass "Yes on a non-MAC ask still answers y"
else
	_fail "Yes on a non-MAC ask did not answer y (answer=$(cat "$_bootanswer" 2>/dev/null))"
	tmux -L "$_sock" capture-pane -t dlg -p 2>/dev/null || true
fi

tmux -L "$_sock" kill-session -t dlg 2>/dev/null || true
rm -rf "$_viewdir"

echo ""
echo "Results: $pass passed, $fail failed"
exit "$fail"
