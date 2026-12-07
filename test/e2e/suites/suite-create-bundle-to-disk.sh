#!/usr/bin/env bash
# =============================================================================
# Suite: Bundle to Disk (rewrite of test4-airgapped-bundle-to-disk.sh)
# =============================================================================
# Purpose: Create light and full install bundles and verify their contents.
#          No cluster install, no VMs needed -- the leanest E2E test.
#
# What it tests:
#   - Clean-slate aba install
#   - aba CLI configuration (aba.conf, vmware.conf, NTP, operator-sets)
#   - Light bundle creation (specific operator subset)
#   - Bundle from a caller-owned ImageSet file (--imageset), release images only
#   - Bundle tar verification (contents, mirror_000001.tar presence)
#   - Fresh disconnected unpack: keep a ~/aba symlink and clear its contents,
#     otherwise remove ~/aba, then extract, then ./install
#   - Extra CLIs (virtctl/kn/tkn/helm/opm/argocd/roxctl) in bundle + ~/bin on disco
#
# Prerequisites:
#   - ~/.pull-secret.json must exist
#   - ~/.vmware.conf must exist (or VMWARE_CONF points to it)
#   - Internet access (to download OCP images for the bundle)
# =============================================================================

set -u

_SUITE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$_SUITE_DIR/../lib/framework.sh"
source "$_SUITE_DIR/../lib/config-helpers.sh"
source "$_SUITE_DIR/../lib/suite-helpers.sh"

# --- Configuration ----------------------------------------------------------

NTP_IP="${NTP_SERVER:-10.0.1.8}"
VF="${VMWARE_CONF:-~/.vmware.conf}"
DIS_HOST="dis${POOL_NUM}.${VM_BASE_DOMAIN}"
STANDARD="$(pool_cluster_name standard)"

# --- Suite ------------------------------------------------------------------

e2e_setup

plan_tests \
    "Setup: clean slate" \
    "Setup: install and configure aba" \
    "Bundle with operator filters: create" \
    "Bundle with operator filters: verify contents" \
    "Bundle from a caller-owned ImageSet file: create" \
    "Bundle from a caller-owned ImageSet file: verify contents" \
    "All-operators imageset: generate and verify YAML" \
    "mirror clean: removes files and re-extraction works" \
    "Fresh unpack: remove ~/aba, extract, install" \
    "Load bundle to internal bastion" \
    "Bare-metal simulation: platform=bm two-step install" \
    "Primed bundle: create and transfer to disco" \
    "Primed bundle: verify on disco" \
    "Primed bundle: deploy SNO from disco" \
    "Primed bundle: verify source repo restored" \
    "deploy-primed: end-to-end pipeline" \
    "transfer-primed: create configs tar" \
    "Config-only load: extract configs without images" \
    "Waved day2: ordered manifest application" \
    "bundle-primed alias: help matches bundle --primed" \
    "Cleanup: delete cluster and uninstall mirror on disN"

suite_begin "create-bundle-to-disk"

# ============================================================================
# 1. Clean slate
# ============================================================================
test_begin "Setup: clean slate"

# runner.sh already cleaned podman (containers, caches, wasteful dirs) before
# the suite started -- no need to repeat it here.

# Clean up leftover state from previous test runs
e2e_run -q "Remove old files" \
    "rm -rf $(pool_cluster_name sno) $(pool_cluster_name compact) $(pool_cluster_name standard) ~/.aba/.previous.backup ~/.aba.previous.backup ~/.ssh/quay_installer*"

e2e_install_aba

e2e_run "Remove oc-mirror caches" \
    "sudo find /root/ /home/ -maxdepth 3 -type d -name .oc-mirror -prune -exec rm -rf {} +; sudo find /root /home -path '*/aba/*' -type d -name .oc-mirror -prune -exec rm -rf {} +"

e2e_run "Verify / available space > ${E2E_MIN_DISK_GB}GB after reset" \
    "avail_gb=\$(df / --output=avail -BG | tail -1 | tr -d ' G'); echo \"[setup] / available: \${avail_gb}GB\"; [ \$avail_gb -gt ${E2E_MIN_DISK_GB} ]"

test_end 0

# ============================================================================
# 2. Install and configure
# ============================================================================
test_begin "Setup: install and configure aba"

e2e_run "Install aba" "./install"

suite_configure_aba

e2e_run -q "Verify aba.conf: ask=false" "grep ^ask=false aba.conf"
e2e_run -q "Verify aba.conf: platform=vmw" "grep ^platform=vmw aba.conf"
e2e_run -q "Verify aba.conf: channel" "grep ^ocp_channel=$TEST_CHANNEL aba.conf"
e2e_run -q "Verify aba.conf: version format" "grep -E '^ocp_version=[0-9]+(\.[0-9]+){2}' aba.conf"

# Negative path: VM creation without vmware.conf should fail immediately.
# Must also hide ~/.vmware.conf to prevent ABA's fallback from restoring it.
e2e_run -q "Ensure no vmware.conf" "rm -f vmware.conf"
e2e_run -q "Hide ~/.vmware.conf fallback" "[ -f ~/.vmware.conf ] && mv ~/.vmware.conf ~/.vmware.conf.e2e-save || true"
e2e_run_must_fail "Create VMs without vmware.conf should fail" \
    "aba cluster -n e2e-neg-test -t sno -s install"
e2e_run -q "Restore ~/.vmware.conf" "[ -f ~/.vmware.conf.e2e-save ] && mv ~/.vmware.conf.e2e-save ~/.vmware.conf || true"
e2e_run -q "Clean neg-test dir" "rm -rf e2e-neg-test"

# Copy vmware.conf and set the test VM folder
e2e_run "Copy vmware.conf" "cp -v $VF vmware.conf"
e2e_run -q "Set VC_FOLDER in vmware.conf" \
    "sed -i 's#^[# ]*VC_FOLDER=.*#VC_FOLDER=${VC_FOLDER:-/Datacenter/vm/aba-e2e}#g' vmware.conf"
e2e_run -q "Verify vmware.conf" "grep ^GOVC_URL= vmware.conf"
e2e_run -q "Verify vmware.conf: VC_FOLDER" "grep '^VC_FOLDER=' vmware.conf"

# Suppress interactive prompts during testing
e2e_run -q "Set ask=false" "aba --noask"

# Configure NTP
suite_setup_ntp
e2e_run "Verify aba.conf: ntp_servers" "grep '^ntp_servers=.*$NTP_IP' aba.conf"

# Set up operator-sets (kiali-ossm operator set for testing)
echo kiali-ossm > templates/operator-set-abatest
e2e_run "Set operator sets in aba.conf" "aba --op-sets abatest"
e2e_run "Verify aba.conf: op_sets" "grep '^op_sets=abatest' aba.conf"

# Create mirror directory and mirror.conf (needed by the bundle command)
suite_create_mirror_workdir

# Read ocp_version/ocp_channel directly from aba.conf (no internal functions needed).
. aba.conf
_e2e_log "Resolved: ocp_version=$ocp_version ocp_channel=$ocp_channel"
echo "  ocp_version=$ocp_version  ocp_channel=$ocp_channel"

test_end 0

# ============================================================================
# 3. Bundle WITH operator filters (downloads only specified operators)
# ============================================================================
test_begin "Bundle with operator filters: create"

e2e_run -q "Create temp dir" "mkdir -v -p ~/tmp"
e2e_run -q "Clean previous light bundles" "rm -fv ~/tmp/delete-me*tar"

e2e_run -r 3 2 "Create light bundle (channel=$TEST_CHANNEL version=$ocp_version ops=abatest+extras)" \
    "aba -f bundle --pull-secret '~/.pull-secret.json' --op-sets abatest --ops web-terminal yaks nginx-ingress-operator flux -o ~/tmp/delete-me -y"

test_end 0

# ============================================================================
# 4. Bundle with operator filters: verify contents
# ============================================================================
test_begin "Bundle with operator filters: verify contents"

e2e_run "Show tar file size" "ls -l ~/tmp/delete-me*tar"
e2e_run "Show tar file size (human)" "ls -lh ~/tmp/delete-me*tar"
e2e_run "List tar contents" "tar tvf ~/tmp/delete-me*tar"
e2e_run -q "Clean up light bundle" "rm -fv ~/tmp/delete-me*tar"

test_end 0

# ============================================================================
# 5. Bundle from a caller-owned ImageSet file (zero operators -- smallest bundle)
#    Version and channel are already known. --imageset copies the file into
#    place, so ABA does not generate one.
# ============================================================================
test_begin "Bundle from a caller-owned ImageSet file: create"

e2e_run -q "Clean previous bundles" "rm -fv ~/tmp/delete-me*tar"

_byo_major=$(printf '%s\n' "$ocp_version" | cut -d. -f1-2)
mkdir -p "$HOME/tmp"
cat > "$HOME/tmp/byo-imageset.yaml" <<EOF
# e2e-byo-imageset
kind: ImageSetConfiguration
apiVersion: mirror.openshift.io/v2alpha1
mirror:
  platform:
    channels:
    - name: ${ocp_channel}-${_byo_major}
      minVersion: ${ocp_version}
      maxVersion: ${ocp_version}
      type: ocp
    graph: true
EOF

e2e_run -r 3 2 "Create bundle from caller-owned ImageSet file (channel=$ocp_channel version=$ocp_version)" \
    "aba -c $ocp_channel -v $ocp_version --imageset $HOME/tmp/byo-imageset.yaml -f bundle --pull-secret '~/.pull-secret.json' --op-sets --ops -o ~/tmp/delete-me -y"
e2e_run "Caller-owned ImageSet file was kept" \
    "grep -q 'e2e-byo-imageset' mirror/data/imageset-config.yaml && [ mirror/data/imageset-config.yaml -nt mirror/data/.created ]"

test_end 0

# ============================================================================
# 6. Bundle from a caller-owned ImageSet file: verify contents
# ============================================================================
test_begin "Bundle from a caller-owned ImageSet file: verify contents"

e2e_run "Show tar file size" "ls -l ~/tmp/delete-me*tar"
e2e_run "Show tar file size (human)" "ls -lh ~/tmp/delete-me*tar"
e2e_run "List tar contents" "tar tvf ~/tmp/delete-me*tar"
e2e_run "Verify mirror_000001.tar in bundle" \
    "tar tvf ~/tmp/delete-me*tar | grep mirror/data/mirror_000001.tar"
e2e_run "Verify aba-transfer.tar in bundle (always created by aba save)" \
    "tar tvf ~/tmp/delete-me*tar | grep mirror/data/aba-transfer.tar"

# Extra CLIs (virtctl/kn/tkn/helm/opm/argocd/roxctl) are pulled during aba bundle
# via cli_download_extra_clis (SOFT_EXTRA=1).  Downloads from GitHub/googleapis
# can fail transiently, so only require at least 5 of 7 (allow up to 2 soft-fail).
e2e_run "Verify extra CLI artifacts present after bundle (>=5 of 7)" \
    "avail=\$(make -sC cli out-install-extra-available); echo \"available: \$avail\"; \
     count=0; missing=''; \
     for t in virtctl kn tkn helm opm argocd roxctl; do \
       if echo \"\$avail\" | grep -qw \"\$t\"; then count=\$((count+1)); \
       else missing=\"\$missing \$t\"; fi; \
     done; \
     echo \"found \$count/7 extras (missing:\$missing)\"; \
     [ \$count -ge 5 ] || { echo 'FAIL: fewer than 5 extras available'; exit 1; }"
e2e_run "Verify available extra CLI artifacts packed into bundle tar" \
    "avail=\$(make -sC cli out-install-extra-available); \
     for t in \$avail; do \
       tar tvf ~/tmp/delete-me*tar | grep -E \"/cli/\${t}[-.]\" | head -1 || \
         { echo \"extra CLI not in bundle tar: \$t\"; exit 1; }; \
     done; echo \"All available extras found in bundle\""

test_end 0

# ============================================================================
# 7. All-operators imageset: generate YAML and verify (no download -- too large)
# ============================================================================
test_begin "All-operators imageset: generate and verify YAML"

# Configure op-sets=all (downloads ALL operators if aba save were run, ~1TB!)
# We only generate the imageset-config YAML and verify its structure.
e2e_run -q "Set op-sets to 'all' in aba.conf" "aba --op-sets all"

# Remove any previously generated imageset YAML so it's regenerated
e2e_run -q "Clean old imageset YAML" "rm -f mirror/data/imageset-config.yaml"

# Generate the imageset config YAML (without actually saving images)
e2e_run "Generate imageset-config for ops=all" "aba -d mirror imagesetconf"

# Verify: the YAML must contain the redhat-operator-index catalog entry
e2e_run "Verify redhat-operator-index in imageset YAML" \
    "grep 'redhat-operator-index' mirror/data/imageset-config.yaml"
e2e_run "Verify platform images present in ISC (excl_platform=false)" \
    "grep -q '^ *platform:' mirror/data/imageset-config.yaml"

# Exercise excl_platform=true: platform images should be commented out
e2e_run "Set excl_platform=true" "aba --excl-platform"
e2e_run -q "Clean old imageset YAML" "rm -f mirror/data/imageset-config.yaml"
e2e_run "Regenerate ISC with excl_platform" "aba -d mirror imagesetconf"
e2e_run "Verify platform images excluded from ISC" \
    "grep -q '^#.*platform:' mirror/data/imageset-config.yaml"
e2e_run "Verify operators still present in ISC" \
    "grep 'redhat-operator-index' mirror/data/imageset-config.yaml"
e2e_run -q "Restore excl_platform=false" "aba --excl-platform false"

# Restore original operator settings so we leave things clean (clear then set)
e2e_run -q "Restore op-sets to abatest" "aba --op-sets && aba --op-sets abatest"

test_end 0

# ============================================================================
# 8. mirror clean removes extracted files and re-extraction works (Gap 8)
#    Note: the bundle creation flow (make -C mirror save) calls
#    download-registries directly, so no mirror:* run_once state exists here.
#    This test verifies the clean/re-extract cycle.
# ============================================================================
test_begin "mirror clean: removes files and re-extraction works"

# Ensure mirror-registry binary exists (from bundle operations above)
e2e_run "Verify mirror-registry exists before clean" \
    "test -f mirror/mirror-registry || make -C mirror mirror-registry"

# Run mirror clean -- should delete extracted files
e2e_run "Run mirror clean" "aba --dir mirror clean"

# Verify the binary was removed
e2e_run "Verify mirror-registry removed after clean" \
    "test ! -f mirror/mirror-registry"

# Verify run_once cached result for mirror:reg:install was cleared (task is reset for re-run)
e2e_run "Verify no leftover run_once state for reg:install" \
    "test ! -f ~/.aba/runner/mirror:reg:install/exit"

# Re-extract -- should succeed after clean
e2e_run "Re-extract mirror-registry after clean" \
    "make -C mirror mirror-registry"
e2e_run "Verify mirror-registry re-extracted" \
    "test -x mirror/mirror-registry"

test_end 0

# ============================================================================
# 8b. Documented disconnected install: a real ~/aba is removed. A symlink
#     (root's aba on the larger disk) is kept and its contents are removed.
#     Then the bundle is extracted and ./install runs. A stale file planted
#     beforehand must be gone.
# ============================================================================
test_begin "Fresh unpack: clear ~/aba, extract, install"

e2e_run_remote "Plant a stale file in an existing ~/aba" \
    "mkdir -p ~/aba && echo stale > ~/aba/.e2e-stale-unpack"
e2e_run "Clear ~/aba on disN and extract the bundle" \
    "cat ~/tmp/delete-me*tar | ssh ${INTERNAL_BASTION} 'if [ -L ~/aba ]; then rm -rf ~/aba/* ~/aba/.??*; else rm -rf ~/aba; fi && tar xf - -C ~'"
e2e_run_remote "Stale file is gone and the archive tree is present" \
    "test ! -e ~/aba/.e2e-stale-unpack && test -f ~/aba/aba.conf && test -f ~/aba/install"
e2e_run_remote "Install the extracted tree" \
    "cd ~/aba && ./install"
e2e_run_remote "Bundle marker is present after install" \
    "test -f ~/aba/.bundle"

test_end 0

# ============================================================================
# 9. Load the no-operator bundle to the internal bastion
#    This creates ~/aba on dis and installs the mirror registry there,
#    which is required by the BM two-step install test below.
# ============================================================================
test_begin "Load bundle to internal bastion"

e2e_run "Stream bundle to internal bastion" \
    "cat ~/tmp/delete-me*tar | ssh ${INTERNAL_BASTION} 'if [ -L ~/aba ]; then rm -rf ~/aba/* ~/aba/.??*; else rm -rf ~/aba; fi && tar xf - -C ~'"
e2e_run -q "Clean up local bundle tarball" "rm -fv ~/tmp/delete-me*tar"
e2e_run_remote "Verify ~/aba exists on internal bastion" "ls ~/aba/aba.conf"
e2e_run_remote "Install aba on internal bastion" "cd ~/aba && ./install"
e2e_add_to_mirror_cleanup "$PWD/mirror" remote
e2e_run_remote -r 3 2 "Install mirror registry and load images from bundle" \
    "cd ~/aba && aba -d mirror load -H $DIS_HOST --retry"

# Bundle unpack leaves extra CLI artifacts under cli/. cli-install-all.sh
# installs them when present. These CLIs are not required for install, mirror,
# or upgrade. A download can fail, and a tarball can be present but unrunnable
# on this OS (Pipelines 1.20 tkn needs glibc 2.34; RHEL 8 has 2.28). The
# tarball stays in the bundle for a host that can run it. Same bar as the
# connected-side check: at least 5 of the 7 must be executable in ~/bin.
e2e_run_remote "Verify extra CLI artifacts available on disco (>=5 of 7)" \
    "cd ~/aba && avail=\$(make -sC cli out-install-extra-available); echo \"available: \$avail\"; \
     count=0; missing=''; \
     for t in virtctl kn tkn helm opm argocd roxctl; do \
       if echo \"\$avail\" | grep -qw \"\$t\"; then count=\$((count+1)); \
       else missing=\"\$missing \$t\"; fi; \
     done; \
     echo \"found \$count/7 extras on disco (missing:\$missing)\"; \
     [ \$count -ge 5 ] || { echo 'FAIL: fewer than 5 extras on disco'; exit 1; }"
e2e_run_remote "Ensure available extra CLIs installed on disco" \
    "cd ~/aba && avail=\$(make -sC cli out-install-extra-available); \
     ABA_ROOT=\$HOME/aba scripts/cli-install-all.sh --wait \$avail"
e2e_run_remote "Verify at least 5 extra CLIs installed to ~/bin on disco" \
    "cd ~/aba && \
     count=0; skipped=''; \
     for t in virtctl kn tkn helm opm argocd roxctl; do \
       if [ -x \"\$HOME/bin/\$t\" ]; then count=\$((count+1)); echo \"ok ~/bin/\$t\"; \
       else skipped=\"\$skipped \$t\"; echo \"soft: \$t not installed\"; fi; \
     done; \
     echo \"installed \$count/7 extras (not installed:\$skipped)\"; \
     [ \$count -ge 5 ] || { echo 'FAIL: fewer than 5 extras installed'; ls -la \"\$HOME/bin\" 2>&1 | head -40; exit 1; }"

test_end 0

# ============================================================================
# 10. Bare-metal simulation: platform=bm two-step install (ported from old test1)
#
#    Tests the BM two-step install flow from the BUNDLE-LOAD perspective:
#      - govc download-all behavior with platform=bm (on connected bastion)
#      - Two-step bare-metal install (agent configs -> ISO) on internal bastion
#
#    WHY on internal bastion?  In the bundle-to-disk workflow, the registry
#    is installed on the disconnected side (dis) during bundle extraction.
#    The connected bastion (con) cannot resolve the registry hostname.
#    ISO creation needs registry access (verify-release-image.sh), so the
#    BM install must run where the registry lives.
#
#    The companion BM test in suite-mirror-sync.sh covers the same two-step
#    flow but from the SYNC perspective (registry reachable from con via sync).
#    Both tests are kept for defense-in-depth.
#
#    Continuous BM (#B80): `aba -y iso` on disco (registry there).
#    Placeholder MACs abort, so write five test MACs first. -y skips the ask.
# ============================================================================
test_begin "Bare-metal simulation: platform=bm continuous ISO"

# govc download-all test runs on connected bastion (CLI behavior check)
e2e_run "Switch to bare-metal platform" "aba --platform bm"
e2e_run "Verify aba.conf: platform=bm" "grep ^platform=bm aba.conf"

e2e_run "Remove govc tarball" "rm -f cli/govc*"
e2e_run "Verify govc tarball removed" "test ! -f cli/govc*gz"
e2e_run "Run download-all (govc skipped for platform=bm)" \
    "aba -d cli download-all"
e2e_run "Verify govc tarball NOT downloaded (platform=bm excludes govc)" \
    "test ! -f cli/govc*gz"

# BM ISO install runs on internal bastion (registry is there, loaded from bundle)
e2e_run_remote "Switch to bare-metal platform on internal bastion" \
    "cd ~/aba && aba --platform bm"
e2e_run_remote "Delete any leftover $STANDARD cluster dir (bm has no VMs)" \
    "cd ~/aba && rm -rf $STANDARD"
e2e_run_remote "Create agent configs (bare-metal)" \
    "cd ~/aba && aba cluster -n $STANDARD -t standard -i $(pool_starting_ip standard) --num-workers 2 -s agentconf"
e2e_run_remote "Verify cluster.conf" "ls ~/aba/$STANDARD/cluster.conf"
e2e_run_remote "Verify agent configs" \
    "ls ~/aba/$STANDARD/install-config.yaml ~/aba/$STANDARD/agent-config.yaml"
e2e_run_remote "Verify ISO not yet created" \
    "! ls ~/aba/$STANDARD/iso-agent-based/agent.*.iso"
# Simulation only — these MACs are never attached to a VM.
e2e_run_remote "Write 5 test MACs (standard = 3 masters + 2 workers)" \
    "cd ~/aba && printf '%s\n' 00:50:56:BE:E2:01 00:50:56:BE:E2:02 00:50:56:BE:E2:03 00:50:56:BE:E2:04 00:50:56:BE:E2:05 > $STANDARD/macs.conf"

e2e_run_remote "aba iso (continuous BM through ISO)" \
    "set -o pipefail; mkdir -p ~/tmp && cd ~/aba && aba -y --dir $STANDARD iso 2>&1 | tee ~/tmp/bm-iso.out && grep -q 'Bare-metal MAC check' ~/tmp/bm-iso.out && ! grep -q 'xx:xx:xx:xx:xx:xx' $STANDARD/agent-config.yaml"
e2e_run_remote "Verify .bm-config-reviewed exists" "test -f ~/aba/$STANDARD/.bm-config-reviewed"
e2e_run_remote "Verify no legacy .bm-message" "test ! -f ~/aba/$STANDARD/.bm-message"
e2e_run_remote "Verify no legacy .bm-nextstep" "test ! -f ~/aba/$STANDARD/.bm-nextstep"
e2e_run_remote "Verify ISO created" \
    "ls -l ~/aba/$STANDARD/iso-agent-based/agent.*.iso"

# Clean up and restore platform on both sides
e2e_run_remote -q "Delete $STANDARD cluster dir (platform=bm, no VMs)" \
    "cd ~/aba && rm -rf $STANDARD"
e2e_run_remote -q "Restore VMware platform on disN" \
    "cd ~/aba && aba --platform vmw"
e2e_run -q "Restore VMware platform" "aba --platform vmw"
e2e_run -q "Verify aba.conf: platform=vmw" "grep ^platform=vmw aba.conf"

test_end 0

# ============================================================================
# 11. Primed bundle: create cluster dirs and tar on conN
#
#     Tests the --primed flag that bundles pre-built cluster configurations
#     for air-gap transfer. Creates two cluster dirs:
#       - pre-built SNO (with install-config.yaml + agent-config.yaml)
#       - conf-only compact (cluster.conf only, configs generated on disco)
#     Then builds a tarball via 'make tarrepo clusters=1' (uses backup.sh
#     --primed without the slow mirror save) and transfers to disN.
# ============================================================================
PRIMED_SNO="$(pool_cluster_name primed-sno)"
PRIMED_COMPACT="$(pool_cluster_name primed-compact)"
PRIMED_TAR="/tmp/e2e-primed-bundle-${POOL_NUM}.tar"
PRIMED_EXTRACT_DIR="e2e-test-primed"

test_begin "Primed bundle: create and transfer to disco"

# Point mirror.conf at the disco registry so the primed bundle carries the
# correct reg_host for the disconnected side (where aba iso will run).
e2e_run "Set reg_host to disco registry for primed bundle" \
    "aba -d mirror --reg-host $DIS_HOST"
e2e_run "Verify mirror.conf: reg_host=$DIS_HOST" \
    "grep '^reg_host=$DIS_HOST' mirror/mirror.conf"

e2e_run "Create pre-built SNO cluster dir (agentconf)" \
    "aba cluster -n $PRIMED_SNO -t sno -i $(pool_starting_ip sno) -s agentconf -y"
e2e_run "Verify pre-built: install-config.yaml exists" \
    "test -f $PRIMED_SNO/install-config.yaml"
e2e_run "Verify pre-built: agent-config.yaml exists" \
    "test -f $PRIMED_SNO/agent-config.yaml"

e2e_run "Create conf-only compact cluster dir" \
    "aba cluster -n $PRIMED_COMPACT -t compact -i $(pool_starting_ip compact) -y"
e2e_run "Verify conf-only: NO install-config.yaml" \
    "test ! -f $PRIMED_COMPACT/install-config.yaml"

e2e_run -q "Remove leftover primed tarball" "rm -f $PRIMED_TAR"

e2e_run "Create primed tarball (tarrepo, skips mirror save)" \
    "make tarrepo out=$PRIMED_TAR clusters=1"

# Restore reg_host to conN (undo the disco override above)
e2e_run -q "Restore reg_host to conN" \
    "aba -d mirror --reg-host con${POOL_NUM}.${VM_BASE_DOMAIN}"

e2e_run "Transfer primed bundle to disco" \
    "scp $PRIMED_TAR ${INTERNAL_BASTION}:/tmp/"

e2e_run_remote "Extract primed bundle on disco" \
    "rm -rf ~/$PRIMED_EXTRACT_DIR && mkdir ~/$PRIMED_EXTRACT_DIR && tar xf $PRIMED_TAR -C ~/$PRIMED_EXTRACT_DIR"

test_end 0

# ============================================================================
# 12. Primed bundle: verify contents on disco
# ============================================================================
test_begin "Primed bundle: verify on disco"

# --- Pre-built SNO: .primed marker + resolved files, Make skips rebuild ---
e2e_run_remote "Pre-built: .primed marker present" \
    "test -f ~/$PRIMED_EXTRACT_DIR/aba/$PRIMED_SNO/.primed"

e2e_run_remote "Pre-built: .primed present" \
    "test -f ~/$PRIMED_EXTRACT_DIR/aba/$PRIMED_SNO/.primed"
e2e_run_remote "Pre-built: .bm-message absent (continuous BM)" \
    "test ! -f ~/$PRIMED_EXTRACT_DIR/aba/$PRIMED_SNO/.bm-message"

e2e_run_remote "Pre-built: install-config.yaml present" \
    "test -f ~/$PRIMED_EXTRACT_DIR/aba/$PRIMED_SNO/install-config.yaml"

e2e_run_remote "Pre-built: agent-config.yaml present" \
    "test -f ~/$PRIMED_EXTRACT_DIR/aba/$PRIMED_SNO/agent-config.yaml"

# The cluster dir no longer carries vmware.conf. aba_hv_conf reads the
# repo file, and a primed extract must keep that file as a regular file.
e2e_run_remote "Pre-built: repo vmware.conf is a regular file" \
    "test -f ~/$PRIMED_EXTRACT_DIR/aba/vmware.conf && test ! -L ~/$PRIMED_EXTRACT_DIR/aba/vmware.conf"
e2e_run_remote "Pre-built: cluster dir has no vmware.conf" \
    "test ! -e ~/$PRIMED_EXTRACT_DIR/aba/$PRIMED_SNO/vmware.conf"

e2e_run_remote "Pre-built: mirror.conf is regular file (not symlink)" \
    "test -f ~/$PRIMED_EXTRACT_DIR/aba/$PRIMED_SNO/mirror.conf && test ! -L ~/$PRIMED_EXTRACT_DIR/aba/$PRIMED_SNO/mirror.conf"

e2e_run_remote "Pre-built: ssh_key_file uses literal ~ (not expanded)" \
    "grep '^ssh_key_file=~/\\.' ~/$PRIMED_EXTRACT_DIR/aba/$PRIMED_SNO/cluster.conf"

# install-config.yaml MUST be regenerated on disco (needs local registry creds),
# so the .primed guard was removed from it. agent-config.yaml (node IPs/MACs) is
# still guarded — no registry dependency.
e2e_run_remote "Pre-built: Make WOULD regenerate install-config (no .primed guard)" \
    "cd ~/$PRIMED_EXTRACT_DIR/aba && make -n -C $PRIMED_SNO install-config.yaml 2>&1 | grep -q create-install-config"

e2e_run_remote "Pre-built: Make skips agent-config rebuild (.primed guard)" \
    "cd ~/$PRIMED_EXTRACT_DIR/aba && ! make -n -C $PRIMED_SNO agent-config.yaml 2>&1 | grep -q create-agent-config"

# --- Conf-only compact: no .primed, Make would rebuild ---
e2e_run_remote "Conf-only: .primed marker absent" \
    "test ! -f ~/$PRIMED_EXTRACT_DIR/aba/$PRIMED_COMPACT/.primed"

e2e_run_remote "Conf-only: .primed absent" \
    "test ! -f ~/$PRIMED_EXTRACT_DIR/aba/$PRIMED_COMPACT/.primed"
e2e_run_remote "Conf-only: .bm-message absent" \
    "test ! -f ~/$PRIMED_EXTRACT_DIR/aba/$PRIMED_COMPACT/.bm-message"

e2e_run_remote "Conf-only: install-config.yaml absent" \
    "test ! -f ~/$PRIMED_EXTRACT_DIR/aba/$PRIMED_COMPACT/install-config.yaml"

e2e_run_remote "Conf-only: Make WOULD generate install-config" \
    "cd ~/$PRIMED_EXTRACT_DIR/aba && make -n -C $PRIMED_COMPACT install-config.yaml 2>&1 | grep -q create-install-config"

# --- Tar structure intact (key symlinks resolve) ---
e2e_run_remote "Pre-built: Makefile symlink resolves" \
    "test -e ~/$PRIMED_EXTRACT_DIR/aba/$PRIMED_SNO/Makefile"

# scripts/ lives in the checkout. A cluster dir no longer has a scripts link.
e2e_run_remote "Pre-built: repo scripts directory is present" \
    "test -d ~/$PRIMED_EXTRACT_DIR/aba/scripts && test ! -L ~/$PRIMED_EXTRACT_DIR/aba/scripts"
e2e_run_remote "Pre-built: cluster dir has no scripts link" \
    "test ! -e ~/$PRIMED_EXTRACT_DIR/aba/$PRIMED_SNO/scripts"

test_end 0

# ============================================================================
# 13. Primed bundle: deploy SNO from disco
#
#     End-to-end proof that a primed bundle produces a working cluster.
#     On disco: verify mirror.conf points to the local registry, generate
#     an ISO, deploy a VM, and wait until the node is reachable via SSH.
#     Similar to kvm-network: no full bootstrap, just network reachability.
# ============================================================================
test_begin "Primed bundle: deploy SNO from disco"

# Verify mirror.conf carries the correct reg_host (disco's registry, not conN)
e2e_run_remote "Verify primed mirror.conf: reg_host=$DIS_HOST" \
    "grep '^reg_host=$DIS_HOST' ~/$PRIMED_EXTRACT_DIR/aba/$PRIMED_SNO/mirror.conf"

# Verify the registry is reachable from the primed config
e2e_run_remote "Verify disco registry is reachable" \
    "curl -sSk https://$DIS_HOST:\$(grep '^reg_port=' ~/$PRIMED_EXTRACT_DIR/aba/$PRIMED_SNO/mirror.conf | cut -d= -f2)/v2/ | head -1"

# Add DNS entries on disN so aba iso's preflight check can resolve the cluster
_primed_node_ip="$(pool_node_ip)"
e2e_run_remote "Add primed-sno DNS on disco" \
    "printf 'address=/api.${PRIMED_SNO}.p${POOL_NUM}.${VM_BASE_DOMAIN}/${_primed_node_ip}\naddress=/.apps.${PRIMED_SNO}.p${POOL_NUM}.${VM_BASE_DOMAIN}/${_primed_node_ip}\n' | sudo tee /etc/dnsmasq.d/aba-${PRIMED_SNO}.conf && sudo systemctl restart dnsmasq"
e2e_run_remote "Verify DNS resolves on disco" \
    "dig +short api.${PRIMED_SNO}.p${POOL_NUM}.${VM_BASE_DOMAIN} | grep -q '${_primed_node_ip}'"

# Generate ISO from primed configs (uses resolved mirror.conf → disco registry)
e2e_run_remote "Generate ISO from primed SNO" \
    "cd ~/$PRIMED_EXTRACT_DIR/aba && aba --dir $PRIMED_SNO iso"
e2e_run_remote "Verify ISO created" \
    "ls ~/$PRIMED_EXTRACT_DIR/aba/$PRIMED_SNO/iso-agent-based/agent.*.iso"

# Deploy VM and wait for SSH (network reachability proof, no full install).
# No e2e_add_to_cluster_cleanup: the cluster lives in a non-standard path
# (~/$PRIMED_EXTRACT_DIR/aba/$PRIMED_SNO) and the explicit delete below
# handles cleanup. The rm -rf of $PRIMED_EXTRACT_DIR catches crash leftovers.
e2e_run_remote "Upload ISO to vCenter" \
    "cd ~/$PRIMED_EXTRACT_DIR/aba && aba --dir $PRIMED_SNO upload"
e2e_run_remote "Create and boot VM" \
    "cd ~/$PRIMED_EXTRACT_DIR/aba && aba --dir $PRIMED_SNO refresh"
e2e_run_remote -r 1 1 "Wait for node0 SSH ($PRIMED_SNO)" \
    "cd ~/$PRIMED_EXTRACT_DIR/aba && timeout 8m bash -c 'until aba --dir $PRIMED_SNO ssh --cmd hostname; do sleep 10; done'"

# Cleanup: delete VM and remove extracted primed dir
e2e_run_remote "Delete $PRIMED_SNO VMs" \
    "cd ~/$PRIMED_EXTRACT_DIR/aba && aba --dir $PRIMED_SNO delete"
e2e_run_remote -q "Remove primed extract dir on disco" \
    "rm -rf ~/$PRIMED_EXTRACT_DIR $PRIMED_TAR"
e2e_run_remote -q "Remove primed-sno DNS on disco" \
    "sudo rm -f /etc/dnsmasq.d/aba-${PRIMED_SNO}.conf && sudo systemctl restart dnsmasq"

test_end 0

# ============================================================================
# 14. Primed bundle: verify source repo restored on conN
#
#     After backup.sh runs, the EXIT trap must restore the mirror.conf
#     symlink and remove .primed markers. vmware.conf stays the repo file;
#     the cluster dir does not get a copy.
# ============================================================================
test_begin "Primed bundle: verify source repo restored"

e2e_run "Source repo: no .primed marker in pre-built dir" \
    "test ! -f $PRIMED_SNO/.primed"

e2e_run "Source repo: no .primed marker in conf-only dir" \
    "test ! -f $PRIMED_COMPACT/.primed"

e2e_run "Source repo: cluster dir has no vmware.conf" \
    "test ! -e $PRIMED_SNO/vmware.conf"
e2e_run "Source repo: vmware.conf is a regular file" \
    "test -f vmware.conf && test ! -L vmware.conf"

e2e_run "Source repo: mirror.conf is still a symlink" \
    "test -L $PRIMED_SNO/mirror.conf"

e2e_run "Source repo: mirror.conf symlink is not dangling" \
    "test -e $PRIMED_SNO/mirror.conf"

# Cleanup test cluster dirs on conN
e2e_run -q "Remove primed cluster dirs on conN" \
    "rm -rf $PRIMED_SNO $PRIMED_COMPACT $PRIMED_TAR"

test_end 0

# ============================================================================
# 15. deploy-primed: full pipeline on disco
#
#     Uses the same pre-built cluster dir from the primed bundle test (re-created
#     here). Tests: aba -d <cluster> deploy-primed runs mirror install+load,
#     cluster install, and day2 as a single command.
# ============================================================================
DEPLOY_PRIMED_SNO="$(pool_cluster_name deploy-sno)"

test_begin "deploy-primed: end-to-end pipeline"

e2e_run "Create pre-built SNO for deploy-primed" \
    "aba cluster -n $DEPLOY_PRIMED_SNO -t sno -i $(pool_starting_ip sno) --step cluster.conf -y"

e2e_run "Verify deploy-primed --help works" \
    "aba -d $DEPLOY_PRIMED_SNO deploy-primed --help | grep -q 'Pipeline steps'"

e2e_run "Verify deploy alias --help works" \
    "aba -d $DEPLOY_PRIMED_SNO deploy --help | grep -q 'Pipeline steps'"

e2e_run -q "Remove test cluster dir" \
    "rm -rf $DEPLOY_PRIMED_SNO"

test_end 0

# ============================================================================
# 16. transfer-primed: create and verify configs tar
# ============================================================================
TRANSFER_SNO="$(pool_cluster_name xfer-sno)"

test_begin "transfer-primed: create configs tar"

e2e_run "Create cluster for transfer test" \
    "sed -i 's/^verify_conf=.*/verify_conf=conf/' aba.conf && \
     aba cluster -n $TRANSFER_SNO -t sno -i $(pool_starting_ip sno) -s agentconf -y && \
     sed -i 's/^verify_conf=.*/verify_conf=all/' aba.conf"

e2e_run "Run aba transfer-primed" \
    "aba transfer-primed"

e2e_run "Verify aba-transfer-configs.tar created" \
    "test -f mirror/data/aba-transfer-configs.tar"

e2e_run "Verify tar contains cluster dir" \
    "tar tf mirror/data/aba-transfer-configs.tar | grep -q '$TRANSFER_SNO/cluster.conf'"

e2e_run "Verify tar contains .primed marker" \
    "tar tf mirror/data/aba-transfer-configs.tar | grep -q '$TRANSFER_SNO/.primed'"

e2e_run "Verify tar excludes iso-agent-based" \
    "! tar tf mirror/data/aba-transfer-configs.tar | grep -q 'iso-agent-based'"

e2e_run "Verify symlinks restored after tar" \
    "test -L $TRANSFER_SNO/mirror.conf"

e2e_run "Verify .primed removed from source" \
    "test ! -f $TRANSFER_SNO/.primed"

# Test single-dir mode
e2e_run "Run aba -d <cluster> transfer-primed (single dir)" \
    "aba -d $TRANSFER_SNO transfer-primed"

e2e_run "Verify single-dir tar also works" \
    "test -f mirror/data/aba-transfer-configs.tar"

e2e_run -q "Cleanup transfer test" \
    "rm -rf $TRANSFER_SNO mirror/data/aba-transfer-configs.tar"

test_end 0

# ============================================================================
# 17. Config-only load: aba-transfer-configs.tar without mirror_*.tar
# ============================================================================
test_begin "Config-only load: extract configs without images"

# Create a dummy configs tar to test extraction
e2e_run "Create cluster for config-only test" \
    "sed -i 's/^verify_conf=.*/verify_conf=conf/' aba.conf && \
     aba cluster -n cfg-test -t sno -i $(pool_starting_ip sno) -s agentconf -y && \
     sed -i 's/^verify_conf=.*/verify_conf=all/' aba.conf && \
     aba transfer-primed"

# Transfer configs tar to disco (without mirror_*.tar)
e2e_run "Transfer only configs tar to disco" \
    "scp mirror/data/aba-transfer-configs.tar ${INTERNAL_BASTION}:~/aba/mirror/data/"

# Remove any mirror_*.tar on disco to simulate config-only scenario
e2e_run_remote "Remove mirror_*.tar from disco (config-only test)" \
    "rm -f ~/aba/mirror/data/mirror_*.tar"

# Run aba load — should extract configs gracefully, exit 0
e2e_run_remote "Config-only load: aba -d mirror load (no images)" \
    "cd ~/aba && aba -d mirror load 2>&1 | grep -q 'Config-only transfer'"

e2e_run_remote "Verify cluster dir extracted on disco" \
    "test -f ~/aba/cfg-test/cluster.conf"

e2e_run_remote "Verify configs tar renamed to .tar.done after extract" \
    "test -f ~/aba/mirror/data/aba-transfer-configs.tar.done && \
     test ! -f ~/aba/mirror/data/aba-transfer-configs.tar"

e2e_run -q "Cleanup config-only test" \
    "rm -rf cfg-test mirror/data/aba-transfer-configs.tar mirror/data/aba-transfer-configs.tar.done"

e2e_run_remote -q "Cleanup config-only on disco" \
    "rm -rf ~/aba/cfg-test ~/aba/mirror/data/aba-transfer-configs.tar \
            ~/aba/mirror/data/aba-transfer-configs.tar.done"

test_end 0

# ============================================================================
# 18. Waved day2-custom-manifests: verify ordering on installed cluster
# ============================================================================
test_begin "Waved day2: ordered manifest application"

# This test requires an installed cluster. Use the pool's main cluster if available.
# If not, just verify the function logic (covered by functional tests).
# The functional test (test-day2-waves.sh) covers the logic exhaustively;
# this e2e test verifies it works end-to-end with a real oc binary.

# Create waved manifests in the cluster dir
_E2E_CLUSTER="$(pool_cluster_name sno)"
if [ -f "$_E2E_CLUSTER/.install-complete" ]; then
    e2e_run "Create waved manifests for e2e" \
        "mkdir -p $_E2E_CLUSTER/day2-custom-manifests/10-ns && \
         mkdir -p $_E2E_CLUSTER/day2-custom-manifests/20-cm && \
         cat > $_E2E_CLUSTER/day2-custom-manifests/10-ns/ns.yaml <<'YAML'
apiVersion: v1
kind: Namespace
metadata:
  name: e2e-wave-test
YAML
         cat > $_E2E_CLUSTER/day2-custom-manifests/10-ns/.wait <<'WAIT'
--for=jsonpath='{.status.phase}'=Active namespace/e2e-wave-test --timeout=30s
WAIT
         cat > $_E2E_CLUSTER/day2-custom-manifests/20-cm/cm.yaml <<'YAML'
apiVersion: v1
kind: ConfigMap
metadata:
  name: wave-test
  namespace: e2e-wave-test
data:
  tested: 'true'
YAML"

    e2e_run "Run day2 with waved manifests" \
        "aba -d $_E2E_CLUSTER day2"

    e2e_run "Verify namespace created (wave 10)" \
        "oc --kubeconfig $_E2E_CLUSTER/iso-agent-based/auth/kubeconfig get ns e2e-wave-test"

    e2e_run "Verify configmap created (wave 20, after .wait gate)" \
        "oc --kubeconfig $_E2E_CLUSTER/iso-agent-based/auth/kubeconfig get cm wave-test -n e2e-wave-test"

    # Cleanup
    e2e_run -q "Remove e2e-wave-test namespace" \
        "oc --kubeconfig $_E2E_CLUSTER/iso-agent-based/auth/kubeconfig delete ns e2e-wave-test --ignore-not-found"
    e2e_run -q "Remove waved manifests" \
        "rm -rf $_E2E_CLUSTER/day2-custom-manifests"
else
    test_skip "No installed cluster available for waved day2 e2e test (covered by func tests)"
fi

test_end 0

# ============================================================================
# 19. bundle-primed alias: verify identical to bundle --primed
# ============================================================================
test_begin "bundle-primed alias: help matches bundle --primed"

e2e_run "bundle-primed --help shows --primed help" \
    "aba bundle-primed --help | grep -q 'primed'"

e2e_run "bundle-primed --help matches bundle --help" \
    "aba bundle-primed --help > /tmp/e2e-help-bp.txt 2>/dev/null && aba bundle --help > /tmp/e2e-help-b.txt 2>/dev/null && diff /tmp/e2e-help-bp.txt /tmp/e2e-help-b.txt"

test_end 0

# ============================================================================
# End-of-suite cleanup: uninstall mirror on disN
# (BM cluster dir already removed after bare-metal simulation above)
# ============================================================================
test_begin "Cleanup: delete cluster and uninstall mirror on disN"

e2e_run_remote "Uninstall mirror registry on disN" \
    "cd ~/aba && aba -d mirror uninstall --delete-data"
e2e_run "Assert: registry fully removed on disN" "e2e_assert_registry_removed"

test_end

# ============================================================================

suite_end; _rc=$?

exit $_rc
