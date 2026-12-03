#!/bin/bash 
# If 'ask' is set in 'aba.conf', then prompt with a message ($@)

[ -n "${ABA_ROOT:-}" ] || { echo "Always run aba, abatui or make commands. Otherwise set/export ABA_ROOT first" >&2; exit 1; }
source "$ABA_ROOT/scripts/include_all.sh" && trap - ERR

aba_debug "Starting: $0 $* in $PWD"

ask "$@"
exit $?

