#!/bin/bash
# Functional tests for ISC (ImageSet Config) generation
#
# Calls the real reg-create-imageset-config.sh from mirror/ with
# temporary aba.conf overrides. Tests the ISC output contract.
#
# Usage:  bash test/func/test-isc-generation.sh
#         bash test/func/test-isc-generation.sh -v   # verbose
#
# Prerequisites: catalog indexes in mirror/.index/

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
export ABA_ROOT=$(cd "$SCRIPT_DIR/../.." && pwd)
MIRROR_DIR="$ABA_ROOT/mirror"

VERBOSE=0
[[ "${1:-}" == "-v" ]] && VERBOSE=1

PASS=0
FAIL=0
_cleanup_files=()
_deps_aside_dir=""
_deps_moved=()
_planted=""

# Older cases count only the operators that were named. A dependency file
# already on this machine would add more, so it is set aside until the end.
_stash_deps() {
	local f base
	_deps_aside_dir=$(mktemp -d "${TMPDIR:-/tmp}/test-isc-deps-XXXXXX")
	shopt -s nullglob
	for f in "$ABA_ROOT"/.index/*-operator-deps-v* "$ABA_ROOT"/catalogs/*-operator-deps-v*; do
		[ -f "$f" ] || continue
		base=$(basename "$f")
		if [[ "$f" == "$ABA_ROOT/.index/"* ]]; then
			mv "$f" "$_deps_aside_dir/index-$base"
			_deps_moved+=("index:$base")
		else
			mv "$f" "$_deps_aside_dir/catalogs-$base"
			_deps_moved+=("catalogs:$base")
		fi
	done
	shopt -u nullglob
}

_restore_deps() {
	local item kind base dest src
	if [ -n "${_planted:-}" ] && [ -f "${_planted:-}" ]; then
		rm -f "$_planted"
	fi
	if [ ${#_deps_moved[@]} -gt 0 ]; then
		for item in "${_deps_moved[@]}"; do
			kind=${item%%:*}
			base=${item#*:}
			if [ "$kind" = index ]; then
				dest="$ABA_ROOT/.index/$base"
				src="$_deps_aside_dir/index-$base"
			else
				dest="$ABA_ROOT/catalogs/$base"
				src="$_deps_aside_dir/catalogs-$base"
			fi
			[ -e "$dest" ] || mv "$src" "$dest"
		done
	fi
	[ -n "${_deps_aside_dir:-}" ] && rm -rf "$_deps_aside_dir"
	_deps_aside_dir=""
	_planted=""
	_deps_moved=()
}

# --- test helpers ---

assert_eq() {
	local label="$1" expected="$2" actual="$3"
	if [ "$expected" = "$actual" ]; then
		PASS=$(( PASS + 1 ))
		echo "  PASS: $label"
	else
		FAIL=$(( FAIL + 1 ))
		echo "  FAIL: $label"
		echo "    expected: '$expected'"
		echo "    actual:   '$actual'"
	fi
}

assert_file_valid_yaml_operators() {
	local label="$1" file="$2"
	local count
	# grep -c exits 1 when the count is 0, and prints nothing when the file is missing.
	count=$(grep -c '^  operators:' "$file" 2>/dev/null) || true
	count=${count:-0}
	if [ "$count" -le 1 ]; then
		PASS=$(( PASS + 1 ))
		echo "  PASS: $label (operators keys: $count)"
	else
		FAIL=$(( FAIL + 1 ))
		echo "  FAIL: $label — found $count 'operators:' keys (expected 0 or 1)"
		[[ $VERBOSE -eq 1 ]] && cat "$file"
	fi
}

assert_contains() {
	local label="$1" file="$2" pattern="$3"
	if grep -qE "$pattern" "$file" 2>/dev/null; then
		PASS=$(( PASS + 1 ))
		echo "  PASS: $label"
	else
		FAIL=$(( FAIL + 1 ))
		echo "  FAIL: $label — pattern '$pattern' not found"
		[[ $VERBOSE -eq 1 ]] && cat "$file"
	fi
}

assert_not_contains() {
	local label="$1" file="$2" pattern="$3"
	if ! grep -qE "$pattern" "$file" 2>/dev/null; then
		PASS=$(( PASS + 1 ))
		echo "  PASS: $label"
	else
		FAIL=$(( FAIL + 1 ))
		echo "  FAIL: $label — pattern '$pattern' unexpectedly found"
		[[ $VERBOSE -eq 1 ]] && grep -nE "$pattern" "$file"
	fi
}

count_in_file() {
	local n
	# grep -c already prints 0 when nothing matches. A second 0 would make
	# $(( n + n )) a syntax error.
	n=$(grep -c "$1" "$2" 2>/dev/null) || true
	printf '%s\n' "${n:-0}"
}

# Count operator package entries (4-space indent, exclude platform channel names)
count_operators() {
	local n
	# Platform channel names match "X.Y" pattern; operator names don't.
	n=$(grep -E '^\s{4}- name: \S' "$1" 2>/dev/null | grep -cvE 'name: (stable|fast|candidate|eus)-') || true
	printf '%s\n' "${n:-0}"
}

# --- ISC generation: patch aba.conf, run, restore ---
# Generates ISC by temporarily patching aba.conf, running the real script,
# then restoring. Output ISC is copied to a temp file.
#
# Args: key=value pairs for aba.conf overrides
# Sets: _isc (path to generated ISC)

_isc=""

generate_isc() {
	local tmpdir
	tmpdir=$(mktemp -d "${TMPDIR:-/tmp}/test-isc-XXXXXX")
	_cleanup_files+=("$tmpdir")

	# Build a test aba.conf
	local aba_conf="$tmpdir/aba.conf"
	cp "$ABA_ROOT/aba.conf" "$aba_conf"

	# Build a test mirror.conf. A clean tree has no mirror/mirror.conf
	# (it is gitignored). Copying the missing file and then appending
	# ocp_upgrade_to leaves a one-line config that verify-mirror-conf rejects.
	local mirror_conf="$tmpdir/mirror.conf"
	local had_mirror=0
	if [ -f "$MIRROR_DIR/mirror.conf" ]; then
		cp "$MIRROR_DIR/mirror.conf" "$tmpdir/mirror.conf.orig"
		had_mirror=1
	fi
	if [ -s "$MIRROR_DIR/mirror.conf" ] && grep -q '^reg_host=' "$MIRROR_DIR/mirror.conf"; then
		cp "$MIRROR_DIR/mirror.conf" "$mirror_conf"
	else
		cat > "$mirror_conf" <<'EOF'
reg_host=registry.example.com
reg_port=8443
reg_path=/ocp4/openshift4
reg_user=init
reg_pw=initpw
reg_vendor=docker
data_dir=/var/tmp/aba-isc-test
ocp_upgrade_to=
catalog_versions=
EOF
	fi

	# Always clear ocp_upgrade_to unless caller explicitly sets it
	if grep -q "^ocp_upgrade_to=" "$mirror_conf" 2>/dev/null; then
		sed -i "s|^ocp_upgrade_to=.*|ocp_upgrade_to=|" "$mirror_conf"
	fi
	sed -i "s|^catalog_versions=.*|catalog_versions=|" "$mirror_conf"

	for arg in "$@"; do
		local key="${arg%%=*}"
		local val="${arg#*=}"

		# Mirror.conf keys go to mirror.conf, rest to aba.conf
		case "$key" in
			ocp_upgrade_to|catalog_versions)
				if grep -q "^#*${key}=" "$mirror_conf" 2>/dev/null; then
					sed -i "s|^#*${key}=.*|${key}=${val}|" "$mirror_conf"
				else
					echo "${key}=${val}" >> "$mirror_conf"
				fi
				;;
			*)
				if grep -q "^${key}=" "$aba_conf" 2>/dev/null; then
					sed -i "s|^${key}=.*|${key}=${val}|" "$aba_conf"
				else
					echo "${key}=${val}" >> "$aba_conf"
				fi
				;;
		esac
	done

	# Cases assert OpenShift image-set output. A checkout aba.conf may
	# set distribution=okd, which has no redhat catalog image.
	if grep -q '^distribution=' "$aba_conf" 2>/dev/null; then
		sed -i 's/^distribution=.*/distribution=ocp/' "$aba_conf"
	else
		echo 'distribution=ocp' >> "$aba_conf"
	fi

	# Generate ISC using real script but with temp configs
	local data_dir="$tmpdir/data"
	mkdir -p "$data_dir"
	_isc="$data_dir/imageset-config.yaml"

	# Swap aba.conf and mirror.conf, run, restore
	cp "$ABA_ROOT/aba.conf" "$tmpdir/aba.conf.orig"
	cp "$aba_conf" "$ABA_ROOT/aba.conf"
	cp "$mirror_conf" "$MIRROR_DIR/mirror.conf"

	# Run in mirror/ with force to always regenerate
	local rc=0
	_isc_stderr="$tmpdir/stderr.log"
	# Unset INFO_ABA stays quiet, matching the old explicit empty value.
	# A caller that exported INFO_ABA=1 wants the required-by lines.
	(cd "$MIRROR_DIR" && INFO_ABA="${INFO_ABA-}" "$ABA_ROOT/scripts/reg-create-imageset-config.sh" -f force) \
		2>"$_isc_stderr" || rc=$?

	# Restore original configs immediately. A tree that had no mirror.conf
	# must not keep the fixture.
	cp "$tmpdir/aba.conf.orig" "$ABA_ROOT/aba.conf"
	if [ "$had_mirror" -eq 1 ]; then
		cp "$tmpdir/mirror.conf.orig" "$MIRROR_DIR/mirror.conf"
	else
		rm -f "$MIRROR_DIR/mirror.conf"
	fi

	if [ $rc -ne 0 ]; then
		echo "  [generate_isc] FAILED (exit $rc)" >&2
		[[ $VERBOSE -eq 1 ]] && cat "$tmpdir/stderr.log" >&2
		return 1
	fi

	# Copy generated ISC to our temp dir (so we don't interfere with real data/)
	if [ -f "$MIRROR_DIR/data/imageset-config.yaml" ]; then
		cp "$MIRROR_DIR/data/imageset-config.yaml" "$_isc"
	fi

	return 0
}

final_cleanup() {
	_restore_deps
	for d in "${_cleanup_files[@]}"; do
		rm -rf "$d"
	done
}
trap final_cleanup EXIT

# --- pre-flight ---

# Shipped catalogs/ are copied below when a fresh tree has no .index yet.
mkdir -p "$MIRROR_DIR/.index"

# Ensure all 3 catalog indexes exist for the target version.
# Prior tests (e.g. test-aba-root-cleanup) may have wiped .index/.
# Copy from shipped catalogs/ (no network needed).
for _ver in 4.21 4.22; do
	for _cat in redhat-operator certified-operator community-operator; do
		if [ ! -s "$MIRROR_DIR/.index/${_cat}-index-v${_ver}" ] && [ -s "$ABA_ROOT/catalogs/${_cat}-index-v${_ver}" ]; then
			mkdir -p "$MIRROR_DIR/.index"
			cp "$ABA_ROOT/catalogs/${_cat}-index-v${_ver}" "$MIRROR_DIR/.index/"
		fi
		# reg-create-imageset-config.sh reads $ABA_ROOT/.index, not mirror/.index.
		if [ ! -s "$ABA_ROOT/.index/${_cat}-index-v${_ver}" ] && [ -s "$ABA_ROOT/catalogs/${_cat}-index-v${_ver}" ]; then
			mkdir -p "$ABA_ROOT/.index"
			cp "$ABA_ROOT/catalogs/${_cat}-index-v${_ver}" "$ABA_ROOT/.index/"
		fi
	done
done

OCP_VER="4.22.3"
OCP_MAJOR="4.22"
# Fall back to the latest available version if 4.22 index is missing
# (prior catalog tests may have replaced indexes with a different version)
if [ ! -f "$MIRROR_DIR/.index/redhat-operator-index-v${OCP_MAJOR}" ]; then
	_latest=$(ls "$MIRROR_DIR/.index"/redhat-operator-index-v* 2>/dev/null | sort -V | tail -1)
	if [ -z "$_latest" ]; then
		echo "ERROR: no redhat-operator-index found in $MIRROR_DIR/.index/"
		exit 2
	fi
	OCP_MAJOR=$(echo "$_latest" | grep -oE 'v[0-9]+\.[0-9]+' | sed 's/^v//')
	OCP_VER="${OCP_MAJOR}.0"
	echo "NOTE: v4.22 index not found, using v${OCP_MAJOR} instead"
fi

echo "ISC Generation Functional Tests"
echo "Using OCP version: $OCP_VER (indexes: v$OCP_MAJOR)"
echo ""
_stash_deps

# ============================================================================
echo "=== Test 1: Basic ISC — no operators ==="
# ============================================================================
generate_isc "ocp_version=$OCP_VER" "ocp_channel=stable" "op_sets=" "ops=" "excl_platform=" "excl_operators=" "excl_additional="

assert_file_valid_yaml_operators "No duplicate operators keys" "$_isc"
assert_contains "Has platform channel" "$_isc" "name: stable-${OCP_MAJOR}"
assert_contains "Has minVersion" "$_isc" "minVersion: ${OCP_VER}"
assert_contains "Has maxVersion" "$_isc" "maxVersion: ${OCP_VER}"
assert_contains "Has graph: true" "$_isc" "graph: true"
assert_not_contains "No operators section" "$_isc" "^  operators:"
assert_contains "Has commented operators hint" "$_isc" "^#  operators:"
[[ $VERBOSE -eq 1 ]] && echo "--- ISC ---" && cat "$_isc" && echo "---"

# ============================================================================
echo ""
echo "=== Test 2: ISC with op_sets=ocp ==="
# ============================================================================
generate_isc "ocp_version=$OCP_VER" "ocp_channel=stable" "op_sets=ocp" "ops=" "excl_platform=" "excl_operators=" "excl_additional="

assert_file_valid_yaml_operators "Exactly one operators key" "$_isc"
assert_contains "Has operators section" "$_isc" "^  operators:"
assert_contains "Has redhat catalog" "$_isc" "redhat-operator-index:v${OCP_MAJOR}"
assert_contains "Has kubernetes-nmstate" "$_isc" "kubernetes-nmstate-operator"
assert_contains "Has node-maintenance" "$_isc" "node-maintenance-operator"
assert_contains "Has node-healthcheck" "$_isc" "node-healthcheck-operator"
assert_contains "Has redhat-oadp" "$_isc" "redhat-oadp-operator"
assert_contains "Has web-terminal" "$_isc" "web-terminal"
assert_contains "Has devworkspace" "$_isc" "devworkspace-operator"
assert_contains "Has cli-manager" "$_isc" "cli-manager"
assert_contains "Has descheduler" "$_isc" "cluster-kube-descheduler-operator"
assert_contains "Has lightspeed" "$_isc" "lightspeed-operator"
assert_contains "Has cincinnati" "$_isc" "cincinnati-operator"
assert_contains "Has channel for nmstate" "$_isc" 'name: "stable"'

_op_count=$(count_operators "$_isc")
assert_eq "OCP set has 10 operators" "10" "$_op_count"

_nmstate_count=$(count_in_file 'kubernetes-nmstate-operator' "$_isc")
assert_eq "kubernetes-nmstate appears once" "1" "$_nmstate_count"

[[ $VERBOSE -eq 1 ]] && echo "--- ISC ---" && cat "$_isc" && echo "---"

# ============================================================================
echo ""
echo "=== Test 3: ISC with individual ops ==="
# ============================================================================
generate_isc "ocp_version=$OCP_VER" "ocp_channel=stable" "op_sets=" "ops=web-terminal,cincinnati-operator" "excl_platform=" "excl_operators=" "excl_additional="

assert_file_valid_yaml_operators "Exactly one operators key" "$_isc"
assert_contains "Has web-terminal" "$_isc" "web-terminal"
assert_contains "Has cincinnati" "$_isc" "cincinnati-operator"
_op_count=$(count_operators "$_isc")
assert_eq "Individual ops has 2 operators" "2" "$_op_count"

[[ $VERBOSE -eq 1 ]] && echo "--- ISC ---" && cat "$_isc" && echo "---"

# ============================================================================
echo ""
echo "=== Test 4: Dedup — op_sets + ops with overlap ==="
# ============================================================================
generate_isc "ocp_version=$OCP_VER" "ocp_channel=stable" "op_sets=ocp" "ops=web-terminal,3scale-operator" "excl_platform=" "excl_operators=" "excl_additional="

assert_file_valid_yaml_operators "Exactly one operators key" "$_isc"

_wt_count=$(count_in_file 'web-terminal' "$_isc")
assert_eq "web-terminal deduplicated (appears once)" "1" "$_wt_count"

assert_contains "3scale-operator added" "$_isc" "3scale-operator"

_op_count=$(count_operators "$_isc")
assert_eq "Combined has 11 operators" "11" "$_op_count"

[[ $VERBOSE -eq 1 ]] && echo "--- ISC ---" && cat "$_isc" && echo "---"

# ============================================================================
echo ""
echo "=== Test 5: excl_platform comments out platform section ==="
# ============================================================================
generate_isc "ocp_version=$OCP_VER" "ocp_channel=stable" "op_sets=ocp" "ops=" "excl_platform=true" "excl_operators=" "excl_additional="

assert_file_valid_yaml_operators "Exactly one operators key" "$_isc"
assert_not_contains "Platform channels commented out" "$_isc" "^    channels:"
assert_contains "Platform commented with #" "$_isc" "^#.*channels:"
assert_contains "Operators still present" "$_isc" "^  operators:"
assert_contains "Has kubernetes-nmstate" "$_isc" "kubernetes-nmstate-operator"

[[ $VERBOSE -eq 1 ]] && echo "--- ISC ---" && cat "$_isc" && echo "---"

# ============================================================================
echo ""
echo "=== Test 6: Upgrade mode (same minor) ==="
# ============================================================================
generate_isc "ocp_version=$OCP_VER" "ocp_channel=stable" "op_sets=ocp" "ops=" "excl_platform=" "ocp_upgrade_to=4.22.5" "excl_operators=" "excl_additional="

assert_file_valid_yaml_operators "Exactly one operators key" "$_isc"
assert_contains "Has minVersion (source)" "$_isc" "minVersion: ${OCP_VER}"
assert_contains "Has maxVersion (target)" "$_isc" "maxVersion: 4.22.5"
assert_contains "Has shortestPath" "$_isc" "shortestPath: true"
assert_contains "Channel is stable-${OCP_MAJOR}" "$_isc" "name: stable-${OCP_MAJOR}"

[[ $VERBOSE -eq 1 ]] && echo "--- ISC ---" && cat "$_isc" && echo "---"

# ============================================================================
echo ""
echo "=== Test 6b: Upgrade mode (cross minor), catalog_versions=all ==="
# ============================================================================
# By default only the target minor's catalogs are in the ISC. With
# catalog_versions=all the source minor's catalogs are added too, for a
# cluster installed on the source minor from the same archive.
_x_src="4.21.17" _x_tgt="4.22.18"
if [ -s "$MIRROR_DIR/.index/redhat-operator-index-v4.21" ] && [ -s "$MIRROR_DIR/.index/redhat-operator-index-v4.22" ]; then
	generate_isc "ocp_version=$_x_src" "ocp_channel=stable" "op_sets=ocp" "ops=" "excl_platform=" "ocp_upgrade_to=$_x_tgt"
	assert_contains "Default: target minor redhat catalog" "$_isc" "redhat-operator-index:v4.22$"
	assert_not_contains "Default: no source minor catalog" "$_isc" "redhat-operator-index:v4.21$"

	generate_isc "ocp_version=$_x_src" "ocp_channel=stable" "op_sets=ocp" "ops=" "excl_platform=" "ocp_upgrade_to=$_x_tgt" "catalog_versions=all"
	_x_ops=$(count_operators "$_isc")

	assert_file_valid_yaml_operators "Exactly one operators key" "$_isc"
	assert_contains "Channel is stable-4.22" "$_isc" "name: stable-4.22"
	assert_contains "Has source minor redhat catalog" "$_isc" "redhat-operator-index:v4.21$"
	assert_contains "Has target minor redhat catalog" "$_isc" "redhat-operator-index:v4.22$"
	assert_eq "Two catalogs present" "2" "$(grep -c '^\s*- catalog:' "$_isc" || true)"

	generate_isc "ocp_version=$_x_tgt" "ocp_channel=stable" "op_sets=ocp" "ops=" "excl_platform="
	_tgt_ops=$(count_operators "$_isc")
	generate_isc "ocp_version=$_x_src" "ocp_channel=stable" "op_sets=ocp" "ops=" "excl_platform="
	_src_ops=$(count_operators "$_isc")
	assert_eq "Operators of both minors included" "$(( _src_ops + _tgt_ops ))" "$_x_ops"

	_x_cert=$(awk '{print $1}' "$MIRROR_DIR/.index/certified-operator-index-v4.21" | grep -m1 -xFf <(awk '{print $1}' "$MIRROR_DIR/.index/certified-operator-index-v4.22"))
	_x_comm=$(awk '{print $1}' "$MIRROR_DIR/.index/community-operator-index-v4.21" | grep -m1 -xFf <(awk '{print $1}' "$MIRROR_DIR/.index/community-operator-index-v4.22"))
	generate_isc "ocp_version=$_x_src" "ocp_channel=stable" "op_sets=" "ops=web-terminal,${_x_cert},${_x_comm}" "excl_platform=" "ocp_upgrade_to=$_x_tgt" "catalog_versions=all"
	assert_eq "Six catalogs present (3 per minor)" "6" "$(grep -c '^\s*- catalog:' "$_isc" || true)"

	generate_isc "ocp_version=$_x_src" "ocp_channel=stable" "op_sets=all" "ops=" "excl_platform=" "ocp_upgrade_to=$_x_tgt" "catalog_versions=all"
	assert_contains "op_sets=all: source minor catalog" "$_isc" "redhat-operator-index:v4.21$"
	assert_contains "op_sets=all: target minor catalog" "$_isc" "redhat-operator-index:v4.22$"
	assert_file_valid_yaml_operators "op_sets=all: exactly one operators key" "$_isc"

	[[ $VERBOSE -eq 1 ]] && echo "--- ISC ---" && cat "$_isc" && echo "---"

	# An unknown value must not turn on both catalogs.
	generate_isc "ocp_version=$_x_src" "ocp_channel=stable" "op_sets=ocp" "ops=" "excl_platform=" "ocp_upgrade_to=$_x_tgt" "catalog_versions=both"
	assert_contains "Unknown value: target catalog kept" "$_isc" "redhat-operator-index:v4.22$"
	assert_not_contains "Unknown value: source catalog not added" "$_isc" "redhat-operator-index:v4.21$"
	if grep -q "Unknown value catalog_versions=both" "$_isc_stderr"; then
		PASS=$(( PASS + 1 ))
		echo "  PASS: Unknown catalog_versions value is warned"
	else
		FAIL=$(( FAIL + 1 ))
		echo "  FAIL: Unknown catalog_versions value produced no warning"
	fi

	# The second catalog index is missing. Resolution runs in a subshell, so the
	# parent must see the failure and stop instead of writing a partial ImageSet.
	if generate_isc "ocp_version=$_x_src" "ocp_channel=stable" "op_sets=ocp" "ops=" "excl_platform=" "ocp_upgrade_to=4.99.1" "catalog_versions=all"; then
		FAIL=$(( FAIL + 1 ))
		echo "  FAIL: Missing catalog index should abort"
	elif grep -q "Operator resolution failed" "$_isc_stderr"; then
		PASS=$(( PASS + 1 ))
		echo "  PASS: Missing catalog index aborts the parent"
	else
		FAIL=$(( FAIL + 1 ))
		echo "  FAIL: Missing catalog index exited without the parent abort"
		[[ $VERBOSE -eq 1 ]] && cat "$_isc_stderr"
	fi
else
	echo "  SKIP: needs v4.21 and v4.22 indexes in $MIRROR_DIR/.index/"
fi

# ============================================================================
echo ""
echo "=== Test 6c: catalog_versions=all on one minor does not duplicate ==="
# ============================================================================
generate_isc "ocp_version=$OCP_VER" "ocp_channel=stable" "op_sets=ocp" "ops=" "excl_platform=" "ocp_upgrade_to=${OCP_MAJOR}.5" "catalog_versions=all" "excl_operators=" "excl_additional="
assert_eq "Same minor: one redhat catalog" "1" "$(grep -c "redhat-operator-index:v${OCP_MAJOR}$" "$_isc" || true)"

# ============================================================================
echo ""
echo "=== Test 7: Cross-catalog operators ==="
# ============================================================================
_cert_op=$(head -1 "$MIRROR_DIR/.index/certified-operator-index-v${OCP_MAJOR}" | awk '{print $1}')
_comm_op=$(head -1 "$MIRROR_DIR/.index/community-operator-index-v${OCP_MAJOR}" | awk '{print $1}')

generate_isc "ocp_version=$OCP_VER" "ocp_channel=stable" "op_sets=" "ops=web-terminal,${_cert_op},${_comm_op}" "excl_platform=" "excl_operators=" "excl_additional="

assert_file_valid_yaml_operators "Exactly one operators key" "$_isc"

_catalog_count=$(grep -c '^\s*- catalog:' "$_isc" || true)
assert_eq "Three catalogs present" "3" "$_catalog_count"
assert_contains "Has redhat catalog" "$_isc" "redhat-operator-index"
assert_contains "Has certified catalog" "$_isc" "certified-operator-index"
assert_contains "Has community catalog" "$_isc" "community-operator-index"

_op_count=$(count_operators "$_isc")
assert_eq "3 operators total" "3" "$_op_count"

[[ $VERBOSE -eq 1 ]] && echo "--- ISC ---" && cat "$_isc" && echo "---"

# ============================================================================
echo ""
echo "=== Test 8: Unknown operator gracefully skipped ==="
# ============================================================================
generate_isc "ocp_version=$OCP_VER" "ocp_channel=stable" "op_sets=" "ops=web-terminal,nonexistent-bogus-operator-xyz" "excl_platform=" "excl_operators=" "excl_additional="

assert_file_valid_yaml_operators "Exactly one operators key" "$_isc"
assert_contains "Has web-terminal" "$_isc" "web-terminal"
assert_not_contains "No bogus operator" "$_isc" "nonexistent-bogus-operator-xyz"
_op_count=$(count_operators "$_isc")
assert_eq "Only valid operator present" "1" "$_op_count"

# ============================================================================
echo ""
echo "=== Test 9: Display name comments ==="
# ============================================================================
generate_isc "ocp_version=$OCP_VER" "ocp_channel=stable" "op_sets=" "ops=cincinnati-operator" "excl_platform=" "excl_operators=" "excl_additional="

assert_contains "Display name comment for cincinnati" "$_isc" "# OpenShift Update Service"

[[ $VERBOSE -eq 1 ]] && echo "--- ISC ---" && cat "$_isc" && echo "---"

# ============================================================================
echo ""
echo "=== Test 10: Channel name varies by version ==="
# ============================================================================
generate_isc "ocp_version=$OCP_VER" "ocp_channel=candidate" "op_sets=" "ops=" "excl_platform=" "excl_operators=" "excl_additional="

assert_contains "Channel is candidate-${OCP_MAJOR}" "$_isc" "name: candidate-${OCP_MAJOR}"

# ============================================================================
echo ""
echo "=== Test 11: ISC file header and structure ==="
# ============================================================================
generate_isc "ocp_version=$OCP_VER" "ocp_channel=stable" "op_sets=ocp" "ops=" "excl_platform=" "excl_operators=" "excl_additional="

assert_contains "Has 'File generated by ABA' header" "$_isc" "^# File generated by ABA"
assert_not_contains "No ownership invitation in freshly generated ISC" "$_isc" "ownership transfers to you"
assert_contains "Has ImageSetConfiguration kind" "$_isc" "^kind: ImageSetConfiguration"
assert_contains "Has v2alpha1 API" "$_isc" "apiVersion: mirror.openshift.io/v2alpha1"
assert_contains "Has mirror: key" "$_isc" "^mirror:"
assert_contains "Has platform: key" "$_isc" "^  platform:"

# ============================================================================
echo ""
echo "=== Test 12: Idempotent — same input produces same output ==="
# ============================================================================
generate_isc "ocp_version=$OCP_VER" "ocp_channel=stable" "op_sets=ocp" "ops=" "excl_platform=" "excl_operators=" "excl_additional="
_first=$(md5sum "$_isc" | awk '{print $1}')

generate_isc "ocp_version=$OCP_VER" "ocp_channel=stable" "op_sets=ocp" "ops=" "excl_platform=" "excl_operators=" "excl_additional="
_second=$(md5sum "$_isc" | awk '{print $1}')

assert_eq "Identical output on regeneration" "$_first" "$_second"

# ============================================================================
echo ""
echo "=== Test 13: Operator channels match catalog index ==="
# ============================================================================
generate_isc "ocp_version=$OCP_VER" "ocp_channel=stable" "op_sets=ocp" "ops=" "excl_platform=" "excl_operators=" "excl_additional="

assert_contains "web-terminal has fast channel" "$_isc" 'name: "fast"'
assert_contains "cincinnati has v1 channel" "$_isc" 'name: "v1"'
assert_contains "cli-manager has tech-preview channel" "$_isc" 'name: "tech-preview"'

[[ $VERBOSE -eq 1 ]] && echo "--- ISC ---" && cat "$_isc" && echo "---"

# ============================================================================
echo ""
echo "=== Test 14: required operators are added to the image set ==="
# ============================================================================
_idx="$ABA_ROOT/.index/redhat-operator-index-v${OCP_MAJOR}"
if ! grep -q '^devworkspace-operator ' "$_idx" || ! grep -q '^local-storage-operator ' "$_idx"; then
	FAIL=$(( FAIL + 1 ))
	echo "  FAIL: v${OCP_MAJOR} index is missing devworkspace-operator or local-storage-operator"
else
	_planted="$ABA_ROOT/.index/redhat-operator-deps-v${OCP_MAJOR}"
	printf '%s\n' \
		'web-terminal devworkspace-operator' \
		'devworkspace-operator local-storage-operator' \
		> "$_planted"
	export INFO_ABA=1
	generate_isc "ocp_version=$OCP_VER" "ocp_channel=stable" "op_sets=" "ops=web-terminal" "excl_platform=" "excl_operators=" "excl_additional="
	assert_contains "Has web-terminal" "$_isc" "name: web-terminal"
	assert_contains "Has devworkspace-operator" "$_isc" "name: devworkspace-operator"
	assert_contains "Has local-storage-operator" "$_isc" "name: local-storage-operator"
	assert_eq "devworkspace-operator once" "1" "$(count_in_file 'name: devworkspace-operator' "$_isc")"
	assert_eq "local-storage-operator once" "1" "$(count_in_file 'name: local-storage-operator' "$_isc")"
	assert_eq "Three operators" "3" "$(count_operators "$_isc")"
	if grep -q 'Adding devworkspace-operator (required by web-terminal)' "$_isc_stderr" \
		&& grep -q 'Adding local-storage-operator (required by devworkspace-operator)' "$_isc_stderr"; then
		PASS=$(( PASS + 1 ))
		echo "  PASS: Says which operator required the dependency"
	else
		FAIL=$(( FAIL + 1 ))
		echo "  FAIL: Missing required-by message"
		[[ $VERBOSE -eq 1 ]] && cat "$_isc_stderr"
	fi
	generate_isc "ocp_version=$OCP_VER" "ocp_channel=stable" "op_sets=" "ops=web-terminal" "excl_platform=" "excl_operators=" "excl_additional="
	assert_eq "Second run still lists devworkspace-operator once" "1" "$(count_in_file 'name: devworkspace-operator' "$_isc")"
	unset INFO_ABA

	# The whole catalog is already included. The dependency file is not read.
	printf '%s\n' 'web-terminal zz-not-a-package' > "$_planted"
	generate_isc "ocp_version=$OCP_VER" "ocp_channel=stable" "op_sets=all" "ops=" "excl_platform=" "excl_operators=" "excl_additional="
	assert_not_contains "op_sets=all ignores the dependency file" "$_isc" "zz-not-a-package"
	if grep -q 'zz-not-a-package' "$_isc_stderr"; then
		FAIL=$(( FAIL + 1 ))
		echo "  FAIL: op_sets=all mentioned the dependency"
	else
		PASS=$(( PASS + 1 ))
		echo "  PASS: op_sets=all does not mention the dependency"
	fi

	# A required name that is not in the index is skipped.
	printf '%s\n' 'web-terminal zz-not-in-catalog' > "$_planted"
	generate_isc "ocp_version=$OCP_VER" "ocp_channel=stable" "op_sets=" "ops=web-terminal" "excl_platform=" "excl_operators=" "excl_additional="
	assert_contains "Has web-terminal" "$_isc" "name: web-terminal"
	assert_not_contains "Unknown requirement is not added" "$_isc" "zz-not-in-catalog"
	assert_eq "Only the named operator" "1" "$(count_operators "$_isc")"
	if grep -q "Operator 'zz-not-in-catalog' (required by 'web-terminal') not found" "$_isc_stderr"; then
		PASS=$(( PASS + 1 ))
		echo "  PASS: Unknown requirement is warned and skipped"
	else
		FAIL=$(( FAIL + 1 ))
		echo "  FAIL: Unknown requirement produced no warning"
		[[ $VERBOSE -eq 1 ]] && cat "$_isc_stderr"
	fi

	# No dependency file leaves the image set as the names that were typed.
	rm -f "$_planted"
	_planted=""
	generate_isc "ocp_version=$OCP_VER" "ocp_channel=stable" "op_sets=" "ops=web-terminal" "excl_platform=" "excl_operators=" "excl_additional="
	assert_contains "Has web-terminal" "$_isc" "name: web-terminal"
	assert_not_contains "No dependency file does not add devworkspace-operator" "$_isc" "devworkspace-operator"
	assert_eq "Only the named operator without a dependency file" "1" "$(count_operators "$_isc")"

	# This script rewrites mirror/data/imageset-config.yaml. Leave the ocp set,
	# which is what the cases above already checked, not the one-operator case.
	generate_isc "ocp_version=$OCP_VER" "ocp_channel=stable" "op_sets=ocp" "ops=" "excl_platform=" "excl_operators=" "excl_additional=" >/dev/null
fi

# ============================================================================
echo ""
echo "=== Test 15: ops=name:channel pins the operator channel ==="
# ============================================================================
# A catalog refresh or the v4.21 fallback moves the default channel, so it is
# read from the index. The generator does not check the pinned channel
# against the catalog, so the other channel only has to be well formed.
_idx="$ABA_ROOT/.index/redhat-operator-index-v${OCP_MAJOR}"
_def=$(awk '$1 == "cluster-logging" {print $NF; exit}' "$_idx" 2>/dev/null)
_alt=stable-6.6
[ "$_def" = "$_alt" ] && _alt=stable-6.5
if [ -z "$_def" ]; then
	FAIL=$(( FAIL + 1 ))
	echo "  FAIL: v${OCP_MAJOR} index is missing cluster-logging"
else
	_blk=$(mktemp "${TMPDIR:-/tmp}/test-isc-blk-XXXXXX")
	_cleanup_files+=("$_blk")
	# Print the ISC lines of one package entry, so a check on cluster-logging
	# does not match loki-operator (same channels) in the same set.
	_pkg_block() {
		awk -v p="$1" '$0 ~ "^    - name: " p "( |$)" {f=1; print; next} /^    [-#]/ {f=0} f' "$2" > "$_blk"
	}

	generate_isc "ocp_version=$OCP_VER" "ocp_channel=stable" "op_sets=" "ops=cluster-logging:$_alt" "excl_platform=" "excl_operators=" "excl_additional="
	_pkg_block cluster-logging "$_isc"
	assert_contains "Pin to non-default sets defaultChannel" "$_blk" "^      defaultChannel: \"$_alt\"\$"
	assert_contains "Pin to non-default sets the channel" "$_blk" "^      - name: \"$_alt\"\$"
	assert_not_contains "Pin to non-default drops the index default" "$_blk" "\"$_def\""

	generate_isc "ocp_version=$OCP_VER" "ocp_channel=stable" "op_sets=" "ops=cluster-logging:$_def" "excl_platform=" "excl_operators=" "excl_additional="
	_pkg_block cluster-logging "$_isc"
	assert_contains "Pin to the default keeps the channel" "$_blk" "^      - name: \"$_def\"\$"
	assert_not_contains "Pin to the default has no defaultChannel" "$_blk" 'defaultChannel'
	_pinned_default=$(md5sum < "$_isc")
	generate_isc "ocp_version=$OCP_VER" "ocp_channel=stable" "op_sets=" "ops=cluster-logging" "excl_platform=" "excl_operators=" "excl_additional="
	assert_eq "Pin to the default equals no pin" "$_pinned_default" "$(md5sum < "$_isc")"
	assert_not_contains "No pin has no defaultChannel" "$_isc" 'defaultChannel'

	generate_isc "ocp_version=$OCP_VER" "ocp_channel=stable" "op_sets=logging" "ops=cluster-logging:$_alt" "excl_platform=" "excl_operators=" "excl_additional="
	assert_eq "Set and pin list cluster-logging once" "1" "$(count_in_file 'name: cluster-logging' "$_isc")"
	_pkg_block cluster-logging "$_isc"
	assert_contains "Pin from ops applies to the set entry" "$_blk" "^      defaultChannel: \"$_alt\"\$"
	assert_not_contains "Set entry keeps no default channel" "$_blk" "\"$_def\""

	generate_isc "ocp_version=$OCP_VER" "ocp_channel=stable" "op_sets=" "ops=cluster-logging:$_alt,cluster-logging:$_def" "excl_platform=" "excl_operators=" "excl_additional="
	_pkg_block cluster-logging "$_isc"
	assert_contains "Last pin wins" "$_blk" "^      - name: \"$_def\"\$"
	assert_not_contains "Last pin wins, no defaultChannel" "$_blk" 'defaultChannel'

	generate_isc "ocp_version=$OCP_VER" "ocp_channel=stable" "op_sets=" "ops=cluster-logging:$_alt,cluster-logging" "excl_platform=" "excl_operators=" "excl_additional="
	_pkg_block cluster-logging "$_isc"
	assert_contains "Entry without a pin keeps the pin" "$_blk" "^      defaultChannel: \"$_alt\"\$"

	# The TUI saves ops= into a set file, so a set file line takes the pin too.
	_pin_set="$ABA_ROOT/templates/operator-set-zz-pin-test"
	_cleanup_files+=("$_pin_set")
	printf '%s\n' "cluster-logging:$_alt   # pinned" > "$_pin_set"
	generate_isc "ocp_version=$OCP_VER" "ocp_channel=stable" "op_sets=zz-pin-test" "ops=" "excl_platform=" "excl_operators=" "excl_additional="
	_pkg_block cluster-logging "$_isc"
	assert_contains "Set file line pins the channel" "$_blk" "^      defaultChannel: \"$_alt\"\$"
	generate_isc "ocp_version=$OCP_VER" "ocp_channel=stable" "op_sets=zz-pin-test" "ops=cluster-logging:$_def" "excl_platform=" "excl_operators=" "excl_additional="
	_pkg_block cluster-logging "$_isc"
	assert_contains "Pin in ops wins over the set file" "$_blk" "^      - name: \"$_def\"\$"
	assert_not_contains "Pin in ops wins, no defaultChannel" "$_blk" 'defaultChannel'

	# A set file is not checked by verify-aba-conf. A bad pin there must not
	# reach the JSON or the YAML.
	printf '%s\n' 'cluster-logging:a:b' 'loki-operator:bad"chan' 'web-terminal:' 'cincinnati-operator' > "$_pin_set"
	generate_isc "ocp_version=$OCP_VER" "ocp_channel=stable" "op_sets=zz-pin-test" "ops=" "excl_platform=" "excl_operators=" "excl_additional="
	assert_contains "Bad set file pins keep the good line" "$_isc" "name: cincinnati-operator"
	assert_eq "Bad set file pins are skipped" "1" "$(count_operators "$_isc")"
	if [ "$(grep -c 'invalid channel' "$_isc_stderr")" -eq 3 ]; then
		PASS=$(( PASS + 1 ))
		echo "  PASS: Each bad set file pin is warned"
	else
		FAIL=$(( FAIL + 1 ))
		echo "  FAIL: Expected 3 invalid channel warnings"
		[[ $VERBOSE -eq 1 ]] && cat "$_isc_stderr"
	fi

	# A required operator takes the pin too, also when it is named after the
	# operator that requires it.
	if ! grep -q '^web-terminal ' "$_idx" || ! grep -q '^devworkspace-operator ' "$_idx"; then
		FAIL=$(( FAIL + 1 ))
		echo "  FAIL: v${OCP_MAJOR} index is missing web-terminal or devworkspace-operator"
	else
		_planted="$ABA_ROOT/.index/redhat-operator-deps-v${OCP_MAJOR}"
		printf '%s\n' 'web-terminal devworkspace-operator' > "$_planted"
		generate_isc "ocp_version=$OCP_VER" "ocp_channel=stable" "op_sets=" "ops=web-terminal,devworkspace-operator:next" "excl_platform=" "excl_operators=" "excl_additional="
		_pkg_block devworkspace-operator "$_isc"
		assert_contains "Required operator takes the pin" "$_blk" '^      defaultChannel: "next"$'
		rm -f "$_planted"
		_planted=""
	fi

	# Leave the ocp set in mirror/data, as Test 14 does.
	generate_isc "ocp_version=$OCP_VER" "ocp_channel=stable" "op_sets=ocp" "ops=" "excl_platform=" "excl_operators=" "excl_additional=" >/dev/null
fi

# ============================================================================
# Summary
# ============================================================================
echo ""
echo "========================================"
echo "  ISC Generation Tests: $PASS passed, $FAIL failed"
echo "========================================"

[ $FAIL -gt 0 ] && exit 1
exit 0
