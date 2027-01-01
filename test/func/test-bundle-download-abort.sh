#!/bin/bash
# aba bundle must not write an archive when a download fails.
# A failed mirror save stops the bundle. A failed installer download for
# another architecture stops it too. The tar command is not run.

cd "$(dirname "$0")/../.." || exit 1
ROOT=$PWD

pass=0
fail=0
_ok() { pass=$(( pass + 1 )); printf '  PASS  %s\n' "$*"; }
_fail() { fail=$(( fail + 1 )); printf '  FAIL  %s\n' "$*"; }

tmp=$(mktemp -d) || exit 1
trap 'rm -rf "$tmp"' EXIT

REPO=$tmp/aba
BIN=$tmp/bin
LOG=$tmp/make.log
ERR=$tmp/err
OUT=$tmp/out
DEST=$tmp/dest
HT=$tmp/home
mkdir -p "$REPO" "$BIN" "$HT" "$DEST"

ln -s "$ROOT/scripts" "$REPO/scripts"
ln -s "$ROOT/templates" "$REPO/templates"
cat > "$REPO/aba.conf" <<'EOF'
ask=false
verify_conf=off
ocp_version=5.0.6
ocp_channel=stable
platform=bm
pull_secret_file=~/.pull-secret.json
EOF

cat > "$BIN/make" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" >> "$LOG"
for a in "$@"; do
	case "$a" in
	download-quay-tarball|download-docker-image|download-omr-image)
		[ "$FAIL" = arch ] && exit 1
		;;
	save)
		[ "$FAIL" = save ] && exit 1
		;;
	esac
done
exit 0
EOF
chmod +x "$BIN/make"

# $1 save|arch  $2 ABA_ARCH  $3... make-bundle args
_run() {
	local mode="$1" arch="$2"
	shift 2
	: > "$LOG"
	: > "$OUT"
	: > "$ERR"
	rm -rf "$DEST"
	mkdir -p "$DEST"
	# Execute the script so its bash -e shebang is in force. `bash script`
	# would ignore that, and a failed make would not stop the bundle.
	HOME="$HT" RUN_ONCE_DIR="$HT/.aba/runner" ABA_ROOT="$REPO" PATH="$BIN:$PATH" \
		FAIL="$mode" LOG="$LOG" ABA_ARCH="$arch" \
		"$REPO/scripts/make-bundle.sh" "$@" >"$OUT" 2>"$ERR"
	rc=$?
}

_no_archive() {
	local why="$1"
	if [ "$rc" -ne 0 ] && grep -q save "$LOG" && ! grep -Eq '(^| )tar( |$)|tarrepo' "$LOG" \
		&& ! find "$DEST" -name '*.tar' | grep -q . && ! grep -q ustar "$OUT"; then
		_ok "$why"
	else
		_fail "$why rc=$rc"
		echo "---- make ----"
		cat "$LOG"
		echo "---- stderr (last 40) ----"
		tail -n 40 "$ERR"
	fi
}

# The bundle script is what turns the strict save on. The makefile test
# does not notice if this export disappears.
if grep -q '^export ABA_BUNDLE_STRICT=1$' "$ROOT/scripts/make-bundle.sh"; then
	_ok "aba bundle asks save to refuse a missing installer"
else
	_fail "aba bundle does not set ABA_BUNDLE_STRICT"
fi

_run save '' --out "$DEST/bundle.tar"
_no_archive "a failed save does not write the bundle"

_run save '' --light --out "$DEST/bundle.tar"
_no_archive "a failed save does not write a light bundle"

_run save '' --out -
_no_archive "a failed save does not write a bundle to stdout"

_run arch s390x --out "$DEST/bundle.tar"
# download-quay-tarball is the first other-arch installer. It failing is enough:
# the Docker and OMR downloads are the same make rule and are not reached.
if [ "$rc" -ne 0 ] && grep -q 'ABA_CLI_ARCH=s390x download-quay-tarball' "$LOG" \
	&& ! grep -Eq '(^| )tar( |$)|tarrepo' "$LOG" \
	&& ! find "$DEST" -name '*.tar' | grep -q .; then
	_ok "a failed installer download for another architecture does not write the bundle"
else
	_fail "other architecture download rc=$rc"
	echo "---- make ----"
	cat "$LOG"
	echo "---- stderr (last 40) ----"
	tail -n 40 "$ERR"
fi

echo "Results: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
