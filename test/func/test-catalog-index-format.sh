#!/bin/bash
# Unit tests for catalog index format helpers (no registry access).

set -euo pipefail
cd "$(dirname "$0")/../.."

source scripts/catalog-extract-functions.sh

fail=0
check() {
	local name="$1"
	shift
	if "$@"; then
		echo "  PASS: $name"
	else
		echo "  FAIL: $name"
		fail=$((fail + 1))
	fi
}

tmp=$(mktemp)
trap 'rm -f "$tmp"' EXIT

echo "=== Catalog index format helpers ==="

# Unpadded record
got=$(_index_print 'kove-operator' 'Kove:SDM™ Operator' 'stable')
[[ "$got" == 'kove-operator Kove:SDM™ Operator stable' ]]
check "unpadded _index_print" true

# Quoted channel must fail syntax
printf '%s\n' 'airlock-microgateway Airlock Microgateway "5.1"' > "$tmp"
[[ -n "$(_index_syntax_bad_lines "$tmp")" ]]
check "quoted channel is a syntax error" true

# Quoted package must fail
printf '%s\n' '"airlock-microgateway" Airlock Microgateway 5.1' > "$tmp"
[[ -n "$(_index_syntax_bad_lines "$tmp")" ]]
check "quoted package is a syntax error" true

# Good line
printf '%s\n' 'airlock-microgateway Airlock Microgateway 5.1' > "$tmp"
[[ -z "$(_index_syntax_bad_lines "$tmp")" ]]
check "unquoted 5.1 channel is valid" true

# Missing display
printf '%s\n' 'rhtpa-operator - stable-v1.1' > "$tmp"
[[ -n "$(_index_missing_display_lines "$tmp")" ]]
check "lone dash is missing display" true

printf '%s\n' 'rhtpa-operator Red Hat Trusted Profile Analyzer stable-v1.1' > "$tmp"
[[ -z "$(_index_missing_display_lines "$tmp")" ]]
check "real display name is not missing" true

# Shipped indexes: no missing names, no syntax errors
for f in catalogs/*-operator-index-v*; do
	[ -f "$f" ] || continue
	if [ -n "$(_index_syntax_bad_lines "$f")" ]; then
		echo "  FAIL: syntax: $f"
		_index_syntax_bad_lines "$f" | head -3
		fail=$((fail + 1))
		continue
	fi
	if [ -n "$(_index_missing_display_lines "$f")" ]; then
		echo "  FAIL: missing display: $f"
		_index_missing_display_lines "$f" | head -3
		fail=$((fail + 1))
		continue
	fi
done
echo "  PASS: shipped catalogs/ indexes (syntax + display names)"

# Local FBC fixtures from v4.16 image, if present
if [ -d /tmp/aba-cat-416/rhtpa-operator ] && [ -d /tmp/aba-cat-416/deployment-validation-operator ]; then
	line=$(_extract_from_json /tmp/aba-cat-416/rhtpa-operator /tmp/aba-cat-416/rhtpa-operator/catalog.json)
	[[ "$line" == rhtpa-operator*"Red Hat Trusted Profile Analyzer"*stable-v1.1 ]]
	check "extract rhtpa JSON CSV blob" true
	line=$(_extract_from_yaml /tmp/aba-cat-416/deployment-validation-operator/catalog.yml)
	[[ "$line" == deployment-validation-operator*"Deployment Validation Operator"*alpha ]]
	check "extract DVO YAML CSV blob" true
else
	echo "  SKIP: /tmp/aba-cat-416 fixtures not present"
fi

# Dependencies are a side file. The index stdout must not gain a requirement line.
fix=$(mktemp -d)
trap 'rm -rf "$fix" "$tmp"' EXIT
mkdir -p "$fix/configs/web-terminal" "$fix/configs/mta-operator/bundles" "$fix/configs/plain-operator"

# JSON stream: olm.package plus a bundle that requires another package.
cat > "$fix/configs/web-terminal/catalog.json" << 'EOF'
{"schema":"olm.package","name":"web-terminal","defaultChannel":"fast"}
{"schema":"olm.bundle","package":"web-terminal","name":"web-terminal.v1","properties":[{"type":"olm.csv.metadata","value":{"displayName":"Web Terminal"}},{"type":"olm.package.required","value":{"packageName":"devworkspace-operator"}}]}
EOF

# package.json has no requirement. The latest bundle does.
cat > "$fix/configs/mta-operator/package.json" << 'EOF'
{"schema":"olm.package","name":"mta-operator","defaultChannel":"stable"}
EOF
cat > "$fix/configs/mta-operator/bundles/mta-operator.v1.json" << 'EOF'
{"schema":"olm.bundle","package":"mta-operator","properties":[{"type":"olm.csv.metadata","value":{"displayName":"Migration Toolkit"}},{"type":"olm.package.required","value":{"packageName":"rhbk-operator"}}]}
EOF

# YAML requirement, plus a packageName that belongs to a different property.
cat > "$fix/configs/plain-operator/catalog.yaml" << 'EOF'
---
schema: olm.package
name: plain-operator
defaultChannel: stable
---
schema: olm.bundle
properties:
  - type: olm.csv.metadata
    value:
      displayName: Plain Operator
      packageName: not-a-requirement
  - type: olm.package.required
    value:
      packageName: "needed-operator"
EOF

_extract_catalog_dir "$fix/configs" "$fix/index" /dev/null "$fix/deps"
check "index names the three packages" grep -qx 'web-terminal Web Terminal fast' "$fix/index"
check "index does not list the requirement as a package" bash -c '! grep -q "^devworkspace-operator " "$1"' _ "$fix/index"
check "json stream records the requirement" grep -qx 'web-terminal devworkspace-operator' "$fix/deps"
check "bundle fallback records the requirement" grep -qx 'mta-operator rhbk-operator' "$fix/deps"
check "yaml records only olm.package.required" grep -qx 'plain-operator needed-operator' "$fix/deps"
check "yaml ignores packageName on another property" bash -c '! grep -q not-a-requirement "$1"' _ "$fix/deps"

# Closure walks a chain and stops on a cycle.
mkdir -p "$fix/root/.index"
cat > "$fix/root/.index/redhat-operator-deps-v9.9" << 'EOF'
web-terminal devworkspace-operator
devworkspace-operator local-storage-operator
local-storage-operator web-terminal
EOF
ABA_ROOT=$fix/root _catalog_load_deps 9.9
got=$(ABA_ROOT=$fix/root _catalog_deps_closure web-terminal | sort)
check "closure walks the chain once" test "$got" = "$(printf '%s\n' devworkspace-operator local-storage-operator)"

# A missing file does not invent edges. An empty file is "parsed, none".
rm -f "$fix/root/.index/redhat-operator-deps-v9.9"
if ABA_ROOT=$fix/root _catalog_load_deps 9.9; then
	echo "  FAIL: missing dependency file should not load"
	fail=$((fail + 1))
else
	echo "  PASS: missing dependency file does not load"
fi
: > "$fix/root/.index/redhat-operator-deps-v9.9"
ABA_ROOT=$fix/root _catalog_load_deps 9.9
got=$(ABA_ROOT=$fix/root _catalog_deps_closure web-terminal || true)
check "empty dependency file adds nothing" test -z "$got"

echo ""
if [ "$fail" -gt 0 ]; then
	echo "FAILED: $fail check(s)"
	exit 1
fi
echo "All catalog index format checks passed"
exit 0
