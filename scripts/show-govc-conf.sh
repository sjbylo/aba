#!/bin/bash -e

source "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/include_all.sh"
aba_debug "Starting: $0 $* in $PWD"

normalize-vmware-conf

