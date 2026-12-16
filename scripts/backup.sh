#!/bin/bash -e
# INTENT:      Create a tar archive (bundle) of the ABA repo for air-gap transfer
# CALLED BY:   make tarrepo, make tar, aba bundle, aba tar
# CWD:         ABA repo root
# ARGS:        [--inc] incremental backup (based on ~/.aba/.previous.backup timestamp)
#              [--repo] exclude mirror_*.tar files (light bundle — user copies them separately)
#              [file] output path (default: /tmp/aba-backup-$USER.tar; "-" for stdout)
# PRODUCES:    tar archive with .bundle marker; ISC locked for disconnected side
# SIDE EFFECTS:
#   - Saves the ImageSet and .created mtimes, then touches the ImageSet file
#     so the archive stores it as newer than .created
#   - Adds .isc-pinned to the archive when the file was already newer
#   - Puts the saved mtimes back on the source and removes the source pin
#   - Removes .aba.conf.seen so user is prompted to edit aba.conf on the disconnected side
# IDEMPOTENT:  Yes (produces same tar for same inputs; refuses to overwrite existing output)
# ENV:         None required (sources scripts/include_all.sh)
#
# Usage: backup.sh [--inc] [--repo] [file]
#                   --inc	incremental backup based on the ~/.aba/.previous.backup flag file's timestamp
#                   --repo	exclude all */mirror_*tar files from the archive due to disk space restictions.  Copy them separately, if needed.

[ -n "${ABA_ROOT:-}" ] || { echo "Always run aba, abatui or make commands. Otherwise set/export ABA_ROOT first" >&2; exit 1; }
source "$ABA_ROOT/scripts/include_all.sh"

aba_debug "Starting: $0 $* in $PWD"

dest=/tmp/aba-backup-$(whoami).tar	# Default file to write to
inc= 				# Full backup by default (not incremental) 
repo_only=			# Also include the data/mirror_*.tar files (for some use-cases it's more efficient to keep them separate) 
with_clusters=			# Include pre-configured configs (cluster dirs, mirror.conf, vmware.conf)

while echo "$1" | grep -q ^--[a-z]
do
	case "$1" in
		--repo)   repo_only=1; shift ;;
		--inc)    inc=1; shift ;;
		--primed) with_clusters=1; shift ;;
		*)        aba_abort "unknown option: $1" ;;
	esac
done

[ "$1" ] && dest="$1"

# Append .tar if it's missing from filename (ignore for stdout) 
if [ "$dest" != "-" ]; then
	[ -d $dest ] && dest=$dest/aba-backup-$(whoami).tar	# The dest needs to be a file
	echo "$dest" | grep -q \.tar$ || dest="$dest.tar"	# append .tar if needed
	# If the destination file already exists...
	[ -s $dest ] && aba_abort "File $dest already exists. Aborting!" 
fi

# Tar from the parent so every path starts with this repo's name. --transform
# rewrites that name to aba, so a tree that is not named aba still unpacks as aba/.
repo_dir=$(basename "$PWD")
cd ..  

# The ImageSet mtimes change only so the archive stores a locked file.
# EXIT puts those mtimes back, including after a successful tar.
_isc_yaml="${repo_dir}/mirror/data/imageset-config.yaml"
_isc_created="${repo_dir}/mirror/data/.created"
_isc_pin="${repo_dir}/mirror/data/.isc-pinned"
_isc_yaml_stamp=
_isc_created_stamp=
_restore_cleanup() {
	rm -f "${repo_dir}/.bundle"
	if [ -n "${_isc_yaml_stamp:-}" ] && [ -f "${_isc_yaml_stamp}" ]; then
		touch -r "${_isc_yaml_stamp}" "${_isc_yaml}"
		rm -f "${_isc_yaml_stamp}"
	fi
	if [ -n "${_isc_created_stamp:-}" ] && [ -f "${_isc_created_stamp}" ]; then
		touch -r "${_isc_created_stamp}" "${_isc_created}"
		rm -f "${_isc_created_stamp}"
	fi
	# The pin travels in the archive. The source does not keep it.
	if [ -n "${_isc_yaml_stamp:-}" ]; then
		rm -f "${_isc_pin}"
	fi
	# Restore per-dir symlinks and remove .primed markers from the SOURCE repo
	# (.primed only belongs in the tar, not in the connected-side working tree)
	local _i=0
	for _resolved in $_resolved_copies; do
		rm -f "$_resolved"
		ln -sf "${_original_targets[$_i]}" "$_resolved"
		_i=$(( _i + 1 ))
	done
	for _d in $_cluster_paths; do
		rm -f "$_d/.primed"
	done
}
trap '_restore_cleanup' EXIT

# A full backup, and the first run, stamp the cutoff at 1970-01-01 so -newer
# includes every file. An incremental run keeps the previous stamp.
# The stamp lives inside ~/.aba. Drop a leftover at the old path so it cannot
# keep an incremental bundle on the previous timestamp.
mkdir -p ~/.aba
rm -f ~/.aba.previous.backup
[ ! -f ~/.aba/.previous.backup -o ! "$inc" ] && touch -t 7001010000 ~/.aba/.previous.backup 

# Notes:
# For the bundle we prefer only install files in cli/ and nothing under ~/bin
# Remove bin in favor of cli/
###bin			\
# vmware only needed on "private" bastion
#aba/vmware.conf		\

# The .bundle marker tells aba/TUI that this repo was unpacked from a bundle archive
# and should operate in disconnected (DISCO) mode. Lifecycle:
#   1. Created here (touch) — just before building the tar
#   2. Included in the tar archive
#   3. Removed from the SOURCE repo after tar completes (see rm -f below)
#      — the source repo is NOT a bundle, only the tar archive is
#   4. Appears on the disconnected host when the user unpacks: tar xvf bundle.tar
# NEVER manually 'touch .bundle' — it only makes sense inside an unpacked bundle
# where mirror/data/ contains the saved images matching the .index/ digests.
touch "${repo_dir}/.bundle"
rm -f "${repo_dir}/.aba.conf.seen"   # Ensure user can be offered to edit this conf file again on the internal/private network


# If --primed: prep cluster dirs and build path list for find.
# Replaces symlinks with real copies (self-contained tarball) and drops a
# .primed marker in fully pre-built dirs so Make skips regeneration on disco.
_cluster_paths=""
_exclude_cluster_regcreds=""
_hv_conf_path=""
_images_conf_path=""
[ -f "${repo_dir}/images.conf" ] && _images_conf_path="${repo_dir}/images.conf"
_resolved_copies=""
_include_mirror_conf=""
# Parallel arrays: _resolved_copies has the file paths, _original_targets has
# each file's original symlink target so the EXIT trap restores it exactly.
declare -a _original_targets=()
if [ "$with_clusters" ]; then
	# Identify vmware.conf or kvm.conf at repo root (included in the tar via find)
	for _hv in vmware.conf kvm.conf; do
		[ -f "${repo_dir}/$_hv" ] && _hv_conf_path="${repo_dir}/$_hv" && break
	done

	# Include mirror/mirror.conf if no local registry was installed.
	# If .available exists, mirror.conf was used to install locally → likely wrong for disco.
	if [ -f "${repo_dir}/mirror/mirror.conf" ] && [ ! -f "${repo_dir}/mirror/.available" ]; then
		_include_mirror_conf=1
	fi

	for _cf in "${repo_dir}"/*/cluster.conf; do
		[ -f "$_cf" ] || continue
		_cdir=$(dirname "$_cf")
		[ "$(basename "$_cdir")" = "mirror" ] && continue

		[ ! -f "$_cdir/.init" ] && touch -r "$_cdir/cluster.conf" "$_cdir/.init"
		_cluster_paths+=" $_cdir"
		# The regcreds link points into this user's ~/.aba/mirror, which the bundle
		# does not carry: it would dangle on the other side. Scripts read
		# $HOME/.aba/mirror/<name> directly, and .init ships, so nothing re-creates it.
		_exclude_cluster_regcreds+=" ! ( -path $_cdir/regcreds -type l )"

		# Resolve symlinks to real copies so the tarball is self-contained.
		# Save the original target so the EXIT trap can restore it exactly
		# (mirror.conf -> mirror/mirror.conf differs from vmware.conf -> ../vmware.conf).
		for _f in vmware.conf kvm.conf mirror.conf; do
			if [ -L "$_cdir/$_f" ]; then
				_orig_target=$(readlink "$_cdir/$_f")
				if [ -e "$_cdir/$_f" ]; then
					cp --remove-destination "$(readlink -f "$_cdir/$_f")" "$_cdir/$_f"
					_resolved_copies+=" $_cdir/$_f"
					_original_targets+=("$_orig_target")
				else
					aba_debug "Dangling symlink: $_cdir/$_f -> $_orig_target (skipped)"
				fi
			fi
		done

		# Mark fully pre-built dirs: .primed tells Make to skip regeneration.
		# Cluster.conf-only dirs get NO .primed — normal generation on disco.
		if [ -f "$_cdir/install-config.yaml" ] && [ -f "$_cdir/agent-config.yaml" ]; then
			touch "$_cdir/.primed"
		fi
	done
fi

# Default: exclude mirror/mirror.conf (wrong for disco if registry installed locally).
# Cleared above when --primed AND no local registry (.available absent).
# When excluding, also exclude per-cluster mirror.conf symlinks to avoid dangling
# symlinks in the bundle (they'd point to the excluded mirror/mirror.conf).
# Exception: --primed resolves per-cluster symlinks to real copies, so they must
# NOT be excluded even when mirror/mirror.conf itself is excluded.
_exclude_mirror_conf="! -path ${repo_dir}/mirror/mirror.conf"
_exclude_cluster_mirror_conf=""
if [ "$_include_mirror_conf" ]; then
	_exclude_mirror_conf=""
elif [ ! "$with_clusters" ]; then
	_exclude_cluster_mirror_conf='! -name mirror.conf'
fi

# * matches every filename, so a bundle for this machine keeps every installer.
# arm64 archives are also named aarch64.
# cli/Makefile has no architecture in its name. A cross-arch bundle still
# needs it: registry install asks that target for the download list.
_arch_name=${ABA_CLI_ARCH:-*}
_arch_uname=$_arch_name
if [ -n "${ABA_CLI_ARCH:-}" ]; then
	_arch_uname=$(mirror_arch_uname "$ABA_CLI_ARCH") || aba_abort "ABA_CLI_ARCH=$ABA_CLI_ARCH is not amd64, arm64, ppc64le, or s390x."
fi

# All 'find expr' below are by default "and"
# shellcheck disable=SC2086
file_list=$(find				\
	"${repo_dir}/install"			\
	"${repo_dir}/aba"			\
	"${repo_dir}/aba.conf"			\
	"${repo_dir}/.bundle"			\
	"${repo_dir}/others"			\
	"${repo_dir}/scripts"			\
	"${repo_dir}/templates"			\
	"${repo_dir}/tui/v2"			\
	"${repo_dir}/Makefile"			\
	"${repo_dir}/README.md"			\
	"${repo_dir}/VERSION"			\
	"${repo_dir}/CHANGELOG.md"		\
	"${repo_dir}/LICENSE"			\
	"${repo_dir}/Troubleshooting.md"	\
	"${repo_dir}/.index"			\
	"${repo_dir}/tools"			\
	"${repo_dir}/cli"			\
	"${repo_dir}/rpms"			\
	"${repo_dir}/catalogs"			\
	"${repo_dir}/mirror"			\
	$_cluster_paths				\
	${_hv_conf_path:+"$_hv_conf_path"}	\
	${_images_conf_path:+"$_images_conf_path"}	\
								\
	\( -path "${repo_dir}/mirror/data/working-dir*" -o	\
	   -path "${repo_dir}/mirror/data/oc-mirror-workspace*" -o \
	   -path "${repo_dir}/mirror/sync" -o			\
	   -path "${repo_dir}/mirror/save" \) -prune -o		\
								\
	! -path "${repo_dir}/.git*"  					\
	! -path "${repo_dir}/cli/.init"  				\
	! -path "${repo_dir}/cli/.??*"	  				\
	! -path "${repo_dir}/mirror/.init" 	 			\
	! -path "${repo_dir}/mirror/.rpms"  				\
	! -path "${repo_dir}/mirror/.available"  			\
	! -path "${repo_dir}/mirror/.loaded" 				\
	$_exclude_mirror_conf						\
	$_exclude_cluster_mirror_conf					\
	$_exclude_cluster_regcreds					\
	! -path "${repo_dir}/mirror/mirror-registry"  			\
	! -path "${repo_dir}/mirror/execution-environment.tar"  	\
	! -path "${repo_dir}/mirror/image-archive.tar"  		\
	! -path "${repo_dir}/mirror/quay.tar"  				\
	! -path "${repo_dir}/mirror/pause.tar"  			\
	! -path "${repo_dir}/mirror/postgres.tar"  			\
	! -path "${repo_dir}/mirror/redis.tar"  			\
	! -path "${repo_dir}/mirror/regcreds"	  			\
	! -path "${repo_dir}/mirror/reg-uninstall.sh"  			\
	! -path "${repo_dir}/*/iso-agent-based*"  			\
	! -name ".install-complete"					\
	! -name ".vms-stopped"						\
	! -name ".iso-uploaded"						\
	! -name ".vms-ready"						\
	! -name ".bm-bmc-boot-done"					\
	! -name ".agent-wait-done"					\
	! -name ".bm-config-reviewed"						\
	! -name ".bm-config-asked"						\
	! -name ".preflight-done"					\
	! -name ".cli"							\
	! -name "*.content-layer-digest"				\
	! -name "*.expected-count"					\
	! -path "${repo_dir}/test/output.log" 				\
	! -path "${repo_dir}/bundles*"	 				\
	! \(								\
		\( -path "${repo_dir}/cli/*" -o				\
		   -path "${repo_dir}/mirror/quay/*" -o			\
		   -path "${repo_dir}/mirror/docker/*" -o		\
		   -path "${repo_dir}/mirror/omr/*" \)			\
		! -name "*${_arch_name}*"				\
		! -name "*${_arch_uname}*"				\
		! -name Makefile					\
		-o							\
		-name '*.rpm' ! -name "*${_arch_name}*"			\
	\)								\
								\
	\( -type f -o -type l \)				\
								\
	-newer ~/.aba/.previous.backup 				\
	-print							\
)

# Notes on the above
# See the "tar cf" command below and consider....
# Note, don't copy over any of the ".init", ".available", ".rpms" flag files etc, since these components are needed on the internal/private bastion
# Don't include/compress the 'image set' tar files since they are compressed already!
# Don't need to copy over the oc-mirror-workspace (or working-dir 'v2') dirs.  The needed yaml files for 'aba day2' are created at 'aba -d mirror load' (???).
# Don't copy over the "aba/test/output.log" since it's being written to by the test suite.  Tar may fail or stop since output.log is actively written to. 
# Added [! -path "aba/mirror/reg-uninstall.sh"] to be sure no old scripts are added. Intent is to install the registry *from* internal bastion/net.

# If we only want the repo, without the mirror tar files, then we need to filter these out of the list
[ "$repo_only" ] && file_list=$(echo "$file_list" | grep -E -v "^${repo_dir}/mirror/data/mirror_.*[0-9]{6}\.tar$") || true  # 'true' needed!

# Clean up file_list
file_list=$(echo "$file_list" | sed "s/^ *$//g")  # Just in case file_list="  " white space (is empty)

[ ! "$file_list" ] && aba_info "No new files to backup!" && exit 0
# Example: For incremental backup, there may be no new files 

# Pre-tar progress message (instructions moved to after success)
if [ "$dest" != "-" ]; then
	echo >&2
	if [ "$repo_only" ]; then
		aba_info "Creating light bundle (image archives excluded), please wait ..." >&2
	else
		aba_info "Creating install bundle, please wait (this can take several minutes) ..." >&2
	fi
fi

if [ "$inc" ]; then
	aba_info "Writing 'incremental' tar archive of repo to $dest" >&2  # Must use stderr otherwise the tar archive becomes corrupt
elif [ "$dest" = "-" ]; then
	aba_info "Writing tar file to $dest" >&2
fi

out_file_list=$(echo $file_list | cut -c-90)

# The archive must store the ImageSet file newer than .created. The disconnected
# host otherwise regenerates it from local config (which may lack ocp_upgrade_to)
# and oc-mirror load fails with "no release images found" because the new file
# does not match the tar contents.
# Snapshots keep the source mtimes. EXIT copies them back: a caller-owned file
# stays newer than .created, and an ABA-written file stays unlocked so the next
# save can regenerate it. The comparison below happens before that touch. A file
# already newer is caller-owned, so the archive also gets .isc-pinned and load
# will not unlock it. Equal mtimes are not caller-owned. find has already run,
# so a new pin is appended to the list and a stale pin is removed from the list
# before that file is deleted.
if [ -f "${_isc_yaml}" ] && [ -f "${_isc_created}" ]; then
	_isc_yaml_stamp=$(mktemp)
	_isc_created_stamp=$(mktemp)
	touch -r "${_isc_yaml}" "${_isc_yaml_stamp}"
	touch -r "${_isc_created}" "${_isc_created_stamp}"
	if [ "${_isc_yaml}" -nt "${_isc_created}" ]; then
		touch "${_isc_pin}"
		# find already ran, so a pin created here is not in the list yet.
		if ! printf '%s\n' "$file_list" | grep -qx "${_isc_pin}"; then
			file_list="${file_list}
${_isc_pin}"
		fi
	else
		# find already listed a stale pin. Drop the name before
		# deleting the file, or tar exits 2.
		file_list=$(printf '%s\n' "$file_list" | grep -vx "${_isc_pin}" || true)
		rm -f "${_isc_pin}"
	fi
	# tar reads this touched file. EXIT puts the snapshot mtimes back.
	touch "${_isc_yaml}"
fi

aba_debug "Running: 'tar cf $dest $out_file_list...' from inside $PWD"

set +e   # Needed so we can capture the return code from tar and not just exit (bash -e)
tar cf "${dest}" --transform "s,^${repo_dir},aba," $file_list
ret=$?
rm -f "${repo_dir}/.bundle"  # Also cleaned up by EXIT trap, but explicit here for clarity

if [ $ret -ne 0 ]; then
	echo >&2
	echo_red "Error: The tar command failed with return code $ret!" >&2
	echo_red "       The archive is very unlikely to be complete!  Fix the problem and try again!" >&2
	echo  >&2
	#aba_abort \
	#	"The tar command failed with return code $ret!" \
	#	"The archive is very unlikely to be complete!  Fix the problem and try again!" 

	exit $ret
fi

set -e

# If "not repo backup only" (so, if 'inc' or 'tar'), then always update timestamp file so that future inc backups will not backup everything.
# If using 'repo only, then you always want the whole repo to be backed up (so no need to use the timestamp file).
# NOTE: ONLY INC BACKUPS USE THIS FILE!!! See above. 
# Upon success, make a note of the time FIXME: Remove the 'inc' feature
touch ~/.aba/.previous.backup

if [ "$dest" != "-" ]; then
	_sz=$(du -sh "$dest" 2>/dev/null | awk '{print $1}') || _sz=""
	echo >&2
	aba_success "Bundle written: ${dest}${_sz:+ ($_sz)}" >&2
	echo >&2

	if [ "$repo_only" ]; then
		aba_info "Next steps — transfer TWO things to your disconnected bastion:" >&2
		echo >&2
		aba_info "  1. The bundle:   $(basename $dest)" >&2
		aba_info "  2. The archives: mirror/data/mirror_*.tar" >&2
		echo >&2
		aba_info "  On the disconnected bastion:" >&2
		aba_info "    tar xf $(basename $dest)" >&2
		aba_info "    mv mirror_*.tar aba/mirror/data/" >&2
		aba_info "    cd aba && ./install && aba (or abatui)" >&2
	else
		aba_info "Next steps — transfer to your disconnected bastion:" >&2
		echo >&2
		aba_info "  1. Copy: $(basename $dest)" >&2
		echo >&2
		aba_info "  On the disconnected bastion:" >&2
		aba_info "    tar xf $(basename $dest)" >&2
		aba_info "    cd aba && ./install && aba (or abatui)" >&2
	fi
	echo >&2
else
	aba_success "Install bundle streamed successfully to stdout!" >&2
fi

