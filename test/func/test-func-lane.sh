#!/bin/bash
# A unit script is isolated only when a run left the shared files alone,
# and a script that runs sudo stays serial.

cd "$(dirname "$0")/../.." || exit 1
# shellcheck source=test/func/lib/func-lane.sh
source test/func/lib/func-lane.sh

pass=0
fail=0
_pass() { pass=$(( pass + 1 )); printf '  PASS: %s\n' "$1"; }
_fail() { fail=$(( fail + 1 )); printf '  FAIL: %s\n' "$1"; }

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export HOME="$tmp/home"
mkdir -p "$HOME" "$tmp/work"
cd "$tmp/work" || exit 1
printf 'a=1\n' > aba.conf

s1=$(func_snap)
s2=$(func_snap)
if [ "$s1" = "$s2" ]; then
	_pass "unchanged tree snaps match"
else
	_fail "snaps differ before any write"
fi

printf 'a=2\n' > aba.conf
s3=$(func_snap)
if [ "$s1" != "$s3" ]; then
	_pass "aba.conf write changes the snap"
else
	_fail "snap ignored aba.conf"
fi

printf 'a=1\n' > aba.conf
mkdir -p "$HOME/.aba/runner"
printf 'x\n' > "$HOME/.aba/runner/t"
s4=$(func_snap)
printf 'y\n' > "$HOME/.aba/runner/t"
s5=$(func_snap)
if [ "$s4" != "$s5" ]; then
	_pass "a write under ~/.aba changes the snap"
else
	_fail "snap ignored ~/.aba"
fi

printf '#!/bin/bash\nsudo true\n' > "$tmp/work/uses-sudo.sh"
func_ledger_record "$tmp/work/uses-sudo.sh" "$(func_sha "$tmp/work/uses-sudo.sh")" 1 1
if func_ledger_isolated "$tmp/work/uses-sudo.sh"; then
	_fail "sudo script was isolated"
else
	_pass "sudo script stays serial"
fi

printf '#!/bin/bash\necho ok\n' > "$tmp/work/clean.sh"
sha=$(func_sha "$tmp/work/clean.sh")
func_ledger_record "$tmp/work/clean.sh" "$sha" 2 1
if func_ledger_isolated "$tmp/work/clean.sh"; then
	_pass "clean script is isolated"
else
	_fail "clean script was not isolated"
fi

func_ledger_record "$tmp/work/clean.sh" "deadbeef" 2 1
if func_ledger_isolated "$tmp/work/clean.sh"; then
	_fail "a changed script stayed isolated"
else
	_pass "a changed script is serial until the next run"
fi

printf 'Results: %s passed, %s failed\n' "$pass" "$fail"
exit "$fail"
