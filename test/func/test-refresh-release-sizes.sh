#!/bin/bash
# The release size refresh copies a fresh blobs file when it stays within
# the limit, and copies nothing when any version moves too far.

set -u
cd "$(dirname "$0")/../.."

fail=0
check() {
	local name=$1
	local got=$2
	local want=$3
	if [ "$got" = "$want" ]; then
		echo "  PASS: $name"
	else
		echo "  FAIL: $name (got $got want $want)"
		fail=$(( fail + 1 ))
	fi
}

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

cat > "$tmp/close-old" << 'EOF'
alpha	cat	100
alpha	onlya	1000
beta	cat	100
beta	onlyb	1000
EOF
cat > "$tmp/close-new" << 'EOF'
alpha	cat	100
alpha	onlya	1000
beta	cat	100
beta	onlyb	1050
EOF
if tools/refresh-release-sizes.sh --check "$tmp/close-old" "$tmp/close-new" --max-change 10 >/dev/null; then
	check "5% private change is close enough" "0" "0"
else
	check "5% private change is close enough" "1" "0"
fi

cat > "$tmp/far-new" << 'EOF'
alpha	cat	100
alpha	onlya	1000
beta	cat	100
beta	onlyb	1300
EOF
if tools/refresh-release-sizes.sh --check "$tmp/close-old" "$tmp/far-new" --max-change 10 >/dev/null; then
	check "30% private change stops" "0" "1"
else
	check "30% private change stops" "1" "1"
fi

mkdir -p "$tmp/work/4.22" "$tmp/work/5.0" "$tmp/dest"
cp "$tmp/close-old" "$tmp/dest/redhat-operator-v4.22-amd64.blobs"
cp "$tmp/close-old" "$tmp/dest/redhat-operator-v5.0-amd64.blobs"
cp "$tmp/close-new" "$tmp/work/4.22/blobs.tsv"
cp "$tmp/far-new" "$tmp/work/5.0/blobs.tsv"
before=$(cksum "$tmp/dest/redhat-operator-v4.22-amd64.blobs" "$tmp/dest/redhat-operator-v5.0-amd64.blobs")
if tools/refresh-release-sizes.sh --versions 4.22,5.0 --work "$tmp/work" --dest "$tmp/dest" --max-change 10 >/dev/null; then
	check "one far version fails the refresh" "0" "1"
else
	check "one far version fails the refresh" "1" "1"
fi
after=$(cksum "$tmp/dest/redhat-operator-v4.22-amd64.blobs" "$tmp/dest/redhat-operator-v5.0-amd64.blobs")
check "nothing copied when one version is far" "$after" "$before"

mkdir -p "$tmp/work2/4.22" "$tmp/dest2"
cp "$tmp/close-old" "$tmp/dest2/redhat-operator-v4.22-amd64.blobs"
cp "$tmp/close-new" "$tmp/work2/4.22/blobs.tsv"
if tools/refresh-release-sizes.sh --versions 4.22 --work "$tmp/work2" --dest "$tmp/dest2" --max-change 10 >/dev/null; then
	check "close refresh exits 0" "0" "0"
else
	check "close refresh exits 0" "1" "0"
fi
got=$(awk '$1=="beta" && $2=="onlyb" { print $3 }' "$tmp/dest2/redhat-operator-v4.22-amd64.blobs")
check "close refresh copied the new bytes" "$got" "1050"

mkdir -p "$tmp/work3/5.1" "$tmp/dest3"
printf '%s\n' "gamma	solo	40" > "$tmp/work3/5.1/blobs.tsv"
if tools/refresh-release-sizes.sh --versions 5.1 --work "$tmp/work3" --dest "$tmp/dest3" --max-change 10 >/dev/null; then
	check "missing previous file is added" "0" "0"
else
	check "missing previous file is added" "1" "0"
fi
check "new version file exists" "$(test -f "$tmp/dest3/redhat-operator-v5.1-amd64.blobs" && echo yes)" "yes"

mkdir -p "$tmp/work4/4.22" "$tmp/dest4"
cp "$tmp/close-old" "$tmp/dest4/redhat-operator-v4.22-amd64.blobs"
cat > "$tmp/work4/4.22/blobs.tsv" << 'EOF'
alpha	cat	100
alpha	onlya	1000
EOF
before=$(cksum "$tmp/dest4/redhat-operator-v4.22-amd64.blobs")
if tools/refresh-release-sizes.sh --versions 4.22 --work "$tmp/work4" --dest "$tmp/dest4" --max-change 10 >/dev/null; then
	check "a dropped operator stops" "0" "1"
else
	check "a dropped operator stops" "1" "1"
fi
after=$(cksum "$tmp/dest4/redhat-operator-v4.22-amd64.blobs")
check "dropped operator leaves the file" "$after" "$before"

mkdir -p "$tmp/work5/4.22" "$tmp/dest5"
cp "$tmp/close-old" "$tmp/dest5/redhat-operator-v4.22-amd64.blobs"
cat > "$tmp/work5/4.22/blobs.tsv" << 'EOF'
alpha	cat	100
alpha	onlya	1000
beta	cat	100
beta	onlyb	1000
gamma	cat	100
gamma	newop	500
EOF
if tools/refresh-release-sizes.sh --versions 4.22 --work "$tmp/work5" --dest "$tmp/dest5" --max-change 10 >/dev/null; then
	check "an added operator is allowed" "0" "0"
else
	check "an added operator is allowed" "1" "0"
fi
got=$(awk '$1=="gamma" && $2=="newop" { print $3 }' "$tmp/dest5/redhat-operator-v4.22-amd64.blobs")
check "added operator was copied" "$got" "500"

mkdir -p "$tmp/dest6"
cp "$tmp/close-old" "$tmp/dest6/redhat-operator-v4.22-amd64.blobs"
before=$(cksum "$tmp/dest6/redhat-operator-v4.22-amd64.blobs")
dry=$(tools/refresh-release-sizes.sh --dry-run --versions 4.22,5.1 --dest "$tmp/dest6")
dry_rc=$?
check "size dry run exits 0" "$dry_rc" "0"
printf '%s\n' "$dry" | grep -q "4.22  $tmp/dest6/redhat-operator-v4.22-amd64.blobs  compare with the current file"
check "dry run names the existing 4.22 file" "$?" "0"
printf '%s\n' "$dry" | grep -q "5.1  $tmp/dest6/redhat-operator-v5.1-amd64.blobs  add, no current file"
check "dry run names the missing 5.1 file" "$?" "0"
after=$(cksum "$tmp/dest6/redhat-operator-v4.22-amd64.blobs")
check "dry run leaves the current file" "$after" "$before"
check "dry run does not create the new file" "$(test -f "$tmp/dest6/redhat-operator-v5.1-amd64.blobs" && echo yes || echo no)" "no"

dry=$(tools/refresh-release-sizes.sh --dry-run --arch s390x --versions 4.22 --dest "$tmp/dest6")
dry_rc=$?
check "s390x dry run exits 0" "$dry_rc" "0"
printf '%s\n' "$dry" | grep -q "redhat-operator-v4.22-s390x.blobs  add, no current file"
check "s390x dry run names the s390x file" "$?" "0"
check "s390x dry run does not touch the amd64 file" "$(cksum "$tmp/dest6/redhat-operator-v4.22-amd64.blobs")" "$after"
bad=$(tools/refresh-release-sizes.sh --dry-run --arch x86 --versions 4.22 --dest "$tmp/dest6" 2>&1 || true)
check "refresh rejects an unknown architecture" "$(printf '%s\n' "$bad" | grep -c 'not amd64')" "1"

echo
if [ "$fail" -eq 0 ]; then
	echo "ALL PASSED"
	exit 0
fi
echo "$fail FAILED"
exit 1
