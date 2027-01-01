#!/bin/bash
# Delete abandoned CLI download temps in the working directory.
# A download uses .name.tmp.<pid> and sometimes .name.tmp.<pid>.sha256.
# The pid is the recipe shell. A dead pid will not resume that file.
# A live pid is a download still running, so the file stays.
# Extract dirs use a non-numeric suffix and are not files. They stay.

cd "${1:-.}" || exit 1
shopt -s nullglob
for _old in .*.tmp.*; do
	# A directory is an extract tree, not a download temp.
	[ -f "$_old" ] || continue
	_base=${_old%.sha256}
	_pid=${_base##*.}
	case "$_pid" in
		''|*[!0-9]*) continue ;;
	esac
	# /proc shows a live pid of any user. kill -0 is false for
	# another user's pid and would remove a download still running.
	if [ -d "/proc/$_pid" ]; then
		continue
	fi
	rm -f "$_old"
done
