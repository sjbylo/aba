#!/bin/bash
# Test: Verify expected symlinks exist in subdirectories
# Ensures scripts can access shared resources
#
# NOTE: Symlinks are created by 'make init' in subdirectories (cli/, mirror/, etc.)
#       This test verifies they exist after initialization, not on fresh clone.

cd "$(dirname "$0")/../.."

echo "Test: Check symlinks exist in subdirectories"
echo "(Symlinks created by 'make init' in subdirectories)"
echo ""

failed=0

# The link text may be relative or absolute. It has to reach the repo directory.
check_reaches() {
	local link="$1"
	local dest="$2"

	if [ ! -L "$link" ]; then
		echo "✗ FAIL: Symlink $link does not exist"
		return 1
	elif [ "$(readlink -f "$link")" != "$(readlink -f "$dest")" ]; then
		echo "✗ FAIL: Symlink $link points to $(readlink "$link"), expected $dest"
		return 1
	else
		echo "✓ PASS: $link -> $(readlink "$link")"
		return 0
	fi
}

check_reaches "cli/scripts" "$PWD/scripts" || failed=1
check_reaches "mirror/scripts" "$PWD/scripts" || failed=1
check_reaches "mirror/cli" "$PWD/cli" || failed=1

echo ""
if [ $failed -eq 0 ]; then
	echo "✓ ALL TESTS PASSED"
	exit 0
else
	echo "✗ SOME TESTS FAILED"
	echo ""
	echo "NOTE: Symlinks are created by running:"
	echo "  make init           # In aba root (creates cli/scripts, etc.)"
	echo "  make -C mirror init # Creates mirror/cli, mirror/scripts, etc."
	echo "  make -C cli init    # Creates cli/scripts"
	exit 1
fi

