#!/bin/bash
# aba bundle --arch s390x on this amd64 host: oc-mirror saves that release, the
# archive names it, and LinuxONE can load it. The j2 input is the architecture
# apply_mirror_arch exports from --arch.
#
# Env (never --all). Downloads one OpenShift release. Needs a pull secret,
# oc-mirror, and SSH to LinuxONE.
#   LINUXONE_HOST   default linux1@148.100.85.72

cd "$(dirname "$0")/../.." || exit 1
ROOT=$PWD

pass=0
fail=0
_pass() { pass=$(( pass + 1 )); printf '  \033[32mPASS\033[0m  %s\n' "$*"; }
_fail() { fail=$(( fail + 1 )); printf '  \033[31mFAIL\033[0m  %s\n' "$*"; }

HOST="${LINUXONE_HOST:-linux1@148.100.85.72}"
WANT=s390x
REG_PORT=5006
REG_NAME=aba-mirror-arch
AUTH="$HOME/.pull-secret.json"

ver=$(sed -n 's/^ocp_version=//p' "$ROOT/aba.conf" | head -n 1 | awk '{print $1}')
channel=$(sed -n 's/^ocp_channel=//p' "$ROOT/aba.conf" | head -n 1 | awk '{print $1}')
major=$(printf '%s\n' "$ver" | cut -d. -f1-2)

mkdir -p "$HOME/tmp"
WORK=$(mktemp -d "$HOME/tmp/aba-mirror-arch.XXXXXX")
KEEP=0
finish() {
	if [ "$KEEP" = 1 ]; then
		printf 'Left %s for inspection\n' "$WORK"
		return 0
	fi
	rm -rf "$WORK"
}
trap finish EXIT

# Direct SSH. Do not use ~/.aba/ssh.conf (that file is the lab pool).
rsh() {
	local _try=1 _rc=0
	while [ "$_try" -le 6 ]; do
		_rc=0
		ssh -n -o BatchMode=yes -o ServerAliveInterval=30 -o ConnectTimeout=30 \
			-o StrictHostKeyChecking=no -o LogLevel=ERROR "$HOST" "$@" || _rc=$?
		[ "$_rc" -ne 255 ] && return "$_rc"
		_try=$(( _try + 1 ))
		sleep 15
	done
	return "$_rc"
}

echo "=== mirror_arch archive ==="
echo "Work directory: $WORK"
echo "Release: ${channel}-${major} ${ver} (${WANT})"

if [ -s "$AUTH" ]; then
	_pass "pull secret is present"
else
	_fail "pull secret is present"
	echo "Results: $pass passed, $fail failed"
	exit "$fail"
fi

mkdir -p "$WORK/disk" "$WORK/cache"
env HOME="$WORK" ARCH=amd64 mirror_arch=$WANT \
	ocp_channel="$channel" ocp_version="$ver" ocp_ver_major="$major" \
	ocp_upgrade_to= release_ref= has_operators=false \
	"$ROOT/scripts/j2" "$ROOT/templates/imageset-config.yaml.j2" \
	> "$WORK/disk/imageset-config.yaml"

if grep -qx '    - s390x' "$WORK/disk/imageset-config.yaml" \
	&& ! grep -q 'platforms:' "$WORK/disk/imageset-config.yaml"; then
	_pass "image set lists s390x and does not use platforms"
else
	_fail "image set lists s390x and does not use platforms"
	KEEP=1
	echo "Results: $pass passed, $fail failed"
	exit "$fail"
fi

echo "Saving the ${ver} ${WANT} release to disk. This downloads the payload."
(
	cd "$WORK/disk" || exit 1
	oc-mirror --v2 --authfile "$AUTH" --cache-dir "$WORK/cache" \
		--config imageset-config.yaml "file://$WORK/disk"
) > "$WORK/save.log" 2>&1
save_rc=$?
if [ "$save_rc" -eq 0 ]; then
	_pass "mirror to disk of the s390x release succeeded"
else
	_fail "mirror to disk of the s390x release succeeded (exit $save_rc)"
	tail -40 "$WORK/save.log"
	KEEP=1
	echo "Results: $pass passed, $fail failed"
	exit "$fail"
fi

tarfile=$(find "$WORK/disk" -name 'mirror_*.tar' -type f | head -n 1)
if [ -n "$tarfile" ] && [ -s "$tarfile" ]; then
	_pass "mirror to disk wrote an archive ($(du -h "$tarfile" | awk '{print $1}'))"
else
	_fail "mirror to disk wrote an archive"
	KEEP=1
	echo "Results: $pass passed, $fail failed"
	exit "$fail"
fi

# The per-arch release tag is <version>-<arch>. The host arch must not be the one saved.
rel="${ver}-${WANT}"
if grep -R -q "$rel" "$WORK/disk/working-dir" "$WORK/save.log"; then
	_pass "archive metadata names the ${rel} release"
else
	_fail "archive metadata names the ${rel} release"
	KEEP=1
fi
if grep -R -q "${ver}-x86_64\|${ver}-amd64" "$WORK/disk/working-dir" "$WORK/save.log"; then
	_fail "archive metadata does not name the amd64 release"
	KEEP=1
else
	_pass "archive metadata does not name the amd64 release"
fi

echo "=== load on LinuxONE ==="
if ! rsh 'true'; then
	_fail "LinuxONE host answers"
	KEEP=1
	echo "Results: $pass passed, $fail failed"
	exit "$fail"
fi
_pass "LinuxONE host answers"

remote_name=aba-mirror-arch
if ! rsh "rm -rf \"\$HOME/$remote_name\" && mkdir -p \"\$HOME/$remote_name\""; then
	_fail "LinuxONE work directory was created"
	KEEP=1
	echo "Results: $pass passed, $fail failed"
	exit "$fail"
fi
echo "Copying the archive to LinuxONE ..."
# rsync resumes after a z/VM SSH drop. scp starts over.
copy_ok=0
_try=1
while [ "$_try" -le 6 ]; do
	if rsync -a --partial -e "ssh -o BatchMode=yes -o ServerAliveInterval=30 -o ConnectTimeout=30 -o StrictHostKeyChecking=no" \
		"$tarfile" "$WORK/disk/imageset-config.yaml" "$HOST:$remote_name/" \
		> "$WORK/scp.log" 2>&1; then
		copy_ok=1
		break
	fi
	echo "  (copy attempt $_try/6 failed, retrying)"
	_try=$(( _try + 1 ))
	sleep 15
done
if [ "$copy_ok" = 1 ]; then
	_pass "archive copied to LinuxONE"
else
	_fail "archive copied to LinuxONE"
	tail -20 "$WORK/scp.log"
	KEEP=1
	echo "Results: $pass passed, $fail failed"
	exit "$fail"
fi

rsh "podman rm -f $REG_NAME >/dev/null 2>&1 || true
podman run -d --name $REG_NAME -p 127.0.0.1:${REG_PORT}:5000 docker.io/library/registry:latest" \
	> "$WORK/reg.log" 2>&1
if rsh "curl -sf http://127.0.0.1:${REG_PORT}/v2/ >/dev/null"; then
	_pass "throwaway registry is up on LinuxONE"
else
	_fail "throwaway registry is up on LinuxONE"
	cat "$WORK/reg.log"
	KEEP=1
	echo "Results: $pass passed, $fail failed"
	exit "$fail"
fi

rsh "cd \"\$HOME/$remote_name\" && oc-mirror --v2 --config imageset-config.yaml \
	--from \"file://\$HOME/$remote_name\" --dest-tls-verify=false \
	docker://127.0.0.1:${REG_PORT}" > "$WORK/load.log" 2>&1
load_rc=$?
if [ "$load_rc" -eq 0 ]; then
	_pass "disk to mirror load on LinuxONE succeeded"
else
	_fail "disk to mirror load on LinuxONE succeeded (exit $load_rc)"
	tail -40 "$WORK/load.log"
	KEEP=1
	echo "Results: $pass passed, $fail failed"
	exit "$fail"
fi

repos=$(rsh "curl -sf http://127.0.0.1:${REG_PORT}/v2/_catalog")
repo=$(printf '%s\n' "$repos" | python3 -c '
import json, sys
names = json.load(sys.stdin).get("repositories") or []
for n in names:
    if "release" in n:
        print(n)
        break
else:
    print(names[0] if names else "")
')
arch=$(rsh "skopeo inspect --tls-verify=false docker://127.0.0.1:${REG_PORT}/${repo}:${ver}-${WANT}" \
	| python3 -c 'import json,sys; print(json.load(sys.stdin).get("Architecture",""))')
if [ "$arch" = "$WANT" ]; then
	_pass "loaded release ${repo}:${ver}-${WANT} is ${WANT}"
else
	_fail "loaded release ${repo}:${ver}-${WANT} is ${WANT} (got ${arch:-none})"
	printf '%s\n' "$repos"
	KEEP=1
fi

if [ "$fail" -eq 0 ]; then
	rsh "podman rm -f $REG_NAME >/dev/null 2>&1 || true; rm -rf \"\$HOME/$remote_name\"" || true
fi

echo
echo "Results: $pass passed, $fail failed"
exit "$fail"
