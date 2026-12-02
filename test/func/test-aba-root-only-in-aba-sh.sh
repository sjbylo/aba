#!/bin/bash
# ABA_ROOT is read anywhere. A bare assignment is only in aba.sh (the cwd
# walk) and the TUI entry point. Every other script that loads include_all
# refuses to run when ABA_ROOT is empty.

set -e
cd "$(dirname "$0")/../.."

guard='[ -n "${ABA_ROOT:-}" ] || { echo "Always run aba, abatui or make commands. Otherwise set/export ABA_ROOT first" >&2; exit 1; }'

echo
echo "=== ABA_ROOT is assigned only where the repo is discovered ==="
echo

violators=()
while IFS= read -r file; do
	case "$file" in
		scripts/aba.sh|tui/v2/abatui2.sh) continue ;;
	esac
	if grep -Eq '^[[:space:]]*ABA_ROOT=' "$file"; then
		violators+=("$file")
	fi
done < <(grep -l 'ABA_ROOT=' scripts/*.sh tui/v2/*.sh 2>/dev/null || true)

if [[ ${#violators[@]} -eq 0 ]]; then
	echo "PASS: ABA_ROOT is assigned only by the cwd walk and the TUI"
else
	echo "FAIL: ABA_ROOT is assigned outside the discovery files:"
	printf '  %s\n' "${violators[@]}"
	exit 1
fi

echo
echo "=== An empty ABA_ROOT exits instead of guessing a path ==="
echo

dirname_left=()
missing=()
for file in scripts/*.sh; do
	[ "$file" = scripts/aba.sh ] && continue
	if grep -q 'ABA_ROOT=$(dirname' "$file"; then
		dirname_left+=("$file")
	fi
	if [ "$file" = scripts/include_all.sh ] || grep -q 'source "$ABA_ROOT/scripts/include_all.sh"' "$file"; then
		if ! grep -qxF "$guard" "$file"; then
			missing+=("$file")
		fi
	fi
done

if [[ ${#dirname_left[@]} -eq 0 ]]; then
	echo "PASS: no script assigns ABA_ROOT from dirname"
else
	echo "FAIL: dirname assignment remains:"
	printf '  %s\n' "${dirname_left[@]}"
	exit 1
fi

if [[ ${#missing[@]} -eq 0 ]]; then
	echo "PASS: scripts that load include_all refuse an empty ABA_ROOT"
else
	echo "FAIL: missing the empty-ABA_ROOT guard:"
	printf '  %s\n' "${missing[@]}"
	exit 1
fi
