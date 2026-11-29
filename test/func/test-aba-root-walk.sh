#!/bin/bash
# aba_find_root walks to / for the top-level Makefile.
# A script started directly sets ABA_ROOT from its own path when it is empty.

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

if [ "$(_body scripts/aba.sh)" = "$(_body scripts/include_all.sh)" ]; then
	_pass "aba.sh and include_all.sh share one aba_find_root"
else
	_fail "aba_find_root drifted between aba.sh and include_all.sh"
fi

# Deeper than the old three-level walk.
tree=$(mktemp -d)
deep="$tree/a/b/c/d/e/f"
mkdir -p "$deep"
printf '%s\n' '# Top level Makefile' > "$tree/Makefile"
found=$(
	cd /tmp
	unset ABA_ROOT
	source "$ROOT/scripts/include_all.sh" >/dev/null 2>&1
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
	source "$ROOT/scripts/include_all.sh" >/dev/null 2>&1
	aba_find_root "$nom"
); then
	_fail "walk accepted a directory with no repo marker"
else
	_pass "walk stops at / when the marker is absent"
fi

got=$(
	cd /tmp
	unset ABA_ROOT
	source "$ROOT/scripts/include_all.sh" >/dev/null 2>&1
	printf '%s\n' "$ABA_ROOT"
)
if [ "$got" = "$ROOT" ]; then
	_pass "sourcing include_all.sh sets ABA_ROOT from the script path"
else
	_fail "direct source left ABA_ROOT as [${got:-empty}]"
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
