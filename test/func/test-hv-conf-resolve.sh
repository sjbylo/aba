#!/bin/bash
# A cluster file overrides vmware.conf and kvm.conf. Otherwise the repo file
# is the default. An existing symlink still counts as the cluster file.

cd "$(dirname "$0")/../.."
export ABA_ROOT=$PWD
# shellcheck source=scripts/include_all.sh
source scripts/include_all.sh dummy_arg 2>/dev/null

failed=0
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

repo="$tmp/repo"
cluster="$tmp/cluster"
mkdir -p "$repo" "$cluster" "$tmp/bin"
printf 'GOVC_URL=https://global.example\nGOVC_DATACENTER=DC\nGOVC_CLUSTER=CL\n' > "$repo/vmware.conf"
printf 'LIBVIRT_URI=qemu+ssh://global@host/system\n' > "$repo/kvm.conf"
cat > "$tmp/bin/govc" << 'EOF'
#!/bin/bash
echo "API type: VirtualCenter"
EOF
chmod +x "$tmp/bin/govc"

export ABA_ROOT="$repo"
export PATH="$tmp/bin:$PATH"

got=$(cd "$cluster" && aba_hv_conf vmware.conf)
if [ "$got" = "$repo/vmware.conf" ]; then
	echo "PASS: missing cluster file uses the repo file"
else
	echo "FAIL: expected repo vmware.conf, got [$got]"
	failed=1
fi

if (cd "$cluster" && aba_hv_conf_ready vmware.conf); then
	echo "PASS: repo vmware.conf is ready"
else
	echo "FAIL: repo vmware.conf not ready"
	failed=1
fi

out=$(cd "$cluster" && normalize-vmware-conf)
if printf '%s\n' "$out" | grep -q 'https://global.example'; then
	echo "PASS: normalize reads the repo file"
else
	echo "FAIL: normalize did not read the repo file"
	printf '%s\n' "$out"
	failed=1
fi

printf 'GOVC_URL=https://local.example\nGOVC_DATACENTER=DC\nGOVC_CLUSTER=CL\n' > "$cluster/vmware.conf"
got=$(cd "$cluster" && aba_hv_conf vmware.conf)
if [ "$got" = "vmware.conf" ]; then
	echo "PASS: cluster file overrides the repo file"
else
	echo "FAIL: expected local vmware.conf, got [$got]"
	failed=1
fi

out=$(cd "$cluster" && normalize-vmware-conf)
if printf '%s\n' "$out" | grep -q 'https://local.example'; then
	echo "PASS: normalize reads the cluster override"
else
	echo "FAIL: normalize did not read the override"
	printf '%s\n' "$out"
	failed=1
fi

rm -f "$cluster/vmware.conf"
ln -s "$repo/vmware.conf" "$cluster/vmware.conf"
got=$(cd "$cluster" && aba_hv_conf vmware.conf)
if [ "$got" = "vmware.conf" ]; then
	echo "PASS: existing symlink is still the cluster file"
else
	echo "FAIL: symlink was not used, got [$got]"
	failed=1
fi

rm -f "$cluster/vmware.conf" "$repo/vmware.conf"
if (cd "$cluster" && aba_hv_conf vmware.conf); then
	echo "FAIL: resolved a missing file"
	failed=1
else
	echo "PASS: missing cluster and repo file is not resolved"
fi

got=$(cd "$cluster" && aba_hv_conf kvm.conf)
if [ "$got" = "$repo/kvm.conf" ]; then
	echo "PASS: kvm uses the repo file"
else
	echo "FAIL: expected repo kvm.conf, got [$got]"
	failed=1
fi

if grep -n 'ln -s ../vmware.conf' scripts/include_all.sh scripts/aba.sh; then
	echo "FAIL: vmware.conf is still linked into the cluster dir"
	failed=1
else
	echo "PASS: vmware.conf is not linked into the cluster dir"
fi

if grep -n 'ln -s $(ABA_ROOT)/kvm.conf' templates/Makefile.cluster; then
	echo "FAIL: kvm.conf is still linked into the cluster dir"
	failed=1
else
	echo "PASS: kvm.conf is not linked into the cluster dir"
fi

echo
if [ "$failed" -eq 0 ]; then
	echo "ALL TESTS PASSED"
	exit 0
fi
echo "SOME TESTS FAILED"
exit 1
