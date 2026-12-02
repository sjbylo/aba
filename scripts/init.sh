#!/bin/bash 
# Initialize aba top-level dir

PREFIX=/opt/aba

[ -n "${ABA_ROOT:-}" ] || { echo "Always run aba, abatui or make commands. Otherwise set/export ABA_ROOT first" >&2; exit 1; }
source "$ABA_ROOT/scripts/include_all.sh"

aba_debug "Starting: $0 $* in $PWD"

cp "$PREFIX/templates/aba.conf" .
mkdir -p mirror #FIXME: this might change

# Initial prep for interactive mode: unset ocp_version and ocp_channel
replace-value-conf aba.conf ocp_version 
replace-value-conf aba.conf ocp_channel

