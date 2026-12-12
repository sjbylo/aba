#!/usr/bin/env bash
# Deploy must drop a file that left the worktree, and must not wipe the pool.
# No pools or SSH. sync_source runs against local stand-in homes.
set -euo pipefail

_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
_E2E_DIR="$(cd "$_SCRIPT_DIR/.." && pwd)"

pass=0
fail=0
_lacks() { ! grep -qxF "$1" "$2"; }
_tar_has() { tar tzf "$1" | grep -qxF "$2"; }
_tar_lacks() { ! tar tzf "$1" | grep -qxF "$2"; }
_no_stat() { ! grep -q 'Cannot stat' "$1"; }
_md5_has() { grep -q " ${1}$" "$2"; }
_md5_lacks() { ! grep -q " ${1}$" "$2"; }
_tree_cksum() {
	local root="$1"
	(
		set -o pipefail
		cd "$root" && while IFS= read -r _f || [ -n "$_f" ]; do
			[ -n "$_f" ] || continue
			[ -e "$_f" ] || [ -L "$_f" ] || continue
			printf '%s\n' "$_f"
		done < "$E2E_SOURCE_FILELIST" | xargs -d $'\n' md5sum | md5sum | awk '{print $1}'
	)
}
_assert() {
	local desc="$1"
	shift
	if "$@"; then
		echo "  PASS: $desc"
		pass=$(( pass + 1 ))
	else
		echo "  FAIL: $desc"
		fail=$(( fail + 1 ))
	fi
}

BASE=$(mktemp -d /tmp/e2e-deploy-delete.XXXXXX)
trap 'rm -rf "$BASE"' EXIT

REPO="$BASE/repo"
STATE="$BASE/state"
INCOMING="$BASE/incoming"
mkdir -p "$REPO" "$STATE" "$INCOMING"

export E2E_SOURCE_FILELIST="$STATE/source-filelist"
export E2E_SOURCE_MD5SUMS="$STATE/source-md5sums"
export E2E_DEPLOY_MD5SUMS="$STATE/deploy-md5sums"
export E2E_DEPLOY_FILELIST="$STATE/deploy-filelist"
export E2E_LAST_DEPLOY_META="$STATE/last-deploy.meta"
export E2E_DEPLOY_REMOTE_TAR="$INCOMING/tar.gz"
export E2E_DEPLOY_REMOTE_REMOVED="$INCOMING/removed.txt"
export _ABA_ROOT="$REPO"

source "$_E2E_DIR/lib/deploy.sh"

_git() {
	git -C "$REPO" -c user.email=test@example.com -c user.name=test "$@"
}

mkdir -p "$REPO/scripts" "$REPO/templates"
printf '%s\n' v1 > "$REPO/scripts/a.sh"
printf '%s\n' starter > "$REPO/templates/images.conf"
printf '%s\n' keep > "$REPO/templates/other.conf"
printf '%s\n' staged > "$REPO/templates/staged.conf"
printf '%s\n' gone > "$REPO/templates/committed-gone.conf"
_git init -q
_git add scripts templates
_git commit -q -m init
printf '%s\n' extra > "$REPO/templates/extra.txt"
printf '%s\n' ignored > "$REPO/templates/ignored.txt"
printf '%s\n' 'templates/ignored.txt' > "$REPO/.gitignore"
_git add .gitignore
_git commit -q -m ignore

# What the last deploy shipped, plus two paths that must never be deleted.
_deploy_source_files "$REPO" > "$E2E_DEPLOY_FILELIST"
printf '%s\n' templates/ignored.txt mirror/data/blob e2e-sno1/cluster.conf >> "$E2E_DEPLOY_FILELIST"

rm -f "$REPO/templates/images.conf"
_git rm -q templates/committed-gone.conf
_git commit -q -m 'drop committed-gone'
_git rm -q templates/staged.conf
rm -f "$REPO/templates/extra.txt" "$REPO/templates/ignored.txt"
printf '%s\n' v2 > "$REPO/scripts/a.sh"

echo "=== test-deploy-delete ==="

echo "--- removal list ---"
REMOVED="$STATE/removed.txt"
_deploy_removed_paths "$REPO" > "$REMOVED"
_assert "unstaged deletion listed" grep -qxF templates/images.conf "$REMOVED"
_assert "staged deletion listed" grep -qxF templates/staged.conf "$REMOVED"
_assert "committed deletion listed" grep -qxF templates/committed-gone.conf "$REMOVED"
_assert "untracked deletion listed" grep -qxF templates/extra.txt "$REMOVED"
_assert "ignored deletion listed" grep -qxF templates/ignored.txt "$REMOVED"
_assert "dirty file kept" _lacks scripts/a.sh "$REMOVED"
_assert "surviving file kept" _lacks templates/other.conf "$REMOVED"
_assert "mirror data not listed" _lacks mirror/data/blob "$REMOVED"
_assert "cluster file not listed" _lacks e2e-sno1/cluster.conf "$REMOVED"

echo "--- tracked deletions without a previous list ---"
ONLY_TRACKED="$STATE/only-tracked.txt"
: > "$STATE/empty-filelist"
E2E_DEPLOY_FILELIST="$STATE/empty-filelist" E2E_DEPLOY_MD5SUMS="$STATE/missing-md5" \
	_deploy_removed_paths "$REPO" > "$ONLY_TRACKED"
_assert "unstaged still listed" grep -qxF templates/images.conf "$ONLY_TRACKED"
_assert "staged still listed" grep -qxF templates/staged.conf "$ONLY_TRACKED"
_assert "committed needs the previous list" _lacks templates/committed-gone.conf "$ONLY_TRACKED"
_assert "untracked needs the previous list" _lacks templates/extra.txt "$ONLY_TRACKED"

echo "--- md5sums fallback when no file list was saved ---"
MD5FB="$STATE/fallback-md5"
{
	printf '%s\n' "0123456789abcdef0123456789abcdef  templates/extra.txt"
	printf '%s\n' "0123456789abcdef0123456789abcdef  scripts/a.sh"
	printf '%s\n' "0123456789abcdef0123456789abcdef  mirror/data/blob"
} > "$MD5FB"
E2E_DEPLOY_FILELIST="$STATE/no-such-filelist" E2E_DEPLOY_MD5SUMS="$MD5FB" \
	_deploy_removed_paths "$REPO" > "$STATE/from-md5"
_assert "md5 fallback lists deleted extra" grep -qxF templates/extra.txt "$STATE/from-md5"
_assert "md5 fallback keeps existing file" _lacks scripts/a.sh "$STATE/from-md5"
_assert "md5 fallback skips non-manifest" _lacks mirror/data/blob "$STATE/from-md5"

echo "--- tarball omits missing paths ---"
TAR_ERR="$STATE/tar.err"
TAR=""
if TAR=$(_make_source_tar "$REPO" 2>"$TAR_ERR"); then
	_assert "tar succeeds" [ -n "$TAR" ]
else
	_assert "tar succeeds" false
fi
_assert "tar does not say Cannot stat" _no_stat "$TAR_ERR"
_assert "deleted file not in tar" _tar_lacks "$TAR" templates/images.conf
_assert "staged file not in tar" _tar_lacks "$TAR" templates/staged.conf
_assert "other.conf is in tar" _tar_has "$TAR" templates/other.conf
_assert "updated a.sh is in tar" _tar_has "$TAR" scripts/a.sh

echo "--- overlay keeps cluster and mirror data ---"
declare -A FAKE_HOME
_seed_home() {
	local home="$1"
	mkdir -p "$home/aba/scripts" "$home/aba/templates/not-a-file" "$home/aba/mirror/data" "$home/aba/e2e-sno1" "$home/bin"
	printf '%s\n' v1 > "$home/aba/scripts/a.sh"
	printf '%s\n' starter > "$home/aba/templates/images.conf"
	printf '%s\n' keep > "$home/aba/templates/other.conf"
	printf '%s\n' staged > "$home/aba/templates/staged.conf"
	printf '%s\n' gone > "$home/aba/templates/committed-gone.conf"
	printf '%s\n' extra > "$home/aba/templates/extra.txt"
	printf '%s\n' ignored > "$home/aba/templates/ignored.txt"
	printf '%s\n' POOLONLY > "$home/aba/templates/pool-only.txt"
	printf '%s\n' inside > "$home/aba/templates/not-a-file/keep"
	printf '%s\n' MIRROR > "$home/aba/mirror/data/blob"
	printf '%s\n' CLUSTER > "$home/aba/e2e-sno1/cluster.conf"
	printf '%s\n' RUNTIME > "$home/aba/images.conf"
	printf '%s\n' SECRET > "$home/secret"
}
FAKE_HOME[steve]="$BASE/steve"
FAKE_HOME[root]="$BASE/root"
_seed_home "${FAKE_HOME[steve]}"
_seed_home "${FAKE_HOME[root]}"
printf '%s\n' ABSOLUTE > "$BASE/absolute-secret"

_escp() {
	local src="$1" spec="$2"
	local path="${spec#*:}"
	mkdir -p "$(dirname "$path")"
	cp "$src" "$path"
}
_essh() {
	local target="$1"
	shift
	local user="${target%%@*}"
	HOME="${FAKE_HOME[$user]}" bash -c "$*"
}

_ws_before=$(_source_checksum "$REPO")
_stale_md5="$STATE/stale.md5"
(cd "${FAKE_HOME[steve]}/aba" && xargs -d $'\n' md5sum < "$E2E_SOURCE_FILELIST") > "$_stale_md5"
_assert "verify list keeps the deletion" grep -qxF templates/images.conf "$E2E_SOURCE_FILELIST"
_assert "workspace hash skips the missing file" _md5_lacks templates/images.conf "$E2E_SOURCE_MD5SUMS"
_assert "stale tree still hashes images.conf" _md5_has templates/images.conf "$_stale_md5"
_stale=$(_tree_cksum "${FAKE_HOME[steve]}/aba")
_assert "stale copy does not match workspace" [ "$_stale" != "$_ws_before" ]

sync_source "steve@con1.example.com" "$TAR"

for _who in steve root; do
	_home="${FAKE_HOME[$_who]}"
	_assert "$_who images.conf removed" [ ! -e "$_home/aba/templates/images.conf" ]
	_assert "$_who staged.conf removed" [ ! -e "$_home/aba/templates/staged.conf" ]
	_assert "$_who committed-gone removed" [ ! -e "$_home/aba/templates/committed-gone.conf" ]
	_assert "$_who extra removed" [ ! -e "$_home/aba/templates/extra.txt" ]
	_assert "$_who ignored removed" [ ! -e "$_home/aba/templates/ignored.txt" ]
	_assert "$_who a.sh updated" grep -qxF v2 "$_home/aba/scripts/a.sh"
	_assert "$_who other.conf kept" grep -qxF keep "$_home/aba/templates/other.conf"
	_assert "$_who pool-only file kept" grep -qxF POOLONLY "$_home/aba/templates/pool-only.txt"
	_assert "$_who mirror data kept" grep -qxF MIRROR "$_home/aba/mirror/data/blob"
	_assert "$_who cluster file kept" grep -qxF CLUSTER "$_home/aba/e2e-sno1/cluster.conf"
	_assert "$_who runtime images.conf kept" grep -qxF RUNTIME "$_home/aba/images.conf"
	_assert "$_who home secret kept" grep -qxF SECRET "$_home/secret"
done
_assert "absolute secret kept" grep -qxF ABSOLUTE "$BASE/absolute-secret"
_assert "incoming tar cleaned up" [ ! -e "$E2E_DEPLOY_REMOTE_TAR" ]

echo "--- recorded list keeps deletions for the next deploy ---"
_record_source_deploy "$REPO" >/dev/null
_assert "record remembers images.conf" grep -qxF templates/images.conf "$E2E_DEPLOY_FILELIST"
_assert "checksum list keeps images.conf" grep -qxF templates/images.conf "$E2E_SOURCE_FILELIST"
_assert "record drops non-manifest junk" _lacks mirror/data/blob "$E2E_DEPLOY_FILELIST"
_assert "record kept a.sh" grep -qxF scripts/a.sh "$E2E_DEPLOY_FILELIST"
_ws=$(_source_checksum "$REPO")
_pool=$(_tree_cksum "${FAKE_HOME[steve]}/aba")
_assert "pool hash matches workspace" [ "$_pool" = "$_ws" ]

echo "--- dirty file left out of an archive is not deleted ---"
SIDE="$BASE/side"
_seed_home "$SIDE"
SIDE_TAR="$BASE/side.tar.gz"
tar czf "$SIDE_TAR" -C "$REPO" templates/other.conf
# Generator list: a.sh exists, so it is not a removal. images.conf is.
_deploy_removed_paths "$REPO" > "$STATE/side-removed.txt"
HOME="$SIDE" ABA_DEPLOY_TAR="$SIDE_TAR" ABA_DEPLOY_REMOVED="$STATE/side-removed.txt" \
	bash -c "$(_deploy_overlay_remote_sh)"
_assert "dirty a.sh stays when the archive omits it" grep -qxF v1 "$SIDE/aba/scripts/a.sh"
_assert "omitted deletion is still removed" [ ! -e "$SIDE/aba/templates/images.conf" ]
_assert "archive still updates other.conf" grep -qxF keep "$SIDE/aba/templates/other.conf"

echo "--- remote script refuses directories and unsafe paths ---"
UNSAFE="$BASE/unsafe"
_seed_home "$UNSAFE"
printf '%s\n' outside > "$BASE/outside-secret"
UNSAFE_TAR="$BASE/unsafe.tar.gz"
tar czf "$UNSAFE_TAR" -C "$REPO" templates/other.conf
cat > "$STATE/unsafe.txt" <<'EOF'
templates/not-a-file
../secret
/tmp/does-not-matter
templates/pool-only.txt

EOF
# An absolute path under BASE, written as itself, must not be deleted.
printf '%s\n' "$BASE/outside-secret" >> "$STATE/unsafe.txt"
HOME="$UNSAFE" ABA_DEPLOY_TAR="$UNSAFE_TAR" ABA_DEPLOY_REMOVED="$STATE/unsafe.txt" \
	bash -c "$(_deploy_overlay_remote_sh)"
_assert "directory not removed" [ -d "$UNSAFE/aba/templates/not-a-file" ]
_assert "file inside that directory kept" grep -qxF inside "$UNSAFE/aba/templates/not-a-file/keep"
_assert "dotdot path not removed" grep -qxF SECRET "$UNSAFE/secret"
_assert "absolute path not removed" grep -qxF outside "$BASE/outside-secret"
_assert "safe file in the list is removed" [ ! -e "$UNSAFE/aba/templates/pool-only.txt" ]

rm -f "$TAR" "$SIDE_TAR" "$UNSAFE_TAR"

echo ""
echo "Passed: $pass  Failed: $fail"
[ "$fail" -eq 0 ]
