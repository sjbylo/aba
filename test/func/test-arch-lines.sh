#!/bin/bash
# Every architecture branch ABA actually runs.
# uname -m is replaced. Nothing is downloaded. The repo tree is not written.

cd "$(dirname "$0")/../.." || exit 1
ROOT=$PWD
export ABA_ROOT=$ROOT
export ABA_TESTING=1
export PLAIN_OUTPUT=1

pass=0
fail=0
_pass() { pass=$(( pass + 1 )); printf '  \033[32mPASS\033[0m  %s\n' "$*"; }
_fail() { fail=$(( fail + 1 )); printf '  \033[31mFAIL\033[0m  %s\n' "$*"; }

WORK=$(mktemp -d /tmp/aba-arch-lines.XXXXXX)
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/home" "$WORK/bin" "$WORK/repo"
export HOME="$WORK/home"

cat > "$WORK/bin/uname" << 'EOF'
#!/bin/bash
if [ "${1:-}" = "-m" ]; then
	printf '%s\n' "${ABA_FAKE_UNAME_M:?}"
	exit 0
fi
exec /usr/bin/uname "$@"
EOF
cat > "$WORK/bin/curl" << 'EOF'
#!/bin/bash
printf '%s\n' "$*" >> "${ABA_CURL_LOG:?}"
printf '%s\n' 'Version: 4.18.1'
exit 0
EOF
cat > "$WORK/bin/which" << 'EOF'
#!/bin/bash
[ "${1:-}" = "govc" ] && exit 1
exec /usr/bin/which "$@"
EOF
cat > "$WORK/bin/virsh" << 'EOF'
#!/bin/bash
exit 1
EOF
cat > "$WORK/bin/skopeo" << 'EOF'
#!/bin/bash
ref=""
prev=""
for a in "$@"; do
	case "$prev" in
		--raw|list-tags) ref=$a ;;
	esac
	prev=$a
done
if [ "$1" = "list-tags" ]; then
	printf '%s\n' '{"Tags":["4.18.2-s390x","4.18.1-x86_64","4.18.3-ppc64le","4.18.4-aarch64"]}'
	exit 0
fi
case "$ref" in
	*@sha256:s390*) printf '%s\n' '{"layers":[{"digest":"a"},{"digest":"b"},{"digest":"c"},{"digest":"d"},{"digest":"sha256:content-s390x"}]}' ;;
	*@sha256:arm*) printf '%s\n' '{"layers":[{"digest":"a"},{"digest":"b"},{"digest":"c"},{"digest":"d"},{"digest":"sha256:content-arm64"}]}' ;;
	*@sha256:ppc*) printf '%s\n' '{"layers":[{"digest":"a"},{"digest":"b"},{"digest":"c"},{"digest":"d"},{"digest":"sha256:content-ppc64le"}]}' ;;
	*@sha256:amd*) printf '%s\n' '{"layers":[{"digest":"a"},{"digest":"b"},{"digest":"c"},{"digest":"d"},{"digest":"sha256:content-amd64"}]}' ;;
	*)
		printf '%s\n' '{"manifests":[
			{"platform":{"os":"linux","architecture":"amd64"},"digest":"sha256:amd"},
			{"platform":{"os":"linux","architecture":"arm64"},"digest":"sha256:arm"},
			{"platform":{"os":"linux","architecture":"s390x"},"digest":"sha256:s390"},
			{"platform":{"os":"linux","architecture":"ppc64le"},"digest":"sha256:ppc"}
		]}'
		;;
esac
exit 0
EOF
chmod +x "$WORK/bin/"*

_extract() {
	awk -v n="$1" '$0 ~ "^"n"\\(\\)" {p=1} p {print} p && /^}/ {exit}' "$2"
}

_with_machine() {
	local m=$1
	shift
	ABA_FAKE_UNAME_M=$m PATH="$WORK/bin:$PATH" HOME="$WORK/home" ABA_ROOT=$ROOT "$@"
}

echo "=== uname to OpenShift architecture ==="

_map() {
	_with_machine "$1" bash -c 'source "$ABA_ROOT/scripts/include_all.sh"; printf %s "$ARCH"'
}

for pair in x86_64:amd64 aarch64:arm64 s390x:s390x ppc64le:ppc64le; do
	got=$(_map "${pair%%:*}")
	want=${pair##*:}
	if [ "$got" = "$want" ]; then
		_pass "include_all maps ${pair%%:*} to $want"
	else
		_fail "include_all maps ${pair%%:*} to $want (got $got)"
	fi
done

_aba_arch() {
	local trace
	trace=$(_with_machine "$1" bash -x "$ROOT/scripts/aba.sh" version 2>&1 >/dev/null) || true
	printf '%s\n' "$trace" | grep -E '^\+ ARCH=' | tail -1 | sed 's/^+ ARCH=//'
}

for pair in x86_64:amd64 aarch64:arm64 s390x:s390x ppc64le:ppc64le; do
	got=$(_aba_arch "${pair%%:*}")
	want=${pair##*:}
	if [ "$got" = "$want" ]; then
		_pass "aba maps ${pair%%:*} to $want"
	else
		_fail "aba maps ${pair%%:*} to $want (got $got)"
	fi
done

echo "=== auto registry vendor ==="

_vendor() {
	_with_machine "$1" bash -c 'source "$ABA_ROOT/scripts/include_all.sh"; reg_vendor=auto; resolved_reg_vendor'
}
if [ "$(_vendor aarch64)" = "docker" ] && [ "$(_vendor arm64)" = "docker" ]; then
	_pass "auto registry on aarch64 is Docker"
else
	_fail "auto registry on aarch64 is Docker (aarch64=$(_vendor aarch64) arm64=$(_vendor arm64))"
fi
ok=1
for m in x86_64 s390x ppc64le; do
	[ "$(_vendor "$m")" = "quay" ] || ok=0
done
if [ "$ok" = 1 ]; then
	_pass "auto registry on x86_64, s390x, and ppc64le is Quay"
else
	_fail "auto registry on x86_64, s390x, and ppc64le is Quay"
fi

echo "=== Quay tarball is refused on arm64 ==="

_quay_missing() {
	local arch=$1 root=$WORK/quay-$arch
	rm -rf "$root"
	mkdir -p "$root/mirror/quay"
	ln -s "$ROOT/scripts" "$root/scripts"
	(
		HOME="$WORK/home" ABA_ROOT=$root
		# shellcheck disable=SC1091
		source "$ROOT/scripts/include_all.sh"
		# shellcheck disable=SC1091
		source "$ROOT/scripts/reg-common.sh"
		run_once() { return 1; }
		make() { return 2; }
		ARCH=$arch
		reg_quay_prepare_tarball
	) 2>&1
}
out=$(_quay_missing arm64) || true
if printf '%s\n' "$out" | grep -q 'no Quay mirror-registry for aarch64'; then
	_pass "arm64 with no Quay tarball says none is published"
else
	_fail "arm64 with no Quay tarball says none is published ($out)"
fi
out=$(_quay_missing s390x) || true
if printf '%s\n' "$out" | grep -q 'mirror-registry-s390x.tar.gz not found'; then
	_pass "s390x with no Quay tarball names mirror-registry-s390x.tar.gz"
else
	_fail "s390x with no Quay tarball names mirror-registry-s390x.tar.gz ($out)"
fi

echo "=== cluster memory and KVM defaults ==="

cat > "$WORK/repo/aba.conf" << EOF
ask=false
verify_conf=off
editor=none
ocp_version=4.18.1
ocp_channel=stable
platform=kvm
distribution=ocp
domain=example.com
machine_network=10.0.0.0/24
dns_servers=10.0.0.1
next_hop_address=10.0.0.1
ntp_servers=10.0.0.1
pull_secret_file=$WORK/pull.json
EOF
printf '%s\n' '{}' > "$WORK/pull.json"
ln -s "$ROOT/scripts" "$WORK/repo/scripts"
ln -s "$ROOT/templates" "$WORK/repo/templates"

_mem() {
	local m=$1 dest=$2
	shift 2
	rm -rf "$dest"
	mkdir -p "$dest"
	(
		cd "$dest" || exit 1
		export HOME="$WORK/home" ABA_ROOT=$WORK/repo ABA_FAKE_UNAME_M=$m PATH="$WORK/bin:$PATH"
		timeout 60 "$ROOT/scripts/create-cluster-conf.sh" "$@"
	) >"$dest.out" 2>&1
	grep -E '^master_mem=' "$dest/cluster.conf" 2>/dev/null | head -1 | cut -d= -f2 | sed 's/[[:space:]].*//'
}
got=$(_mem s390x "$WORK/c-s390" name=zmem type=sno starting_ip=10.0.0.10)
if [ "$got" = 24 ]; then
	_pass "s390x raises master_mem from 20 to 24"
else
	_fail "s390x raises master_mem from 20 to 24 (got ${got:-missing})"
	tail -20 "$WORK/c-s390.out" | sed 's/^/    /'
fi
got=$(_mem s390x "$WORK/c-s390-32" name=zbig type=sno starting_ip=10.0.0.10 master_mem=32)
if [ "$got" = 32 ]; then
	_pass "s390x leaves master_mem at 32 when it is already at least 24"
else
	_fail "s390x leaves master_mem at 32 when it is already at least 24 (got ${got:-missing})"
fi
got=$(_mem ppc64le "$WORK/c-ppc" name=pmem type=sno starting_ip=10.0.0.10)
if [ "$got" = 20 ]; then
	_pass "ppc64le keeps the default master_mem of 20"
else
	_fail "ppc64le keeps the default master_mem of 20 (got ${got:-missing})"
fi
got=$(_mem x86_64 "$WORK/c-x86" name=xmem type=sno starting_ip=10.0.0.10)
if [ "$got" = 20 ]; then
	_pass "x86_64 keeps the default master_mem of 20"
else
	_fail "x86_64 keeps the default master_mem of 20 (got ${got:-missing})"
fi

_kvm() {
	local m=$1 dest=$WORK/kvm-$1
	rm -rf "$dest"
	mkdir -p "$dest"
	(
		cd "$dest" || exit 1
		export HOME="$WORK/home" ABA_ROOT=$WORK/repo ABA_FAKE_UNAME_M=$m PATH="$WORK/bin:$PATH"
		timeout 30 "$ROOT/scripts/install-kvm.conf.sh"
	) >"$dest.out" 2>&1 || true
	printf '%s' "$dest"
}
d=$(_kvm s390x)
if grep -q '^KVM_BOOT_ARGS=hd,cdrom' "$d/kvm.conf" && grep -q '^KVM_GRAPHICS_ARGS=none' "$d/kvm.conf"; then
	_pass "s390x KVM boots hd,cdrom with graphics none"
else
	_fail "s390x KVM boots hd,cdrom with graphics none"
	tail -15 "$d.out" | sed 's/^/    /'
fi
d=$(_kvm x86_64)
if grep -q '^KVM_BOOT_ARGS=uefi,hd,cdrom' "$d/kvm.conf" && grep -q "^KVM_GRAPHICS_ARGS='vnc" "$d/kvm.conf"; then
	_pass "x86_64 KVM keeps UEFI and VNC"
else
	_fail "x86_64 KVM keeps UEFI and VNC"
fi

echo "=== install-config and image set templates ==="

_j2() {
	env HOME="$WORK/home" ABA_ROOT=$ROOT \
		base_domain=example.com cluster_name=c machine_network=10.0.0.0 prefix_length=24 \
		hostPrefix=23 pull_secret='{}' ssh_key_pub= additional_trust_bundle= image_content_sources= \
		api_vip=10.0.0.5 ingress_vip=10.0.0.6 platform=kvm USE_VSPHERE_PLATFORM= \
		"$@" "$ROOT/scripts/j2" "$ROOT/templates/install-config.yaml.j2"
}
out=$(num_masters=3 num_workers=0 ARCH=s390x _j2)
if printf '%s\n' "$out" | grep -q '# s390x requires user-provisioned' && ! printf '%s\n' "$out" | grep -q 'baremetal:'; then
	_pass "a multi-node s390x install-config uses platform none"
else
	_fail "a multi-node s390x install-config uses platform none"
fi
out=$(num_masters=3 num_workers=0 ARCH=ppc64le _j2)
if printf '%s\n' "$out" | grep -q '# ppc64le requires user-provisioned'; then
	_pass "a multi-node ppc64le install-config uses platform none"
else
	_fail "a multi-node ppc64le install-config uses platform none"
fi
out=$(num_masters=3 num_workers=0 ARCH=amd64 _j2)
if printf '%s\n' "$out" | grep -q 'baremetal:' && ! printf '%s\n' "$out" | grep -q 'requires user-provisioned'; then
	_pass "a multi-node amd64 install-config uses baremetal"
else
	_fail "a multi-node amd64 install-config uses baremetal"
fi
out=$(num_masters=1 num_workers=0 ARCH=s390x _j2)
if printf '%s\n' "$out" | grep -q 'none: {}' && ! printf '%s\n' "$out" | grep -q 'requires user-provisioned'; then
	_pass "SNO selects platform none before the architecture branch"
else
	_fail "SNO selects platform none before the architecture branch"
fi

_isc() {
	env HOME="$WORK/home" ocp_channel=stable ocp_version=4.18.1 ocp_ver_major=4.18 ocp_upgrade_to= \
		"$@" "$ROOT/scripts/j2" "$ROOT/templates/imageset-config.yaml.j2"
}
out=$(ARCH=s390x release_ref= _isc)
if printf '%s\n' "$out" | grep -qx '    - s390x'; then
	_pass "image set for s390x lists only that architecture"
else
	_fail "image set for s390x lists only that architecture"
fi
out=$(ARCH=amd64 release_ref= _isc)
if ! printf '%s\n' "$out" | grep -q 'architectures:'; then
	_pass "image set for amd64 omits the architectures list"
else
	_fail "image set for amd64 omits the architectures list"
fi
out=$(ARCH=ppc64le release_ref= _isc)
if printf '%s\n' "$out" | grep -qx '    - ppc64le'; then
	_pass "image set for ppc64le lists only that architecture"
else
	_fail "image set for ppc64le lists only that architecture"
fi
out=$(ARCH=amd64 release_ref=quay.io/x@sha256:abc _isc)
if printf '%s\n' "$out" | grep -qx '    - amd64'; then
	_pass "a digest release lists amd64 as well"
else
	_fail "a digest release lists amd64 as well"
fi

echo "=== distribution helpers ==="

(
	HOME="$WORK/home" ABA_ROOT=$ROOT
	# shellcheck disable=SC1091
	source "$ROOT/scripts/include_all.sh"
	# shellcheck disable=SC1091
	source "$ROOT/scripts/dist-okd.sh"
	s390=$(dist_cli_install_file linux s390x 4.21.0-okd-scos.11)
	ppc=$(dist_cli_install_file linux ppc64le 4.21.0-okd-scos.11)
	arm=$(dist_cli_install_file linux arm64 4.21.0-okd-scos.11)
	amd=$(dist_cli_install_file linux amd64 4.21.0-okd-scos.11)
	printf '%s\n' "$s390" "$ppc" "$arm" "$amd"
	ARCH=s390x
	dist_target_problem kvm >&2
	printf 'rc-s390:%s\n' $?
	ARCH=amd64
	dist_target_problem vmw >&2
	printf 'rc-amd:%s\n' $?
) > "$WORK/okd.out" 2>"$WORK/okd.err" || true
if grep -qx 'openshift-install-linux-s390x-4.21.0-okd-scos.11.tar.gz' "$WORK/okd.out" \
	&& grep -qx 'openshift-install-linux-ppc64le-4.21.0-okd-scos.11.tar.gz' "$WORK/okd.out" \
	&& grep -qx 'openshift-install-linux-arm64-4.21.0-okd-scos.11.tar.gz' "$WORK/okd.out" \
	&& grep -qx 'openshift-install-linux-4.21.0-okd-scos.11.tar.gz' "$WORK/okd.out"; then
	_pass "OKD installer names carry s390x, ppc64le, and arm64"
else
	_fail "OKD installer names carry s390x, ppc64le, and arm64"
fi
if grep -qx 'rc-s390:1' "$WORK/okd.out" && grep -q 'not supported for OKD' "$WORK/okd.err" \
	&& grep -qx 'rc-amd:0' "$WORK/okd.out"; then
	_pass "OKD refuses s390x and allows amd64"
else
	_fail "OKD refuses s390x and allows amd64"
fi

_ocp_ref() {
	_with_machine "$1" bash -c 'source "$ABA_ROOT/scripts/include_all.sh"; source "$ABA_ROOT/scripts/dist-ocp.sh"; ocp_version=4.18.1; printf "%s %s %s\n" "$(dist_release_image_ref 4.18.1)" "$(dist_cli_base_url 4.18.1)" "$(dist_mirror_manifest_ref)"'
}
got=$(_ocp_ref s390x)
if [ "$got" = "4.18.1-s390x https://mirror.openshift.com/pub/openshift-v4/s390x/clients/ocp/4.18.1 4.18.1-s390x" ]; then
	_pass "OpenShift release tag and client URL use s390x"
else
	_fail "OpenShift release tag and client URL use s390x (got $got)"
fi
got=$(_ocp_ref x86_64)
if [ "$got" = "4.18.1-x86_64 https://mirror.openshift.com/pub/openshift-v4/x86_64/clients/ocp/4.18.1 4.18.1-x86_64" ]; then
	_pass "OpenShift release tag and client URL use x86_64"
else
	_fail "OpenShift release tag and client URL use x86_64 (got $got)"
fi
got=$(_ocp_ref aarch64)
if [ "$got" = "4.18.1-aarch64 https://mirror.openshift.com/pub/openshift-v4/aarch64/clients/ocp/4.18.1 4.18.1-aarch64" ]; then
	_pass "OpenShift release tag and client URL use aarch64"
else
	_fail "OpenShift release tag and client URL use aarch64 (got $got)"
fi

d_s390=$(printf 'a%.0s' {1..64})
d_miss=$(printf 'b%.0s' {1..64})
mkdir -p "$WORK/rel"
cat > "$WORK/rel/release.txt" << EOF
Name: 4.19.0-okd-scos.1
Digest: sha256:$d_miss
OS/Arch: multi
Pull From: quay.io/okd/scos-release@sha256:$d_miss
EOF
(
	HOME="$WORK/home" ABA_ROOT=$ROOT PATH="$WORK/bin:$PATH"
	# shellcheck disable=SC1091
	source "$ROOT/scripts/include_all.sh"
	# shellcheck disable=SC1091
	source "$ROOT/scripts/dist-okd.sh"
	# The fake manifest returns this child for architecture s390x.
	# _okd_is_payload_ref requires 64 hex digits, so publish that digest.
	ARCH=s390x
	_okd_payload_ref_from_release_txt "$WORK/rel/release.txt" 4.19.0-okd-scos.1
) >"$WORK/pay.out" 2>"$WORK/pay.err" || true
# The selector runs. A short digest is refused by the payload check, which is
# the branch after the architecture jq. Use a 64-hex child via the direct OS/Arch line.
cat > "$WORK/rel/one.txt" << EOF
Name: 4.19.0-okd-scos.1
Digest: sha256:$d_s390
OS/Arch: linux/s390x
Pull From: quay.io/okd/scos-release@sha256:$d_s390
EOF
(
	HOME="$WORK/home" ABA_ROOT=$ROOT
	source "$ROOT/scripts/include_all.sh"
	source "$ROOT/scripts/dist-okd.sh"
	ARCH=s390x
	_okd_payload_ref_from_release_txt "$WORK/rel/one.txt" 4.19.0-okd-scos.1
	printf '\n'
	ARCH=ppc64le
	_okd_payload_ref_from_release_txt "$WORK/rel/one.txt" 4.19.0-okd-scos.1
) >"$WORK/pay2.out" 2>"$WORK/pay2.err" || true
if grep -q "quay.io/okd/scos-release@sha256:$d_s390" "$WORK/pay2.out" \
	&& grep -q 'this host needs linux/ppc64le' "$WORK/pay2.err"; then
	_pass "OKD release.txt accepts linux/s390x and rejects another architecture"
else
	_fail "OKD release.txt accepts linux/s390x and rejects another architecture"
fi

echo "=== catalog manifest, mirror tags, ISO name ==="

(
	HOME="$WORK/home" ABA_ROOT=$ROOT PATH="$WORK/bin:$PATH"
	source "$ROOT/scripts/include_all.sh"
	eval "$(_extract _get_content_layer_digest "$ROOT/scripts/download-catalog-index.sh")"
	ARCH=s390x
	_get_content_layer_digest docker://example.com/cat:latest
	printf '\n'
	ARCH=arm64
	_get_content_layer_digest docker://example.com/cat:latest
	printf '\n'
	unset ARCH
	_get_content_layer_digest docker://example.com/cat:latest
) >"$WORK/cat.out" 2>/dev/null || true
if grep -qx 'sha256:content-s390x' "$WORK/cat.out" && grep -qx 'sha256:content-arm64' "$WORK/cat.out" \
	&& grep -qx 'sha256:content-amd64' "$WORK/cat.out"; then
	_pass "catalog index follows ARCH and defaults to amd64"
else
	_fail "catalog index follows ARCH and defaults to amd64 ($(paste -sd, "$WORK/cat.out"))"
fi

(
	HOME="$WORK/home" ABA_ROOT=$ROOT PATH="$WORK/bin:$PATH"
	source "$ROOT/scripts/include_all.sh"
	eval "$(_extract _get_content_layer_digest "$ROOT/tools/refresh-catalog-indexes.sh")"
	_get_content_layer_digest docker://example.com/cat:latest
) >"$WORK/toolcat.out" 2>/dev/null || true
if grep -qx 'sha256:content-amd64' "$WORK/toolcat.out"; then
	_pass "catalog refresh tool selects amd64"
else
	_fail "catalog refresh tool selects amd64 ($(cat "$WORK/toolcat.out"))"
fi

(
	export HOME="$WORK/home" ABA_ROOT=$ROOT PATH="$WORK/bin:$PATH" ABA_FAKE_UNAME_M=s390x
	source "$ROOT/scripts/include_all.sh"
	eval "$(_extract _list_mirror_versions "$ROOT/scripts/cluster-upgrade.sh")"
	reg_host=reg.example.com reg_port=5000 reg_path=/x
	mkdir -p "$ABA_TMP"
	_list_mirror_versions
) >"$WORK/tags.out" 2>/dev/null || true
if grep -qx '4.18.2' "$WORK/tags.out" && ! grep -q '4.18.1' "$WORK/tags.out"; then
	_pass "upgrade tag list keeps the s390x tag"
else
	_fail "upgrade tag list keeps the s390x tag ($(paste -sd, "$WORK/tags.out"))"
fi

_usb() {
	local dest=$WORK/usb-$1
	rm -rf "$dest"
	mkdir -p "$dest"
	(
		cd "$dest" || exit 1
		_with_machine "$1" "$ROOT/scripts/cluster-write-usb.sh"
	) 2>&1 || true
}
out=$(_usb s390x)
if printf '%s\n' "$out" | grep -q 'agent.s390x.iso'; then
	_pass "USB write looks for agent.s390x.iso"
else
	_fail "USB write looks for agent.s390x.iso"
fi
out=$(_usb x86_64)
if printf '%s\n' "$out" | grep -q 'agent.x86_64.iso'; then
	_pass "USB write looks for agent.x86_64.iso"
else
	_fail "USB write looks for agent.x86_64.iso"
fi
out=$(_usb amd64)
if printf '%s\n' "$out" | grep -q 'agent.x86_64.iso'; then
	_pass "USB write maps a reported amd64 machine to x86_64"
else
	_fail "USB write maps a reported amd64 machine to x86_64"
fi

(
	HOME="$WORK/home" ABA_ROOT=$ROOT DEBUG_ABA=1
	source "$ROOT/scripts/include_all.sh"
	# shellcheck disable=SC1091
	source "$ROOT/scripts/preflight-check-bm.sh"
	ARCH=s390x
	_bm_derive_iso_url 8.8.8.8
) >"$WORK/bm.out" 2>"$WORK/bm.err" || true
if grep -q 'agent.s390x.iso' "$WORK/bm.err"; then
	_pass "bare-metal preflight names agent.s390x.iso"
else
	_fail "bare-metal preflight names agent.s390x.iso"
fi

echo "=== bundle name, save metadata, version URL ==="

(
	ARCH=s390x ocp_version=4.18.1 _base=bundle
	eval "$(sed -n '113,114p' "$ROOT/scripts/make-bundle.sh")"
	printf '%s\n' "$_base"
	ARCH=s390x ocp_version=4.18.1 _base=bundle-4.18.1-s390x
	eval "$(sed -n '113,114p' "$ROOT/scripts/make-bundle.sh")"
	printf '%s\n' "$_base"
) >"$WORK/bundle.out"
if [ "$(grep -cx 'bundle-4.18.1-s390x' "$WORK/bundle.out")" = 2 ]; then
	_pass "bundle file name gains the architecture once"
else
	_fail "bundle file name gains the architecture once ($(paste -sd, "$WORK/bundle.out"))"
fi

mkdir -p "$WORK/save/data"
# The metadata heredoc moved inside the upgrade branch. Take the heredoc,
# not a line range that used to sit at the old place.
_meta_snippet=$(awk '
	/cat > data\/aba-transfer-metadata.json/ {p=1; print; next}
	p {print}
	p && /^[[:space:]]*METADATA[[:space:]]*$/ {exit}
' "$ROOT/scripts/reg-save.sh")
(
	cd "$WORK/save" || exit 1
	unset ARCH
	_bundle_ver=4.18.1 _bundle_chan=stable
	eval "$_meta_snippet"
	jq -r .architecture data/aba-transfer-metadata.json
	jq -e 'has("digest_isc_sha256") | not' data/aba-transfer-metadata.json >/dev/null && echo no-digest-key
	ARCH=ppc64le
	eval "$_meta_snippet"
	jq -r .architecture data/aba-transfer-metadata.json
) >"$WORK/meta.out" 2>/dev/null || true
if grep -qx amd64 "$WORK/meta.out" && grep -qx ppc64le "$WORK/meta.out" && grep -qx no-digest-key "$WORK/meta.out"; then
	_pass "save metadata records the architecture"
else
	_fail "save metadata records the architecture ($(paste -sd, "$WORK/meta.out"))"
fi

mkdir -p "$WORK/ver"
cat > "$WORK/ver/aba.conf" << 'EOF'
ask=false
verify_conf=off
ocp_version=4.18.1
ocp_channel=stable
platform=kvm
distribution=ocp
domain=example.com
pull_secret_file=/tmp/pull.json
EOF
printf '%s\n' '{}' > /tmp/pull.json
_ver_url() {
	local log=$WORK/curl-$1
	: >"$log"
	(
		cd "$WORK/ver" || exit 1
		export ABA_CURL_LOG=$log HOME="$WORK/home" ABA_ROOT=$ROOT ABA_FAKE_UNAME_M=$1 PATH="$WORK/bin:$PATH"
		bash "$ROOT/scripts/aba-get-version.sh"
	) >"$log.out" 2>&1 || true
	grep -o 'https://[^ ]*' "$log" | head -1
}
got=$(_ver_url x86_64)
if printf '%s\n' "$got" | grep -q '/x86_64/clients/ocp/'; then
	_pass "version lookup URL uses x86_64"
else
	_fail "version lookup URL uses x86_64 (got $got)"
fi
got=$(_ver_url s390x)
if printf '%s\n' "$got" | grep -q '/s390x/clients/ocp/'; then
	_pass "version lookup URL uses s390x"
else
	_fail "version lookup URL uses s390x (got $got)"
fi
got=$(_ver_url aarch64)
if printf '%s\n' "$got" | grep -q '/aarch64/clients/ocp/'; then
	_pass "version lookup URL uses aarch64"
else
	_fail "version lookup URL uses aarch64 (got $got)"
fi

echo "=== Makefiles ==="

_make_cli() {
	make -C "$ROOT/cli" --no-print-directory \
		--eval='show: ; @echo arch=$(arch) ARCH=$(ARCH) butane=$(butane_arch) govc=$(govc_arch)' \
		show "arch=$1"
}
got=$(_make_cli s390x)
if [ "$got" = "arch=s390x ARCH=s390x butane=s390x govc=s390x" ]; then
	_pass "cli Makefile keeps s390x in the path and the filename"
else
	_fail "cli Makefile keeps s390x in the path and the filename (got $got)"
fi
got=$(_make_cli x86_64)
if [ "$got" = "arch=x86_64 ARCH=amd64 butane=amd64 govc=x86_64" ]; then
	_pass "cli Makefile maps x86_64 to amd64 for names and leaves govc as x86_64"
else
	_fail "cli Makefile maps x86_64 to amd64 for names and leaves govc as x86_64 (got $got)"
fi
got=$(_make_cli aarch64)
if [ "$got" = "arch=aarch64 ARCH=arm64 butane=aarch64 govc=arm64" ]; then
	_pass "cli Makefile maps aarch64 to arm64 for OpenShift and govc"
else
	_fail "cli Makefile maps aarch64 to arm64 for OpenShift and govc (got $got)"
fi
got=$(_make_cli ppc64le)
if [ "$got" = "arch=ppc64le ARCH=ppc64le butane=ppc64le govc=ppc64le" ]; then
	_pass "cli Makefile keeps ppc64le"
else
	_fail "cli Makefile keeps ppc64le (got $got)"
fi

mkdir -p "$WORK/mk"
printf '%s\n' 'reg_vendor=auto' > "$WORK/mk/mirror.conf"
_make_mirror() {
	make -C "$WORK/mk" -f "$ROOT/mirror/Makefile" --no-print-directory \
		--eval='show: ; @echo MR=$(MR_ARCH) TAR=$(MR_TARBALL_NAME)' \
		show "arch=$1" ABA_ROOT=$ROOT
}
got=$(_make_mirror s390x)
if [ "$got" = "MR=s390x TAR=mirror-registry-s390x.tar.gz" ]; then
	_pass "mirror Makefile names the s390x Quay tarball"
else
	_fail "mirror Makefile names the s390x Quay tarball (got $got)"
fi
got=$(_make_mirror aarch64)
if [ "$got" = "MR=arm64 TAR=mirror-registry-arm64.tar.gz" ]; then
	_pass "mirror Makefile names the arm64 Quay tarball"
else
	_fail "mirror Makefile names the arm64 Quay tarball (got $got)"
fi
got=$(_make_mirror x86_64)
if [ "$got" = "MR=amd64 TAR=mirror-registry-amd64.tar.gz" ]; then
	_pass "mirror Makefile names the amd64 Quay tarball"
else
	_fail "mirror Makefile names the amd64 Quay tarball (got $got)"
fi

echo
printf 'Results: %d passed, %d failed\n' "$pass" "$fail"
exit "$fail"
