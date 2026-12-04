#!/bin/bash
# Test: save, sync, and load keep the catalog tag.
# A leftover digest file and OC_MIRROR_PIN_CATALOGS=1 must not change the command.

cd "$(dirname "$0")/../.." || exit 1
ROOT=$PWD
export ABA_ROOT=$ROOT
# shellcheck disable=SC1091
source scripts/include_all.sh 2>/dev/null
export INFO_ABA=1

pass=0
fail=0
_pass() { pass=$(( pass + 1 )); printf '  \033[32mPASS\033[0m  %s\n' "$*"; }
_fail() { fail=$(( fail + 1 )); printf '  \033[31mFAIL\033[0m  %s\n' "$*"; }

echo "=== catalog pin is gone ==="

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

mkdir -p "$work/root/.index" "$work/mirror/data" "$work/mirror/.index" "$work/home/.aba"
digest='sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef'
printf '%s\n' "$digest" > "$work/root/.index/.redhat-operator-index-v4.22.digest"
cp "$work/root/.index/.redhat-operator-index-v4.22.digest" "$work/mirror/.index/.redhat-operator-index-v4.22.digest"

cat > "$work/mirror/data/imageset-config.yaml" << 'EOF'
kind: ImageSetConfiguration
apiVersion: mirror.openshift.io/v2alpha1
mirror:
  operators:
  - catalog: registry.redhat.io/redhat/redhat-operator-index:v4.22
EOF

cat > "$work/mirror/data/imageset-config-digest.yaml" << 'EOF'
kind: ImageSetConfiguration
mirror:
  operators:
  - catalog: registry.redhat.io/redhat/redhat-operator-index@sha256:deadbeef  # was :v4.22
SHADOW-SENTINEL
EOF

printf '%s\n' 'OC_MIRROR_PIN_CATALOGS=1' > "$work/home/.aba/config"

cat > "$work/fake.sh" << 'EOF'
#!/bin/bash
printf '%s\n' "$*" >> "$ABA_PIN_ARGS"
exit 0
EOF
chmod +x "$work/fake.sh"

cp "$work/mirror/data/imageset-config.yaml" "$work/tag.before"
cp "$work/mirror/data/imageset-config-digest.yaml" "$work/shadow.before"
: > "$work/args"

n=0
for action in save sync load; do
	n=$(( n + 1 ))
	(
		cd "$work/mirror" || exit 97
		export HOME="$work/home"
		export ABA_ROOT="$work/root"
		export ABA_PIN_ARGS="$work/args"
		export OC_MIRROR_PIN_CATALOGS=1
		export ocp_version=4.22.24
		unset ocp_upgrade_to
		_run_oc_mirror_with_retry "$action" 1 "bash $work/fake.sh --config imageset-config.yaml"
	) >"$work/$action.log" 2>&1
	rc=$?
	line=$(sed -n "${n}p" "$work/args")
	if [ "$rc" -eq 0 ] \
		&& printf '%s\n' "$line" | grep -q -- '--config imageset-config.yaml' \
		&& ! printf '%s\n' "$line" | grep -q 'imageset-config-digest.yaml'; then
		_pass "$action keeps the tag image set"
	else
		_fail "$action keeps the tag image set (rc=$rc line=${line:-missing})"
		tail -n 20 "$work/$action.log"
	fi
done

if cmp -s "$work/tag.before" "$work/mirror/data/imageset-config.yaml" \
	&& grep -q 'redhat-operator-index:v4.22' "$work/mirror/data/imageset-config.yaml"; then
	_pass "the tag file is unchanged"
else
	_fail "the tag file is unchanged"
fi

if cmp -s "$work/shadow.before" "$work/mirror/data/imageset-config-digest.yaml" \
	&& grep -q 'SHADOW-SENTINEL' "$work/mirror/data/imageset-config-digest.yaml"; then
	_pass "a pre-written shadow file is not rewritten"
else
	_fail "a pre-written shadow file is not rewritten"
fi

snippet=$(awk '
	/_bundle_files=\(\)/ {p=1}
	p {print}
	/Catalog indexes/ {exit}
' "$ROOT/scripts/reg-save.sh")
files=$(
	cd "$work/mirror" || exit 1
	eval "$snippet"
	printf '%s\n' "${_bundle_files[@]}"
)
if printf '%s\n' "$files" | grep -qx 'mirror/data/imageset-config.yaml' \
	&& ! printf '%s\n' "$files" | grep -q 'imageset-config-digest.yaml'; then
	_pass "the save file list omits the shadow image set"
else
	_fail "the save file list omits the shadow image set (${files:-empty})"
fi

meta=$(awk '
	/cat > data\/aba-transfer-metadata.json/ {p=1; print; next}
	p {print}
	p && /^[[:space:]]*METADATA[[:space:]]*$/ {exit}
' "$ROOT/scripts/reg-save.sh")
(
	cd "$work/mirror" || exit 1
	_bundle_ver=4.22.24 _bundle_chan=stable
	unset ARCH
	eval "$meta"
)
if jq -e 'has("digest_isc_sha256") | not' "$work/mirror/data/aba-transfer-metadata.json" >/dev/null; then
	_pass "upgrade metadata has no digest checksum"
else
	_fail "upgrade metadata has no digest checksum"
	cat "$work/mirror/data/aba-transfer-metadata.json"
fi

echo
echo "Results: $pass passed, $fail failed"
exit "$fail"
