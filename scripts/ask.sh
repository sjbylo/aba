#!/bin/bash 
# If 'ask' is set in 'aba.conf', then prompt with a message ($@)

source "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/include_all.sh" && trap - ERR

aba_debug "Starting: $0 $* in $PWD"

ask "$@"
exit $?

