#!/bin/bash
# Package lists are one name per line, with a note after #.
# rpm-list.sh must hand dnf the names only.

cd "$(dirname "$0")/../.." || exit 1
ROOT=$PWD

pass=0
fail=0
_pass() { pass=$(( pass + 1 )); printf '  \033[32mPASS\033[0m  %s\n' "$*"; }
_fail() { fail=$(( fail + 1 )); printf '  \033[31mFAIL\033[0m  %s\n' "$*"; }

LIST=$ROOT/scripts/rpm-list.sh
WORK=$(mktemp -d "${TMPDIR:-/tmp}/aba-rpm-list.XXXXXX")
trap 'rm -rf "$WORK"' EXIT

# A note, a blank line, and a comment-only line must not become packages.
cat > "$WORK/sample.txt" << 'EOF'
# header

make	# Makefiles
# skipped
httpd	# Only configure-pxe.sh
EOF

got=$("$LIST" "$WORK/sample.txt")
want=$'make\nhttpd'
if [ "$got" = "$want" ]; then
	_pass "notes and blank lines are dropped"
else
	_fail "notes and blank lines are dropped" 
	printf '%s\n' "$got"
fi

# No output token is a comment word.
bad=0
while IFS= read -r name; do
	case "$name" in
		''|\#*) bad=1 ;;
		*[!a-zA-Z0-9._+-]*) bad=1 ;;
	esac
done < <("$LIST" "$ROOT/templates/rpms-external.txt" "$ROOT/templates/rpms-internal.txt" "$ROOT/templates/rpms-remote.txt")
if [ "$bad" -eq 0 ]; then
	_pass "real lists yield package names only"
else
	_fail "real lists yield package names only"
fi

ext=$("$LIST" "$ROOT/templates/rpms-external.txt")
int=$("$LIST" "$ROOT/templates/rpms-internal.txt")
rem=$("$LIST" "$ROOT/templates/rpms-remote.txt")

printf '%s\n' "$ext" | grep -qx 'libvirt-client' && printf '%s\n' "$ext" | grep -qx 'virt-install' \
	&& _pass "external list keeps the KVM packages" \
	|| _fail "external list keeps the KVM packages"
printf '%s\n' "$ext" | grep -qx 'nmstate' \
	&& _pass "external list names nmstate" \
	|| _fail "external list names nmstate"
printf '%s\n' "$int" | grep -qx 'httpd' \
	&& _pass "internal list still names httpd" \
	|| _fail "internal list still names httpd"
printf '%s\n' "$rem" | grep -qx 'acl' && printf '%s\n' "$rem" | grep -qx 'podman' \
	&& _pass "remote list keeps podman and acl" \
	|| _fail "remote list keeps podman and acl"

# install's synced lines are the same names, with no notes.
ext_line=$(sed -n 's/^required_pkgs+=(//; s/)  # Synced from templates\/rpms-external.txt$//p' "$ROOT/install")
int_line=$(sed -n 's/^required_pkgs+=(//; s/)  # Synced from templates\/rpms-internal.txt$//p' "$ROOT/install")
ext_sorted=$(printf '%s\n' $ext | sort)
int_sorted=$(printf '%s\n' $int | sort)
ext_line_sorted=$(printf '%s\n' $ext_line | sort)
int_line_sorted=$(printf '%s\n' $int_line | sort)
if [ "$ext_sorted" = "$ext_line_sorted" ]; then
	_pass "install external line matches the list file"
else
	_fail "install external line matches the list file"
fi
if [ "$int_sorted" = "$int_line_sorted" ]; then
	_pass "install internal line matches the list file"
else
	_fail "install internal line matches the list file"
fi

# A comment must not survive the pre-commit collapse.
collapsed=$("$LIST" "$ROOT/templates/rpms-internal.txt" | tr '\n' ' ')
case "$collapsed" in
	*\#*) _fail "collapsed internal list contains a hash" ;;
	*) _pass "collapsed internal list has no hash" ;;
esac

if "$LIST" "$WORK/no-such.txt" >/dev/null 2>&1; then
	_fail "missing file is an error"
else
	_pass "missing file is an error"
fi

# The assignment form the scripts use must see that error.
if names=$("$LIST" "$WORK/no-such.txt" 2>/dev/null); then
	_fail "assignment notices a missing file"
else
	_pass "assignment notices a missing file"
fi

echo
printf 'PASS: %d  FAIL: %d\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
