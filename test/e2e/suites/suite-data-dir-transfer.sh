#!/usr/bin/env bash
# =============================================================================
# Suite: Data-directory transfer (OMR)
# =============================================================================
# README "Data-Directory Transfer Workflow".
#
# OMR, on a host that can run it: scenario A with a platform sync, then
# start the connected registry, then scenario B (stop the disconnected
# registry, replace the data directory, start it). The release image must
# still be in the registry. This suite does not install a cluster, so it
# does not run day2.
#
# Docker and Quay: the same copy and replace, with no image sync. The
# installers travel in the light bundle.
# =============================================================================

set -u

_SUITE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$_SUITE_DIR/../lib/framework.sh"
source "$_SUITE_DIR/../lib/config-helpers.sh"
source "$_SUITE_DIR/../lib/suite-helpers.sh"

CON_HOST="con${POOL_NUM}.${VM_BASE_DOMAIN}"
DIS_HOST="dis${POOL_NUM}.${VM_BASE_DOMAIN}"
INTERNAL_BASTION="$(pool_internal_bastion)"

_MIRROR_NAME="e2e-ddt"
_PORT=5445

# vendor, port, data-dir name, mirror dir, directory the vendor creates inside it.
# No image sync. OMR above is the run that proves images survive the copy.
_ddt_copy_vendor() {
	local vendor="$1" port="$2" data="$3" mirror="$4" root="$5"

	e2e_run "Create mirror dir $mirror" "aba mirror --name $mirror"
	e2e_add_to_mirror_cleanup "$PWD/$mirror"
	e2e_run "Remove leftover $data" "sudo rm -rf ~/$data"

	e2e_run -r 2 30 "Install $vendor" \
		"aba -d $mirror install --vendor $vendor --reg-port $port -H $CON_HOST --data-dir ~/$data -y"
	e2e_run "Stop $vendor before the copy" \
		"aba -d $mirror stop"
	e2e_run "Port $port is closed" \
		"! ss -tlnp 2>/dev/null | grep -q ':${port} '"

	e2e_run_remote "Create mirror dir $mirror on disN" \
		"cd ~/aba && aba mirror --name $mirror"
	e2e_add_to_mirror_cleanup "$PWD/$mirror" remote
	e2e_run_remote "Remove leftover $data on disN" "sudo rm -rf ~/$data"
	e2e_run "Copy the $vendor data directory" \
		"set -o pipefail; tar -C \$HOME -cf - $data | ssh ${INTERNAL_BASTION} 'tar -C ~ -xf -'"
	e2e_run_remote "Copied $vendor data is present" \
		"test -d ~/$data/$root"

	e2e_run_remote -r 2 30 "Install $vendor on the transferred data" \
		"cd ~/aba && aba -d $mirror install --vendor $vendor --reg-port $port -H $DIS_HOST --data-dir ~/$data -y"
	e2e_run_remote "Verify disconnected $vendor registry" \
		"cd ~/aba && aba -d $mirror verify"

	e2e_run "Start the connected $vendor registry after the copy" \
		"aba -d $mirror start"
	e2e_run "Port $port is open after start" \
		"ss -tlnp 2>/dev/null | grep -q ':${port} '"

	# Scenario B. day2 needs a cluster, and this suite does not install one.
	e2e_run_remote "Stop the disconnected $vendor registry" \
		"cd ~/aba && aba -d $mirror stop"
	e2e_run "Stop the connected $vendor registry before the replace" \
		"aba -d $mirror stop"
	e2e_run "Mark the $vendor data dir" \
		"touch ~/$data/SCENARIO-B"
	e2e_run_remote "Remove the disconnected $vendor data dir" \
		"sudo rm -rf ~/$data"
	e2e_run "Copy the $vendor data directory again" \
		"set -o pipefail; tar -C \$HOME -cf - $data | ssh ${INTERNAL_BASTION} 'tar -C ~ -xf -'"
	e2e_run_remote "Replaced $vendor data has the marker" \
		"test -f ~/$data/SCENARIO-B"
	e2e_run_remote "Start the disconnected $vendor registry" \
		"cd ~/aba && aba -d $mirror start"
	e2e_run_remote "Verify $vendor after the replace" \
		"cd ~/aba && aba -d $mirror verify"
	e2e_run "Start the connected $vendor registry again" \
		"aba -d $mirror start"
}

e2e_setup

plan_tests \
	"Setup: install aba and configure" \
	"Connected: install OMR and sync" \
	"Transfer: bundle, data dir, and cluster-resources" \
	"Disconnected: install OMR on the copied data" \
	"Docker: copy the data directory and replace it" \
	"Quay: copy the data directory and replace it" \
	"Cleanup: uninstall both registries"

suite_begin "data-dir-transfer"

preflight_ssh

# ============================================================================
# Setup
# ============================================================================
test_begin "Setup: install aba and configure"

e2e_install_aba

suite_configure_aba
suite_verify_aba_conf

# Platform images are enough to prove the data directory survived the copy.
e2e_run "Mirror platform images only" \
	"sed -i 's/^op_sets=.*/op_sets=/' aba.conf; sed -i 's/^ops=.*/ops=/' aba.conf"

e2e_run "Remove leftover data from a previous run" "rm -rf ~/e2e-ddt-data"

e2e_run "Create mirror dir" "aba mirror --name $_MIRROR_NAME"
e2e_add_to_mirror_cleanup "$PWD/$_MIRROR_NAME"

test_end

# ============================================================================
# Connected: populate OMR, then stop so the copy is consistent
# ============================================================================
test_begin "Connected: install OMR and sync"

if ! e2e_omr_supported; then
	e2e_assert_omr_refused "OMR 3 refuses this host" \
		"aba -d $_MIRROR_NAME install --vendor omr --reg-port $_PORT -H $CON_HOST --data-dir ~/e2e-ddt-data -y"
	# The install did not pull. The bundle still has to carry every installer,
	# because the disconnected host may be a different RHEL.
	e2e_run "Download every registry installer" "make -sC mirror download-registries"
	e2e_run "Quay installer is on disk" "ls mirror/quay/mirror-registry-*.tar.gz >/dev/null"
	e2e_run "Docker installer is on disk" "test -s mirror/docker/docker-reg-image.tgz"
	e2e_run "OMR installer is on disk" "test -s mirror/omr/omr-image.tgz"
	test_end
else

e2e_run -r 2 30 "Install OMR" \
	"aba -d $_MIRROR_NAME install --vendor omr --reg-port $_PORT -H $CON_HOST --data-dir ~/e2e-ddt-data -y"

e2e_run -r 2 60 "Sync platform images" \
	"aba -d $_MIRROR_NAME sync --retry"

e2e_run "Verify connected registry" \
	"aba -d $_MIRROR_NAME verify"

e2e_run "Release image is in the connected registry" \
	"cd $_MIRROR_NAME && ABA_ROOT=\$HOME/aba source ../scripts/include_all.sh && source <(normalize-aba-conf) && source <(normalize-mirror-conf) && export regcreds_dir=\$HOME/.aba/mirror/$_MIRROR_NAME && check_release_image"

e2e_run "cluster-resources were written" \
	"find $_MIRROR_NAME/data/working-dir/cluster-resources -type f | grep -q ."

e2e_run "OMR installer image is on disk" \
	"test -s mirror/omr/omr-image.tgz && test -x mirror/omr/mirror-registry"

e2e_run "Stop OMR before the copy" \
	"aba -d $_MIRROR_NAME stop"

e2e_run "Port $_PORT is closed" \
	"! ss -tlnp 2>/dev/null | grep -q ':${_PORT} '"

test_end
fi

# ============================================================================
# Light bundle, then the two directories the bundle does not carry
# ============================================================================
test_begin "Transfer: bundle, data dir, and cluster-resources"

if ! e2e_omr_supported; then
	e2e_run_remote "Remove a previous tree on disN" \
		"if [ -s \$HOME/.aba/mirror/$_MIRROR_NAME/state.sh ]; then cd ~/aba && aba -y -d $_MIRROR_NAME uninstall --delete-data; fi; if [ -L ~/aba ]; then rm -rf ~/aba/* ~/aba/.??*; else rm -rf ~/aba; fi; rm -rf ~/e2e-ddt-data"
	e2e_run "Send a light bundle to disN" \
		"set -o pipefail; make -s tarrepo out=- | ssh ${INTERNAL_BASTION} 'if [ -L ~/aba ]; then rm -rf ~/aba/* ~/aba/.??*; else rm -rf ~/aba; fi && tar xf - -C ~'"
	e2e_run_remote "Bundle marker is present" "test -f ~/aba/.bundle"
	e2e_run_remote "Quay installer arrived in the bundle" "ls ~/aba/mirror/quay/mirror-registry-*.tar.gz >/dev/null"
	e2e_run_remote "Docker installer arrived in the bundle" "test -s ~/aba/mirror/docker/docker-reg-image.tgz"
	e2e_run_remote "OMR installer arrived in the bundle" "test -s ~/aba/mirror/omr/omr-image.tgz"
	# The refusal runs aba on disN. A light bundle does not put aba on PATH
	# and does not carry the mirror directory.
	e2e_run_remote "Install aba on disN" "cd ~/aba && ./install"
	e2e_run_remote "Create the mirror dir" \
		"cd ~/aba && aba mirror --name $_MIRROR_NAME"
	test_end
else

e2e_run_remote "Remove a previous tree on disN" \
	"if [ -d ~/aba/$_MIRROR_NAME ]; then cd ~/aba && aba -y -d $_MIRROR_NAME uninstall --delete-data; fi; if [ -L ~/aba ]; then rm -rf ~/aba/* ~/aba/.??*; else rm -rf ~/aba; fi; rm -rf ~/e2e-ddt-data"

# tarrepo stdout is the archive. cli-download and backup messages go to stderr.
e2e_run "Download every registry installer" "make -sC mirror download-registries"
e2e_run "Send a light bundle to disN" \
	"set -o pipefail; make -s tarrepo out=- | ssh ${INTERNAL_BASTION} 'if [ -L ~/aba ]; then rm -rf ~/aba/* ~/aba/.??*; else rm -rf ~/aba; fi && tar xf - -C ~'"

e2e_run_remote "Bundle marker is present" "test -f ~/aba/.bundle"

e2e_run_remote "Install aba on disN" "cd ~/aba && ./install"

e2e_run_remote "Create the mirror dir" \
	"cd ~/aba && aba mirror --name $_MIRROR_NAME"

e2e_run_remote "OMR installer arrived in the bundle" \
	"test -s ~/aba/mirror/omr/omr-image.tgz && test -x ~/aba/mirror/omr/mirror-registry"

e2e_run "Copy the registry data directory" \
	"set -o pipefail; tar -C \$HOME -cf - e2e-ddt-data | ssh ${INTERNAL_BASTION} 'tar -C ~ -xf -'"

e2e_run_remote "Copied data still has the OMR login" \
	"test -s ~/e2e-ddt-data/omr/auth/admin-password"

e2e_run "Copy cluster-resources" \
	"set -o pipefail; ssh ${INTERNAL_BASTION} 'mkdir -p ~/aba/$_MIRROR_NAME/data/working-dir' && tar -C \$HOME/aba/$_MIRROR_NAME/data/working-dir -cf - cluster-resources | ssh ${INTERNAL_BASTION} 'tar -C ~/aba/$_MIRROR_NAME/data/working-dir -xf -'"

e2e_run_remote "cluster-resources arrived" \
	"find ~/aba/$_MIRROR_NAME/data/working-dir/cluster-resources -type f | grep -q ."

e2e_run "Start the connected registry after the copy" \
	"aba -d $_MIRROR_NAME start"

e2e_run "Port $_PORT is open after start" \
	"ss -tlnp 2>/dev/null | grep -q ':${_PORT} '"

test_end
fi

# ============================================================================
# Disconnected: install OMR against the copied data
# ============================================================================
test_begin "Disconnected: install OMR on the copied data"

if ! e2e_omr_supported "steve@$DIS_HOST"; then
	e2e_assert_omr_refused_remote "OMR 3 refuses this host" \
		"cd ~/aba && aba -d $_MIRROR_NAME install --vendor omr --reg-port $_PORT -H $DIS_HOST --data-dir ~/e2e-ddt-data -y"
	test_end
else

e2e_add_to_mirror_cleanup "$PWD/$_MIRROR_NAME" remote

e2e_run_remote -r 2 30 "Install OMR on the transferred data" \
	"cd ~/aba && aba -d $_MIRROR_NAME install --vendor omr --reg-port $_PORT -H $DIS_HOST --data-dir ~/e2e-ddt-data -y"

e2e_run_remote "Verify disconnected registry" \
	"cd ~/aba && aba -d $_MIRROR_NAME verify"

e2e_run_remote "Release image survived the transfer" \
	"cd ~/aba/$_MIRROR_NAME && export ABA_ROOT=\$HOME/aba && source ../scripts/include_all.sh && source <(normalize-aba-conf) && source <(normalize-mirror-conf) && export regcreds_dir=\$HOME/.aba/mirror/$_MIRROR_NAME && check_release_image"

# Scenario B. The connected registry was started after the first copy.
# Stop both, replace the data directory, and start the disconnected one.
e2e_run_remote "Stop the disconnected registry" \
	"cd ~/aba && aba -d $_MIRROR_NAME stop"
e2e_run "Stop the connected registry before the replace" \
	"aba -d $_MIRROR_NAME stop"
e2e_run "Mark the data dir for the replace" \
	"touch ~/e2e-ddt-data/SCENARIO-B"
e2e_run_remote "Remove the disconnected data dir" \
	"sudo rm -rf ~/e2e-ddt-data"
e2e_run "Copy the data directory again" \
	"set -o pipefail; tar -C \$HOME -cf - e2e-ddt-data | ssh ${INTERNAL_BASTION} 'tar -C ~ -xf -'"
e2e_run_remote "Replaced data has the marker" \
	"test -f ~/e2e-ddt-data/SCENARIO-B"
e2e_run "Copy cluster-resources again" \
	"set -o pipefail; ssh ${INTERNAL_BASTION} 'mkdir -p ~/aba/$_MIRROR_NAME/data/working-dir' && tar -C \$HOME/aba/$_MIRROR_NAME/data/working-dir -cf - cluster-resources | ssh ${INTERNAL_BASTION} 'tar -C ~/aba/$_MIRROR_NAME/data/working-dir -xf -'"
e2e_run_remote "Start the disconnected registry" \
	"cd ~/aba && aba -d $_MIRROR_NAME start"
e2e_run_remote "Verify disconnected registry after the replace" \
	"cd ~/aba && aba -d $_MIRROR_NAME verify"
e2e_run_remote "Release image survived the replace" \
	"cd ~/aba/$_MIRROR_NAME && export ABA_ROOT=\$HOME/aba && source ../scripts/include_all.sh && source <(normalize-aba-conf) && source <(normalize-mirror-conf) && export regcreds_dir=\$HOME/.aba/mirror/$_MIRROR_NAME && check_release_image"
e2e_run "Start the connected registry again" \
	"aba -d $_MIRROR_NAME start"

test_end
fi

# ============================================================================
# Docker and Quay: copy the data directory. No platform sync.
# ============================================================================
test_begin "Docker: copy the data directory and replace it"
_ddt_copy_vendor docker 5446 e2e-ddt-docker e2e-ddt-docker docker-reg
test_end

test_begin "Quay: copy the data directory and replace it"
_ddt_copy_vendor quay 5447 e2e-ddt-quay e2e-ddt-quay quay-install
test_end

# ============================================================================
# Cleanup
# ============================================================================
test_begin "Cleanup: uninstall both registries"

e2e_run "Uninstall the connected registries" \
	"for _m in $_MIRROR_NAME e2e-ddt-docker e2e-ddt-quay; do
		if [ -s \$HOME/.aba/mirror/\$_m/state.sh ]; then aba -y -d \$_m uninstall --delete-data; fi
		e2e_remove_from_mirror_cleanup \"\$PWD/\$_m\"
		rm -rf \$_m
	done
	rm -rf ~/e2e-ddt-data ~/e2e-ddt-docker ~/e2e-ddt-quay"

e2e_run_remote "Uninstall the disconnected registries" \
	"cd ~/aba && for _m in $_MIRROR_NAME e2e-ddt-docker e2e-ddt-quay; do
		if [ -s \$HOME/.aba/mirror/\$_m/state.sh ]; then aba -y -d \$_m uninstall --delete-data; fi
		rm -rf ~/aba/\$_m
	done
	rm -rf ~/e2e-ddt-data ~/e2e-ddt-docker ~/e2e-ddt-quay"

e2e_remove_from_mirror_cleanup "$PWD/$_MIRROR_NAME" remote
e2e_remove_from_mirror_cleanup "$PWD/e2e-ddt-docker" remote
e2e_remove_from_mirror_cleanup "$PWD/e2e-ddt-quay" remote

test_end

suite_end
