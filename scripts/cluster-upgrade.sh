#!/bin/bash -e
# Upgrade an OCP cluster to a target version using the local mirror registry.
# Runs day2 (signatures, IDMS, catalogs), resolves the release digest, and
# triggers 'oc adm upgrade --to-image' for disconnected environments.
# Target version resolution: --to flag > mirror.conf:ocp_upgrade_to >
# auto-detect (highest z-stream in mirror) > error.

[ ! -f .init ] && echo "Error: Cluster directory $PWD not yet initialized! See: aba cluster --help" >&2 && exit 1
[ -n "${ABA_ROOT:-}" ] || { echo "Always run aba, abatui or make commands. Otherwise set/export ABA_ROOT first" >&2; exit 1; }
source "$ABA_ROOT/scripts/include_all.sh"

aba_debug "Starting: $0 $* in $PWD"

[ ! -f cluster.conf ] && aba_abort "$PWD/cluster.conf file missing! Cluster directory $PWD not yet initialized! See: aba cluster --help"

# Parse flags
target_ver=
opt_force=
opt_dry_run=
opt_skip_day2=
opt_shell=
opt_allow_not_recommended=

while [ $# -gt 0 ]; do
	case "$1" in
		--to)
			[[ "$2" =~ ^- || -z "$2" ]] && aba_abort "missing argument after option $1"
			target_ver="$2"
			shift 2
			;;
		--force)
			opt_force="--force"
			aba_warn "--force bypasses cluster-side upgrade safety checks (release verification, admin ack gates)." \
				"Only use in test/lab environments or when working around a known CVO bug." \
				"Do NOT use --force on production clusters!"
			ask -n --auto-yes "Continue with --force" || exit 1
			shift
			;;
		--dry-run)
			opt_dry_run=1
			shift
			;;
		--skip-day2)
			opt_skip_day2=1
			shift
			;;
		--shell)
			opt_shell=1
			shift
			;;
		--allow-not-recommended)
			opt_allow_not_recommended=1
			shift
			;;
		*)
			aba_abort "Unknown option: $1. See: aba -d <cluster> upgrade --help"
			;;
	esac
done

source <(normalize-aba-conf)
source <(normalize-cluster-conf)
export regcreds_dir=$HOME/.aba/mirror/${image_source:-mirror}
source <(normalize-mirror-conf)

# Ask day-2 for its steps only when this upgrade will run day-2.
# --skip-day2 and a connected cluster (direct/proxy) do not.
if [ ! "$opt_skip_day2" ] && image_source_is_mirror; then
	"$ABA_ROOT/scripts/progress-plan.sh" cluster-upgrade --with-day2
else
	"$ABA_ROOT/scripts/progress-plan.sh" cluster-upgrade
fi
aba_progress "START|ug_preflight"

# Preflight: kubeconfig (prefer externalized state, fall back to local)
# Check this before writing container auth, so a missing cluster does not
# rewrite ~/.docker/config.json.
use_cluster_auth || aba_abort "kubeconfig not found. Expected at ~/.aba/clusters/$cluster_name.$base_domain/kubeconfig or iso-agent-based/auth/kubeconfig"

# Ensure container auth is configured (skopeo needs mirror creds in ~/.docker/config.json)
"$ABA_ROOT/scripts/create-containers-auth.sh" --load >/dev/null

ensure_oc

# Preflight: cluster access (fast TCP probe, then oc)
aba_info "Checking cluster access ..." >&2
cluster_api_reachable "$KUBECONFIG" || aba_abort "Cluster API is not reachable. Is the cluster running?"
aba_debug "Running: oc whoami --request-timeout='20s'"
if ! oc whoami --request-timeout='20s' >/dev/null; then
	aba_abort "Cannot access the cluster. Check KUBECONFIG=$KUBECONFIG"
fi

# Preflight: get current COMPLETED version from live cluster
# Use history[Completed] not desired.version — desired flips immediately when an upgrade is requested
aba_debug "Running: oc get clusterversion version (completed history)"
current_ver=$(oc get clusterversion version \
	-o jsonpath='{.status.history[?(@.state=="Completed")].version}' 2>/dev/null \
	| awk '{print $1}') || current_ver=""
[ ! "$current_ver" ] && aba_abort "Cannot determine current cluster version (no completed version in history)"
aba_info "Current cluster version: $current_ver" >&2

# Query available versions from mirror.
# Tags follow the pattern: <version>-<arch> (e.g. 4.21.12-x86_64)
_list_mirror_versions() {
	local repo="$reg_host:$reg_port$reg_path/openshift/release-images"
	local arch
	arch=$(uname -m)
	aba_debug "Running: skopeo list-tags --retry-times 2 $opt_skopeo_retry_delay docker://$repo"
	local _tags_json
	_tags_json=$(skopeo list-tags --retry-times 2 $opt_skopeo_retry_delay "docker://$repo" 2>"$ABA_TMP/skopeo-tags-err.$$") || true
	[ -s "$ABA_TMP/skopeo-tags-err.$$" ] && aba_debug "skopeo list-tags stderr: $(cat "$ABA_TMP/skopeo-tags-err.$$")"
	rm -f "$ABA_TMP/skopeo-tags-err.$$"
	echo "$_tags_json" \
		| grep -oP '"(\d+\.\d+\.\d+(?:-[a-z]+\.\d+)?)-'"$arch"'"' \
		| tr -d '"' | sed "s/-${arch}$//" | _semver_sort
}


# Machine-readable output: --dry-run --shell (sourceable key=value pairs)
if [ "$opt_shell" ] && [ "$opt_dry_run" ] && [ ! "$target_ver" ]; then
	# Query cluster graph via structured JSON (oc adm upgrade has no -o json)
	_cv_json=$(oc get clusterversion version -o json 2>/dev/null) || _cv_json=""
	_graph_recommended=""
	_graph_conditional=""
	if [ -n "$_cv_json" ]; then
		_graph_recommended=$(echo "$_cv_json" | jq -r \
			'.status.availableUpdates[]?.version' 2>/dev/null) || true
		_graph_conditional=$(echo "$_cv_json" | jq -r \
			'.status.conditionalUpdates[]?.release.version' 2>/dev/null) || true
	fi

	# Check if there are mirrored versions higher than current before polling
	_mirror_higher=()
	while IFS= read -r v; do
		[ -z "$v" ] && continue
		is_version_greater "$v" "$current_ver" && _mirror_higher+=("$v")
	done < <(_list_mirror_versions | tac)

	# If OSUS is configured but the graph is empty, poll briefly (max 10s)
	# in case the graph is still loading after install or channel change.
	# Skip entirely when there's nothing to upgrade to, or when graph data
	# was already returned (no point re-querying).
	if [ ${#_mirror_higher[@]} -gt 0 ]; then
		_osus_up=$(echo "$_cv_json" | jq -r '.spec.upstream // ""' 2>/dev/null) || _osus_up=""
		_avail_count=$(echo "$_cv_json" | jq -r '(.status.availableUpdates | length) + (.status.conditionalUpdates | length)' 2>/dev/null) || _avail_count=0
		if [ -n "$_osus_up" ] && [ "${_avail_count:-0}" -eq 0 ]; then
			for _wait in 3 7; do
				sleep "$_wait" >&2
				_cv_json=$(oc get clusterversion version -o json 2>/dev/null) || _cv_json=""
				_avail_count=$(echo "$_cv_json" | jq -r '(.status.availableUpdates | length) + (.status.conditionalUpdates | length)' 2>/dev/null) || _avail_count=0
				[ "${_avail_count:-0}" -gt 0 ] && break
			done
			_graph_recommended=$(echo "$_cv_json" | jq -r \
				'.status.availableUpdates[]?.version' 2>/dev/null) || true
			_graph_conditional=$(echo "$_cv_json" | jq -r \
				'.status.conditionalUpdates[]?.release.version' 2>/dev/null) || true
		fi
	fi

	# Classify mirrored versions: only include versions the OSUS graph knows about.
	# When OSUS is not configured, all mirrored versions are shown as recommended.
	_recommended=() _cond_in_mirror=()
	_has_graph=$( ([ -n "$_graph_recommended" ] || [ -n "$_graph_conditional" ]) && echo 1 || true)
	for v in "${_mirror_higher[@]}"; do
		if [ -n "$_graph_conditional" ] && echo "$_graph_conditional" | grep -qxF "$v"; then
			_cond_in_mirror+=("$v")
		elif [ -z "$_has_graph" ] || echo "$_graph_recommended" | grep -qxF "$v"; then
			_recommended+=("$v")
		fi
	done

	# Channel and OSUS status
	_channel=$(echo "$_cv_json" | jq -r '.spec.channel // ""' 2>/dev/null) || _channel=""
	_osus_upstream=$(echo "$_cv_json" | jq -r '.spec.upstream // ""' 2>/dev/null) || _osus_upstream=""

	echo "upgrade_current_ver=$current_ver"
	echo "upgrade_channel=\"$_channel\""
	[ -n "$_osus_upstream" ] && echo "upgrade_osus=true" || echo "upgrade_osus=false"
	echo "upgrade_versions=\"${_recommended[*]}\""
	echo "upgrade_conditional=\"${_cond_in_mirror[*]}\""
	exit 0
fi
# Version-discovery mode: --dry-run without --to just lists what's available
if [ "$opt_dry_run" ] && [ ! "$target_ver" ]; then
	osus_upstream=$(oc get clusterversion version -o jsonpath='{.spec.upstream}' 2>/dev/null) || true
	echo
	aba_info "=== DRY RUN ==="
	aba_info "Current version:  $current_ver"
	[ "$osus_upstream" ] && aba_info "Update graph:     $osus_upstream"
	echo
	aba_info "Versions in mirror (higher than $current_ver):"
	_avail_found=
	while IFS= read -r v; do
		[ -z "$v" ] && continue
		if is_version_greater "$v" "$current_ver"; then
			aba_info "  $v"
			_avail_found=1
		fi
	done < <(_list_mirror_versions)
	[ ! "$_avail_found" ] && aba_info "  (none — run 'aba -d mirror sync' or 'aba -d mirror load' first)"
	echo
	exit 0
fi

# Resolve target version: --to flag > mirror.conf:ocp_upgrade_to > auto-detect from mirror > error
if [ ! "$target_ver" ]; then
	if [ "$ocp_upgrade_to" ]; then
		target_ver="$ocp_upgrade_to"
		aba_info "Using target version from mirror.conf: $target_ver"
	else
		# Auto-detect: highest z-stream (same major.minor) version in mirror
		_current_minor=$(_ver_minor "$current_ver")
		target_ver=$(
			_list_mirror_versions | while IFS= read -r v; do
				[ -z "$v" ] && continue
				[[ "$(_ver_minor "$v")" != "$_current_minor" ]] && continue
				is_version_greater "$v" "$current_ver" && echo "$v"
			done | tail -1
		)
		if [ "$target_ver" ]; then
			aba_info "Auto-detected target version from mirror: $target_ver"
		else
			aba_abort \
				"No target version specified and no newer ${_current_minor}.x version found in mirror." \
				"Use: aba upgrade --to <version>" \
				"Run: aba upgrade --dry-run  to see available versions."
		fi
	fi
fi

# Validate target version format
! echo "$target_ver" | grep -q -E "^[0-9]+\.[0-9]+\.[0-9]+(-[a-z]+\.[0-9]+)?$" && \
	aba_abort "Invalid target version format: [$target_ver]. Expected x.y.z or x.y.z-suffix.N (e.g. 4.19.28, 4.22.0-rc.1)"

aba_info "Target cluster version:  $target_ver"

# Idempotency: if already at target version, succeed silently (check BEFORE health)
if [ "$current_ver" = "$target_ver" ] && [ ! "$opt_dry_run" ]; then
	aba_success "Cluster is already at version $target_ver — nothing to do."
	exit 0
fi

# Preflight: wait for cluster operators to settle before checking upgrade readiness.
# Prior day2 changes (IDMS, CA trust) can leave COs Progressing/Degraded transiently.
if ! cluster_is_ready; then
	aba_wait_show "Ensuring cluster operators are stable before upgrade" 15 300 cluster_is_ready || true
fi

# Preflight: cluster accessibility — only needs API reachable (Available=True).
# A cluster with Progressing operators or a Degraded operator can still accept upgrades.
if ! cluster_is_accessible; then
	aba_warn \
		"The cluster API is not reachable (ClusterVersion Available != True)." \
		"To investigate: oc get clusterversion"
	ask -n --auto-yes "Continue with upgrade anyway" || exit 1
fi

# Idempotency: if an upgrade to the same target is already in progress, fall through to monitoring
upgrade_already_running=
cv_progressing=$(oc get clusterversion version \
	-o jsonpath='{.status.conditions[?(@.type=="Progressing")].status}' 2>/dev/null) || true
if [ "$cv_progressing" = "True" ]; then
	cv_message=$(oc get clusterversion version \
		-o jsonpath='{.status.conditions[?(@.type=="Progressing")].message}' 2>/dev/null) || true
	cv_desired=$(oc get clusterversion version \
		-o jsonpath='{.status.desired.version}' 2>/dev/null) || true
	if [ "$cv_desired" = "$target_ver" ] && [ ! "$opt_dry_run" ]; then
		aba_success "Upgrade to $target_ver is already in progress."
		upgrade_already_running=1
	elif [ "$cv_desired" != "$target_ver" ] && [ ! "$opt_dry_run" ]; then
		aba_abort \
			"An upgrade is already in progress (to $cv_desired): $cv_message" \
			"Wait for the current upgrade to complete before starting a new one." \
			"Check with: oc adm upgrade status"
	fi
fi

# Version comparison: check target > current (skip in dry-run to show available list)
if [ ! "$opt_dry_run" ]; then
	if ! is_version_greater "$target_ver" "$current_ver"; then
		aba_abort "Target version $target_ver is not higher than current version $current_ver"
	fi
fi

# Construct mirror release image reference
# Release images are tagged with raw kernel arch (x86_64, aarch64, s390x, ppc64le) — not Go-style (amd64)
release_arch=$(uname -m)
mirror_image="$reg_host:$reg_port$reg_path/openshift/release-images:$target_ver-$release_arch"
aba_info "Mirror release image: $mirror_image"

# Check if OSUS is configured (local update graph available).
osus_upstream=$(oc get clusterversion version -o jsonpath='{.spec.upstream}' 2>/dev/null) || true

# Preflight: verify image exists in mirror
aba_info "Verifying release image exists in mirror ..."
aba_debug "Running: skopeo inspect --retry-times 2 $opt_skopeo_retry_delay docker://$mirror_image"
target_in_mirror=1
_skopeo_err=""
if ! _skopeo_err=$(skopeo inspect --retry-times 2 $opt_skopeo_retry_delay "docker://$mirror_image" 2>&1 >/dev/null); then
	target_in_mirror=
	aba_debug "skopeo inspect failed: $_skopeo_err"
	if [ ! "$opt_dry_run" ]; then
		aba_abort "Release image not found in mirror: $mirror_image\nRun 'aba -d mirror sync' or 'aba -d mirror load' first to sync/load the target version images."
	fi
fi

# Dry-run with specific target: show plan and exit
if [ "$opt_dry_run" ]; then
	echo
	aba_info "=== DRY RUN ==="
	aba_info "Current version:  $current_ver"
	aba_info "Target version:   $target_ver"
	if [ "$target_in_mirror" ]; then
		aba_info "Mirror image:     $mirror_image"
	else
		aba_warn "Target $target_ver NOT FOUND in mirror"
	fi
	[ "$osus_upstream" ] && aba_info "Update graph:     $osus_upstream"

	echo
	aba_info "Versions in mirror (higher than $current_ver):"
	_avail_found=
	while IFS= read -r v; do
		[ -z "$v" ] && continue
		if is_version_greater "$v" "$current_ver"; then
			marker=""
			[ "$v" = "$target_ver" ] && marker=" ← target"
			aba_info "  $v$marker"
			_avail_found=1
		fi
	done < <(_list_mirror_versions)
	[ ! "$_avail_found" ] && aba_info "  (none — run 'aba -d mirror sync' to mirror a newer version)"

	echo
	exit 0
fi

# When upgrade is already running, skip straight to monitoring
if [ ! "$upgrade_already_running" ]; then
	# Early check: if OSUS is configured and no channel change will be needed,
	# verify the target version exists in the graph before running day2.
	_required_channel=$(resolve_cluster_channel "$target_ver")
	_current_channel=$(oc get clusterversion version -o jsonpath='{.spec.channel}' 2>/dev/null) || _current_channel=""

	if [ "$osus_upstream" ] && [ "$_current_channel" = "$_required_channel" ]; then
		_early_text=$(oc adm upgrade --include-not-recommended 2>/dev/null) || true
		_early_avail=$(echo "$_early_text" | awk '/Recommended updates:/{f=1; next} f && /^[^ ]/{f=0} f && /^  [0-9]/{print $1}') || true
		_early_cond=$(echo "$_early_text" | awk '/Conditional updates:|Updates with known issues:/{f=1; next} f && /^  Version:/{print $2}') || true
		if [ -n "$_early_avail" ] || [ -n "$_early_cond" ]; then
			if ! echo "$_early_avail" | grep -qxF "$target_ver" && \
			   ! echo "$_early_cond" | grep -qxF "$target_ver"; then
				aba_info "Version $target_ver not yet in OSUS graph — will retry after day2 (graph data may be stale)"
			fi
		fi
	fi

	# Run day2 to ensure IDMS, signatures, and catalog sources are current.
	if [ ! "$opt_skip_day2" ]; then
		aba_progress "DONE|ug_preflight"
		aba_info "Running 'aba day2' to apply mirror resources, signatures, and catalog sources ..."
		"$ABA_ROOT/scripts/day2.sh" --skip-manifests || exit 1
	else
		aba_progress "DONE|ug_preflight"
		aba_warn "--skip-day2 specified. Skipping day2 configuration — upgrade may fail without signatures or mirror configuration."
	fi

	# Get release digest from mirror
	aba_info "Resolving release image digest ..."
	aba_debug "Running: oc adm release info $mirror_image"
	release_info=$(oc adm release info "$mirror_image") || aba_abort "Failed to query release info for $mirror_image"
	digest=$(echo "$release_info" | grep "^Digest:" | awk '{print $2}')
	[ ! "$digest" ] && aba_abort "Failed to extract digest from release info for $mirror_image"
	aba_info "Release digest: $digest"

	# Construct the digest-based image reference
	mirror_image_by_digest="$reg_host:$reg_port$reg_path/openshift/release-images@$digest"

	# When OSUS is active, use --to <version> which lets the CVO validate
	# the upgrade path via the local graph, including admin ack gates.
	# --allow-upgrade-with-warnings: without this, oc returns exit=1 when
	# a cluster operator is transiently degraded, even with --force.
	_opt_warn="${opt_force:+--allow-upgrade-with-warnings}"
	if [ "$osus_upstream" ]; then
		aba_info "Local update graph detected: $osus_upstream"
		upgrade_cmd="oc adm upgrade --to $target_ver $opt_force $_opt_warn"
	else
		upgrade_cmd="oc adm upgrade --to-image=$mirror_image_by_digest $opt_force $_opt_warn"
	fi

	# Read ClusterVersion.
	# Return 0 and set _cv_upgradeable / _cv_upg_msg when Upgradeable=False
	# blocks this update.
	# Return 1 when the object was read and that condition is not False, or
	# it is False but this is a patch update without an unmanaged override.
	# Return 2 when oc or jq could not be read. A previous reason stays.
	# The message is stored for the abort text. It is not inspected.
	_cv_read_upgradeable() {
		local json reason unmanaged
		json=$(oc get clusterversion version -o json 2>/dev/null) || return 2
		[ -n "$json" ] || return 2
		reason=$(printf '%s\n' "$json" | jq -r '.status.conditions[] | select(.type=="Upgradeable" and .status=="False") | .reason // "unknown"' 2>/dev/null) || return 2
		if [ -z "$reason" ]; then
			return 1
		fi
		# On Upgradeable=False the CVO allows a patch update. The exception is
		# an unmanaged entry in spec.overrides: the CVO blocks on it up to
		# 4.21 and only warns from 4.22. Stop for it on every version.
		if [ "$(_ver_minor "$current_ver")" = "$(_ver_minor "$target_ver")" ]; then
			unmanaged=$(printf '%s\n' "$json" | jq -r '[.spec.overrides[]? | select(.unmanaged == true)] | length' 2>/dev/null) || return 2
			if [ "$unmanaged" = 0 ]; then
				aba_debug "Patch update: Upgradeable=False blocks only minor or major updates"
				return 1
			fi
		fi
		_cv_upgradeable=$reason
		_cv_upg_msg=$(printf '%s\n' "$json" | jq -r '.status.conditions[] | select(.type=="Upgradeable" and .status=="False") | .message // ""' 2>/dev/null) || _cv_upg_msg=""
		return 0
	}

	# try_cmd stops when this returns 0. A blocking Upgradeable=False and an
	# unreadable API both return 1 so the same wait covers both.
	_cv_upgradeable_ready() {
		local rc=0
		_cv_read_upgradeable || rc=$?
		[ "$rc" -eq 1 ]
	}

	# Warn, wait out a transient Upgradeable=False, or abort.
	# A patch update passes (see _cv_read_upgradeable). Otherwise --force is
	# the only bypass and does not wait.
	# Do not --auto-yes here: ask=false must not bypass admin-ack /
	# Upgradeable=False gates. Use --force to proceed intentionally.
	# Do not decide this by reading oc output. Matching
	# phrases in the condition message ("unable to handle the request",
	# "context deadline exceeded", "connection refused", a TLS handshake
	# error) is too weak and can break when the wording changes.
	# try_cmd re-reads ClusterVersion every 15 seconds (13 attempts, 3 minutes).
	# Anything still blocking when that wait ends, including AdminAckRequired,
	# is a hard stop.
	# Usage: cluster_upgrade_upgradeable_gate [delay_seconds] [attempts]
	cluster_upgrade_upgradeable_gate() {
		local delay="${1:-15}"
		local attempts="${2:-13}"
		local rc=0

		_cv_upgradeable=
		_cv_upg_msg=
		_cv_read_upgradeable || rc=$?
		if [ "$rc" -eq 1 ]; then
			return 0
		fi
		if [ "$rc" -eq 0 ]; then
			echo
			aba_warn "Cluster reports Upgradeable=False (reason: $_cv_upgradeable)" \
				"$_cv_upg_msg"
			echo
			if [ -n "$opt_force" ]; then
				aba_info "--force specified: proceeding despite Upgradeable=False"
				return 0
			fi
		fi
		if try_cmd -n "$attempts" -d "$delay" -m "ClusterVersion Upgradeable" -- _cv_upgradeable_ready; then
			return 0
		fi
		if [ -n "$_cv_upgradeable" ]; then
			aba_abort "Cluster reports Upgradeable=False (reason: $_cv_upgradeable)." \
				"$_cv_upg_msg" \
				"Resolve the condition, or re-run with --force to bypass upgrade safety checks."
		fi
		return 0
	}

	# Pre-flight: check ClusterVersion conditions using structured JSON.
	# Don't hardcode reasons — just check status and report reason/message verbatim.
	_cv_json=$(oc get clusterversion version -o json 2>/dev/null) || _cv_json=""
	if [ -n "$_cv_json" ]; then
		_cv_failing=$(echo "$_cv_json" | jq -r '.status.conditions[] | select(.type=="Failing" and .status=="True") | .reason // "unknown"' 2>/dev/null) || true
		if [ -n "$_cv_failing" ]; then
			_cv_fail_msg=$(echo "$_cv_json" | jq -r '.status.conditions[] | select(.type=="Failing") | .message // ""' 2>/dev/null) || true
			aba_warn "Cluster is reporting Failing=$_cv_failing" \
				"$_cv_fail_msg"
		fi
	fi

	# Re-reads ClusterVersion. A False that clears is the post-day2 API blip.
	# A blocking False that remains is a hard stop. See cluster_upgrade_upgradeable_gate.
	cluster_upgrade_upgradeable_gate

	# Pre-flight: check if target version is an available upgrade.
	# Parse text output of 'oc adm upgrade' (oc <4.18 lacks -o json for this subcommand).
	_upgrade_text=$(oc adm upgrade --include-not-recommended 2>/dev/null) || true
	_available_versions=$(echo "$_upgrade_text" \
		| awk '/Recommended updates:/{f=1; next} f && /^[^ ]/{f=0} f && /^  [0-9]/{print $1}') || true
	_conditional_versions=$(echo "$_upgrade_text" \
		| awk '/Conditional updates:|Updates with known issues:/{f=1; next} f && /^  Version:/{print $2}') || true

	# Ensure the cluster's update channel matches what was mirrored.
	# resolve_cluster_channel reads the ISC (verified against the mirror),
	# falling back to aba.conf.  See the function's header comment for why.
	_required_channel=$(resolve_cluster_channel "$target_ver")
	_current_channel=$(oc get clusterversion version -o jsonpath='{.spec.channel}' 2>/dev/null) || _current_channel=""
	_channel_changed=""
	if [ "$_current_channel" != "$_required_channel" ]; then
		aba_info "Setting upgrade channel: ${_current_channel:-<unset>} → $_required_channel"
		aba_debug "Running: oc adm upgrade channel --allow-explicit-channel $_required_channel"
		oc adm upgrade channel --allow-explicit-channel "$_required_channel"
		_channel_changed=1
	fi

	_osus_graph_refresh() {
		_upgrade_text=$(oc adm upgrade --include-not-recommended 2>/dev/null) || return 1
		_available_versions=$(echo "$_upgrade_text" \
			| awk '/Recommended updates:/{f=1; next} f && /^[^ ]/{f=0} f && /^  [0-9]/{print $1}') || true
		_conditional_versions=$(echo "$_upgrade_text" \
			| awk '/Conditional updates:|Updates with known issues:/{f=1; next} f && /^  Version:/{print $2}' ) || true
		# Graph is "ready" if it has any versions at all
		[ -n "$_available_versions" ] || [ -n "$_conditional_versions" ]
	}

	_osus_graph_has_target() {
		_osus_graph_refresh || return 1
		echo "$_available_versions" | grep -qxF "$target_ver" && return 0
		echo "$_conditional_versions" | grep -qxF "$target_ver"
	}

	if [ "$osus_upstream" ]; then
		if [ "$_channel_changed" ]; then
			aba_wait_show "Waiting for $target_ver to appear in graph after channel change" 5 300 _osus_graph_has_target && _graph_ok=1 || true
		else
			_osus_graph_has_target && _graph_ok=1
		fi
		[ "$_graph_ok" ] && aba_info "Version $target_ver found in OSUS update graph"
	fi

	# If no graph and no OSUS, offer to install OSUS now.
	# day2 already ran (line 253), so CatalogSources exist.
	if [ -z "$_graph_ok" ] && [ -z "$osus_upstream" ]; then
		_cincinnati_available=""
		oc get packagemanifests cincinnati-operator >/dev/null 2>&1 && _cincinnati_available=1

		if [ "$_cincinnati_available" ]; then
			echo
			aba_info "The 'cincinnati-operator' package is available in OperatorHub."
			if ask "Install OSUS (OpenShift Update Service) now before upgrading (recommended)"; then
				"$ABA_ROOT/scripts/day2-config-osus.sh" --skip-manifests || exit 1
				osus_upstream=$(oc get clusterversion version \
					-o jsonpath='{.spec.upstream}' 2>/dev/null) || true
				if [ "$osus_upstream" ]; then
					aba_success "OSUS configured — upgrade will use local update graph"
					upgrade_cmd="oc adm upgrade --to $target_ver $opt_force $_opt_warn"
				# OSUS install patches CA, proxy, trust -- give the cluster time to settle
				sleep 15
				aba_wait_show "Waiting for cluster to finish reconciling" 10 300 cluster_not_progressing
				fi
			fi
		fi
	fi

	# Wait for OSUS graph to have any data, then check for target immediately
	if [ -z "$_graph_ok" ] && [ "$osus_upstream" ]; then
		aba_wait_show "Waiting for $target_ver in OSUS update graph" 10 300 _osus_graph_has_target || true
		_osus_graph_has_target && _graph_ok=1
	fi

	# OSUS is configured but target version not in graph after waiting
	if [ -z "$_graph_ok" ] && [ "$osus_upstream" ]; then
		_all_available=$(echo "$_available_versions" | grep -v '^$' | _semver_sort | tr '\n' ', ' | sed 's/,$//')
		_all_conditional=$(echo "$_conditional_versions" | grep -v '^$' | _semver_sort | tr '\n' ', ' | sed 's/,$//')
		aba_abort "Version $target_ver is not available in the OSUS update graph." \
			${_all_available:+"Currently available: $_all_available"} \
			${_all_conditional:+"Conditional: $_all_conditional"} \
			"If you recently ran 'aba day2' or 'aba day2-osus', the graph data may still be loading — wait a few minutes and retry." \
			"Otherwise, ensure the upgrade images were mirrored:  aba -d mirror sync --upgrade-to $target_ver" \
			"Check manually:  oc adm upgrade --include-not-recommended"
	fi

	# No OSUS at all — offer manual override without graph validation
	if [ -z "$_graph_ok" ] && [ -z "$osus_upstream" ]; then
		echo
		aba_warn "No local update graph (OSUS) detected." \
			"Without OSUS, OpenShift cannot validate the upgrade path or enforce admin acknowledgment gates." \
			"" \
			"If you proceed, the upgrade will bypass OpenShift's update graph validation."
		echo
		ask -n --auto-yes "Proceed with explicit upgrade WITHOUT update graph validation" || exit 1
		upgrade_cmd="$upgrade_cmd --allow-explicit-upgrade"
	fi

	# Warn if target is a conditional upgrade (has known issues)
	if [ "$_graph_ok" ] && ! echo "$_available_versions" | grep -qxF "$target_ver" \
	   && echo "$_conditional_versions" | grep -qxF "$target_ver"; then
		# Extract risk details from the "Updates with known issues" block
		_risk_info=$(echo "$_upgrade_text" | awk -v ver="$target_ver" '
			/Updates with known issues:/{f=1; next}
			f && /^  Version:/ && $2==ver {found=1; next}
			f && found && /^  Version:/{exit}
			f && found && /^  Reason:/{printf "  %s\n", $0; next}
			f && found && /^  Message:/{printf "  %s\n", $0; next}
			f && found && /^  http/{printf "  %s\n", $0; next}
			f && found && /^   /{printf "  %s\n", $0}
		')
		echo
		aba_warn "Version $target_ver is a conditional upgrade (has known issues):"
		[ -n "$_risk_info" ] && echo "$_risk_info"
		echo
		if [ "$opt_allow_not_recommended" ]; then
			aba_info "Proceeding (--allow-not-recommended was specified)."
		else
			ask -n "Proceed with unrecommended upgrade to $target_ver despite known issues" || exit 1
		fi
		upgrade_cmd="$upgrade_cmd --allow-not-recommended"
	fi

	# Every non-paused pool is updated and healthy. An oc failure, an empty list
	# or an unknown state is not ready. oc errors stay visible: they are the cause.
	_mcp_ready() {
		local json
		json=$(oc get mcp -o json --request-timeout=20s) || return 1
		printf '%s\n' "$json" | jq -e '
			def cond($t): [.status.conditions[]? | select(.type == $t) | .status][0];
			(.items | length) > 0
			and all(.items[] | select(.spec.paused != true); cond("Updated") == "True" and cond("Updating") == "False" and cond("Degraded") != "True")
		' >/dev/null
	}

	# Names of the non-paused pools where condition $1 is True, space separated.
	_mcp_with() {
		oc get mcp -o json --request-timeout=20s \
			| jq -r --arg t "$1" '[.items[] | select(.spec.paused != true) | select(any(.status.conditions[]?; .type == $t and .status == "True")) | .metadata.name] | join(" ")'
	}

	# A degraded pool does not heal by waiting, so it ends the wait too.
	_mcp_settled() {
		_mcp_ready || [ -n "$(_mcp_with Degraded)" ]
	}

	# Not "! _mcp_ready": a failed read is no proof that a rollout started.
	_mcp_rolling() {
		[ -n "$(_mcp_with Updating)" ]
	}

	aba_progress "START|ug_trigger"

	# day2 can re-apply IDMS/ITMS and roll the pools. An upgrade that starts
	# meanwhile mixes two node rollouts.
	if [ -n "$opt_force" ]; then
		aba_warn "--force specified: not waiting for MachineConfigPools to finish updating"
	else
		# Any wait failure, except "no rollout started", stops the upgrade: after
		# Ctrl-C the pools can be ready, but the user asked to stop.
		_mcp_rc=0
		if [ ! "$opt_skip_day2" ] && image_source_is_mirror; then
			# Right after an IDMS change the pools still show the old Updated=True.
			aba_wait_show "Checking whether day2 started a MachineConfigPool rollout" 5 60 _mcp_rolling || _mcp_rc=$?
			# Timeout (1): no rollout started.
			if [ "$_mcp_rc" -eq 1 ]; then _mcp_rc=0; fi
		fi
		if [ "$_mcp_rc" -eq 0 ]; then
			_mcp_settled || aba_wait_show "Waiting for MachineConfigPools to finish updating" 15 1800 _mcp_settled || _mcp_rc=$?
		fi
		if [ "$_mcp_rc" -ne 0 ] || ! _mcp_ready; then
			_mcp_bad=$(_mcp_with Degraded) || _mcp_bad=""
			aba_abort "Upgrade not started: MachineConfigPools are not ready, or the wait was interrupted." \
				${_mcp_bad:+"Degraded: $_mcp_bad"} \
				"Check with: $(aba_cmd run --cmd "'oc get mcp'")" \
				"Re-run '$(aba_cmd upgrade --to "$target_ver")' when all pools show UPDATED=True."
		fi
	fi

	# Execute upgrade (retry twice if the cluster needs time to settle after day2).
	# Always retry on any failure — do not parse oc output (reasons vary).
	aba_info "Triggering cluster upgrade: $current_ver → $target_ver ..."
	aba_debug "Running: $upgrade_cmd"
	_upgrade_rc=1
	_upgrade_try=1
	while [ "$_upgrade_try" -le 3 ]; do
		_upgrade_out=$(eval "$upgrade_cmd" 2>&1) && _upgrade_rc=0 || _upgrade_rc=$?
		[ "$_upgrade_rc" -eq 0 ] && break
		echo "$_upgrade_out" >&2
		if [ "$_upgrade_try" -lt 3 ]; then
			aba_info "Cluster not ready for upgrade, waiting 30s and retrying ($_upgrade_try/2)..."
			sleep 30
		fi
		_upgrade_try=$(( _upgrade_try + 1 ))
	done
	if [ "$_upgrade_rc" -ne 0 ]; then
		echo "$_upgrade_out"
		aba_abort "Upgrade command failed (exit=$_upgrade_rc): $upgrade_cmd" \
			"Check: oc adm upgrade"
	fi
	echo "$_upgrade_out"

	aba_success "Upgrade command accepted by cluster"
fi

aba_progress "DONE|ug_trigger"
aba_progress "START|ug_progress"

# Wait for the upgrade to actually start (Progressing=True).
# The cluster may take a while before it begins (e.g. signature
# verification, scheduling); give it up to 5 minutes.
_upgrade_progressing() {
	local p
	p=$(oc get clusterversion version \
		-o jsonpath='{.status.conditions[?(@.type=="Progressing")].status}' 2>/dev/null) || return 1
	aba_debug "Upgrade start check: Progressing=$p"
	[ "$p" = "True" ]
}

_wait_rc=0
aba_wait_show "Waiting for upgrade to begin (Ctrl-C to skip)" 10 300 _upgrade_progressing || _wait_rc=$?
if [ "$_wait_rc" -eq 130 ] || [ "$_wait_rc" -eq 143 ]; then
	aba_info "Monitoring skipped. The upgrade continues in background."
	aba_info "Check with: $(aba_cmd run --cmd "'oc adm upgrade status'")"
	exit 0
fi

if [ "$_wait_rc" -ne 0 ]; then
	aba_warn "Upgrade has not started progressing after 5 minutes."
	echo
	# Report blocking conditions using structured JSON
	_stall_json=$(oc get clusterversion version -o json 2>/dev/null) || true
	if [ -n "$_stall_json" ]; then
		_stall_conditions=$(echo "$_stall_json" | jq -r '
			.status.conditions[] |
			select((.type=="Failing" and .status=="True") or
			       (.type=="Upgradeable" and .status=="False") or
			       (.type=="ReleaseAccepted" and .status=="False")) |
			"\(.type)=\(.status) (\(.reason // "unknown")): \(.message // "")"
		' 2>/dev/null) || true
		if [ -n "$_stall_conditions" ]; then
			aba_warn "Blocking conditions detected:"
			echo "$_stall_conditions" | while IFS= read -r _cond; do
				aba_info "  $_cond"
			done
			echo
		fi
	fi
	oc adm upgrade 2>&1 || true
	echo
	aba_info "Check with: $(aba_cmd run --cmd "'oc adm upgrade'")"
	exit 1
fi

# Wait for meaningful progress (operators actually updating) or
# completion, whichever comes first.  Up to 10 minutes.
_upgrade_status_ready() {
	local ver avail prog
	ver=$(oc get clusterversion version -o jsonpath='{.status.desired.version}' 2>/dev/null) || return 1
	avail=$(oc get clusterversion version -o jsonpath='{.status.conditions[?(@.type=="Available")].status}' 2>/dev/null) || return 1
	prog=$(oc get clusterversion version -o jsonpath='{.status.conditions[?(@.type=="Progressing")].status}' 2>/dev/null) || return 1
	if [ "$ver" = "$target_ver" ] && [ "$avail" = "True" ] && [ "$prog" = "False" ]; then
		return 0
	fi
	# Wait until at least some operators have updated (not "0 operators updated")
	! oc adm upgrade status 2>/dev/null | grep -q "0 operators updated"
}

_wait_rc=0
aba_wait_show "Upgrading $current_ver → $target_ver (Ctrl-C to skip)" 15 600 _upgrade_status_ready || _wait_rc=$?

# Check if the upgrade finished during the wait
cv_prog=$(oc get clusterversion version -o jsonpath='{.status.conditions[?(@.type=="Progressing")].status}' 2>/dev/null) || true
cv_ver=$(oc get clusterversion version -o jsonpath='{.status.desired.version}' 2>/dev/null) || true

echo
if [ "$cv_ver" = "$target_ver" ] && [ "$cv_prog" = "False" ]; then
	aba_progress "DONE|ug_progress"
	aba_success "Upgrade complete! Cluster is now at version $target_ver"
	oc adm upgrade status 2>/dev/null || oc get clusterversion 2>/dev/null
	echo
	aba_info "Next step: run '$(aba_cmd day2)' to update CatalogSources for v$(_ver_minor "$target_ver") and apply custom manifests"
	exit 0
fi

aba_progress "DONE|ug_progress"
aba_success "Upgrade $current_ver → $target_ver is in progress!"
echo
oc adm upgrade status 2>/dev/null || oc get clusterversion 2>/dev/null
echo
aba_info "To monitor the upgrade, run:"
aba_info "  oc adm upgrade status"
aba_info "  oc get clusterversion"
echo
aba_info "After upgrade completes, run '$(aba_cmd day2)' to update CatalogSources for v$(_ver_minor "$target_ver") and apply custom manifests"

exit 0
