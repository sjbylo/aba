#!/bin/bash -e
# Create a named mirror directory (same pattern as setup-cluster.sh).

[ -n "${ABA_ROOT:-}" ] || { echo "Always run aba, abatui or make commands. Otherwise set/export ABA_ROOT first" >&2; exit 1; }
source "$ABA_ROOT/scripts/include_all.sh"

aba_debug "Starting: $0 $* in $PWD"

source <(normalize-aba-conf)
verify-aba-conf || aba_abort "$_ABA_CONF_ERR"

name=

. <(process_args "$@")

[ ! "$name" ] && aba_abort "Mirror name missing! Usage: aba mirror --name <name>"

_valid_mirror_name "$name" || exit 1

[[ "$name" == "direct" || "$name" == "proxy" ]] && \
	aba_abort "'$name' is a reserved image_source value and cannot be used as a mirror directory name"

_mirror_existed=
if [ ! -d "$name" ]; then
	mkdir "$name"
	cd "$name"
	ln -fs ../templates/Makefile.mirror Makefile
	exec_cmd="make -s init"
	aba_debug "Running: $exec_cmd (new mirror dir $name)"
	$exec_cmd
else
	_mirror_existed=1
	if [ -s "$name/Makefile" ]; then
		if grep -q "Mirror Makefile" "$name/Makefile"; then
			cd "$name"
			exec_cmd="make -s init"
			aba_debug "Running: $exec_cmd (existing mirror dir $name)"
			$exec_cmd
		else
			aba_abort "Directory $name is not a valid mirror dir."
		fi
	else
		cd "$name"
		ln -fs ../templates/Makefile.mirror Makefile
		exec_cmd="make -s init"
		aba_debug "Running: $exec_cmd (empty mirror dir $name)"
		$exec_cmd
	fi
fi

if [ -s mirror.conf ]; then
	aba_info "Using existing '$name/mirror.conf'."
else
	aba_info "Creating '$name/mirror.conf'."
fi

exec_cmd="make -s mirror.conf"
aba_debug "Running: $exec_cmd"
$exec_cmd

echo
if [ "$_mirror_existed" ]; then
	aba_info "Mirror directory ready: $name"
else
	aba_info "Mirror directory created: $name"
fi
aba_info "Next steps:"
aba_info "  Install registry:  aba -d $name install"
aba_info "  Register existing: aba -d $name register --pull-secret-mirror <file> --ca-cert <file>"

exit 0
