#!/bin/bash
# Download and save the Docker registry image for air-gapped mirror installs.
#
# INTENT:    Pull the Docker registry container image and save it as a gzipped tarball.
# CALLED BY: mirror/Makefile (docker-reg-image-$ARCH.tgz target)
# CWD:       mirror/ (or any dir with ../scripts/ accessible)
# REQUIRES:  podman, include_all.sh (for try_cmd)
# ARGS:      <image> <output-file>
# PRODUCES:  <output-file> (gzipped podman-save archive), or nothing on pull failure
# SIDE EFFECTS: Pulls a container image into the local podman store
# IDEMPOTENT: Yes (overwrites output file)

[ -n "${ABA_ROOT:-}" ] || { echo "Always run aba, abatui or make commands. Otherwise set/export ABA_ROOT first" >&2; exit 1; }
source "$ABA_ROOT/scripts/include_all.sh"

image="${1:?Usage: $0 <image> <output-file>}"
output="${2:?Usage: $0 <image> <output-file>}"

aba_debug "Starting: $0 $* in $PWD"

# A bundle for another architecture must not leave that image tagged here.
if [ -n "${ABA_CLI_ARCH:-}" ]; then
	if ! try_cmd -n 3 -d 10 -D 10 -m "Pull $image ($ABA_CLI_ARCH)" -- podman_save_arch "$image" "$ABA_CLI_ARCH" "$output" gzip; then
		rm -f "$output"
		aba_abort "Could not pull $image for $ABA_CLI_ARCH."
	fi
	aba_success "Saved $image ($ABA_CLI_ARCH) to $output"
	exit 0
fi

if ! try_cmd -n 3 -d 10 -D 10 -m "Pull $image" -- podman pull "$image"; then
	aba_info "Could not pull $image. It will be pulled later when the mirror registry is installed."
	rm -f "$output"
	exit 0
fi

aba_info "Saving $image to $output ..."
if podman save "$image" | gzip > "${output}.tmp" && gzip -t "${output}.tmp"; then
	mv "${output}.tmp" "$output"
	aba_success "Saved $image to $output"
else
	rm -f "${output}.tmp" "$output"
	aba_abort "Failed to save Docker registry image (corrupted or interrupted)"
fi
