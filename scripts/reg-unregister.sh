#!/bin/bash
# Deregister an externally-managed mirror registry.
# Only removes local credentials (regcreds dir) -- never touches the actual registry.
#
# Usage (called via mirror/Makefile unregister target):
#   aba -d mirror unregister

[ -z "${INFO_ABA+x}" ] && export INFO_ABA=1

[ -n "${ABA_ROOT:-}" ] || { echo "Always run aba, abatui or make commands. Otherwise set/export ABA_ROOT first" >&2; exit 1; }
source "$ABA_ROOT/scripts/include_all.sh"
source "$ABA_ROOT/scripts/reg-common.sh"

aba_debug "Starting: $0 $* in $PWD"

source <(normalize-mirror-conf)
export regcreds_dir=$HOME/.aba/mirror/$(basename "$PWD")
export regcreds_display="regcreds"

# Guard: if state says ABA installed this registry, user should use 'uninstall'
if [ -s "$regcreds_dir/state.sh" ]; then
	source "$regcreds_dir/state.sh"
	if [ "${reg_vendor:-}" != "existing" ]; then
		aba_abort \
			"This registry was installed by ABA (vendor=$reg_vendor)." \
			"Use '$(aba_cmd uninstall)' to remove it."
	fi
fi

if [ ! -d "$regcreds_dir" ]; then
	aba_info "No credentials found in $regcreds_display/ -- nothing to deregister."
	exit 0
fi

aba_info "Deregistering existing registry: ${reg_host:-unknown}:${reg_port:-unknown}"

# Back up regcreds before removing (safety net — hidden so it won't match glob)
_bk=$(_regcreds_bk "$regcreds_dir")
rm -rf "$_bk"
mv "$regcreds_dir" "$_bk"
aba_info "Credentials backed up to $(basename "$_bk")/"

echo
aba_success "Existing registry deregistered (registry itself was not modified)."
aba_info "Credentials backed up to: $(basename "$_bk")/"
