#!/bin/bash
# Test: run_once -O re-runs a successful task when a recorded output is missing.
# A call with no -O keeps today's behavior. Empty -O is ignored.
# Missing means the path does not exist (dangling symlink included).
# An empty file, a wrong-content file, a directory, and a live symlink count
# as present. Only exit code 0 is invalidated. -S does not skip the check.

set -u
cd "$(dirname "$0")/../.." || exit 1
export ABA_ROOT=$PWD
source scripts/include_all.sh
trap - ERR

pass=0
fail=0
_pass() { pass=$(( pass + 1 )); printf "  \033[32mPASS\033[0m  %s\n" "$*"; }
_fail() { fail=$(( fail + 1 )); printf "  \033[31mFAIL\033[0m  %s\n" "$*"; }

export RUN_ONCE_DIR
RUN_ONCE_DIR="$(mktemp -d "${TMPDIR:-/tmp}/aba-run-once-output.XXXXXX")"
TEST_DIR="$(mktemp -d "${TMPDIR:-/tmp}/aba-run-once-output-files.XXXXXX")"
HOLD_PID=""
ID=""
COUNT=""
OUT=""

# Appends one counter line, then writes "data" to every remaining path.
WRITE_FILES='echo x >> "$1"; shift; for f in "$@"; do mkdir -p "$(dirname "$f")"; printf data > "$f"; done'

cleanup() {
	if [[ -n "$HOLD_PID" ]]; then
		pkill -P "$HOLD_PID" 2>/dev/null || true
		kill "$HOLD_PID" 2>/dev/null || true
		wait "$HOLD_PID" 2>/dev/null || true
	fi
	rm -rf "$RUN_ONCE_DIR" "$TEST_DIR"
}
trap cleanup EXIT

_nlines() {
	local f="$1" n=0
	if [[ -f "$f" ]]; then
		n=$(wc -l < "$f" | tr -d '[:space:]')
	fi
	echo "${n:-0}"
}

_started() {
	local n
	n=$(grep -c ' STARTED ' "$RUN_ONCE_DIR/$1/history" 2>/dev/null || true)
	echo "${n:-0}"
}

_validated() {
	local n
	n=$(grep -c ' VALIDATE ' "$RUN_ONCE_DIR/$1/history" 2>/dev/null || true)
	echo "${n:-0}"
}

_stored() {
	if [[ -f "$RUN_ONCE_DIR/$1/output" ]]; then
		cat "$RUN_ONCE_DIR/$1/output"
	fi
}

# Poll the counter. A following wait must not be what proves a start re-ran.
_poll_count() {
	local f="$1" want="$2" i n
	for i in $(seq 1 40); do
		n=$(_nlines "$f")
		[[ "$n" -ge "$want" ]] && return 0
		sleep 0.05
	done
	return 1
}

_poll_exit() {
	local id="$1" i
	for i in $(seq 1 40); do
		[[ -f "$RUN_ONCE_DIR/$id/exit" ]] && return 0
		sleep 0.05
	done
	return 1
}

# Absolute OUT only. Stored text must match that path, so a relative path
# cannot hide a missing cwd resolution.
_setup_ok() {
	local suf="$1" out="$2" rc stored
	ID="test:out:$suf"
	COUNT="$TEST_DIR/$suf.count"
	OUT="$out"
	: > "$COUNT"
	run_once -w -S -i "$ID" -O "$out" -- bash -c "$WRITE_FILES" _ "$COUNT" "$out"
	rc=$?
	stored="$(_stored "$ID")"
	if [[ "$rc" -eq 0 && -e "$out" && "$stored" == "$out" && "$(_nlines "$COUNT")" -eq 1 && "$(_started "$ID")" -eq 1 ]]; then
		_pass "$suf: first -O run wrote the file and stored the absolute path"
		return 0
	fi
	_fail "$suf: setup rc=$rc stored='$stored' count=$(_nlines "$COUNT") started=$(_started "$ID")"
	return 1
}

echo "=== run_once -O output paths ==="
echo "RUN_ONCE_DIR=$RUN_ONCE_DIR"

echo
echo "--- 1. No -O: a deleted file does not invalidate start, peek, or wait -S ---"
ID="test:out:no-o"
COUNT="$TEST_DIR/no-o.count"
OUT="$TEST_DIR/no-o.out"
: > "$COUNT"
run_once -w -S -i "$ID" -- bash -c "$WRITE_FILES" _ "$COUNT" "$OUT"
if [[ "$(_nlines "$COUNT")" -eq 1 && -e "$OUT" && ! -f "$RUN_ONCE_DIR/$ID/output" ]]; then
	_pass "no -O: task succeeded and stored no output list"
else
	_fail "no -O: setup count=$(_nlines "$COUNT") output_list=$([[ -f "$RUN_ONCE_DIR/$ID/output" ]] && echo yes || echo no)"
fi
rm -f "$OUT"
run_once -i "$ID" -- bash -c "$WRITE_FILES" _ "$COUNT" "$OUT"
if [[ "$(_nlines "$COUNT")" -eq 1 && "$(_started "$ID")" -eq 1 && -f "$RUN_ONCE_DIR/$ID/exit" && ! -e "$OUT" ]]; then
	_pass "no -O: start skipped after the file was deleted"
else
	_fail "no -O: start count=$(_nlines "$COUNT") started=$(_started "$ID")"
fi
if run_once -p -i "$ID"; then
	_pass "no -O: peek still reports complete"
else
	_fail "no -O: peek returned non-zero"
fi
if run_once -w -S -i "$ID"; then
	if [[ "$(_nlines "$COUNT")" -eq 1 && ! -e "$OUT" && -f "$RUN_ONCE_DIR/$ID/exit" ]]; then
		_pass "no -O: wait -S did not re-run"
	else
		_fail "no -O: wait -S count=$(_nlines "$COUNT")"
	fi
else
	_fail "no -O: wait -S returned non-zero"
fi
# Plain wait still self-heals. That re-run is the old validation, not -O.
# Exit stays in place, so the command runs once (VALIDATE), not as a new start.
if run_once -w -i "$ID"; then
	if [[ "$(_nlines "$COUNT")" -eq 2 && -e "$OUT" && "$(_started "$ID")" -eq 1 && "$(_validated "$ID")" -eq 1 ]]; then
		_pass "no -O: plain wait still self-heals exactly once"
	else
		_fail "no -O: plain wait count=$(_nlines "$COUNT") started=$(_started "$ID") validated=$(_validated "$ID")"
	fi
else
	_fail "no -O: plain wait returned non-zero"
fi

echo
echo "--- 2. Present output: a later start, peek, and wait -S do not run ---"
if _setup_ok present "$TEST_DIR/present.out"; then
	run_once -i "$ID" -O "$OUT" -- bash -c "$WRITE_FILES" _ "$COUNT" "$OUT"
	if run_once -p -i "$ID" && run_once -w -S -i "$ID"; then
		if [[ "$(_nlines "$COUNT")" -eq 1 && "$(_started "$ID")" -eq 1 && -f "$RUN_ONCE_DIR/$ID/exit" ]]; then
			_pass "present file: start, peek, and wait -S skipped"
		else
			_fail "present file: count=$(_nlines "$COUNT") started=$(_started "$ID")"
		fi
	else
		_fail "present file: peek or wait -S returned non-zero"
	fi
fi

echo
echo "--- 3. Deleted file: start itself re-runs (no following wait) ---"
if _setup_ok start "$TEST_DIR/start.out"; then
	rm -f "$OUT"
	run_once -i "$ID" -O "$OUT" -- bash -c "$WRITE_FILES" _ "$COUNT" "$OUT"
	if _poll_count "$COUNT" 2 && _poll_exit "$ID"; then
		if [[ "$(_nlines "$COUNT")" -eq 2 && "$(_started "$ID")" -eq 2 && -e "$OUT" && "$(cat "$RUN_ONCE_DIR/$ID/exit")" == "0" ]]; then
			_pass "start re-ran once and recreated the file"
		else
			_fail "start re-run count=$(_nlines "$COUNT") started=$(_started "$ID") exit=$(cat "$RUN_ONCE_DIR/$ID/exit" 2>/dev/null)"
		fi
	else
		_fail "start re-run did not finish (count=$(_nlines "$COUNT"))"
	fi
fi

echo
echo "--- 4. Deleted file: peek drops the success and does not run the command ---"
if _setup_ok peek "$TEST_DIR/peek.out"; then
	rm -f "$OUT"
	run_once -p -i "$ID"
	prc=$?
	if [[ "$prc" -ne 0 && "$(_nlines "$COUNT")" -eq 1 && ! -f "$RUN_ONCE_DIR/$ID/exit" && "$(_stored "$ID")" == "$OUT" ]]; then
		_pass "peek returned non-zero, left the counter, and cleared exit"
	else
		_fail "peek rc=$prc count=$(_nlines "$COUNT") exit=$([[ -f "$RUN_ONCE_DIR/$ID/exit" ]] && echo yes || echo no) stored='$(_stored "$ID")'"
	fi
	erc=0
	got=$(run_once -E -i "$ID" 2>/dev/null) || erc=$?
	if [[ "$erc" -ne 0 && -z "$got" && "$(_nlines "$COUNT")" -eq 1 ]]; then
		_pass "get_exit reports nothing after peek cleared the success"
	else
		_fail "get_exit rc=$erc got='$got'"
	fi
fi

echo
echo "--- 5. Deleted file: wait -S re-runs, including with no command on the command line ---"
if _setup_ok waitcmd "$TEST_DIR/waitcmd.out"; then
	rm -f "$OUT"
	if run_once -q -w -S -i "$ID"; then
		if [[ "$(_nlines "$COUNT")" -eq 2 && "$(_started "$ID")" -eq 2 && -e "$OUT" && "$(_validated "$ID")" -eq 0 ]]; then
			_pass "wait -S with no command reloaded cmd.sh and ran once"
		else
			_fail "wait -S count=$(_nlines "$COUNT") started=$(_started "$ID") validated=$(_validated "$ID")"
		fi
	else
		_fail "wait -S returned non-zero"
	fi
	rm -f "$OUT"
	if run_once -q -w -S -i "$ID" -- bash -c "$WRITE_FILES" _ "$COUNT" "$OUT"; then
		if [[ "$(_nlines "$COUNT")" -eq 3 && -e "$OUT" ]]; then
			_pass "wait -S with an explicit command re-ran once"
		else
			_fail "wait -S explicit count=$(_nlines "$COUNT")"
		fi
	else
		_fail "wait -S explicit returned non-zero"
	fi
fi

echo
echo "--- 6. Deleted file: plain wait restarts, then the old self-heal runs the command again ---"
if _setup_ok plainwait "$TEST_DIR/plainwait.out"; then
	rm -f "$OUT"
	if run_once -q -w -i "$ID"; then
		if [[ "$(_nlines "$COUNT")" -eq 3 && "$(_started "$ID")" -eq 2 && "$(_validated "$ID")" -eq 1 && -e "$OUT" ]]; then
			_pass "plain wait restarted once and validated once"
		else
			_fail "plain wait count=$(_nlines "$COUNT") started=$(_started "$ID") validated=$(_validated "$ID")"
		fi
	else
		_fail "plain wait returned non-zero"
	fi
fi

echo
echo "--- 7. Two -O paths: one missing sibling re-runs; both present does not ---"
ID="test:out:two"
COUNT="$TEST_DIR/two.count"
A="$TEST_DIR/two-a"
B="$TEST_DIR/two-b"
: > "$COUNT"
run_once -i "$ID" -w -S -O "$A" -O "$B" -- bash -c "$WRITE_FILES" _ "$COUNT" "$A" "$B"
_paths=()
[[ -f "$RUN_ONCE_DIR/$ID/output" ]] && mapfile -t _paths < "$RUN_ONCE_DIR/$ID/output"
if [[ "$(_nlines "$COUNT")" -eq 1 && -e "$A" && -e "$B" && "${#_paths[@]}" -eq 2 && "${_paths[0]}" == "$A" && "${_paths[1]}" == "$B" ]]; then
	_pass "two paths stored in order, one per line"
else
	_fail "two-path setup count=$(_nlines "$COUNT") lines=${#_paths[@]} first='${_paths[0]:-}' second='${_paths[1]:-}'"
fi
rm -f "$A"
if run_once -q -w -S -i "$ID"; then
	if [[ "$(_nlines "$COUNT")" -eq 2 && -e "$A" && -e "$B" ]]; then
		_pass "deleting the first sibling re-ran once and restored both"
	else
		_fail "sibling re-run count=$(_nlines "$COUNT")"
	fi
else
	_fail "sibling wait -S returned non-zero"
fi
if run_once -q -w -S -i "$ID" && [[ "$(_nlines "$COUNT")" -eq 2 ]]; then
	_pass "both files present: wait -S did not run"
else
	_fail "both present count=$(_nlines "$COUNT")"
fi
rm -f "$B"
run_once -p -i "$ID"
prc=$?
if [[ "$prc" -ne 0 && "$(_nlines "$COUNT")" -eq 2 && ! -f "$RUN_ONCE_DIR/$ID/exit" ]]; then
	_pass "deleting the second sibling makes peek fail without running"
else
	_fail "second sibling peek rc=$prc count=$(_nlines "$COUNT")"
fi

echo
echo "--- 8. Relative -O resolves against the saved cwd, not the caller's cwd ---"
WORK="$TEST_DIR/work"
mkdir -p "$WORK/sub"
ID="test:out:rel"
COUNT="$TEST_DIR/rel.count"
: > "$COUNT"
(
	cd "$WORK" || exit 1
	run_once -w -S -i "$ID" -O "sub/file" -- bash -c "$WRITE_FILES" _ "$COUNT" "$WORK/sub/file"
)
if [[ "$(_stored "$ID")" == "$WORK/sub/file" && -e "$WORK/sub/file" && "$(_nlines "$COUNT")" -eq 1 ]]; then
	_pass "relative -O stored as an absolute path under the saved cwd"
else
	_fail "relative store got='$(_stored "$ID")'"
fi
echo data > "$WORK/other.out"
(
	cd /tmp || exit 1
	run_once -p -i "$ID" -O "other.out"
)
prc=$?
if [[ "$prc" -eq 0 && "$(_stored "$ID")" == "$WORK/other.out" && ! -e /tmp/other.out && "$(_nlines "$COUNT")" -eq 1 ]]; then
	_pass "later relative -O from /tmp resolved against the saved cwd"
else
	_fail "later relative rc=$prc stored='$(_stored "$ID")' count=$(_nlines "$COUNT")"
fi
rm -f "$WORK/other.out"
(
	cd /tmp || exit 1
	run_once -p -i "$ID"
)
prc=$?
if [[ "$prc" -ne 0 && "$(_nlines "$COUNT")" -eq 1 && ! -f "$RUN_ONCE_DIR/$ID/exit" ]]; then
	_pass "stored absolute path is still checked when peek runs from /tmp"
else
	_fail "stored relative peek rc=$prc count=$(_nlines "$COUNT")"
fi
# The saved command writes sub/file. The stored list now names other.out,
# which that command does not create, so the task cannot stick.
if run_once -q -w -S -i "$ID"; then
	if [[ -e "$WORK/sub/file" && ! -e "$WORK/other.out" && "$(_nlines "$COUNT")" -eq 2 ]]; then
		_pass "wait -S re-ran the saved command and left the replacement path missing"
	else
		_fail "relative wait count=$(_nlines "$COUNT") other=$([[ -e "$WORK/other.out" ]] && echo y || echo n)"
	fi
else
	_fail "relative wait -S returned non-zero"
fi
if run_once -q -w -S -i "$ID" && [[ "$(_nlines "$COUNT")" -eq 3 && ! -e "$WORK/other.out" ]]; then
	_pass "a recorded path the command never creates makes the next wait -S run again"
else
	_fail "relative second wait count=$(_nlines "$COUNT")"
fi

echo
echo "--- 9. Empty file, wrong content, and a directory standing in for a file all count ---"
if _setup_ok shape "$TEST_DIR/shape.out"; then
	: > "$OUT"
	if run_once -w -S -i "$ID" && [[ "$(_nlines "$COUNT")" -eq 1 && ! -s "$OUT" ]]; then
		_pass "empty file stayed in place and the command did not run"
	else
		_fail "empty file count=$(_nlines "$COUNT") size=$(wc -c < "$OUT" 2>/dev/null || echo missing)"
	fi
	printf 'nope\n' > "$OUT"
	if run_once -p -i "$ID" && [[ "$(_nlines "$COUNT")" -eq 1 && "$(cat "$OUT")" == "nope" ]]; then
		_pass "wrong content still counts as present"
	else
		_fail "wrong content count=$(_nlines "$COUNT") body='$(cat "$OUT" 2>/dev/null)'"
	fi
	rm -f "$OUT"
	mkdir "$OUT"
	if run_once -w -S -i "$ID" && [[ "$(_nlines "$COUNT")" -eq 1 && -d "$OUT" ]]; then
		_pass "an existing directory counts as present"
	else
		_fail "directory stand-in count=$(_nlines "$COUNT")"
	fi
	rm -rf "$OUT"
	if run_once -q -w -S -i "$ID" && [[ "$(_nlines "$COUNT")" -eq 2 && -f "$OUT" ]]; then
		_pass "removing that directory re-ran and wrote a file again"
	else
		_fail "directory removal count=$(_nlines "$COUNT")"
	fi
fi

echo
echo "--- 10. A path whose output is a directory ---"
ID="test:out:dir"
COUNT="$TEST_DIR/dir.count"
DIR_OUT="$TEST_DIR/bundle"
: > "$COUNT"
run_once -w -S -i "$ID" -O "$DIR_OUT" -- bash -c 'echo x >> "$1"; mkdir -p "$2"; printf data > "$2/marker"' _ "$COUNT" "$DIR_OUT"
if [[ -d "$DIR_OUT" && -f "$DIR_OUT/marker" && "$(_stored "$ID")" == "$DIR_OUT" ]]; then
	_pass "directory output was stored"
else
	_fail "directory setup stored='$(_stored "$ID")'"
fi
if run_once -w -S -i "$ID" && [[ "$(_nlines "$COUNT")" -eq 1 ]]; then
	_pass "existing directory did not re-run"
else
	_fail "existing directory count=$(_nlines "$COUNT")"
fi
rm -rf "$DIR_OUT"
if run_once -q -w -S -i "$ID" && [[ -f "$DIR_OUT/marker" && "$(_nlines "$COUNT")" -eq 2 ]]; then
	_pass "removed directory re-ran"
else
	_fail "removed directory count=$(_nlines "$COUNT")"
fi

echo
echo "--- 11. Live symlink counts; a dangling symlink does not ---"
if _setup_ok symlink "$TEST_DIR/symlink.out"; then
	REAL="$TEST_DIR/symlink.real"
	printf 'data\n' > "$REAL"
	rm -f "$OUT"
	ln -s "$REAL" "$OUT"
	if run_once -w -S -i "$ID" && [[ "$(_nlines "$COUNT")" -eq 1 && -L "$OUT" ]]; then
		_pass "symlink to an existing file did not re-run"
	else
		_fail "live symlink count=$(_nlines "$COUNT")"
	fi
	rm -f "$OUT"
	ln -s "$TEST_DIR/missing-target-$$" "$OUT"
	if [[ -L "$OUT" && ! -e "$OUT" ]]; then
		_pass "dangling symlink is not an existing path"
	else
		_fail "dangling symlink was visible to -e"
	fi
	run_once -p -i "$ID"
	prc=$?
	if [[ "$prc" -ne 0 && "$(_nlines "$COUNT")" -eq 1 && ! -f "$RUN_ONCE_DIR/$ID/exit" ]]; then
		_pass "dangling symlink made peek fail without running"
	else
		_fail "dangling peek rc=$prc count=$(_nlines "$COUNT")"
	fi
	# The saved command redirects onto the path. Bash follows the symlink and
	# creates the missing target, so the path exists again even if the link node stays.
	if run_once -q -w -S -i "$ID" && [[ -e "$OUT" && "$(_nlines "$COUNT")" -eq 2 ]]; then
		_pass "wait -S ran once and the dangling path exists again"
	else
		_fail "dangling wait count=$(_nlines "$COUNT") exists=$([[ -e "$OUT" ]] && echo y || echo n)"
	fi
	if run_once -w -S -i "$ID" && [[ "$(_nlines "$COUNT")" -eq 2 ]]; then
		_pass "once the path exists, wait -S does not run again"
	else
		_fail "dangling follow-up count=$(_nlines "$COUNT")"
	fi
fi

echo
echo "--- 12. A task that already succeeded with no stored list honors -O on the later call ---"
ID="test:out:upgrade-hit"
COUNT="$TEST_DIR/upgrade-hit.count"
OUT="$TEST_DIR/upgrade-hit.out"
: > "$COUNT"
run_once -w -S -i "$ID" -- bash -c "$WRITE_FILES" _ "$COUNT" "$OUT"
if [[ ! -f "$RUN_ONCE_DIR/$ID/output" && -e "$OUT" ]]; then
	_pass "upgrade: success without -O left no output list"
else
	_fail "upgrade setup list=$([[ -f "$RUN_ONCE_DIR/$ID/output" ]] && echo yes || echo no)"
fi
if run_once -p -O "$OUT" -i "$ID"; then
	if [[ "$(_stored "$ID")" == "$OUT" && "$(_nlines "$COUNT")" -eq 1 && -f "$RUN_ONCE_DIR/$ID/exit" ]]; then
		_pass "upgrade: -O on peek stored the existing file and did not run"
	else
		_fail "upgrade hit stored='$(_stored "$ID")' count=$(_nlines "$COUNT")"
	fi
else
	_fail "upgrade: peek -O returned non-zero while the file existed"
fi

ID="test:out:upgrade-miss"
COUNT="$TEST_DIR/upgrade-miss.count"
OUT="$TEST_DIR/upgrade-miss.out"
: > "$COUNT"
run_once -w -S -i "$ID" -- bash -c "$WRITE_FILES" _ "$COUNT" "$OUT"
rm -f "$OUT"
run_once -p -O "$OUT" -i "$ID"
prc=$?
if [[ "$prc" -ne 0 && "$(_nlines "$COUNT")" -eq 1 && ! -f "$RUN_ONCE_DIR/$ID/exit" && "$(_stored "$ID")" == "$OUT" ]]; then
	_pass "upgrade: -O on peek of a missing file cleared exit and stored the path"
else
	_fail "upgrade miss rc=$prc count=$(_nlines "$COUNT") stored='$(_stored "$ID")'"
fi
if run_once -q -w -S -i "$ID" && [[ -e "$OUT" && "$(_nlines "$COUNT")" -eq 2 ]]; then
	_pass "upgrade: a later wait with no -O used the stored path and re-ran"
else
	_fail "upgrade wait count=$(_nlines "$COUNT")"
fi

echo
echo "--- 14. Empty -O is ignored ---"
ID="test:out:empty-flag"
COUNT="$TEST_DIR/empty-flag.count"
OUT="$TEST_DIR/empty-flag.out"
: > "$COUNT"
run_once -w -S -i "$ID" -O "" -- bash -c "$WRITE_FILES" _ "$COUNT" "$OUT"
if [[ "$(_nlines "$COUNT")" -eq 1 && -e "$OUT" && ! -f "$RUN_ONCE_DIR/$ID/output" ]]; then
	_pass "only -O \"\" stored nothing"
else
	_fail "empty -O setup count=$(_nlines "$COUNT") list=$([[ -f "$RUN_ONCE_DIR/$ID/output" ]] && echo yes || echo no)"
fi
rm -f "$OUT"
if run_once -p -i "$ID" && run_once -w -S -i "$ID" && [[ "$(_nlines "$COUNT")" -eq 1 && ! -e "$OUT" ]]; then
	_pass "only -O \"\" left start/peek/wait -S on today's skip path"
else
	_fail "empty -O skip count=$(_nlines "$COUNT")"
fi

if _setup_ok empty-keep "$TEST_DIR/empty-keep.out"; then
	rm -f "$OUT"
	run_once -p -i "$ID" -O ""
	prc=$?
	if [[ "$prc" -ne 0 && "$(_nlines "$COUNT")" -eq 1 && ! -f "$RUN_ONCE_DIR/$ID/exit" && "$(_stored "$ID")" == "$OUT" ]]; then
		_pass "a later empty -O did not hide the stored path"
	else
		_fail "empty -O keep rc=$prc stored='$(_stored "$ID")'"
	fi
fi

echo
echo "--- 15. A failed task is not re-run just because the output is missing ---"
ID="test:out:failed"
COUNT="$TEST_DIR/failed.count"
OUT="$TEST_DIR/failed.out"
: > "$COUNT"
run_once -q -w -S -i "$ID" -O "$OUT" -- bash -c 'echo x >> "$1"; exit 1' _ "$COUNT"
frc=$?
if [[ "$frc" -eq 1 && "$(_nlines "$COUNT")" -eq 1 && "$(cat "$RUN_ONCE_DIR/$ID/exit" 2>/dev/null)" == "1" && ! -e "$OUT" ]]; then
	_pass "failed task recorded exit 1 and the missing file"
else
	_fail "failed setup rc=$frc count=$(_nlines "$COUNT") exit=$(cat "$RUN_ONCE_DIR/$ID/exit" 2>/dev/null)"
fi
run_once -i "$ID" -O "$OUT" -- bash -c 'echo x >> "$1"; exit 1' _ "$COUNT"
if run_once -p -O "$OUT" -i "$ID"; then
	if [[ "$(_nlines "$COUNT")" -eq 1 && "$(_started "$ID")" -eq 1 && -f "$RUN_ONCE_DIR/$ID/exit" ]]; then
		_pass "start skipped and peek still reports the failed task complete"
	else
		_fail "failed retry count=$(_nlines "$COUNT") started=$(_started "$ID")"
	fi
else
	_fail "peek of a failed task returned non-zero"
fi

echo
echo "--- 16. A path with spaces is one stored path ---"
ID="test:out:spaces"
COUNT="$TEST_DIR/spaces.count"
OUT="$TEST_DIR/my dir/my file"
: > "$COUNT"
run_once -w -S -i "$ID" -O "$OUT" -- bash -c "$WRITE_FILES" _ "$COUNT" "$OUT"
if [[ "$(_stored "$ID")" == "$OUT" && -e "$OUT" && "$(_nlines "$COUNT")" -eq 1 ]]; then
	_pass "path with spaces stored as one line"
else
	_fail "spaces stored='$(_stored "$ID")'"
fi
rm -f "$OUT"
run_once -p -i "$ID"
prc=$?
if [[ "$prc" -ne 0 && "$(_nlines "$COUNT")" -eq 1 ]]; then
	_pass "missing path with spaces made peek fail without running"
else
	_fail "spaces peek rc=$prc count=$(_nlines "$COUNT")"
fi

echo
echo "--- 17. After a re-run, peek and wait -S with no -O skip while the file exists ---"
if _setup_ok again "$TEST_DIR/again.out"; then
	rm -f "$OUT"
	run_once -q -w -S -i "$ID" || _fail "again: re-run wait failed"
	if run_once -p -i "$ID" && run_once -w -S -i "$ID"; then
		if [[ "$(_nlines "$COUNT")" -eq 2 && -e "$OUT" && "$(_started "$ID")" -eq 2 ]]; then
			_pass "stored path, file present: peek and wait -S did not run"
		else
			_fail "again count=$(_nlines "$COUNT") started=$(_started "$ID")"
		fi
	else
		_fail "again: peek or wait returned non-zero"
	fi
fi

echo
echo "--- 18. This call's -O list replaces the stored list ---"
if _setup_ok replace "$TEST_DIR/replace-old.out"; then
	NEW="$TEST_DIR/replace-new.out"
	printf 'data\n' > "$NEW"
	rm -f "$OUT"
	if run_once -p -i "$ID" -O "$NEW"; then
		if [[ "$(_stored "$ID")" == "$NEW" && "$(_nlines "$COUNT")" -eq 1 && -f "$RUN_ONCE_DIR/$ID/exit" ]]; then
			_pass "new -O replaced the stored list and did not re-run"
		else
			_fail "replace stored='$(_stored "$ID")' count=$(_nlines "$COUNT")"
		fi
	else
		_fail "replace peek returned non-zero"
	fi
	rm -f "$NEW"
	run_once -p -i "$ID"
	prc=$?
	if [[ "$prc" -ne 0 && "$(_nlines "$COUNT")" -eq 1 ]]; then
		_pass "the replacement path is what the next peek checks"
	else
		_fail "replace follow-up rc=$prc count=$(_nlines "$COUNT")"
	fi
fi

echo
echo "--- 19. get_exit and active do not apply the missing-file check ---"
if _setup_ok modes "$TEST_DIR/modes.out"; then
	rm -f "$OUT"
	got=$(run_once -E -i "$ID")
	erc=$?
	run_once -A -i "$ID"
	arc=$?
	if [[ "$erc" -eq 0 && "$got" == "0" && "$arc" -eq 0 && -f "$RUN_ONCE_DIR/$ID/exit" && "$(_nlines "$COUNT")" -eq 1 ]]; then
		_pass "get_exit and active left the success in place"
	else
		_fail "modes get_exit=$erc/$got active=$arc count=$(_nlines "$COUNT")"
	fi
	run_once -o -i "$ID" >/dev/null
	orc=$?
	if [[ "$orc" -eq 0 && -f "$RUN_ONCE_DIR/$ID/exit" && "$(_nlines "$COUNT")" -eq 1 ]]; then
		_pass "get_output left the success in place"
	else
		_fail "get_output rc=$orc"
	fi
fi

echo
echo "--- 20. A held lock keeps the exit file; releasing it lets peek clear the success ---"
if _setup_ok locked "$TEST_DIR/locked.out"; then
	rm -f "$OUT"
	(
		exec 9>>"$RUN_ONCE_DIR/$ID/lock"
		flock 9
		# sleep must not inherit FD 9, or the child keeps the lock after this shell dies.
		while true; do
			sleep 30 9>&-
		done
	) &
	HOLD_PID=$!
	held=0
	for _i in $(seq 1 30); do
		if ! flock -n "$RUN_ONCE_DIR/$ID/lock" true; then
			held=1
			break
		fi
		sleep 0.05
	done
	if [[ "$held" -eq 1 ]]; then
		run_once -p -O "$OUT" -i "$ID"
		prc=$?
		if [[ "$prc" -eq 0 && -f "$RUN_ONCE_DIR/$ID/exit" && "$(_nlines "$COUNT")" -eq 1 ]]; then
			_pass "held lock: peek stayed complete and the exit file stayed"
		else
			_fail "held lock rc=$prc exit=$([[ -f "$RUN_ONCE_DIR/$ID/exit" ]] && echo yes || echo no)"
		fi
	else
		_fail "held lock: lock was never observed as held"
	fi
	pkill -P "$HOLD_PID" 2>/dev/null || true
	kill "$HOLD_PID" 2>/dev/null || true
	wait "$HOLD_PID" 2>/dev/null || true
	HOLD_PID=""
	freed=0
	for _i in $(seq 1 30); do
		if flock -n "$RUN_ONCE_DIR/$ID/lock" true; then
			freed=1
			break
		fi
		sleep 0.05
	done
	if [[ "$freed" -ne 1 ]]; then
		_fail "lock release: lock stayed held after the holder exited"
	else
		run_once -p -O "$OUT" -i "$ID"
		prc=$?
		if [[ "$prc" -ne 0 && ! -f "$RUN_ONCE_DIR/$ID/exit" && "$(_nlines "$COUNT")" -eq 1 ]]; then
			_pass "lock released: peek then cleared the success"
		else
			_fail "lock release rc=$prc count=$(_nlines "$COUNT") exit=$([[ -f "$RUN_ONCE_DIR/$ID/exit" ]] && echo yes || echo no)"
		fi
	fi
fi

echo
echo "--- 21. A second start while the re-run holds the lock does not run twice ---"
ID="test:out:once"
COUNT="$TEST_DIR/once.count"
OUT="$TEST_DIR/once.out"
: > "$COUNT"
run_once -w -S -i "$ID" -O "$OUT" -- bash -c "$WRITE_FILES" _ "$COUNT" "$OUT" || _fail "once: setup failed"
rm -f "$OUT"
run_once -i "$ID" -O "$OUT" -- bash -c 'echo x >> "$1"; sleep 0.6; mkdir -p "$(dirname "$2")"; printf data > "$2"' _ "$COUNT" "$OUT"
sleep 0.1
run_once -i "$ID" -O "$OUT" -- bash -c 'echo x >> "$1"; sleep 0.6; mkdir -p "$(dirname "$2")"; printf data > "$2"' _ "$COUNT" "$OUT"
if _poll_exit "$ID"; then
	# The sleeper may still be the first job. Give it time to finish, then
	# refuse a second increment.
	_poll_count "$COUNT" 2 || true
	sleep 0.7
	if [[ "$(_nlines "$COUNT")" -eq 2 && "$(_started "$ID")" -eq 2 && -e "$OUT" ]]; then
		_pass "overlapping start ran the command once"
	else
		_fail "overlapping start count=$(_nlines "$COUNT") started=$(_started "$ID")"
	fi
else
	_fail "overlapping start never wrote an exit file (count=$(_nlines "$COUNT"))"
fi

echo
echo "--- 22. TTL expiry keeps the stored output list ---"
if _setup_ok ttl "$TEST_DIR/ttl.out"; then
	before="$(_stored "$ID")"
	touch -d '5 seconds ago' "$RUN_ONCE_DIR/$ID/exit"
	if run_once -q -w -S -t 1 -i "$ID"; then
		if [[ "$(_stored "$ID")" == "$before" && -e "$OUT" && "$(_nlines "$COUNT")" -eq 2 ]]; then
			_pass "TTL re-ran and the stored path survived"
		else
			_fail "TTL stored='$(_stored "$ID")' count=$(_nlines "$COUNT")"
		fi
	else
		_fail "TTL wait returned non-zero"
	fi
fi

echo
echo "--- 23. Peek before any start stores -O and does not run a command ---"
ID="test:out:early"
OUT="$TEST_DIR/early.out"
run_once -p -i "$ID" -O "$OUT"
prc=$?
if [[ "$prc" -ne 0 && "$(_stored "$ID")" == "$OUT" && ! -f "$RUN_ONCE_DIR/$ID/exit" && ! -f "$RUN_ONCE_DIR/$ID/cmd.sh" ]]; then
	_pass "early peek stored the path and did not start the task"
else
	_fail "early peek rc=$prc stored='$(_stored "$ID")'"
fi

echo
echo "--- 24. scripts/run-once.sh passes -O through ---"
ID="test:out:wrapper"
COUNT="$TEST_DIR/wrapper.count"
OUT="$TEST_DIR/wrapper.out"
: > "$COUNT"
scripts/run-once.sh -w -S -i "$ID" -O "$OUT" -- bash -c "$WRITE_FILES" _ "$COUNT" "$OUT"
if [[ "$(_stored "$ID")" == "$OUT" && -e "$OUT" && "$(_nlines "$COUNT")" -eq 1 ]]; then
	_pass "wrapper accepted -O and stored the path"
else
	_fail "wrapper setup stored='$(_stored "$ID")' count=$(_nlines "$COUNT")"
fi
rm -f "$OUT"
scripts/run-once.sh -p -i "$ID"
prc=$?
if [[ "$prc" -ne 0 && "$(_nlines "$COUNT")" -eq 1 && ! -f "$RUN_ONCE_DIR/$ID/exit" ]]; then
	_pass "wrapper peek honored the stored missing path"
else
	_fail "wrapper peek rc=$prc count=$(_nlines "$COUNT")"
fi

echo
echo "--- 25. -r forgets the output list; -F forgets it only for a failed task ---"
if _setup_ok reset "$TEST_DIR/reset.out"; then
	FID="test:out:reset-fail"
	FCOUNT="$TEST_DIR/reset-fail.count"
	FOUT="$TEST_DIR/reset-fail.out"
	: > "$FCOUNT"
	run_once -q -w -S -i "$FID" -O "$FOUT" -- bash -c 'echo x >> "$1"; exit 1' _ "$FCOUNT" || true
	if [[ -f "$RUN_ONCE_DIR/$ID/output" && -f "$RUN_ONCE_DIR/$FID/output" ]]; then
		run_once -F
		if [[ -f "$RUN_ONCE_DIR/$ID/output" && ! -f "$RUN_ONCE_DIR/$FID/output" && -f "$RUN_ONCE_DIR/$ID/exit" ]]; then
			_pass "-F removed the failed task's output list and kept the successful one"
		else
			_fail "-F success_list=$([[ -f "$RUN_ONCE_DIR/$ID/output" ]] && echo yes || echo no) fail_list=$([[ -f "$RUN_ONCE_DIR/$FID/output" ]] && echo yes || echo no)"
		fi
		run_once -r -i "$ID"
		if [[ ! -f "$RUN_ONCE_DIR/$ID/output" && ! -f "$RUN_ONCE_DIR/$ID/cmd.sh" && ! -f "$RUN_ONCE_DIR/$ID/cwd" && ! -f "$RUN_ONCE_DIR/$ID/exit" ]]; then
			_pass "-r removed the output list and the rest of the task identity"
		else
			_fail "-r left identity files behind"
		fi
	else
		_fail "reset setup did not store both output lists"
	fi
fi

echo
echo "========================================"
echo "  PASS: $pass"
echo "  FAIL: $fail"
echo "========================================"
exit "$fail"
