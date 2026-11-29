#!/bin/bash
# Test: Verify run_once task IDs for oc-mirror use the repo cli directory.
# That is make -sC "$ABA_ROOT/cli", or make -sC cli when the current directory is the repo.

cd "$(dirname "$0")/../.."

echo "Test: Check run_once paths for cli:install:oc-mirror"

failed=0

# Check all scripts - they should all use "cli" (not ../cli, not $ABA_ROOT)
for script in scripts/*.sh; do
	if ! [ -f "$script" ]; then continue; fi
	
	# Extract run_once lines with oc-mirror
	lines=$(grep 'run_once.*cli:install:oc-mirror.*make' "$script" 2>/dev/null || true)
	if [ -z "$lines" ]; then
		continue  # No oc-mirror usage in this script
	fi
	
	# Check each line
	while IFS= read -r line; do
		# Skip commented lines
		if echo "$line" | grep -qE '^\s*#'; then
			continue
		fi
		
		# The cli directory is the repo's. A parent-relative ../cli is the old form.
		if echo "$line" | grep -qE 'make -sC "\$ABA_ROOT/cli"|make -sC \$ABA_ROOT/cli'; then
			echo "✓ PASS [$script]: Uses \$ABA_ROOT/cli"
		elif echo "$line" | grep -qE 'make -sC \.\./cli'; then
			echo "✗ FAIL [$script]: Uses '../cli'"
			echo "  $line"
			failed=1
		elif echo "$line" | grep -qE 'make -sC cli'; then
			echo "✓ PASS [$script]: Uses cli from the repo directory"
		else
			echo "✗ FAIL [$script]: Unexpected path"
			echo "  $line"
			failed=1
		fi
	done <<< "$lines"
done

echo ""
if [ $failed -eq 0 ]; then
	echo "✓ ALL TESTS PASSED"
	exit 0
else
	echo "✗ SOME TESTS FAILED"
	exit 1
fi

