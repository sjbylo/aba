#!/bin/bash
# Test: CLI download URL validity — probe all download URLs without fetching files
#
# Uses HEAD requests (curl -sfI) to verify every download URL that the CLI
# Makefile would use is reachable (HTTP 200). Catches broken URLs before they
# become runtime errors during aba save/sync/bundle.
#
# Tests with:
#   1. Current ocp_version from aba.conf (GA/stable)
#   2. An EC (engineering candidate) version if available
#
# Usage:  bash test/func/test-cli-download-urls.sh
# Duration: ~5-10 seconds (HEAD requests only, no downloads)

set -o pipefail
cd "$(dirname "$0")/../.." || exit 1
export ABA_ROOT=$PWD
source scripts/include_all.sh
trap - ERR

OCP_VER=$(grep '^ocp_version=' aba.conf | cut -d= -f2 | awk '{print $1}')
[ -z "$OCP_VER" ] && echo "FATAL: ocp_version not set in aba.conf" && exit 1
OCP_MAJOR=$(echo "$OCP_VER" | cut -d. -f1)
OCP_MAJOR_MINOR=$(echo "$OCP_VER" | cut -d. -f1,2)

GREEN='\033[0;32m'
RED='\033[0;31m'
YELLOW='\033[0;33m'
NC='\033[0m'

pass_count=0
fail_count=0

test_pass() { echo -e "  ${GREEN}✓ PASS${NC}: $1"; pass_count=$(( pass_count + 1 )); }
test_fail() { echo -e "  ${RED}✗ FAIL${NC}: $1"; fail_count=$(( fail_count + 1 )); }

# Extract download URLs from the Makefile for a given ocp_version.
# Uses Make's --eval to print resolved URL variables without downloading.
extract_urls() {
	local ver="$1"
	make -C cli --no-print-directory \
		--eval='probe-urls: ; @echo "$(rhel9_oc_url)"; echo "$(rhel8_oc_url)"; echo "$(openshift_install_url)/$(openshift_install_cdn)"; echo "$(oc_mirror_base_url)/$(oc_mirror_rhel8_file)"; echo "$(oc_mirror_base_url)/$(oc_mirror_rhel9_file)"; echo "$(butane_binary_file_url)"; echo "$(govc_url)/$(govc_tar_file)"' \
		probe-urls ocp_version="$ver" platform=vmw 2>/dev/null | grep '^https://'
}

# HEAD-probe a URL. Returns 0 if reachable (HTTP 200), 1 otherwise.
probe_url() {
	local url="$1"
	local http_code
	http_code=$(curl -sI --connect-timeout 10 -o /dev/null -w '%{http_code}' -L "$url" 2>/dev/null)
	[ "$http_code" = "200" ]
}

# --- Test 1: Current ocp_version (GA/stable) URLs ---

echo ""
echo "=== Test 1: URL validity for current ocp_version=$OCP_VER ==="
echo ""

urls=$(extract_urls "$OCP_VER")
if [ -z "$urls" ]; then
	test_fail "No URLs extracted from Makefile for version $OCP_VER"
else
	while IFS= read -r url; do
		label=$(basename "$url")
		if probe_url "$url"; then
			test_pass "$label ($url)"
		else
			test_fail "$label ($url)"
		fi
	done <<< "$urls"
fi

# --- Test 2: EC (engineering candidate) version URLs ---
# EC versions use ocp-dev-preview/ for oc/openshift-install.
# oc-mirror stays on the pub/cgw pin for every version.

echo ""
echo "=== Test 2: EC version oc-mirror URL resolution ==="
echo ""

# Construct a plausible EC version from the current major.minor
EC_VER="${OCP_MAJOR_MINOR}.0-ec.1"

# oc-mirror for an EC version is the pub/cgw pin. That URL must be reachable.
ec_urls=$(extract_urls "$EC_VER")
if [ -z "$ec_urls" ]; then
	test_fail "No URLs extracted for EC version $EC_VER"
else
	while IFS= read -r url; do
		label=$(basename "$url")
		case "$url" in
			*oc-mirror*)
				if echo "$url" | grep -q 'ocp-dev-preview'; then
					# EC oc-mirror from dev-preview — verify it's actually there
					if probe_url "$url"; then
						test_pass "EC oc-mirror: $label (dev-preview, available)"
					else
						test_fail "EC oc-mirror resolved to dev-preview but is NOT reachable: $url"
					fi
				elif probe_url "$url"; then
					test_pass "EC oc-mirror: $label (pub/cgw pin)"
				else
					test_fail "EC oc-mirror unreachable: $url"
				fi
				;;
			*ocp-dev-preview*)
				# EC oc/openshift-install may or may not exist — skip without failing
				echo -e "  ${YELLOW}SKIP${NC}: $label (EC dev-preview, may not exist)"
				;;
			*)
				# Non-OCP URLs (govc, butane) should always work
				if probe_url "$url"; then
					test_pass "EC $label"
				else
					test_fail "EC $label unreachable: $url"
				fi
				;;
		esac
	done <<< "$ec_urls"
fi

# --- Test 3: oc-mirror pinned channel sanity ---
# Verify the pin target itself is reachable (catches stale pins).

echo ""
echo "=== Test 3: oc-mirror pinned channel reachability ==="
echo ""

pin=$(make -C cli --no-print-directory \
	--eval='show-pin: ; @echo "$(oc_mirror_pin)"' show-pin 2>/dev/null)

if [ -z "$pin" ]; then
	test_fail "Could not read oc_mirror_pin from Makefile"
else
	pin_url=$(make -C cli --no-print-directory \
		--eval='show-oc-mirror: ; @echo $(oc_mirror_base_url)/$(oc_mirror_rhel9_file)' \
		show-oc-mirror 2>/dev/null)
	if probe_url "$pin_url"; then
		test_pass "Pinned channel $pin is reachable"
	else
		test_fail "Pinned channel $pin is NOT reachable: $pin_url"
	fi
fi

# --- Test 4: a bundle architecture uses that architecture's CDN path ---
# openshift-install and opm keep the CDN basename. The path carries s390x.

echo ""
echo "=== Test 4: s390x bundle URLs ==="
echo ""

s390x_urls=$(ABA_CLI_ARCH=s390x make -C cli --no-print-directory \
	--eval='probe-s390x: ; @echo "$(openshift_install_url)/$(openshift_install_cdn)"; echo "$(opm_base_url)/$(opm_cdn_default)"; echo "$(opm_base_url)/$(opm_cdn_rhel9)"; echo "$(rhel9_oc_url)"; echo "$(butane_binary_file_url)"; echo "$(oc_mirror_base_url)/$(oc_mirror_rhel9_file)"' \
	probe-s390x ocp_version="$OCP_VER" 2>/dev/null | grep '^https://')
if [ -z "$s390x_urls" ]; then
	test_fail "No s390x URLs extracted from Makefile"
else
	while IFS= read -r url; do
		base=$(basename "$url")
		case "$base" in
			openshift-install-linux-"$OCP_VER".tar.gz)
				case "$url" in
					*/s390x/*) test_pass "s390x openshift-install CDN name ($url)" ;;
					*) test_fail "s390x openshift-install URL is not under s390x: $url" ;;
				esac
				;;
			opm-linux.tar.gz|opm-linux-rhel9.tar.gz)
				case "$url" in
					*/s390x/*) test_pass "s390x opm CDN name $base" ;;
					*) test_fail "s390x opm URL is not under s390x: $url" ;;
				esac
				;;
			butane-s390x)
				test_pass "s390x butane ($url)"
				;;
			openshift-client-linux-s390x-rhel9-"$OCP_VER".tar.gz)
				test_pass "s390x oc client ($base)"
				;;
			oc-mirror-rhel9-linux-s390x.tar.gz)
				test_pass "s390x oc-mirror ($base)"
				;;
			*)
				test_fail "unexpected s390x URL $url"
				;;
		esac
		if probe_url "$url"; then
			test_pass "reachable $base"
		else
			test_fail "unreachable $url"
		fi
	done <<< "$s390x_urls"
fi

# --- Summary ---

echo ""
echo "========================================"
echo "=== Results: $pass_count passed, $fail_count failed ==="
echo "========================================"

if [ "$fail_count" -gt 0 ]; then
	echo ""
	echo -e "${RED}FAILED${NC} — see output above"
	exit 1
fi

echo ""
echo "All download URLs are valid."
