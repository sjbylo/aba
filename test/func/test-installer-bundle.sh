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

WORK=$(mktemp -d "${TMPDIR:-/tmp}/aba-installer-bundle.XXXXXX")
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
printf 'omr\n' > "$repo/mirror/omr/omr-image-amd64.tgz"
printf 'docker\n' > "$repo/mirror/docker/docker-reg-image-amd64.tgz"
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
	aba/mirror/omr/omr-image-amd64.tgz \
	aba/mirror/docker/docker-reg-image-amd64.tgz \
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

# A bundle for s390x keeps the copies whose names carry s390x and leaves
# this host's un-arched and amd64 copies behind.
printf 'host-install\n' > "$repo/cli/openshift-install-linux-4.22.25.tar.gz"
printf 's390x-install\n' > "$repo/cli/openshift-install-linux-s390x-4.22.25.tar.gz"
printf 'amd64-install\n' > "$repo/cli/openshift-install-linux-amd64-4.22.25.tar.gz"
printf 'host-opm\n' > "$repo/cli/opm-linux.tar.gz"
printf 'host-opm9\n' > "$repo/cli/opm-linux-rhel9.tar.gz"
printf 's390x-opm\n' > "$repo/cli/opm-linux-s390x.tar.gz"
printf 's390x-opm9\n' > "$repo/cli/opm-linux-rhel9-s390x.tar.gz"
printf 's390x-oc\n' > "$repo/cli/openshift-client-linux-s390x-rhel9-4.22.25.tar.gz"
printf 'amd64-oc\n' > "$repo/cli/openshift-client-linux-amd64-rhel9-4.22.25.tar.gz"
printf 's390x-butane\n' > "$repo/cli/butane-s390x"
printf 'amd64-butane\n' > "$repo/cli/butane-amd64"
printf 's390x-docker\n' > "$repo/mirror/docker/docker-reg-image-s390x.tgz"
printf 'amd64-docker\n' > "$repo/mirror/docker/docker-reg-image-amd64.tgz"
printf 's390x-omr\n' > "$repo/mirror/omr/omr-image-s390x.tgz"
printf 'host-omr-bin\n' > "$repo/mirror/omr/mirror-registry"
printf 's390x-quay\n' > "$repo/mirror/quay/mirror-registry-s390x.tar.gz"
printf 's390x-sha\n' > "$repo/mirror/quay/mirror-registry-s390x.tar.gz.sha256"
printf 'amd64-sha\n' > "$repo/mirror/quay/mirror-registry-amd64.tar.gz.sha256"
printf 's390x-govc\n' > "$repo/cli/govc_Linux_s390x.tar.gz"
printf 'x86-govc\n' > "$repo/cli/govc_Linux_x86_64.tar.gz"
printf 'arm-govc\n' > "$repo/cli/govc_Linux_arm64.tar.gz"
printf 'aarch-govc\n' > "$repo/cli/govc_Linux_aarch64.tar.gz"
printf 'notes\n' > "$repo/cli/notes.txt"
printf 'rpm\n' > "$repo/cli/aba.rpm"
mkdir -p "$repo/rpms"
printf 'rpm\n' > "$repo/rpms/podman.rpm"
mkdir -p "$repo/mirror/data"
printf 'release\n' > "$repo/mirror/data/mirror_000001.tar"

if ! ( cd "$repo" && ABA_ROOT="$repo" ABA_CLI_ARCH=s390x bash scripts/backup.sh "$WORK/bundle-s390x.tar" ) >"$WORK/out-s390x" 2>"$WORK/err-s390x"; then
	_fail "backup.sh for s390x failed"
	tail -n 40 "$WORK/err-s390x"
else
	s390x_names=$(tar -tf "$WORK/bundle-s390x.tar")
	for want in \
		aba/cli/openshift-install-linux-s390x-4.22.25.tar.gz \
		aba/cli/opm-linux-s390x.tar.gz \
		aba/cli/opm-linux-rhel9-s390x.tar.gz \
		aba/cli/openshift-client-linux-s390x-rhel9-4.22.25.tar.gz \
		aba/cli/butane-s390x \
		aba/mirror/docker/docker-reg-image-s390x.tgz \
		aba/mirror/omr/omr-image-s390x.tgz \
		aba/mirror/quay/mirror-registry-s390x.tar.gz \
		aba/mirror/quay/mirror-registry-s390x.tar.gz.sha256 \
		aba/cli/govc_Linux_s390x.tar.gz \
		aba/mirror/data/mirror_000001.tar
	do
		if printf '%s\n' "$s390x_names" | grep -qx "$want"; then
			_pass "s390x bundle contains $want"
		else
			_fail "s390x bundle is missing $want"
		fi
	done
	for skip in \
		aba/cli/openshift-install-linux-4.22.25.tar.gz \
		aba/cli/openshift-install-linux-amd64-4.22.25.tar.gz \
		aba/cli/opm-linux.tar.gz \
		aba/cli/opm-linux-rhel9.tar.gz \
		aba/cli/openshift-client-linux-amd64-rhel9-4.22.25.tar.gz \
		aba/cli/butane-amd64 \
		aba/cli/aba.rpm \
		aba/mirror/docker/docker-reg-image.tgz \
		aba/mirror/docker/docker-reg-image-amd64.tgz \
		aba/mirror/omr/omr-image-amd64.tgz \
		aba/mirror/omr/omr-image.tgz \
		aba/mirror/omr/mirror-registry \
		aba/mirror/quay/mirror-registry-amd64.tar.gz \
		aba/mirror/quay/mirror-registry-amd64.tar.gz.sha256 \
		aba/cli/govc_Linux_x86_64.tar.gz \
		aba/cli/govc_Linux_arm64.tar.gz \
		aba/cli/govc_Linux_aarch64.tar.gz \
		aba/cli/notes.txt \
		aba/rpms/podman.rpm
	do
		if printf '%s\n' "$s390x_names" | grep -qx "$skip"; then
			_fail "s390x bundle contains $skip"
		else
			_pass "s390x bundle omits $skip"
		fi
	done
fi

# arm64 filenames use arm64. govc's uname form is aarch64. Both belong.
if ! ( cd "$repo" && ABA_ROOT="$repo" ABA_CLI_ARCH=arm64 bash scripts/backup.sh "$WORK/bundle-arm64.tar" ) >"$WORK/out-arm64" 2>"$WORK/err-arm64"; then
	_fail "backup.sh for arm64 failed"
	tail -n 40 "$WORK/err-arm64"
else
	arm_names=$(tar -tf "$WORK/bundle-arm64.tar")
	for want in aba/cli/govc_Linux_arm64.tar.gz aba/cli/govc_Linux_aarch64.tar.gz; do
		if printf '%s\n' "$arm_names" | grep -qx "$want"; then
			_pass "arm64 bundle contains $want"
		else
			_fail "arm64 bundle is missing $want"
		fi
	done
	if printf '%s\n' "$arm_names" | grep -qx aba/cli/govc_Linux_s390x.tar.gz; then
		_fail "arm64 bundle contains aba/cli/govc_Linux_s390x.tar.gz"
	else
		_pass "arm64 bundle omits aba/cli/govc_Linux_s390x.tar.gz"
	fi
fi

echo "Results: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
