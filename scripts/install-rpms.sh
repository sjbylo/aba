#!/bin/bash -e

[ -n "${ABA_ROOT:-}" ] || { echo "Always run aba, abatui or make commands. Otherwise set/export ABA_ROOT first" >&2; exit 1; }
source "$ABA_ROOT/scripts/include_all.sh"
cd "$ABA_ROOT" || exit 1

aba_debug "Starting: $0 $* in $PWD"

# Note, rpms required for "internal" bastion
# rpms required for "external" bastion (or laptop) are fewer.

# Notes after # in the list files are not package names.
if [ "$1" = "internal" ]; then
	rpms=$("$ABA_ROOT/scripts/rpm-list.sh" "$ABA_ROOT/templates/rpms-internal.txt") || exit 1
else
	rpms=$("$ABA_ROOT/scripts/rpm-list.sh" "$ABA_ROOT/templates/rpms-external.txt") || exit 1
fi

# On RHEL 8, `rpm -q python3` fails even after `dnf install python3`
# because the actual RPM is `python36` (or `python3.11`, etc.).
# DNF resolves the virtual provide, but rpm -q does not.
# Check for /usr/bin/python3 instead to avoid re-running dnf every time.
rpms_to_install=

for rpm in $rpms
do
	# Skip python3 RPM check if the binary already exists (RHEL 8 compat)
	[ "$rpm" = "python3" ] && [ -x /usr/bin/python3 ] && continue
	rpm -q --quiet $rpm || rpms_to_install="$rpms_to_install $rpm" 
done

if [ "$rpms_to_install" ]; then
	# PLAN is emitted by _progress_plan-* Makefile target (scripts/progress-plan.sh)
	# Use different IDs for internal vs external RPMs so the progress
	# dialog can track them separately when both run (e.g. fresh sync).
	_rpms_id="rpms_ext"
	[ "$1" = "internal" ] && _rpms_id="rpms_int"
	aba_progress "START|$_rpms_id"
	aba_info "Installing required rpm packages:$rpms_to_install (logging to .dnf-install.log). Please wait!" >&2
	if ! aba_sudo dnf install $rpms_to_install -y >> .dnf-install.log 2>&1; then
		aba_progress "FAIL|$_rpms_id"
		echo_red "Warning: an error occurred during rpm installation. See the logs at .dnf-install.log." >&2
		echo_red "If dnf cannot be used to install rpm packages, please install the following packages manually and try again!" >&2
		echo_magenta "$rpms_to_install" >&2

		exit 1
	fi
	aba_progress "DONE|$_rpms_id"
fi

exit 0
