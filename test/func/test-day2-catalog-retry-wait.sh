#!/bin/bash
# A day2 retry that skips an already-served CatalogSource must still wait
# for that object to become READY. The first wait can time out while the
# catalog pod is crashlooping; returning success there hides the failure.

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

echo "=== test-day2-catalog-retry-wait.sh ==="
echo

awk '
/^[[:space:]]*_cs_serving_name\(\)/ { found=1; depth=0 }
found {
	for (i=1; i<=length($0); i++) {
		c = substr($0, i, 1)
		if (c == "{") depth++
		if (c == "}") depth--
	}
	print
	if (found && depth == 0 && $0 ~ /}/) exit
}
' "$ABA_ROOT/scripts/day2.sh" > "$TMPDIR/fn.sh"

if [ ! -s "$TMPDIR/fn.sh" ]; then
	assert_fail "day2.sh defines _cs_serving_name"
	echo
	echo "Results: $PASS passed, $FAIL failed"
	exit 1
fi
assert_pass "day2.sh defines _cs_serving_name"

# shellcheck disable=SC1091
source "$TMPDIR/fn.sh"

existing='redhat-operators-v4-21|mirror.example:9444/redhat/redhat-operator-index:v4.22
redhat-operators-con4|mirror.example:9444/redhat/redhat-operator-index:v4.22
certified-operators|mirror.example:9444/redhat/certified-operator-index:v4.22'

got=$(_cs_serving_name redhat-operators \
	"mirror.example:9444/redhat/redhat-operator-index:v4.22" \
	"$existing")
assert_eq "version-suffixed catalog is not the serving object" \
	"redhat-operators-con4" "$got"

existing='redhat-operators-con4|mirror.example:9444/redhat/redhat-operator-index:v4.22
redhat-operators|mirror.example:9444/redhat/redhat-operator-index:v4.22'
got=$(_cs_serving_name redhat-operators \
	"mirror.example:9444/redhat/redhat-operator-index:v4.22" \
	"$existing")
assert_eq "prefers the name this run would apply" "redhat-operators" "$got"

existing='certified-operators|mirror.example:9444/redhat/certified-operator-index:v4.22'
got=$(_cs_serving_name certified-operators \
	"mirror.example:9444/redhat/certified-operator-index:v4.22" \
	"$existing")
assert_eq "standard name that already serves the image" "certified-operators" "$got"

existing='redhat-operators-v4-21|mirror.example:9444/redhat/redhat-operator-index:v4.22'
got=$(_cs_serving_name redhat-operators \
	"mirror.example:9444/redhat/redhat-operator-index:v4.22" \
	"$existing")
assert_eq "only a version-suffixed catalog yields no wait target" "" "$got"

# The skip path must record that name for the READY wait.
skip_body=$(awk '
	/CatalogSource image already served by an existing CatalogSource, skipping/ { grab=1 }
	grab { print }
	grab && /continue/ { exit }
' "$ABA_ROOT/scripts/day2.sh")
if echo "$skip_body" | grep -q 'cs_applied+='; then
	assert_pass "skip path adds the serving CatalogSource to the READY wait"
else
	assert_fail "skip path adds the serving CatalogSource to the READY wait"
fi
if echo "$skip_body" | grep -q '_cs_serving_name'; then
	assert_pass "skip path asks _cs_serving_name which object to wait for"
else
	assert_fail "skip path asks _cs_serving_name which object to wait for"
fi

echo
echo "Results: $PASS passed, $FAIL failed"
[ $FAIL -gt 0 ] && exit 1
exit 0
