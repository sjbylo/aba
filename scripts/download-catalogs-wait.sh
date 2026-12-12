#!/bin/bash
# Wait for operator catalog downloads to complete (blocking)
# Used by mirror/Makefile 'catalogs-wait' target

set -eo pipefail

# CWD is set by mirror/Makefile to the correct mirror directory

# Enable INFO messages by default when called directly from make
# (unless explicitly disabled by parent process via --quiet)
[ -z "${INFO_ABA+x}" ] && export INFO_ABA=1

[ -n "${ABA_ROOT:-}" ] || { echo "Always run aba, abatui or make commands. Otherwise set/export ABA_ROOT first" >&2; exit 1; }
source "$ABA_ROOT/scripts/include_all.sh"
# Indexes exist only so ABA can write the ImageSet file.
# This wait does not call wait_for_all_catalogs. A task that was never
# started makes run_once -w fail, so return before that wait.
aba_isc_is_user_managed "$(_aba_isc_file)" && exit 0
aba_debug "Starting: $0 $* in $PWD"

# Get OCP version from aba.conf
source <(normalize-aba-conf)
verify-aba-conf || aba_abort "$_ABA_CONF_ERR"

# Read mirror.conf for ocp_upgrade_to (if set)
[ -s mirror.conf ] && source <(normalize-mirror-conf)

# Build version list (current + target if cross-minor upgrade)
read -ra _versions_to_wait <<< "$(_catalog_versions_to_mirror)"

# Populate .index/ from shipped catalogs if live versions don't exist yet.
# .index/ is an empty directory in the repo. mirror/.index links to it.
_populate_shipped_indexes

# If all catalog indexes already exist (shipped or previously downloaded),
# kick off background refreshes but don't block.
_have_all=true
for _ver in "${_versions_to_wait[@]}"; do
	for catalog in $(dist_catalogs); do
		[[ -s "$ABA_ROOT/.index/${catalog}-index-v${_ver}" ]] || { _have_all=false; break 2; }
	done
done

if [[ "$_have_all" == true ]]; then
	if check_internet_connectivity aba quiet 2>/dev/null; then
		# Internet available — ensure downloads started (no-op if already running)
		for _ver in "${_versions_to_wait[@]}"; do
			download_all_catalogs "$_ver" >/dev/null 2>&1 || true
		done
		# The refresh keeps running. The image set writer does not open the
		# indexes when operators are excluded, or when ops and op_sets are empty.
		if [ -n "${excl_operators:-}" ] || { [ -z "${ops:-}" ] && [ -z "${op_sets:-}" ]; }; then
			exit 0
		fi
	else
		# No internet — existing catalogs are all we have
		aba_success "All operator catalogs ready for $(dist_display) ${_versions_to_wait[*]} (cached)"
		exit 0
	fi
fi

# Wait: catalogs started by download_all_catalogs() in include_all.sh
# Skip run_once validation when all catalog files already exist -- validation
# re-runs the full download command (podman pull + extract), adding ~40s overhead.
# When files are missing (_have_all=false), validation still runs and self-heals.
_skip_val=""
[[ "$_have_all" == true ]] && _skip_val="-S"

# Mark the catalogs row when this wait will block. Shipped indexes make
# _have_all true while a live refresh is still running, and a pure cache
# hit (every task already finished) stays unmarked.
# PLAN is emitted by _progress_plan-sync Makefile target (scripts/progress-plan.sh)
_catalogs_progress=false
if [[ "$_have_all" != true ]]; then
	_catalogs_progress=true
else
	for _ver in "${_versions_to_wait[@]}"; do
		for catalog in $(dist_catalogs); do
			if ! run_once -p -i "catalog:${_ver}:${catalog}"; then
				_catalogs_progress=true
				break 2
			fi
		done
	done
fi
# The operator does not need the catalog names. One line is enough.
if [[ "$_catalogs_progress" == true ]]; then
	aba_info "Refreshing catalogs for $(dist_display) ${_versions_to_wait[*]}."
fi
[[ "$_catalogs_progress" == true ]] && aba_progress "START|catalogs_dl"

for _ver in "${_versions_to_wait[@]}"; do
	for catalog in $(dist_catalogs); do
		task_id="catalog:${_ver}:${catalog}"

		# -q keeps "Waiting" and the process id off the operator's screen.
		if ! run_once -p -i "$task_id"; then
			_pid=""
			_ro_dir="${RUN_ONCE_DIR:-$HOME/.aba/runner}/$task_id"
			[ -s "$_ro_dir/pid" ] && _pid=$(<"$_ro_dir/pid")
			aba_debug "catalog ${_ver} ${catalog}${_pid:+ pid $_pid}"
		fi
		if ! run_once $_skip_val -q -w -i "$task_id"; then
			[[ "$_catalogs_progress" == true ]] && aba_progress "FAIL|catalogs_dl"
			# Full stderr + run_once history (do not head -20 — that hid catalog.json
			# and the empty-index diagnostic in the shared-.downloading race).
			_ro_dir="${RUN_ONCE_DIR:-$HOME/.aba/runner}/$task_id"
			error_output=$(
				echo "--- run_once history ($task_id) ---"
				if [[ -f "$_ro_dir/history" ]]; then
					tail -40 "$_ro_dir/history"
				else
					echo "(no history)"
				fi
				echo "--- log.err ---"
				run_once -e -i "$task_id"
			)
			aba_abort "Failed to download ${catalog} catalog for $(dist_display) ${_ver}" \
				"Error details from download task:" \
				"$error_output"
		fi
	done
done

[[ "$_catalogs_progress" == true ]] && aba_progress "DONE|catalogs_dl"

aba_success "All operator catalogs ready for $(dist_display) ${_versions_to_wait[*]}"
