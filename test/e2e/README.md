# E2E Test Framework

End-to-end tests for ABA. Tests run across isolated vSphere pools, each
containing a connected bastion (`conN`) and a disconnected bastion (`disN`).

See `ai/HANDOFF_CONTEXT.md` for backlog, rules, and session context.

## Quick Start

### Configuration

All settings live in `config.env` (defaults) and `pools.conf` (per-pool overrides).
CLI flags take highest precedence.

**RHEL version** (rhel8 or rhel9):

```bash
# In config.env (applies to all pools):
INT_BASTION_RHEL_VER=rhel8

# Or per-pool in pools.conf:
pool1  con1  dis1  aba-e2e-template-rhel9  INT_BASTION_RHEL_VER=rhel9  POOL_NUM=1  ...

# Or via CLI. This writes the pools in -p and overrides them for this run:
./run.sh run -a -p 1-4 -o rhel9
```

**vCenter vs ESXi API**:

All current suites use `--platform vmw` which defaults to vCenter.
To test ESXi-direct installs, create a `~/.vmware-esxi.conf` that points at
an ESXi host (e.g. `GOVC_URL=esxi4.lan`, no `VC_FOLDER`, no `GOVC_DATACENTER`).

```bash
# Via CLI (applies to all pools):
./run.sh run -a -p 1-4 -v ~/.vmware-esxi.conf

# Or in config.env:
VMWARE_CONF=~/.vmware-esxi.conf

# Or per-pool in pools.conf:
pool1  con1  dis1  aba-e2e-template-rhel8  VMWARE_CONF=~/.vmware-esxi.conf  POOL_NUM=1  ...
```

**Number of pools** (1 to 4):

```bash
# Always pass -p to tell run.sh which pools are active
./run.sh run -a -p 1-4
./run.sh status -p 1-4
./run.sh stop -p 1-4
```

Enable/disable pools by commenting lines in `pools.conf`:

```
pool1  con1  dis1  aba-e2e-template-rhel8  INT_BASTION_RHEL_VER=rhel8  POOL_NUM=1  VM_DATASTORE=Datastore4-1  VC_FOLDER=/Datacenter/vm/aba-e2e/pool1
pool2  con2  dis2  aba-e2e-template-rhel8  INT_BASTION_RHEL_VER=rhel8  POOL_NUM=2  VM_DATASTORE=Datastore4-2  VC_FOLDER=/Datacenter/vm/aba-e2e/pool2
# pool3  ...  (commented out = inactive)
# pool4  ...
```

**OCP channel and version**:

```bash
# In config.env:
TEST_CHANNEL=stable     # stable | fast | candidate
OCP_VERSION=p           # p = previous minor, l = latest minor, or explicit e.g. 4.17.12
```

**SSH user on conN/disN** (root vs non-root):

```bash
# Quick switch: same user for both conN and disN:
./run.sh run -a -p 1-4 -u root

# Or separately:
./run.sh run -a -p 1-4 --con-user steve --dis-user root

# In config.env (default: steve):
CON_SSH_USER=steve
DIS_SSH_USER=steve

# Per-pool in pools.conf:
pool1  con1  dis1  aba-e2e-template-rhel8  CON_SSH_USER=root  DIS_SSH_USER=root  POOL_NUM=1  ...
```

**Test a specific git branch** (e.g. `main`):

```bash
# In config.env (auto-detected from local checkout by default):
E2E_GIT_BRANCH=main
E2E_GIT_REPO=https://github.com/sjbylo/aba.git

# Or use -d/--dev mode to push your local working tree directly:
./run.sh run -a -p 1-4 -d
```

Without `-d`, suites clone ABA from git on the conN host. With `-d`,
your local source tree is pushed to `~/aba` on conN via rsync.

**Disk size on conN/disN**:

```bash
# In config.env (default: 400GB):
VM_DISK_SIZE=400     # Target disk size in GB for all cloned VMs
```

After cloning, each VM's disk is grown to this size. The golden template
includes an `expand-root.service` that auto-grows `/` on boot.
Per-pool override is possible in `pools.conf`: `VM_DISK_SIZE=500`.

**Other config.env settings**:

```bash
OC_MIRROR_VER=v2              # v1 (deprecated) | v2
VMWARE_CONF=~/.vmware.conf    # Path to govc configuration file
KVM_CONF=~/.kvm.conf          # Path to KVM/libvirt configuration file
VM_SNAPSHOT=aba-test           # Snapshot name to revert VMs to before cloning
VM_DATASTORE=Datastore4-1     # Target datastore for clones (per-pool in pools.conf)
VC_FOLDER=/Datacenter/vm/aba-e2e  # vCenter folder for test VMs (per-pool in pools.conf)
NOTIFY_CMD=~/bin/notify.sh    # Notification command (e.g. Telegram alerts); deployed to conN via sync_extras()
```

### Destroying and Recreating Pool VMs

```bash
# Destroy all pool VMs (deletes conN + disN clones from vSphere):
./run.sh destroy -p 1-4

# Destroy and also clean up any clusters/mirrors left on them:
./run.sh destroy -p 1-4 -c

# Force rebuild golden VM from template, then reclone all pools:
./run.sh run -a -p 1-4 -G -R

# Reclone pool VMs without rebuilding the golden:
./run.sh run -a -p 1-4 -R

# Revert pool VMs to snapshot before running:
./run.sh run -a -p 1-4 -V
```

## run.sh Command Reference

```
Commands:
  run.sh run [-s X] [-p 1,2,3]             Run suites (blocks until completion)
  run.sh run -p all                        Run all suites across all pools
  run.sh run -s X -p 2 -f                 Force dispatch onto pool 2
  run.sh run -p all -d                     Push local source to ~/aba, then run
  run.sh run -a -D -p all                  Include dummy framework test suites
  run.sh daemon [-a] [-p 1-4]              Auto-restarting dispatcher (crash-resilient)
  run.sh reschedule [-s X]                 Re-queue suites to running dispatcher
  run.sh deploy [-p 2,3]                   Push source code + harness to conN
  run.sh restart [-p 2] [-r]               Stop + deploy + re-run last suite
  run.sh stop [-p 2,3] [--no-clean]       Stop those pools and shut down their VMs
  run.sh start [-p 1-4]                    Power pool VMs on and return them to the daemon
  run.sh status [-p 3]                     Show what's running
  run.sh verify [-p all]                   Verify pool VMs (run ALL checks, report ALL results)
  run.sh list                              List available suites (dummy suites shown separately)
  run.sh destroy [-p all] [--no-clean]     Destroy pool VMs (cleans clusters/mirrors by default)
  run.sh attach conN                       Attach to runner tmux session on conN
  run.sh logs                              Tail the daemon log
  run.sh live [-p 1-3]                     Interactive multi-pane dashboard
  run.sh dash [-p all] [log]               Read-only summary dashboard

Options:
  -s, --suite X,Y        Select specific suite(s) (comma-separated)
  -a, --all              Select all suites (default for run/reschedule)
  -D, --with-dummy       Include dummy-* suites (excluded from --all by default)
  -p, --pool SPEC        Pool selection: N, N-M, N,M,O, or "all"
                         (aliases: --pools, --pool-list)
  -F, --fresh            Clear old results and run all suites from scratch (aliases: -f, --force)
  -d, --dev              Push local source to ~/aba on conN (instead of git clone)
  -r, --resume           Skip previously-passed tests (checkpointed)
  -n, --dry-run          Show dispatch plan, don't execute
  -c, --clean            Delete clusters/mirrors before stopping/destroying (default for stop/destroy)
  --no-clean             Skip cluster/mirror cleanup on stop/destroy
  -V, --revert           Revert pool VMs to pool-ready snapshot before running
  -G, --recreate-golden  Force rebuild golden VM from template
  -R, --recreate-vms     Force reclone conN/disN from golden (scoped to -p)
  -y, --yes              Auto-accept prompts
  -q, --quiet            CI mode (implies -y)
  -o, --os RHEL          RHEL version for the pools in -p (rhel8|rhel9|rhel10). Written into pools.conf.
  -v, --vmware-conf F    Path to vmware.conf (e.g. ~/.vmware-esxi.conf)
  -u, --user USER        SSH user for both conN and disN
  --con-user USER        SSH user for conN only
  --dis-user USER        SSH user for disN only
```

### Common Workflows

```bash
# Full test run across all 4 pools:
./run.sh run -a -p 1-4

# Run a single suite on pool 2:
./run.sh run -s cluster-ops -p 2

# Check status of all pools:
./run.sh status

# Attach to pool 1's tmux session (see live output):
./run.sh attach con1

# Live multi-pane dashboard:
./run.sh live

# Stop pools 3 and 4. Their guests halt. Other pools keep running:
./run.sh stop -p 3-4

# Bring pool 3 back (power on, daemon may assign suites to it again):
./run.sh start -p 3

# Stop every pool and the daemon (VMs stay on):
./run.sh stop -p all

# Re-run the last suite on pool 2, skipping passed tests:
./run.sh restart -p 2 -r

# Deploy local code changes to all pools (no suite run):
./run.sh deploy -p 1-4

# Deploy + run with local source (developer mode):
./run.sh run -a -p 1-4 -d

# Note: The dispatcher auto-deploys committed dev branch changes.
# See "Auto-deploy" section below.

# List available suites:
./run.sh list

# Verify pool VMs are healthy (SSH, networking, etc.):
./run.sh verify -p 1-4

# Run only dummy framework test suites:
./run.sh run -D -p 1

# Include dummy suites alongside real suites:
./run.sh run -a -D -p 1-4
```

### Auto-deploy (dev branch)

The dispatcher automatically deploys new `dev` branch commits to pools at
dispatch time — no manual action needed. This ensures pools always run the
latest committed code.

**How it works:**

1. At each suite dispatch, the dispatcher compares bastion's `git HEAD` against
   per-pool marker files (`/tmp/e2e-auto-deploy-commit-N`).
2. Every 5 minutes, it also runs `git fetch origin dev` to pick up remote
   pushes. If origin is ahead and the workspace is clean, it fast-forwards.
3. If HEAD differs from any pool's marker, it builds the source tarball once
   and deploys to **all pools** that are behind — not just the one being
   dispatched.
4. Per-pool markers track which commit each pool has; a pool is only
   deployed to when it's behind HEAD.

**Safety guards:**

- Only acts when the bastion workspace is on the `dev` branch.
- If there are **uncommitted changes on disk**, the fetch/pull is skipped (won't
  clobber your work). The deploy still fires if HEAD advanced past the marker.
- Fast-forward only — if local and remote have diverged, the pull is skipped.

**Relationship with `--dev`:**

| Mechanism | What it deploys | Trigger |
|-----------|----------------|---------|
| `--dev` | Disk state (including uncommitted changes) | Manual (`run.sh deploy --dev` or `run.sh run --dev`) |
| Auto-deploy | Only committed code (`git archive HEAD`) | Automatic at each dispatch |

Both are independent. `--dev` is for testing work-in-progress code that hasn't
been committed — it deploys whatever is on disk. Auto-deploy uses `git archive`
to deploy only committed code, so uncommitted WIP is never pushed to pools
automatically. This means it's safe to have half-finished changes on disk while
auto-deploy handles committed code.

### Test Profiles

Switch the test environment with CLI flags. Combine them freely:

```bash
# Default: vCenter API, RHEL 8, non-root user
./run.sh run -a -p 1-4

# ESXi-direct API (bypass vCenter):
./run.sh run -a -p 1-4 -v ~/.vmware-esxi.conf

# RHEL 9 pool VMs:
./run.sh run -a -p 1-4 -o rhel9

# Run as root on all bastions:
./run.sh run -a -p 1-4 -u root

# Full matrix example: ESXi + RHEL 9 + root
./run.sh run -a -p 1-4 -v ~/.vmware-esxi.conf -o rhel9 -u root

# Per-pool profiles in pools.conf (e.g. pool1=vCenter, pool2=ESXi):
#   pool1  con1  dis1  aba-e2e-template-rhel8  POOL_NUM=1  ...
#   pool2  con2  dis2  aba-e2e-template-rhel9  VMWARE_CONF=~/.vmware-esxi.conf  POOL_NUM=2  ...
```

**Prerequisite for ESXi testing**: Create `~/.vmware-esxi.conf` on bastion:

```bash
GOVC_URL=esxi4.lan
GOVC_USERNAME=root
GOVC_PASSWORD='...'
GOVC_DATASTORE=datastore1
GOVC_NETWORK="Lab Network"
GOVC_INSECURE=true
# No VC_FOLDER, GOVC_DATACENTER, or GOVC_CLUSTER for ESXi-direct
```

## Available Suites

| Suite | Description |
|-------|-------------|
| `connected-public` | Connected install from public registry |
| `mirror-sync` | Mirror sync + bare-metal flow |
| `airgapped-local-reg` | Airgapped install with local registry on disN |
| `airgapped-existing-reg` | Airgapped install with pre-existing registry |
| `cluster-ops` | Cluster install, day2 operations, operators |
| `vmw-lifecycle` | VMware cluster lifecycle (install, shutdown, startup, delete) |
| `kvm-lifecycle` | KVM cluster lifecycle |
| `network-advanced` | VLAN-based cluster installs |
| `create-bundle-to-disk` | Bundle creation and transfer to disk |
| `negative-paths` | Error handling and edge cases |
| `cli-validation` | CLI argument validation |
| `config-validation` | Config file validation |
| `bm-mac-matrix` | Bare-metal MAC policy and boot-to-agent matrix |

## Lab Network Topology

```mermaid
flowchart TD
    subgraph coordinator [Coordinator]
        RunSh["run.sh / dispatcher<br/>registry4 or dev laptop"]
    end

    subgraph infra [Lab Infrastructure]
        DNS_NTP["DNS + NTP<br/>10.0.1.8"]
        GW["Gateway<br/>10.0.1.1"]
    end

    subgraph poolN ["Pool N — pN.example.com (x4 pools)"]
        conN["conN.example.com<br/>Lab: 10.0.2.N0 (ens192, DHCP)<br/>VLAN: 10.10.20.x (ens224.10, static)<br/>Internet: ens256 (DHCP)<br/>Services: dnsmasq, registry:8443, NAT"]
        disN["disN.example.com<br/>Lab: 10.0.2.N1 (ens192, DHCP)<br/>VLAN: 10.10.20.x (ens224.10, static)<br/>No internet (ens256 disabled)"]
        clusterN["Cluster VMs<br/>Node/SNO: 10.0.2.N2<br/>API VIP: 10.0.2.N3<br/>Apps VIP: 10.0.2.N4"]
    end

    RunSh -->|SSH| conN
    conN -->|"VLAN 10.10.20.0/24"| disN
    conN -->|"Lab 10.0.0.0/20"| clusterN
    DNS_NTP -.->|upstream| conN
```

### Network Segments

**Lab / Machine Network — 10.0.0.0/20 (shared L2)**
- All bastions and cluster VMs share this network via ens192
- conN and disN get IPs via DHCP; cluster nodes use static IPs
- Gateway: 10.0.1.1, DNS/NTP upstream: 10.0.1.8

**Pool Subnet — 10.0.2.0/24**
- Each pool gets a "decade" of IPs within this /24:
  - `.x0` = conN bastion (DHCP)
  - `.x1` = disN bastion (DHCP)
  - `.x2` = cluster node / SNO / rendezvous IP
  - `.x3` = API VIP (compact/standard; unused for SNO)
  - `.x4` = Apps VIP (compact/standard; unused for SNO)
  - `.x5-.x9` = additional cluster nodes (compact/standard)

**VLAN — 10.10.20.0/24 (no DHCP, static IPs)**
- Carried on ens224.10 (802.1Q VLAN 10)
- Provides the conN-to-disN link; also used for VLAN-based cluster tests
- conN runs NAT/masquerade so disN can reach the internet through conN

**Internet — ens256 (conN only)**
- conN has a third NIC (ens256) with internet via DHCP
- disN has the NIC but it is disabled — no internet path by design

### Host Roles

**conN (connected bastion)**
- Internet-connected RHEL VM; test runner (`runner.sh` in tmux)
- Runs dnsmasq for cluster DNS (`*.pN.example.com`)
- Pool registry on port 8443
- NAT gateway for disN's VLAN traffic

**disN (disconnected bastion)**
- Air-gapped RHEL VM; no direct internet
- Used for disconnected/airgapped tests (mirrors, bundles, clusters)
- DNS points to conN's VLAN IP

### SSH Connectivity

```
Coordinator (run.sh)
  └── SSH ──> conN.example.com        (deploy, dispatch, status)
                 ├── SSH ──> disN      (via _essh / e2e_run_remote)
                 └── SSH ──> cluster   (via aba ssh)
```

### ESXi Host Prerequisites

The E2E tests assume the ESXi host has the following infrastructure in place.
After a fresh ESXi install, configure these before running tests.

**vSwitches and Port Groups:**

| vSwitch  | Uplink | Port Group       | VLAN ID | Purpose |
|----------|--------|------------------|---------|---------|
| vSwitch0 | vmnic0/1 | Lab Network | 0 | Lab network — conN, disN, cluster VMs. Used by `GOVC_NETWORK` in `vmware.conf` |
| vSwitch1 | *(none)* | Private Network  | 4095 (trunk) | Isolated inter-VM VLAN testing (`network-advanced` suite). No uplink by design |
| vSwitch2 | vmnic2   | External Network | 0 | Internet access for conN (ens256) |

**Private Network security policy** (required for VLAN trunk to work):
- Allow promiscuous mode: **Accept**
- Allow forged transmits: **Accept**
- Allow MAC changes: Accept (optional)

**NFS Datastore:**

| Name       | NFS Host | Share Path          | Purpose |
|------------|----------|---------------------|---------|
| NFS-Shared | 10.0.1.8 | /volume1/nfs-vmware | Shared ISO storage — ABA uploads boot ISOs here for all pools |

**Local Datastores:**

One VMFS datastore per pool (e.g. `Datastore4-1` through `Datastore4-4`).
Suites create cluster VMs on the pool's assigned datastore (set in `pools.conf`).

**DNS:**

Pool VMs (conN/disN) get their IPs via DHCP from the lab network (10.0.0.0/20).
DNS/NTP upstream is 10.0.1.8. Each conN runs its own dnsmasq for cluster
DNS (`*.pN.example.com`). The ESXi host itself does not need custom DNS
configuration beyond basic management network connectivity.

**VMkernel NICs:**

| VMkernel | Port Group       | Purpose |
|----------|------------------|---------|
| vmk0     | Lab Network      | ESXi management (SSH, web UI, API) |
| vmk1     | External Network | Optional — ESXi internet access |

**Known quirk — fresh ESXi install:**

After a fresh ESXi installation, the default "VM Network" port group may not
be visible to `govc` (not registered in the vSphere MOB). Port groups created
via the ESXi web UI are visible. Workaround: create a new port group on the
same vSwitch via the web UI (e.g. "VM Network 2") and use that name in
`vmware.conf`. See `Troubleshooting.md` for details.

### vSphere Layout

- Folder: `/Datacenter/vm/aba-e2e/poolN`
- Source template: `aba-e2e-template-rhel8` (or `rhel9`)
- Golden VM: `aba-e2e-golden-rhel8` (cloned per pool)
- Snapshot: `aba-test` (reverted before each clone)
- Datastores: `Datastore4-1` through `Datastore4-4` (one per pool)

### Per-Pool IP Reference

```
Pool  conN Lab     conN VLAN    disN Lab     disN VLAN    Node       API VIP    Apps VIP
----  ----------  -----------  ----------  -----------  ----------  ----------  ----------
  1   10.0.2.10   10.10.20.1   10.0.2.11   10.10.20.2   10.0.2.12   10.0.2.13   10.0.2.14
  2   10.0.2.20   10.10.20.3   10.0.2.21   10.10.20.4   10.0.2.22   10.0.2.23   10.0.2.24
  3   10.0.2.30   10.10.20.5   10.0.2.31   10.10.20.6   10.0.2.32   10.0.2.33   10.0.2.34
  4   10.0.2.40   10.10.20.7   10.0.2.41   10.10.20.8   10.0.2.42   10.0.2.43   10.0.2.44
```

VLAN cluster IPs (suite-network-advanced):

```
Pool  VLAN Node      VLAN API VIP   VLAN Apps VIP
----  -------------  -------------  -------------
  1   10.10.20.201   10.10.20.211   10.10.20.221
  2   10.10.20.202   10.10.20.212   10.10.20.222
  3   10.10.20.203   10.10.20.213   10.10.20.223
  4   10.10.20.204   10.10.20.214   10.10.20.224
```

## Directory Structure

```
test/e2e/
├── run.sh              # Coordinator: CLI parsing, deploy, dispatch
├── runner.sh           # Runs on conN: suite execution, cleanup
├── pools.conf          # Pool definitions (poolN = conN + disN)
├── config.env          # Default test parameters, IPs, MACs
├── lib/
│   ├── framework.sh    # Core: e2e_run, suite/test lifecycle, checkpoints
│   ├── remote.sh       # SSH helpers (_essh, e2e_run_remote), VM cloning
│   ├── pool-lifecycle.sh  # VM cloning, network, NTP, firewall, dnsmasq
│   ├── vm-helpers.sh   # govc wrappers, snapshot management
│   ├── config-helpers.sh  # IP/domain/cluster-name helpers per pool
│   ├── constants.sh    # Shared constants (paths, snapshot names, etc.)
│   └── setup.sh        # One-time pool infrastructure setup
└── suites/
    ├── suite-cluster-ops.sh
    ├── suite-mirror-sync.sh
    ├── suite-airgapped-local-reg.sh
    ├── suite-airgapped-existing-reg.sh
    ├── suite-connected-public.sh
    ├── suite-network-advanced.sh
    ├── suite-create-bundle-to-disk.sh
    ├── suite-negative-paths.sh
    ├── suite-cli-validation.sh
    ├── suite-config-validation.sh
    ├── suite-bm-mac-matrix.sh
    ├── suite-vmw-lifecycle.sh
    └── suite-kvm-lifecycle.sh
```

## Configuration Precedence

Settings can be defined at three levels (highest precedence wins):

1. **CLI flags** (`-o rhel9`, `-p 1-4`, etc.)
2. **Per-pool overrides** in `pools.conf` (`CON_SSH_USER=root`, `VM_DATASTORE=...`)
3. **Defaults** in `config.env`

## Lab provisioning for vSphere preflight tests

The `suite-vsphere-preflight.sh` suite verifies both the happy path (install
proceeds past preflight, TEST-03) and the negative path (preflight aborts
`aba install` before any ISO is generated, TEST-04).

**No custom role or user provisioning is required.** The negative test
triggers a Layer 1 (authentication) preflight failure by swapping
`vmware.conf` to bogus credentials. Fine-grained privilege scenarios
(missing `Resource.AssignVMToPool`, etc.) are covered exhaustively by
`test/func/test-preflight-check-vsphere.sh` (Paths A-Z + AA, 44 assertions,
mocked `govc`); the E2E suite's unique value is proving that `aba install`
actually invokes preflight and preflight actually gates the make chain.

### `pools.conf` tokens

Each active pool line carries two tokens the suite reads:

```
pool1  con1  dis1  aba-e2e-template-rhel8  ...  GOVC_USERNAME_BROKEN=NOT-A-REAL-USER@vsphere.local  GOVC_PASSWORD_BROKEN=NOT-A-REAL-PASSWORD
```

The defaults shipped in `pools.conf` are ready to use. The values **MUST**
use only characters from `[A-Za-z0-9._@+-]`; the `pools.conf` parser (see
`test/e2e/runner.sh`) whitespace-splits tokens and does not support quoted
values, so any space, `#`, or shell-special character will be silently
truncated or misparsed.

If you ever need to override the defaults (e.g. to force a different
failure path), any clearly-not-real username / password within that
character class will work - the only requirement is that vCenter rejects
them at authentication time.

### Lab provisioning for BMC E2E tests

The `suite-bmc-preflight.sh` suite requires one or more real BMC-accessible nodes per pool. A lab admin must provision the following **once per pool**:

1. **Hardware**: a Fujitsu PRIMERGY server with iRMC S5 or S6.
2. **VirtualMedia license**: the iRMC must have the Fujitsu Advanced Pack (or equivalent VirtualMedia entitlement) activated.
3. **Two BMC user bindings per pool**:
   - A working `BMC_USER_<role>` whose iRMC role grants Configure BMC plus VirtualMedia and Power: this is the user `aba install` authenticates as.
   - A wrong-creds `BMC_USER_BROKEN` whose password in pools.conf is deliberately wrong: the negative test sed-swaps to this binding to exercise the L2 wrong-password preflight path. The user can be Read-Only; only the password needs to fail.
4. **Routing**: `BMC_HOST_<role>` MUST resolve and be routable from the pool bastion (`con${POOL_NUM}.${VM_BASE_DOMAIN}`) so that PRE-06 ISO-URL auto-derive can succeed.
5. **TLS**: lab BMCs typically use self-signed certs; set `BMC_INSECURE_<role>=true`.

One worked `pools.conf` example block showing all BMC_* fields populated:

```
pool1  con1  dis1  aba-e2e-template-rhel8  INT_BASTION_RHEL_VER=rhel8  POOL_NUM=1  VM_DATASTORE=Datastore4-1  VC_FOLDER=/Datacenter/vm/aba-e2e/pool1  BMC_NODE_LIST=master0  BMC_TYPE_master0=irmc  BMC_HOST_master0=irmc-master0.lab.example  BMC_USER_master0=aba-installer  BMC_PASSWORD_master0=lab-password-here  BMC_INSECURE_master0=true  BMC_USER_BROKEN=aba-installer  BMC_PASSWORD_BROKEN=intentionally-wrong-password
```

Once `pools.conf` is populated for a pool, run the suite with:

```bash
./run.sh --suite suite-bmc-preflight --pools 1
```

Stretch vendor pools (Dell PowerEdge with iDRAC9, HPE ProLiant with iLO 5/6, Supermicro X12/X13, Lenovo ThinkSystem with XCC) land in v1.2.

#### MAC discovery (Phase 10)

The suite `suite-bmc-mac-discovery.sh` (iRMC-only in v1.1 per D-12) requires one additional pool field per node:

- `BMC_EXPECTED_MAC_<role>` (e.g. `BMC_EXPECTED_MAC_master0`): the MAC address the BMC will report for the node's PXE/UEFI-boot-eligible NIC.

Discover the expected MAC out-of-band before configuring the pool:

```bash
bmc_host=<your iRMC fqdn>
bmc_user=<your bmc user>
bmc_password=<your bmc password>
auth=$(printf '%s:%s' "$bmc_user" "$bmc_password" | base64 -w0)
# List the EthernetInterfaces collection
curl -sk -H "Authorization: Basic $auth" -H "Accept: application/json" \
     "https://$bmc_host/redfish/v1/Systems/0/EthernetInterfaces" \
     | jq -r '.Members[]."@odata.id"'
# For each NIC URI returned, GET it and print MAC + LinkStatus + InterfaceEnabled
curl -sk -H "Authorization: Basic $auth" -H "Accept: application/json" \
     "https://$bmc_host/redfish/v1/Systems/0/EthernetInterfaces/<nic_id>" \
     | jq '{Id, MACAddress, LinkStatus, InterfaceEnabled, InterfaceType}'
```

The MAC of the single NIC that satisfies `LinkStatus=LinkUp` AND `InterfaceEnabled=true` AND is NOT a bond/team entry is what aba's MAC discovery will pick (per D-04, D-06). Use that value as the `BMC_EXPECTED_MAC_<role>` pool field.

Run the suite (HUMAN-UAT; mirrors Phase 9 TEST-04 pattern per D-12):

```bash
cd test/e2e
./run-suite.sh suite-bmc-mac-discovery.sh
```

Stretch-vendor coverage (Dell iDRAC, HPE iLO, Supermicro, Lenovo XCC) is **code-complete in v1.1 but NOT real-hardware-validated**. The MAC discovery code path runs against any DSP0266-compliant Redfish BMC, but only iRMC has a passing E2E gate in this release. Formal drop-list and v1.2 backlog tracked separately per D-13 / D-14.
