#!/bin/bash 
# If 'ask' is set in 'aba.conf', then prompt with a message ($@)

[ -z "${ABA_ROOT:-}" ] && ABA_ROOT=$(dirname "$(dirname "${BASH_SOURCE[0]}")")
source "$ABA_ROOT/scripts/include_all.sh" && trap - ERR

aba_debug "Starting: $0 $* in $PWD"

ask "$@"
exit $?

