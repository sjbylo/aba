#!/bin/bash -e
# Create a install bundle which can be used to install OpenShift in an air-gapped env.

[ -n "${ABA_ROOT:-}" ] || { echo "Always run aba, abatui or make commands. Otherwise set/export ABA_ROOT first" >&2; exit 1; }
source "$ABA_ROOT/scripts/include_all.sh"
cd "$ABA_ROOT" || exit 1

aba_debug "Starting: $0 $* in $PWD"

# save warns and continues when Docker is missing, and when the OMR image
# for another architecture is missing. A bundle has to carry every installer.
export ABA_BUNDLE_STRICT=1

# Wait for all CLI tarballs with retry-on-failure.
# run_once caches failures, so a bare --wait after a transient network error
# returns the stale error instantly.  Reset + backoff lets curl re-attempt.
_wait_for_cli_downloads() {
	aba_progress "START|bnd_cli_wait"
	local _max=3
	for (( _try=1; _try<=_max; _try++ )); do
		if "$ABA_ROOT/scripts/cli-download-all.sh" --wait >&2; then
			# Optional convenience CLIs (warn-and-continue — not required by ABA)
			cli_download_extra_clis --wait >&2
			aba_progress "DONE|bnd_cli_wait"
			return 0
		fi
		[ $_try -lt $_max ] || { aba_progress "FAIL|bnd_cli_wait"; aba_info "CLI download failed after $_max attempts." >&2; return 1; }
		aba_info "CLI download failed (attempt $_try/$_max), resetting and retrying in 30s ..." >&2
		"$ABA_ROOT/scripts/cli-download-all.sh" --reset >&2
		sleep 30
	done
}

# Host oc-mirror has already saved. Fetch CLIs and registry installers for
# mirror_arch into names that include that architecture. This host's copies
# stay where they are. The tar then keeps only the bundle architecture.
_bundle_arch_prepare() {
	[ -n "${mirror_arch:-}" ] || return 0
	[ "$mirror_arch" != "$ARCH" ] || return 0
	export ABA_CLI_ARCH=$mirror_arch
	aba_info "Downloading CLI and registry installers for $ABA_CLI_ARCH ..." >&2
	"$ABA_ROOT/scripts/cli-download-all.sh"
	cli_download_extra_clis
	_wait_for_cli_downloads
	make -s -C mirror "ABA_CLI_ARCH=$ABA_CLI_ARCH" download-quay-tarball
	make -s -C mirror "ABA_CLI_ARCH=$ABA_CLI_ARCH" download-docker-image download-omr-image
}


aba_debug "Parsing command-line arguments: $#"
while [[ $# -gt 0 ]]; do
	case "$1" in
		--out)
			bundle_dest_file=$2
			aba_debug "Argument: --out=$bundle_dest_file"
			shift 2
			;;
		--force)
			force=1
			aba_debug "Argument: --force (will delete existing files)"
			shift
			;;
		--light)
			light_bundle=1
			aba_debug "Argument: --light (exclude image-set archives)"
			shift
			;;
		--primed)
			with_clusters="clusters=1"
			aba_debug "Argument: --primed (include pre-configured configs for air-gap transfer)"
			shift
			;;
		*)
			bundle_dest_file="$1"
			aba_debug "Argument: bundle_dest_file=$bundle_dest_file"
			shift
			;;
	esac
done

aba_debug "Options: bundle_dest_file=$bundle_dest_file force=$force light_bundle=$light_bundle with_clusters=$with_clusters"

if [ ! "$bundle_dest_file" ]; then
	bundle_dest_file=/tmp
	aba_debug "Setting install bundle output destination to /tmp (default)"
fi

aba_debug "Config: aba.conf ask=$ask ASK_OVERRIDE=$ASK_OVERRIDE"

# This will have been completed beforehand, but just in case!
aba_debug "Installing required RPMs from templates/rpms-external.txt"
_ext_rpms=$("$ABA_ROOT/scripts/rpm-list.sh" "$ABA_ROOT/templates/rpms-external.txt") || exit 1
install_rpms $_ext_rpms || exit 1


aba_debug "Normalizing and verifying aba.conf"
source <(normalize-aba-conf)
verify-aba-conf || aba_abort "$_ABA_CONF_ERR"
if [ -f mirror/mirror.conf ]; then
	# shellcheck disable=SC1090
	source <(cd mirror && normalize-mirror-conf)
fi
apply_mirror_arch
aba_debug "Configuration verified: ocp_version=$ocp_version ocp_channel=$ocp_channel mirror_arch=${mirror_arch:-}"

"$ABA_ROOT/scripts/progress-plan.sh" bundle
aba_progress "START|bnd_preflight"

# Warn if release images are excluded — bundle can't install a cluster
if [ "${excl_platform:-}" ]; then
	aba_warn "Release images are excluded (excl_platform=true in aba.conf)." \
		"This bundle cannot be used to install a new cluster."
	ask "Continue without release images" || exit 1
fi

# Kick off CLI downloads early (non-blocking) so they run in parallel with oc-mirror
aba_debug "Starting CLI downloads in background (will be waited on later)"
"$ABA_ROOT/scripts/cli-download-all.sh"
cli_download_extra_clis

if [ "$bundle_dest_file" = "-" ]; then
	# Be sure the standard output of this command is ONLY tar output and nothing else!
	aba_debug "Bundle destination: stdout (streaming tar output)"
	aba_info "Creating install bundle (stdout) with:" >&2
else
	aba_debug "Bundle destination: file on disk"
	if [ -d "$bundle_dest_file" ]; then
		aba_debug "Destination is directory, appending default filename"
		bundle_dest_file="$bundle_dest_file/ocp-bundle"	# Correct the output location as it needs to be a file
	fi
	aba_info "Creating install bundle with:" >&2
	if [[ "$bundle_dest_file" == *.tar ]]; then
		: # User provided explicit .tar filename — use as-is
	else
		# Append metadata suffixes to the basename only (not directory components)
		_dir=$(dirname "$bundle_dest_file")
		_base=$(basename "$bundle_dest_file")
		[[ "$_base" != *"$ocp_version"* ]] && _base="$_base-$ocp_version"
		_ba=${mirror_arch:-$ARCH}; [[ "$_base" != *"$_ba"* ]] && _base="$_base-$_ba"
		if [ "$light_bundle" ]; then
			[[ "$_base" != *-lite* ]] && _base="$_base-lite"
		elif [ ! "${excl_platform:-}" ]; then
			[[ "$_base" != *-rel* ]] && _base="$_base-rel"
		fi
		_op_count=$(_isc_operator_count mirror/data/imageset-config.yaml)
		if [ "$_op_count" -gt 0 ] 2>/dev/null && [[ "$_base" != *op[0-9]* ]]; then
			_base="$_base-op${_op_count}"
		fi
		bundle_dest_file="$_dir/$_base.tar"
	fi
	aba_debug "Final bundle destination: $bundle_dest_file"

	# Sanity write check 
	aba_debug "Testing write permissions to $bundle_dest_file"
	! echo write test > "$bundle_dest_file.tmp" && aba_abort "Cannot write to $bundle_dest_file"
	rm -f "$bundle_dest_file.tmp"
	aba_debug "Write test successful"
fi

echo >&2
normalize-aba-conf | sed "s/^export //g" | grep -E -o "^(ocp_version|pull_secret_file|ocp_channel)=[^[:space:]]*" | sed 's/^/[ABA]   /' >&2
aba_info "Bundle output file = $bundle_dest_file" >&2
echo >&2

# User requires to clean out any existing files under mirror/data
if [ "$force" ]; then
{
	aba_debug "Force flag set - cleaning existing ABA-owned files"
	if [ -d mirror/data ]; then
		aba_debug "Cleaning ABA-owned files in mirror/data (preserving oc-mirror working-dir/)"
		aba_warn "Deleting ABA-owned files under aba/mirror/data/ (--force set)" >&2
		# A caller-owned ImageSet file stays. The archives are still removed
		# so the next save writes them again from that file.
		if aba_isc_is_user_managed; then
			aba_warn "Keeping user-managed imageset-config.yaml (--force set)" >&2
			rm -f mirror/data/mirror_*.tar mirror/data/aba-transfer*.* mirror/data/.isc-pinned
		else
			rm -f mirror/data/imageset*.yaml mirror/data/mirror_*.tar mirror/data/aba-transfer*.* mirror/data/.created mirror/data/.isc-pinned
		fi
		aba_debug "ABA-owned files removed (working-dir/ preserved)"
	else
		aba_debug "mirror/data directory doesn't exist"
	fi

	if [ -f "$bundle_dest_file" ]; then
		aba_debug "Deleting existing bundle file: $bundle_dest_file"
		aba_warn "Deleting existing bundle file: $bundle_dest_file (--force set)" >&2
		rm -f "$bundle_dest_file"
		aba_debug "Bundle file deleted"
	else
		aba_debug "No existing bundle file to delete"
	fi

	# Ensure files are refreshed 
	aba_debug "Cleaning CLI directory: $PWD/cli"
	aba_info "Deleting unwanted CLI install files under $PWD/cli ..." >&2
	###ls -1 cli/*tar.gz 2>/dev/null | grep -v -e "-$ocp_version.tar.gz" -e "oc-mirror.*.tar.gz" -e "govc_Linux" | xargs rm -f || true  # ignore any errors
	make -sC cli clean >&2
	aba_debug "CLI directory cleaned"
	##run_once -r -i "cli:install:oc-mirror"  # If we clean up files, we must *reset* the task tracker/runner

	#run_once -r -i "download_all_cli"  	   # If we clean up files, we must *reset* the task tracker/runner
	###scripts/cli-download-all.sh --reset
} >&2
else
	aba_debug "Force flag not set - checking for existing files"
fi

# Check if the repo is alreay in use, e.g. we don't want mirror.conf in the bundle
# "-f, --force" means that "aba bundle" can be run again & again and the image-set config file will be re-created every time
# If these files are generated by aba, then we just ignore them
# Detect if user mods have been made to imageset-config.yaml file
# If --force set these files will have been deleted above
aba_debug "Checking if repository is already in use"
if [ -d mirror/data ]; then
	aba_debug "mirror/data directory exists, checking for existing files"
	if aba_isc_is_user_managed mirror/data/imageset-config.yaml; then
		aba_debug "imageset-config.yaml has been modified since creation"
		# Detect if any image-set archive files exist
		ls mirror/data/mirror_*\.tar >/dev/null 2>&1 && image_set_files_exist=1
		aba_debug "Image-set archive files exist: ${image_set_files_exist:-no}"

		if [ -s mirror/data/imageset-config.yaml ] || [ -f mirror/mirror.conf ] || [ "$image_set_files_exist" ]; then
			aba_debug "Repository appears to be in use - prompting user"
			aba_warn "This repo is already in use!  Modified files exist under: mirror/data" >&2
			echo -n "         " >&2;  ls mirror/data >&2
			[ "$image_set_files_exist" ] && \
			aba_warn "Image set archive file(s) also exist." >&2
			aba_warn "Back up any required files and try again with '--force' to delete all existing files under mirror/data." \
				"Or, use a fresh ABA repo and try again!" >&2
			ask "         Files will be overwritten. Continue anyway" >&2 || exit 1
			aba_debug "User confirmed to continue with existing files"
		else
			aba_debug "No conflicting files found"
		fi
	else
		aba_debug "imageset-config.yaml not modified or doesn't exist"
	fi
else
	aba_debug "mirror/data directory doesn't exist - fresh installation"
fi

# Suppress end-of-save hints in reg-save.sh (bundle flow handles its own messaging)
export _ABA_BUNDLE_MODE=1

# This is a special case where we want to only send the tar repo contents to stdout 
# so we can do something like: aba bundle ... --out - | ssh host tar xvf - 
if [ "$bundle_dest_file" = "-" ]; then
	aba_debug "Stdout mode: streaming tar bundle to stdout"
	aba_info "Downloading binary data." >&2  # Must use stderr channel here

	aba_progress "DONE|bnd_preflight"

	aba_debug "Calling: make -s -C mirror save retry=2"
	make -s -C mirror save retry=2 >&2 	|| exit 1
	aba_debug "Mirror save completed successfully"

	aba_info "Ensuring all CLI installation files are downloaded..." >&2
	aba_debug "Waiting for all CLI tarball downloads to complete"
	_wait_for_cli_downloads || exit 1
	aba_debug "All CLI tarballs downloaded"
	_bundle_arch_prepare >&2

	aba_info "Writing install bundle (tar format) to stdout ..." >&2
	aba_progress "START|bnd_pack"
	aba_debug "Calling: make -s tar out=- $with_clusters"
	make -s tar out=- $with_clusters   # Be sure the output of this command is ONLY tar output!

	aba_debug "Stdout bundle creation complete, exiting"
	exit
fi

aba_debug "Checking if bundle file already exists: $bundle_dest_file"
if [ -s "$bundle_dest_file" ]; then
	aba_debug "Bundle file exists, prompting user for overwrite confirmation"
	aba_warn "File $bundle_dest_file already exists!" 
	ask "The file will be overwritten. Continue anyway" || exit 1
	aba_debug "User confirmed to overwrite existing bundle"
else
	aba_debug "Bundle file does not exist, proceeding"
fi


# Light bundle flag give?
if [ "$light_bundle" ]; then
	# User wants to create a *light* bundle...
	aba_debug "Creating LIGHT bundle (excluding image-set archives)"

	aba_info "Creating light bundle (image archives excluded)."

	# Create light bundle with "aba tarrepo..."
	aba_info "Pulling images ..."
	aba_progress "DONE|bnd_preflight"
	aba_debug "Calling: make -s -C mirror save retry=2"
	make -s -C mirror save retry=2				# Pull required release (and possibly operator) images.  Retry on failure.
	aba_debug "Mirror save completed"
	
	aba_info "Ensuring all CLI installation files are downloaded..."
	aba_debug "Waiting for all CLI tarball downloads to complete"
	_wait_for_cli_downloads || exit 1
	aba_debug "All CLI tarballs downloaded"
	_bundle_arch_prepare >&2
	
	rm -f "$bundle_dest_file"
	aba_progress "START|bnd_pack"
	aba_debug "Calling: make tarrepo out=$bundle_dest_file $with_clusters"
	make -s tarrepo out="$bundle_dest_file" $with_clusters			# Create install bundle containing the repo ONLY and excluding large imageset file(s).
	aba_debug "Light bundle created successfully: $bundle_dest_file"
	aba_progress "DONE|bnd_pack"
else
	# Create a full install bundle containing the repo AND the image-set archive file(s) ...
	aba_debug "Creating FULL bundle (including image-set archives)"
	
	if files_on_same_device mirror "$bundle_dest_file"; then
		aba_debug "Mirror and bundle destination are on same filesystem - disk space warning"
		_mount_point=$(df --output=target "$(dirname "$bundle_dest_file")" 2>/dev/null | tail -1)
		_free_gb=$(df --output=avail -BG "$(dirname "$bundle_dest_file")" 2>/dev/null | tail -1 | tr -d ' G')
		if [ "${_free_gb:-999}" -lt 50 ]; then
			aba_warn \
				"Bundle and mirror data are on the same filesystem (${_mount_point:-unknown})." \
				"Only ${_free_gb}G free. A full bundle duplicates the image archives," \
				"requiring roughly double the space." \
				"" \
				"To save space, use 'aba bundle --light' (excludes image archives" \
				"from the bundle — you transfer them separately)."
			ask "Continue with full bundle anyway" || exit 1
			aba_debug "User confirmed to continue with full bundle on same filesystem"
		fi
	else
		aba_debug "Mirror and bundle destination are on different filesystems - no disk space concern"
	fi

	# Create full bundle ... with "aba tar..."
	aba_info "Pulling images to disk ..."
	aba_progress "DONE|bnd_preflight"
	aba_debug "Calling: make -s -C mirror save retry=2"
	make -s -C mirror save retry=2		    		# Pull required release (and possibly operator) images.  Retry on failure.
	aba_debug "Mirror save completed"
	
	aba_info "Ensuring all CLI installation files are downloaded..."
	aba_debug "Waiting for all CLI tarball downloads to complete"
	_wait_for_cli_downloads || exit 1
	aba_debug "All CLI tarballs downloaded"
	_bundle_arch_prepare >&2

	rm -f "$bundle_dest_file"
	aba_progress "START|bnd_pack"
	aba_debug "Calling: make tar out=$bundle_dest_file $with_clusters"
	make -s tar out="$bundle_dest_file" $with_clusters	   		# Create all-in-one archive, including all files.
	aba_debug "Full bundle created successfully: $bundle_dest_file"
	aba_progress "DONE|bnd_pack"
fi

aba_debug "Bundle creation completed, exiting successfully"
exit 0
