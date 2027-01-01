#!/bin/bash -e
# go.sh - Orchestrate bundle creation for multiple OCP versions and bundle types
# Tip: 
# podman pod rm -f $(podman pod ps -q)	# Wipe all podman containers
# podman secret rm redis_pass 		# Wipe the redis secret

mkdir -p ~/tmp

# Locking mechanism using ln for atomicity
LOCK_DIR="$HOME"
BASE_NAME=$(basename "$0")
BASE_FILE="$LOCK_DIR/.$BASE_NAME"
LOCK_FILE="$LOCK_DIR/.$BASE_NAME.lock"

release_lock() {
	[ -f "$LOCK_FILE" ] && rm -f "$LOCK_FILE"
}

acquire_lock() {
	touch "$BASE_FILE"
	if ln "$BASE_FILE" "$LOCK_FILE" 2>/dev/null; then
		trap 'release_lock' EXIT INT TERM HUP
		return 0
	else
		echo "Another instance of $(basename "$0") is already running."
		exit 1
	fi
}

acquire_lock

# Resolve from the script path. A second cd of "$0" is wrong once we are already in this directory.
_go_dir="$(cd "$(dirname "$0")" && pwd)"
cd "$_go_dir"

# include_all.sh exits unless ABA_ROOT is this checkout.
REPO_ROOT="$(cd "$_go_dir/../.." && pwd)"
export ABA_ROOT="$REPO_ROOT"

source bundle.conf

# --dev flag: build bundle from dev branch (for testing dev-branch features).
# Dev bundles are NEVER uploaded to NAS — only used for local validation.
BUNDLE_NAME_FILTER=""
BUNDLE_REPLACE=0

# Parse arguments
while [[ $# -gt 0 ]]; do
	case "$1" in
		--dev)
			export GIT_BRANCH=dev
			export BUNDLE_DEV_MODE=1
			echo "*** DEV MODE: building bundles from branch 'dev' — NAS upload disabled ***"
			shift
			;;
		--name)
			BUNDLE_NAME_FILTER="$2"
			echo "*** FILTER: building only bundle type '$BUNDLE_NAME_FILTER' ***"
			shift 2
			;;
		--replace)
			export BUNDLE_REPLACE=1
			echo "*** REPLACE: rebuild even if NAS bundle exists; old dir renamed to .replaced-* at publish ***"
			shift
			;;
		--vendor)
			export BUNDLE_VENDOR="$2"
			echo "*** VENDOR: using mirror registry vendor '$BUNDLE_VENDOR' ***"
			shift 2
			;;
		-h|--help)
			cat <<-EOF
			Usage: $(basename "$0") [--dev] [--name <type>] [--replace] [--vendor <vendor>]

			Build ABA install bundles for multiple OCP versions.

			Options:
			  --dev              Build from dev branch (NAS upload disabled)
			  --name <type>      Build only the specified bundle type
			  --replace          Rebuild even if NAS bundle exists (old dir → *.replaced-* at publish)
			  --vendor <vendor>  Mirror registry vendor: omr (default), quay, docker
			  -h, --help         Show this help

			Stale *.replaced-* NAS backups (from prior --replace) are removed at
			startup when older than BUNDLE_REPLACED_TTL_HOURS (default: 24).
			This keeps a download grace window after publish without leaving
			backups forever. Skip with --dev (no NAS).

			Bundle types (--name is the short name; the title is written into README.txt):
			  release   OpenShift only, no Operators
			  ocp       OpenShift + useful day-2 Operators
			  mesh3     OpenShift + Service Mesh v3 Operators
			  opp       OpenShift + ACM, ACS, and ODF Operators
			  virt      OpenShift + OCP Virtualization + ODF
			  ai        OpenShift + OpenShift AI + GPU Operators

			Examples:
			  $(basename "$0")                        # build all bundles (production)
			  $(basename "$0") --dev                  # build all from dev branch
			  $(basename "$0") --dev --name ai        # build only AI bundle from dev
			  $(basename "$0") --replace              # rebuild all (swap old aside at publish)
			  $(basename "$0") --replace --name ai    # rebuild only AI (swap old aside at publish)
			  $(basename "$0") --vendor quay           # build all using Quay registry
			EOF
			exit 0
			;;
		*)
			echo "Unknown option: $1" >&2
			echo "Run '$(basename "$0") --help' for usage." >&2
			exit 1
			;;
	esac
done

# Remove stale --replace backups on NAS. Publish renames the previous complete
# dir to *.replaced-* immediately before the new dir is published; the next
# go.sh run cleans them after a TTL. Also matches legacy *.replacing-*.
# Override: BUNDLE_REPLACED_TTL_HOURS=48 ./go.sh ...
_cleanup_stale_replaced() {
	local ttl_h="${BUNDLE_REPLACED_TTL_HOURS:-${BUNDLE_REPLACING_TTL_HOURS:-24}}"
	local ttl_m=$(( ttl_h * 60 ))
	local cloud_dir="${CLOUD_DIR:-}"
	local d age_m removed=0 kept=0

	[[ "${BUNDLE_DEV_MODE:-}" == "1" ]] && return 0
	[[ -n "$cloud_dir" && -d "$cloud_dir" ]] || return 0

	shopt -s nullglob
	for d in "$cloud_dir"/*.replaced-* "$cloud_dir"/*.replacing-*; do
		[[ -d "$d" ]] || continue
		age_m=$(( ( $(date +%s) - $(stat -c %Y "$d") ) / 60 ))
		if (( age_m >= ttl_m )); then
			echo "REPLACE: removing stale backup (${age_m}m >= ${ttl_m}m TTL): $d"
			rm -rf "$d"
			removed=$(( removed + 1 ))
		else
			echo "REPLACE: keeping recent backup (${age_m}m < ${ttl_m}m TTL): $d"
			kept=$(( kept + 1 ))
		fi
	done
	shopt -u nullglob

	if (( removed > 0 || kept > 0 )); then
		echo "REPLACE: stale cleanup done (removed=$removed kept=$kept TTL=${ttl_h}h)"
	fi
}
_cleanup_stale_replaced

if [[ "${BUNDLE_DEV_MODE:-}" == "1" ]]; then

	# Guard: ensure the local workspace is on the dev branch.
	# Phase/test scripts run from this workspace, not from the bundle.
	_current_branch=$(git -C "$REPO_ROOT" rev-parse --abbrev-ref HEAD 2>/dev/null) || true
	if [ "$_current_branch" != "dev" ]; then
		echo "ERROR: --dev requires the workspace to be on the 'dev' branch (currently on '$_current_branch')" >&2
		exit 1
	fi
	# Warn if workspace is behind origin or has local modifications.
	# Don't auto-pull — the user may have manually copied files for testing.
	git -C "$REPO_ROOT" fetch origin dev --quiet 2>/dev/null || true
	_local=$(git -C "$REPO_ROOT" rev-parse HEAD 2>/dev/null)
	_remote=$(git -C "$REPO_ROOT" rev-parse origin/dev 2>/dev/null)
	if [ "$_local" != "$_remote" ]; then
		echo "WARNING: local dev ($_local) differs from origin/dev ($_remote)"
		echo "         Run 'git pull' if you want the latest, or ignore if testing local edits."
	fi
	if [ -n "$(git -C "$REPO_ROOT" status --porcelain 2>/dev/null)" ]; then
		echo "WARNING: workspace has uncommitted changes (local edits or manual copies)"
	fi
fi

vers_track="5.0 4.22"

which notify.sh >/dev/null && NOTIFY=1 || NOTIFY=

source "$REPO_ROOT/test/lib.sh"
source "$REPO_ROOT/scripts/include_all.sh"

# Ensure internet access via the direct interface
int_up

echo "Starting $0 at $(date)"

# Define bundle types: operator sets, short name, tests, title.
# The short name is the directory suffix. The title is what README.txt and the build log show.
#   op_sets                          name       tests                         title
arr_op_sets=();				arr_name=();	arr_tests=();			arr_title=();
arr_op_sets+=(" ");			arr_name+=(release);	arr_tests+=("");			arr_title+=("OpenShift only, no Operators");
arr_op_sets+=("ocp");			arr_name+=(ocp);	arr_tests+=("ocp");			arr_title+=("OpenShift + useful day-2 Operators");
arr_op_sets+=("ocp mesh3");		arr_name+=(mesh3);	arr_tests+=("ocp mesh3");		arr_title+=("OpenShift + Service Mesh v3 Operators");
arr_op_sets+=("ocp odf sec acm");	arr_name+=(opp);	arr_tests+=("odf acm acs");		arr_title+=("OpenShift + ACM, ACS, and ODF Operators");
arr_op_sets+=("ocp odf virt");		arr_name+=(virt);	arr_tests+=("odf virt mtv");		arr_title+=("OpenShift + OCP Virtualization + ODF");
#arr_op_sets+=("ocp odf sec");		arr_name+=(sec);	arr_tests+=("odf acs");			arr_title+=("OpenShift + ACS and ODF");
arr_op_sets+=("ocp gpu ai");		arr_name+=(ai);		arr_tests+=("ai");			arr_title+=("OpenShift + OpenShift AI + GPU Operators");

export OC_MIRROR_CACHE=$HOME
export PLAIN_OUTPUT=1
export BATCH=1

# CLI tools and ~/.aba state are NOT cleaned here -- use 'make clean' for a fresh start.
# This allows go.sh to be re-run idempotently after a failure (make resumes from markers).

# Discover latest GA z-stream per tracked minor via ABA core (Cincinnati).
# Do not curl CDN stable-$minor/release.txt — that path 404s for 5.0 even when
# 5.0.0 is GA (same lag as version tips / catalog refresh).
versions=()

for v in $vers_track
do
	echo "Checking for GA tip of stable-$v ..."
	ver=$(fetch_latest_z_version "stable" "$v" 2>/dev/null) || ver=
	# Skip empty / pre-release-only tips (bundle track wants GA).
	if [ -z "$ver" ] || _is_prerelease "$ver"; then
		echo "No stable GA release for $v yet -- skipping" >&2
		continue
	fi
	echo "  Found $ver"
	versions+=("$ver")
done

echo Clear unused images ...
podman image prune -af

list=$(echo "${versions[@]}" | tr ' ' '\n')
echo "#######################"
echo -e "Creating install bundles for versions:\n$list"
echo "#######################"
echo

for ver in "${versions[@]}"
do
	# Clear oc-mirror cache between OCP versions to reclaim disk space
	rm -rf ~/.oc-mirror/

	# Sort bundle types so the oldest (or missing) bundles are built first.
	# For each type, find the current patch version in CLOUD_DIR.
	# Missing/incomplete bundles get -1, so they're built before stale ones.
	major_ver=$(echo "$ver" | cut -d. -f1,2)
	build_order=()
	for i in "${!arr_name[@]}"; do
		_bname=${arr_name[$i]}
		current_patch=-1
		for d in "$CLOUD_DIR/${major_ver}".*-"${_bname}"; do
			if [ -d "$d" ] && [ -f "$d/README.txt" ] && [ ! -f "$d/INSTALL-BUNDLE-UPLOADING-OR-INCOMPLETE.txt" ]; then
				p=$(basename "$d" | sed "s/^${major_ver}\.\([0-9]*\)-.*/\1/")
				[ "$p" -gt "$current_patch" ] 2>/dev/null && current_patch=$p
			fi
		done
		build_order+=("$current_patch:$i")
	done
	IFS=$'\n' sorted=($(sort -t: -k1,1n <<<"${build_order[*]}")); unset IFS

	echo "Build order for $ver (oldest first): $(for e in "${sorted[@]}"; do echo -n "${arr_name[${e#*:}]}(${e%%:*}) "; done)"

	for entry in "${sorted[@]}"
	do
		i=${entry#*:}
		op_sets=${arr_op_sets[$i]}
		name=${arr_name[$i]}
		tests=${arr_tests[$i]}
		title=${arr_title[$i]}
		bundle_name="${ver}-$name"

		# --name filter: skip bundle types that don't match
		if [ -n "$BUNDLE_NAME_FILTER" ] && [ "$name" != "$BUNDLE_NAME_FILTER" ]; then
			continue
		fi

		echo
		# Skip if bundle already exists and is complete in cloud dir.
		# --replace: do not skip; keep the old NAS dir until 07-upload renames
		# it to *.replaced-* immediately before publishing the new dir.
		# In dev mode, always rebuild — we're testing dev features, not NAS state.
		cloud_bundle="$CLOUD_DIR/$bundle_name"
		if [ "${BUNDLE_DEV_MODE:-}" != "1" ] && [ "${BUNDLE_REPLACE:-}" != "1" ] && \
		   [ -d "$cloud_bundle" ] && [ ! -f "$cloud_bundle/INSTALL-BUNDLE-UPLOADING-OR-INCOMPLETE.txt" ] && [ -f "$cloud_bundle/README.txt" ]; then
			echo "Install bundle already exists: $cloud_bundle -- skipping"
			continue
		fi
		if [ "${BUNDLE_REPLACE:-}" = "1" ] && [ -d "$cloud_bundle" ] && [ -f "$cloud_bundle/README.txt" ]; then
			echo "REPLACE: will rebuild $bundle_name (existing NAS dir kept until publish)"
		fi

		echo "Running: make VER=$ver NAME=$name TITLE=\"$title\" OP_SETS=\"$op_sets\" TESTS=\"$tests\" BUNDLE_VENDOR=$BUNDLE_VENDOR"
		sleep 1
		if ! time make VER="$ver" NAME="$name" TITLE="$title" OP_SETS="$op_sets" TESTS="$tests"; then
			echo "##################################################" >&2
			echo "FAILED: bundle $bundle_name ($title) at $(date)" >&2
			echo "##################################################" >&2
			_build_log="$WORK_DIR/bundle-build.log"
			echo "Showing last 20 log lines:" >&2
			tail -20 "$_build_log" 2>/dev/null >&2
			[ "$NOTIFY" ] && echo -e "FAILED: bundle $bundle_name ($title)\n\n$(tail -20 "$_build_log" 2>/dev/null)" | notify.sh "Bundle FAILED: $bundle_name at $(date)"
			echo "Quitting $0 at $(date)"
			exit 1
		fi

		# Run cleanup after each successful bundle (separate target).
		# In dev mode, skip marker cleanup so work dirs stay inspectable.
		if [ "${BUNDLE_DEV_MODE:-}" != "1" ]; then
			if ! make VER="$ver" NAME="$name" OP_SETS="$op_sets" TESTS="$tests" clean; then
				echo "WARNING: cleanup failed for $bundle_name -- next run's 00-setup.sh will retry" >&2
			fi
		else
			echo "DEV MODE: skipping marker cleanup — work dirs preserved"
		fi

		echo "=== Bundle $bundle_name ($title) completed at $(date) ==="
		if [ "${BUNDLE_DEV_MODE:-}" == "1" ]; then
			read -p "Press Enter to continue to the next bundle..."
		fi
	done
done

{
	date
	for d in "$CLOUD_DIR"/[0-9]*; do
		[ -d "$d" ] && du -h -s "$d"
	done
	echo
} | tee -a ~/tmp/install-bundle-size.txt

[ "$NOTIFY" ] && echo "Completed at $(date)" | tee >(notify.sh "$0:")
