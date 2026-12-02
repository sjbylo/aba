#!/bin/bash
# Generic wrapper to call run_once function from Makefiles/external contexts
# This allows Makefiles to use run_once without sourcing include_all.sh

[ -z "${ABA_ROOT:-}" ] && ABA_ROOT=$(dirname "$(dirname "${BASH_SOURCE[0]}")")
source "$ABA_ROOT/scripts/include_all.sh"

# Now run_once - the command it executes will run in the correct directory
run_once "$@"
