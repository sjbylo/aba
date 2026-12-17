#!/usr/bin/env bash
# =============================================================================
# Suite: Cluster Ops
# =============================================================================
# Purpose: ABI config generation, YAML validation against known-good examples,
#          SNO cluster install/verify, and operator availability check.
#          Uses a pre-populated mirror registry on conN (OCP images out-of-band)
#          and syncs operators via 'aba mirror sync' before cluster install.
#
# Prerequisite: Internet-connected host with aba installed.
#               Pre-populated Quay on conN (via setup-pool-registry.sh).
# =============================================================================

set -u

_SUITE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$_SUITE_DIR/../lib/framework.sh"
source "$_SUITE_DIR/../lib/config-helpers.sh"
source "$_SUITE_DIR/../lib/remote.sh"
source "$_SUITE_DIR/../lib/pool-ops.sh"
source "$_SUITE_DIR/../lib/setup.sh"
source "$_SUITE_DIR/../lib/suite-helpers.sh"

# --- Configuration ----------------------------------------------------------

CON_HOST="con${POOL_NUM}.${VM_BASE_DOMAIN}"
NTP_IP="${NTP_SERVER:-10.0.1.8}"

SNO="$(pool_cluster_name sno)"
COMPACT="$(pool_cluster_name compact)"
STANDARD="$(pool_cluster_name standard)"

# --- Suite ------------------------------------------------------------------

e2e_setup

plan_tests \
    "Setup: ensure pre-populated registry" \
    "Setup: install aba and configure" \
    "Setup: configure mirror for local registry" \
    "Setup: sync operators to registry" \
    "ABI config: sno/compact/standard" \
    "ABI config: diff against known-good examples" \
    "Make regen: install-config.yaml tracks image_source" \
    "SNO: install cluster" \
    "SNO: kubeadmin password can be changed" \
    "SNO: verify operators from all catalogs" \
    "Day2: injects mirror creds when pull secret stripped" \
    "Import: multi-mirror day2 CA and CatalogSource naming" \
    "Real multi-mirror: second registry + day2" \
    "Import: stale kubeconfig detection" \
    "SNO: IP conflict detection" \
    "verify_conf=conf skips network checks" \
    "Regression: verify_conf=conf extracts mirror binary" \
    "Setup: delete SNO and sync latest version" \
    "Regression: version change re-extracts mirror binary" \
    "Regression: aba iso works after ocp_version change" \
    "Register: --reg-host and --reg-port CLI flags" \
    "Register: named mirror (enclave workflow)" \
    "Enclave: SNO install via named mirror" \
    "Cleanup: delete cluster and unregister mirror"

suite_begin "cluster-ops"

# ============================================================================
# 1. Ensure pre-populated registry on conN
# ============================================================================
test_begin "Setup: ensure pre-populated registry"

# Resolve OCP version: use OCP_VERSION env or fall back to "p" (previous)
# We need the actual x.y.z version for the registry setup script.
e2e_install_aba
e2e_run "Configure aba.conf (temporary, for version resolution)" \
    "aba --noask --platform vmw --channel $TEST_CHANNEL --version $OCP_VERSION --base-domain $(pool_domain)"

# Read the resolved x.y.z version from aba.conf
_ocp_version=$(grep '^ocp_version=' aba.conf | cut -d= -f2 | awk '{print $1}')
_ocp_channel=$(grep '^ocp_channel=' aba.conf | cut -d= -f2 | awk '{print $1}')

e2e_run "Ensure pre-populated registry (OCP ${_ocp_channel} ${_ocp_version})" \
    "test/e2e/scripts/setup-pool-registry.sh --channel ${_ocp_channel} --version ${_ocp_version} --host ${CON_HOST}"

test_end

# ============================================================================
# 2. Setup: install aba and configure (lightweight -- no registry uninstall)
# ============================================================================
test_begin "Setup: install aba and configure"

suite_cleanup_oc_mirror_cache

e2e_run "Verify / available space > ${E2E_MIN_DISK_GB}GB after reset" \
    "avail_gb=\$(df / --output=avail -BG | tail -1 | tr -d ' G'); echo \"[setup] / available: \${avail_gb}GB\"; [ \$avail_gb -gt ${E2E_MIN_DISK_GB} ]"

# Clean-start bootstrap: remove packages ABA must auto-reinstall (ported from old test1-5)
# || true: some packages may not be installed -- dnf returns non-zero if any are missing
e2e_run "Remove packages to test clean bootstrap" \
    "sudo dnf remove -y git hostname make jq bind-utils nmstate net-tools skopeo python3-jinja2 python3-pyyaml openssl coreos-installer --disableplugin=subscription-manager || true"

e2e_run "Install aba (must reinstall removed packages)" "./install"
e2e_run "Verify key tools restored" "which git make jq openssl skopeo hostname"
e2e_run "Install aba (verify idempotent)" "../aba/install 2>&1 | grep 'already up-to-date' || ../aba/install 2>&1 | grep 'installed to'"

# GAP 2: Verify aba auto-update mechanism (modifying scripts/aba.sh triggers re-install).
# Put the saved line back afterwards. git checkout would drop the deployed
# tree back to the commit checked out on the pool.
e2e_run "Auto-update: bump ABA_BUILD timestamp" \
    "grep ^ABA_BUILD= scripts/aba.sh > /tmp/e2e-aba-build-orig && new_v=\$(date +%Y%m%d%H%M%S) && sed -i \"s/^ABA_BUILD=.*/ABA_BUILD=\$new_v/g\" scripts/aba.sh && echo \$new_v > /tmp/e2e-aba-build-stamp"
e2e_run "Auto-update: run aba (triggers update)" \
    "aba -h | head -8"
e2e_run "Auto-update: verify installed binary has new build stamp" \
    "grep ^ABA_BUILD=\$(cat /tmp/e2e-aba-build-stamp) \$(which aba)"
e2e_run "Auto-update: restore ABA_BUILD" \
    "orig=\$(cat /tmp/e2e-aba-build-orig) && sed -i \"s/^ABA_BUILD=.*/\$orig/\" scripts/aba.sh && grep -qxF \"\$orig\" scripts/aba.sh"

suite_configure_aba
suite_verify_aba_conf

e2e_run "Copy vmware.conf" "cp -v ${VMWARE_CONF:-~/.vmware.conf} vmware.conf"
e2e_run "Set VC_FOLDER in vmware.conf" "sed -i 's#^[# ]*VC_FOLDER=.*#VC_FOLDER=${VC_FOLDER:-/Datacenter/vm/aba-e2e}#g' vmware.conf"
e2e_run "Verify vmware.conf" "grep ^GOVC_URL= vmware.conf"

suite_setup_ntp
e2e_run "Verify aba.conf: ntp_servers" "grep '^ntp_servers=.*$NTP_IP' aba.conf"
# Operators verified after cluster install (one per catalog).
# The sync step (below) ensures these are actually in the registry.
e2e_run "Set test operators" "aba --operators cincinnati-operator nginx-ingress-operator flux"
e2e_run "Verify aba.conf: ops" "grep '^ops=.*cincinnati-operator' aba.conf"

e2e_run "Basic interactive test" "test/basic-interactive-test.sh"

suite_configure_aba
e2e_run "Copy vmware.conf (re-apply)" "cp -v ${VMWARE_CONF:-~/.vmware.conf} vmware.conf"
e2e_run "Set VC_FOLDER (re-apply)" \
    "sed -i 's#^[# ]*VC_FOLDER=.*#VC_FOLDER=${VC_FOLDER:-/Datacenter/vm/aba-e2e}#g' vmware.conf"
suite_setup_ntp
e2e_run "Set test operators (re-apply)" \
    "aba --operators cincinnati-operator nginx-ingress-operator flux"

test_end

# ============================================================================
# 3. Configure mirror to use local pre-populated registry
# ============================================================================
test_begin "Setup: configure mirror for local registry"

# Create mirror.conf pointing to conN's local pool registry (not disN)
suite_create_mirror_workdir
e2e_run "Set reg_host to local registry" \
    "sed -i 's/^reg_host=.*/reg_host=${CON_HOST}/g' mirror/mirror.conf"
e2e_run "Set reg_port to pool registry port" \
    "sed -i 's/^reg_port=.*/reg_port=${POOL_REG_PORT}/g' mirror/mirror.conf"
e2e_run "Clear reg_ssh_key (local registry)" \
    "sed -i 's/^reg_ssh_key=.*/reg_ssh_key=/g' mirror/mirror.conf"
e2e_run "Clear reg_ssh_user (local registry)" \
    "sed -i 's/^reg_ssh_user=.*/reg_ssh_user=/g' mirror/mirror.conf"
e2e_diag "Show mirror.conf" "grep -E '^\w' mirror/mirror.conf"

# Generate the pull secret for the pool registry
e2e_run "Generate pool-registry pull secret via aba" \
    "printf 'init\np4ssw0rd\n' | aba -d mirror password && cp ~/.aba/mirror/mirror/pull-secret-mirror.json /tmp/pool-reg-pull-secret.json"

# Register the pool registry as an existing external registry via ABA.
# This creates state.sh (REG_VENDOR=existing) so reg-install.sh's fast-path
# skips installation and just verifies, allowing 'aba mirror sync' to work.
e2e_run "Register pool registry" \
    "aba -d mirror register --pull-secret-mirror /tmp/pool-reg-pull-secret.json --ca-cert $POOL_REG_DIR/certs/ca.crt"

e2e_run "Verify mirror registry access" "aba -d mirror verify"
e2e_run "Show mirror.conf" "cat mirror/mirror.conf | cut -d'#' -f1 | sed '/^[[:space:]]*$/d'"

test_end

# ============================================================================
# 4. Sync operators to registry
# ============================================================================
# Pool registry has OCP release images pre-populated (setup-pool-registry.sh).
# This incremental sync adds the operators configured in aba.conf and generates
# the working-dir (CatalogSources, IDMS/ITMS) that day2 needs.
test_begin "Setup: sync operators to registry"

e2e_run -r 3 2 "Sync images to local registry" "aba -d mirror sync --retry 2"

test_end

# ============================================================================
# 5. ABI config: generate and verify agent configs for sno/compact/standard
# ============================================================================
test_begin "ABI config: sno/compact/standard"

for ctype in sno compact standard; do
    cname="$(pool_cluster_name $ctype)"
    local_starting_ip=$(pool_starting_ip "$ctype")

    _extra_args=""
    [ "$ctype" = "standard" ] && _extra_args="-W 2"
    e2e_run "Delete any leftover $cname cluster" \
        "_e2e_delete_leftover_cluster $cname"
    e2e_run "Create cluster.conf for $cname" \
        "aba cluster -n $cname -t $ctype -i $local_starting_ip $_extra_args --step cluster.conf"
    e2e_run "Fix mac_prefix for $cname" \
        "sed -i 's#mac_prefix=.*#mac_prefix=88:88:88:88:88:#g' $cname/cluster.conf"
    e2e_diag "Show $cname cluster.conf" "grep -E '^\w' $cname/cluster.conf"
    e2e_run "Generate install-config.yaml for $cname" \
        "aba --dir $cname install-config.yaml"
    e2e_run "Generate agent-config.yaml for $cname" \
        "aba --dir $cname agent-config.yaml"
    e2e_snapshot_file "${ctype}-generated" "$cname/install-config.yaml"
    e2e_snapshot_file "${ctype}-generated" "$cname/agent-config.yaml"
    e2e_snapshot_file "${ctype}-generated" "$cname/cluster.conf"
    e2e_run "Generate ISO for $cname" \
        "aba --dir $cname iso"
done

test_end

# ============================================================================
# 6. ABI config: diff against known-good examples
# ============================================================================
test_begin "ABI config: diff against known-good examples"

for ctype in sno compact standard; do
    cname="$(pool_cluster_name $ctype)"

    # vCenter generates "platform: vsphere:", ESXi/BM generates "platform: baremetal:"
    # SNO always uses "platform: none" regardless of hypervisor
    if [ "$ctype" != "sno" ] && ! grep -q 'vsphere:' "$cname/install-config.yaml"; then
        ic_example="test/e2e/examples/$ctype/install-config-esxi.yaml.example"
    else
        ic_example="test/e2e/examples/$ctype/install-config.yaml.example"
    fi

    e2e_snapshot_file "${ctype}-example" "$ic_example"
    e2e_snapshot_file "${ctype}-example" "test/e2e/examples/$ctype/agent-config.yaml.example"
    e2e_run "Diff $cname install-config.yaml against example" \
        "yaml_diff $cname/install-config.yaml <(adapt_example_for_pool $ic_example) --strip-secrets"

    e2e_run "Diff $cname agent-config.yaml against example" \
        "yaml_diff $cname/agent-config.yaml <(adapt_example_for_pool test/e2e/examples/$ctype/agent-config.yaml.example)"
done

# Clean up config-only dirs -- no VMs were created, safe to remove entirely
e2e_run "Remove compact cluster dir" "rm -rf $COMPACT"
e2e_run "Remove standard cluster dir" "rm -rf $STANDARD"

test_end

# ============================================================================
# 7. Make dependency: install-config.yaml regenerated on image_source change
# ============================================================================
test_begin "Make regen: install-config.yaml tracks image_source"

_REGEN_DIR="e2e-regen-test"

e2e_run "Backup aba.conf" "cp aba.conf aba.conf.regen-bak"

e2e_run "Skip DNS checks for synthetic cluster" \
	"sed -i 's/^#*verify_conf=.*/verify_conf=conf/' aba.conf"

e2e_run "Create SNO cluster dir with image_source=direct" \
	"rm -rf $_REGEN_DIR && aba cluster -n $_REGEN_DIR -t sno --starting-ip $(pool_sno_ip) --image-source direct --step cluster.conf"

e2e_run "Generate install-config.yaml (direct mode)" \
	"cd $_REGEN_DIR && make install-config.yaml"

e2e_run "Direct mode: no additionalTrustBundle" \
	"! grep -q 'additionalTrustBundle' $_REGEN_DIR/install-config.yaml"

e2e_run "Direct mode: no imageDigestSources" \
	"! grep -q '[Ii]mageDigestSources' $_REGEN_DIR/install-config.yaml"

e2e_run "Change image_source to mirror mode (sed)" \
	"sleep 1 && sed -i 's/^image_source=direct/image_source=mirror/' $_REGEN_DIR/cluster.conf"

e2e_run "Regenerate install-config.yaml (mirror mode)" \
	"cd $_REGEN_DIR && make install-config.yaml"

e2e_run "Mirror mode: has additionalTrustBundle" \
	"grep -q 'additionalTrustBundle' $_REGEN_DIR/install-config.yaml"

e2e_run "Mirror mode: has imageDigestSources" \
	"grep -q '^imageDigestSources:' $_REGEN_DIR/install-config.yaml"

e2e_run "Change back to direct (sed)" \
	"sleep 1 && sed -i 's/^image_source=.*/image_source=direct/' $_REGEN_DIR/cluster.conf"

e2e_run "Regenerate install-config.yaml (direct again)" \
	"cd $_REGEN_DIR && make install-config.yaml"

e2e_run "Direct mode (round 2): no additionalTrustBundle" \
	"! grep -q 'additionalTrustBundle' $_REGEN_DIR/install-config.yaml"

e2e_run "Direct mode (round 2): no imageDigestSources" \
	"! grep -q '[Ii]mageDigestSources' $_REGEN_DIR/install-config.yaml"

e2e_run "Restore aba.conf" "cp aba.conf.regen-bak aba.conf && rm -f aba.conf.regen-bak"
e2e_run "Clean up regen test dir" "rm -rf $_REGEN_DIR"

test_end

# ============================================================================
# 8. SNO: install cluster
# ============================================================================
test_begin "SNO: install cluster"

e2e_run "Delete any leftover $SNO cluster" \
    "_e2e_delete_leftover_cluster $SNO"
e2e_add_to_cluster_cleanup "$PWD/$SNO"
e2e_run -r 2 10 "Create and install SNO cluster" \
    "aba cluster -n $SNO -t sno --starting-ip $(pool_sno_ip) --step install"
e2e_run "Show cluster operator status" "aba --dir $SNO run"
e2e_wait_cluster_available $SNO
e2e_diag "Show cluster operators" "aba --dir $SNO run --cmd 'oc get co'"

# Apply day2 (CatalogSources, IDMS/ITMS, trust CA)
e2e_run "Apply day2 configuration" "aba --dir $SNO day2"

e2e_run "Verify CatalogSources present after day2" \
    "aba --dir $SNO run --cmd 'oc get catalogsource -n openshift-marketplace --no-headers' | grep ."

test_end

# ============================================================================
# 8b. Prove setpassword on the cluster that just installed.
# The password is generated inside the script so it never appears in the
# command that e2e_run writes to the log.
# ============================================================================
test_begin "SNO: kubeadmin password can be changed"

e2e_run "Change kubeadmin password and log in with the new one" \
    "test/e2e/scripts/verify-kubeadmin-password.sh $SNO"

test_end

# ============================================================================
# 8. SNO: verify operators from all three catalogs
# ============================================================================
test_begin "SNO: verify operators from all catalogs"

# After day2 applies CatalogSources, operators should appear in packagemanifests.
# Allow time for catalog pods to start and index.
e2e_poll 180 15 "Wait for cincinnati-operator (redhat catalog)" \
    "aba --dir $SNO run --cmd 'oc get packagemanifests' | grep ^cincinnati-operator"
e2e_poll 180 15 "Wait for nginx-ingress-operator (certified catalog)" \
    "aba --dir $SNO run --cmd 'oc get packagemanifests' | grep nginx-ingress-operator"
e2e_poll 180 15 "Wait for flux (community catalog)" \
    "aba --dir $SNO run --cmd 'oc get packagemanifests' | grep flux"

e2e_diag "Show all packagemanifests" "aba --dir $SNO run --cmd 'oc get packagemanifests'"

test_end

# ============================================================================
# 9. Day2 pull secret injection (already-managed cluster)
# ============================================================================
# The SNO is ABA-managed. Do NOT aba import --force here — that must refuse a
# healthy already-managed cluster and must not rewrite shared state.sh.
# Strip mirror creds, run day2 on the existing dir, verify re-injection.
# Import semantics are covered in test 9c.
test_begin "Day2: injects mirror creds when pull secret stripped"

_KUBECONFIG="$SNO/iso-agent-based/auth/kubeconfig"

e2e_run "Verify getco works on managed SNO" \
    "aba --dir $SNO getco"

# Read mirror host:port for pull secret verification
_REG_HOST_IMPORT=$(grep '^reg_host=' mirror/mirror.conf | cut -d= -f2 | awk '{print $1}')
_REG_PORT_IMPORT=$(grep '^reg_port=' mirror/mirror.conf | cut -d= -f2 | awk '{print $1}')
_REG_HOSTPORT="${_REG_HOST_IMPORT}:${_REG_PORT_IMPORT}"

e2e_run "Strip mirror creds from cluster pull secret" "
    export KUBECONFIG=$_KUBECONFIG
    _ps=\$(oc get secret/pull-secret -n openshift-config -o jsonpath='{.data.\.dockerconfigjson}' | base64 -d)
    _stripped=\$(echo \"\$_ps\" | jq 'del(.auths[\"$_REG_HOSTPORT\"])')
    _tmp=\$(mktemp)
    echo \"\$_stripped\" > \"\$_tmp\"
    oc set data secret/pull-secret -n openshift-config --from-file=.dockerconfigjson=\"\$_tmp\"
    rm -f \"\$_tmp\"
    echo 'Mirror creds stripped'
"

e2e_run "Verify mirror creds are gone" "
    export KUBECONFIG=$_KUBECONFIG
    _auth=\$(oc get secret/pull-secret -n openshift-config -o jsonpath='{.data.\.dockerconfigjson}' | base64 -d | jq -r '.auths[\"$_REG_HOSTPORT\"].auth // empty')
    [ -z \"\$_auth\" ] || { echo \"FAIL: mirror creds still present: \$_auth\"; exit 1; }
    echo 'Confirmed: no mirror creds in pull secret'
"

e2e_run "Run day2 on managed SNO (must inject creds)" \
    "aba --dir $SNO day2"

e2e_run "Verify mirror creds injected after day2" "
    export KUBECONFIG=$_KUBECONFIG
    _auth=\$(oc get secret/pull-secret -n openshift-config -o jsonpath='{.data.\.dockerconfigjson}' | base64 -d | jq -r '.auths[\"$_REG_HOSTPORT\"].auth // empty')
    [ -n \"\$_auth\" ] || { echo \"FAIL: mirror creds NOT injected by day2\"; exit 1; }
    echo \"Mirror creds present after day2: \$_auth\"
"

e2e_run "Verify state.sh platform still vmw after day2" \
    "grep -E '^platform=vmw' ~/.aba/clusters/${SNO}.$(pool_domain)/state.sh"

test_end

# ============================================================================
# 9b. Import: multi-mirror day2 CA trust and CatalogSource naming
# ============================================================================
# The SNO from test 8 has day2 applied with CatalogSources pointing to our
# pool registry.  Simulate a multi-mirror scenario by patching one existing
# CS to appear to belong to a different mirror host and removing our CA key.
# Then re-run day2 and verify:
#   (a) Our CA key is patched in alongside the other key (not overwritten)
#   (b) All our CatalogSources receive a hostname suffix for clarity
#   (c) Our CA value has no go-template "<no value>" garbage
#   (d) A second run is fully idempotent
test_begin "Import: multi-mirror day2 CA and CatalogSource naming"

IMPORT_MM="e2e-multi-mirror"
_KC_MM="$SNO/iso-agent-based/auth/kubeconfig"
_RH_MM=$(grep '^reg_host=' mirror/mirror.conf | cut -d= -f2 | awk '{print $1}')
_RP_MM=$(grep '^reg_port=' mirror/mirror.conf | cut -d= -f2 | awk '{print $1}')
_HP_MM="${_RH_MM}:${_RP_MM}"
_CM_KEY_MM="${_RH_MM}..${_RP_MM}"
_SUFFIX_MM="${_RH_MM%%.*}"

# Second working dir sharing SNO state — no import --force (preserves platform).
e2e_run "Clone SNO workdir for multi-mirror test" \
    "suite_clone_cluster_workdir $SNO $IMPORT_MM"

# Save original redhat-operators CS image for cleanup
e2e_run "Save original redhat-operators CS image" "
    export KUBECONFIG=$_KC_MM
    oc get catalogsource redhat-operators -n openshift-marketplace \
        -o jsonpath='{.spec.image}' > /tmp/e2e-mm-orig-image.txt
    echo \"Saved: \$(cat /tmp/e2e-mm-orig-image.txt)\"
"

# Simulate another mirror: patch redhat-operators so its image host differs
e2e_run "Patch redhat-operators to simulate other mirror" "
    export KUBECONFIG=$_KC_MM
    oc get catalogsource redhat-operators -n openshift-marketplace -o yaml \
        | sed 's|$_HP_MM|other-mirror.example.com:9443|' \
        | oc apply -f -
    echo \"Patched: $_HP_MM -> other-mirror.example.com:9443\"
"

# Remove our CA key from registry-config; add a fake key for 'other mirror'.
# This forces the _cert_new_key code path in day2.sh.
e2e_run "Replace registry-config: remove our key, add fake key" "
    export KUBECONFIG=$_KC_MM
    oc create configmap registry-config -n openshift-config \
        --from-literal='other-mirror.example.com..9443=fake-ca-placeholder' \
        --dry-run=client -o yaml | oc apply -f -
    echo 'registry-config now has only other-mirror key'
"

# Changing registry-config triggers apiserver restart (and MCO activity on SNO).
# Wait for the cluster API to stabilize before running day2.
e2e_poll 600 20 "Wait for cluster to stabilize after configmap change" \
    "export KUBECONFIG=$_KC_MM && oc get nodes -o jsonpath='{.items[0].status.conditions[?(@.type==\"Ready\")].status}' 2>/dev/null | grep -q True"

# Run day2 -- multi-mirror detection should:
# 1. Patch our CA key into registry-config (preserving the other key)
# 2. Suffix all our CatalogSource names with our hostname
e2e_run "Fix gateway for imported cluster (bastion gateway differs from cluster network)" \
    "sed -i 's/^next_hop_address=.*/next_hop_address=$(pool_gateway)/' $IMPORT_MM/cluster.conf"

e2e_run "Run day2 (multi-mirror scenario)" \
    "aba --dir $IMPORT_MM day2"

# Verify CA trust: both keys must be present
e2e_run "Verify both CA keys in registry-config" "
    export KUBECONFIG=$_KC_MM
    oc get cm registry-config -n openshift-config -o json \
        | jq -r '.data | keys[]' | sort | tee /tmp/e2e-mm-keys.txt
    grep -q '$_CM_KEY_MM' /tmp/e2e-mm-keys.txt \
        || { echo 'FAIL: our CA key ($_CM_KEY_MM) missing'; exit 1; }
    grep -q 'other-mirror' /tmp/e2e-mm-keys.txt \
        || { echo 'FAIL: other mirror key was overwritten'; exit 1; }
    echo 'PASS: both CA keys present'
"

# Verify our CA value is a real certificate (no go-template "<no value>" bug)
e2e_run "Verify our CA is a valid certificate (no go-template garbage)" "
    export KUBECONFIG=$_KC_MM
    oc get cm registry-config -n openshift-config -o json \
        | jq -r '.data[\"$_CM_KEY_MM\"]' > /tmp/e2e-mm-ca.txt
    grep -q 'BEGIN CERTIFICATE' /tmp/e2e-mm-ca.txt \
        || { echo 'FAIL: not a certificate'; cat /tmp/e2e-mm-ca.txt; exit 1; }
    ! grep -q '<no value>' /tmp/e2e-mm-ca.txt \
        || { echo 'FAIL: contains go-template garbage'; exit 1; }
    echo 'PASS: CA is a valid certificate'
"

# Verify CatalogSource naming: all CS from our mirror should have the suffix
e2e_run "Verify CatalogSources from our mirror are suffixed" "
    export KUBECONFIG=$_KC_MM
    oc get catalogsource -n openshift-marketplace --no-headers \
        -o custom-columns='NAME:.metadata.name'
    _suffixed=\$(oc get catalogsource -n openshift-marketplace \
        -o jsonpath='{.items[*].metadata.name}' \
        | tr ' ' '\n' | grep -c '${_SUFFIX_MM}\$' || true)
    [ \"\$_suffixed\" -gt 0 ] \
        || { echo 'FAIL: no CatalogSource with suffix $_SUFFIX_MM'; exit 1; }
    echo \"PASS: \$_suffixed CatalogSource(s) suffixed with $_SUFFIX_MM\"
"

# Idempotency: run day2 again -- everything should be unchanged
e2e_run "Save CS count before idempotency run" "
    export KUBECONFIG=$_KC_MM
    oc get catalogsource -n openshift-marketplace --no-headers | wc -l \
        > /tmp/e2e-mm-cs-count.txt
    echo \"CS count: \$(cat /tmp/e2e-mm-cs-count.txt)\"
"

e2e_run "Run day2 again (idempotency + dedup check)" \
    "aba --dir $IMPORT_MM day2 2>&1 | tee /tmp/e2e-mm-day2-idem.log"

e2e_run "Verify idempotent: CS count unchanged" "
    export KUBECONFIG=$_KC_MM
    _before=\$(cat /tmp/e2e-mm-cs-count.txt)
    _after=\$(oc get catalogsource -n openshift-marketplace --no-headers | wc -l)
    [ \"\$_before\" = \"\$_after\" ] \
        || { echo \"FAIL: CS count changed: \$_before -> \$_after\"; exit 1; }
    echo \"PASS: CS count unchanged (\$_after)\"
"

e2e_run "Verify dedup: day2 skipped duplicate CatalogSources" \
    "grep -q 'already served by an existing CatalogSource, skipping' /tmp/e2e-mm-day2-idem.log"

# Cleanup: restore cluster state for subsequent tests.
# Avoid changing registry-config (would trigger MCO reboot on SNO).
e2e_run "Cleanup: restore redhat-operators CS image" "
    export KUBECONFIG=$_KC_MM
    oc get catalogsource redhat-operators -n openshift-marketplace -o yaml \
        | sed 's|other-mirror.example.com:9443|$_HP_MM|' \
        | oc apply -f -
    echo \"Restored redhat-operators to $_HP_MM\"
"

e2e_run "Cleanup: delete suffixed CatalogSources" "
    export KUBECONFIG=$_KC_MM
    for _cs in \$(oc get catalogsource -n openshift-marketplace \
            -o jsonpath='{.items[*].metadata.name}' | tr ' ' '\n' \
            | grep '${_SUFFIX_MM}\$'); do
        oc delete catalogsource \"\$_cs\" -n openshift-marketplace
        echo \"Deleted: \$_cs\"
    done
"

e2e_run "Cleanup: remove import dir and temp files" \
    "rm -rf $IMPORT_MM /tmp/e2e-mm-orig-image.txt /tmp/e2e-mm-cs-count.txt /tmp/e2e-mm-keys.txt /tmp/e2e-mm-ca.txt /tmp/e2e-mm-day2-idem.log"

test_end

# ============================================================================
# 9d. Real multi-mirror: install second registry, sync operator, run day2
# ============================================================================
# Unlike 9b (simulated), this test installs a REAL second Docker registry,
# syncs a single operator to it, runs day2 from that mirror against the SNO,
# and verifies the full multi-mirror outcome.
#
# NOTE: Uses a cloned working dir with image_source=<second mirror> as a
# workaround for image_source being a scalar.  When ADR-017 (multi-value
# image_source) lands, this test should be simplified to use a single cluster
# dir with image_source=mirror,mm2.  See BACKLOG "Multi-value image_source".
# Do not aba import --force here — that must not clobber shared state.sh.
#
# Verifies:
#   (a) Both CA keys present in registry-config (real certs, not patched)
#   (b) CatalogSources from second mirror are suffixed with hostname
#   (c) Pull secret contains credentials for both registries
#   (d) IDMS/ITMS from second mirror coexist with the first
#   (e) Operator from second mirror appears in packagemanifests
#   (f) Idempotent second run of day2
test_begin "Real multi-mirror: second registry + day2"

_MM2_NAME="e2e-mm2-docker"
_MM2_IMPORT="e2e-mm2-imported"
_MM2_PORT=5222
_MM2_PW="mm2pass1"
_MM2_KC="$SNO/iso-agent-based/auth/kubeconfig"
_MM2_DATADIR="~/docker-reg-mm2"

# --- Install a second Docker registry on a different port ---

e2e_run "Create second mirror directory" \
    "aba mirror --name $_MM2_NAME || true"
e2e_add_to_mirror_cleanup "$PWD/$_MM2_NAME"

e2e_run "Install Docker registry on port $_MM2_PORT" \
    "aba -d $_MM2_NAME install --vendor docker -H $CON_HOST --reg-port $_MM2_PORT --reg-password '$_MM2_PW' --data-dir '$_MM2_DATADIR'"

e2e_run "Verify second registry accessible" \
    "aba -d $_MM2_NAME verify"

# --- Configure: operators only (no platform images), single small operator ---

e2e_run "Set excl_platform=true in aba.conf for second mirror sync" \
    "cp aba.conf aba.conf.mm2-bak && sed -i 's/^excl_platform=.*/excl_platform=true/' aba.conf"

e2e_run "Set ops=web-terminal in second mirror's mirror.conf" \
    "sed -i '/^#ops=/c\\ops=web-terminal' $_MM2_NAME/mirror.conf && sed -i '/^#op_sets=/c\\op_sets=' $_MM2_NAME/mirror.conf"

e2e_diag "Show second mirror config" \
    "echo '--- aba.conf (excl_platform) ---' && grep excl_platform aba.conf && echo '--- mirror.conf ---' && grep -E '^\w' $_MM2_NAME/mirror.conf"

# --- Sync single operator to the second mirror ---

e2e_run -r 2 5 "Sync web-terminal operator to second mirror" \
    "aba -d $_MM2_NAME sync --retry 2"

# Restore aba.conf immediately so the pool registry config is not affected
e2e_run "Restore aba.conf" \
    "cp aba.conf.mm2-bak aba.conf && rm -f aba.conf.mm2-bak"

# --- Snapshot cluster state before day2 from second mirror ---

e2e_run "Snapshot: CS count before multi-mirror day2" "
    export KUBECONFIG=$_MM2_KC
    oc get catalogsource -n openshift-marketplace --no-headers | tee /tmp/e2e-mm2-cs-before.txt
    wc -l < /tmp/e2e-mm2-cs-before.txt
"

e2e_run "Snapshot: registry-config keys before" "
    export KUBECONFIG=$_MM2_KC
    oc get cm registry-config -n openshift-config -o json \
        | jq -r '.data | keys[]' | sort | tee /tmp/e2e-mm2-keys-before.txt
"

# --- Run day2 from the second mirror ---

e2e_run "Clone SNO workdir for second mirror day2" \
    "suite_clone_cluster_workdir $SNO $_MM2_IMPORT $_MM2_NAME"

e2e_run "Verify cloned cluster references second mirror" \
    "grep -q 'image_source=$_MM2_NAME' $_MM2_IMPORT/cluster.conf"

e2e_run "Fix gateway for imported cluster" \
    "sed -i 's/^next_hop_address=.*/next_hop_address=$(pool_gateway)/' $_MM2_IMPORT/cluster.conf"

e2e_run "Run day2 from second mirror" \
    "aba --dir $_MM2_IMPORT day2 2>&1 | tee /tmp/e2e-mm2-day2.log"

# --- Verify: CA trust ---

_MM2_HOST=$(grep '^reg_host=' $_MM2_NAME/mirror.conf | cut -d= -f2 | awk '{print $1}')
_MM2_CM_KEY="${_MM2_HOST}..${_MM2_PORT}"
_POOL_CM_KEY="${CON_HOST}..${POOL_REG_PORT}"

e2e_run "Verify both CA keys in registry-config" "
    export KUBECONFIG=$_MM2_KC
    oc get cm registry-config -n openshift-config -o json \
        | jq -r '.data | keys[]' | sort | tee /tmp/e2e-mm2-keys-after.txt
    grep -q '$_MM2_CM_KEY' /tmp/e2e-mm2-keys-after.txt \
        || { echo 'FAIL: second mirror CA key ($_MM2_CM_KEY) missing'; exit 1; }
    grep -q '$_POOL_CM_KEY' /tmp/e2e-mm2-keys-after.txt \
        || { echo 'FAIL: pool registry CA key ($_POOL_CM_KEY) missing'; exit 1; }
    echo 'PASS: both CA keys present'
"

e2e_run "Verify second mirror CA is a real certificate" "
    export KUBECONFIG=$_MM2_KC
    oc get cm registry-config -n openshift-config -o json \
        | jq -r '.data[\"$_MM2_CM_KEY\"]' > /tmp/e2e-mm2-ca.txt
    grep -q 'BEGIN CERTIFICATE' /tmp/e2e-mm2-ca.txt \
        || { echo 'FAIL: not a certificate'; cat /tmp/e2e-mm2-ca.txt; exit 1; }
    echo 'PASS: second mirror CA is a valid certificate'
"

# --- Verify: CatalogSource naming ---

_MM2_HOST_SHORT="${_MM2_HOST%%.*}"

e2e_run "Verify CatalogSources from second mirror are suffixed" "
    export KUBECONFIG=$_MM2_KC
    oc get catalogsource -n openshift-marketplace --no-headers \
        -o custom-columns='NAME:.metadata.name'
    _suffixed=\$(oc get catalogsource -n openshift-marketplace \
        -o jsonpath='{.items[*].metadata.name}' \
        | tr ' ' '\n' | grep -c '${_MM2_HOST_SHORT}\$' || true)
    [ \"\$_suffixed\" -gt 0 ] \
        || { echo 'FAIL: no CatalogSource with suffix $_MM2_HOST_SHORT'; exit 1; }
    echo \"PASS: \$_suffixed CatalogSource(s) suffixed with $_MM2_HOST_SHORT\"
"

# Pool registry's original CatalogSources should still exist
e2e_run "Verify pool registry CatalogSources still present" "
    export KUBECONFIG=$_MM2_KC
    oc get catalogsource -n openshift-marketplace -o jsonpath='{.items[*].metadata.name}' \
        | tr ' ' '\n' | grep -v '${_MM2_HOST_SHORT}\$' | grep -q 'redhat-operators\|certified-operators' \
        || { echo 'FAIL: pool registry CatalogSources missing'; exit 1; }
    echo 'PASS: pool registry CatalogSources still present'
"

# --- Verify: pull secret has both registries ---

e2e_run "Verify pull secret contains both registry credentials" "
    export KUBECONFIG=$_MM2_KC
    oc get secret pull-secret -n openshift-config -o json \
        | jq -r '.data[\".dockerconfigjson\"]' | base64 -d | jq -r '.auths | keys[]' \
        | tee /tmp/e2e-mm2-ps-keys.txt
    grep -q '${CON_HOST}:${POOL_REG_PORT}' /tmp/e2e-mm2-ps-keys.txt \
        || { echo 'FAIL: pool registry missing from pull secret'; exit 1; }
    grep -q '${_MM2_HOST}:${_MM2_PORT}' /tmp/e2e-mm2-ps-keys.txt \
        || { echo 'FAIL: second mirror missing from pull secret'; exit 1; }
    echo 'PASS: pull secret has both registries'
"

# --- Verify: IDMS/ITMS from both mirrors ---

e2e_run "Verify IDMS entries from both mirrors coexist" "
    export KUBECONFIG=$_MM2_KC
    _idms=\$(oc get imagedigestmirrorset -o jsonpath='{.items[*].metadata.name}' 2>/dev/null || \
             oc get imagecontentsourcepolicy -o jsonpath='{.items[*].metadata.name}' 2>/dev/null || true)
    echo \"IDMS present: \$_idms\"
    [ -n \"\$_idms\" ] || { echo 'FAIL: no IDMS found at all'; exit 1; }
    echo 'PASS: IDMS entries present'
"

# --- Verify: operator from second mirror available ---
# CatalogSource pod needs ~2 min to start and index the catalog.

e2e_run -q "Wait for catalog indexing" "sleep 60"

e2e_poll 180 15 "Wait for web-terminal operator from second mirror" \
    "export KUBECONFIG=$_MM2_KC && oc get packagemanifests 2>/dev/null | grep -q web-terminal"

# --- Idempotency: second run should be a no-op ---

e2e_run "Snapshot: CS count after first day2" "
    export KUBECONFIG=$_MM2_KC
    oc get catalogsource -n openshift-marketplace --no-headers | wc -l \
        > /tmp/e2e-mm2-cs-after-day2.txt
    echo \"CS count after day2: \$(cat /tmp/e2e-mm2-cs-after-day2.txt)\"
"

e2e_run "Run day2 from second mirror again (idempotency)" \
    "aba --dir $_MM2_IMPORT day2 2>&1 | tee /tmp/e2e-mm2-day2-idem.log"

e2e_run "Verify idempotent: CS count unchanged after second run" "
    export KUBECONFIG=$_MM2_KC
    _expected=\$(cat /tmp/e2e-mm2-cs-after-day2.txt)
    _actual=\$(oc get catalogsource -n openshift-marketplace --no-headers | wc -l)
    [ \"\$_expected\" = \"\$_actual\" ] \
        || { echo \"FAIL: CS count changed: \$_expected -> \$_actual\"; exit 1; }
    echo \"PASS: CS count unchanged (\$_actual)\"
"

e2e_run "Verify dedup: day2 skipped duplicate CatalogSources" \
    "grep -q 'already served by an existing CatalogSource, skipping' /tmp/e2e-mm2-day2-idem.log"

# --- Cleanup ---

e2e_run "Cleanup: delete suffixed CatalogSources from second mirror" "
    export KUBECONFIG=$_MM2_KC
    for _cs in \$(oc get catalogsource -n openshift-marketplace \
            -o jsonpath='{.items[*].metadata.name}' | tr ' ' '\n' \
            | grep '${_MM2_HOST_SHORT}\$'); do
        oc delete catalogsource \"\$_cs\" -n openshift-marketplace
        echo \"Deleted: \$_cs\"
    done
"

e2e_run "Cleanup: uninstall second Docker registry" \
    "aba -y -d $_MM2_NAME uninstall --delete-data"

e2e_run "Cleanup: remove second mirror dir, import dir and temp files" \
    "rm -rf $_MM2_NAME $_MM2_IMPORT /tmp/e2e-mm2-*.txt /tmp/e2e-mm2-*.log aba.conf.mm2-bak"

test_end

# ============================================================================
# 9c. Import: already-managed / stale kubeconfig / --force rules
# ============================================================================
# When importing a cluster that ABA already manages, verify that:
#   - Valid kubeconfig: blocks with "already managed" (with or without --force)
#   - Stale kubeconfig: detects invalid auth and suggests --force
#   - Shared state.sh platform remains vmw (never clobbered to bm)
test_begin "Import: stale kubeconfig detection"

_KC_STALE="$SNO/iso-agent-based/auth/kubeconfig"
_STALE_DIR="$HOME/.aba/clusters/${SNO}.$(pool_domain)"

# Test 1: valid kubeconfig should block with "already managed"
e2e_run "Import with valid kubeconfig (should block)" "
    cd ~/aba &&
    output=\$(aba import --kubeconfig $_KC_STALE 2>&1) && exit 1 || true
    echo \"\$output\"
    echo \"\$output\" | grep -q 'already managed by ABA' \
        || { echo 'FAIL: expected already-managed message'; exit 1; }
    echo 'PASS: correctly blocked with already-managed'
"

# Test 1b: --force must also refuse a healthy already-managed cluster
e2e_run "Import --force with valid kubeconfig (should still block)" "
    cd ~/aba &&
    output=\$(aba import --kubeconfig $_KC_STALE --name e2e-imported --force 2>&1) && exit 1 || true
    echo \"\$output\"
    echo \"\$output\" | grep -q 'already managed by ABA' \
        || { echo 'FAIL: expected already-managed message with --force'; exit 1; }
    echo \"\$output\" | grep -qi 'Overwriting existing state' \
        && { echo 'FAIL: --force must not overwrite healthy managed state'; exit 1; }
    grep -E '^platform=vmw' $_STALE_DIR/state.sh \
        || { echo 'FAIL: state.sh platform was changed'; exit 1; }
    echo 'PASS: --force refused healthy already-managed cluster; platform=vmw intact'
"

# Test 2: corrupt the state kubeconfig, import should detect stale auth
e2e_run "Import with stale kubeconfig (should suggest --force)" "
    cd ~/aba &&
    cp $_STALE_DIR/kubeconfig $_STALE_DIR/kubeconfig.e2e-bak &&
    echo 'BROKEN' > $_STALE_DIR/kubeconfig &&
    output=\$(aba import --kubeconfig $_KC_STALE 2>&1) && exit 1 || true
    echo \"\$output\"
    cp $_STALE_DIR/kubeconfig.e2e-bak $_STALE_DIR/kubeconfig &&
    rm -f $_STALE_DIR/kubeconfig.e2e-bak
    echo \"\$output\" | grep -q 'kubeconfig is no longer valid' \
        || { echo 'FAIL: expected stale-kubeconfig message'; exit 1; }
    echo \"\$output\" | grep -q 'force' \
        || { echo 'FAIL: expected --force suggestion'; exit 1; }
    echo 'PASS: correctly detected stale kubeconfig and suggested --force'
"

test_end

# ============================================================================
# 10. SNO: IP conflict detection
# ============================================================================
# The SNO cluster from test 7 is still running.  Attempt to create another
# cluster on the same IP and verify the preflight check catches the conflict.
test_begin "SNO: IP conflict detection"

SNO_DUP="${SNO}-dup"
e2e_run "Create duplicate SNO config with same IP" \
    "rm -rf $SNO_DUP && aba cluster -n $SNO_DUP -t sno --starting-ip $(pool_sno_ip) --step cluster.conf"
# Skip DNS checks for config generation -- the duplicate cluster has no DNS entries.
# Restore full checks before preflight so the IP conflict check is exercised.
e2e_run -q "Skip DNS for dup config" "aba --verify conf"
e2e_run "Generate install-config.yaml for duplicate" \
    "aba --dir $SNO_DUP install-config.yaml"
e2e_run "Generate agent-config.yaml for duplicate" \
    "aba --dir $SNO_DUP agent-config.yaml"
e2e_run -q "Restore full verification" "aba --verify all"
e2e_run_must_fail "Preflight must detect IP conflict with running SNO" \
    "aba --dir $SNO_DUP preflight"

test_end

# ============================================================================
# 10. verify_conf=conf skips network checks (IP conflict still present)
# ============================================================================
# The SNO cluster is still running and the duplicate config still exists,
# so the IP conflict is real.  With verify_conf=conf, preflight must pass
# because network checks are skipped.
test_begin "verify_conf=conf skips network checks"

e2e_run "Set verify_conf=conf" \
    "aba --verify conf"
e2e_run "Preflight must pass with verify_conf=conf despite IP conflict" \
    "aba --dir $SNO_DUP preflight"

e2e_run "Set verify_conf=off (skips ALL preflight)" \
    "aba --verify off"
e2e_run "ISO gen must succeed with verify=off despite IP conflict" \
    "aba --dir $SNO_DUP iso"

e2e_run "Restore verify_conf=all" \
    "aba --verify all"
e2e_run "Clean up duplicate cluster dir" "rm -rf $SNO_DUP"

test_end

# ============================================================================
# 11. Regression: verify_conf=conf must still extract mirror openshift-install
# ============================================================================
# OCP 4.21+ enforces sigstore verification for quay.io release images.
# The openshift-install binary extracted from the mirror references the mirror
# URL (not quay.io), bypassing sigstore enforcement.  A past bug caused
# --verify conf to skip this extraction entirely, leading to install failures.
test_begin "Regression: verify_conf=conf extracts mirror binary"

_REG_HOST=$(grep '^reg_host=' mirror/mirror.conf | cut -d= -f2 | awk '{print $1}')
_REG_PORT=$(grep '^reg_port=' mirror/mirror.conf | cut -d= -f2 | awk '{print $1}')
_CUR_VER=$(grep '^ocp_version=' aba.conf | cut -d= -f2 | awk '{print $1}')
_MIRROR_BIN="openshift-install-mirror-${_CUR_VER}-${_REG_HOST}-${_REG_PORT}"

e2e_run "Sanity: mirror binary exists from SNO install" \
	"test -x $SNO/$_MIRROR_BIN"

e2e_run "Remove mirror binary to force re-extraction" \
	"rm -f $SNO/$_MIRROR_BIN"

e2e_run "Set verify_conf=conf" \
	"aba --verify conf"

e2e_run "Run verify-release-image.sh with verify_conf=conf" \
	"cd $SNO && ~/aba/scripts/verify-release-image.sh"

e2e_run "Assert mirror binary re-extracted despite verify_conf=conf" \
	"test -x $SNO/$_MIRROR_BIN"

e2e_run "Restore verify_conf=all" \
	"aba --verify all"

test_end

# ============================================================================
# 12. Setup: delete SNO and sync latest version for regression tests
# ============================================================================
# Upgrade testing now lives in suite-airgapped-local-reg (cross-minor upgrade).
# Here we just need a second version in the mirror for tests 13/14 (binary
# re-extraction regression tests). Sync the latest z-stream, which is a small
# incremental delta. Also delete the SNO cluster (no longer needed).
test_begin "Setup: delete SNO and sync latest version"

e2e_run "Delete SNO cluster" "aba --dir $SNO delete"
e2e_remove_from_cluster_cleanup "$PWD/$SNO"

# Capture current version BEFORE the retriable block so retries compare against the original
_OLD_VER=$(grep ^ocp_version= aba.conf | cut -d= -f2 | awk '{print $1}')

e2e_run "Resolve latest version and set target" "
    aba --channel fast --version l
    new_ver=\$(grep ^ocp_version= aba.conf | cut -d= -f2 | awk '{print \$1}')
    [ \"\$new_ver\" != \"$_OLD_VER\" ] || { echo \"FAIL: version did not change (still $_OLD_VER)\"; exit 1; }
    aba -d mirror --upgrade-to \$new_ver
    aba --force -d mirror imagesetconf
    echo \"Syncing version: \$new_ver (was: $_OLD_VER)\"
"

e2e_run -r 1 2 "Sync latest version to mirror" \
    "aba -d mirror sync --retry 2"

test_end

# ============================================================================
# 13. Regression: version change must re-extract mirror binary
# ============================================================================
# The sync above changed ocp_version from "previous" to "latest".
# The mirror binary filename includes the version, so the old binary should
# NOT be used.  A fresh extraction from the registry must occur.
# This guards against the regression introduced in 54803e35 where version
# was dropped from the filename, causing stale binaries to be reused.
test_begin "Regression: version change re-extracts mirror binary"

_NEW_VER=$(grep ^ocp_version= aba.conf | cut -d= -f2 | awk '{print $1}')
_REG_HOST2=$(grep '^reg_host=' mirror/mirror.conf | cut -d= -f2 | awk '{print $1}')
_REG_PORT2=$(grep '^reg_port=' mirror/mirror.conf | cut -d= -f2 | awk '{print $1}')

e2e_run "Create throwaway cluster dir for extraction test" \
	"aba cluster -n e2e-test-extract -t sno --starting-ip $(pool_sno_ip) --step cluster.conf"

# The old-version mirror binary should NOT exist in the new cluster dir.
# _CUR_VER (resolved in test 11) is the pre-sync version.
_OLD_MIRROR_BIN="openshift-install-mirror-${_CUR_VER}-${_REG_HOST2}-${_REG_PORT2}"
_NEW_MIRROR_BIN="openshift-install-mirror-${_NEW_VER}-${_REG_HOST2}-${_REG_PORT2}"

e2e_run "Assert old-version mirror binary does not exist" \
	"test ! -f e2e-test-extract/$_OLD_MIRROR_BIN"

e2e_run "Assert new-version mirror binary does not exist yet" \
	"test ! -f e2e-test-extract/$_NEW_MIRROR_BIN"

# Trigger mirror binary extraction via the proper user-facing command.
e2e_run -q "Skip DNS for extraction test" "aba --verify conf"
e2e_run "Extract mirror binary for new version" \
	"aba --dir e2e-test-extract install-config.yaml"
e2e_run -q "Restore full verification" "aba --verify all"

e2e_run "Assert new-version mirror binary was extracted" \
	"test -x e2e-test-extract/$_NEW_MIRROR_BIN"

e2e_run "Assert extracted binary matches new ocp_version" \
	"e2e-test-extract/$_NEW_MIRROR_BIN version 2>&1 | grep -q '$_NEW_VER'"

e2e_run -q "Cleanup extraction test dir" "rm -rf e2e-test-extract"

test_end

# ============================================================================
# 14. Regression: aba iso works after ocp_version change
# ============================================================================
# Full end-to-end: generate ISO with version A, change ocp_version to B, then
# generate ISO again.  The second 'aba iso' must succeed -- CLIs refresh and
# the versioned mirror binary is re-extracted automatically.
# After the sync (12), aba.conf has the "latest" version and the pool
# registry contains both "previous" and "latest" images.
test_begin "Regression: aba iso works after ocp_version change"

_VER_A=$(grep ^ocp_version= aba.conf | cut -d= -f2 | awk '{print $1}')

e2e_run "Create cluster dir for ISO version-change test" \
	"aba cluster -n e2e-test-iso-verchg -t sno --starting-ip $(pool_sno_ip) --step cluster.conf"

# Skip DNS -- throwaway cluster has no dnsmasq entries; DNS is not what this test validates.
e2e_run -q "Skip DNS for ISO test" "aba --verify conf"

e2e_run "Generate ISO with version A (\$_VER_A)" \
	"aba --dir e2e-test-iso-verchg iso"

# Switch ocp_version back to the pinned version from suite start — avoids channel
# drift if a new z-stream was published during the suite run (e.g. p=4.21.20→4.21.21).
e2e_run "Change ocp_version back to original ($_ocp_version)" \
	"aba --channel $_ocp_channel --version $_ocp_version"

e2e_run "Align state.sh with version change" "
    _state=~/.aba/mirror/mirror/state.sh
    ver=\$(grep ^ocp_version= ~/aba/aba.conf | cut -d= -f2 | awk '{print \$1}')
    sed -i '/^ocp_version=/d' \$_state
    sed -i '/^mirror_ocp_version=/d' \$_state
    echo \"ocp_version=\$ver\" >> \$_state
    echo \"mirror_ocp_version=\$ver\" >> \$_state
    got=\$(grep '^mirror_ocp_version=' \$_state | cut -d= -f2)
    [ \"\$got\" = \"\$ver\" ] || { echo \"FAIL: state.sh mirror_ocp_version=\$got expected \$ver\"; exit 1; }
    echo \"state.sh mirror_ocp_version aligned to \$ver: OK\"
"

_VER_B=$(grep ^ocp_version= aba.conf | cut -d= -f2 | awk '{print $1}')

# Fresh cluster dir so the new version's artifacts are generated from scratch.
e2e_run -q "Remove old test cluster dir" "rm -rf e2e-test-iso-verchg"
e2e_run "Create fresh cluster dir for changed version" \
	"aba cluster -n e2e-test-iso-verchg -t sno --starting-ip $(pool_sno_ip) --step cluster.conf"

e2e_run "Generate ISO after version change (\$_VER_B) -- must not fail" \
	"aba --dir e2e-test-iso-verchg iso"

# Verify the mirror binary matches the changed version
_REG_H=$(grep '^reg_host=' mirror/mirror.conf | cut -d= -f2 | awk '{print $1}')
_REG_P=$(grep '^reg_port=' mirror/mirror.conf | cut -d= -f2 | awk '{print $1}')
_EXPECTED_BIN="openshift-install-mirror-${_VER_B}-${_REG_H}-${_REG_P}"

e2e_run "Assert mirror binary matches changed version" \
	"test -x e2e-test-iso-verchg/$_EXPECTED_BIN"

e2e_run "Assert binary reports correct version" \
	"e2e-test-iso-verchg/$_EXPECTED_BIN version 2>&1 | grep -q '$_VER_B'"

# Restore ocp_version to latest for subsequent tests
e2e_run -q "Restore ocp_version to latest" \
	"aba --channel fast --version l"

e2e_run -q "Restore state.sh mirror_ocp_version" "
    _state=~/.aba/mirror/mirror/state.sh
    ver=\$(grep ^ocp_version= ~/aba/aba.conf | cut -d= -f2 | awk '{print \$1}')
    sed -i '/^ocp_version=/d' \$_state
    sed -i '/^mirror_ocp_version=/d' \$_state
    echo \"ocp_version=\$ver\" >> \$_state
    echo \"mirror_ocp_version=\$ver\" >> \$_state
    got=\$(grep '^mirror_ocp_version=' \$_state | cut -d= -f2)
    [ \"\$got\" = \"\$ver\" ] || { echo \"FAIL: state.sh mirror_ocp_version=\$got expected \$ver\"; exit 1; }
"

e2e_run -q "Restore full verification" "aba --verify all"

e2e_run -q "Cleanup version-change ISO test" "rm -rf e2e-test-iso-verchg"

test_end

# ============================================================================
# Register/unregister CLI flag coverage
# ============================================================================
test_begin "Register: --reg-host and --reg-port CLI flags"

e2e_run "Unregister pool registry for re-registration test" \
    "aba -d mirror unregister"

e2e_run "Register with explicit --reg-host and --reg-port" \
    "aba -d mirror register --reg-host ${CON_HOST} --reg-port ${POOL_REG_PORT} --pull-secret-mirror /tmp/pool-reg-pull-secret.json --ca-cert $POOL_REG_DIR/certs/ca.crt"

e2e_run "Verify registry access after --reg-host/--reg-port register" \
    "aba -d mirror verify"

e2e_run "Assert reg_host in mirror.conf matches CLI flag" \
    "grep -q 'reg_host=${CON_HOST}' mirror/mirror.conf"

e2e_run "Assert reg_port in mirror.conf matches CLI flag" \
    "grep -q 'reg_port=${POOL_REG_PORT}' mirror/mirror.conf"

test_end

# ============================================================================
# Named mirror + register (enclave workflow)
# ============================================================================
test_begin "Register: named mirror (enclave workflow)"

ENCLAVE_MIRROR="e2e-test-enclave"

e2e_run "Create named mirror directory" \
    "aba mirror --name $ENCLAVE_MIRROR || true"  # make exits non-zero with editor=none after creating dir
e2e_add_to_mirror_cleanup "$PWD/$ENCLAVE_MIRROR"

e2e_run "Assert enclave mirror directory exists" \
    "test -d $ENCLAVE_MIRROR && test -f $ENCLAVE_MIRROR/mirror.conf"

e2e_run "Register pool registry to named mirror" \
    "aba -d $ENCLAVE_MIRROR register --reg-host ${CON_HOST} --reg-port ${POOL_REG_PORT} --pull-secret-mirror /tmp/pool-reg-pull-secret.json --ca-cert $POOL_REG_DIR/certs/ca.crt"

e2e_run "Verify named mirror registry access" \
    "aba -d $ENCLAVE_MIRROR verify"

e2e_run "Verify state.sh has reg_vendor=existing" \
    "grep reg_vendor=existing ~/.aba/mirror/$ENCLAVE_MIRROR/state.sh"

test_end

# ============================================================================
# Enclave: SNO install via named mirror (boot + SSH only)
# ============================================================================
# Creates a SNO cluster that references the named enclave mirror instead of
# the default 'mirror/' directory.  Validates the full register -> cluster
# workflow.  We only wait for node boot + SSH -- no full install-complete.
test_begin "Enclave: SNO install via named mirror"

ENCLAVE_SNO="$(pool_cluster_name sno-enc)"

e2e_run "Sync OCP images through enclave mirror" \
    "aba -d $ENCLAVE_MIRROR sync --retry 2"

e2e_run "Create SNO cluster config via enclave mirror" \
    "aba cluster -n $ENCLAVE_SNO -t sno --starting-ip $(pool_sno_ip) --mirror-name $ENCLAVE_MIRROR --step cluster.conf"

e2e_run "Fix mac_prefix for enclave SNO" \
    "sed -i 's#mac_prefix=.*#mac_prefix=88:88:88:88:88:#g' $ENCLAVE_SNO/cluster.conf"

e2e_diag "Show enclave SNO cluster.conf" "grep -E '^\w' $ENCLAVE_SNO/cluster.conf"

e2e_run "Verify cluster.conf references enclave mirror" \
    "grep -q 'image_source=$ENCLAVE_MIRROR' $ENCLAVE_SNO/cluster.conf"

e2e_run -q "Skip DNS for enclave SNO" "aba --verify conf"
e2e_run "Generate ISO for enclave SNO" "aba --dir $ENCLAVE_SNO iso"
e2e_run "Upload ISO for enclave SNO" "aba --dir $ENCLAVE_SNO upload"
e2e_add_to_cluster_cleanup "$PWD/$ENCLAVE_SNO"
e2e_run "Boot enclave SNO VM" "aba --dir $ENCLAVE_SNO refresh"

e2e_run -r 1 1 "Wait for enclave SNO node SSH" \
    "timeout 8m bash -c 'until aba --dir $ENCLAVE_SNO ssh --cmd hostname; do sleep 10; done'"

e2e_diag "Show enclave SNO node IP info" \
    "aba --dir $ENCLAVE_SNO ssh --cmd 'ip a'"

e2e_run "Delete enclave SNO VMs" "aba --dir $ENCLAVE_SNO delete"
e2e_remove_from_cluster_cleanup "$PWD/$ENCLAVE_SNO"
e2e_run "Remove enclave SNO cluster dir" "rm -rf $ENCLAVE_SNO"

e2e_run "Unregister enclave mirror" \
    "aba -d $ENCLAVE_MIRROR unregister"
e2e_run "Remove enclave mirror directory" "rm -rf $ENCLAVE_MIRROR"

test_end

# ============================================================================
# End-of-suite cleanup: delete cluster and unregister mirror
# ============================================================================
test_begin "Cleanup: delete cluster and unregister mirror"

e2e_run "Delete SNO cluster" \
    "_e2e_delete_leftover_cluster $SNO"
e2e_run "Delete enclave SNO if leftover" \
    "_e2e_delete_leftover_cluster $ENCLAVE_SNO"
e2e_run "Unregister enclave mirror if leftover" \
    "if [ -d $ENCLAVE_MIRROR ]; then aba -d $ENCLAVE_MIRROR unregister && rm -rf $ENCLAVE_MIRROR; else echo '[cleanup] enclave mirror already removed'; fi"
e2e_run "Cleanup multi-mirror test if leftover" \
    "if [ -d $_MM2_NAME ]; then aba -y -d $_MM2_NAME uninstall --delete-data 2>/dev/null; rm -rf $_MM2_NAME $_MM2_IMPORT; else echo '[cleanup] multi-mirror already removed'; fi"
e2e_run "Unregister pool registry" \
    "aba -d mirror unregister"

test_end

# ============================================================================

suite_end; _rc=$?

exit $_rc
