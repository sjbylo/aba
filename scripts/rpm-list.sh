#!/bin/bash
# Print package names from templates/rpms-*.txt, one per line.
# A package line is "name  # why it is listed". A blank line, or a
# line that is only a comment, is not a package. dnf must not see the note.

if [ $# -eq 0 ]; then
	echo "Usage: rpm-list.sh <file>..." >&2
	exit 1
fi

awk '
	/^[[:space:]]*(#|$)/ { next }
	{
		name = $1
		sub(/#.*/, "", name)
		if (name != "") print name
	}
' "$@"
