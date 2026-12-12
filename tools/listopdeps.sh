#!/bin/bash
# Print the packages one operator requires.
#
# Reads the dependency file written when the catalog index was parsed.
# That file is one direct edge per line. This walks those edges.
#
# Usage: tools/listopdeps.sh <version> <operator> [catalog]
#   version   OpenShift minor, such as 4.22
#   operator  package name, such as web-terminal
#   catalog   redhat-operator, certified-operator, or community-operator
#             (default: every catalog that has a dependency file)
#
# Prints one required package per line. No output means that operator
# requires nothing. Exit 1 when no dependency file exists for the version.

cd "$(dirname "$0")/.." || exit 1
export ABA_ROOT=$(pwd)

version=${1:-}
op=${2:-}
catalog=${3:-}

if [ -z "$version" ] || [ -z "$op" ] || [ "$version" = "-h" ] || [ "$version" = "--help" ]; then
	echo "Usage: tools/listopdeps.sh <version> <operator> [catalog]" >&2
	exit 1
fi

source "$ABA_ROOT/scripts/catalog-extract-functions.sh"

if [ -n "$catalog" ]; then
	if ! _catalog_load_deps "$version" "$catalog"; then
		echo "No dependency file for $catalog v$version." >&2
		echo "Download the catalog (aba show-operators --refresh) to record dependencies." >&2
		exit 1
	fi
elif ! _catalog_load_deps "$version"; then
	echo "No dependency file for v$version." >&2
	echo "Download the catalog (aba show-operators --refresh) to record dependencies." >&2
	exit 1
fi

_catalog_deps_closure "$op"
