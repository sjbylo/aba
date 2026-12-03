#!/bin/bash
# Init does not create convenience links to scripts, templates, cli, aba.conf,
# or .index. A cluster's mirror link is the image source and stays.

cd "$(dirname "$0")/../.."

echo "Test: init does not create convenience symlinks"
echo ""

failed=0

if grep -E 'ln -f?s? .*(SCRIPTS|TEMPLATES)|ln -fs \$\(ABA_ROOT\)/(cli|aba\.conf|\.index)' \
	templates/Makefile.mirror templates/Makefile.cluster cli/Makefile; then
	echo "✗ FAIL: init still creates a convenience link"
	failed=1
else
	echo "✓ PASS: mirror, cluster, and cli init do not link scripts, templates, cli, aba.conf, or .index"
fi

if grep -q 'ln -sfn \$(ABA_ROOT)/\$$_is mirror' templates/Makefile.cluster; then
	echo "✓ PASS: cluster init still links mirror to the image source"
else
	echo "✗ FAIL: cluster init no longer links the image source"
	failed=1
fi

if grep -n 'ln -s ../vmware.conf' scripts/include_all.sh scripts/aba.sh \
	|| grep -n 'ln -s $(ABA_ROOT)/kvm.conf' templates/Makefile.cluster; then
	echo "✗ FAIL: vmware.conf or kvm.conf is still linked into the cluster dir"
	failed=1
else
	echo "✓ PASS: vmware.conf and kvm.conf are resolved, not linked"
fi

echo ""
if [ $failed -eq 0 ]; then
	echo "✓ ALL TESTS PASSED"
	exit 0
else
	echo "✗ SOME TESTS FAILED"
	exit 1
fi
