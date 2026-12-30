#!/bin/bash
# A Succeeded CSV in the OSUS namespace means the operator is already
# installed. day2-osus must skip the install instead of adding another one.

set -e

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ABA_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

_green() { echo -e "\033[0;32m$*\033[0m"; }
_red() { echo -e "\033[0;31m$*\033[0m"; }

PASS=0
FAIL=0

assert_pass() { PASS=$(( PASS + 1 )); _green "  ✓ $1"; }
assert_fail() { FAIL=$(( FAIL + 1 )); _red "  ✗ $1"; }

assert_eq() {
	local desc="$1" expected="$2" actual="$3"
	if [[ "$expected" == "$actual" ]]; then
		assert_pass "$desc"
	else
		assert_fail "$desc (expected: '$expected', got: '$actual')"
	fi
}

TMPDIR=$(mktemp -d)
trap 'rm -rf "$TMPDIR"' EXIT

echo "=== test-day2-osus-skip.sh ==="
echo

awk '
	$0 ~ /^_osus_working_csv\(\)/ { p=1 }
	p { print }
	p && $0 == "}" { exit }
' "$ABA_ROOT/scripts/day2-config-osus.sh" > "$TMPDIR/fn.sh"

if [ ! -s "$TMPDIR/fn.sh" ]; then
	assert_fail "day2-config-osus.sh defines _osus_working_csv"
	echo
	echo "Results: $PASS passed, $FAIL failed"
	exit 1
fi
assert_pass "day2-config-osus.sh defines _osus_working_csv"

# shellcheck disable=SC1091
source "$TMPDIR/fn.sh"

NAMESPACE=openshift-update-service
_csv_lines=""
oc() {
	printf '%s' "$_csv_lines"
}

_csv_lines=$'update-service-operator.v5.0.3 Succeeded\n'
assert_eq "Succeeded CSV is the one to keep" \
	"update-service-operator.v5.0.3" "$(_osus_working_csv)"

_csv_lines=$'update-service-operator.v5.0.3 Failed\n'
assert_eq "Failed CSV is not a working operator" "" "$(_osus_working_csv)"

_csv_lines=""
assert_eq "no CSV means install" "" "$(_osus_working_csv)"

_csv_lines=$'update-service-operator.v5.0.2 Pending\nupdate-service-operator.v5.0.3 Succeeded\n'
assert_eq "later Succeeded CSV is found" \
	"update-service-operator.v5.0.3" "$(_osus_working_csv)"

# The skip has to win before the missing-CSV cleanup, or a working
# operator installed under another subscription is deleted and replaced.
preflight=$(awk '
	/_working_csv=\$\(_osus_working_csv\)/ { p=1 }
	p { print }
	p && /^fi$/ { exit }
' "$ABA_ROOT/scripts/day2-config-osus.sh")

if echo "$preflight" | grep -q 'OSUS operator already installed'; then
	assert_pass "a working CSV skips the install"
else
	assert_fail "a working CSV skips the install"
fi
if echo "$preflight" | grep -q 'cleaning up'; then
	assert_pass "cleanup stays on the path where no CSV has succeeded"
else
	assert_fail "cleanup stays on the path where no CSV has succeeded"
fi
# The success message is the then-branch. Cleanup is the else.
then_part=${preflight%%else*}
if echo "$then_part" | grep -q 'cleaning up'; then
	assert_fail "a working CSV does not clean up the subscription"
else
	assert_pass "a working CSV does not clean up the subscription"
fi

echo
echo "Results: $PASS passed, $FAIL failed"
[ "$FAIL" -gt 0 ] && exit 1
exit 0
