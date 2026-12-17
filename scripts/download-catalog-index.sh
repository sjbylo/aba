#!/bin/bash
# download-catalog-index.sh -- Extract operator catalog index from a container image
#
# INTENT:    Pull an operator catalog image from registry.redhat.io, extract its
#            File-Based Catalog (FBC) metadata, and produce a sorted index of all
#            operators with their default channels. The content-layer digest decides
#            whether this download runs again. oc-mirror resolves the catalog tag.
# CALLED BY: download-catalogs-start.sh via run_once (never directly by user)
# CWD:       ABA repo root
# REQUIRES:  podman, jq, curl, skopeo; container auth (via create-containers-auth.sh);
#            internet access to registry.redhat.io
# ARGS:      <catalog_name> <version_short>
#            catalog_name:   redhat-operator | certified-operator | community-operator
#            version_short:  e.g. "4.21" (major.minor only)
# PRODUCES:
#   .index/{catalog}-index-v{ver}                        Sorted operator index (3-column TSV)
#   .index/{catalog}-deps-v{ver}                         Direct olm.package.required edges
#   .index/.{catalog}-index-v{ver}.expected-count        Expected operator count
#   .index/.{catalog}-index-v{ver}.content-layer-digest  Content layer digest for change detection
#   mirror/imageset-config-{catalog}-catalog-v{ver}.yaml Helper YAML for reference
# SIDE EFFECTS: Catalog image remains cached in podman storage (pull cache for future runs).
#               Sweeps stale temp dirs (.aba-catalog-*, render-*) older than 24h at startup.
#               Sweeps aba-catalog-* containers whose owner pid is no longer running.
#               A container whose pid is still alive is left alone, so one parallel
#               download cannot unmount another's copy.
# IDEMPOTENT: Yes — checks content layer digest before downloading. If the remote
#             catalog data layer hasn't changed, the local index exists, and the
#             dependency file exists, exits 0 immediately (~2s probe vs ~15s full
#             download). A missing dependency file is extracted once. If that pull
#             fails, the existing index is kept.
#             Uses atomic rename (.downloading -> final) so consumers never see partial data.
#
# INDEX FORMAT (whitespace-separated, not padded):
#   <package_name> <display_name_or_dash> <default_channel>
#
# Consumers:
#   awk '{print $1, $NF}'  => name (first) and channel (last)
#   grep "^$op "           => match by operator name prefix
#
# STEPS:
#   1. Verify connectivity to registry.redhat.io
#   2. Pull catalog image (permissive signature policy for unsigned catalogs)
#   3. Run container, extract /configs directory
#   4. Parse FBC data: JSON (package.json/catalog.json/index.json) or YAML
#   5. Sort and write to temp file, validate, atomic rename to final location
#   6. Record expected operator count
#   7. Generate helper YAML for reference

# Owner pid is the trailing number on aba-catalog-<catalog>-v<minor>-<pid>
# and the same name with -retry. Every parallel download sweeps at startup.
# A live pid means another script is still extracting; deleting that container
# unmounts the copy. Pid 0 is rejected: kill -0 0 signals this process group
# and would look alive. A reused pid can keep a stale container until that
# process exits; that is rarer than deleting a live extract.
_catalog_container_owner_pid() {
	local name="$1" pid
	pid="${name##*-}"
	if [ "$pid" = "retry" ]; then
		name="${name%-retry}"
		pid="${name##*-}"
	fi
	if [[ "$pid" =~ ^[1-9][0-9]*$ ]]; then
		printf '%s\n' "$pid"
		return 0
	fi
	return 1
}

# True when the container name belongs to a process that is still running.
_catalog_container_in_use() {
	local pid
	pid=$(_catalog_container_owner_pid "$1") || return 1
	kill -0 "$pid" 2>/dev/null
}

# Tests source this file to call the checks above. Do not extract a catalog.
[ "${BASH_SOURCE[0]}" != "$0" ] && return 0

[ -n "${ABA_ROOT:-}" ] || { echo "Always run aba, abatui or make commands. Otherwise set/export ABA_ROOT first" >&2; exit 1; }
source "$ABA_ROOT/scripts/include_all.sh"
cd "$ABA_ROOT" || exit 1
aba_debug "Starting: $0 $* in $PWD"

# Parse required parameters
catalog_name="${1:?Usage: $0 <catalog_name> <version_short>}"
ocp_ver_major="${2:?Usage: $0 <catalog_name> <version_short>}"

aba_debug "Catalog: $catalog_name, version: $ocp_ver_major"

# Prepare container auth — regcreds_dir must be set so create-containers-auth.sh
# merges mirror credentials into ~/.docker/config.json (not overwrites with Red Hat-only)
# Skip in CI where podman login has already been done (e.g. GH Action)
if [[ -z "${_ABA_SKIP_AUTH:-}" ]]; then
	export regcreds_dir=$HOME/.aba/mirror/mirror
	aba_debug "Creating container auth file (regcreds_dir=$regcreds_dir)"
	"$ABA_ROOT/scripts/create-containers-auth.sh" >/dev/null || exit 1
fi

# Setup paths - must be run from aba root directory.
# .index/ is an empty directory in the repo. Do not create it here.
index_file="$ABA_ROOT/.index/${catalog_name}-index-v${ocp_ver_major}"
tmp_file="$ABA_ROOT/.index/.${catalog_name}-index-v${ocp_ver_major}.downloading"
# One direct edge per line. Empty means this catalog required nothing.
# Missing means it has not been parsed since dependencies were recorded.
deps_file="$ABA_ROOT/.index/${catalog_name}-deps-v${ocp_ver_major}"
deps_tmp="$ABA_ROOT/.index/.${catalog_name}-deps-v${ocp_ver_major}.downloading"

yaml_file="mirror/imageset-config-${catalog_name}-catalog-v${ocp_ver_major}.yaml"

aba_debug "Index file: $index_file"
aba_debug "YAML file: $yaml_file"

# Generate the helper YAML from the index file
_generate_yaml() {
	[ -s "$index_file" ] || return 0
	awk '{print $1,$NF}' "$index_file" | while read op_name op_default_channel; do
		echo "    - name: $op_name"
		echo "      channels:"
		echo "      - name: \"$op_default_channel\""
	done > "$yaml_file"
}

# Cleanup on exit (catches signals, errors, aba_abort, TUI close — not just INT/TERM)
_cleanup() {
	[ -n "${container_name:-}" ] && podman rm -f "$container_name" >/dev/null 2>&1 || true
	[ -d "${tmp_dir:-}" ] && rm -rf "$tmp_dir"
	rm -f "${tmp_file:-}" "${deps_tmp:-}"
}
trap _cleanup EXIT

# The distribution names the registry. OpenShift is registry.redhat.io.
# A catalog this distribution does not ship leaves the URL empty. Curling
# that used to report "Cannot access " / "Could not resolve host: v2".
catalog_url="$(dist_catalog_ref "$catalog_name" "$ocp_ver_major" || true)"
if [ -z "$catalog_url" ]; then
	aba_abort "No $(dist_display) catalog image for $catalog_name $ocp_ver_major"
fi
_cat_host="${catalog_url%%/*}"
aba_debug "Checking connectivity to $_cat_host"
_reg_err=""
if ! _reg_err=$(curl --connect-timeout 15 --retry 8 -IL "http://${_cat_host}/v2" 2>&1 >/dev/null); then
	aba_debug "$_cat_host check failed: $_reg_err"
	aba_abort "Cannot access $_cat_host - check internet connection"
fi

# Verify prerequisites
if ! command -v podman >/dev/null 2>&1; then
	aba_abort "podman is required but not installed"
fi
if ! command -v jq >/dev/null 2>&1; then
	aba_abort "jq is required but not installed"
fi

remote_ref="docker://${catalog_url}"
content_layer_file="$ABA_ROOT/.index/.${catalog_name}-index-v${ocp_ver_major}.content-layer-digest"

# Resolve manifest list → arch-specific manifest → extract content layer digest.
# FBC catalog images have a stable 5-layer structure: layers[0-3] are shared base
# infrastructure, layers[-1] is the only catalog-specific layer (contains /configs).
# Same content = same SHA-256 digest, even if the base image is rebuilt for security.
_get_content_layer_digest() {
	local _ref="$1"

	# Resolve manifest list to host architecture ($ARCH set by include_all.sh)
	local _arch_digest _manifest _layer_count
	_arch_digest=$(skopeo inspect --retry-times 2 $opt_skopeo_retry_delay --raw "$_ref" 2>/dev/null | \
		jq -r '.manifests[]? | select(.platform.architecture=="'"${ARCH:-amd64}"'") | .digest')

	if [[ -z "$_arch_digest" ]]; then
		# Not a manifest list (single-arch image) — get layers directly
		_manifest=$(skopeo inspect --retry-times 2 $opt_skopeo_retry_delay --raw "$_ref" 2>/dev/null)
		_layer_count=$(echo "$_manifest" | jq '.layers | length' 2>/dev/null)
		if [[ "${_layer_count:-0}" -ge 4 ]]; then
			echo "$_manifest" | jq -r '.layers[-1].digest'
			return 0
		fi
		return 1
	fi

	# Get arch-specific manifest
	local _base_ref="${_ref%:*}"                    # strip :tag → registry/repo
	_manifest=$(skopeo inspect --retry-times 2 $opt_skopeo_retry_delay --raw "${_base_ref}@${_arch_digest}" 2>/dev/null)
	_layer_count=$(echo "$_manifest" | jq '.layers | length' 2>/dev/null)
	if [[ -z "$_layer_count" ]] || [[ "$_layer_count" -lt 4 ]]; then
		return 1
	fi
	echo "$_manifest" | jq -r '.layers[-1].digest'
}

# DESIGN: Why skopeo content-layer probe instead of podman layer caching?
#
# Podman has layer caching: if we kept the image on disk, `podman pull` would only
# download changed layers. But even with a fully-cached pull, the full pipeline
# (pull + create + cp + parse) still takes ~8-13s because podman must fetch the
# remote manifest, diff every layer, create a container, and extract /configs.
# Podman also can't distinguish "base image rebuilt for CVE" from "catalog data
# actually changed" — both produce a new image digest, forcing a re-extract+parse
# even when the operator list is identical.
#
# The skopeo probe checks only the content layer digest (~1s metadata fetch).
# If the FBC data layer hasn't changed, we skip pull, create, extract, AND parse.
# When it HAS changed, we fall through to the full download — same as before.
#
# Images are kept cached after extraction: this makes subsequent pulls fast (delta
# download) and — critically — prevents "layer not known" corruption when a pull
# is interrupted (the intact cached layers prevent orphaned blobs from accumulating).
#
# Net effect: repeat runs go from ~15s to ~1s per catalog (3 catalogs = ~3s vs ~45s).

# Sweep containers left by interrupted runs. Must run before the fast-path
# exit so a cached catalog still cleans up. Skip a live owner: a fast-path
# run used to delete the container another version was copying from.
podman ps -a --format '{{.Names}}' | grep '^aba-catalog-' | while read -r _stale; do
	if _catalog_container_in_use "$_stale"; then
		aba_debug "Leaving live catalog container $_stale"
		continue
	fi
	podman rm -f "$_stale" >/dev/null 2>&1
done
find "$ABA_TMP" -maxdepth 1 \( -name 'catalog-*' -o -name 'list-ops-*' -o -name 'render-registry-*' -o -name 'render-unpack-*' \) -mmin +1440 -exec rm -rf {} + 2>/dev/null || true

# Fast-path: if local index exists and remote content layer hasn't changed, skip download.
# Probe is ~2s (metadata only) vs ~15s for full podman pull + extract.
# A current index with no dependency file must be extracted once. Skipping here
# would leave that file missing until the catalog itself changed. The pull is
# only a backfill when the digest already matches: if it fails, keep the index.
# A host that cannot be probed still takes the normal download path.
_deps_backfill=0
if [[ -s "$index_file" && -f "$content_layer_file" ]]; then
	_stored_cld=$(< "$content_layer_file")
	_remote_cld=$(_get_content_layer_digest "$remote_ref") || _remote_cld=""
	if [[ -n "$_remote_cld" && "$_remote_cld" == "$_stored_cld" ]]; then
		if [[ -f "$deps_file" ]]; then
			aba_debug "Content layer unchanged for $catalog_name v$ocp_ver_major — skipping download"
			exit 0
		fi
		_deps_backfill=1
		aba_debug "Content layer unchanged for $catalog_name v$ocp_ver_major but dependencies are not recorded — extracting"
	else
		aba_debug "Content layer changed or probe failed — proceeding with download"
	fi
fi

container_name="aba-catalog-${catalog_name}-v${ocp_ver_major}-$$"
tmp_dir=$(mktemp -d "$ABA_TMP/catalog-XXXXXX")

aba_debug "catalog_url=$catalog_url"
aba_debug "container_name=$container_name"
aba_debug "tmp_dir=$tmp_dir"

# Pull the catalog image
# Some catalog images (certified, community) may be signed with keys not in
# the local trust store. Use a permissive signature policy for the pull since
# we only read catalog metadata from the image.
_sig_policy="$tmp_dir/policy.json"
echo '{"default":[{"type":"insecureAcceptAnything"}]}' > "$_sig_policy"

if ! try_cmd -n 3 -d 10 -D 5 -m "Pull catalog image: $catalog_url" -- \
	podman pull --signature-policy="$_sig_policy" -q "$catalog_url"; then
	# The index is already current. Do not fail the download just because
	# this host cannot reach the registry to record requirements.
	if [ "$_deps_backfill" -eq 1 ] && [ -s "$index_file" ]; then
		aba_warn "Could not record operator dependencies for $catalog_name v$ocp_ver_major. The catalog index was kept."
		exit 0
	fi
	aba_abort "Failed to pull catalog image: $catalog_url"
fi

# Run container and extract /configs (retry once on transient Podman errors)
# "no such container" errors are typically caused by BoltDB race conditions
# when many parallel download-catalog-index.sh processes all do podman create/cp
# simultaneously. Serializing the critical section with flock prevents this.
_podman_lock="/tmp/.aba-podman-catalog.lock"

# _configs_has_content: return 0 if $tmp_dir/configs has at least one regular file.
# Directory stubs alone are NOT enough — on podman 5.8.2, `podman cp` can exit 0
# with operator dirs present but empty (no package.json/catalog.json). That passed
# the old "has subdirs" check and failed later as "parser produced empty index".
_configs_has_content() {
	[[ -d "$tmp_dir/configs" ]] || return 1
	# Stop at first file — catalogs have hundreds of FBC files when healthy.
	[[ -n "$(find "$tmp_dir/configs" -type f -print -quit 2>/dev/null)" ]]
}

# _copy_configs: prefer rootless-safe mount+cp -a; fall back to podman cp.
# `podman mount` in rootless mode requires `podman unshare`. Mount+cp avoids the
# intermittent empty-stub copies seen with `podman cp` on pool hosts (5.8.2).
_copy_configs() {
	local _cname="$1"
	rm -rf "$tmp_dir/configs"
	mkdir -p "$tmp_dir/configs"

	# Preferred path: mount the container graph and copy from the host filesystem.
	if podman unshare bash -c "
		m=\$(podman mount '$_cname') || exit 1
		cp -a \"\$m/configs/.\" '$tmp_dir/configs/'
		_rc=\$?
		podman umount '$_cname' >/dev/null 2>&1 || true
		exit \$_rc
	" 2>"$_err_file"; then
		echo "mount"
		return 0
	fi

	# Fallback: classic podman cp (works when unshare/mount unavailable)
	echo "podman unshare/mount failed — falling back to podman cp" >&2
	rm -rf "$tmp_dir/configs"
	if podman cp "$_cname:/configs" "$tmp_dir/configs" 2>>"$_err_file"; then
		echo "cp"
		return 0
	fi
	return 1
}

# _dump_diagnostics: capture state for RCA when extract produces empty /configs
_dump_diagnostics() {
	local _cname="$1" _diag_file="$tmp_dir/.diagnostics"
	{
		echo "=== DIAGNOSTIC: empty /configs after extract ==="
		echo "catalog=$catalog_name version=$ocp_ver_major container=$_cname"
		echo "timestamp=$(date -Iseconds)"
		echo "podman_version=$(podman --version 2>&1)"
		echo "--- ls -la $tmp_dir/configs ---"
		ls -la "$tmp_dir/configs" 2>&1 || echo "(directory missing)"
		echo "--- find -type f (first 10) ---"
		find "$tmp_dir/configs" -type f 2>/dev/null | head -10 || echo "(no files)"
		echo "--- find -type d maxdepth 2 (first 15) ---"
		find "$tmp_dir/configs" -maxdepth 2 -type d 2>/dev/null | head -15 || echo "(no dirs)"
		echo "--- podman inspect container mount ---"
		podman inspect --format '{{.GraphDriver.Data.MergedDir}}' "$_cname" 2>&1 || echo "(inspect failed)"
		echo "--- container /configs listing (via podman exec) ---"
		podman start "$_cname" >/dev/null 2>&1
		podman exec "$_cname" ls -la /configs 2>&1 || echo "(exec failed)"
		podman exec "$_cname" find /configs -maxdepth 2 -type f 2>&1 | head -20 || echo "(find failed)"
		podman stop "$_cname" >/dev/null 2>&1
		echo "--- disk space ---"
		df -h "$tmp_dir" 2>&1
		echo "=== END DIAGNOSTIC ==="
	} > "$_diag_file" 2>&1
	# Append to stderr log so run_once captures it
	cat "$_diag_file" >&2
}

_extract_catalog() {
	local _cname="$1"
	# Serialize create+copy+rm — podman's BoltDB can't handle many concurrent writers.
	# Multiple download-catalog-index.sh processes run in parallel (one per catalog
	# per OCP version); without serialization, concurrent create/copy causes
	# "no container with ID ... found in database" errors.
	local _err_file="$tmp_dir/.extract-err"
	(
		flock -w 120 9 || { echo "flock timeout" > "$_err_file"; exit 1; }
		podman rm -f "$_cname" >/dev/null 2>&1 || true
		if ! podman create -q --name "$_cname" "$catalog_url" >/dev/null 2>"$_err_file"; then
			exit 1
		fi
		_method=""
		if ! _method=$(_copy_configs "$_cname"); then
			exit 1
		fi
		# Validate: extract can exit 0 with empty dir stubs (no FBC files).
		# Observed on podman 5.8.2 in E2E — retry on the same container once.
		if ! _configs_has_content; then
			echo "extract ($_method) returned empty /configs (no regular files) — retrying" > "$_err_file"
			cat "$_err_file" >&2
			sleep 1
			if ! _method=$(_copy_configs "$_cname"); then
				exit 1
			fi
			if ! _configs_has_content; then
				echo "extract still empty after retry on same container (method=$_method)" >> "$_err_file"
				cat "$_err_file" >&2
				_dump_diagnostics "$_cname"
				exit 1
			fi
			echo "extract retry succeeded (method=$_method)" >&2
		fi
		podman rm -f "$_cname" >/dev/null 2>&1 || true
	) 9>"$_podman_lock"
	local _rc=$?
	if [[ $_rc -ne 0 && -s "$_err_file" ]]; then
		cat "$_err_file"
	fi
	rm -f "$_err_file"
	return $_rc
}

aba_info "Extracting catalog data for $catalog_name v$ocp_ver_major..."
_extract_err=""
if ! _extract_err=$(_extract_catalog "$container_name"); then
	aba_warn "Extraction failed (retrying with fresh container): $_extract_err"
	podman rm -f "$container_name" >/dev/null 2>&1 || true
	rm -rf "$tmp_dir/configs"
	sleep 2
	container_name="aba-catalog-${catalog_name}-v${ocp_ver_major}-$$-retry"
	if ! _extract_err=$(_extract_catalog "$container_name"); then
		aba_abort "Failed to extract /configs from catalog container (after retry)" "$_extract_err"
	fi
fi
container_name=""

# Extract operator data from FBC (File-Based Catalog)
# Each operator directory under /configs can use one of several formats:
#   - Split JSON:  package.json + channels.json + bundles.json
#   - Single JSON: catalog.json or index.json
#   - Single YAML: catalog.yaml
#   - Mixed:       index.json + bundle-*.json
aba_info "Parsing catalog data..."

source "$ABA_ROOT/scripts/catalog-extract-functions.sh"

_skipped_file="$tmp_dir/.skipped-dirs"
> "$_skipped_file"

_extract_catalog_dir "$tmp_dir/configs" "$tmp_file" "$_skipped_file" "$deps_tmp"

# Record expected operator count (exclude internal metadata dirs starting with _)
expected_count_file="$ABA_ROOT/.index/.${catalog_name}-index-v${ocp_ver_major}.expected-count"
find "$tmp_dir/configs" -mindepth 1 -maxdepth 1 -type d -not -name '_*' 2>/dev/null | wc -l > "$expected_count_file"

if [ ! -s "$tmp_file" ]; then
	# Parser produced empty output despite non-empty /configs — dump sample for RCA
	{
		echo "=== DIAGNOSTIC: parser produced empty index ==="
		echo "catalog=$catalog_name version=$ocp_ver_major"
		echo "pid=$$ ppid=$PPID tmp_file=$tmp_file"
		echo "configs_dir=$tmp_dir/configs"
		_fc=$(find "$tmp_dir/configs" -type f 2>/dev/null | wc -l)
		echo "configs_file_count=$_fc"
		echo "--- configs top-level dirs (first 10) ---"
		find "$tmp_dir/configs" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | head -10
		echo "--- sample dir contents ---"
		_sample_dir=$(find "$tmp_dir/configs" -mindepth 1 -maxdepth 1 -type d -not -name '_*' 2>/dev/null | head -1)
		if [[ -n "$_sample_dir" ]]; then
			echo "sample: $_sample_dir"
			ls -la "$_sample_dir" 2>&1
			# Do not stop at 20 lines — catalogs-wait used to hide catalog.json this way
			find "$_sample_dir" -type f 2>/dev/null | head -30
		else
			echo "(no non-underscore dirs found)"
		fi
		echo "--- catalog-extract-functions.sh loaded: $(type -t _extract_catalog_dir 2>/dev/null || echo 'NOT LOADED') ---"
		# run_once history for this catalog:ver — catches double-STARTED / SKIP_RUNNING
		_ro_id="catalog:${ocp_ver_major}:${catalog_name}"
		_ro_dir="${RUN_ONCE_DIR:-$HOME/.aba/runner}/$_ro_id"
		echo "--- run_once history ($_ro_id) ---"
		if [[ -f "$_ro_dir/history" ]]; then
			tail -30 "$_ro_dir/history"
		else
			echo "(no history at $_ro_dir/history)"
		fi
		echo "--- run_once pid/lock/exit ---"
		for _f in pid lock exit; do
			if [[ -e "$_ro_dir/$_f" ]]; then
				echo "$_f=$(cat "$_ro_dir/$_f" 2>/dev/null | tr '\n' ' ')"
			else
				echo "$_f=(missing)"
			fi
		done
		echo "=== END DIAGNOSTIC ==="
	} >&2
	aba_abort "Catalog extraction produced empty index for $catalog_name v$ocp_ver_major"
fi

# Per-line syntax validation (see _index_syntax_bad_lines). Quoted channel/name fails.
bad_lines=$(_index_syntax_bad_lines "$tmp_file" | wc -l)
if [ "$bad_lines" -gt 0 ]; then
	aba_warn "Syntax check failed: $bad_lines malformed line(s) in $catalog_name v$ocp_ver_major:"
	_index_syntax_bad_lines "$tmp_file" | head -5 >&2
	aba_abort "Catalog index for $catalog_name v$ocp_ver_major failed syntax validation"
fi

missing_dn=$(_index_missing_display_lines "$tmp_file" | wc -l)
if [ "$missing_dn" -gt 0 ]; then
	aba_warn "$catalog_name v$ocp_ver_major: $missing_dn operator(s) with missing display name:"
	_index_missing_display_lines "$tmp_file" | awk '{print "  " $1}' >&2
	aba_abort "Catalog index for $catalog_name v$ocp_ver_major has missing display names — extractor bug"
fi

skipped_count=0
[ -s "$_skipped_file" ] && skipped_count=$(wc -l < "$_skipped_file")
op_count=$(wc -l < "$tmp_file")
expected_count=$(< "$expected_count_file")
if [ "$skipped_count" -gt 0 ] || [ "$op_count" -ne "$expected_count" ]; then
	if [ "$skipped_count" -gt 0 ]; then
		aba_warn "Skipped directories (no olm.package found):"
		sed 's/^/  /' "$_skipped_file" >&2
	fi
	aba_abort "Catalog extraction incomplete for $catalog_name v$ocp_ver_major: ${op_count}/${expected_count} operators"
fi

# Cleanup temp dir
rm -rf "$tmp_dir"

# Atomic rename: consumers never see a partial file.
# Publish dependencies only after the index validates. An empty file is
# success: this catalog required nothing, and a later run must not pull again.
mv "$tmp_file" "$index_file"
if [ -f "$deps_tmp" ]; then
	mv "$deps_tmp" "$deps_file"
else
	: > "$deps_file"
fi

aba_success "Extracted $catalog_name index v$ocp_ver_major ($op_count operators)"

# Save content layer digest for future change detection (fast-path early exit)
_new_cld=$(_get_content_layer_digest "$remote_ref") || _new_cld=""
if [[ -n "$_new_cld" ]]; then
	echo "$_new_cld" > "$content_layer_file"
	aba_debug "Saved content layer digest: $_new_cld"
fi

_generate_yaml
aba_info "Generated $yaml_file for reference"

exit 0
