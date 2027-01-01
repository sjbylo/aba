#!/bin/bash
# The host list is split by the recorded test time. A short name gains
# the lab domain. This machine is not a worker.

cd "$(dirname "$0")/../.." || exit 1
# shellcheck source=test/func/lib/func-remote.sh
source test/func/lib/func-remote.sh

pass=0
fail=0
_pass() { pass=$(( pass + 1 )); printf '  PASS: %s\n' "$1"; }
_fail() { fail=$(( fail + 1 )); printf '  FAIL: %s\n' "$1"; }

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

cat > "$tmp/ledger" <<'EOF'
1 aaa 100 test/func/a.sh
1 bbb 50 test/func/b.sh
1 ccc 40 test/func/c.sh
1 ddd 10 test/func/d.sh
EOF

got=$(func_shard_assign 2 "$tmp/ledger" test/func/a.sh test/func/b.sh test/func/c.sh test/func/d.sh)
want=$(printf '%s\n' $'0\ttest/func/a.sh' $'1\ttest/func/b.sh' $'1\ttest/func/c.sh' $'1\ttest/func/d.sh')
if [ "$got" = "$want" ]; then
	_pass "heaviest test is alone, the other three share the second host"
else
	_fail "shard assignment: [$got]"
fi

got=$(func_shard_assign 1 "$tmp/missing" test/func/a.sh test/func/b.sh)
if [ "$(printf '%s\n' "$got" | awk -F '\t' '$1 != 0 { c++ } END { print c+0 }')" = 0 ] \
	&& printf '%s\n' "$got" | grep -q $'0\ttest/func/a.sh' \
	&& printf '%s\n' "$got" | grep -q $'0\ttest/func/b.sh'; then
	_pass "one host gets every test, including one with no ledger line"
else
	_fail "single host: [$got]"
fi

if [ "$(func_remote_host con1)" = "con1.example.com" ] \
	&& [ "$(func_remote_host root@con4)" = "root@con4.example.com" ] \
	&& [ "$(func_remote_host steve@con1.example.com)" = "steve@con1.example.com" ] \
	&& [ "$(func_remote_host localhost)" = "localhost" ]; then
	_pass "short names gain .example.com and user@host is kept"
else
	_fail "host normalize: con1=$(func_remote_host con1) root=$(func_remote_host root@con4) local=$(func_remote_host localhost)"
fi

if func_remote_is_local localhost && ! func_remote_is_local con9.example.com; then
	_pass "this machine is rejected as a worker"
else
	_fail "local detection"
fi

repo=$(mktemp -d)
git -C "$repo" init -q
git -C "$repo" config user.email t@example.com
git -C "$repo" config user.name t
printf 'tracked\n' > "$repo/tracked"
printf 'aba.conf\nignored.txt\nmirror/\n' > "$repo/.gitignore"
printf 'secret\n' > "$repo/ignored.txt"
printf 'ocp_version=4.22.25\n' > "$repo/aba.conf"
printf 'x\n' > "$repo/images.conf"
mkdir -p "$repo/mirror/quay"
printf 'blob\n' > "$repo/mirror/quay/mirror-registry-amd64.tar.gz"
git -C "$repo" add tracked .gitignore
git -C "$repo" commit -q -m t
if func_remote_pack_list "$repo" "$tmp/pack"; then
	_names=$(tr '\0' '\n' < "$tmp/pack")
	if printf '%s\n' "$_names" | grep -qx 'tracked' \
		&& printf '%s\n' "$_names" | grep -qx 'aba.conf' \
		&& printf '%s\n' "$_names" | grep -qx 'images.conf' \
		&& printf '%s\n' "$_names" | grep -qx '.git' \
		&& printf '%s\n' "$_names" | grep -qx 'mirror/quay/mirror-registry-amd64.tar.gz' \
		&& ! printf '%s\n' "$_names" | grep -qx 'ignored.txt'; then
		_pass "the sync list keeps aba.conf, images.conf, git, and the Quay blob, and skips other ignored files"
	else
		_fail "pack list: [$_names]"
	fi
else
	_fail "pack list command failed"
fi

printf 'Results: %s passed, %s failed\n' "$pass" "$fail"
exit "$fail"
