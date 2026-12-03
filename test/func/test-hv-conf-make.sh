#!/bin/bash
# Make depends on the cluster hypervisor file when that file exists, and on
# the repo file otherwise. make vmw still names the repo file, because that
# target writes the default.

cd "$(dirname "$0")/../.."

failed=0
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

repo="$tmp/repo"
cluster="$repo/cluster"
mkdir -p "$cluster" "$repo/scripts"
cp templates/Makefile.cluster "$cluster/Makefile"

rule() {
	local target="$1" out
	out="$tmp/make.out"
	make -C "$cluster" -n -p "$target" >"$out" 2>"$tmp/make.err" || true
	awk -v t="$target:" 'index($0, t) == 1 { print; exit }' "$out"
}

expect_rule() {
	local name="$1" target="$2" want="$3" got
	got=$(rule "$target")
	if [ "$got" = "$want" ]; then
		echo "PASS: $name"
	else
		echo "FAIL: $name"
		echo "  want: $want"
		echo "  got:  $got"
		failed=1
	fi
}

printf 'platform=vmw\n' > "$repo/aba.conf"
expect_rule "vmware install uses the repo file" install-config.yaml \
	"install-config.yaml: $repo/vmware.conf cluster.conf mirror.conf .infra-dns | .cli"
expect_rule "remove-cdrom uses the repo file" remove-cdrom \
	"remove-cdrom: $repo/vmware.conf"
if [ -e "$repo/vmware.conf" ]; then
	echo "FAIL: make -n created the repo vmware.conf"
	failed=1
else
	echo "PASS: make -n did not create the repo file"
fi

printf 'GOVC_URL=https://local.example\n' > "$cluster/vmware.conf"
expect_rule "vmware install uses the cluster file" install-config.yaml \
	"install-config.yaml: vmware.conf cluster.conf mirror.conf .infra-dns | .cli"
expect_rule "remove-cdrom uses the cluster file" remove-cdrom \
	"remove-cdrom: vmware.conf"
expect_rule "vmw still writes the repo file" vmw \
	"vmw: $repo/vmware.conf"

rm -f "$cluster/vmware.conf"
printf 'GOVC_URL=https://repo.example\n' > "$repo/vmware.conf"
ln -s ../vmware.conf "$cluster/vmware.conf"
expect_rule "an existing symlink is the cluster file" remove-cdrom \
	"remove-cdrom: vmware.conf"

printf 'platform=kvm\n' > "$repo/aba.conf"
rm -f "$cluster/kvm.conf"
expect_rule "kvm install uses the repo file" install-config.yaml \
	"install-config.yaml: $repo/kvm.conf cluster.conf mirror.conf .infra-dns | .cli"
printf 'LIBVIRT_URI=qemu+ssh://local/system\n' > "$cluster/kvm.conf"
expect_rule "kvm install uses the cluster file" install-config.yaml \
	"install-config.yaml: kvm.conf cluster.conf mirror.conf .infra-dns | .cli"
expect_rule "kvm still writes the repo file" kvm \
	"kvm: $repo/kvm.conf"

echo
if [ "$failed" -eq 0 ]; then
	echo "ALL TESTS PASSED"
	exit 0
fi
echo "SOME TESTS FAILED"
exit 1
