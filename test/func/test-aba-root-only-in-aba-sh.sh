#!/bin/bash
# ABA_ROOT is read anywhere. A bare assignment is only in aba.sh (the cwd
# walk) and the TUI entry point. Every other script may set it only with
# the empty-check one-liner, from its own path.

set -e
cd "$(dirname "$0")/../.."

echo
echo "=== ABA_ROOT is assigned only where the repo is discovered ==="
echo

one_liner='[ -z "${ABA_ROOT:-}" ] && ABA_ROOT=$(dirname "$(dirname "${BASH_SOURCE[0]}")")'
violators=()
while IFS= read -r file; do
	case "$file" in
		scripts/aba.sh|tui/v2/abatui2.sh) continue ;;
	esac
	if grep -v -F "$one_liner" "$file" | grep -Eq '^[[:space:]]*ABA_ROOT='; then
		violators+=("$file")
	fi
done < <(grep -l 'ABA_ROOT=' scripts/*.sh tui/v2/*.sh 2>/dev/null || true)

if [[ ${#violators[@]} -eq 0 ]]; then
	echo "PASS: ABA_ROOT is assigned only by the cwd walk, the TUI, or the one-liner"
else
	echo "FAIL: ABA_ROOT is assigned outside the discovery files:"
	printf '  %s\n' "${violators[@]}"
	exit 1
fi
