#!/bin/bash
# aba_find_root walks to / for the top-level Makefile.
# It lives in aba.sh. include_all.sh refuses to run when ABA_ROOT is
# empty, and leaves a preset value alone.

set -u
cd "$(dirname "$0")/../.." || exit 1

ROOT=$(readlink -f "$PWD")
pass=0
fail=0
_pass() { pass=$(( pass + 1 )); printf '  PASS  %s\n' "$*"; }
_fail() { fail=$(( fail + 1 )); printf '  FAIL  %s\n' "$*"; }

_body() {
	awk '
		/^aba_find_root\(\) \{/ { grab=1 }
		grab { print }
		grab && /^}/ { exit }
	' "$1"
}

_walk=$(_body "$ROOT/scripts/aba.sh")
if [ -z "$_walk" ]; then
	_fail "aba.sh has no aba_find_root"
else
	_pass "aba.sh has aba_find_root"
fi

# Deeper than the old three-level walk. The function body comes from aba.sh only.
tree=$(mktemp -d)
deep="$tree/a/b/c/d/e/f"
mkdir -p "$deep"
printf '%s\n' '# Top level Makefile' > "$tree/Makefile"
found=$(
	cd /tmp
	unset ABA_ROOT
	eval "$_walk"
	aba_find_root "$deep"
) || found=
if [ "$found" = "$(readlink -f "$tree")" ]; then
	_pass "walk finds a repo six levels up"
else
	_fail "walk from six levels up returned [${found:-empty}]"
fi

nom=$(mktemp -d)
if (
	cd /tmp
	unset ABA_ROOT
	eval "$_walk"
	aba_find_root "$nom"
); then
	_fail "walk accepted a directory with no repo marker"
else
	_pass "walk stops at / when the marker is absent"
fi

err=$(
	cd /tmp
	unset ABA_ROOT
	source "$ROOT/scripts/include_all.sh" 2>&1 >/dev/null
) && rc=0 || rc=$?
if [ "$rc" -ne 0 ] && printf '%s\n' "$err" | grep -q 'set/export ABA_ROOT first'; then
	_pass "sourcing include_all.sh without ABA_ROOT exits"
else
	_fail "direct source rc=$rc err=[${err:-empty}]"
fi

kept=$(
	cd /tmp
	ABA_ROOT=/tmp/keep-me
	export ABA_ROOT
	source "$ROOT/scripts/include_all.sh" >/dev/null 2>&1
	printf '%s\n' "$ABA_ROOT"
)
if [ "$kept" = /tmp/keep-me ]; then
	_pass "a root that is already set is left alone"
else
	_fail "preset ABA_ROOT became [${kept:-empty}]"
fi

rm -rf "$tree" "$nom"

echo "Results: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
