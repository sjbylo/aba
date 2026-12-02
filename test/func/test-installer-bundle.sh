#!/bin/bash
# A light bundle carries the downloaded registry installer archives and
# leaves out the files Quay explodes next to them.

set -u
cd "$(dirname "$0")/../.." || exit 1

ROOT=$PWD
pass=0
fail=0
_pass() { pass=$(( pass + 1 )); printf '  PASS  %s\n' "$*"; }
_fail() { fail=$(( fail + 1 )); printf '  FAIL  %s\n' "$*"; }

WORK=$(mktemp -d /tmp/aba-installer-bundle.XXXXXX)
_prev=$HOME/.aba/.previous.backup
_prev_mtime=
[ -f "$_prev" ] && _prev_mtime=$(stat -c %Y "$_prev")
_old=$HOME/.aba.previous.backup
_old_mtime=
[ -f "$_old" ] && _old_mtime=$(stat -c %Y "$_old")

cleanup() {
	rm -rf "$WORK"
	if [ -n "$_prev_mtime" ]; then
		touch -d "@$_prev_mtime" "$_prev"
	else
		rm -f "$_prev"
	fi
	if [ -n "$_old_mtime" ]; then
		touch -d "@$_old_mtime" "$_old"
	fi
}
trap cleanup EXIT

repo=$WORK/repo
mkdir -p "$repo"/{scripts,mirror/data,templates,cli,rpms,others,tui/v2,.index,tools,catalogs}
f=
for f in install aba aba.conf Makefile README.md VERSION CHANGELOG.md LICENSE Troubleshooting.md; do
	printf 'x\n' > "$repo/$f"
done
cp "$ROOT/scripts/backup.sh" "$ROOT/scripts/include_all.sh" \
	"$ROOT/scripts/ensure-ssh-conf.sh" "$ROOT/scripts/dist.sh" \
	"$ROOT/scripts/dist-ocp.sh" "$ROOT/scripts/dist-okd.sh" \
	"$repo/scripts/"

# Downloaded archives live in mirror/<vendor>/. These must travel with the bundle.
mkdir -p "$repo/mirror/omr" "$repo/mirror/docker" "$repo/mirror/quay"
printf 'omr\n' > "$repo/mirror/omr/omr-image.tgz"
printf 'docker\n' > "$repo/mirror/docker/docker-reg-image.tgz"
printf 'quay\n' > "$repo/mirror/quay/mirror-registry-amd64.tar.gz"

# Exploded by the Quay tarball at install time. The bundle must leave them out.
printf 'bin\n' > "$repo/mirror/mirror-registry"
printf 'ee\n' > "$repo/mirror/execution-environment.tar"
printf 'img\n' > "$repo/mirror/image-archive.tar"
printf 'q\n' > "$repo/mirror/quay.tar"
printf 'p\n' > "$repo/mirror/pause.tar"
printf 'pg\n' > "$repo/mirror/postgres.tar"
printf 'r\n' > "$repo/mirror/redis.tar"

if ! ( cd "$repo" && ABA_ROOT="$repo" bash scripts/backup.sh --repo "$WORK/bundle.tar" ) >"$WORK/out" 2>"$WORK/err"; then
	_fail "backup.sh --repo failed"
	tail -n 40 "$WORK/err"
	echo "Results: $pass passed, $fail failed"
	exit 1
fi

mkdir -p "$WORK/x"
tar -xf "$WORK/bundle.tar" -C "$WORK/x"
names=$(tar -tf "$WORK/bundle.tar")

for want in \
	aba/mirror/omr/omr-image.tgz \
	aba/mirror/docker/docker-reg-image.tgz \
	aba/mirror/quay/mirror-registry-amd64.tar.gz
do
	if printf '%s\n' "$names" | grep -qx "$want"; then
		_pass "bundle contains $want"
	else
		_fail "bundle is missing $want"
	fi
done

for skip in \
	aba/mirror/mirror-registry \
	aba/mirror/execution-environment.tar \
	aba/mirror/image-archive.tar \
	aba/mirror/quay.tar \
	aba/mirror/pause.tar \
	aba/mirror/postgres.tar \
	aba/mirror/redis.tar
do
	if printf '%s\n' "$names" | grep -qx "$skip"; then
		_fail "bundle contains exploded file $skip"
	else
		_pass "bundle omits $skip"
	fi
done

# A named mirror directory uses the repo's mirror/<vendor>/, not its own.
tree=$WORK/tree
mkdir -p "$tree/e2e-ddt" "$tree/mirror"
if (
	cd "$ROOT"
	export ABA_ROOT="$ROOT"
	source scripts/reg-common.sh
	# The helper uses the repo root, not the parent of the current directory.
	ABA_ROOT=$tree
	export ABA_ROOT
	cd "$tree/e2e-ddt"
	[ "$(aba_installer_dir omr)" = "$tree/mirror/omr" ] || exit 1
	cd "$tree/mirror"
	[ "$(aba_installer_dir quay)" = "$tree/mirror/quay" ] || exit 1
); then
	_pass "installer archives resolve to mirror/<vendor>"
else
	_fail "installer archives did not resolve to mirror/<vendor>"
fi

echo "Results: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
