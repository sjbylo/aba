#!/bin/bash 
# If the .install-complete flag file exists, refuse to continue

[ -n "${ABA_ROOT:-}" ] || { echo "Always run aba, abatui or make commands. Otherwise set/export ABA_ROOT first" >&2; exit 1; }
source "$ABA_ROOT/scripts/include_all.sh"

aba_debug "Starting: $0 $* in $PWD"

[ -f .install-complete ] && \
	aba_abort "This cluster has already been deployed successfully!" \
		"To re-install:  $(aba_cmd delete)" \
		"Then:           $(aba_cmd install)"

exit 0
