#!/bin/bash
# Abandoned CLI download temps are removed. A live pid, a non-numeric
# suffix, and a directory stay.

cd "$(dirname "$0")/../.." || exit 1

pass=0
fail=0
_pass() { pass=$(( pass + 1 )); printf '  PASS: %s\n' "$1"; }
_fail() { fail=$(( fail + 1 )); printf '  FAIL: %s\n' "$1"; }

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

dead=99999999
if [ -d "/proc/$dead" ]; then
	echo "pid $dead is live; cannot test a dead pid"
	exit 1
fi

printf 'x\n' > "$tmp/.oc.tar.gz.tmp.$dead"
printf 'x\n' > "$tmp/.oc.tar.gz.tmp.$dead.sha256"
printf 'x\n' > "$tmp/.oc.tar.gz.tmp.$$"
printf 'x\n' > "$tmp/.oc.tar.gz.tmp.$$.sha256"
printf 'x\n' > "$tmp/.extract.tmp.AbCdEf"
mkdir -p "$tmp/.dir.tmp.$dead"

scripts/sweep-dead-temps.sh "$tmp"

if [ ! -f "$tmp/.oc.tar.gz.tmp.$dead" ] && [ ! -f "$tmp/.oc.tar.gz.tmp.$dead.sha256" ]; then
	_pass "dead pid temp and its sha256 sidecar are removed"
else
	_fail "dead pid temp was kept"
fi

if [ -f "$tmp/.oc.tar.gz.tmp.$$" ] && [ -f "$tmp/.oc.tar.gz.tmp.$$.sha256" ]; then
	_pass "a temp whose pid is running stays"
else
	_fail "live pid temp was removed"
fi

if [ -f "$tmp/.extract.tmp.AbCdEf" ]; then
	_pass "a non-numeric suffix stays"
else
	_fail "non-numeric temp was removed"
fi

if [ -d "$tmp/.dir.tmp.$dead" ]; then
	_pass "a directory stays"
else
	_fail "directory was removed"
fi

printf 'Results: %s passed, %s failed\n' "$pass" "$fail"
exit "$fail"
