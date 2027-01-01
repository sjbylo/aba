#!/bin/bash
# test-linuxone.sh — Automated s390x (LinuxONE) regression tests for ABA
#
# Validates core ABA features on an s390x host:
#   CLI tools, mirror registry, image sync, a registry restart, ISC
#   generation, an upgrade image set, additional images (the stored
#   UBI manifest is s390x), save/load, ISO contents, a bare-metal ISO,
#   an operator dependency synced by oc-mirror, a light bundle, and
#   an s390x bundle built on this machine, copied here, then installed
#   and loaded into its own registry. A bare-metal ISO is built from
#   that bundle's binaries and from the installer extracted from that
#   registry. Nothing is booted. An OMR registry is installed on its
#   own port and then removed, and a Docker registry is installed on the
#   other LinuxONE host with that saved mirror loaded into it.
#   Uninstall of that registry removes the port it opened.
#   No VM is booted. This host has no usable libvirt/KVM install path.
#
# Run from the ABA bastion/workspace host.
#
# Usage:
#   test/func/test-linuxone.sh [branch] [--reset] [--clean]
#   LINUXONE_HOST=user@host test/func/test-linuxone.sh [branch]
#
# Flags:
#   --reset  Wipe this test's cluster/registry/~/aba, then full run.
#            Without it, reuse the host: aba Make stamps skip install/iso;
#            sync is skipped if the release image is already in the registry.
#   --clean  After a PASS only, uninstall registry and delete the cluster dir.
#            Never wipes on FAIL (leave the crime scene).
#
# Environment:
#   LINUXONE_HOST     — SSH target, the client (default: linux1@148.100.85.72)
#   LINUXONE_REMOTE   — registry host (default: linux1@148.100.85.164)
#   LINUXONE_ONLY=remote — run only the remote-mirror phase
#   LINUXONE_ONLY=upgrade-image — re-check the upgrade image set and the added image
#   LINUXONE_ONLY=operators — re-check the operator catalog entries

set -uo pipefail

# ── Configuration ────────────────────────────────────────────────
HOST="${LINUXONE_HOST:-linux1@148.100.85.72}"
REMOTE="${LINUXONE_REMOTE:-linux1@148.100.85.164}"
REMOTE_IP="${LINUXONE_REMOTE_IP:-148.100.85.164}"
REMOTE_FQDN="${LINUXONE_REMOTE_FQDN:-l1mirror.example.com}"
REMOTE_PORT=8445
# OMR is not the registry this run fills. 8443 is Docker, 8444 is the
# bundle load, 8445 is the other host. This port is only for the install.
OMR_PORT=8446
ARCHIVE_HOST="${LINUXONE_ARCHIVE_HOST:-linux1@148.100.85.72}"
GIT_REPO=$(cd "$(dirname "$0")/../.." && git remote get-url origin 2>/dev/null) \
	|| GIT_REPO="https://github.com/sjbylo/aba.git"

REG_FQDN="kvm.example.com"
SNO_NAME="sno-test"
DISK_WARN_PCT=80
DISK_FAIL_PCT=90

DO_RESET=0
DO_CLEAN=0
BRANCH=dev
for _arg in "$@"; do
	case "$_arg" in
		--reset) DO_RESET=1 ;;
		--clean) DO_CLEAN=1 ;;
		-h|--help)
			sed -n '2,23p' "$0"
			exit 0
			;;
		-*)
			echo "Unknown option: $_arg (try --reset, --clean)" >&2
			exit 1
			;;
		*)
			BRANCH="$_arg"
			;;
	esac
done

# ── State ────────────────────────────────────────────────────────
PASS=0 FAIL=0 SKIP=0
ABORT=0
declare -a RESULTS=()
START=$(date +%s)

# ── Helpers ──────────────────────────────────────────────────────
log()   { printf '[%s] %s\n' "$(date +%H:%M:%S)" "$*"; }
_pass() { log "  ✓ PASS: $1"; RESULTS+=("PASS  $1"); PASS=$((PASS + 1)); }
_fail() { log "  ✗ FAIL: $1"; RESULTS+=("FAIL  $1  ($2)"); FAIL=$((FAIL + 1)); }
_skip() { log "  - SKIP: $1"; RESULTS+=("SKIP  $1"); SKIP=$((SKIP + 1)); }
_abort() { log "  ✗ ABORT: $1 — $2"; RESULTS+=("ABORT $1  ($2)"); FAIL=$((FAIL + 1)); ABORT=1; }

r() {
	# z/VM drops SSH while the guest is up. One retry, 3s later, was
	# shorter than the outage that failed the openshift-install arch check.
	local _out _rc=0 _try=1 _max=6
	while [ "$_try" -le "$_max" ]; do
		_rc=0
		_out=$(ssh -n -o BatchMode=yes -o ServerAliveInterval=30 -o ConnectTimeout=30 \
			-o StrictHostKeyChecking=no -o LogLevel=ERROR "$HOST" "$*" 2>&1) || _rc=$?
		if [ "$_rc" -ne 255 ]; then
			echo "$_out"
			return "$_rc"
		fi
		log "  (SSH attempt $_try/$_max failed, retrying)"
		_try=$(( _try + 1 ))
		[ "$_try" -le "$_max" ] && sleep 15
	done
	echo "$_out"
	return "$_rc"
}

# pkill -f matches the SSH session running this command, because the
# pattern is in that command line. The session dies (client exit 255).
# The bracket keeps this shell out of the match. sshd is excluded too.
stop_leftover_oc_mirror() {
	r "ps -eo pid=,args= | awk '/[o]c-mirror --v2/ && \$0 !~ /sshd/ { print \$1 }' | while read -r pid; do kill \"\$pid\" 2>/dev/null || true; done; true"
	r "sleep 2; true"
}

# Same retry as r(), for a host that is not $HOST.
rx() {
	local _h="$1"; shift
	local _out _rc=0 _try=1 _max=6
	while [ "$_try" -le "$_max" ]; do
		_rc=0
		_out=$(ssh -n -o BatchMode=yes -o ServerAliveInterval=30 -o ConnectTimeout=30 \
			-o StrictHostKeyChecking=no -o LogLevel=ERROR "$_h" "$*" 2>&1) || _rc=$?
		if [ "$_rc" -ne 255 ]; then
			echo "$_out"
			return "$_rc"
		fi
		log "  (SSH attempt $_try/$_max to $_h failed, retrying)"
		_try=$(( _try + 1 ))
		[ "$_try" -le "$_max" ] && sleep 15
	done
	echo "$_out"
	return "$_rc"
}

# Long commands. Output stays on this process's stdout so a load is visible
# while it runs. A dropped SSH (255) is tried again; any other exit is final.
_ssh_stream() {
	local _h="$1"; shift
	local _try=1 _max=6 _rc=0
	while [ "$_try" -le "$_max" ]; do
		_rc=0
		ssh -n -o BatchMode=yes -o ServerAliveInterval=30 -o ConnectTimeout=30 \
			-o StrictHostKeyChecking=no -o LogLevel=ERROR "$_h" "$@" || _rc=$?
		if [ "$_rc" -ne 255 ]; then
			return "$_rc"
		fi
		log "  (SSH attempt $_try/$_max to $_h failed, retrying)"
		_try=$(( _try + 1 ))
		[ "$_try" -le "$_max" ] && sleep 15
	done
	return "$_rc"
}

run_test() {
	local name="$1"; shift
	local out rc=0
	out=$(r "$@") || rc=$?
	if [ $rc -eq 0 ]; then
		_pass "$name"
	else
		local reason
		reason=$(echo "$out" | grep -v '^$' | tail -2 | tr '\n' ' ')
		_fail "$name" "${reason:-(exit $rc)}"
		log "  --- output (last 30 lines) ---"
		echo "$out" | tail -30 | while IFS= read -r line; do log "  | $line"; done
		log "  --- end ---"
	fi
	return $rc
}

run_stream() {
	local name="$1"; shift
	local rc=0
	r "$@" || rc=$?
	if [ $rc -eq 0 ]; then
		_pass "$name"
	else
		_fail "$name" "(exit $rc)"
	fi
	return $rc
}

run_critical() {
	if ! run_test "$@"; then
		ABORT=1
	fi
}

run_critical_stream() {
	if ! run_stream "$@"; then
		ABORT=1
	fi
}

_keep_hint() {
	log "  Host state kept. Inspect with:"
	log "    ssh $HOST"
	log "  Full wipe next time: $0 --reset $BRANCH"
}

check_disks() {
	local out mp pct avail rc=0
	log "  Disk space:"
	out=$(r "df -P / /home 2>/dev/null | awk 'NR>1 {gsub(/%/,\"\",\$5); print \$6, \$5, \$4}'") || true
	while read -r mp pct avail; do
		[ -n "$mp" ] || continue
		log "    host $mp ${pct}% used (${avail} avail)"
		if [ "$pct" -ge "$DISK_FAIL_PCT" ] 2>/dev/null; then
			_fail "Disk space $mp" "${pct}% used (limit ${DISK_FAIL_PCT}%)"
			ABORT=1
			rc=1
		elif [ "$pct" -ge "$DISK_WARN_PCT" ] 2>/dev/null; then
			log "    WARNING: host $mp at ${pct}%"
		fi
	done <<< "$out"
	return $rc
}

# Exit 0 when the mirror registry catalog lists $1. The pull-secret stays
# on the Z VM; this only prints a short catalog snippet on failure.
reg_has() {
	local needle="$1"
	local py b64 qneedle
	py=$(cat <<'PY'
import json, os, ssl, sys, urllib.request
needle = sys.argv[1]
secret = os.path.expanduser("~/.aba/mirror/mirror/pull-secret-mirror.json")
auths = json.load(open(secret))["auths"]
host = next(iter(auths))
req = urllib.request.Request(
    "https://" + host + "/v2/_catalog?n=1000",
    headers={"Authorization": "Basic " + auths[host]["auth"]},
)
body = urllib.request.urlopen(
    req, context=ssl._create_unverified_context(), timeout=30
).read().decode()
def listed(repo, needle):
    # Operator repos are <org>/<name>/<image>, so the name is a middle
    # segment (web-terminal/web-terminal-operator-bundle). Match whole
    # segments so ubi9/ubi does not hit ubi9/ubi-minimal.
    parts = repo.split("/")
    want = needle.split("/")
    n = len(want)
    return any(parts[i:i + n] == want for i in range(len(parts) - n + 1))

repos = json.loads(body).get("repositories") or []
if any(listed(r, needle) for r in repos):
    sys.exit(0)
print(body[:500])
sys.exit(1)
PY
)
	b64=$(printf '%s' "$py" | base64 -w0)
	qneedle=$(printf '%q' "$needle")
	r "echo $b64 | base64 -d > /tmp/aba-reg-has.py && python3 /tmp/aba-reg-has.py $qneedle; rc=\$?; rm -f /tmp/aba-reg-has.py; exit \$rc"
}

# Exit 0 when the mirrored repository containing $1 has an s390x image.
# A catalog hit is not enough. A manifest list is opened and the linux/s390x
# entry's config blob must say s390x. oc-mirror stores the published index.
reg_arch_s390x() {
	local needle="$1"
	local py b64 qneedle
	py=$(cat <<'PY'
import json, os, ssl, sys, urllib.request
needle = sys.argv[1]
secret = os.path.expanduser("~/.aba/mirror/mirror/pull-secret-mirror.json")
auths = json.load(open(secret))["auths"]
host = next(iter(auths))
ctx = ssl._create_unverified_context()

def get(url, accept=None):
    headers = {"Authorization": "Basic " + auths[host]["auth"]}
    if accept:
        headers["Accept"] = accept
    req = urllib.request.Request("https://" + host + url, headers=headers)
    with urllib.request.urlopen(req, context=ctx, timeout=60) as resp:
        return resp.read()

def listed(repo, needle):
    parts = repo.split("/")
    want = needle.split("/")
    n = len(want)
    return any(parts[i:i + n] == want for i in range(len(parts) - n + 1))

cat = json.loads(get("/v2/_catalog?n=1000"))
repos = [r for r in cat.get("repositories", []) if listed(r, needle)]
if not repos:
    print("no repository contains " + needle)
    sys.exit(1)
repo = repos[0]
tags = json.loads(get("/v2/" + repo + "/tags/list")).get("tags") or []
tags = [t for t in tags if not t.endswith(".sig")]
if not tags:
    print("no tags for " + repo)
    sys.exit(1)
tag = "latest" if "latest" in tags else tags[0]
accept_index = ",".join([
    "application/vnd.oci.image.index.v1+json",
    "application/vnd.docker.distribution.manifest.list.v2+json",
    "application/vnd.oci.image.manifest.v1+json",
    "application/vnd.docker.distribution.manifest.v2+json",
])
accept_one = ",".join([
    "application/vnd.docker.distribution.manifest.v2+json",
    "application/vnd.oci.image.manifest.v1+json",
])
# Ask for the index. A single-manifest Accept makes the registry
# return the first platform, which is amd64 for this image.
man = json.loads(get("/v2/" + repo + "/manifests/" + tag, accept_index))
mt = man.get("mediaType", "")
if "list" in mt or "index" in mt or "manifests" in man:
    entries = man.get("manifests") or []
    s390 = [m for m in entries if (m.get("platform") or {}).get("os") == "linux" and (m.get("platform") or {}).get("architecture") == "s390x"]
    if not s390:
        print("no s390x platform in " + repo + ":" + tag)
        sys.exit(1)
    man = json.loads(get("/v2/" + repo + "/manifests/" + s390[0]["digest"], accept_one))
    if "manifests" in man:
        print("nested manifest list for " + repo + ":" + tag)
        sys.exit(1)
digest = man["config"]["digest"]
cfg = json.loads(get("/v2/" + repo + "/blobs/" + digest))
arch = cfg.get("architecture", "")
print(repo + ":" + tag + " " + arch)
if arch != "s390x":
    sys.exit(1)
PY
)
	b64=$(printf '%s' "$py" | base64 -w0)
	qneedle=$(printf '%q' "$needle")
	r "echo $b64 | base64 -d > /tmp/aba-reg-arch.py && python3 /tmp/aba-reg-arch.py $qneedle; rc=\$?; rm -f /tmp/aba-reg-arch.py; exit \$rc"
}

# Run a bash script on $1. Same SSH retry as r(). The script's exit is final.
_remote_bash() {
	local _h="$1" _script="$2"
	local _out _rc=0 _try=1 _max=6
	while [ "$_try" -le "$_max" ]; do
		_rc=0
		_out=$(printf '%s\n' "$_script" | ssh -o BatchMode=yes -o ServerAliveInterval=30 \
			-o ConnectTimeout=30 -o StrictHostKeyChecking=no -o LogLevel=ERROR \
			"$_h" "bash -s" 2>&1) || _rc=$?
		if [ "$_rc" -ne 255 ]; then
			echo "$_out"
			return "$_rc"
		fi
		log "  (SSH attempt $_try/$_max to $_h failed, retrying)"
		_try=$(( _try + 1 ))
		[ "$_try" -le "$_max" ] && sleep 15
	done
	echo "$_out"
	return "$_rc"
}

# ── --reset: wipe this test's trees only ────────────────────────
phase_reset() {
	if [ "$DO_RESET" -ne 1 ]; then
		log "=== No --reset: reusing host state (ABA Make stamps skip done work) ==="
		return
	fi
	log "=== --reset: wiping test trees, registry, and ~/aba ==="

	r "cd ~/aba 2>/dev/null && aba -d mirror uninstall --yes --delete-data; true"

	r "rm -rf ~/aba ~/.aba"
	r "rm -f ~/.kvm.conf"
	r "sudo sed -i '/${REG_FQDN}/d' /etc/hosts; true"
	# Wipe ALL dnsmasq confs (not just aba-*) to clear stale listen-address
	# directives and other leftovers from prior manual setups.
	r "sudo rm -f /etc/dnsmasq.d/*.conf; sudo systemctl restart dnsmasq 2>/dev/null; true"

	# Restore original resolv.conf so external DNS works for git clone.
	r "[ -f /etc/resolv.conf.aba-backup ] && sudo cp /etc/resolv.conf.aba-backup /etc/resolv.conf || true"

	# If DNS is still broken (e.g. backup also pointed to a dead dnsmasq),
	# fall back to a public resolver so git clone can proceed.
	if ! r "dig +short +timeout=3 github.com" | grep -q '^[0-9]'; then
		log "  DNS broken after reset; adding temporary upstream resolver"
		r "echo 'nameserver 8.8.8.8' | sudo tee /etc/resolv.conf > /dev/null"
	fi

	_pass "Reset"
}

# ── Phase 1: Infrastructure prerequisites ────────────────────────
phase_prereqs() {
	log "=== Phase 1: Infrastructure prerequisites ==="

	r "[ -f ~/.ssh/id_rsa ] || ssh-keygen -t rsa -N '' -f ~/.ssh/id_rsa -q"
	r "grep -q \"\$(cat ~/.ssh/id_rsa.pub)\" ~/.ssh/authorized_keys 2>/dev/null || { cat ~/.ssh/id_rsa.pub >> ~/.ssh/authorized_keys; chmod 600 ~/.ssh/authorized_keys; }"

	# z/VM guests cannot reach their own external IP ("No route to host").
	# Since everything runs on one host, use loopback for bastion-ip / DNS / registry.
	HOST_IP="127.0.0.1"
	log "  Using HOST_IP=$HOST_IP (z/VM external IP is not self-routable)"

	_pass "Prerequisites"
}

# ── Phase 2: Setup (clone or update, install, platform=kvm) ─────
phase_setup() {
	log "=== Phase 2: Setup ==="
	[ "$ABORT" -eq 1 ] && { _skip "Setup (prereqs failed)"; return; }

	run_critical "Pull secret present" \
		"test -f ~/.pull-secret.json"

	if r "test -d ~/aba/.git" >/dev/null; then
		log "  Updating existing clone to '$BRANCH' ..."
		run_critical "Git update" \
			"cd ~/aba && git fetch origin && git checkout $BRANCH && git reset --hard origin/$BRANCH"
	elif r "test -e ~/aba" >/dev/null; then
		_abort "Git clone" "~/aba exists but is not a git clone; re-run with --reset"
		return
	else
		log "  Cloning branch '$BRANCH' ..."
		run_critical "Git clone" \
			"git clone --branch $BRANCH --single-branch $GIT_REPO ~/aba"
	fi
	[ "$ABORT" -eq 1 ] && return

	# origin/$BRANCH is behind the checkout that launched this script.
	# Overlay that checkout so the run tests the release candidate.
	log "  Overlaying bastion checkout onto ~/aba ..."
	_src=$(cd "$(dirname "$0")/../.." && pwd)
	# A fresh clone already has catalogs/. GNU tar then refuses to mkdir that
	# same path out of this archive (ENOENT) and the overlay aborts. Remove
	# the paths this archive replaces, then extract.
	# No ssh -n: the archive is the remote tar's stdin.
	r "cd ~/aba && rm -rf scripts tui templates catalogs && rm -f Makefile VERSION CHANGELOG.md cli/Makefile"
	if tar -C "$_src" -czf - scripts tui templates Makefile VERSION cli/Makefile catalogs CHANGELOG.md \
		| ssh -o BatchMode=yes -o ServerAliveInterval=30 -o ConnectTimeout=30 \
			-o StrictHostKeyChecking=no -o LogLevel=ERROR "$HOST" 'cd ~/aba && tar xzf -'; then
		_pass "Overlay bastion tree"
	else
		_abort "Overlay bastion tree" "copy to $HOST failed"
		return
	fi

	log "  Running ./install ..."
	run_critical "ABA install" \
		"cd ~/aba && ./install"

	run_critical "Architecture = s390x" \
		"cd ~/aba && uname -m | grep -q s390x"

	log "  Configuring aba.conf ..."
	r "cd ~/aba && aba < /dev/null 2>/dev/null || true"
	run_critical "Configure aba.conf" \
		"cd ~/aba && aba --channel stable --version latest --platform kvm"

	r "cd ~/aba && aba --noask"

	# Registry FQDN: use /etc/hosts (reliable across all dnsmasq configs).
	# Remove stale entries first (e.g. old virbr0 IP from previous setups).
	r "sudo sed -i '/${REG_FQDN}/d' /etc/hosts"
	r "echo '${HOST_IP} ${REG_FQDN}' | sudo tee -a /etc/hosts > /dev/null"

	run_critical "Registry FQDN in /etc/hosts" \
		"grep -q '${HOST_IP}.*${REG_FQDN}' /etc/hosts"

	log "  Setting up DNS (dnsmasq) via ABA ..."
	run_critical "Setup DNS" \
		"cd ~/aba && aba setup dns -y --bastion-ip $HOST_IP"

	# If dnsmasq has no upstream (resolv.conf.aba-backup was also 127.0.0.1),
	# add a public resolver so external names (registry.redhat.io, github.com) resolve.
	if ! r "dig +short +timeout=3 github.com @127.0.0.1" | grep -q '^[0-9]'; then
		log "  Adding public upstream DNS (dnsmasq had none)"
		r "echo 'server=8.8.8.8' | sudo tee /etc/dnsmasq.d/aba-upstream.conf > /dev/null && sudo systemctl restart dnsmasq"
	fi
	# resolv.conf names only dnsmasq. A restart leaves a gap, and oc-mirror
	# then fails the sync with "connection refused" to 127.0.0.1:53.
	r "grep -q '^nameserver 8.8.8.8' /etc/resolv.conf || echo 'nameserver 8.8.8.8' | sudo tee -a /etc/resolv.conf >/dev/null"

	log "  Setting up NTP (chrony) via ABA ..."
	run_critical "Setup NTP" \
		"cd ~/aba && aba setup ntp -y --bastion-ip $HOST_IP"

	run_test "ABA architecture is s390x" \
		"cd ~/aba && ABA_ROOT=\$PWD bash -c 'source scripts/include_all.sh; test \"\$ARCH\" = s390x'"

	run_test "auto registry vendor is Quay" \
		"cd ~/aba && ABA_ROOT=\$PWD bash -c 'source scripts/include_all.sh; reg_vendor=auto; test \"\$(resolved_reg_vendor)\" = quay'"

	run_test "OKD refuses s390x" \
		"cd ~/aba && ABA_ROOT=\$PWD bash -c 'source scripts/include_all.sh; source scripts/dist-okd.sh; dist_target_problem kvm | grep -q \"not supported for OKD\"'"

	run_test "cli Makefile keeps s390x" \
		"make -C ~/aba/cli --no-print-directory --eval='show: ; @echo ARCH=\$(ARCH)' show | grep -qx ARCH=s390x"

	r "rm -f ~/.kvm.conf ~/aba/kvm.conf; cd ~/aba && timeout 25 aba kvm" || true
	run_test "s390x KVM boots disk then cdrom" \
		"grep -q '^KVM_BOOT_ARGS=hd,cdrom' ~/aba/kvm.conf"
	run_test "s390x KVM graphics are off" \
		"grep -q '^KVM_GRAPHICS_ARGS=none' ~/aba/kvm.conf"
}

# ── Phase 3: CLI tools ──────────────────────────────────────────
phase_cli() {
	log "=== Phase 3: CLI tools ==="
	[ "$ABORT" -eq 1 ] && { _skip "CLI tools (setup failed)"; return; }

	run_test "CLI download" \
		"cd ~/aba && aba cli"

	run_test "oc binary is s390x" \
		"file \$(which oc) | grep -qi 'S/390'"

	run_test "openshift-install is s390x" \
		"file \$(which openshift-install) | grep -qi 'S/390'"

	run_test "oc-mirror is s390x" \
		"file \$(which oc-mirror) | grep -qi 'S/390'"
}

# ── Phase 3b: OMR on its own port ───────────────────────────────
# Install only. The release is synced into the Docker registry later.
# quay.service is one per user, so this registry is removed before that.
phase_omr() {
	log "=== Phase 3b: OMR install on port ${OMR_PORT} ==="
	[ "$ABORT" -eq 1 ] && { _skip "OMR install (prior failure)"; return; }

	# A previous attempt leaves quay.service and this data dir.
	r "if [ -d ~/aba/omr ]; then cd ~/aba && aba -y -d omr uninstall --yes --delete-data || true; fi; rm -rf ~/aba/omr ~/aba-omr-data; systemctl --user stop quay.service >/dev/null 2>&1 || true; true"

	r "cd ~/aba && aba mirror --name omr >/dev/null 2>&1 || true"
	r "cd ~/aba && aba -d omr --reg-host ${REG_FQDN} --reg-port ${OMR_PORT} --vendor omr --data-dir ~/aba-omr-data"
	r "cd ~/aba && aba mirror --name omr"

	run_critical "OMR mirror.conf is port ${OMR_PORT}" \
		"grep -E '^reg_port=${OMR_PORT}([[:space:]]|\$)' ~/aba/omr/mirror.conf && grep -E '^reg_vendor=omr([[:space:]]|\$)' ~/aba/omr/mirror.conf && grep -E '^data_dir=.*aba-omr-data' ~/aba/omr/mirror.conf"
	[ "$ABORT" -eq 1 ] && return

	run_critical_stream "OMR install on port ${OMR_PORT}" \
		"cd ~/aba && aba -y -d omr install"
	[ "$ABORT" -eq 1 ] && { log "  Left ~/aba/omr and ~/aba-omr-data"; return; }

	run_critical "OMR answers on port ${OMR_PORT}" \
		"code=\$(curl -k -sS -o /dev/null -w '%{http_code}' --connect-timeout 10 https://${REG_FQDN}:${OMR_PORT}/v2/); echo HTTP_\$code; echo \$code | grep -qE '^(200|401)\$'"
	[ "$ABORT" -eq 1 ] && { log "  Left ~/aba/omr and ~/aba-omr-data"; return; }

	run_critical_stream "OMR uninstall" \
		"cd ~/aba && aba -y -d omr uninstall --yes --delete-data"
	[ "$ABORT" -eq 1 ] && { log "  Left ~/aba/omr and ~/aba-omr-data"; return; }

	if run_test "OMR port ${OMR_PORT} is closed" \
		"code=\$(curl -k -sS -o /dev/null -w '%{http_code}' --connect-timeout 5 --max-time 8 https://${REG_FQDN}:${OMR_PORT}/v2/ || true); echo HTTP_\$code; echo \$code | grep -vqE '^(200|401)\$'"; then
		r "rm -rf ~/aba/omr ~/aba-omr-data"
	else
		ABORT=1
		log "  Left ~/aba/omr and ~/aba-omr-data"
	fi
}

# ── Phase 4: Mirror registry ────────────────────────────────────
phase_mirror() {
	log "=== Phase 4: Mirror registry ==="
	[ "$ABORT" -eq 1 ] && { _skip "Mirror registry (prior failure)"; return; }

	r "cd ~/aba && aba mirror --name mirror >/dev/null 2>&1 || true"

	# Docker is the registry this run fills. Classic Quay is heavy on this
	# guest. OMR is installed on its own port in phase_omr and removed
	# before this sync, so the release is mirrored once.
	r "cd ~/aba && aba -d mirror --reg-host ${REG_FQDN} --vendor docker"

	r "cd ~/aba && aba mirror --name mirror"

	# mirror/Makefile is created with the mirror directory. A fresh clone
	# does not have that directory yet, so this check cannot run in setup.
	run_test "Quay tarball name is s390x" \
		"make -C ~/aba/mirror --no-print-directory --eval='show: ; @echo MR=\$(MR_ARCH)' show | grep -qx MR=s390x"

	# Ensure the registry is in a clean state before install.
	if ! r "curl -k -sS -o /dev/null -w '%{http_code}' --connect-timeout 5 https://${REG_FQDN}:8443/v2/" 2>&1 | grep -qE '(200|401)'; then
		log "  Registry not responding — cleaning up for fresh install"
		r "cd ~/aba && aba -d mirror uninstall --yes --delete-data 2>/dev/null; true"
		r "podman stop -a 2>/dev/null; podman rm -a -f 2>/dev/null; sudo podman stop -a 2>/dev/null; sudo podman rm -a -f 2>/dev/null; true"
	fi

	log "  Installing registry (skipped by Make if .available) ..."
	run_critical_stream "Registry install" \
		"cd ~/aba && aba -y -d mirror install"

	run_test "Registry health check" \
		"code=\$(curl -k -sS -o /dev/null -w '%{http_code}' --connect-timeout 10 https://${REG_FQDN}:8443/v2/); echo HTTP_\$code; echo \$code | grep -qE '^(200|401)\$'"
}

# ── Phase 5: Image sync ─────────────────────────────────────────
phase_sync() {
	log "=== Phase 5: Image sync ==="
	[ "$ABORT" -eq 1 ] && { _skip "Image sync (prior failure)"; return; }

	if r "cd ~/aba && aba -d mirror check-image" >/dev/null; then
		_pass "Image sync (already in registry)"
	else
		log "  Syncing images (may take 10-15 min) ..."
		# --retry 2 is ABA's outer loop: three full syncs. oc-mirror's own
		# blob retries already ran inside the attempt that timed out.
		run_critical_stream "Image sync" \
			"cd ~/aba && aba -y -d mirror sync --retry 2"
	fi
	[ "$ABORT" -eq 1 ] && return

	if ! run_test "Release image in registry" \
		"cd ~/aba && aba -d mirror verify"; then
		return
	fi

	# Stop and start keep the data. verify must still see the release.
	run_critical_stream "Registry stop" \
		"cd ~/aba && aba -y -d mirror stop"
	[ "$ABORT" -eq 1 ] && return
	run_test "Registry does not answer while stopped" \
		"code=\$(curl -k -sS -o /dev/null -w '%{http_code}' --connect-timeout 5 https://${REG_FQDN}:8443/v2/ || true); echo HTTP_\$code; echo \$code | grep -vqE '^(200|401)\$'"
	run_critical_stream "Registry start" \
		"cd ~/aba && aba -y -d mirror start"
	[ "$ABORT" -eq 1 ] && return
	run_test "Release image is present after restart" \
		"cd ~/aba && aba -d mirror verify"
}

# ── Phase 6: ISC generation ─────────────────────────────────────
phase_isc() {
	log "=== Phase 6: ISC generation ==="
	[ "$ABORT" -eq 1 ] && { _skip "ISC generation (prior failure)"; return; }

	run_test "ISC generated" \
		"cd ~/aba && aba -d mirror imagesetconf"

	run_test "Image set architecture is only s390x" \
		"awk '/^    architectures:/{p=1; next} p && /^    - /{print; next} p {exit}' ~/aba/mirror/data/imageset-config.yaml | grep -qx '    - s390x'"

	# The next release that Cincinnati can reach from this version. No sync
	# and no cluster: imagesetconf rejects a target that has no path, then
	# the file is put back so save does not mirror the upgrade.
	log "  Upgrade image set (current release and the next reachable one)"
	local up_rc=0 up_out
	up_out=$(_remote_bash "$HOST" '
set -eu
cd "$HOME/aba"
cp -a mirror/mirror.conf /tmp/aba-mirror.conf.l1up
cp -a aba.conf /tmp/aba-aba.conf.l1up
restore() {
	cp -a /tmp/aba-mirror.conf.l1up mirror/mirror.conf || true
	cp -a /tmp/aba-aba.conf.l1up aba.conf || true
	aba -d mirror imagesetconf >/dev/null || true
}
trap restore EXIT
cur=$(sed -n "s/^ocp_version=//p" aba.conf | awk "NR==1 { print \$1 }")
ch=$(sed -n "s/^ocp_channel=//p" aba.conf | awk "NR==1 { print \$1 }")
test -n "$cur"
test -n "$ch"
tgt=$(ABA_ROOT="$PWD" bash -c "source scripts/include_all.sh >/dev/null; fetch_upgrade_targets \"\$1\" \"\$2\" | awk -F\"\\t\" \"NF{print \\\$2; exit}\"" _ "$cur" "$ch")
# The channel tip has no successor. Prove the path from the previous release.
if [ -z "$tgt" ]; then
	minor=$(printf "%s" "$cur" | awk -F. "{print \$1\".\"\$2}")
	prev=$(ABA_ROOT="$PWD" bash -c "source scripts/include_all.sh >/dev/null; fetch_all_versions \"\$1\" \"\$2\" | grep -vx \"\$3\" | tail -1" _ "$ch" "$minor" "$cur")
	test -n "$prev"
	tgt=$(ABA_ROOT="$PWD" bash -c "source scripts/include_all.sh >/dev/null; fetch_upgrade_targets \"\$1\" \"\$2\" | awk -F\"\\t\" \"NF{print \\\$2; exit}\"" _ "$prev" "$ch")
	test -n "$tgt"
	sed -i "s/^ocp_version=.*/ocp_version=${prev}/" aba.conf
	cur=$prev
fi
test -n "$tgt"
if grep -q "^[#]*ocp_upgrade_to=" mirror/mirror.conf; then
	sed -i "s/^[#]*ocp_upgrade_to=.*/ocp_upgrade_to=${tgt}/" mirror/mirror.conf
else
	printf "ocp_upgrade_to=%s\n" "$tgt" >> mirror/mirror.conf
fi
aba -d mirror imagesetconf
grep -q "minVersion: ${cur}$" mirror/data/imageset-config.yaml
grep -q "maxVersion: ${tgt}$" mirror/data/imageset-config.yaml
grep -q "shortestPath: true" mirror/data/imageset-config.yaml
echo "upgrade ${cur} -> ${tgt}"
') || up_rc=$?
	if [ "$up_rc" -eq 0 ]; then
		_pass "Upgrade image set has a real path"
	else
		local up_reason
		up_reason=$(echo "$up_out" | grep -v '^$' | tail -2 | tr '\n' ' ')
		_fail "Upgrade image set has a real path" "${up_reason:-(exit $up_rc)}"
		log "  --- output (last 30 lines) ---"
		echo "$up_out" | tail -30 | while IFS= read -r line; do log "  | $line"; done
		log "  --- end ---"
	fi
}

# ── Phase 7: Additional images ──────────────────────────────────
phase_images() {
	log "=== Phase 7: Additional images ==="
	[ "$ABORT" -eq 1 ] && { _skip "Additional images (prior failure)"; return; }

	run_test "aba image add" \
		"cd ~/aba && aba image add registry.redhat.io/ubi9/ubi:latest"

	# image add writes images.conf. The image set file is rewritten by imagesetconf.
	run_test "Image set contains the added image" \
		"cd ~/aba && aba -d mirror imagesetconf && grep -q 'registry.redhat.io/ubi9/ubi:latest' mirror/data/imageset-config.yaml"

	run_test "aba image list shows image" \
		"cd ~/aba && aba image list | grep '/'"

	# The release sync can leave oc-mirror holding port 55000. The next
	# sync then fails before it copies the added image.
	stop_leftover_oc_mirror

	# Sync while the image is still configured, so the registry check is
	# the bytes oc-mirror stored, not only the imageset line.
	run_stream "Sync added image into the registry" \
		"cd ~/aba && aba -y -d mirror sync --retry 2"
	if reg_has "ubi9/ubi"; then
		_pass "Added image is in the registry"
		local arch_rc=0 arch_out
		arch_out=$(reg_arch_s390x "ubi9/ubi") || arch_rc=$?
		if [ "$arch_rc" -eq 0 ]; then
			_pass "Added image is s390x"
		else
			local arch_reason
			arch_reason=$(echo "$arch_out" | grep -v '^$' | tail -2 | tr '\n' ' ')
			_fail "Added image is s390x" "${arch_reason:-(exit $arch_rc)}"
		fi
	else
		_fail "Added image is in the registry" "ubi9/ubi missing from the registry catalog"
	fi

	run_test "aba image remove" \
		"cd ~/aba && aba image remove registry.redhat.io/ubi9/ubi:latest"

	run_test "aba image list empty" \
		"cd ~/aba && aba image list 2>&1 | grep -q 'No additional images'"

	run_test "Image set drops the added image" \
		"cd ~/aba && aba -d mirror imagesetconf && ! grep -q 'registry.redhat.io/ubi9/ubi:latest' mirror/data/imageset-config.yaml"
}

# ── Phase 8: ISO generation ─────────────────────────────────────
phase_iso() {
	log "=== Phase 8: ISO generation ==="
	[ "$ABORT" -eq 1 ] && { _skip "ISO generation (prior failure)"; return; }

	# Dummy network for ISO generation — we won't install, just verify ISO creation.
	# All IPs must be within machine_network; dns_servers stays 127.0.0.1 (our dnsmasq).
	local _domain
	_domain=$(r "cd ~/aba && grep '^domain=' aba.conf | cut -d= -f2") || _domain="example.com"
	_domain=$(echo "$_domain" | tr -d '[:space:]')

	r "cd ~/aba && aba --machine-network 10.0.0.0/24 --gateway 10.0.0.1 --ntp 10.0.0.1"

	# create-cluster-conf.sh keeps an existing cluster.conf. The ISO step
	# below writes master_mem=16, so a reused tree would fail the floor check.
	r "rm -f ~/aba/$SNO_NAME/cluster.conf"
	r "cd ~/aba && aba cluster --name $SNO_NAME --type sno >/dev/null 2>&1 || true"
	r "cd ~/aba && aba cluster --name $SNO_NAME --type sno"
	run_test "s390x master_mem is 24" \
		"grep -E '^master_mem=24' ~/aba/$SNO_NAME/cluster.conf"
	r "cd ~/aba && aba -d $SNO_NAME --starting-ip 10.0.0.100 --master-cpu 8 --master-memory 16 --ports enc0"
	r "sed -i 's/^#*data_disk=.*/data_disk=/' ~/aba/$SNO_NAME/cluster.conf"
	# The ISO target stops while agent-config.yaml still has a placeholder MAC.
	# Same locally administered address as the bare-metal phase. Nothing is booted.
	r "printf '%s\n' '02:00:00:00:00:02' > ~/aba/$SNO_NAME/macs.conf"
	# Skip network checks (arping, NTP reachability) — we use dummy IPs for ISO-only.
	r "cd ~/aba && aba --verify conf"

	# Add DNS records for the dummy cluster so preflight passes.
	r "printf 'address=/api.${SNO_NAME}.${_domain}/10.0.0.100\naddress=/.apps.${SNO_NAME}.${_domain}/10.0.0.100\n' \
		| sudo tee /etc/dnsmasq.d/aba-${SNO_NAME}.${_domain}.conf > /dev/null && sudo systemctl restart dnsmasq"

	check_disks || true

	log "  Generating ISO (Make skips if agent.s390x.iso exists) ..."
	run_stream "ISO generated" \
		"cd ~/aba && aba -y -d $SNO_NAME iso"

	run_test "ISO file is s390x" \
		"ls ~/aba/$SNO_NAME/iso-agent-based/agent.s390x.iso"

	run_test "ISO kernel is s390x" \
		"iso=\$HOME/aba/$SNO_NAME/iso-agent-based/agent.s390x.iso; tmp=\$(mktemp -d); if command -v bsdtar >/dev/null; then bsdtar -xf \"\$iso\" -C \"\$tmp\"; elif command -v xorriso >/dev/null; then xorriso -osirrox on -indev \"\$iso\" -extract / \"\$tmp\" >/dev/null; else echo no-iso-tool >&2; exit 1; fi; k=\$(find \"\$tmp\" -type f \\( -name vmlinuz -o -name kernel.img \\) | head -1); test -n \"\$k\"; file \"\$k\" | grep -Eqi 'S/390|s390'; rm -rf \"\$tmp\""

	run_test "butane is s390x" \
		"file \$(which butane) | grep -qi 'S/390'"

	run_test "agent-config names enc0" \
		"f=\$(find ~/aba/$SNO_NAME -name agent-config.yaml | head -1); test -n \"\$f\"; grep -q 'name: enc0' \"\$f\""
	run_test "install-config architecture is s390x" \
		"f=\$(find ~/aba/$SNO_NAME -name install-config.yaml | head -1); test -n \"\$f\"; grep -q 'architecture: s390x' \"\$f\""
}

# ── Bare-metal ISO (no VM) ───────────────────────────────────────
phase_bm_iso() {
	log "=== Phase 9: Bare-metal ISO ==="
	[ "$ABORT" -eq 1 ] && { _skip "Bare-metal ISO (prior failure)"; return; }

	local _domain
	_domain=$(r "cd ~/aba && grep '^domain=' aba.conf | cut -d= -f2") || _domain="example.com"
	_domain=$(echo "$_domain" | tr -d '[:space:]')

	# platform=bm only changes the ISO config. Nothing is booted.
	r "cd ~/aba && aba --platform bm"
	r "rm -f ~/aba/sno-bm/cluster.conf"
	r "cd ~/aba && aba cluster --name sno-bm --type sno >/dev/null 2>&1 || true"
	r "cd ~/aba && aba cluster --name sno-bm --type sno"
	r "cd ~/aba && aba -d sno-bm --starting-ip 10.0.0.110 --master-cpu 8 --master-memory 16 --ports enc0"
	r "sed -i 's/^#*data_disk=.*/data_disk=/' ~/aba/sno-bm/cluster.conf"
	# One real MAC, or the bare-metal review stops on the placeholder.
	# Locally administered, and never attached to a VM. SNO has one port.
	r "printf '%s\n' '02:00:00:00:00:01' > ~/aba/sno-bm/macs.conf"
	r "cd ~/aba && aba --verify conf"
	r "printf 'address=/api.sno-bm.${_domain}/10.0.0.110\naddress=/.apps.sno-bm.${_domain}/10.0.0.110\n' \
		| sudo tee /etc/dnsmasq.d/aba-sno-bm.${_domain}.conf > /dev/null && sudo systemctl restart dnsmasq"

	run_stream "Bare-metal ISO generated" \
		"cd ~/aba && aba -y -d sno-bm iso"
	run_test "Bare-metal ISO file is s390x" \
		"ls ~/aba/sno-bm/iso-agent-based/agent.s390x.iso"
	run_test "Bare-metal agent-config names enc0" \
		"f=\$(find ~/aba/sno-bm -name agent-config.yaml | head -1); test -n \"\$f\"; grep -q 'name: enc0' \"\$f\""
	run_test "Bare-metal agent-config has the test MAC" \
		"f=\$(find ~/aba/sno-bm -name agent-config.yaml | head -1); test -n \"\$f\"; grep -q '02:00:00:00:00:01' \"\$f\""
	run_test "Bare-metal install-config architecture is s390x" \
		"f=\$(find ~/aba/sno-bm -name install-config.yaml | head -1); test -n \"\$f\"; grep -q 'architecture: s390x' \"\$f\""

	r "cd ~/aba && aba --platform kvm"
}

# ── Save, wipe the registry, load ────────────────────────────────
phase_saveload() {
	log "=== Phase 10: Save and load ==="
	[ "$ABORT" -eq 1 ] && { _skip "Save and load (prior failure)"; return; }
	check_disks || true

	# A sync that was killed can leave oc-mirror on port 55000. The next
	# save then exits before it copies anything.
	stop_leftover_oc_mirror

	run_critical_stream "Mirror save" \
		"cd ~/aba && aba -y -d mirror save --retry 2"
	[ "$ABORT" -eq 1 ] && return
	run_critical "Save archive exists" \
		"find ~/aba/mirror/data -name 'mirror_*.tar' -size +1M | grep -q ."
	[ "$ABORT" -eq 1 ] && return

	run_critical_stream "Registry uninstall" \
		"cd ~/aba && aba -y -d mirror uninstall --yes --delete-data"
	[ "$ABORT" -eq 1 ] && return
	run_critical_stream "Registry reinstall" \
		"cd ~/aba && aba -y -d mirror install"
	[ "$ABORT" -eq 1 ] && return
	run_critical_stream "Mirror load" \
		"cd ~/aba && aba -y -d mirror load --retry 2"
	[ "$ABORT" -eq 1 ] && return
	run_test "Release image is back after load" \
		"cd ~/aba && aba -d mirror verify"
}

# ── One operator plus the operator it requires ──────────────────
phase_operators() {
	log "=== Phase 11: Operator dependency ==="
	[ "$ABORT" -eq 1 ] && { _skip "Operator dependency (prior failure)"; return; }

	r "cp ~/aba/aba.conf /tmp/aba.conf.linuxone-ops"
	run_test "Image set adds the operator web-terminal requires" \
		"cd ~/aba && sed -i 's/^ops=.*/ops=web-terminal/' aba.conf && sed -i 's/^op_sets=.*/op_sets=/' aba.conf && aba -d mirror imagesetconf > /tmp/aba-isc.out 2>&1 && grep -q 'Adding devworkspace-operator (required by web-terminal)' /tmp/aba-isc.out && grep -q web-terminal mirror/data/imageset-config.yaml && grep -q devworkspace-operator mirror/data/imageset-config.yaml"
	if [ "$ABORT" -eq 0 ]; then
		run_stream "Operator images synced" \
			"cd ~/aba && aba -y -d mirror sync --retry 2"
		if reg_has "web-terminal"; then
			_pass "web-terminal is in the registry"
		else
			_fail "web-terminal is in the registry" "web-terminal missing from the registry catalog"
		fi
		if reg_has "devworkspace"; then
			_pass "devworkspace-operator is in the registry"
		else
			_fail "devworkspace-operator is in the registry" "devworkspace missing from the registry catalog"
		fi
	fi
	# Put aba.conf back so the bundle save is not stuck on this operator set.
	r "cp /tmp/aba.conf.linuxone-ops ~/aba/aba.conf && cd ~/aba && aba -d mirror imagesetconf >/dev/null"
}

# ── Light bundle: repo and s390x CLI archives, not the image tar ─
phase_bundle() {
	log "=== Phase 12: Light bundle ==="
	[ "$ABORT" -eq 1 ] && { _skip "Light bundle (prior failure)"; return; }
	check_disks || true

	run_stream "Light bundle created" \
		"cd ~/aba && aba -y bundle --light --out /tmp/linuxone-bundle.tar"
	run_test "Bundle contains an s390x CLI archive" \
		"tar tf /tmp/linuxone-bundle.tar | grep -q s390x"
	r "rm -f /tmp/linuxone-bundle.tar"
}

# ── s390x bundle built here, loaded on the Z VM, ISO from its binaries ─
# The native mirror stays on port 8443. This registry is another port and
# another data directory so the two Docker containers do not share a name
# or a data dir. The mirror directory is renamed on extract because
# ~/.aba state is keyed by that name, and "mirror" is already in use.
ARCH_REG_PORT=8444

# Phase 13 moves ~/bin/oc, openshift-install, and butane aside so the ISO
# is built from the bundle copies. This puts the previous files back.
restore_host_clis() {
	r 'for b in oc openshift-install butane; do
		if [ -e "/tmp/aba-l1-bin-stash/$b" ]; then
			mv -f "/tmp/aba-l1-bin-stash/$b" "$HOME/bin/$b"
		elif [ -e "/tmp/aba-l1-bin-stash/$b.absent" ]; then
			rm -f "$HOME/bin/$b"
		fi
	done
	rm -rf /tmp/aba-l1-bin-stash
	true'
}

# A scratch tree holds rootless podman storage. Those files belong to the
# subuid, so a normal rm leaves the large directory in ~/tmp.
_rm_scratch() {
	local d
	for d in "$@"; do
		[ -e "$d" ] || continue
		if command -v podman >/dev/null 2>&1; then
			podman unshare rm -rf "$d" || rm -rf "$d" || true
		else
			rm -rf "$d" || true
		fi
	done
}

phase_arch() {
	log "=== Phase 13: s390x bundle, load, and ISO from the bundle binaries ==="
	# A dropped SSH can leave the downloaded CLIs in the stash.
	restore_host_clis
	[ "$ABORT" -eq 1 ] && { _skip "s390x bundle (prior failure)"; return; }
	r "sudo rm -f /etc/dnsmasq.d/aba-bundle-iso.*.conf; sudo systemctl restart dnsmasq; true"

	# A previous run of this phase leaves the 8444 registry and the archive.
	# Drop those before the disk check. The native registry on 8443 stays.
	# registry-8444 is this phase's container name (registry-$port).
	r "if [ -x ~/aba-from-bundle/aba/aba ]; then cd ~/aba-from-bundle/aba && ./aba -y -d bundle-mirror uninstall --yes --delete-data; fi; true"
	r "podman rm -f registry-${ARCH_REG_PORT} >/dev/null 2>&1; true"
	r "rm -rf ~/aba-from-bundle ~/aba-s390x-bundle.tar ~/aba-bundle-data"
	for d in "$HOME"/tmp/aba-arch-bundle.*; do
		[ -e "$d" ] || continue
		_rm_scratch "$d"
	done

	check_disks || true
	[ "$ABORT" -eq 1 ] && return

	local src work tarfile isc conf arch_ok=1 ver pct
	local ssh_e="ssh -o BatchMode=yes -o ServerAliveInterval=30 -o ConnectTimeout=30 -o StrictHostKeyChecking=no -o LogLevel=ERROR"

	# This machine is amd64. --arch s390x is the bundle the Z VM can load.
	# A scratch tree keeps the live mirror/ and this aba.conf out of it.
	src=$(cd "$(dirname "$0")/../.." && pwd)
	mkdir -p "$HOME/tmp"
	work=$(mktemp -d "$HOME/tmp/aba-arch-bundle.XXXXXX")
	tarfile="$work/aba-s390x-bundle.tar"
	log "  Scratch tree $work"

	pct=$(df -P "$work" | awk 'NR>1 {gsub(/%/,"",$5); print $5}')
	log "    bastion $(df -P "$work" | awk 'NR>1 {print $6}') ${pct}% used"
	if [ "${pct:-0}" -ge "$DISK_FAIL_PCT" ] 2>/dev/null; then
		_fail "Bastion disk space" "${pct}% used (limit ${DISK_FAIL_PCT}%)"
		ABORT=1
		return
	fi

	log "  Copying a release-only tree ..."
	if ! rsync -a \
		--exclude .git \
		--exclude mirror \
		--exclude test \
		--exclude '**/iso-agent-based' \
		"$src/" "$work/tree/"; then
		_fail "Scratch tree" "rsync of $src failed"
		ABORT=1
		log "  Left $work"
		return
	fi
	rm -rf "$work/tree/mirror"
	mkdir -p "$work/tree/mirror"
	if ! cp "$src/mirror/Makefile" "$work/tree/mirror/Makefile"; then
		_fail "Scratch tree" "mirror/Makefile was not copied"
		ABORT=1
		log "  Left $work"
		return
	fi
	# Release only. Operators and additional images are not what --arch selects.
	sed -i \
		-e 's/^ops=.*/ops=/' \
		-e 's/^op_sets=.*/op_sets=/' \
		-e 's/^excl_operators=false/excl_operators=true/' \
		-e 's/^excl_additional=false/excl_additional=true/' \
		"$work/tree/aba.conf"

	# Private HOME so this bundle's task stamps stay out of the bastion ~/.aba.
	# The pull secret path in aba.conf is still ~/.pull-secret.json.
	mkdir -p "$work/home"
	ln -sfn "$HOME/.pull-secret.json" "$work/home/.pull-secret.json"
	log "  Building the s390x bundle (one release; this takes a while) ..."
	if ! ( cd "$work/tree" && HOME="$work/home" ./aba -y bundle --arch s390x --out "$tarfile" ) >"$work/bundle.log" 2>&1; then
		tail -40 "$work/bundle.log" | while IFS= read -r line; do log "  | $line"; done
		_fail "s390x bundle" "aba bundle --arch s390x failed (see $work/bundle.log)"
		ABORT=1
		return
	fi
	_pass "s390x bundle created"

	if grep -q 'This run builds the s390x release' "$work/bundle.log"; then
		_pass "--arch told the operator this run is s390x"
	else
		_fail "--arch told the operator this run is s390x" "bundle log has no s390x release line"
		arch_ok=0
	fi

	isc=$(tar tf "$tarfile" | grep '^aba/mirror/data/imageset-config.yaml$' | head -1)
	conf=$(tar tf "$tarfile" | grep '^aba/aba.conf$' | head -1)
	if [ -z "$isc" ] || [ -z "$conf" ]; then
		_fail "Bundle layout" "archive has no imageset or aba.conf"
		arch_ok=0
	else
		if tar -xOf "$tarfile" "$isc" | awk '/^    architectures:/{p=1; next} p && /^    - /{print; next} p {exit}' | grep -qx '    - s390x' \
			&& ! tar -xOf "$tarfile" "$isc" | grep -q '^  platforms:'; then
			_pass "Bundle image set architecture is only s390x"
		else
			_fail "Bundle image set architecture is only s390x" "see $isc in $tarfile"
			arch_ok=0
		fi
		if tar -xOf "$tarfile" "$conf" | grep -q '^mirror_arch='; then
			_fail "Bundle aba.conf stores no architecture" "mirror_arch= is in the archive"
			arch_ok=0
		else
			_pass "Bundle aba.conf stores no architecture"
		fi
	fi
	# grep -q returns on the first match and closes the pipe. pipefail then
	# reports tar's SIGPIPE, so the check fails even when the archive has
	# the s390x installers.
	if ! tar tf "$tarfile" | grep s390x >/dev/null; then
		_fail "Bundle contains an s390x installer" "no s390x path in $tarfile"
		arch_ok=0
	else
		_pass "Bundle contains an s390x installer"
	fi
	if [ "$arch_ok" -ne 1 ]; then
		ABORT=1
		log "  Left $work"
		return
	fi

	log "  Copying the bundle to $HOST ..."
	if ! rsync -a --partial -e "$ssh_e" "$tarfile" "$HOST:aba-s390x-bundle.tar"; then
		_fail "Copy bundle to LinuxONE" "rsync to $HOST failed"
		ABORT=1
		log "  Left $work and the remote file if the copy was partial"
		return
	fi
	_pass "Bundle copied to LinuxONE"

	# Extract beside ~/aba. The tar root is aba/ after the bundle rename.
	run_critical "Extract bundle" \
		"rm -rf ~/aba-from-bundle && mkdir ~/aba-from-bundle && tar -C ~/aba-from-bundle -xf ~/aba-s390x-bundle.tar && test -f ~/aba-from-bundle/aba/aba.conf && test -d ~/aba-from-bundle/aba/mirror/data"
	[ "$ABORT" -eq 1 ] && { log "  Left $work and ~/aba-s390x-bundle.tar on $HOST"; return; }

	run_critical_stream "Install the bundle" \
		"cd ~/aba-from-bundle/aba && ./install"
	[ "$ABORT" -eq 1 ] && { log "  Left $work and ~/aba-from-bundle on $HOST"; return; }

	# Registry state is keyed by the directory name. "mirror" is already the
	# native registry. Load still unpacks aba-transfer.tar through the path
	# mirror/data, and installer tarballs are read from mirror/<vendor>.
	# A symlink keeps both of those paths working.
	run_critical "Point mirror at the bundle registry dir" \
		"cd ~/aba-from-bundle/aba && mv mirror bundle-mirror && ln -s bundle-mirror mirror && test -f mirror/data/aba-transfer.tar && test -d mirror/docker"
	[ "$ABORT" -eq 1 ] && { log "  Left $work and ~/aba-from-bundle on $HOST"; return; }

	# NetworkManager rewrites resolv.conf during the long bundle build.
	# dig does not read /etc/hosts, so dnsmasq has to be the nameserver again.
	r "grep -q '${REG_FQDN}' /etc/hosts || echo '${HOST_IP} ${REG_FQDN}' | sudo tee -a /etc/hosts >/dev/null"
	r "grep -q '^nameserver 127.0.0.1' /etc/resolv.conf || sudo sed -i '1i nameserver 127.0.0.1' /etc/resolv.conf"

	run_critical_stream "Install the bundle registry" \
		"cd ~/aba-from-bundle/aba && ./aba -y -d bundle-mirror --reg-host ${REG_FQDN} --reg-port ${ARCH_REG_PORT} --vendor docker --data-dir ~/aba-bundle-data install"
	[ "$ABORT" -eq 1 ] && { log "  Left $work and ~/aba-from-bundle on $HOST"; return; }

	run_critical_stream "Load the bundle mirror" \
		"cd ~/aba-from-bundle/aba && ./aba -y -d bundle-mirror load --retry 2"
	[ "$ABORT" -eq 1 ] && { log "  Left $work and ~/aba-from-bundle on $HOST"; return; }

	run_test "Bundle registry answers on port ${ARCH_REG_PORT}" \
		"code=\$(curl -k -sS -o /dev/null -w '%{http_code}' --connect-timeout 10 https://${REG_FQDN}:${ARCH_REG_PORT}/v2/); echo HTTP_\$code; echo \$code | grep -qE '^(200|401)\$'" || arch_ok=0

	ver=$(r "sed -n 's/^ocp_version=//p' ~/aba-from-bundle/aba/aba.conf | awk '{print \$1}'")
	ver=$(printf '%s' "$ver" | tr -d '[:space:]')
	if [ -n "$ver" ]; then
		run_test "Loaded release ${ver}-s390x is s390x" \
			"skopeo inspect --tls-verify=false --authfile ~/.aba/mirror/bundle-mirror/pull-secret-mirror.json docker://${REG_FQDN}:${ARCH_REG_PORT}/ocp4/openshift4/openshift/release-images:${ver}-s390x | grep -q '\"Architecture\": *\"s390x\"'" || arch_ok=0
	else
		_fail "Loaded release is s390x" "ocp_version is empty"
		arch_ok=0
	fi

	# Phase 3 already put oc and openshift-install on this host from a
	# download. Hide those so this ISO uses the copies stored in the
	# bundle, and the installer aba extracts from this bundle's release.
	if [ "$arch_ok" -eq 1 ]; then
		log "  ISO from the bundle binaries"
		check_disks || true
		if [ "$ABORT" -eq 1 ]; then
			log "  Left $work, ~/aba-from-bundle, and the registry on port ${ARCH_REG_PORT}"
			return
		fi
		if run_test "Bundle CLIs are the archived s390x binaries" 'set -euo pipefail
mkdir -p "$HOME/bin" /tmp/aba-l1-bin-stash
restore_bins() {
	rc=$?
	trap - EXIT
	for b in oc openshift-install butane; do
		if [ -e "/tmp/aba-l1-bin-stash/$b" ]; then
			mv -f "/tmp/aba-l1-bin-stash/$b" "$HOME/bin/$b" || true
		elif [ -e "/tmp/aba-l1-bin-stash/$b.absent" ]; then
			rm -f "$HOME/bin/$b" || true
		fi
	done
	rm -rf /tmp/aba-l1-bin-stash || true
	exit "$rc"
}
trap restore_bins EXIT
for b in oc openshift-install butane; do
	if [ -e "/tmp/aba-l1-bin-stash/$b" ] || [ -e "/tmp/aba-l1-bin-stash/$b.absent" ]; then
		rm -f "$HOME/bin/$b"
		continue
	fi
	if [ -e "$HOME/bin/$b" ]; then
		mv "$HOME/bin/$b" "/tmp/aba-l1-bin-stash/$b"
	else
		: > "/tmp/aba-l1-bin-stash/$b.absent"
	fi
done
if [ -d "$HOME/.aba/runner" ]; then
	find "$HOME/.aba/runner" -mindepth 1 -maxdepth 1 -type d \( \
		-name "cli:install:oc" -o -name "cli:install:oc:*" \
		-o -name "cli:install:openshift-install" -o -name "cli:install:openshift-install:*" \
		-o -name "cli:install:butane" -o -name "cli:install:butane:*" \
		\) -exec rm -rf {} +
fi
cd "$HOME/aba-from-bundle/aba"
make -sC cli oc openshift-install butane
td=$(mktemp -d)
tar -C "$td" -xzf cli/openshift-install-linux-s390x-*.tar.gz openshift-install
cmp "$td/openshift-install" "$HOME/bin/openshift-install"
rm -rf "$td"
ok=0
for t in cli/openshift-client-linux-s390x-*.tar.gz; do
	td=$(mktemp -d)
	tar -C "$td" -xzf "$t" oc || { rm -rf "$td"; continue; }
	if cmp -s "$td/oc" "$HOME/bin/oc"; then
		ok=1
	fi
	rm -rf "$td"
done
test "$ok" -eq 1
cmp cli/butane-s390x "$HOME/bin/butane"
file "$HOME/bin/openshift-install" | grep -Eqi "S/390|s390"
file "$HOME/bin/oc" | grep -Eqi "S/390|s390"
file "$HOME/bin/butane" | grep -Eqi "S/390|s390"
"$HOME/bin/openshift-install" version >/dev/null
sha256sum "$HOME/bin/openshift-install" | awk "{print \$1}" > /tmp/aba-l1-oi.sha
sha256sum "$HOME/bin/oc" | awk "{print \$1}" > /tmp/aba-l1-oc.sha
trap - EXIT
'; then
			if ! run_test "Bundle ISO configured" 'set -euo pipefail
cd "$HOME/aba-from-bundle/aba"
rm -rf bundle-iso
./aba cluster --name bundle-iso --type sno >/dev/null 2>&1 || true
./aba cluster --name bundle-iso --type sno
# The bundle keeps the bastion machine network. 10.0.0.120 is the native
# lab range and is rejected. Use .120 inside the bundle network.
cidr=$(sed -n "s/^machine_network=//p" aba.conf | awk "{print \$1}")
test -n "$cidr"
addr=${cidr%%/*}
ip=$(printf "%s\n" "$addr" | awk -F. "{printf \"%s.%s.%s.120\", \$1, \$2, \$3}")
test -n "$ip"
./aba -d bundle-iso --starting-ip "$ip" --master-cpu 8 --master-memory 24 --ports enc0
sed -i "s/^#*data_disk=.*/data_disk=/" bundle-iso/cluster.conf
printf "%s\n" "02:00:00:00:00:03" > bundle-iso/macs.conf
./aba --verify conf
if grep -q "^image_source=" bundle-iso/cluster.conf; then
	sed -i "s/^image_source=.*/image_source=bundle-mirror/" bundle-iso/cluster.conf
else
	printf "%s\n" "image_source=bundle-mirror" >> bundle-iso/cluster.conf
fi
grep -qx "image_source=bundle-mirror" bundle-iso/cluster.conf
dom=$(sed -n "s/^domain=//p" aba.conf | awk "{print \$1}")
test -n "$dom"
printf "address=/api.bundle-iso.%s/%s\naddress=/.apps.bundle-iso.%s/%s\n" "$dom" "$ip" "$dom" "$ip" | sudo tee "/etc/dnsmasq.d/aba-bundle-iso.${dom}.conf" >/dev/null
sudo systemctl restart dnsmasq
'; then
				arch_ok=0
			fi
			if [ "$arch_ok" -eq 1 ]; then
				if ! run_stream "Bundle ISO generated" \
					"cd ~/aba-from-bundle/aba && ./aba -y -d bundle-iso --image-source bundle-mirror iso"; then
					arch_ok=0
				fi
			fi
			if [ "$arch_ok" -eq 1 ]; then
				run_test "Bundle ISO file is s390x" \
					"ls ~/aba-from-bundle/aba/bundle-iso/iso-agent-based/agent.s390x.iso" || arch_ok=0
				run_test "Bundle ISO kernel is s390x" \
					"iso=\$HOME/aba-from-bundle/aba/bundle-iso/iso-agent-based/agent.s390x.iso; tmp=\$(mktemp -d); if command -v bsdtar >/dev/null; then bsdtar -xf \"\$iso\" -C \"\$tmp\"; elif command -v xorriso >/dev/null; then xorriso -osirrox on -indev \"\$iso\" -extract / \"\$tmp\" >/dev/null; else echo no-iso-tool >&2; rm -rf \"\$tmp\"; exit 1; fi; k=\$(find \"\$tmp\" -type f \\( -name vmlinuz -o -name kernel.img \\) | head -1); test -n \"\$k\" && file \"\$k\" | grep -Eqi 'S/390|s390'; rc=\$?; rm -rf \"\$tmp\"; exit \$rc" || arch_ok=0
				run_test "Bundle ISO installer came from port ${ARCH_REG_PORT}" \
					"f=\$(find ~/aba-from-bundle/aba/bundle-iso -name 'openshift-install-mirror-*-${ARCH_REG_PORT}' -type f | head -1); test -n \"\$f\" && file \"\$f\" | grep -Eqi 'S/390|s390' && test -z \"\$(find ~/aba-from-bundle/aba/bundle-iso -name 'openshift-install-mirror-*-8443' -type f)\"" || arch_ok=0
				run_test "Bundle agent-config names enc0" \
					"f=\$(find ~/aba-from-bundle/aba/bundle-iso -name agent-config.yaml | head -1); test -n \"\$f\" && grep -q 'name: enc0' \"\$f\"" || arch_ok=0
				run_test "Bundle agent-config has the test MAC" \
					"f=\$(find ~/aba-from-bundle/aba/bundle-iso -name agent-config.yaml | head -1); test -n \"\$f\" && grep -q '02:00:00:00:00:03' \"\$f\"" || arch_ok=0
				run_test "Bundle install-config architecture is s390x" \
					"f=\$(find ~/aba-from-bundle/aba/bundle-iso -name install-config.yaml | head -1); test -n \"\$f\" && grep -q 'architecture: s390x' \"\$f\"" || arch_ok=0
				run_test "ISO left the bundle oc and openshift-install in place" \
					'oi=$(sha256sum "$HOME/bin/openshift-install" | awk "{print \$1}"); ocsum=$(sha256sum "$HOME/bin/oc" | awk "{print \$1}"); test "$oi" = "$(cat /tmp/aba-l1-oi.sha)" && test "$ocsum" = "$(cat /tmp/aba-l1-oc.sha)"' || arch_ok=0
			fi
			if [ "$arch_ok" -eq 1 ]; then
				r "rm -rf ~/aba-from-bundle/aba/bundle-iso"
				r "sudo rm -f /etc/dnsmasq.d/aba-bundle-iso.*.conf; sudo systemctl restart dnsmasq; true"
			fi
		else
			arch_ok=0
		fi
		restore_host_clis
		r "rm -f /tmp/aba-l1-oi.sha /tmp/aba-l1-oc.sha; true"
	fi

	# The native registry on 8443 stays. This one exists only for the bundle.
	if [ "$arch_ok" -eq 1 ]; then
		r "cd ~/aba-from-bundle/aba && ./aba -y -d bundle-mirror uninstall --yes --delete-data; true"
		r "rm -rf ~/aba-from-bundle ~/aba-s390x-bundle.tar ~/aba-bundle-data"
		_rm_scratch "$work"
	else
		ABORT=1
		log "  Left $work, ~/aba-from-bundle, and the registry on port ${ARCH_REG_PORT}"
	fi
}

# Append $1's public key to $2 so aba can SSH from the client to the registry.
_authorize_key() {
	local _from="$1" _to="$2" _pub
	_pub=$(ssh -n -o BatchMode=yes -o ConnectTimeout=30 \
		-o StrictHostKeyChecking=no -o LogLevel=ERROR "$_from" 'cat ~/.ssh/id_rsa.pub') || return 1
	[ -n "$_pub" ] || return 1
	printf '%s\n' "$_pub" | ssh -o BatchMode=yes -o ConnectTimeout=30 \
		-o StrictHostKeyChecking=no -o LogLevel=ERROR "$_to" \
		'umask 077; mkdir -p ~/.ssh; cat > ~/.ssh/.aba-l1-pub; touch ~/.ssh/authorized_keys; grep -qxF -f ~/.ssh/.aba-l1-pub ~/.ssh/authorized_keys || cat ~/.ssh/.aba-l1-pub >> ~/.ssh/authorized_keys; rm -f ~/.ssh/.aba-l1-pub'
}

# ── Registry on the other LinuxONE host, then load the saved mirror ─
# The client is $HOST. The registry process is on $REMOTE (the other Z VM).
# Port 8445 and ~/aba-l1remote-data keep the host's existing registry.
# Directory l1remote inside the client's ~/aba keeps this state off mirror/.
phase_remote() {
	log "=== Phase 14: Remote mirror on the other LinuxONE host ==="
	[ "$ABORT" -eq 1 ] && { _skip "Remote mirror (prior failure)"; return; }

	local reg_path ver parallel="" arch_ok=1

	# Drop a previous attempt of this phase. registry-8443 on the other host stays.
	# ~/aba-l1remote is the old full-tree copy. A leftover ACCEPT would make
	# install think the port was already open, and uninstall would not be
	# the step that closes it.
	rx "$REMOTE" "podman rm -f registry-${REMOTE_PORT} >/dev/null 2>&1; rm -rf ~/aba-l1remote-data; while sudo iptables -C INPUT -p tcp --dport ${REMOTE_PORT} -j ACCEPT >/dev/null 2>&1; do sudo iptables -D INPUT -p tcp --dport ${REMOTE_PORT} -j ACCEPT; done; true"
	r "rm -rf ~/aba-l1remote ~/aba/l1remote ~/.aba/mirror/l1remote"

	log "  Authorizing SSH from the client to $REMOTE"
	if ! _authorize_key "$HOST" "$REMOTE"; then
		_abort "SSH to the other LinuxONE host" "could not install the client key"
		return
	fi
	if [ "$HOST" != "$ARCHIVE_HOST" ]; then
		log "  Authorizing SSH from $ARCHIVE_HOST so the saved mirror can be copied"
		if ! _authorize_key "$ARCHIVE_HOST" "$HOST"; then
			_abort "SSH for the mirror copy" "could not install the archive host key"
			return
		fi
	fi
	_pass "SSH to the other LinuxONE host"

	# dig does not read /etc/hosts. The client's dnsmasq has to answer the name.
	log "  Pointing $REMOTE_FQDN at $REMOTE_IP on the client"
	if ! r "printf '%s\n' 'address=/${REMOTE_FQDN}/${REMOTE_IP}' | sudo tee /etc/dnsmasq.d/aba-l1mirror.conf >/dev/null && sudo systemctl restart dnsmasq"; then
		_abort "DNS for the remote registry" "dnsmasq restart failed"
		return
	fi
	got=$(r "dig +short ${REMOTE_FQDN}" | awk 'NF { p = $0 } END { print p }' | tr -d '[:space:]')
	if [ "$got" != "$REMOTE_IP" ]; then
		_abort "DNS for the remote registry" "dig ${REMOTE_FQDN} returned '${got:-nothing}'"
		return
	fi
	_pass "Client resolves ${REMOTE_FQDN}"

	r "mkdir -p ~/.aba; if [ ! -f ~/.aba/ssh.conf ]; then printf '%s\n' 'StrictHostKeyChecking no' 'UserKnownHostsFile=/dev/null' 'BatchMode=yes' 'ConnectTimeout=15' 'LogLevel=ERROR' > ~/.aba/ssh.conf; fi"
	if ! r "test -s ~/.pull-secret.json"; then
		log "  Copying the pull secret to the client"
		scp -o BatchMode=yes -o ConnectTimeout=30 -o StrictHostKeyChecking=no -o LogLevel=ERROR \
			"$HOME/.pull-secret.json" "${HOST}:.pull-secret.json" || {
			_abort "Pull secret" "copy to $HOST failed"
			return
		}
	fi

	reg_path=$(rx "$ARCHIVE_HOST" "sed -nE 's/^reg_path=([^[:space:]#]*).*/\1/p' ~/aba/mirror/mirror.conf" | awk 'NF { p = $0 } END { print p }' | tr -d '[:space:]')
	if [ -z "$reg_path" ]; then
		_abort "Saved mirror" "reg_path is empty on $ARCHIVE_HOST"
		return
	fi
	log "  Saved mirror path is ${reg_path}"

	# Phase 2 already put the scripts on the client. A second directory
	# name is enough. Replacing ~/aba/mirror would take down the local registry.
	log "  Preparing ~/aba/l1remote on the client"
	if ! r "test -f ~/aba/aba && test -f ~/aba/mirror/Makefile"; then
		_abort "Client ABA tree" "~/aba is missing aba or mirror/Makefile"
		return
	fi
	if ! r "mkdir -p ~/aba/l1remote/docker ~/aba/l1remote/data && cp -a ~/aba/mirror/Makefile ~/aba/l1remote/Makefile"; then
		_abort "Mirror directory l1remote" "could not create it in ~/aba"
		return
	fi
	_pass "Mirror directory l1remote is on the client"

	if rx "$ARCHIVE_HOST" "test -f ~/aba/mirror/docker/docker-reg-image-s390x.tgz"; then
		log "  Copying the s390x registry image"
		if [ "$HOST" = "$ARCHIVE_HOST" ]; then
			r "cp -l ~/aba/mirror/docker/docker-reg-image-s390x.tgz ~/aba/l1remote/docker/ 2>/dev/null || cp ~/aba/mirror/docker/docker-reg-image-s390x.tgz ~/aba/l1remote/docker/"
		else
			if ! rx "$ARCHIVE_HOST" "rsync -a -q -e 'ssh -o BatchMode=yes -o StrictHostKeyChecking=no -o LogLevel=ERROR' ~/aba/mirror/docker/docker-reg-image-s390x.tgz ${HOST}:aba/l1remote/docker/docker-reg-image-s390x.tgz"; then
				_abort "s390x registry image" "copy to $HOST failed"
				return
			fi
		fi
	fi

	log "  Copying the saved mirror (the large archive)"
	if [ "$HOST" = "$ARCHIVE_HOST" ]; then
		if ! r "cp -l ~/aba/mirror/data/imageset-config.yaml ~/aba/mirror/data/aba-transfer.tar ~/aba/mirror/data/mirror_*.tar ~/aba/l1remote/data/ 2>/dev/null || cp ~/aba/mirror/data/imageset-config.yaml ~/aba/mirror/data/aba-transfer.tar ~/aba/mirror/data/mirror_*.tar ~/aba/l1remote/data/"; then
			_abort "Saved mirror" "could not link the archive on $HOST"
			return
		fi
	else
		avail=$(r "df -P ~ | awk 'NR>1 { print \$4 }'" | awk 'NF { p = $0 } END { print p }' | tr -d '[:space:]')
		if [ -n "$avail" ] && [ "$avail" -lt 30000000 ] 2>/dev/null; then
			_abort "Disk space" "$HOST has ${avail}KB free, the archive needs about 30GB"
			return
		fi
		if ! rx "$ARCHIVE_HOST" "rsync -a --partial -q -e 'ssh -o BatchMode=yes -o StrictHostKeyChecking=no -o LogLevel=ERROR' ~/aba/mirror/data/imageset-config.yaml ~/aba/mirror/data/aba-transfer.tar ~/aba/mirror/data/mirror_*.tar ${HOST}:aba/l1remote/data/"; then
			_abort "Saved mirror" "rsync to $HOST failed"
			return
		fi
	fi
	_pass "Saved mirror is on the client"

	# Eight parallel copies exhaust the 8 GB host. The 24 GB host keeps the default.
	if [ "$HOST" = "$REMOTE" ]; then
		parallel="OC_MIRROR_PARALLEL_IMAGES=2 "
		log "  The client is the 8 GB host, so the load uses 2 parallel copies"
	fi

	log "  Installing the Docker registry on $REMOTE ($REMOTE_FQDN:$REMOTE_PORT)"
	if ! _ssh_stream "$HOST" "cd ~/aba && ./aba -y -d l1remote --reg-host ${REMOTE_FQDN} --reg-port ${REMOTE_PORT} --reg-path ${reg_path} --reg-ssh-key ~/.ssh/id_rsa --reg-ssh-user linux1 --vendor docker --data-dir ~/aba-l1remote-data install"; then
		_abort "Remote registry install" "aba install on $REMOTE failed"
		log "  Left ~/aba/l1remote on $HOST and port ${REMOTE_PORT} on $REMOTE"
		return
	fi
	_pass "Remote registry install"

	log "  Loading the saved mirror into $REMOTE_FQDN:$REMOTE_PORT"
	if ! _ssh_stream "$HOST" "cd ~/aba && ${parallel}./aba -y -d l1remote load --retry 2"; then
		_abort "Remote mirror load" "aba load into $REMOTE failed"
		log "  Left ~/aba/l1remote on $HOST and port ${REMOTE_PORT} on $REMOTE"
		return
	fi
	_pass "Remote mirror load"

	ver=$(r "sed -n 's/^[[:space:]]*minVersion:[[:space:]]*//p' ~/aba/l1remote/data/imageset-config.yaml" | awk 'NF { print; exit }' | tr -d '[:space:]')
	if [ -z "$ver" ]; then
		_fail "Loaded release is s390x" "minVersion is empty"
		arch_ok=0
	else
		if ! r "command -v skopeo >/dev/null || sudo dnf install -y skopeo"; then
			_fail "Loaded release is s390x" "skopeo is not available"
			arch_ok=0
		elif r "skopeo inspect --tls-verify=false --authfile ~/.aba/mirror/l1remote/pull-secret-mirror.json docker://${REMOTE_FQDN}:${REMOTE_PORT}${reg_path}/openshift/release-images:${ver}-s390x | grep -q '\"Architecture\": *\"s390x\"'"; then
			_pass "Loaded release ${ver}-s390x is s390x"
		else
			_fail "Loaded release ${ver}-s390x is s390x" "skopeo did not report s390x"
			arch_ok=0
		fi
	fi

	if [ "$arch_ok" -eq 1 ]; then
		r "cd ~/aba && ./aba -y -d l1remote uninstall --yes --delete-data; true"
		# The other host rejects new ports except SSH. Install inserts an
		# iptables ACCEPT. Uninstall has to remove that rule.
		if rx "$REMOTE" "sudo iptables -C INPUT -p tcp --dport ${REMOTE_PORT} -j ACCEPT >/dev/null 2>&1"; then
			_fail "Remote uninstall closed port ${REMOTE_PORT}" "tcp/${REMOTE_PORT} is still accepted"
			ABORT=1
			log "  Left ~/aba/l1remote on $HOST and port ${REMOTE_PORT} on $REMOTE"
			return
		fi
		code=$(r "curl -sk -o /dev/null -w '%{http_code}' --connect-timeout 5 --max-time 8 https://${REMOTE_IP}:${REMOTE_PORT}/v2/" || true)
		code=$(printf '%s\n' "$code" | awk 'NF { p = $0 } END { print p }')
		if printf '%s\n' "$code" | grep -qE '^(200|401)$'; then
			_fail "Remote uninstall closed port ${REMOTE_PORT}" "https://${REMOTE_IP}:${REMOTE_PORT}/v2/ returned ${code}"
			ABORT=1
			log "  Left ~/aba/l1remote on $HOST and port ${REMOTE_PORT} on $REMOTE"
			return
		fi
		_pass "Remote uninstall closed port ${REMOTE_PORT}"
		r "rm -rf ~/aba/l1remote"
		rx "$REMOTE" "rm -rf ~/aba-l1remote-data; true"
		r "sudo rm -f /etc/dnsmasq.d/aba-l1mirror.conf; sudo systemctl restart dnsmasq; true"
		_pass "Remote registry removed"
	else
		ABORT=1
		log "  Left ~/aba/l1remote on $HOST and the registry on port ${REMOTE_PORT}"
	fi
}

# ── Teardown: --clean after PASS only ────────────────────────────
phase_final_cleanup() {
	if [ "$FAIL" -gt 0 ]; then
		log "=== Keeping host state (tests failed) ==="
		_keep_hint
		return
	fi
	if [ "$DO_CLEAN" -ne 1 ]; then
		log "=== Keeping host state (no --clean) ==="
		_keep_hint
		return
	fi
	log "=== --clean after PASS ==="

	r "cd ~/aba 2>/dev/null && aba -d mirror uninstall --yes --delete-data; true"
	r "rm -rf ~/aba ~/.aba"
	r "rm -f ~/.kvm.conf"
	r "sudo sed -i '/${REG_FQDN}/d' /etc/hosts; true"
	r "sudo rm -f /etc/dnsmasq.d/*.conf; sudo systemctl restart dnsmasq 2>/dev/null; true"

	_pass "Final cleanup"
}

# ── Report ───────────────────────────────────────────────────────
report() {
	local e=$(( $(date +%s) - START ))
	echo
	echo "═══════════════════════════════════════════════════════════"
	echo "  ABA s390x Test Report — $(date '+%Y-%m-%d %H:%M')"
	echo "  Branch: $BRANCH  Host: $HOST  Duration: $((e/60))m$((e%60))s"
	echo "  Flags:  reset=$DO_RESET  clean=$DO_CLEAN"
	echo "═══════════════════════════════════════════════════════════"
	for r in "${RESULTS[@]}"; do printf '  %s\n' "$r"; done
	echo "───────────────────────────────────────────────────────────"
	printf '  PASS: %d  FAIL: %d  SKIP: %d\n' "$PASS" "$FAIL" "$SKIP"
	echo "═══════════════════════════════════════════════════════════"
	if [ "$FAIL" -eq 0 ]; then
		echo "  ✓ ALL TESTS PASSED"
	else
		echo "  ✗ SOME TESTS FAILED"
	fi
	echo
}

# ── Main ─────────────────────────────────────────────────────────
main() {
	if [ "${LINUXONE_ONLY:-}" = remote ]; then
		log "ABA s390x remote mirror — client=$HOST registry=$REMOTE"
		log ""
		phase_remote
		report
		[ "$FAIL" -gt 0 ] && exit 1
		exit 0
	fi

	# Re-check the two phases that failed when the channel tip has no
	# successor and the added image is a manifest list.
	if [ "${LINUXONE_ONLY:-}" = upgrade-image ]; then
		log "ABA s390x upgrade image set and added image — host=$HOST"
		log ""
		phase_isc
		phase_images
		report
		[ "$FAIL" -gt 0 ] && exit 1
		exit 0
	fi

	# Re-check the operator catalog entries. The images are already in the
	# registry; this does not wipe the host.
	if [ "${LINUXONE_ONLY:-}" = operators ]; then
		log "ABA s390x operator catalog — host=$HOST"
		log ""
		phase_operators
		report
		[ "$FAIL" -gt 0 ] && exit 1
		exit 0
	fi

	log "ABA s390x test run — branch=$BRANCH host=$HOST reset=$DO_RESET clean=$DO_CLEAN"
	log ""

	local arch
	arch=$(r "uname -m") || { echo "ERROR: Cannot SSH to $HOST" >&2; exit 1; }
	echo "$arch" | grep -q s390x || { echo "ERROR: Host $HOST is $arch, not s390x" >&2; exit 1; }
	log "Connected to $HOST (arch=$arch)"

	phase_reset
	check_disks || true
	phase_prereqs
	phase_setup
	phase_cli
	phase_omr
	phase_mirror
	phase_sync
	phase_isc
	phase_images
	phase_iso
	phase_bm_iso
	phase_saveload
	phase_operators
	phase_bundle
	phase_arch
	phase_remote
	check_disks || true
	phase_final_cleanup
	report

	[ "$FAIL" -gt 0 ] && exit 1
	exit 0
}

main
