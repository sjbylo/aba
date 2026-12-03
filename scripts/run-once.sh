#!/bin/bash
# Generic wrapper to call run_once function from Makefiles/external contexts
# This allows Makefiles to use run_once without sourcing include_all.sh

[ -n "${ABA_ROOT:-}" ] || { echo "Always run aba, abatui or make commands. Otherwise set/export ABA_ROOT first" >&2; exit 1; }
source "$ABA_ROOT/scripts/include_all.sh"

# Now run_once - the command it executes will run in the correct directory
run_once "$@"
