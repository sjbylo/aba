# ABA System Specification

Developer-facing blueprint for ABA.
This is the authoritative reference for architecture, data flow, and invariants.
For user-facing docs, see README.md. For the change process, see devel/02-WORKFLOW.md.

This spec is intentionally concise (~200 lines). It is the map, not the territory.
Detailed "why" lives in ADRs (`devel/adr/`). Per-script detail lives in script
header contracts. If this file grows past ~300 lines, something belongs in one
of those two places instead.

---

## System Model

```mermaid
flowchart TD
    User["User"] --> AbaCLI["aba CLI (scripts/aba.sh)"]
    User --> MakeDirect["make -C dir target"]
    AbaCLI --> Make["Make (Makefile.mirror / Makefile.cluster / cli/Makefile)"]
    AbaCLI --> ScriptDirect["Script-backed commands (bundle, ssh, run, day2, VM lifecycle)"]
    Make --> Scripts["scripts/*.sh"]
    ScriptDirect --> Scripts
    Scripts --> Markers["Marker files (.init, .available, .installed)"]
    Scripts --> ConfigRead["Read config (aba.conf, mirror.conf, cluster.conf)"]
    Scripts --> RunOnce["run_once() -- task dedup + state in ~/.aba/runner/"]
    Scripts --> ExternalTools["oc-mirror, govc, virsh, podman, openshift-install"]
```

### Entry points

- **`aba` CLI** (`scripts/aba.sh`): Primary entry. Resolves repo root, sources
  `include_all.sh`, parses flags, then either appends tokens to a `make` command
  or dispatches directly to a script. Requires root or passwordless sudo.
- **`make -C <dir> <target>`**: Every workflow must remain directly invocable via
  Make. The `aba` CLI is convenience; Make is the foundation.
- **TUI** (`tui/v2/abatui2.sh`): Interactive wizard. Sources `include_all.sh` but
  must never call `aba_abort` or `exit` from functions (kills the dialog UI).
  Long-running commands can use `_exec_with_progress()` for structured
  multi-step display (see ADR-016).

### Dispatch: Make-backed vs script-backed

Most commands go through Make (`aba sync` -> `make -s sync` in the mirror dir).
A few bypass Make and call scripts directly: `bundle`, `ssh`, `run`, `info`,
`login`, `shell`, `day2`, `day2-ntp`, `day2-osus`, `shutdown`, `startup`,
`rescue`, `upgrade`, and VM lifecycle commands (`create`, `ls`, `start`, `stop`,
`kill`, `delete`, `refresh`, `upload`).

## Where a command runs

ABA was first a set of Makefiles. Make runs a recipe in the directory that
holds that Makefile, and the scripts keep that assumption. A command runs
in the directory that owns the work:

- Mirror operations run in `aba/mirror/` or another mirror directory (`aba/mymirror/`).
- Cluster operations run in `aba/<cluster>/` (for example `aba/mycluster/`).
  A cluster directory is always a direct child of the checkout. It is never
  nested (`aba/labs/<cluster>/` is not a cluster directory). `aba -d <name>`
  recreates a missing directory only when the parent of that path is the
  checkout. See Externalized state.
- Global operations run in `aba/`.
- `make` runs in the directory next to the Makefile it drives: `aba/`, `aba/cli/`, `aba/mirror/`, `aba/mymirror/`, or `aba/<cluster>/`.

Most scripts run in that same directory. Work-directory files (`mirror.conf`,
`cluster.conf`, `data/`, the image set) stay relative to that directory.
Repo files (`scripts/`, `templates/`, `cli/`, `aba.conf`, catalogs) are
read from `$ABA_ROOT`. `aba.sh` sets `$ABA_ROOT` from the current directory.
`scripts/include_all.sh` sets it from the script path when it is empty.
The TUI entry point sets it when it is empty. See ADR-020.

---

## Data Flow

Three deployment scenarios, each a superset of the previous:

```mermaid
flowchart LR
    subgraph connected ["Connected (internet access)"]
        Sync["aba sync"]
    end
    subgraph bundle ["Bundle (air-gap transfer)"]
        Save["aba save"] --> Tar["aba tar / aba bundle"]
        Tar --> Transfer["Physical transfer"]
    end
    subgraph disconnected ["Disconnected (no internet)"]
        Transfer --> Extract["./install + aba (or abatui)"]
        Extract --> Load["aba load"]
    end
    Sync --> Install["aba -d cluster install"]
    Load --> Install
```

1. **Connected / partially disconnected**: Bastion has internet. `aba sync`
   mirrors images directly from registries into the local/remote mirror registry.
   Then install clusters.

2. **Bundle (fully air-gapped)**: Connected workstation runs `aba save` (images
   to disk via oc-mirror). `aba tar` or `aba bundle` packages the repo + images
   into a transferable archive. Physically transfer to the disconnected side.

3. **Disconnected**: Extract the bundle, run `./install` + `aba` (or `abatui`). `aba load`
   pushes images from disk into the mirror registry. Then install clusters.

### day2 operations

`aba day2` applies IDMS/ITMS/CatalogSources to an **already-installed** cluster.
It is required after `mirror load` or `mirror sync` when the mirror content has
changed and the cluster needs to know about it. It is NOT part of the initial
cluster install flow -- fresh installs are configured correctly at install time.

**Invariant**: After every `mirror load` or `mirror sync` on a cluster that is
already running, run `aba day2`.

### Cluster upgrade (disconnected)

`aba upgrade` upgrades an already-installed cluster to a target OCP version
using images from the local mirror registry. The workflow:

1. **Connected side**: `aba --upgrade-to <ver>` writes `ocp_upgrade_to`
   to `mirror.conf`. `aba imagesetconf` generates a single-channel ISC with
   `shortestPath: true` spanning `ocp_version` → `ocp_upgrade_to`.
   `aba save` pulls the upgrade images.
2. **Transfer**: Archive + ISC transferred to disconnected side.
3. **Disconnected side**: `aba load` pushes upgrade images into the mirror.
   `aba upgrade --to <ver>` resolves the release digest from the local mirror,
   auto-runs `day2` if IDMS is missing, and triggers `oc adm upgrade --to-image`.

**Invariants**:
- Current cluster version is always queried live (`oc get clusterversion`),
  never cached.
- Target must be strictly higher than current version.
- Release image must exist in the local mirror (verified via `skopeo inspect`).
- The `--force` flag is passed through to `oc adm upgrade` when specified.
- ABA MUST NOT use `--allow-not-recommended`. Conditional updates carry known
  risks that require explicit human judgment. If a target version is a conditional
  update, ABA surfaces the reason/message and aborts. The user can run the upgrade
  manually with `oc adm upgrade --to <ver> --allow-not-recommended` if they
  accept the risk.

### ocp_version semantics

Three distinct version concepts exist in ABA:

| Variable | Source | Meaning |
|----------|--------|---------|
| `ocp_version` | `aba.conf` | **User intent** — the version to deploy or mirror |
| `mirror_ocp_version` | `state.sh` | **Mirror fact** — the version actually in the registry |
| cluster version | `oc get clusterversion` | **Cluster fact** — the running version (always live) |

After initial install these may all agree. They diverge during upgrades:
the user sets a new `ocp_version` in `aba.conf`, but the mirror still holds
the old version until `aba save/load` runs. Scripts that check what is IN the
mirror (e.g. `verify-release-image.sh`) use `mirror_ocp_version` from
`state.sh`. Scripts that determine what to download or extract use
`ocp_version` from `aba.conf`.

A missing channel or version is an error. Do not fill in stable and latest.
Latest is the newest build on one channel: fast can be a newer minor than
stable, and candidate can be a release candidate. `save` writes that release
into the mirror as intent and then as `mirror_ocp_version`, including the
repository path major. An air-gapped host installs whatever was in the tar
and cannot look the choice up again. The same command next week can resolve
to a different build. A blank version is also an existing tree whose lines
were cleared, so a silent latest would aim the next save at a different
minor from the cluster that is already running. Interactive `aba` may offer
stable and latest as prompt defaults; it still waits for Enter. OKD has no
fast channel, so a hardcoded OpenShift default is the wrong rule there too.

### Cluster deletion (`aba delete`)

Destroys cluster VMs and runs `make clean` to remove all generated artifacts
(ISO, configs, stamp files, binaries). Only `cluster.conf` is preserved.
With `--force`: removes the entire cluster directory.

The ISO embeds a specific OCP version and cluster config — cleaning it
ensures the next `aba cluster` regenerates from current settings. Note: The ISO
has no certificate expiry (agent-based installer generates certs at runtime;
see https://access.redhat.com/solutions/7087353).

State backup in `~/.aba/clusters/` is not affected.

### A bundle download must succeed

`aba bundle` stops, and does not write the archive, when the Quay tarball, the Docker registry image, the OMR image, or the image save failed. `aba bundle --arch` uses the same rule. The disconnected host has no way to fetch that file. A partial archive fails there, and the operator has to create the bundle again on the connected host. `aba bundle --light` and `excl_platform` still omit release archives on purpose. `aba save` alone still continues when the Docker image is missing, or when the OMR image for another architecture is missing.

### Bundle content rules

`backup.sh` controls what goes into bundles (`aba tar`, `aba bundle`).
`mirror.conf` is excluded from bundles -- each side (connected/disconnected)
maintains its own `mirror.conf` with site-specific registry settings
(`reg_host`, `reg_port`, credentials). Transferring the connected side's
`mirror.conf` would overwrite the disconnected side's registry configuration.

### Bundle ISC protection

The ISC (`mirror/data/imageset-config.yaml`) is the contract between save and load.
It encodes channel, version range, and operators -- values that may differ between
connected and disconnected configs (e.g. `ocp_upgrade_to` lives in `mirror.conf`
which is excluded from bundles). ISC generation is deterministic: same inputs produce
the same output. The bug only manifests when ISC-affecting config values on the save
side don't survive the bundle transfer.

**Invariant**: A bundled ISC must not be regenerated before `aba load` completes.

Mechanism:
- `backup.sh` touches the ISC before tar creation (makes it newer than `.created`).
  The existing regeneration guard in `reg-create-imageset-config.sh` then skips it.
- If the ISC was user-edited before bundling, `backup.sh` creates `data/.isc-pinned`.
- After successful load: unlock (touch `.created`) unless `.isc-pinned` exists,
  then remove `.bundle` and `.isc-pinned`. The repo becomes a normal disconnected tree.
- Source repo is restored after tar creation (dev workflow unaffected).

---

## Config as Single Source of Truth

Three config files are authoritative. CLI flags write TO config; scripts read
FROM config.

| File | Scope | Key values |
|------|-------|------------|
| `aba.conf` | Global | `ocp_version` (user intent), `ocp_channel`, `platform` (vmw/kvm/bm), `op_sets`, `ops`, network defaults, `pull_secret_file`, `ask` |
| `mirror.conf` | Per mirror dir | `reg_host`, `reg_port`, `reg_path`, `reg_vendor` (auto/quay/docker/omr), `reg_user`, `reg_pw`, `data_dir`, `reg_ssh_key`, `reg_ssh_user`, `ocp_upgrade_to` (upgrade) |
| `cluster.conf` | Per cluster dir | `cluster_name`, `base_domain`, `api_vip`, `ingress_vip`, `starting_ip`, `machine_network`, master/worker counts, `vlan`, `image_source` (mirror/proxy/direct/name) |

**Read the config variable, not the file existence.** Config files created by ABA
contain valid values. But don't use file existence as a boolean proxy for a
setting. For example: `vmware.conf` existing does not mean `platform=vmw` --
read `platform=` from `aba.conf`. The `platform` variable drives conditional
loading of `vmware.conf` / `kvm.conf`.

**`~/.aba/config`**: User-level overrides (e.g. `OC_MIRROR_SINCE`,
`OC_MIRROR_FLAGS`, `ABA_CACHE_TTL`). Sourced by
`include_all.sh` at startup. Re-sourced on each retry iteration during long
mirror operations so live edits take effect.

### Network auto-detection

`create-cluster-conf.sh` auto-detects empty network fields whenever it runs
(both new and existing clusters):

1. Empty fields in `aba.conf` are filled by `get_domain()`, `get_machine_network()`,
   `get_dns_servers()`, `get_next_hop()`, `get_ntp_servers()`.
2. If prompts are on (`ask_is_on`), the script exits 1 after detection so the user can review. `aba -y` and `ask=false` keep the detected values and continue.
3. For existing `cluster.conf`: empty network fields are filled from the now-populated `aba.conf`.
4. Detection functions return empty on failure (no hardcoded fallbacks except
   `get_domain()` → `example.com`).
5. NTP uses `pool.ntp.org` only for `image_source=direct` (UDP 123 not proxied).

The TUI delegates entirely to core for auto-detection (no in-memory detection).

### Prompts (`ask`)

`ask()` in `scripts/include_all.sh` is the only yes/no prompt. Return 0 means proceed. Return 1 means do not. The prompt is printed on stderr. Callers pass the question text without a trailing `?`.

`aba.conf` `ask=` is read through `normalize-aba-conf`. A missing `aba.conf` becomes `ask=true`. `ask=false` and `ask=0` become empty. `ask=1` becomes `ask=true`. Any other non-empty value is left as written, including `ask=yes` and `ask=False`. Empty means prompts are off. Non-empty means prompts are on. The template default is `ask=true`.

`ask()` chooses in this order:

1. `ASK_OVERRIDE` is set (`aba -y` or `aba -Y` for this process). Do not read. Return 0, unless this call passed `--auto-no`, then return 1. The log line says `[default: -y]`.
2. `ASK_ALWAYS` is set, or this call passed `--always`. Read from the tty even when `ask` is empty. `aba -y` still wins over `--always`.
3. Otherwise re-read `aba.conf`. If `ask` is empty, do not read. The answer is `--auto-yes` or `--auto-no` when one of those was passed, otherwise the call's own default. The log line says `[default: ask=false]` and does not print that answer. That display is backlog #B102.

On a real read, Enter uses the call's default. `y`, `Y`, `yes`, `Yes`, and `YES` return 0. `n`, `N`, `no`, `No`, and `NO` return 1. Any other text returns 1. `-t SECONDS` stops the read; no input then uses the default.

The call's own flags are taken from the left, in this order: `-n` (default no) or `-y` (default yes), then `--always`, then `--auto-yes` or `--auto-no`, then `-t SECONDS`, then the question. With no `-n` or `-y`, the default is yes.

`aba` flags:

| Flag | This process | `aba.conf` |
|------|----------------|------------|
| `-y`, `--yes` | Answer yes (`ASK_OVERRIDE`), except `ask --auto-no` | unchanged |
| `-Y`, `--yes-permanent` | Answer yes, same as `-y` | `ask=false` |
| `--noask` | Prompts off. Each call uses its own default, or `--auto-yes` / `--auto-no` | `ask=false` |
| `--ask`, `-a` | Prompts on | `ask=true` |
| `--interactive` | No-argument menu, and prompts on | `ask=true` |

`-y` does not apply the `[y]` or `[n]` printed on the prompt. A call written `ask -n` still returns 0 under `-y`. `ask=false` and `--noask` do use that `[y]` or `[n]`, unless the call passed `--auto-yes` or `--auto-no`. `ask -n --auto-yes` is the usual destructive confirm: a person gets no, a non-interactive run proceeds.

`ask_is_on` is true only when `ASK_OVERRIDE` is unset and `ask` is non-empty. `edit_file` opens `$editor` only then. With prompts off it skips the editor, returns 0, and the message says `ask=false` even when the reason was `-y`. `editor=` empty or `none` returns 1 and does not open an editor.

Running `aba` with no arguments from the repo root sets `ask=1`, clears `ASK_OVERRIDE`, and sets `ASK_ALWAYS`, so that menu prompts even when `aba.conf` has `ask=false`.

Bare-metal boot and edit (`bm-ask-boot.sh`, `bm-ask-edit.sh`) call `ask --always`, so they still prompt when `ask=false`. `aba -y` skips them.

The TUI progress path exports `ASK_OVERRIDE=1`. A terminal run appends `--yes` when the normalized `ask` value is exactly `true`, so aba does not prompt again after the TUI dialog. An interactive `ask()` can also emit `PROMPT` on `ABA_PROGRESS_FIFO`. A non-interactive return does not.

Covered by `test/func/test-ask-function.sh`.

---

## install-config.yaml Platform Selection

The install-config.yaml template (`templates/install-config.yaml.j2`) selects
the `platform:` section based on cluster type, architecture, and hypervisor:

| Priority | Condition | platform: value |
|----------|-----------|-----------------|
| 1 | SNO (1 master, 0 workers) | `none: {}` |
| 2 | ARCH is s390x or ppc64le | `none: {}` |
| 3 | VMware + vCenter (VC=1) and (OCP < 4.22 or vCenter > 8.0.0) | `vsphere:` (full vCenter block) |
| 4 | VMware + vCenter + OCP >= 4.22 + vCenter < 8.0 U1 | `baremetal:` (apiVIPs; CSI unsupported on vSphere 7) |
| 5 | Everything else (BM, KVM, ESXi-direct) | `baremetal:` (apiVIPs/ingressVIPs) |

s390x and ppc64le only support `platform: none` because the OpenShift installer
on these architectures does not support the baremetal platform type. Multi-node
clusters on these architectures rely on external load balancing for VIPs (UPI).
The generated install-config.yaml includes a comment reminding the user to
configure an external load balancer for the API and ingress endpoints.

ESXi-direct (`VC` empty) uses the baremetal platform block, same as bare-metal
and KVM. vCenter deployments get the full vsphere block with
failureDomains/vcenters, except OpenShift 4.22+ on vCenter older than 8.0 U1:
OCP 4.22 dropped vSphere 7.x CSI support, so those clusters use `baremetal:`
(VMs still run on the hypervisor; OpenShift does not integrate with vCenter).

---

## Catalog Digest Pinning (oc-mirror workaround)

**Status: removed.** Save, sync, and load pass `imageset-config.yaml`. Catalogs stay as tags (`redhat-operator-index:v4.22`).

oc-mirror used to resolve `:vX.Y` again during diskToMirror and contacted `registry.redhat.io` on an air-gapped host ([OCPBUGS-81712](https://issues.redhat.com/browse/OCPBUGS-81712)). ABA stored the digest from `podman image inspect` and handed oc-mirror a separate `imageset-config-digest.yaml`.

oc-mirror v2.1.0 resolves the tag once at the start of a save, and the air-gap load uses that digest ([oc-mirror#1390](https://github.com/openshift/oc-mirror/pull/1390)). ABA's copy could be hours old. A reference that is already `@sha256:…` is not resolved again, so a deleted manifest failed the save. The tag is resolved to whatever the registry serves at the start of that save.

---

## Key Abstractions

### run_once()

Task deduplication and coordination. State in `~/.aba/runner/<id>/`.

- **Mutual exclusion**: Only one process runs a given task ID at a time (flock).
- **Start early, wait later**: `run_once -s` starts a task in background;
  `run_once -w` blocks until it completes. Used for parallel CLI downloads and
  large catalog index downloads that kick off early and are waited on later.
- **Cached results**: Exit code and stderr are preserved; `run_once -e` retrieves
  errors. Failed tasks cleaned globally on each `aba` start via `run_once -F`.
- **Failed-task cleanup**: `run_once -F` (called at every `aba` start) removes
  tasks with non-zero exit codes. Also cleans zombie tasks: directories with no
  exit file and no running process (caused by SIGKILL, OOM, or machine crash).
- **Error guidance**: When `run_once -w` returns a non-zero exit code (and not
  in quiet mode), it shows the last lines of stderr and a recovery hint:
  "If this problem persists, re-run './install' from the ABA directory to clear the task cache."
- **Not a replacement for Make**: Make tracks file dependencies; `run_once` tracks
  non-file task completion. They are complementary.
- **Cleanup**: `run_once -r <id>` removes state for one task. `aba reset` wipes
  all runner state. No automatic cleanup on Ctrl-C.
- **Testing**: `test/func/test-run-once-failed-cleanup.sh` covers failed-task
  cleanup, zombie cleanup, error messaging, and quiet-mode suppression.

### run_once usage pattern

1. **Background kick-off is optional** (zero or more times): Downloading can
   happen zero or more times.  It is purely a performance optimization
   (pre-warming).  The install task's Make handles its own download via
   file-target dependencies.  run_once is idempotent -- calling it multiple
   times is safe (starts or returns immediately if already running/done).
   run_once handles backgrounding internally -- no `&` after the call.

2. **`run_once -w` before first use of the artifact** (the only correctness
   requirement): Right before a specific tool is first needed, wait for ONLY
   that tool.  Never "wait for all."  Use `ensure_*()` functions or
   `run_once -w` for the specific task ID.  Wait mode is self-sufficient:
   if the task was never started, wait acquires the lock, reloads the command
   from `cmd.sh` (or uses the command on the CLI), and runs it in the
   foreground.  A prior `run_once -i` (start) is not required for
   correctness -- it only saves time by running the task in the background
   before the wait is reached.  **The wait MUST be quiet when the task is
   already done** -- the `-m` message is only shown when `run_once -w`
   actually has to block (task still running); if the task already completed,
   the wait returns silently with no output.

3. **CRITICAL -- download and install are different task IDs**: They have
   separate flocks and can run concurrently on the same tarball.  Starting
   an install while a download is still writing the tarball corrupts the
   file (Make sees the partial file, runs `tar`, produces a truncated
   binary).  To avoid this, either:
   - Wait for the download task before starting the install task (what
     `ensure_*()` and `cli-install-all.sh` do), **or**
   - Do NOT start a separate download task -- let the install task's Make
     handle the download serially (safe, single process, no race).
   See ADR-008 Finding 5 for details.

4. **run_once wraps Make from outside**: run_once calls live in shell scripts
   (cli-download-all.sh, cli-install-all.sh, ensure_*() functions), never inside
   Makefile recipes. A user running `make oc` directly gets standard serial Make
   behavior -- no bg processes, no races. Make handles file-target dependencies;
   run_once handles cross-process coordination.

5. **No "wait for all" gates**: Do not block on all tools when only one is needed.
   `cli-install-all.sh --wait` (without a filter) and `.cli` are appropriate only
   when ALL tools are genuinely required (e.g., bundling the entire repo).

6. **Bundle downloads include all OS variants**: When creating a bundle
   (`aba tar`, `aba bundle`), all tarballs must be downloaded -- including both
   RHEL 8 and RHEL 9 variants of oc, oc-mirror, etc. The target host's OS
   version is unknown at bundle creation time.

6. **Optional tarballs (govc)**: Always TRY to download govc, but treat download
   failure as fatal only when `platform=vmw`. If `platform!=vmw` and the download
   fails (e.g., GitHub not whitelisted), ignore the failure and continue. This way
   non-vmw users get govc if GitHub is reachable (useful if they switch platforms
   later) but are never blocked by it. Only vmw users are hard-blocked on govc
   download failure.

7. **Shared task IDs between TUI and aba**: TUI and `aba` CLI share task IDs
   by design — a user can stop the TUI and use `aba` (or vice versa) and
   completed tasks carry over.  Commands for a given task ID must be
   semantically equivalent but need not be string-identical.  Centralize
   commands as variables in `include_all.sh` to prevent drift.  Do NOT
   enforce string equality at runtime (a guard that did this caused FATAL
   errors in E2E production due to relative vs absolute paths, `-d` vs
   `--dir`, etc.).

### normalize*()

Config normalization functions. Output ONLY values that exist in config files
(with defaults). Never output derived/computed values. Callers compute derived
values after sourcing.

- `normalize-aba-conf`, `normalize-mirror-conf`, `normalize-cluster-conf`,
  `normalize-vmware-conf`, `normalize-kvm-conf`

### IP math helpers

Utility functions for CIDR arithmetic in `scripts/include_all.sh`:

- `ip_to_int`, `int_to_ip` — dotted-quad ↔ 32-bit integer conversion
- `ip_in_cidr` — test if an IP is within a CIDR
- `cidr_last_ip`, `cidr_host_count` — broadcast address and usable host count
- `suggest_starting_ip` — compute a sensible default node IP (network base + 100, clamped for small CIDRs). Used by `create-cluster-conf.sh` to auto-populate `starting_ip` instead of a placeholder string.

### ensure_*()

Tool presence functions. Download/install CLI tools on demand.

- `ensure_oc`, `ensure_oc_mirror`, `ensure_openshift_install`, `ensure_govc`,
  `ensure_virsh`, `ensure_butane`, `ensure_quay_registry`

### Marker files

Make-owned sentinels that track lifecycle state. Scripts must NOT create or
remove these -- only Makefiles may.

| Marker | Location | Meaning |
|--------|----------|---------|
| `.init` | mirror/, cluster/, cli/ | Directory initialized (image-source link, regcreds, configs) |
| `.available` | mirror/ | Mirror registry installed and reachable |
| `.unavailable` | mirror/ | Registry explicitly marked as not present |
| `.install-complete` | cluster/ | Cluster installation finished |
| `.bootstrap-complete` | cluster/ | Bootstrap phase completed |
| `.preflight-done` | cluster/ | Preflight checks passed |
| `.bundle` | repo root | Marks this tree as an extracted bundle (set by `backup.sh`) |
| `.isc-pinned` | mirror/data/ | ISC was user-edited before bundling -- don't auto-unlock after load |
| `.created` | mirror/data/ | Timestamp sentinel for ISC generation (ISC newer = skip regen) |

---

## State Management

| Location | Purpose | Managed by |
|----------|---------|------------|
| `~/.aba/config` | User-level config overrides | User / install script |
| `~/.aba/runner/` | run_once task state | run_once() only |
| `~/.aba/mirror/<name>/` | Per-mirror credentials, state, config backups | Mirror Makefile + scripts |
| `~/.aba/clusters/<name>.<domain>/` | Per-cluster auth, state, config backups | monitor-install.sh (write), aba.sh (recreate) |
| `~/.aba/ssh.conf` | SSH config for remote commands | Install script |
| `~/.aba/cache/`, `~/.aba/tmp/` | Temporary data | Various scripts; wiped by `aba reset` |
| Marker files (in-tree) | Lifecycle state | Makefiles only |

### Externalized state (ADR-007)

Installed-object state lives outside the working dir in `~/.aba/`:

- **Mirror**: `~/.aba/mirror/<name>/state.sh` — registry identity (reg_host, reg_port, reg_vendor, reg_root, reg_user, reg_pw), operational state (reg_ssh_key, reg_ssh_user, reg_root_opts, reg_fw_opened, reg_running), and version tracking (mirror_ocp_version, last_action, last_action_at, reg_installed_at)
- **Cluster**: `~/.aba/clusters/<name>.<domain>/state.sh` — cluster identity (cluster_name, base_domain, starting_ip, cluster_type, machine_network, prefix_length, platform)

State files use lowercase vars matching config file names. Normalize functions
source state.sh after config; immutable fields (locked after install) are
overridden from state.sh with a stderr warning on drift. Mutable fields
(ops, op_sets) remain editable in config files.

Auth files (kubeconfig, kubeadmin-password) and config backups (cluster.conf,
install-config.yaml, agent-config.yaml, macs.conf, mirror.conf) are stored
alongside state.sh. Backups go in a `backup/` subdir and use `cp -p` to
preserve timestamps (critical for Make dependency tracking).

If a cluster working dir is deleted, `aba delete` recreates it from the
state backup (restoring config files, Makefile, symlinks, markers) and
proceeds normally. The same restore runs when `aba/<name>` is only partly
there (`cluster.conf` missing) and a full backup exists, for these
commands: `info`, `login`, `shell`, `terminal` (`term`), `getco`,
`unstick`, `day2`, `day2-ntp`, `day2-osus`, `day2-virt`, `upgrade`,
`upgrade-mon`, `shutdown`, `startup`, `rescue`, `create`, `ls`, `kill`,
`poweroff`, `delete`, `refresh`, `upload`, `write-usb`, and `deploy`
(`deploy-primed`). `start`, `stop`, `ssh`, `run`, `install`, `bundle`,
`transfer`, and `status` do not restore that partial directory.

The backup is `~/.aba/clusters/<name>.<domain>/` (`state.sh` and
`backup/cluster.conf`). The recreated directory is only `aba/<name>`, a
direct child of the repo root (the directory whose Makefile is the
top-level Makefile). `aba -d <name>` (or `--dir`) recreates a missing
directory there before the command runs. A name that is already the
current directory is filled in place, not nested as `<name>/<name>`. A
missing name with no backup is an error. A missing name whose parent is
not the repo root is an error, and nothing is created in the current
directory. All dirs under `~/.aba/clusters/` are mode 700.

Helper functions (`cluster_kubeconfig()`, `cluster_state_dir()`,
`cluster_is_installed()`) encapsulate lookups — scripts never hard-code
`~/.aba/` paths. Convenience symlinks (`clusterstate ->`, `regcreds ->`)
exist for human browsing; scripts use helpers directly.

---

## Status / Preflight

Each domain (mirror, cluster) has a single status script that is the source
of truth for all state queries and preflight checks. See ADR-014.

### Modes

| Mode | Flag | Output | Use case |
|------|------|--------|----------|
| Human | (default) | Formatted `[ABA]` summary | `aba -d mirror status` |
| Shell | `--shell` | Sourceable key=value pairs | TUI, other scripts |
| Preflight | `--preflight` | Interactive checks via `ask()` | Makefile dep for save/sync |

Pattern follows `transfer-info.sh` (shell mode) and `ask()` conventions.

### Makefile integration

`status-preflight` is a PHONY dependency of mutating targets (`save`, `sync`),
placed before `data/imageset-config.yaml` so preflight can fix config before
ISC generation. Background ISC generation (TUI) targets the ISC directly and
is unaffected.

### Scripts

| Script | Domain | Makefile |
|--------|--------|----------|
| `scripts/mirror-status.sh` | Mirror state + preflight | `mirror/Makefile` |
| (future) `scripts/cluster-status.sh` | Cluster state | cluster Makefile |

**Invariant**: All intelligence lives in the status script. The TUI and other
consumers are dumb readers of `--shell` output.

**`--runtime` mode** (ADR-008): Lightweight registry runtime state for TUI
menu rendering. Infers `reg_state` (ready|installed|stopped|absent) from
`.available` marker + `state.sh` fields (`reg_running`, `mirror_ocp_version`,
`last_action`). Only calls `check_release_image()` when state is ambiguous.
Self-heals `reg_running` on crash detection (registry unreachable but
`reg_running=true`). Cached via `run_once` (`aba:mirror:runtime`) with
`aba_mirror_runtime_*` wrapper functions in `include_all.sh`.

---

## TUI Progress Dialog

Long-running workflows (mirror save/sync/load, cluster install) display
structured multi-step progress via `dialog --mixedgauge`. See ADR-016.

### How it works

Scripts call `aba_progress()` to emit events (PLAN, START, DONE, FAIL, etc.)
to a FIFO. The TUI reads the FIFO in a single-process event loop — no state
files, no background reader, no races. The command runs in a real PTY
(`pty-run.py`) so it gets full terminal behavior; output is captured to a log
for the "View Output" feature.

### Adding progress to a workflow

1. **Makefile**: Add a PHONY `_plan-<target>` prerequisite that emits PLAN events:
   ```makefile
   _plan-save:
   	@scripts/plan.sh save

   save: _plan-save .init .rpmsext status-preflight data/imageset-config.yaml
   ```

2. **Script**: Call `aba_progress` at phase boundaries:
   ```bash
   aba_progress "START|mirror"
   # ... do the work ...
   aba_progress "DONE|mirror"
   ```

3. **TUI**: Call `_exec_with_progress "command" "Title"` instead of
   `_exec_in_tui`.

`aba_progress()` is a no-op when `ABA_PROGRESS_FIFO` is unset (CLI mode).
PHONY `_plan` targets only write to the FIFO — no filesystem side effects,
no-op without the FIFO.

**Invariant**: Progress reporting must never change the behavior of a command.
A workflow must produce identical results whether or not `ABA_PROGRESS_FIFO`
is set.

---

## TUI Testing and Baselines

### Purpose

TUI tests are automated functional tests that exercise the TUI through a
remote tmux session, sending keystrokes and verifying screen content.  They
serve as the primary regression gate for TUI and ABA changes alike — any
code change that breaks a TUI test must be fixed before release.

### Test structure

Tests live in `test/func/` and share a common library:

| File | Role |
|------|------|
| `tui-test-lib.sh` | Shared library: SSH helpers, screen capture, assertions, ISC verification, progress waiting, cleanup |
| `test-tui-all.sh` | Master runner: executes all tests in order, collects per-test pass/fail counts, prints summary |
| `test-tui-*.sh` | Individual test scripts (smoke, navigation, operators, images, lifecycle, upgrade, etc.) |

### Baseline concept

A **baseline** is a verified full run of `test-tui-all.sh` where every test
passes (0 FAIL across all suites).  The baseline proves that the current
code + test combination produces correct results.

**Establishing a baseline:**

1. Deploy the latest code to the test host (`test/func/` + `scripts/` + `tui/`).
2. Ensure a clean environment (no leftover VMs using cluster IPs, disk space
   adequate, mirror registry running).
3. Run the full suite: `TUI_TEST_HOST=<host> TUI_CLUSTER_NAME=<name> bash test/func/test-tui-all.sh`
4. **Verify** the results: every test must show 0 FAIL in the summary.
   Additionally, review screenshot files in `/tmp/tui-test/` to confirm the
   TUI rendered expected content (not just that patterns matched).
5. Record the baseline: commit hash, date, host, total PASS count, per-test
   counts.  This is the reference point for regression detection.

**Detecting regressions:**

After any code change (TUI, scripts, Makefiles, templates), re-run the full
suite.  Compare results against the baseline:

- **New FAIL** in a previously-passing test → regression in the code.
  Fix the code, not the test (unless the test itself was wrong).
- **PASS count decreased** without new FAILs → a test assertion was
  silently skipped.  Investigate why.
- **PASS count increased** → new assertions added.  Update the baseline.

**When to update the baseline:**

- After fixing a genuine bug that required test changes.
- After adding new test assertions (ISC verification, new workflows, etc.).
- After TUI behavior intentionally changes (new menu items, renamed labels,
  restructured navigation).
- Never silently — always re-run the full suite and verify 0 FAIL before
  declaring a new baseline.

### Test categories

Tests run in dependency order (the master runner enforces this):

| Category | Examples | Destructive? | Duration |
|----------|----------|-------------|----------|
| Quick / Non-destructive | Smoke, Help, Nav, Wizard, Operators, Mirror Config, Payload Deep, Cluster Pages, DISCO Smoke, Operators Deep, Settings Deep, Addl Images Deep, Platform Config, ISC Verify, Progress Integration | No | ~15 min total |
| Destructive | Mirror Workflow, Cluster Install, Day-2 Deep, Day-2 Operations, Upgrade, Lifecycle | Yes (creates/deletes VMs, modifies mirror) | ~60–90 min total |

Quick tests may run in any order.  Destructive tests depend on prior state
(e.g. Day-2 requires a running cluster from Cluster Install).

### ISC round-trip verification

When tests add or remove operators/images through the TUI, they must verify
the ImageSetConfiguration (ISC) file reflects those changes.  This is the
"round-trip" check: TUI action → config change → ISC regeneration → file
content matches.  Library helpers: `tui_assert_isc_contains`,
`tui_assert_isc_not_contains`, `tui_wait_isc_file`.

### Pre-test cleanup

`tui_pre_cleanup()` runs before destructive tests to prevent disk-full
failures.  It is conservative: prunes unused podman images, deletes tar files
only if already loaded into the mirror (`.oc-mirror-exit-code == 0`), but
preserves `~/.oc-mirror` download cache to avoid re-downloading.

### Background screenshot monitoring

Long-running TUI tests (cluster install, upgrade, lifecycle) can take 20–60
minutes each.  Rather than blocking on a single long sleep, use a background
screenshot monitor that captures the tmux pane state continuously:

1. A lightweight loop on the test host captures `tmux capture-pane` output
   every 2 seconds to a fixed file (e.g. `/tmp/tui-monitor/latest.txt`).
2. The monitoring agent wakes every 60 seconds, reads the latest capture,
   checks for progress/completion/errors, and reports status.
3. Old captures are overwritten automatically (single file, not accumulating).

This decouples observation from action: the test runs uninterrupted while
progress is checked asynchronously.  Early failures are detected within
60 seconds instead of waiting for the full timeout.

Example monitor script (runs on the test host):

```bash
#!/bin/bash
mkdir -p /tmp/tui-monitor
while true; do
    tmux capture-pane -t tui-test -p > /tmp/tui-monitor/latest.txt 2>/dev/null
    sleep 2
done
```

---

## Makefile Structure

| Makefile | Location | Scope |
|----------|----------|-------|
| Root `Makefile` | repo root | Top-level orchestration, `init`, `tar`, `mirror`, `cluster`, `clean`, `reset` |
| `Makefile.mirror` | `templates/` (symlinked to `mirror/`) | Mirror lifecycle: `install`, `sync`, `save`, `load`, `uninstall`, `verify` |
| `Makefile.cluster` | `templates/` (symlinked to cluster dirs) | Cluster lifecycle: `install-config`, `agent-config`, `preflight`, `install`, `delete` |
| `cli/Makefile` | `cli/` | CLI tool downloads and installation |
| `rpms/Makefile` | `rpms/` | RPM tarball download/install |
| `bundles/v2/Makefile` | `bundles/v2/` | Curated bundle creation pipeline |

### Download safety

All Makefiles that download files via `curl` use `.DELETE_ON_ERROR` to ensure
partial/corrupt files are removed when a recipe fails. Without this, Make
considers a partial file "up to date" on the next run and silently skips the
re-download. Affected: `cli/Makefile`, `templates/Makefile.mirror`,
`test/Makefile`.

---

## Script Calling Rules

1. Scripts under `scripts/` are called ONLY via Make targets or `aba` CLI
2. Repo files are `$ABA_ROOT/...`. Work-directory files stay relative to the directory the command runs in. `$ABA_ROOT` is assigned only in `aba.sh`, `scripts/include_all.sh`, and `tui/v2/abatui2.sh` (ADR-020)
3. Scripts that `cd` from `$0` must resolve symlinks:
   `SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd -P)"`
4. A runtime guardrail (env var check) is planned to enforce rule 1 (backlog)

---

## Primed Workflow (DevOps / hands-off deployment)

The "primed" use case targets DevOps environments where ALL cluster configuration
is known in advance on the connected side. An external pipeline or operator
generates the configs; ABA bundles them into a deployment-ready package that
requires only a single command on the disconnected side (for virtualized
platforms; bare-metal retains its guided step-by-step flow).

This is also the workaround for configurations that `cluster.conf` cannot yet
express (per-node `rootDeviceHints`, per-role NIC names — see BACKLOG): the user
supplies their own `agent-config.yaml` and marks the dir as "primed".

### Commands

| When   | Command                            | Alias               | Purpose                              |
|--------|------------------------------------|---------------------|--------------------------------------|
| Day 0  | `aba bundle-primed`                | `aba bundle --primed` | Full bundle with pre-configured dirs |
| Day N  | `aba transfer-primed`              | `aba transfer`      | Lightweight configs-only tar         |
| Disco  | `aba -d <cluster> deploy-primed`   | `aba -d <cluster> deploy` | One-command pipeline          |

### Key marker: `.primed`

Placed in cluster dirs that have both `install-config.yaml` and `agent-config.yaml`.
Guards `agent-config.yaml` regeneration (Make skips it). `install-config.yaml` is
ALWAYS regenerated because it needs the disconnected registry CA cert.

### Transfer artifacts

- `aba-transfer.tar` — ISC and CLI tarballs (from `aba save`)
- `aba-transfer-configs.tar` — primed cluster dirs (from `aba transfer-primed`)
- Both live in `mirror/data/` so `cp mirror/data/*.tar` transfers everything

### Config-only transfers

When `aba -d mirror load` finds config tars but no `mirror_*.tar`, it extracts
the cluster dirs and exits successfully without attempting image loading.

### Future

Container image delivery via Podman (WIP) will leverage the same primed configs.

See ADR 010 for full rationale.

---

## Waved day2-custom-manifests

Independent of "primed" — available to any cluster using custom day-2 manifests.

### Auto-detected modes

1. **Waved** (numbered subdirs present): Subdirs named `[0-9]*` are applied as
   waves in `sort -V` order. Optional `.wait` file gates the next wave via
   `oc wait`. Top-level flat files are applied before any waves.

2. **Flat** (no numbered subdirs): Legacy behavior — all `.yaml/.yml` files
   applied in alphabetical order. Backward compatible.

### .wait file format

Each line is one `oc wait` argument list. It is split on whitespace and
passed to `oc wait` as is. Shell quoting is not processed, so quotes reach
`oc` literally. Empty lines and `#` comment lines are skipped. A
whitespace-only line is not skipped and fails the gate. A last line without
a trailing newline is ignored, so that gate does not run.

```
--for=condition=available deployment/my-operator -n my-ns --timeout=120s
--for=jsonpath={.status.phase}=Active namespace/my-ns --timeout=120s
```

A failed `oc wait` stops day-2 with an error (fix the issue and re-run day2).

See ADR 011 for full rationale.

---

## Host packages

`./install` installs the whole RPM set in one step. That set is the union of
`templates/rpms-external.txt` (connected host) and `templates/rpms-internal.txt`
(air-gapped bastion). A package a later command may need belongs on those
lists. The admin is not asked to add one more package afterwards.

`libvirt-client` and `virt-install` are on both lists. A connected host and a
disconnected bastion can both create KVM guests. `ensure_virsh` still installs
them at the moment of use when they are missing.

conno and disco can `dnf` a missing package when a test needs it. The
package proxy on those hosts stays reachable with disco's internet NIC down.
A test does not bring that NIC up to install packages. A missing package is
not a reason to remove it from either list.

## Non-goals

Things ABA intentionally does not do (currently):

- **ABA does not manage the mirror/bastion host OS.** The user provisions RHEL.
  `./install` installs the RPM lists above.
- **ABA does not provide HA for the mirror registry.** Single-instance Quay or
  Docker registry.
- **ABA does not currently manage DNS or DHCP.** These are prerequisites the user
  configures; ABA validates them via preflight checks. Optional dnsmasq/chronyd
  deployment is a potential future feature.
- **ABA is not a general-purpose container management tool.** It installs
  OpenShift clusters using a mirror registry workflow.
- **ABA does not manage the TUI as a separate product.** The TUI is a convenience
  wrapper around the same Make/script infrastructure.

---

## Observability

### Debug logging (aba_debug)

When `DEBUG_ABA` is set (via `aba --debug` / `aba -D` / `export DEBUG_ABA=1`),
scripts log diagnostic information to stderr via `aba_debug`. Debug output is
invisible to users unless explicitly enabled.

#### What must be logged

**Tier 1 -- every invocation of these external commands must have a preceding
`aba_debug "Running: ..."` call:**

| Command | Why |
|---------|-----|
| `oc-mirror` | Core mirroring engine; failures waste hours. Log full command + flags. |
| `openshift-install` | Cluster installer; expensive failures. Log subcommand + dir. |
| `govc` | VMware VM lifecycle; silent failures leave orphan VMs. Log subcommand + VM name. |
| `virsh` | KVM VM lifecycle; same orphan risk. Log subcommand + domain name. |
| `oc` | Cluster operations (day2, startup, shutdown). Log subcommand + key args. |
| `make` (internal) | Orchestration dispatch; wrong target is subtle. Log target + directory. |

Script entry/exit logging (`aba_debug "Starting: $0 $*"`) is recommended but
not mandatory for every script.

#### Format contract

- **Use `$exec_cmd`** to define the command once, log it, execute it.
  This eliminates drift between what is logged and what runs.
  `exec_cmd` is reserved for this purpose -- never use `$cmd` (already
  used for other purposes in many scripts).

  ```bash
  exec_cmd="govc vm.power -on $vm_name"
  aba_debug "Running: $exec_cmd"
  $exec_cmd
  ```

  For commands needing `eval` (pipes, redirects, embedded quotes):

  ```bash
  exec_cmd="oc get nodes --no-headers"
  aba_debug "Running: $exec_cmd"
  eval $exec_cmd
  ```

  For scripts that already use `$cmd` (e.g. `vmw-create.sh`,
  `reg-uninstall.sh`), add `aba_debug "Running: $cmd"` before the
  existing execution -- do not introduce a second variable.

- Output: always stderr, never stdout (handled by `aba_debug` itself)
- Gate: `DEBUG_ABA` env var (empty = silent, non-empty = active)
- Timestamp: added automatically by `aba_debug`
- **Consecutive dedup**: `aba_debug` suppresses consecutive identical messages
  automatically. This means polling functions (called every N seconds by
  `aba_wait_show`) can and should include `aba_debug` calls -- the first
  invocation is logged, subsequent identical calls are silently suppressed.
  No special exception needed for polling code.
- For commands in heredocs or remote SSH, log what will be sent:
  `aba_debug "Running on $host: <command>"`

#### Non-goals (for now)

- Tier 2/3 commands (podman, ssh, curl, skopeo, firewall-cmd, dnf, tar) --
  future work, tracked in BACKLOG.md
- Structured/JSON logging
- Log levels beyond debug/info

---

## Coding Conventions

- Tabs for indentation, never spaces
- Empty lines must be truly empty (no trailing whitespace)
- Never use `(( var++ ))` -- use `var=$(( var + 1 ))` (exit code 1 when var is 0)
- `aba_debug` for debug logging to stderr (never stdout)
- `[ABA]` prefix only on operational messages, not banners
- Prefer `if ! cmd; then` over disabling `set -e` / ERR traps
- Comments explain WHY, not WHAT
- Scripts invoked by Makefile recipes must default `INFO_ABA=1` so
  `aba_info`/`aba_warn` output works both via `aba` CLI and `make` directly:
  `[ -z "${INFO_ABA+x}" ] && export INFO_ABA=1`
