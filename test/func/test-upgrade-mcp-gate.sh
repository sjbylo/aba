#!/bin/bash
# Test: upgrade waits for MachineConfigPools before it triggers
# Regression: day-2 re-applies IDMS/ITMS, a pool starts to roll, and the
# upgrade must not start while a non-paused pool is updating or degraded.
# Also: upgrade runs day-2 without the custom manifests.
# The code under test is extracted from the scripts and run with stubs.
# Tier: unit (no network; oc is a stub)

cd "$(dirname "$0")/../.." || exit 1
export ABA_ROOT=$PWD

pass=0
fail=0
_pass() { pass=$(( pass + 1 )); printf "  \033[32mPASS\033[0m  %s\n" "$*"; }
_fail() { fail=$(( fail + 1 )); printf "  \033[31mFAIL\033[0m  %s\n" "$*"; }

echo "=== Upgrade MachineConfigPool gate ==="

if ! command -v jq >/dev/null 2>&1; then
	echo "jq is required"
	exit 1
fi

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

# Fixtures: a healthy master plus one worker, with the structure of real
# "oc get mcp -o json" output. The first argument is the fixture name.
# paused or updated "none" leaves the field or the condition out.
_pool() {
	local name="$1" paused="$2" updated="$3" updating="$4" degraded="$5"
	local spec="{\"paused\":$paused}" cond=""
	[ "$paused" = none ] && spec="{}"
	[ "$updated" = none ] || cond="{\"type\":\"Updated\",\"status\":\"$updated\"},"
	printf '{"metadata":{"name":"%s"},"spec":%s,"status":{"conditions":[%s{"type":"RenderDegraded","status":"False"},{"type":"NodeDegraded","status":"False"},{"type":"Degraded","status":"%s"},{"type":"Updating","status":"%s"}]}}' \
		"$name" "$spec" "$cond" "$degraded" "$updating"
}
_fixture() {
	local file="$TMP/$1.json"
	shift
	printf '{"kind":"List","items":[%s,%s]}\n' "$(_pool master false True False False)" "$(_pool worker "$@")" > "$file"
}
#                         paused updated updating degraded
_fixture ready            false  True    False    False
_fixture updating         false  False   True     False
_fixture stale            false  True    True     False
_fixture nopaused         none   False   True     False
_fixture paused           true   False   True     False
_fixture degraded         false  False   False    True
_fixture updated-degraded false  True    False    True
_fixture paused-degraded  true   False   False    True
_fixture noupdated        false  none    False    False
_fixture unknown          false  True    Unknown  False
_fixture blip             false  True    False    False
echo '{"kind":"List","items":[]}' > "$TMP/empty.json"

# --- The gate, up to and including the message that announces the trigger ---
sed -n '/^[[:space:]]*_mcp_ready()/,/aba_info "Triggering cluster upgrade/p' scripts/cluster-upgrade.sh > "$TMP/gate.sh"

# Run the gate. Sets RUN_RC, RUN_RAW (one-line trace) and RUN_OUT (without
# the oc calls and errors).
# $1: pools on each poll of the rollout-start wait (max 60 s).
# $2: pools on each poll of the rollout wait (max 1800 s).
# A number instead of a pool interrupts the wait with that rc, while the pools
# become ready. $3: opt_force. $4: opt_skip_day2. $5: image_source.
# Pools "ocfail": every read fails. Pools "blip": ready, but the first read fails.
_run_gate() {
	RUN_RAW=$(
		exec 3>&1 2>&1
		POOLS="${1%% *}" START_POLLS="$1" ROLL_POLLS="$2" opt_force="$3" opt_skip_day2="$4"
		image_source="${5:-mirror}" target_ver=4.20.1
		# fd 3, because the gate captures the output of oc.
		oc() {
			echo OC >&3
			if [ "$POOLS" = ocfail ] || { [ "$POOLS" = blip ] && [ ! -e "$TMP/blipped" ]; }; then
				touch "$TMP/blipped"
				echo REFUSED >&2
				return 1
			fi
			cat "$TMP/$POOLS.json"
		}
		image_source_is_mirror() { [ "$image_source" = mirror ]; }
		aba_info() { echo TRIGGER; }
		aba_warn() { echo WARN; }
		aba_cmd() { echo "aba $*"; }
		aba_abort() { echo "ABORT $*"; exit 1; }
		aba_progress() { echo "$*"; }
		aba_wait_show() {
			local polls="$ROLL_POLLS" next
			[ "$3" -eq 60 ] && polls="$START_POLLS"
			echo "WAIT $2 $3"
			for next in $polls; do
				case "$next" in
					[0-9]*) POOLS=ready; return "$next" ;;
				esac
				POOLS=$next
				if eval "$4"; then return 0; fi
			done
			return 1
		}
		set -e
		. "$TMP/gate.sh"
	)
	RUN_RC=$?
	RUN_RAW=${RUN_RAW//$'\n'/ }
	RUN_OUT=${RUN_RAW//OC /}
	RUN_OUT=${RUN_OUT//REFUSED /}
}

# $2: wanted rc. $3: wanted trace (glob) after the start of the TUI step. The rest goes to _run_gate.
_check_gate() {
	local label="$1" rc="$2" want="START|ug_trigger $3"
	shift 3
	_run_gate "$@"
	# shellcheck disable=SC2053  # want is a glob
	if [ "$RUN_RC" -eq "$rc" ] && [[ "$RUN_OUT" == $want ]]; then
		_pass "$label"
	else
		_fail "$label (rc=$RUN_RC, want $rc; trace: $RUN_OUT)"
	fi
}

not_ready="ABORT Upgrade not started: MachineConfigPools are not ready, or the wait was interrupted."
hint="Check with: *Re-run 'aba upgrade --to 4.20.1' when all pools show UPDATED=True."
start="WAIT 5 60"
roll="WAIT 15 1800"

echo "Test 1: the upgrade triggers only when the pools are ready"
_check_gate "no rollout starts: triggers after the start wait" 0 "$start TRIGGER" "ready ready"
_check_gate "rollout starts late: seen and waited for" 0 "$start $roll TRIGGER" "ready ready updating" "updating ready"
_check_gate "first read fails, rollout starts late: still seen" 0 "$start $roll TRIGGER" "blip ready updating" "updating ready"
_check_gate "connected cluster: no start wait" 0 "TRIGGER" ready "" "" "" direct
_check_gate "--skip-day2, ready: no wait" 0 "TRIGGER" ready "" "" 1
_check_gate "--skip-day2, updating: no start wait, pools still checked" 0 "$roll TRIGGER" updating ready "" 1
_check_gate "Updated=True and Updating=True: waits" 0 "$start $roll TRIGGER" stale ready
_check_gate "no spec.paused, updating: waits" 0 "$start $roll TRIGGER" nopaused ready
_check_gate "paused pool updating: ignored" 0 "$start TRIGGER" paused
_check_gate "paused pool degraded: ignored" 0 "$start TRIGGER" paused-degraded

echo "Test 2: the upgrade stops when the pools do not get ready"
_check_gate "degraded at the start: no rollout wait, pool named" 1 "$start $not_ready Degraded: worker $hint" degraded
_check_gate "Updated=True and Degraded=True: pool named" 1 "$start $not_ready Degraded: worker $hint" updated-degraded
# The poll after "degraded" would be ready: the wait must end before it.
_check_gate "degrades during the wait: wait ends, pool named" 1 "$start $roll $not_ready Degraded: worker $hint" updating "updating degraded ready"
_check_gate "timeout" 1 "$start $roll $not_ready $hint" updating "updating updating"
_check_gate "Ctrl-C in the start wait: no second wait" 1 "$start $not_ready $hint" "ready 130"
_check_gate "Ctrl-C in the rollout wait, pools ready afterwards" 1 "$start $roll $not_ready $hint" updating "updating 130"
_check_gate "oc fails" 1 "$start $roll $not_ready $hint" ocfail ocfail
case "$RUN_RAW" in
	*REFUSED*) _pass "the oc error is shown" ;;
	*) _fail "the oc error is hidden ($RUN_RAW)" ;;
esac
_check_gate "no pools" 1 "$start $roll $not_ready $hint" empty empty
_check_gate "no Updated condition" 1 "$start $roll $not_ready $hint" noupdated noupdated
_check_gate "Updated=True and Updating=Unknown" 1 "$start $roll $not_ready $hint" unknown unknown

echo "Test 3: --force skips the gate"
_check_gate "--force: warns and triggers" 0 "WARN TRIGGER" updating "" --force
case "$RUN_RAW" in
	*OC*) _fail "--force still reads the pools ($RUN_RAW)" ;;
	*) _pass "--force does not read the pools" ;;
esac

# --- day2.sh: the option line and the custom manifests block ---
{
	sed -n '/^opt_skip_manifests=/,/--skip-manifests/p' scripts/day2.sh
	sed -n '/^if find "\$PWD\/day2-custom-manifests"/,/^fi/p' scripts/day2.sh
} > "$TMP/manifests.sh"
mkdir -p "$TMP/cluster/day2-custom-manifests/01-wave"
echo "kind: ConfigMap" > "$TMP/cluster/day2-custom-manifests/01-wave/cm.yaml"

# $2: wanted trace (glob). The rest are the arguments of day2.sh.
_check_manifests() {
	local label="$1" want="$2" out
	shift 2
	out=$(
		exec 2>&1
		cd "$TMP/cluster" || exit 1
		aba_info() { echo "INFO $*"; }
		aba_cmd() { echo "aba $*"; }
		aba_progress() { echo "$*"; }
		apply_custom_manifests() { echo APPLIED; }
		set -e
		. "$TMP/manifests.sh"
	)
	out=${out//$'\n'/ }
	# shellcheck disable=SC2053  # want is a glob
	if [[ "$out" == $want ]]; then
		_pass "$label"
	else
		_fail "$label (trace: $out)"
	fi
}

echo "Test 4: day2.sh applies custom manifests, except with --skip-manifests"
_check_manifests "no option: applied" "START|manifests APPLIED DONE|manifests"
_check_manifests "--skip-manifests: hint only" "INFO *'aba day2'* NOOP|manifests" --skip-manifests

echo "Test 5: only the upgrade passes --skip-manifests"
for _script in day2.sh day2-config-osus.sh; do
	if grep -qF "\"\$ABA_ROOT/scripts/$_script\" --skip-manifests || exit 1" scripts/cluster-upgrade.sh; then
		_pass "cluster-upgrade.sh passes it to $_script"
	else
		_fail "cluster-upgrade.sh does not pass it to $_script"
	fi
done
if grep -qF '"$ABA_ROOT/scripts/day2.sh" "$@" || exit 1' scripts/day2-config-osus.sh; then
	_pass "day2-config-osus.sh forwards its arguments to day2.sh"
else
	_fail "day2-config-osus.sh does not forward its arguments to day2.sh"
fi
if grep -qF '$ABA_ROOT/scripts/day2.sh || _rc=$?' scripts/aba.sh && ! grep -qF -e '--skip-manifests' scripts/aba.sh; then
	_pass "aba day2 passes no option"
else
	_fail "aba day2 passes an option to day2.sh"
fi

echo ""
echo "Results: $pass passed, $fail failed"
exit "$fail"
