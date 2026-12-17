#!/bin/bash -e
# refresh-catalog-indexes.sh -- Download fresh operator catalog indexes and
# update the shipped copies in catalogs/.
#
# INTENT:    Keep catalogs/ (committed to git) reasonably fresh so the TUI
#            has instant operator browsing on a fresh clone.
# CALLED BY: Developer (manually or via CI), never by ABA runtime.
# CWD:       ABA repo root
# REQUIRES:  podman, jq, curl; container auth for registry.redhat.io
# PRODUCES:  catalogs/{catalog}-index-v{ver} for each supported OCP version
# SIDE EFFECTS: Catalog images remain in podman graph storage (cache for future runs).
# IDEMPOTENT: Yes (re-running overwrites catalogs/ with fresh data)
#
# Usage:
#   tools/refresh-catalog-indexes.sh [--detect] [--commit]
#     --detect   print the version list and exit (no download)
#     --commit   git add + commit + push the updated catalogs/
#
# Workflow:
#   On 'dev': run during release prep to refresh catalogs before tagging
#   On 'main': run periodically (cron or manual) to keep shipped catalogs fresh
#   Release tags are immutable -- never force-move them for catalog updates.

cd "$(dirname "$0")/.."
export ABA_ROOT="$PWD"
source "$ABA_ROOT/scripts/include_all.sh"

CATALOGS_DIR="catalogs"
INDEX_DIR=".index"
CATALOGS=(redhat-operator certified-operator community-operator)
MIN_OPERATORS=50
MIN_OPERATORS_PRERELEASE=10
DEPTH=6

do_commit=false
do_force=false
do_yes=false
do_detect=false

while [[ $# -gt 0 ]]; do
	case "$1" in
		--commit) do_commit=true; shift ;;
		--force)  do_force=true; shift ;;
		-y|--yes) do_yes=true; shift ;;
		--detect) do_detect=true; shift ;;
		-h|--help)
			echo "Usage: $0 [--detect] [--force] [-y] [--commit]"
			echo "  --detect   print ga=, pre=, and versions= lines, then exit"
			echo "  --force    bypass drift-check safety gate"
			echo "  -y|--yes   skip confirmation prompts"
			echo "  --commit   git add + commit + push updated catalogs/"
			echo "Covers the latest ${DEPTH} GA minor versions from the stable channel"
			echo "plus any pre-release catalogs for the immediate next minor."
			echo "At a .0 minor the walk steps to the previous major's tip (5.0 → 4.22)."
			exit 0
			;;
		*) echo "Unknown option: $1" >&2; exit 1 ;;
	esac
done

# Build version list using ABA's Cincinnati graph functions.
# Start minor = fetch_latest_version (includes next-major GA peek when CDN
# lags) → _ver_minor. Walk back with _channel_prev_minor (5.0 → 4.22).
detect_versions() {
	local versions=()
	local tip minor
	tip=$(fetch_latest_version "stable") || tip=
	minor=$(_ver_minor "$tip")
	[[ -n "$minor" ]] || { echo "ERROR: cannot determine latest OCP minor" >&2; return 1; }

	local i
	for (( i = 0; i < DEPTH; i++ )); do
		[[ -n "$minor" ]] || break
		# Only include if the stable channel has at least one GA release
		if fetch_all_versions "stable" "$minor" | grep -qE '^[0-9]+\.[0-9]+\.[0-9]+$' 2>/dev/null; then
			versions+=("$minor")
		fi
		minor=$(_channel_prev_minor "stable" "$minor")
	done

	# Return in ascending order
	printf '%s\n' "${versions[@]}" | sort -V
}

# Detect pre-release catalog versions by probing the registry for tags
# beyond the latest GA minor (_next_minor and _next_major from include_all).
detect_prerelease_versions() {
	local latest_ga="$1"
	local prerelease=()

	# Candidates from core: _next_minor (5.0→5.1) and _next_major (4.22→5.0)
	local next next_major candidate probe_ref
	next=$(_next_minor "$latest_ga")
	next_major=$(_next_major "$latest_ga")

	for candidate in "$next" "$next_major"; do
		[[ -n "$candidate" ]] || continue
		# Skip if already GA (covered by detect_versions)
		if fetch_all_versions "stable" "$candidate" 2>/dev/null | grep -qE '^[0-9]+\.[0-9]+\.[0-9]+$'; then
			continue
		fi
		# Probe the registry: does the catalog tag exist?
		probe_ref="docker://registry.redhat.io/redhat/redhat-operator-index:v${candidate}"
		if skopeo inspect --retry-times 3 $opt_skopeo_retry_delay --raw "$probe_ref" &>/dev/null; then
			prerelease+=("$candidate")
		fi
	done

	printf '%s\n' "${prerelease[@]}"
}

echo "=== Detecting supported OCP versions (last ${DEPTH} GA minors + pre-release) ==="
mapfile -t VERSIONS < <(detect_versions)

if [[ ${#VERSIONS[@]} -eq 0 ]]; then
	echo "ERROR: Could not detect any OCP versions" >&2
	exit 1
fi

echo "Found GA versions: ${VERSIONS[*]}"
_ga=("${VERSIONS[@]}")

# Detect pre-release versions (immediate next minor beyond latest GA)
latest_ga="${VERSIONS[-1]}"
mapfile -t PRERELEASE_VERSIONS < <(detect_prerelease_versions "$latest_ga")
declare -A IS_PRERELEASE

# mapfile on empty output produces ("") not () — check for real content
_has_prerelease=false
_pre=()
for _pv in "${PRERELEASE_VERSIONS[@]}"; do
	[[ -n "$_pv" ]] || continue
	_has_prerelease=true
	_pre+=("$_pv")
	VERSIONS+=("$_pv")
	IS_PRERELEASE["$_pv"]=1
done

if [[ "$_has_prerelease" == "true" ]]; then
	echo "Found pre-release: ${_pre[*]}"
else
	echo "No pre-release catalogs detected"
fi

# CI and the canary read these lines. One walker, so 5.0 is not a dead end.
if [[ "$do_detect" == true ]]; then
	echo "ga=${_ga[*]}"
	echo "pre=${_pre[*]}"
	echo "versions=${VERSIONS[*]}"
	exit 0
fi

echo ""

mkdir -p "$CATALOGS_DIR" "$INDEX_DIR"

# Phase 1a: Parallel content-layer check to find which catalogs need re-downloading.
# Instead of comparing the whole image digest (which changes on base-image security
# rebuilds), we compare the catalog content layer digest. FBC catalog images have a
# stable 5-layer structure where layers[-1] is the only catalog-specific layer
# (containing /configs + /tmp/cache). Layers 0-3 are shared base infrastructure.
# Same content = same SHA-256 layer digest, regardless of base image changes.
MAX_PARALLEL=4
NEEDS_DOWNLOAD_DIR=$(mktemp -d "$ABA_TMP/catalog-refresh-XXXXXX")
trap "rm -rf '$NEEDS_DOWNLOAD_DIR'" EXIT

echo "=== Phase 1: Checking for upstream content changes (${MAX_PARALLEL} parallel) ==="
skipped=0
running=0

# Resolve manifest list → arch-specific manifest → extract content layer digest.
# Returns the digest of layers[-1] (the catalog-specific FBC data + cache layer).
# Verified: layers[-2] is shared base infrastructure across all catalog types;
# layers[-1] is the only layer unique per catalog (contains /configs + /tmp/cache).
_get_content_layer_digest() {
	local remote_ref="$1"

	# Resolve manifest list to amd64 architecture
	local arch_digest
	arch_digest=$(skopeo inspect --retry-times 3 $opt_skopeo_retry_delay --raw "$remote_ref" 2>/dev/null | \
		jq -r '.manifests[]? | select(.platform.architecture=="amd64") | .digest')

	# If not a manifest list (single-arch image), get manifest directly
	if [[ -z "$arch_digest" ]]; then
		local manifest
		manifest=$(skopeo inspect --retry-times 3 $opt_skopeo_retry_delay --raw "$remote_ref" 2>/dev/null)
		local layer_count
		layer_count=$(echo "$manifest" | jq '.layers | length' 2>/dev/null)
		if [[ "$layer_count" -ge 4 ]]; then
			echo "$manifest" | jq -r '.layers[-1].digest'
			return 0
		fi
		return 1
	fi

	# Get arch-specific manifest
	local base_ref="${remote_ref%:*}"
	local manifest
	manifest=$(skopeo inspect --retry-times 3 $opt_skopeo_retry_delay --raw "${base_ref}@${arch_digest}" 2>/dev/null)

	# Safety: expect at least 4 layers (standard FBC images have 5)
	local layer_count
	layer_count=$(echo "$manifest" | jq '.layers | length' 2>/dev/null)
	if [[ -z "$layer_count" ]] || [[ "$layer_count" -lt 4 ]]; then
		return 1
	fi

	echo "$manifest" | jq -r '.layers[-1].digest'
}

_check_content_change() {
	local catalog="$1" ver="$2"
	local index="${INDEX_DIR}/${catalog}-index-v${ver}"
	local layer_digest_file="${INDEX_DIR}/.${catalog}-index-v${ver}.content-layer-digest"
	local remote_ref="docker://registry.redhat.io/redhat/${catalog}-index:v${ver}"
	local _label
	printf -v _label "%-18s  v%-5s" "$catalog" "$ver"

	# No local index file: must download
	if [[ ! -s "$index" ]]; then
		touch "${NEEDS_DOWNLOAD_DIR}/${catalog}:${ver}"
		echo "  ${_label} DOWNLOAD (no local index)"
		return
	fi

	# The index can be current while dependencies were never recorded.
	# Refresh once so catalogs/ receives the dependency file.
	if [[ ! -f "${INDEX_DIR}/${catalog}-deps-v${ver}" ]]; then
		touch "${NEEDS_DOWNLOAD_DIR}/${catalog}:${ver}"
		echo "  ${_label} DOWNLOAD (no dependency file)"
		return
	fi

	# No saved content layer digest: no baseline to compare → must download.
	# We can't know if the local index is current without a previous digest.
	if [[ ! -f "$layer_digest_file" ]]; then
		touch "${NEEDS_DOWNLOAD_DIR}/${catalog}:${ver}"
		echo "  ${_label} DOWNLOAD (no stored digest)"
		return
	fi

	# Probe current content layer digest
	local stored_cld remote_cld
	stored_cld=$(< "$layer_digest_file")
	remote_cld=$(_get_content_layer_digest "$remote_ref") || remote_cld=""

	# Probe failed (network/timeout)
	if [[ -z "$remote_cld" ]]; then
		touch "${NEEDS_DOWNLOAD_DIR}/${catalog}:${ver}"
		echo "  ${_label} DOWNLOAD (layer probe failed)"
		return
	fi

	# Content layer digest matches: catalog operators haven't changed
	if [[ "$remote_cld" == "$stored_cld" ]]; then
		echo "  ${_label} SKIP (content unchanged)"
		return
	fi

	# Content layer changed: real operator updates
	touch "${NEEDS_DOWNLOAD_DIR}/${catalog}:${ver}"
	echo "  ${_label} DOWNLOAD (content changed)"
}

for ver in "${VERSIONS[@]}"; do
	for catalog in "${CATALOGS[@]}"; do
		_check_content_change "$catalog" "$ver" &
		running=$((running + 1))
		if (( running >= MAX_PARALLEL )); then
			wait -n 2>/dev/null || true
			running=$((running - 1))
		fi
	done
done
wait

# Count results
needs_download=()
for marker in "${NEEDS_DOWNLOAD_DIR}"/*; do
	[[ -f "$marker" ]] || continue
	needs_download+=("$(basename "$marker")")
done
skipped=$(( ${#VERSIONS[@]} * ${#CATALOGS[@]} - ${#needs_download[@]} ))

echo ""
echo "  Need download: ${#needs_download[@]}, Already current: ${skipped}"

# Prompt user to continue (skip if -y or nothing to download)
if [[ ${#needs_download[@]} -gt 0 && "$do_yes" != true ]]; then
	echo ""
	read -rp "Continue with download? (Y/n) " _answer
	if [[ "$_answer" =~ ^[Nn] ]]; then
		echo "Aborted by user."
		exit 0
	fi
fi

# Phase 1b: Download catalogs that changed (parallel, MAX_PARALLEL at a time)
failed=()
downloaded=0

if [[ ${#needs_download[@]} -gt 0 ]]; then
	echo ""
	echo "=== Refreshing ${#needs_download[@]} catalog(s) (${MAX_PARALLEL} parallel) ==="

	DOWNLOAD_RESULTS_DIR=$(mktemp -d "$ABA_TMP/catalog-dl-results-XXXXXX")

	_download_one() {
		local catalog="$1" ver="$2" results_dir="$3"
		local remote_ref="docker://registry.redhat.io/redhat/${catalog}-index:v${ver}"
		local layer_digest_file="${INDEX_DIR}/.${catalog}-index-v${ver}.content-layer-digest"
		local _label
		printf -v _label "%-18s  v%-5s" "$catalog" "$ver"

		echo "  ${_label} ..."
		if "$ABA_ROOT/scripts/download-catalog-index.sh" "$catalog" "$ver"; then
			# Save content layer digest for future change detection
			local cld
			cld=$(_get_content_layer_digest "$remote_ref") || cld=""
			[[ -n "$cld" ]] && echo "$cld" > "$layer_digest_file"
			echo "  ${_label} OK"
			touch "${results_dir}/ok:${catalog}:${ver}"
		else
			echo "  ${_label} FAIL" >&2
			touch "${results_dir}/fail:${catalog}:${ver}"
		fi
	}

	running=0
	for entry in "${needs_download[@]}"; do
		catalog="${entry%%:*}"
		ver="${entry#*:}"
		_download_one "$catalog" "$ver" "$DOWNLOAD_RESULTS_DIR" &
		running=$((running + 1))
		if (( running >= MAX_PARALLEL )); then
			wait -n 2>/dev/null || true
			running=$((running - 1))
		fi
	done
	wait

	# Collect results
	for marker in "${DOWNLOAD_RESULTS_DIR}"/ok:*; do
		[[ -f "$marker" ]] || continue
		downloaded=$((downloaded + 1))
	done
	for marker in "${DOWNLOAD_RESULTS_DIR}"/fail:*; do
		[[ -f "$marker" ]] || continue
		entry="${marker##*/fail:}"
		failed+=("$entry")
	done
	rm -rf "$DOWNLOAD_RESULTS_DIR"
fi

echo ""
echo "  Downloaded: ${downloaded}, Skipped: ${skipped}, Failed: ${#failed[@]}"

if [[ ${#failed[@]} -gt 0 ]]; then
	echo ""
	echo "ERROR: ${#failed[@]} catalog(s) failed to download:" >&2
	printf "  %s\n" "${failed[@]}" >&2
	echo "Aborting -- catalogs/ not updated (all-or-nothing)." >&2
	exit 1
fi

# Drift check: new index must not differ from shipped version by >5% in BOTH size and line count.
# Catches corrupted downloads or drastic unexpected upstream changes.
MAX_DRIFT=5
drift_errors=()

if [[ ${#needs_download[@]} -gt 0 ]]; then
	for entry in "${needs_download[@]}"; do
		catalog="${entry%%:*}"
		ver="${entry#*:}"
		new_file="${INDEX_DIR}/${catalog}-index-v${ver}"
		old_file="${CATALOGS_DIR}/${catalog}-index-v${ver}"

		# Skip if no previous shipped version to compare against
		[[ -s "$old_file" ]] || continue
		[[ -s "$new_file" ]] || continue

		old_lines=$(wc -l < "$old_file")
		new_lines=$(wc -l < "$new_file")
		old_size=$(wc -c < "$old_file")
		new_size=$(wc -c < "$new_file")

		# Calculate drift percentages (avoid division by zero)
		line_drift=0
		size_drift=0
		(( old_lines > 0 )) && line_drift=$(( (new_lines - old_lines) * 100 / old_lines ))
		(( old_size > 0 )) && size_drift=$(( (new_size - old_size) * 100 / old_size ))
		# Absolute values
		(( line_drift < 0 )) && line_drift=$(( -line_drift ))
		(( size_drift < 0 )) && size_drift=$(( -size_drift ))

		if (( line_drift > MAX_DRIFT && size_drift > MAX_DRIFT )); then
			drift_errors+=("${catalog} v${ver}: lines ${old_lines}->${new_lines} (${line_drift}%), size ${old_size}->${new_size} (${size_drift}%)")
		fi
	done
fi

if [[ ${#drift_errors[@]} -gt 0 ]]; then
	echo ""
	if [[ "$do_force" == true ]]; then
		echo "WARNING: ${#drift_errors[@]} catalog(s) differ by >${MAX_DRIFT}% (overridden by --force):" >&2
		printf "  %s\n" "${drift_errors[@]}" >&2
	else
		echo "ERROR: ${#drift_errors[@]} catalog(s) differ by >${MAX_DRIFT}% in both size and line count:" >&2
		printf "  %s\n" "${drift_errors[@]}" >&2
		echo ""
		echo "This may indicate a corrupted download or unexpected upstream change." >&2
		echo "Investigate before updating catalogs/. Use --force to override." >&2
		exit 1
	fi
fi

# Phase 2: Verify all downloaded catalogs
echo ""
echo "=== Phase 2: Verifying catalogs ==="
verify_failed=()
_prev_ver=""
source "$ABA_ROOT/scripts/catalog-extract-functions.sh"

for ver in "${VERSIONS[@]}"; do
	for catalog in "${CATALOGS[@]}"; do
		index="${INDEX_DIR}/${catalog}-index-v${ver}"
		if [[ ! -s "$index" ]]; then
			echo "  FAIL: empty or missing: $index" >&2
			verify_failed+=("${catalog}:${ver}")
			continue
		fi

		count=$(wc -l < "$index")
		# Pre-release catalogs may have fewer operators initially
		_min_ops=$MIN_OPERATORS
		[[ -n "${IS_PRERELEASE[$ver]:-}" ]] && _min_ops=$MIN_OPERATORS_PRERELEASE
		if (( count < _min_ops )); then
			echo "  FAIL: ${catalog} v${ver} has only ${count} operators (min: ${_min_ops})" >&2
			verify_failed+=("${catalog}:${ver}")
			continue
		fi

		# Format check: first line should have at least 2 whitespace-separated fields
		if ! head -1 "$index" | awk 'NF >= 2 {exit 0} {exit 1}'; then
			echo "  FAIL: ${catalog} v${ver} format check failed" >&2
			verify_failed+=("${catalog}:${ver}")
			continue
		fi

		# Verify all operators were extracted (expected-count comes from image directory count)
		ec_file="${INDEX_DIR}/.${catalog}-index-v${ver}.expected-count"
		if [[ -f "$ec_file" ]]; then
			expected=$(< "$ec_file")
			if (( count != expected )); then
				echo "  FAIL: ${catalog} v${ver} extracted ${count} but image has ${expected} operators" >&2
				verify_failed+=("${catalog}:${ver}")
				continue
			fi
		fi

		# Display names are required (not "-")
		missing_dn=$(_index_missing_display_lines "$index" | wc -l)
		if (( missing_dn > 0 )); then
			echo "  FAIL: ${catalog} v${ver} has ${missing_dn} missing display names" >&2
			_index_missing_display_lines "$index" | awk '{print "    " $1}' >&2
			verify_failed+=("${catalog}:${ver}")
			continue
		fi
		if [ "$(_index_syntax_bad_lines "$index" | wc -l)" -gt 0 ]; then
			echo "  FAIL: ${catalog} v${ver} failed index syntax check" >&2
			_index_syntax_bad_lines "$index" | head -5 >&2
			verify_failed+=("${catalog}:${ver}")
			continue
		fi

		# Group output by version
		if [[ "$ver" != "$_prev_ver" ]]; then
			[[ -n "$_prev_ver" ]] && echo ""
			printf "  v%-6s" "$ver"
			_prev_ver="$ver"
		fi
		# Short catalog name, padded for alignment
		short="${catalog%-operator}"
		printf "  %-11s=%3d/%-3d" "$short" "$count" "${expected:-$count}"
	done
done
echo ""

if [[ ${#verify_failed[@]} -gt 0 ]]; then
	echo ""
	echo "ERROR: ${#verify_failed[@]} catalog(s) failed verification:" >&2
	printf "  %s\n" "${verify_failed[@]}" >&2
	echo "Aborting -- catalogs/ not updated (all-or-nothing)." >&2
	exit 1
fi

# Phase 3: Copy verified files to catalogs/
echo ""
echo "=== Phase 3: Updating catalogs/ ==="
for ver in "${VERSIONS[@]}"; do
	for catalog in "${CATALOGS[@]}"; do
		src="${INDEX_DIR}/${catalog}-index-v${ver}"
		dst="${CATALOGS_DIR}/${catalog}-index-v${ver}"
		cp "$src" "$dst"
		echo "  ${dst}"
		src="${INDEX_DIR}/${catalog}-deps-v${ver}"
		dst="${CATALOGS_DIR}/${catalog}-deps-v${ver}"
		if [ -f "$src" ]; then
			cp "$src" "$dst"
			echo "  ${dst}"
		fi
	done
done

echo ""
echo "=== catalogs/ updated successfully ==="
echo "Files:"
ls -la "${CATALOGS_DIR}/"

if git diff --quiet "${CATALOGS_DIR}/" 2>/dev/null && git diff --quiet --cached "${CATALOGS_DIR}/" 2>/dev/null; then
	echo "No changes detected in ${CATALOGS_DIR}/ -- catalogs are up to date."
elif [[ "$do_commit" == true ]]; then
	echo ""
	echo "=== Changes detected -- committing and pushing ==="
	# This script legitimately runs on both 'main' (to keep shipped catalogs fresh
	# for users) and 'dev' (during development). Confirm the target branch so the
	# operator doesn't accidentally push to the wrong one.
	current_branch=$(git branch --show-current)
	if [[ "$do_yes" != true ]]; then
		read -rp "Commit and push to '${current_branch}'? (Y/n) " _answer
		if [[ "$_answer" =~ ^[Nn] ]]; then
			echo "Aborted -- changes NOT committed."
			echo "Changes detected in ${CATALOGS_DIR}/:"
			git diff --stat "${CATALOGS_DIR}/"
			exit 0
		fi
	fi
	git add "${CATALOGS_DIR}/"
	git commit -m "$(cat <<'EOF'
Update shipped catalog indexes

Refresh operator catalog index files for all supported OCP versions.
EOF
)"
	git push
else
	echo ""
	echo "Changes detected in ${CATALOGS_DIR}/:"
	git diff --stat "${CATALOGS_DIR}/"
	echo "(use --commit to commit and push)"
fi

echo ""
echo "Done."
