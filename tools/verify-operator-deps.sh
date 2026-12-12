#!/bin/bash
# =============================================================================
# Verify all operator set dependencies are satisfied
# =============================================================================
# Checks that every operator in templates/operator-set-* has its dependencies
# also present in that same set. The dependencies come from the file written
# when the catalog index was parsed, not from a registry pull.
#
# Usage: tools/verify-operator-deps.sh [version] [--fix]
#   version   OCP minor version (default: 4.22)
#   --fix     Print suggested additions (not yet implemented)
#
# Exit codes:
#   0 = All dependencies satisfied, or no dependency file to check
#   1 = Missing dependencies found
# =============================================================================

set -e

cd "$(dirname "$0")/.." || exit 1
root=$(pwd)
export ABA_ROOT=$root

version="${1:-4.22}"
[[ "$version" == "--fix" ]] && version="4.22"

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

echo -e "${YELLOW}=== Operator Set Dependency Verification (OCP ${version}) ===${NC}\n"

source "$root/scripts/catalog-extract-functions.sh"
if ! _catalog_load_deps "$version"; then
	echo -e "${YELLOW}No dependency file for v${version}. Skipping.${NC}"
	echo "Download the catalog (aba show-operators --refresh) to record dependencies."
	exit 0
fi

# Collect all operators across all sets
all_ops=$(grep -hv '^#' "$root"/templates/operator-set-* | grep -v '^$' | awk '{print $1}' | sort -u)
op_count=$(echo "$all_ops" | wc -l)
echo -e "Operators in sets: ${op_count}\n"

# Check each set's operators have deps satisfied WITHIN that set
echo -e "${YELLOW}Checking per-set dependencies...${NC}\n"
missing_count=0
sets_checked=0

for setfile in "$root"/templates/operator-set-*; do
	[ -f "$setfile" ] || continue
	setname="${setfile##*operator-set-}"
	set_ops=$(grep -v '^#' "$setfile" | grep -v '^$' | awk '{print $1}' | sort -u)
	sets_checked=$(( sets_checked + 1 ))

	for op in $set_ops; do
		while IFS= read -r dep; do
			[ -n "$dep" ] || continue
			if ! printf '%s\n' "$set_ops" | grep -qx "$dep"; then
				printf "  ${RED}⚠ set '%-12s  %-35s requires '%-25s — MISSING${NC}\n" "${setname}':" "$op" "${dep}'"
				missing_count=$(( missing_count + 1 ))
			fi
		done < <(_catalog_deps_closure "$op")
	done
done

echo
if [ $missing_count -gt 0 ]; then
	echo -e "${RED}✗ Found $missing_count missing dependencies across $sets_checked sets${NC}"
	exit 1
else
	echo -e "${GREEN}✓ All dependencies satisfied within each of $sets_checked sets${NC}"
	exit 0
fi
