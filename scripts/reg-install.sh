#!/bin/bash
# Dispatcher: installs the configured registry vendor (auto/quay/docker).
# Resolves reg_vendor, then exec's the appropriate vendor-specific script.
# For remote installs (reg_ssh_key defined), delegates to reg-install-remote.sh.

[ -z "${INFO_ABA+x}" ] && export INFO_ABA=1

[ -n "${ABA_ROOT:-}" ] || { echo "Always run aba, abatui or make commands. Otherwise set/export ABA_ROOT first" >&2; exit 1; }
source "$ABA_ROOT/scripts/include_all.sh"

aba_debug "Starting: $0 $* in $PWD"

source <(normalize-mirror-conf)
export regcreds_dir=$HOME/.aba/mirror/$(basename "$PWD")

# REG_VENDOR_OVERRIDE lets Makefile backward-compat aliases force a specific vendor
vendor="${REG_VENDOR_OVERRIDE:-$(resolved_reg_vendor)}"

aba_debug "Resolved registry vendor: $vendor (reg_vendor=${reg_vendor:-auto})"

case "$vendor" in
	quay|docker|$_OMR_VENDOR|existing) ;;
	*) aba_abort "Unknown registry vendor '$vendor'. Valid values: quay, docker, $_OMR_VENDOR, existing" ;;
esac

# Called by the install target before the image prerequisite and before DNS.
# save and bundle never pass this flag, so they still download OMR on RHEL 8.
if [ "${1:-}" = "--os-gate" ]; then
	if [ "$vendor" = "$_OMR_VENDOR" ]; then
		# shellcheck source=reg-common.sh
		source "$ABA_ROOT/scripts/reg-common.sh"
		if [ -n "${reg_ssh_key:-}" ]; then
			if [ ! "${reg_ssh_user:-}" ]; then reg_ssh_user=$(whoami); fi
			_ssh="ssh -i $reg_ssh_key -F $ssh_conf_file $reg_ssh_user@$reg_host"
			reg_omr_require_remote
		else
			reg_omr_require_local
		fi
	fi
	exit 0
fi

# Make's registry prerequisite (tar extract or image download) has finished.
aba_progress "DONE|reg_prep"

# "existing" = externally managed registry; nothing to install
if [ "$vendor" = "existing" ]; then
	aba_debug "Registry vendor is 'existing' -- skipping install (externally managed)"
	exit 0
fi

# PLANs are emitted by _progress_plan-install Makefile target (scripts/progress-plan.sh)
aba_progress "START|reg_config"

# Dispatch: remote (SSH) or local
if [ "$reg_ssh_key" ]; then
	exec "$ABA_ROOT/scripts/reg-install-${vendor}-remote.sh" "$@"
else
	exec "$ABA_ROOT/scripts/reg-install-${vendor}.sh" "$@"
fi
