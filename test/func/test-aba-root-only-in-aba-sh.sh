#!/bin/bash
# ABA_ROOT is read anywhere. It is assigned only where the repo is discovered:
# aba.sh (from the current directory), include_all.sh (from the script path),
# and the TUI entry point.

set -e
cd "$(dirname "$0")/../.."

echo
echo "=== ABA_ROOT is assigned only where the repo is discovered ==="
echo

violators=()
while IFS= read -r file; do
	case "$file" in
		scripts/aba.sh|scripts/include_all.sh|tui/v2/abatui2.sh) continue ;;
	esac
	if grep -Eq '^[[:space:]]*ABA_ROOT=' "$file"; then
		violators+=("$file")
	fi
done < <(grep -l 'ABA_ROOT=' scripts/*.sh tui/v2/*.sh 2>/dev/null || true)

if [[ ${#violators[@]} -eq 0 ]]; then
	echo "PASS: ABA_ROOT is assigned only in aba.sh, include_all.sh, and abatui2.sh"
else
	echo "FAIL: ABA_ROOT is assigned outside the discovery files:"
	printf '  %s\n' "${violators[@]}"
	exit 1
fi
