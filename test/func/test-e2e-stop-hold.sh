#!/bin/bash
# A full stop must stay stopped. The keep-alive cron starts a dead
# daemon. stop of every pool writes the hold file, and run.sh run
# removes it.

cd "$(dirname "$0")/../.." || exit 1

pass=0
fail=0
_pass() { pass=$(( pass + 1 )); printf '  PASS: %s\n' "$1"; }
_fail() { fail=$(( fail + 1 )); printf '  FAIL: %s\n' "$1"; }

if grep -q 'e2e-keep-alive.hold' test/e2e/lib/commands.sh \
	&& grep -Fq ': > "$HOME/tmp/e2e-keep-alive.hold"' test/e2e/lib/commands.sh; then
	_pass "a full stop writes the keep-alive hold"
else
	_fail "stop does not write the hold"
fi

if grep -Fq 'rm -f "$HOME/tmp/e2e-keep-alive.hold"' test/e2e/run.sh; then
	_pass "run.sh run removes the keep-alive hold"
else
	_fail "run does not remove the hold"
fi

printf 'Results: %s passed, %s failed\n' "$pass" "$fail"
exit "$fail"
