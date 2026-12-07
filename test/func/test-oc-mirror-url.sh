#!/bin/bash
# Verify oc-mirror download URLs stay on the pub/cgw pin for every OCP version.

set -eo pipefail

cd "$(dirname "$0")/../.."

fail=0

# Extract the URL that make would use for the rhel9 oc-mirror tarball.
_url_for() {
	local ver="$1" maj="$2"
	# -B forces rebuild even if target exists, -n dry-run only
	make -sC cli -Bn download-oc-mirror ocp_version="$ver" ocp_major="$maj" 2>&1 \
		| grep "Downloading.*oc-mirror-rhel9" | head -1 | sed 's/.*Downloading //'
}

pin=$(grep '^oc_mirror_pin' cli/Makefile | head -1 | awk '{print $NF}')
[ -n "$pin" ] || { echo "FAIL: could not read oc_mirror_pin from cli/Makefile"; exit 1; }
echo "Pin: $pin"

case $(uname -m) in
	x86_64) goarch=amd64 ;;
	aarch64) goarch=arm64 ;;
	*) goarch=$(uname -m) ;;
esac
expect="https://mirror.openshift.com/pub/cgw/oc-mirror/${pin}/oc-mirror-rhel9-linux-${goarch}.tar.gz"

# EC, RC, GA, and an empty version all use the pin. ocp-dev-preview is the old client.
while IFS='|' read -r label ver maj; do
	got=$(_url_for "$ver" "$maj")
	if [ "$got" = "$expect" ]; then
		echo "PASS: $label → pinned ($pin)"
	else
		echo "FAIL: $label: expected $expect, got $got"
		fail=1
	fi
done <<'EOF'
EC 5.x|5.0.0-ec.3|5
EC 4.x|4.22.0-ec.1|4
RC 5.x|5.0.0-rc.5|5
RC 4.x|4.23.0-rc.2|4
GA 5.x|5.0.3|5
GA 4.22.x|4.22.1|4
GA 4.23.x|4.23.1|4
no version||
EOF

echo
if [ $fail -eq 0 ]; then
	echo "All oc-mirror URL tests passed"
else
	echo "SOME TESTS FAILED"
	exit 1
fi
