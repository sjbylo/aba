#!/usr/bin/env bash
# A running suite can be queued at the front with reschedule --force.
# No pools and no SSH.

set -euo pipefail

_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
_E2E_DIR="$(cd "$_SCRIPT_DIR/.." && pwd)"

pass=0
fail=0
_assert() {
	local desc="$1"; shift
	if "$@"; then
		echo "  PASS: $desc"
		pass=$(( pass + 1 ))
	else
		echo "  FAIL: $desc"
		fail=$(( fail + 1 ))
	fi
}

export E2E_TMUX_SESSION=e2e-suite
export E2E_RC_PREFIX=/tmp/e2e-suite-test-inject
export E2E_DISPATCH_STATE=/tmp/e2e-dispatch-state-test-inject.txt
export E2E_INJECT_QUEUE=/tmp/e2e-inject-test-inject.txt
export E2E_FORCE_RERUN=/tmp/e2e-force-rerun-test-inject.txt
export E2E_FORCED_DISPATCH=/tmp/e2e-forced-dispatch-test-inject.txt
export E2E_SUITE_HISTORY=/tmp/e2e-suite-history-test-inject
export CLI_POOL_LIST="1 2 3 4"
export NOTIFY_CMD=/bin/true
export VM_BASE_DOMAIN=example.com

_essh() { return 0; }
_escp() { return 0; }
_ssh_con() { return 0; }
_con_target() { echo "root@con${1}.example.com"; }
_dis_target() { echo "root@dis${1}.example.com"; }
_wait_for_ssh() { return 0; }
_e2e_process_cleanup_dir() { return 0; }
sync_harness() { return 0; }
sync_extras() { return 0; }
sync_source() { return 0; }
sync_dis_aba() { return 0; }
_make_source_tar() { echo "/dev/null"; }
_export_pool_ssh_users() { :; }
_run_cleanup_on_host() { return 0; }
_process_pool_cleanup_files() { return 0; }
_is_running_on_external_pool() { return 1; }
_refresh_external_running() { :; }
_recheck_unreachable_pools() { :; }
_collect_pool_logs() { :; }
_check_hung() { :; }
_notify_periodic_status() { :; }
_e2e_pool_in_service() { return 0; }
_dispatch_pool_list() { echo "1 2 3 4"; }

source "$_E2E_DIR/lib/constants.sh"
source "$_E2E_DIR/lib/dispatcher.sh"

# The real external-pool check is empty unless a scan filled it.
_is_running_on_external_pool() { return 1; }

declare -A _busy_pools=()
declare -A _results=()
declare -A _result_pool=()
declare -A _external_running=()
declare -a _work_queue=()
declare -a suites_to_run=()
declare -a _started=()
_queue_idx=0
_inj_count=0

_dispatch_suite() {
	local pool="$1" suite="$2"
	_started+=("${pool}:${suite}")
	_busy_pools[$pool]="$suite"
	return 0
}
_find_free_pool() {
	local _p
	for _p in 1 3 4; do
		if [ -z "${_busy_pools[$_p]:-}" ]; then
			printf '%s\n' "$_p"
			return 0
		fi
	done
	return 1
}

_busy_pools[2]=airgapped-local-reg
_work_queue=(config-validation vsphere-preflight)

_inject_suite_line airgapped-local-reg
_assert "plain reschedule skips the active suite" \
	test "${#_work_queue[@]}" -eq 2
_assert "plain reschedule leaves config-validation first" \
	test "${_work_queue[0]}" = config-validation

_inject_suite_line +airgapped-local-reg
_assert "force queues the active suite" \
	test "${_work_queue[0]}" = airgapped-local-reg
_assert "the suites behind it stay" \
	test "${_work_queue[1]}" = config-validation

_dispatch_available
_assert "a free pool does not start a second copy" \
	test "${_started[0]:-}" != "1:airgapped-local-reg"
_assert "the next pending suite starts" \
	test "${_started[0]:-}" = "1:config-validation"
_assert "the active name stays at the front" \
	test "${_work_queue[$_queue_idx]}" = airgapped-local-reg

unset '_busy_pools[2]'
_record_result airgapped-local-reg 0
_assert "the finished run does not count as already passed" \
	test -z "${_results[airgapped-local-reg]:-}"

_started=()
_find_free_pool() {
	local _p
	for _p in 1 3 4; do
		if [ -z "${_busy_pools[$_p]:-}" ]; then
			printf '%s\n' "$_p"
			return 0
		fi
	done
	return 1
}
_dispatch_available
_assert "the queued copy starts after the active run" \
	test "${_started[0]:-}" = "3:airgapped-local-reg" -o "${_started[0]:-}" = "1:airgapped-local-reg" -o "${_started[0]:-}" = "4:airgapped-local-reg"

echo
echo "Results: $pass passed, $fail failed"
exit "$fail"
