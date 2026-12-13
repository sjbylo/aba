# ABA Backlog

Known issues, planned improvements, and ideas. Contributions welcome via
Issues or Pull Requests.

## Rules for this file

- NEVER include passwords, tokens, certificates, real hostnames, IP
  addresses, or other credentials.
- Use example.com domains and placeholder values in reproducers.

## Entry format

<!-- Example entry (copy this as a template):

## Title of the issue or improvement

**Severity:** HIGH | MEDIUM | LOW
**Status:** Planned | In Progress | Done
**Added:** YYYY-MM-DD

**Problem:** 2-3 sentences describing what the user experiences.

**Root cause:** Technical explanation of why this happens.

**Proposed fix:** Description of the planned approach (code snippets OK).

**Workaround:** How to avoid the issue until it's fixed (if any).

**Reproducer:** (optional) Steps to reproduce.

-->

---

## #B0: mirror.conf timestamp triggers unnecessary registry reinstall

**Severity:** MEDIUM
**Status:** Planned
**Added:** 2026-10-31

**Problem:** After the TUI or CLI edits `mirror.conf` (e.g., changing OCP version,
operators, or channel), the file's mtime becomes newer than `.available`.  The next
`sync`, `save`, or `load` triggers Make to re-run the `.available` recipe, which
attempts a full registry reinstall.  If the registry is remote or temporarily
unreachable, this fails and blocks the operation entirely.  In the TUI, this also
prevents the progress dialog from showing (PLAN events never fire because install
fails before sync starts).

**Root cause:** The Makefile uses `mirror.conf` as a dependency for `.available`:
`.available: mirror.conf | .init .rpmsext $(_REGISTRY_PREREQ)`.  This is correct
when registry settings change (hostname, port, vendor, credentials), but not every
`mirror.conf` edit requires a registry reinstall — changing operators, OCP version,
channel, or upgrade targets only affects the ImageSet config, not the registry itself.

**Proposed fix:** Split `mirror.conf` into registry-affecting fields and
payload-affecting fields.  Only trigger `.available` rebuild when registry settings
actually change.  Options:
- Extract a checksum of registry-relevant fields; only invalidate `.available` when
  the checksum changes.
- Use a separate stamp file (e.g., `.reg-conf-checksum`) that tracks only the
  registry fields.

**Workaround:** Run `touch mirror/.available` to reset the timestamp, or
`aba -d mirror verify` to re-stamp `.available` after confirming the registry is up.

---

## #B1: TUI confirm dialog: show estimated mirror size

**Severity:** LOW
**Status:** Planned
**Added:** 2026-10-31

**Problem:** Before sync/save/load, the TUI confirmation dialog shows OCP
version, operator count, and disk warnings — but only when disk space is
tight.  The user has no idea how large the operation will be when free space
is ample (e.g. "~23 GB needed" is useful even with 200 GB free).

**Root cause:** `mirror-status.sh --shell` already computes `estimate_bytes`
(via `estimate-isc-size.sh`) but only exposes it in the `disk_*_summary`
fields, which are suppressed when the disk level is `ok`.

**Proposed fix:** Add an `estimate_size` output field to `mirror-status.sh
--shell` (always emitted, human-formatted e.g. "23 GB").  Have
`_mirror_op_confirm` always display an "Estimated size: ~23 GB" line in the
summary, with neutral styling when OK and red when tight/short.

---

## #B2: Viewing oc-mirror logs after sync/save/load (idea)

**Severity:** LOW
**Status:** Idea
**Added:** 2026-10-31

**Problem:** After sync/save/load, scrolling back through terminal output
is garbled — oc-mirror uses `\r` carriage returns and ANSI escape codes
for dynamic progress bars which render as garbage in scrollback / `less`.

**Root cause:** Terminal scrollback records every `\r` overwrite as raw
bytes.  `less` and terminal scrollback replay them as truncated/overlapping
lines.  oc-mirror already writes a clean structured log to
`mirror/data/working-dir/logs/oc-mirror-YYYYMMDD_HHMMSS.log` with all
INFO/WARN/ERROR messages, results, and timing — but users don't know it
exists.

**Workaround:** `less -R` renders ANSI colors natively:
`less -R mirror/data/working-dir/logs/oc-mirror-*.log`

**Possible idea (Phase 1):** Add `aba mirror log` Make target to open the
latest log in `less -R`.  May not be needed if the workaround is sufficient.

**Proposed fix (Phase 2 — moderate risk):** Wrap oc-mirror execution with
`script -q` to capture full terminal output (including per-image progress)
to a file while preserving TTY behavior.  Post-process the capture: split
on `\r`, strip ANSI, keep only the last version of each progress line.
Risks: signal handling, exit code masking, PTY allocation quirks.  Requires
E2E testing across sync/save/load before release.

**What Phase 1 gives:** All INFO messages, results, timings, errors.
**What Phase 2 adds:** Per-image `✓`/`↑` progress lines.

---

## #B3: Multiple ABA repos on same host: shared state conflict

**Severity:** LOW
**Status:** Planned
**Added:** 2026-10-31

**Problem:** When two ABA repositories exist on the same host (e.g. `~/aba`
and a bundle-extracted repo), they share state via `~/.aba/mirror/`.  If
repo A installs the registry, repo B sees `.available` / `state.sh` but
lacks the `omr/mirror-registry` binary.  Uninstall from repo B fails with
a confusing "omr binary not found" error.

**Root cause:** `regcreds/state.sh` is shared (symlinked to `~/.aba/`), but
binaries and marker files are per-repo.  No mechanism tracks which repo
performed the install.

**Proposed fix:** Add `reg_installed_from=<path>` to `state.sh` during
install.  On uninstall/stop/start, compare with `$PWD` and abort with a
clear message: "Registry was installed from `<path>`. Run the operation
from that directory."  Alternatively, copy the OMR binary to a shared
location under `~/.aba/mirror/bin/`.

**Workaround:** Run install/uninstall from the same ABA repo that originally
installed the registry.  Or manually delete `~/.aba/mirror/mirror/state.sh`
to clear stale state.

---

## #B4: Prepare Upgrade: toggle candidate channel versions on/off

**Severity:** LOW
**Status:** Planned
**Added:** 2026-10-31

**Problem:** The "Prepare Upgrade for Transfer" dialog shows candidate-channel
versions with `[switch to candidate]` labels alongside stable/fast versions.
Candidate versions are pre-release and less tested — showing them by default
risks users accidentally selecting a candidate upgrade, especially for z-stream
bumps that are only marginally newer than the latest stable.

**Proposed fix:** Add a toggle option in the menu (e.g.
`f  Show candidate versions: off`) that controls whether candidate-channel
versions are displayed. Off by default. Versions from fast or stable channels
should still show normally with their `[switch to ...]` labels — only candidate
is hidden behind the toggle.

**Workaround:** Ignore items marked `[switch to candidate]`, or use `h`
(Change channel) to switch to candidate explicitly.

---

## #B5: Add operator/cluster checks to "aba status" command

**Severity:** LOW
**Status:** Partially Done (`aba status` and `aba -d <cluster> status` exist, with human output, `--all`, and `--shell`. No `--full` operator or CSV checks.)
**Added:** 2026-10-31

**Problem:** Pre-flight checks like "is the Cincinnati operator available on
the cluster?" or "is kubevirt-hyperconverged mirrored?" are currently only
done inline in the TUI Day-2 flow. Users running CLI workflows have no way to
check readiness before running Day-2 operations.

**Design principle:** TUI is dumb, `aba` is smart. All complex logic lives
in `aba status`; the TUI just calls `aba status --shell` and displays results.

**Fast checks (default, instant — read config/marker files):**
- OCP version, channel, platform (from aba.conf)
- Mirror registry type + state: installed/running/stopped (marker files)
- Last sync version + date (mirror metadata)
- Clusters: list with install state (marker files)
- CLI tool versions: oc, oc-mirror, openshift-install
- ISC: configured operator count + names (parse yaml)

**Slow checks (behind `--full` flag — needs cluster API, 5s+ timeout):**
- Cluster health: node status, cluster operators (degraded/progressing)
- Operator availability on the cluster (packagemanifests)
- Installed operators (CSVs) — OSUS, virt, etc.
- Internet connectivity (already cached by run_once)

**Interface:** `aba status --shell` outputs key=value pairs for the TUI to
eval. `aba status` (no flag) prints human-readable summary. `aba status --full`
includes slow cluster checks. Per-cluster: `aba status --dir <cluster>`.

---

## #B6: Audit progress dialogs for "next steps" advice on error paths

**Severity:** MEDIUM
**Status:** Planned
**Added:** 2026-10-30

**Problem:** When a long-running TUI operation fails (sync, save, load, bundle,
day2, install mirror, etc.), the progress dialog shows "Stopped before all
steps finished" or a generic error, but gives no guidance on what to do next.
Users are left guessing whether to retry, check logs, fix config, or ask for
help.

**Proposed fix:** Audit every `_exec_with_progress` / progress-tracked workflow
and ensure each error/stopped outcome includes actionable "next steps" advice,
e.g. "Check the TUI log at ~/.aba/tui.log", "Run 'aba mirror sync' to retry",
"Verify your pull secret is valid", etc. The advice should be context-specific
to the operation that failed, not a one-size-fits-all message.

---

## #B7: Guard ISC generation helpers against incomplete config

**Severity:** LOW
**Status:** Planned
**Added:** 2026-10-30

**Problem:** The `tui_ensure_isconf()` and `tui_wait_isconf()` helpers trigger
ISC generation (`make -sC mirror isconf`) which depends on `aba.conf` having
`ocp_version`, `ocp_channel`, `platform`, and a valid `pull_secret_file`. If
called before the setup wizard completes (config incomplete), the generation
fails and `run_once` stores the error exit code. This stale error can cascade
into the Payload menu, showing a confusing error dialog on first entry.

**Root cause:** The helpers assume config is complete. The startup call site in
`abatui2.sh` is currently guarded with `_direct_config_complete`, but the guard
is external — other call sites rely on being structurally unreachable before
the wizard runs, which is fragile if new call sites are added.

**Proposed fix:** Move the `_direct_config_complete` guard into the helpers
themselves (silent no-op when config is incomplete). Remove the external guard
from `abatui2.sh`. This provides defense-in-depth: no caller can accidentally
trigger ISC generation with incomplete config, even if new call sites are added
later.

**Workaround:** None needed — current code works because post-wizard call sites
are structurally safe, and the startup site is already guarded.

---

## #B8: TUI "Install Cluster" auto-detect picks already-installed cluster

**Severity:** LOW
**Status:** Planned
**Added:** 2026-10-30

**Problem:** When the user selects "Install Cluster" in the TUI, the wizard
auto-detects the most recently modified `cluster.conf` as the default cluster
name. If that cluster is already installed (e.g. shut down), the user is
immediately shown a "Cluster Already Installed — create a new cluster instead?"
dialog. This is confusing — the user expected to go straight to the cluster
wizard, not be questioned about an existing cluster they didn't choose.

**Root cause:** `cluster_install_flow()` picks the latest `cluster.conf` by
mtime (`ls -t */cluster.conf | head -1`) and then checks `.install-complete`.
There is no intermediate cluster-picker step.

**Proposed fix:** When multiple cluster dirs exist and the auto-detected one is
already installed, show a cluster picker listing all dirs with their status
(installed / shut down / not installed) so the user can choose which cluster to
work with, or create a new one. Only skip straight to the wizard when there is
a single un-installed cluster or no clusters at all.

**Workaround:** Select "New Cluster" in the dialog, then type the desired
cluster name on the first wizard page.

---

## #B9: Multi-value image_source for multi-mirror clusters

**Severity:** MEDIUM
**Status:** Planned
**Added:** 2026-10-30
**ADR:** `devel/adr/017-multi-value-image-source.md`

**Problem:** To integrate multiple mirrors with one cluster, the user must
create a separate cluster directory per mirror (via `aba import` or manual
copy), making it look like multiple clusters when it's really one.  This is
confusing and fragile.

**Root cause:** `image_source` in `cluster.conf` is a scalar value.
`day2.sh` reads it to determine which mirror's CatalogSources, IDMS, CA,
and pull-secret to apply.  Only one mirror per cluster directory is possible.

**Proposed fix:** Allow `image_source` to be a comma-separated list
(e.g. `image_source=mirror,mm2,enclave3`).  `day2` would loop over all
mirrors.  `--mirror-name mm2` on an existing cluster would append to the
list.  See ADR-017 for the full design.

**Workaround:** Create a second cluster directory pointing at the second
mirror: `aba import --kubeconfig <cluster>/auth/kubeconfig --name mm2-test
--image-source mm2 --force` then `aba --dir mm2-test day2`.

---

## #B10: oc-mirror v2 load: stale .history causes "manifest unknown" on retry

**Severity:** HIGH
**Status:** Done (v1.4.2: `_run_oc_mirror_with_retry` deletes `.history` between retries)
**Added:** 2026-10-15

**Problem:** When `oc-mirror --v2 ... --from file://. docker://...` (diskToMirror/load)
fails and ABA retries, every subsequent attempt fails with "manifest unknown" for all
images (0/N mirrored).

**Root cause:** oc-mirror creates `working-dir/.history` entries during the load to track
processed images. Between retries, ABA kills the orphaned internal registry on port 55000
(necessary to free the port). On retry, oc-mirror starts a fresh empty registry but reads
the stale `.history` — thinks images are already cached, skips re-populating the registry,
and every manifest lookup returns 404.

**Fix applied:** Delete `data/working-dir/.history` between retries in
`_run_oc_mirror_with_retry()` (scripts/include_all.sh), right after the port 55000
cleanup. This forces oc-mirror to re-process all images against the fresh registry.
No adverse side effects — the internal registry is empty anyway so there's nothing
to resume from.

**Verify:** The `create-bundle-to-disk` E2E suite exercises save→load with retries.
Confirm the suite passes with the fix deployed. Also verify manually that a forced
first-attempt failure (e.g. kill oc-mirror mid-load) recovers cleanly on retry.

**Upstream:** Consider filing a bug with Red Hat — oc-mirror v2 should either not
write `.history` during diskToMirror, or should clear it when it starts a fresh
internal registry.

---

## #B11: Catalog extraction: content-driven try JSON then YAML (ignore extension)

**Severity:** MEDIUM
**Status:** Planned
**Added:** 2026-10-15

**Problem:** Operator catalog packages sometimes ship the wrong content for the
file extension (e.g. JSON in `catalog.yaml` — serverless-operator). We only
sniff JSON-in-`.yaml` via `head -c1 == '{'`. We do **not** handle the reverse
(YAML content in a `.json` file). Extension-based dispatch remains fragile.

**Proposed fix:** Ignore extension for the parse path. Add a helper that tries
JSON extraction first, then YAML, and use it for every candidate file under
each operator dir:

```bash
_extract_from_file() {
	local dir="$1" f="$2"
	_extract_from_json "$dir" "$f" && return 0
	_extract_from_yaml "$f"
}
```

Prefer known names first (`package.json`, `catalog.json`, `index.json`,
`package.yaml`, then `*.json` / `*.yaml` / `*.yml`). Record skipped dirs when
nothing extracts. Remove the `head -c1` special cases.

Do **not** shell out to `file`/`type` (dependency + unreliable on short FBC
blobs). Do **not** land this in a rush — needs a focused func test with both
mislabel directions before merging.

**Workaround:** Current `head -c1` fix on `dev`/`main` covers the known
JSON-in-`.yaml` case (serverless-operator).

---

## #B12: Catalog / operator-index refresh must be best-effort (never abort ABA)

**Severity:** HIGH
**Status:** Planned
**Added:** 2026-10-15

**Problem:** Refreshing operator catalog indexes (redhat / certified / community)
is treated as a hard requirement. If extraction is incomplete (e.g. 150/151
operators because one package ships JSON content in a `.yaml` file, or a
transient pull/parse glitch), ABA aborts the whole workflow — `aba isconf`,
bundle configure, TUI mirror setup, etc. Catalog indexes are a convenience for
operator browsing and imageset generation; a missing or partial index should
not block install, sync, save, or bundle builds.

**Root cause:** `download-catalog-index.sh` (and callers via `catalogs-wait`)
fails closed on incomplete extraction (`op_count != expected_count`) and
surfaces that as a fatal Make/CLI error.

**Proposed fix:** Make catalog refresh **best-effort only**:
- Warn loudly on incomplete/failed extraction (which packages skipped, counts).
- Keep any partial index that was produced (better than nothing).
- Do **not** `aba_abort` / fail Make targets solely because an index is short.
- Operator selection / ISC generation should degrade gracefully (warn if an
  operator cannot be resolved from the index; allow retry / refresh later).

**Workaround:** Re-run `./install` to clear the task cache; ensure the JSON-in-
`.yaml` extractor fix is present; or use a branch that already has a complete
shipped index under `catalogs/`.

---

## #B13: Suppress output for excluded image categories during sync/save

**Severity:** LOW
**Status:** Planned
**Added:** 2026-10-15

**Problem:** When operators, additional images, or release images are excluded
(via `exclude` settings), `aba sync` / `aba save` still outputs messages about
those categories — e.g. "All operator catalogs ready", "Additional images: 1",
"Verifying release image availability". This is confusing because it implies
work is being done for categories the user explicitly excluded.

**Proposed fix:** Guard each category's output behind a check for its exclusion
state. If operators are excluded, skip catalog fetching messages and "To add
operators..." hints. If additional images are excluded, skip the count message.
If release images are excluded, skip the release image verification message.
The `[ABA] Excluded: ...` summary line at the end is sufficient.

---

## #B14: Cross-validate networking values (IPs, CIDRs, collisions)

**Severity:** MEDIUM
**Status:** Partially Done (`_validate_network_consistency` does the four checks and `verify-cluster-conf` calls it. The TUI networking page does not.)
**Added:** 2026-10-14

**Problem:** The networking page (Cluster — Networking) validates each field
individually (valid IP? valid CIDR?) but does not cross-validate fields against
each other. A user can configure values that are individually valid but
collectively broken — e.g. a gateway outside the machine network, a starting IP
that collides with the DNS server, or node IPs that overlap the gateway.

The core (`_valid_cluster_name` block in `include_all.sh`) already checks:
- starting_ip is within machine_network CIDR ✅
- all node IPs fit within machine_network CIDR ✅
- api_vip / ingress_vip within machine_network CIDR ✅
- api_vip ≠ ingress_vip ✅

But these checks were **missing** (now implemented):
1. **Gateway within CIDR** — next_hop_address must be inside machine_network
2. **Starting IP ≠ network/broadcast** — starting_ip should not be the network
   address or broadcast address of the CIDR
3. **IP collision detection** — no two of {starting_ip..last_node_ip, gateway,
   api_vip, ingress_vip} should overlap
4. **VIPs outside node range** — api_vip and ingress_vip should not fall within
   the starting_ip..starting_ip+N range

**Proposed fix:** Create a shared function `_validate_network_consistency()` in
`include_all.sh` that performs all cross-checks using the existing `ip_in_cidr`,
`ip_to_int`, `int_to_ip`, and `cidr_last_ip` helpers. Returns 0 on success,
prints all errors to stderr (so the user sees every problem, not just the first).

```bash
# include_all.sh
_validate_network_consistency() {
    local ret=0
    local net_addr prefix_length
    net_addr="${machine_network%/*}"    # already split by caller
    # ... or accept args

    # 1. Gateway within CIDR
    if [ -n "${gateway:-}" ]; then
        ip_in_cidr "$gateway" "$net_addr" "$prefix_length" || {
            echo_red "Error: gateway ($gateway) is outside machine_network ($machine_network)" >&2
            ret=1
        }
    fi

    # 2. Starting IP is not network or broadcast address
    local net_int=$(ip_to_int "$net_addr")
    local bcast=$(cidr_last_ip "$net_addr" "$prefix_length")
    if [ "$starting_ip" = "$net_addr" ] || [ "$starting_ip" = "$bcast" ]; then
        echo_red "Error: starting_ip ($starting_ip) is the network or broadcast address" >&2
        ret=1
    fi

    # 3. Collision detection: build list of reserved IPs, check node range
    local -A reserved=()
    [ -n "${gateway:-}" ]     && reserved["$gateway"]="gateway"
    [ -n "${api_vip:-}" ]     && reserved["$api_vip"]="api_vip"
    [ -n "${ingress_vip:-}" ] && reserved["$ingress_vip"]="ingress_vip"
    # Check each node IP against reserved
    local start_int=$(ip_to_int "$starting_ip")
    local total=$(( num_masters + num_workers ))
    for (( i=0; i<total; i++ )); do
        local node_ip=$(int_to_ip $(( start_int + i )))
        if [ -n "${reserved[$node_ip]:-}" ]; then
            echo_red "Error: node IP $node_ip collides with ${reserved[$node_ip]}" >&2
            ret=1
        fi
    done

    return $ret
}
```

Call this function:
- In the **core** `normalize_cluster_conf` / validation block (where existing
  `ip_in_cidr` checks already run)
- In the **TUI** networking page, on "Next" — show a msgbox with all errors
  before allowing the user to proceed

**TUI integration sketch:**
```bash
# tui-cluster.sh — when user presses Next on networking page
local _net_errors
_net_errors=$(_validate_network_consistency 2>&1) || {
    dlg --backtitle "$(ui_backtitle)" --title "Network Errors" \
        --msgbox "$_net_errors" 0 0
    continue
}
```

**Workaround:** Currently, errors are caught later during `verify-config.sh`
or at install time, but with less helpful messages.

---

## #B15: Review all aba_progress calls for correctness and completeness

**Severity:** MEDIUM
**Status:** Planned
**Added:** 2026-10-13

**Problem:** The TUI progress dialog relies on `aba_progress` calls in scripts
to drive the weighted progress bar. If calls are missing, misordered, or have
wrong weights, the progress bar stalls, jumps, or finishes early — confusing
the user.

**Proposed fix:** Audit every script that emits `aba_progress` (mirror install,
save, sync, load, bundle) against its corresponding `_progress_plan-*` Makefile
target. Verify that: (1) every step in the plan has a matching `aba_progress`
call, (2) weights reflect actual wall-clock proportions, (3) no calls are
missing for new code paths added since the initial implementation.

---

## #B16: Add TUI progress dialogs to remaining workflows

**Severity:** MEDIUM
**Status:** Planned
**Added:** 2026-10-13

**Problem:** The TUI progress dialog currently only covers mirror operations
(install, save, sync, load, bundle). Other long-running workflows — cluster
ISO generation, cluster installation, and potentially others — still show a
blank or static screen while the user waits with no feedback.

**Proposed fix:** Add `_progress_plan-*` Makefile targets and corresponding
`aba_progress` calls to:
- **ISO/image generation** (`generate-image.sh` / Makefile.cluster `iso` target)
- **Cluster installation** (agent-based install monitoring)
- **Any other workflows** that take more than ~30 seconds

Each needs a progress plan with weighted steps, matching `aba_progress` emitters
in the scripts, and TUI integration via `_exec_with_progress`.

---

## #B17: TUI progress: use `less -r` to view output after task completion

**Severity:** LOW
**Status:** Done
**Added:** 2026-10-14

**Problem:** When a TUI progress workflow finishes (success or failure), the
"View Output" button shows raw output with `cat` + tail streaming.  The user
cannot scroll back through multi-page output — they see only the last
screenful and must press a key to return.

**Proposed fix:** After task completion, use `less -r` (ANSI-aware pager) instead
of `cat`/`tail`.  This lets users scroll up/down through the full output with
color preserved.  During live execution, keep the current `tail -f` streaming
behavior (user presses any key to return to the progress dialog).

**Demo:** The `devel/tui-progress-demo/` already implements this.  The "verbose"
menu item produces multi-page output and opens `less -r` on completion.

---

## #B18: Operator sizing: full redhat-operator catalog, and OpenShift 5.x

**Severity:** MEDIUM
**Status:** Planned
**Added:** 2026-10-12

**Problem:** The disk estimate for 4.22 amd64 only has blob sizes for the 99 redhat-operator packages that appear in an operator set. The catalog index has 151 packages. The other 52 are guessed from the median of the measured ones, so `op_sets=all` and any operator outside a set can be far off. There is no size data for OpenShift 5.x at all. Catalog indexes for 5.0 and 5.1 are already present.

**Root cause:** `catalogs/sizes/` was filled from `templates/operator-set-*`, not from every package in `redhat-operator-index`. The estimator uses that blob index when it exists and falls back to a median when an operator has no row. No 5.x files were generated.

**Proposed fix:**

- Measure every package in redhat-operator for the current minor (4.22 amd64), including the 52 that are not in a set. Do not mirror certified or community in full.
- Create the same full redhat-operator size data for 5.x. Start with 5.0 and 5.1, amd64 only.
- Write `catalogs/sizes/redhat-operator-v<minor>-amd64.blobs` for each version. Keep the operator-set list as the source for certified-only packages.

---

## #B19: TUI: OpenShift Channel dialog has no Back button and ESC doesn't exit

**Severity:** MEDIUM
**Status:** Done
**Added:** 2026-10-10

**Problem:** The "OpenShift Channel" radiolist dialog (channel selection in the wizard) has only `Next` and `Help` buttons — no `Back` button. Pressing ESC does not exit the dialog either. The user gets stuck in a loop with no way to go back or cancel.

**Root cause:** The dialog is likely called in a `while` loop that re-displays on ESC (rc=255) and Cancel (rc=1) without distinguishing between the two, or the Cancel/Back button is missing from the dialog definition entirely.

**Proposed fix:** Add a `--cancel-label Back` button and handle rc=1 as "go back to previous step". Ensure ESC (rc=255) also exits the loop (return to parent menu or confirm quit).

---

## #B20: verify-*-conf: machine_network should validate octet ranges

**Severity:** LOW
**Status:** Planned
**Added:** 2026-10-08

**Problem:** `verify-aba-conf()` and `verify-cluster-conf()` check `machine_network` with a regex that accepts invalid octets (e.g. `999.999.999.999`). The at-source CLI validation uses `validate_cidr()` which properly checks octet ranges 0-255 and prefix 0-32, but the verify functions only check format after `normalize` has split the CIDR into `machine_network` (IP) and `prefix_length`.

**Root cause:** The verify regex `^([0-9]{1,3}\.){3}[0-9]{1,3}$` matches the pattern but does not check that each octet is ≤ 255. This allows hand-edited configs with bogus IPs to pass verification.

**Proposed fix:** Replace the inline regex in both `verify-aba-conf()` and `verify-cluster-conf()` with `_valid_ipv4()` (which already validates octet ranges). Also use `_valid_ipv4` for `starting_ip`, `next_hop_address`, `api_vip`, and `ingress_vip` checks in `verify-cluster-conf()`.

---

## #B21: Uninstall: keep the mirror data directory unless the user asks to delete it

**Severity:** HIGH
**Status:** Done (uninstall keeps the data directory. `--delete-data` removes it. The interactive delete prompt was not added.)
**Added:** 2026-10-06

**Problem:** `aba uninstall` removes the registry and then deletes its data directory. That directory is the mirror: often hundreds of GB of images. One confirmation today means the images are gone. Putting the same vendor back means downloading them again.

**Root cause:** Docker and OMR call `reg_rm_data_dir`, which is `rm -rf` of the vendor root. Quay delegates the wipe to `mirror-registry uninstall`, which removes `quay-install` including `quay-storage` and `sqlite-storage`. Afterwards `reg_stale_report` treats "the data directory still exists" as a failed uninstall, so the directory is not allowed to remain on purpose.

The three vendors do not share a directory. Each lives under `data_dir`:

- Quay: `quay-install`
- Docker: `docker-reg`
- OMR: `omr`

A leftover Docker directory does not block a new Quay install, or the reverse. It only uses disk. Reusing images means reinstalling the **same** vendor and leaving that vendor's directory in place.

**Proposed fix:** After the registry process is stopped, ask whether to delete the data directory:

```
ask -n --auto-yes "Delete the registry data at <reg_root>"
```

Enter means no. A non-interactive run (`ask=false`, or `aba -y`) deletes, so automation and the test pools still get a clean host.

If the user keeps the directory, uninstall still succeeds when the container and the port are gone. "Directory still exists" is no longer a stale-state failure.

Reinstall then has to honor what is already on disk:

- **Docker.** Mount the existing `docker-reg/data` again. The blobs are in that directory, so the images come back. Keep `registry.crt` when its name matches `reg_host`. The htpasswd file is rewritten from the current user and password, and the new pull secret matches that password. Clients that still have the old pull secret must be given the new one.
- **OMR.** `init` is skipped when `omr/auth/admin-password` already exists, so the old database, certificate, and password stay. A newly generated password will not log in. Read the password from that data directory and use it. Run `init` again only when the hostname changed, because the certificate was created for the hostname used the first time.
- **Quay.** Do not `chown` the tree to the login user. Quay's own files are owned by the container user, and the database will not start if those owners change. The early check in `reg_setup_data_dir` that aborts on container-owned files must allow a complete leftover Quay tree. Keep `quay-storage` and `sqlite-storage` and run `mirror-registry install` on that same `quayRoot`. That is the path that keeps the images. A full `mirror-registry uninstall` deletes those directories, so there is nothing left to repair afterwards.

**Workaround:** Copy the vendor directory aside before `aba uninstall`, then move it back. For Quay, copying after uninstall is too late: `mirror-registry uninstall` has already removed it.

**Files likely affected:**

- `scripts/reg-uninstall-docker.sh`, `scripts/reg-uninstall-omr.sh`, `scripts/reg-uninstall-quay.sh`, `scripts/reg-uninstall-remote.sh`: ask, and skip the wipe when the answer is no
- `scripts/reg-common.sh`: `reg_stale_report` and the ownership check in `reg_setup_data_dir`
- `scripts/reg-install-omr.sh`: reuse the stored password; re-init only when the hostname changed
- `scripts/reg-install-docker.sh`: already remounts `docker-reg/data` and rewrites htpasswd; confirm that path once uninstall can leave the directory behind

---

## #B22: Bundle without release images: warn the user

**Severity:** MEDIUM
**Status:** Planned
**Added:** 2026-09-16

**Problem:** When `excl_platform=true` (release images excluded from ISC), `aba bundle` creates a bundle that cannot install a new cluster. The user may not realize this until they try to install on the disconnected bastion.

**Root cause:** The `excl_platform` toggle was designed for incremental operator updates via `aba save` + `aba load`, not for bundles. But nothing prevents the user from running `aba bundle` with release images excluded.

**Proposed fix:** Show a prominent warning before `oc-mirror` runs when `excl_platform=true` and the command is `aba bundle` (or `aba save` in bundle mode):

```
[ABA] Warning: Release images are EXCLUDED from the ISC.
[ABA]          This bundle cannot install a new cluster — it only contains operator images.
[ABA]          To include release images: set excl_platform= (empty) in aba.conf
[ABA]          or toggle "Release Images: included" in the TUI.
```

- **ABA core (reg-save.sh):** Red warning + confirmation prompt (bypass with `-y`)
- **TUI:** `--yesno` dialog before starting the bundle, same message
- Do NOT auto-switch `excl_platform` — the user set it intentionally. An operator-only bundle is a valid (if rare) use case for updating a bastion that already has a cluster installed.

**Files likely affected:**
- `scripts/reg-save.sh`: add `excl_platform` check and warning
- `tui/v2/tui-mirror.sh`: add dialog before bundle/save action

---

## #B23: `aba ocp-ver`: deduplicate candidate versions

**Severity:** LOW
**Status:** Planned
**Added:** 2026-09-16

**Problem:** `aba ocp-ver` shows "Previous candidate: 5.0.0-rc.2" when it's the same as "Latest candidate: 5.0.0-rc.2". The TUI already deduplicates these, but the CLI command does not.

**Proposed fix:** Skip displaying "Previous" when it equals "Latest" for the same channel, matching the TUI behavior.

**Files likely affected:**
- `scripts/aba.sh`: add dedup check in the `ocp-versions` handler (~line 433)

---

## #B24: TUI: Sync/Save confirm dialog shows OP_BASKET count, not actual ISC operator count

**Severity:** MEDIUM
**Status:** Planned
**Added:** 2026-09-02

**Problem:** The "Sync images to mirror" (and "Save images") confirmation dialog shows the operator count from the in-memory `OP_BASKET` associative array, not from the actual `imageset-config.yaml` file. If the user manually edits the ISC to add operators, the dialog still shows the old basket count (e.g. "Operators (9)" when the ISC has many more).

**Root cause:** `tui-mirror.sh` line ~501: `_op_count=${#OP_BASKET[@]}` counts the TUI's in-memory basket. The basket is populated from `aba.conf`'s `ops=` value at TUI startup and updated by the operator selection UI, but it is never reconciled with manual ISC edits.

**Proposed fix:** When computing the summary for the confirm dialog, also count operators from the ISC file itself (e.g. `awk '/packages:/{p=1} p && /- name:/{n++} /^[^ ]/{p=0} END{print n+0}'`) and use whichever count is higher, or always use the ISC file count. At minimum, if the ISC exists and its count differs from `OP_BASKET`, note it in the summary (e.g. "Operators (9 in basket, 14 in ISC)").

**Workaround:** The actual sync/save uses the ISC file, not the basket — the operation itself is correct. Only the confirmation dialog count is wrong.

---

## #B25: Validate SSH key files (private vs public)

**Severity:** LOW
**Status:** Planned
**Added:** 2026-07-20

**Problem:** Users can accidentally pass a public key (`.pub`) where a private
key is expected (e.g. `reg_ssh_key` in mirror.conf, `ssh_key_file` in
cluster.conf). SSH fails with a cryptic "error in libcrypto" message.

**Proposed fix:** Add a validation helper that:
1. Warns if file ends in `.pub` ("looks like a public key")
2. Checks file contents: private keys contain `-----BEGIN ... PRIVATE KEY-----`
3. Apply to `reg_ssh_key` (mirror.conf) and `ssh_key_file` (cluster.conf)
   in their respective `verify-*-conf()` functions.

**Workaround:** Use the correct key path (e.g. `~/.ssh/id_rsa` not `~/.ssh/id_rsa.pub`).

---

## #B26: ISC upgrade mode broken by state.sh ocp_version override

**Severity:** HIGH — produces wrong ISC, upgrade sync downloads wrong images
**Status:** Mostly Done (v1.1.4: ocp_version removed from state override; mirror_ocp_version added as mirror fact; mirror_ocp_upgrade_from tracked in state.sh). ISC template not yet updated to use mirror_ocp_upgrade_from.
**Added:** 2026-07-09

**Problem:** When `_state_override_mirror()` overrides `ocp_version` from
`state.sh`, and `ocp_upgrade_to` equals the overridden value, the ISC Jinja
template sees `ocp_version == ocp_upgrade_to` and generates a non-upgrade ISC
(single version, no `shortestPath`). The upgrade path is lost.

**Root cause chain:**
1. User has `ocp_version=4.21.22` in `aba.conf`, sets `ocp_upgrade_to=4.22.2`
2. Prepare Upgrade correctly generates ISC: `minVersion=4.21.22, maxVersion=4.22.2`
3. Sync runs successfully using that ISC
4. `reg-sync.sh` line 142-143 writes `ocp_version=4.22.2` to `state.sh`
5. Any subsequent ISC regeneration (viewing ISC, operator change, etc.) calls
   `reg-create-imageset-config.sh`, which sources `normalize-mirror-conf()`
6. `_state_override_mirror()` (include_all.sh:944) overrides `ocp_version` to
   `4.22.2` (from state.sh), making `ocp_version == ocp_upgrade_to`
7. Jinja template takes the ELSE branch → generates `minVersion=4.22.2,
   maxVersion=4.22.2` (non-upgrade)

**Why `ocp_version` was added to state override:**
Without the override, the Prepare Upgrade dialog shows "4.22.3 → 4.22.3"
instead of "4.22.2 → 4.22.3" when the user changes aba.conf to the target
version. The state.sh value (what's actually in the mirror) is needed for
correct display. Removing the override would re-open this display bug.

**Why neither ocp_version source works for ISC:**

| Source | What it tracks | Fails when |
|--------|---------------|------------|
| `aba.conf` | What user configured | User changed it independently; cluster was upgraded without updating aba.conf; produces too-broad upgrade path |
| `state.sh` | What mirror last synced | After upgrade sync, holds TARGET version → ocp_version == ocp_upgrade_to → non-upgrade ISC |
| Cluster | What cluster runs | Mostly available, but not always (connected host prepping images for air-gapped transfer) |

**Proposed fix: add `ocp_upgrade_from` to state.sh**

`state.sh` tracks what's actually in the mirror registry — it's the right
place for the upgrade source version, since that's a fact about mirror content,
not a user config wish. When `reg-sync.sh` runs the upgrade sync, it already
writes the target version to `state.sh`. At the same moment it should capture
the source:
```bash
# reg-sync.sh, at upgrade sync time (before writing ocp_version=$target):
replace-value-conf -q -n ocp_upgrade_from -v "$ocp_version" -f "$state_file"
replace-value-conf -q -n ocp_version -v "$ocp_upgrade_to" -f "$state_file"
```

The ISC template uses `ocp_upgrade_from` (not `ocp_version`) for upgrade
`minVersion`. Benefits:
- Source version captured at sync time as a fact about mirror content
- Lives in state.sh alongside ocp_version — complete picture of what's in the registry
- Independent of aba.conf changes
- `_state_override_mirror()` can export it alongside ocp_version
- Persists across ISC regenerations
- Clearing the upgrade clears both fields
- Could be populated from `oc get clusterversion` for maximum accuracy

**Files to change:**
- `scripts/reg-sync.sh`: write `ocp_upgrade_from` to state.sh before updating ocp_version
- `templates/imageset-config.yaml.j2`: use `ocp_upgrade_from` for `minVersion`
  in upgrade branch (currently uses `ocp_version`)
- `scripts/reg-create-imageset-config.sh`: export `ocp_upgrade_from` for Jinja
- `scripts/include_all.sh` (`_state_override_mirror`): export `ocp_upgrade_from`
  from state.sh alongside existing overrides
- `tui/v2/tui-mirror.sh` (`mirror_prep_upgrade`): write `ocp_upgrade_from` to
  state.sh when initiating upgrade
- `scripts/aba.sh` (`--upgrade-to` handler): same as above
- `scripts/reg-save.sh` / `scripts/reg-load.sh`: ensure `ocp_upgrade_from` is
  persisted in state.sh during save/load workflows (air-gapped mode)

**MUST verify both workflows:**
- **Connected (sync):** `reg-sync.sh` writes `ocp_upgrade_from` to state.sh
  before overwriting `ocp_version` with target — ISC regeneration picks it up
- **Disconnected (save/load):** `reg-save.sh` captures `ocp_upgrade_from` into
  the tarball's state; `reg-load.sh` restores it on the disconnected side.
  The ISC is generated on the connected bastion (save) AND may be regenerated
  on the disconnected bastion (load) — both must have access to `ocp_upgrade_from`

**Reproducer:**
1. Configure ABA with `ocp_version=4.21.22`, sync mirror
2. Prepare Upgrade → select 4.22.2 → Sync to registry
3. After sync completes, go to View ISC (V)
4. ISC shows `minVersion: 4.22.2, maxVersion: 4.22.2` (WRONG)
5. Expected: `minVersion: 4.21.22, maxVersion: 4.22.2, shortestPath: true`

**Workaround:** Ensure `aba.conf` holds the correct source version before
running Prepare Upgrade. Don't change `ocp_version` in aba.conf independently.

**Future consideration: retire mirror.conf after mirror install.**
Once the mirror is installed and loaded, `state.sh` is the single source of
truth for what's in the registry. `mirror.conf` is only needed during initial
setup (registry hostname, port, credentials, etc.). After install, all
runtime state (ocp_version, ocp_channel, operators, ocp_upgrade_from, etc.)
lives in `state.sh`. Long-term, `mirror.conf` could be consumed only at
install time and then absorbed into `state.sh`, eliminating the dual-source
confusion that caused this bug.

---

## #B27: Mirror reinstall: stale cluster association and cert mismatch

**Severity:** MEDIUM
**Status:** Planned
**Added:** 2026-07-08

**Problem:** When a mirror is freshly installed and loaded, the "Configure
OperatorHub" dialog lists clusters previously installed using an older mirror
at the same hostname and suggests running `aba day2`. This is wrong because
the cluster was built against the old mirror's cert and can't access the new one.

**Root cause:** ABA tracks cluster-to-mirror associations but doesn't
invalidate them on mirror reinstall (new cert = new identity).

**Possible fix:** Compare CA cert fingerprints before listing a cluster in
the post-load dialog. ~5 line change in the dialog logic.

**Reproducer:**
1. Install mirror, load images, install a cluster
2. Uninstall the mirror (`aba uninstall`)
3. Install a new mirror, load images
4. Dialog incorrectly lists old cluster and suggests `aba day2`

---

## #B28: TUI: "Upgrade Images Ready" should offer to run Day-2 inline

**Severity:** LOW
**Status:** Planned
**Added:** 2026-07-09

**Problem:** After Prepare Upgrade (U) syncs upgrade images, the TUI shows a
static msgbox. Should offer yesno to run Day-2 Configure OperatorHub inline,
following the established TUI chaining pattern.

**Complication:** No selected cluster at this point in the flow. Need cluster
selection first, or run on all installed clusters using this mirror.

**Files:** `tui/v2/tui-mirror.sh` lines 709-714 (sync path only, not save)

---

## #B29: day2-osus: channel set fails after cross-minor upgrade

**Severity:** HIGH — `aba day2-osus` errors out on upgraded clusters
**Status:** Done (day2-config-osus.sh now derives channel from cluster's actual version)
**Added:** 2026-07-10
**Closed:** 2026-07-10
**Related:** ISC upgrade mode / state.sh override (above) — same root theme: scripts derive version/channel from config files instead of the live cluster

**Problem:** `day2-config-osus.sh` builds the expected channel from `aba.conf`
(`ocp_channel` + `ocp_version` major.minor), e.g. `fast-4.20`. After a
cross-minor upgrade (4.20 → 4.21), the cluster only accepts 4.21+ channels
(`candidate-4.21, fast-4.21, ...`). The script runs:
```
oc adm upgrade channel "fast-4.20"
```
and gets:
```
error: the requested channel "fast-4.20" is not one of the available channels
(candidate-4.21, candidate-4.22, fast-4.21, fast-4.22),
you must pass --allow-explicit-channel to continue
```

**Root cause:** Line 290-291 of `scripts/day2-config-osus.sh`:
```bash
_ocp_ver_major=$(echo "$ocp_version" | cut -d. -f1-2)
_expected_channel="${ocp_channel}-${_ocp_ver_major}"
```
`$ocp_version` comes from `aba.conf` (the base install version), NOT the
cluster's actual running version. After upgrade, the cluster is on 4.21 but
the script still tries to set `fast-4.20`.

**Impact:**
- `aba day2-osus` fails on any cluster that has been upgraded cross-minor
- `aba day2` (which calls day2-osus) also fails

**Proposed fix:** Use the cluster's actual version to determine the channel:
```bash
# Get the cluster's running version (what it's AT, not what aba.conf says)
_cluster_ver=$(oc get clusterversion version -o jsonpath='{.status.desired.version}' 2>/dev/null) || _cluster_ver=""
_ocp_ver_major=$(echo "${_cluster_ver:-$ocp_version}" | cut -d. -f1-2)
_expected_channel="${ocp_channel}-${_ocp_ver_major}"
```
Falls back to `$ocp_version` if the cluster is unreachable (pre-install).

**Files to change:**
- `scripts/day2-config-osus.sh` (line 290-291): derive channel from cluster version
- Consider same pattern anywhere else `ocp_version` from aba.conf is used to
  derive cluster-specific state (channel, graph URI, etc.)

**Broader theme:** Multiple scripts assume `aba.conf`'s `ocp_version` matches
the cluster's running version. After upgrade, this is no longer true. The
backlog item above (ISC upgrade mode / state.sh override) is the same class
of bug. A systematic audit of all `ocp_version` usage in cluster-facing
scripts would catch any remaining instances.

**Reproducer:**
1. Install cluster with `ocp_version=4.20.28`
2. Upgrade cluster to 4.21.23 via `aba upgrade --to 4.21.23 --force`
3. Run `aba day2-osus` → fails with channel error
4. Run `aba day2` → same failure

---

## #B30: Upgrade: review --force flag granularity

**Severity:** LOW — UX design question, not a functional bug
**Status:** Planned
**Added:** 2026-07-10

**Problem:** The `--force` flag on `aba upgrade` currently does two unrelated
things: (1) bypasses admin acknowledgment gates for cross-minor upgrades, and
(2) adds `--allow-upgrade-with-warnings` to tolerate transiently degraded
operators. These are distinct concerns — a user might want one without the other.

**Current implementation:** `--allow-upgrade-with-warnings` is added whenever
`--force` is specified (commit 7b9569ea). This works but conflates two intents.

**Proposed review:**
- Should `--force` be split into separate flags? E.g.:
  - `--force` = bypass admin ack gates only
  - `--force-warnings` or `--ignore-warnings` = tolerate degraded operators
  - `--force` with both behaviors as a convenience shortcut
- Or is the current single `--force` sufficient for the target audience?
- Also audit `--noask` behavior: currently auto-confirms `--allow-explicit-upgrade`
  prompts. Is this correct or should `--force` be required?

---

## #B31: Upgrade UX: pre-flight and monitoring improvements

**Severity:** MEDIUM — UX gaps that cause confusion during upgrades
**Status:** Partially Done (A: --allow-upgrade-with-warnings auto-added with --force; B/C/D still open)
**Added:** 2026-07-10

**Current state:** `cluster-upgrade.sh` pre-flight checks ClusterVersion-level
conditions (`Failing`, `Upgradeable`) and warns the user. It also warns when
no OSUS graph is detected and prompts before adding `--allow-explicit-upgrade`.
After triggering the upgrade, ABA waits briefly for it to start, prints one
status snapshot from `oc adm upgrade status`, then exits telling the user to
monitor manually. This is inconsistent with the install workflow where `aba mon`
provides continuous monitoring.

**Suggested improvements:**

### A. Interactive `--allow-upgrade-with-warnings` prompt

Before triggering the upgrade, check for degraded/unavailable operators. If
unhealthy operators are found, show them and ask whether to proceed:
```
[ABA] Warning: 2 cluster operators are not fully healthy:
[ABA]   authentication  Available=False  (since 3m ago)
[ABA]   etcd            Degraded=True    (NodeInstallerProgressing)

[ABA] Proceed with --allow-upgrade-with-warnings? (y/n) [n]:
```
- If yes → add `--allow-upgrade-with-warnings` to the `oc adm upgrade` command
- If no → abort, let user fix operators first
- `--force` skips the prompt and adds the flag automatically (existing behavior)

This gives the user informed consent in interactive mode rather than a blind
rejection from OpenShift or a silent `--force` override.

### B. Per-operator pre-flight breakdown

Show which specific cluster operators are not healthy, not just the aggregate
ClusterVersion condition. Example:
```
[ABA] 3 of 35 cluster operators are degraded:
[ABA]   authentication   Available=False  (since 2m ago)
[ABA]   etcd             Progressing=True (NodeInstallerProgressing)
[ABA]   monitoring       Degraded=True    (PrometheusOperatorDown)
```

### C. Continuous upgrade monitoring (like `aba mon` for installs)

Currently after triggering the upgrade, ABA prints one snapshot and exits:
```
[ABA] Upgrade 4.21.23 → 4.22.4 is in progress!
= Control Plane =
Completion: 3% (1 operators updated, 0 updating, 33 waiting)
Duration:   46s (Est. Time Remaining: 1h14m)
...
[ABA] To monitor the upgrade, run:
[ABA]   oc adm upgrade status
```

For installs, `aba mon` provides continuous monitoring until completion. Upgrades
should have the same UX — either:
- `aba upgrade` continues monitoring by default (Ctrl-C to detach), OR
- `aba upgrade-mon` / `aba upgrade --monitor` for explicit re-attach

The monitoring loop would poll `oc adm upgrade status` periodically and exit
when ClusterVersion reports completion (or timeout/failure).

### D. Post-upgrade channel sanity

After a successful cross-minor upgrade, warn if the cluster channel doesn't
match what's expected for the new version. This would catch the `day2-osus`
channel bug earlier.

**Files:** `scripts/cluster-upgrade.sh` (pre-flight and monitoring sections)

---

## #B32: Cluster stability: wait after install and before day2

**Severity:** MEDIUM
**Status:** Planned
**Added:** 2026-07-10

**Problem:** Running `aba day2` immediately after install while the cluster is
still reconciling causes the marketplace-operator to overwrite mirrored
CatalogSources back to upstream defaults, also resetting
`OperatorHub.spec.disableAllDefaultSources`.

**Root cause:** Race condition — day2 patches OperatorHub and applies mirrored
CatalogSources, but the marketplace-operator is still restarting and reconciles
everything back to defaults after day2 finishes.

**Proposed fix (two parts):**

1. **Post-install stability gate:** After `aba install` completes (cluster
   reports installed), ABA should verify full cluster stability before declaring
   success. Poll `cluster_is_ready()` (all COs available, not progressing, not
   degraded) with a message like "Waiting for full cluster stability... hit
   Ctrl-C to skip". This protects users who immediately run `aba day2` after
   install — the install step itself guarantees the cluster is truly ready.

2. **Pre-day2 blocking wait:** In `day2.sh`, after the existing
   `warn_if_cluster_unstable` call (line 63), add a blocking wait for cluster
   stability before proceeding. Use the same logic as `cluster_is_ready()`.
   Fail or prompt the user if the cluster doesn't stabilize within a
   reasonable timeout (e.g. 15 minutes).

**Also audit other scripts for the same vulnerability:** any ABA command that
modifies cluster state (`day2-ntp`, `day2-osus`, `upgrade`, `shutdown`,
`startup`) should consider whether it needs a stability pre-check. A shared
helper (e.g. `require_cluster_stable`) could be extracted for reuse.

**Files likely affected:**
- `scripts/monitor-install.sh`: add post-install stability poll
- `scripts/day2.sh`: add blocking wait
- `scripts/include_all.sh`: extract `require_cluster_stable` helper
- `scripts/day2-config-ntp.sh`: consider adding stability check
- `scripts/day2-config-osus.sh`: consider adding stability check
- `scripts/cluster-upgrade.sh`: already has pre-flight checks, verify coverage

---

## #B33: `oc-mirror`: check port 55000 before invoking

**Severity:** LOW
**Status:** Partially Done (a busy port 55000 is named before `oc-mirror`, and a retry kills that process. There is no 30-second wait before the first run.)
**Added:** 2026-07-10

**Problem:** `oc-mirror` v2 starts an ephemeral local registry on port 55000
during `mirrorToDisk` and `diskToMirror` operations. If a previous `oc-mirror`
process didn't release the port cleanly (crash, kill, slow shutdown),
`oc-mirror` panics with `listen tcp :55000: bind: address already in use`
instead of retrying gracefully. ABA's `--retry` loop recovers, but wastes a
full retry cycle (minutes of re-discovery) for what is typically a 1-2 second
port release delay.

**Proposed fix:** Before invoking `oc-mirror`, check if port 55000 is in use.
If so, wait up to ~30 seconds for it to be released. If still held, warn the
user and identify the process. Implement in `scripts/reg-save.sh` and
`scripts/reg-sync.sh` (or wherever `oc-mirror` is invoked).

```bash
# Example
for i in $(seq 1 30); do
    ss -tlnp | grep -q ':55000 ' || break
    sleep 1
done
```

**Files likely affected:**
- `scripts/reg-save.sh`
- `scripts/reg-sync.sh`
- `scripts/reg-load.sh` (if oc-mirror also uses port 55000 for diskToMirror)

---

## #B34: day2-osus: auto-run day2 if CatalogSources not yet applied

**Severity:** LOW — UX improvement, reduces manual steps
**Status:** Planned
**Added:** 2026-07-13

**Problem:** When the user runs `aba day2-osus` on a cluster where `aba day2`
has not yet been run, it fails with "cincinnati-operator not available in
OperatorHub" because the mirrored CatalogSources haven't been applied yet.
The user has to manually run `aba day2` first, then re-run `aba day2-osus`.

**Current behavior:** `day2-config-osus.sh` checks for the `cincinnati-operator`
package manifest and aborts if not found, telling the user to run `aba day2`.

**Proposed fix:** Before aborting, detect whether `aba day2` has been run on
this cluster (e.g. check if mirrored CatalogSources exist, or check for a
day2 marker). If not, offer to run it automatically:
```
[ABA] CatalogSources not yet applied to this cluster.
[ABA] Running 'aba day2' first...
```
Then continue with the OSUS installation. In `--yes`/non-interactive mode,
run `day2` automatically without prompting.

**Considerations:**
- `day2` includes more than just CatalogSources (IDMS, signatures, NTP) —
  running it as a prerequisite is safe and idempotent
- Need to wait for CatalogSource sync after `day2` before retrying the
  `cincinnati-operator` package manifest check
- Should NOT auto-run `day2` if it was already run but the operator is
  genuinely missing (different failure mode)

**Files to change:**
- `scripts/day2-config-osus.sh`: add day2 prerequisite check before the
  `cincinnati-operator` availability check

---

## #B35: TUI Day-2: "Open Cluster Login Terminal" in all Day-2 menus

**Severity:** LOW — UX convenience
**Status:** Done (v1.1.6: "L" menu item in Day-2 menu)
**Added:** 2026-07-13
**Updated:** 2026-07-25
**Closed:** 2026-07-25

**Problem:** When troubleshooting or inspecting a cluster from the TUI, the
user must exit the TUI, find the kubeconfig, export it, and run `oc` commands
manually. This breaks flow, especially for less experienced users.

**Proposed fix:** Add an "Open Cluster Login Terminal" (or similar) menu item
to ALL Day-2 menu items. When selected, it opens a full terminal (do not ask
which terminal to run it in) and runs:

```bash
. <(aba -d mycluster login) || . <(aba shell)
```

**Key requirements:**
- Present in ALL Day-2 menu items (not just one cluster menu)
- Opens a proper full terminal directly — no dialog asking which terminal
- Uses `aba login` (sources kubeconfig) with fallback to `aba shell`

**Files to change:**
- `tui/v2/tui-cluster.sh`: add menu item to all Day-2 menus and handler

---

## #B36: day2-ntp: apply NTP config without node reboot where possible

**Severity:** MEDIUM — reduces downtime during NTP configuration
**Status:** Done (v1.2.5: NodeDisruptionPolicy for OCP 4.17+ — chronyd restart instead of reboot)
**Added:** 2026-07-13
**Closed:** 2026-09-09

**Problem:** `aba day2-ntp` applies NTP configuration via MachineConfig, which
triggers the MCO to drain, reboot, and reconcile every node. On a 3-node
compact cluster this means ~15-30 minutes of rolling reboots just to change
`chrony.conf`. On SNO, the entire cluster goes offline during the reboot.

**Current implementation:** `day2-config-ntp.sh` generates Butane specs for
master/worker MachineConfigs, applies them with `oc apply`, then waits for
MCO to process (Phase 1a/1b), chrony.conf to appear (Phase 2), NTP sync
(Phase 3), and API recovery (Phase 4).

**Proposed improvement:** Where possible, apply NTP configuration directly
without requiring a reboot:

1. **Direct chrony reconfiguration via SSH:** After applying the MachineConfig
   (for persistence across future reboots), also SSH to each node and:
   ```bash
   # Write chrony.conf directly
   sudo cp /tmp/chrony.conf /etc/chrony.conf
   # Reload chrony without reboot
   sudo systemctl restart chronyd
   ```
   This gives immediate NTP sync without waiting for MCO reboot.

2. **MCO rebootless updates (OCP 4.14+):** OpenShift 4.14+ supports
   `In-place updates` for certain MachineConfig changes (files under
   `/etc/` that don't require a kernel or kubelet restart). Chrony config
   changes may qualify. Investigate whether the MCO can apply chrony.conf
   changes without draining/rebooting nodes.

3. **`chronyc` live reconfiguration:** Use `chronyc` commands to add/remove
   NTP sources at runtime without touching `chrony.conf`:
   ```bash
   chronyc add server <ntp-host> iburst
   chronyc delete <old-source>
   ```
   Combined with MachineConfig for persistence, this gives instant sync
   with zero disruption.

4. **NodeDisruptionPolicy (OCP 4.16+):** Apply a `MachineConfiguration`
   object with a `nodeDisruptionPolicy` that tells the MCO to restart
   `chronyd.service` instead of rebooting when `/etc/chrony.conf` changes:
   ```yaml
   spec:
     nodeDisruptionPolicy:
       files:
       - actions:
         - restart:
             serviceName: chronyd.service
           type: Restart
         path: /etc/chrony.conf
   ```
   Apply this BEFORE the chrony MachineConfigs. The MCO will restart chronyd
   instead of draining/rebooting. Only applies to OCP >= 4.16; on older
   clusters, fall back to current behaviour. Phase 1a wait and Phase 4
   (API recovery post-reboot) can be skipped when the policy is active.
   Ref: https://docs.redhat.com/en/documentation/openshift_container_platform/4.21/html/machine_configuration/machine-config-node-disruption_machine-configs-configure

**Approach:** On OCP 4.16+, use NodeDisruptionPolicy (approach 4) as the
primary method -- cleanest, fully supported by the MCO. On older clusters
(4.12-4.15), fall back to direct SSH + restart chronyd (approach 1). Keep
the MachineConfig apply in all cases for persistence.

**Compatibility:** Check which approach works on OCP 4.12+ (minimum supported).
`chronyc` commands and `systemctl restart chronyd` should work on all versions.
MCO rebootless updates are 4.14+. NodeDisruptionPolicy is 4.16+.

**Files to change:**
- `scripts/day2-config-ntp.sh`: add direct SSH chrony reconfiguration before
  or after MachineConfig apply; conditionally skip MCO reboot wait

---

## #B37: Catalog prefetch: download next minor in background

**Severity:** LOW — UX improvement, reduces wait time
**Status:** Mostly Done (prefetch now downloads upgrade-target minors from Cincinnati graph, which includes the next minor when available). Previous minor is still fetched too — could be dropped.
**Added:** 2026-07-13

**Problem:** When a user selects OCP 4.21, the operator catalog for 4.22 is not
downloaded until the user explicitly sets an upgrade target. This means the user
has to wait for the 4.22 catalog download when they later initiate an upgrade.
Catalogs are large (~200-500MB per catalog type) and take minutes to pull.

**Current behavior:** `aba_prefetch_catalogs()` downloads the current minor
(e.g. 4.22) and then the **previous** minor (e.g. 4.21). The previous minor
download is rarely useful — if you're on 4.22, you don't need 4.21 catalogs.

**Proposed change:** Replace the previous-minor prefetch with a **next-minor**
prefetch. After downloading the current version's catalogs, speculatively
download the next minor line in the background:

1. Download **current** minor catalogs (e.g. 4.22) — blocking, needed now
2. Download **next** minor catalogs (e.g. 4.23) — background, sequential,
   silent on failure (version may not exist yet)

**Priorities within each version:**
- Download the **redhat-operator** catalog first (most used, contains the
  operators users care about: ACM, ODF, Virt, etc.)
- Then certified-operator, then community-operator
- This ensures the highest-value catalog is ready fastest

**Constraints:**
- Sequential downloads only (one catalog at a time) — minimize bandwidth
  and disk disruption to active operations
- Silent failure — if the next minor doesn't exist yet, exit quietly
- No cross-major speculation (don't try 5.0 when on 4.x) — different
  catalog image naming, too speculative
- Respect existing TTL caching (`CATALOG_CACHE_TTL`) — don't re-download
  catalogs that are already cached

**Files to change:**
- `scripts/include_all.sh` (`aba_prefetch_catalogs()`): replace previous-minor
  logic with next-minor logic; reorder catalog downloads within
  `download_all_catalogs()` to prioritize redhat-operator
- `scripts/include_all.sh` (`download_all_catalogs()`): consider adding a
  `priority_order` parameter or reordering the internal catalog list
- `scripts/prefetch-catalogs.sh`: no change needed (thin wrapper)

---

## #B38: Automated infrastructure services (`aba setup dns/ntp`)

**Severity:** MEDIUM — major UX improvement for new users
**Status:** Done (v1.1.5: `aba setup dns`, `aba setup ntp`, `aba remove dns`, `aba remove ntp`; per-cluster DNS hooks in Makefile)
**Added:** 2026-07-16
**Closed:** 2026-07-24

**Problem:** Users new to OpenShift must manually install and configure DNS
(dnsmasq), NTP (chronyd), and firewall rules before ABA can install a cluster.
This is the #1 barrier to entry for beginners.

**Implemented:** `aba setup dns` / `aba setup ntp` configure services on the
bastion. Per-cluster DNS records are added at install time (`.infra-dns` marker
in Makefile) and removed on delete. VIP auto-allocation when ABA manages DNS.

**Design doc:** `ai/DESIGN-infra-auto.md`

---

## #B39: omr: transition to GA (mirror-registry v3.0)

**Severity:** LOW
**Status:** Planned
**Added:** 2026-07-21

**Context:** The Go-based mirror-registry rewrite (currently `omr` in ABA)
shipped as mirror-registry 3.0 on 2026-11-11 (RHBA-2026:99105). ABA already
supports it as a BETA vendor. The same image is listed in the Red Hat
catalog: https://catalog.redhat.com/en/software/containers/openshift/mirror-registry-rhel9/6a6a281d9b745f0cf84bfeac#get-this-image

**When GA ships, ABA needs:**
- `_OMR_IMAGE` now defaults to `registry.redhat.io/openshift/mirror-registry-rhel9:v3.0` — #B111 Done
- Evaluate offline install mode (binary + tar — may eliminate container/Quadlet)
- `-init-password-stdin` and `-port` are on the `v3.0` image (checked 2026-11-24)
- Rename vendor display from "omr [BETA]" to GA (internal name can stay)
- Update bundle workflow for official offline delivery format

**Design doc:** `ai/DESIGN-omr-vendor.md`

---

## #B40: Refactors

- **ARCH variable normalization**: `include_all.sh` normalizes ARCH to the Go/OCI convention (`amd64`), but ISO filenames and Makefiles use `uname -m` (`x86_64`). Scripts like `vmw-upload.sh`, `kvm-upload.sh`, and `cluster-write-usb.sh` must override ARCH after sourcing `include_all.sh`. Provide both `ARCH` (Go: `amd64`) and `ARCH_UNAME` (kernel: `x86_64`) from `include_all.sh` so scripts don't need per-file overrides.

---

## #B41: Feature: Merge int_connection and mirror_name into a single config value

**Status:** Done (v1.2.3)
**Added:** 2026-07-10

**Problem:** `cluster.conf` has two fields (`int_connection` and `mirror_name`)
that encode one mutually exclusive decision: where does the cluster pull images
from? The empty value meaning "use mirror" is easy to misread.

**Proposed change:** Replace both with a single key (e.g. `image_source`) that
accepts: `direct`, `proxy`, or `<mirror-dir-name>` (default: `mirror`).

**Migration notes:**
- Accept old keys (`int_connection`, `mirror_name`) for at least one release
  cycle so existing `cluster.conf` files and already-built `--primed` bundles
  keep working.
- `proxy` and `direct` become reserved mirror directory names — document this.
- The key name `int_connection` carrying a mirror name reads oddly; `image_source`
  is a cleaner name (community suggestion).

**Files likely affected:**
- `scripts/include_all.sh` (`normalize-cluster-conf`): emit new key, map old keys
- `scripts/create-install-config.sh`: read new key
- `scripts/create-agent-config.sh`: read new key
- `templates/Makefile.cluster`: dependency logic referencing int_connection
- `tui/v2/tui-cluster.sh`: "Image source" toggle on Interfaces page
- `cli/cluster-flags.sh` (or wherever `--int-connection` is parsed)
- `others/help-cluster.txt`: update flag documentation
- Migration shim in `normalize-cluster-conf` to read old keys and emit new key

**Community feedback (Mateusz):** "One value with direct/proxy/<mirror name>,
defaulting to mirror, is cleaner. Accept old keys for a release or two. proxy
and direct become reserved dir names. The key name itself might deserve a rename
— something like image_source."

---

## #B42: Multi-version operator catalogs: day2 applies wrong catalog after upgrade sync

**Severity:** LOW — theoretical; operator catalogs are backwards-compatible in practice
**Status:** REVERTED (2026-09-10) — version-aware logic removed; see below
**Added:** 2026-07-11
**Related:** ISC upgrade mode / state.sh override (above), day2-osus channel bug (above)

**Problem:** When a mirror is upgraded (e.g. 4.21 → 4.23), `oc-mirror` generates
CatalogSource files in `working-dir/cluster-resources/` that reference the
**target** version's catalog (`redhat-operator-index:v4.23`). Running `aba day2`
on an existing 4.21 cluster after the upgrade sync applies v4.23 CatalogSources
to a 4.21 cluster, breaking operator resolution.

**Details:**
1. Each `oc-mirror` sync creates a filtered catalog image tagged by OCP
   major.minor (e.g. `:v4.21`, `:v4.23`). These are independent images
   containing operators compatible with **that** OCP version only.
2. `oc-mirror` is additive — old catalog images (v4.21) remain in the registry
   after a v4.23 sync. The images are fine.
3. However, `working-dir/cluster-resources/cs-*.yaml` is **overwritten** on each
   sync. After a v4.23 sync, these files point to v4.23 catalogs only.
4. `day2.sh` blindly applies whatever CS files exist — no version awareness.
5. The v4.23 catalog contains operators designed for 4.23 APIs. Installing them
   on a 4.21 cluster can break because the operators may use APIs or channels
   that don't exist in 4.21.

**Impact scenarios:**

| Scenario | Result |
|----------|--------|
| 4.21 cluster, `day2` already run before upgrade sync | Safe — existing CatalogSources still point to v4.21 |
| 4.21 cluster, `aba day2` run AFTER v4.23 sync | **BREAKS** — v4.23 CatalogSources applied to 4.21 cluster |
| New cluster at 4.21 from same mirror | **Risky** — `day2` applies v4.23 CatalogSources |
| Stale v4.21 catalog (frozen from original sync) | No security patches for 4.21 operators unless re-synced |

**Proposed fix (two parts):**

### Part 1: Version-guard in day2.sh

Before applying CatalogSources, query the cluster's actual version and compare
it to the catalog version referenced in the CS file. Warn/abort if they don't
match:
```bash
_cluster_ver=$(oc get clusterversion version \
  -o jsonpath='{.status.desired.version}' 2>/dev/null) || _cluster_ver=""
_cluster_major=$(echo "${_cluster_ver:-$ocp_version}" | cut -d. -f1-2)
# Extract catalog version from CS image reference (e.g. v4.23)
_cs_ver=$(grep -oP 'operator-index:v\K[0-9]+\.[0-9]+' "$f" | head -1)
if [ "$_cs_ver" ] && [ "$_cluster_major" != "$_cs_ver" ]; then
    aba_warning "CatalogSource references v$_cs_ver but cluster is at $_cluster_major — skipping"
    continue
fi
```

### Part 2: Multi-version operator catalogs in ISC

When generating the ISC for an upgrade, include operator catalog entries for
**both** the source and target versions. This ensures `oc-mirror` syncs operator
images for all versions in use into the mirror:
```yaml
operators:
- catalog: registry.redhat.io/redhat/redhat-operator-index:v4.21
  packages:
  - name: web-terminal
- catalog: registry.redhat.io/redhat/redhat-operator-index:v4.23
  packages:
  - name: web-terminal
```

**Complication with Part 2:** `oc-mirror` generates one CS file per catalog name
(not per version tag), so v4.21 and v4.23 entries collide in `cs-redhat-operator-
index.yaml`. The images are synced correctly, but only one CS file survives.
This is acceptable if `day2.sh` is version-aware (Part 1) — it can construct
the correct CatalogSource image reference using the cluster's version rather
than relying on the oc-mirror-generated CS file.

**Alternative to Part 2:** Document that mixed-version environments require
separate sync cycles. Users who upgrade the mirror but still have old clusters
must run a separate sync for the old version to refresh its operator catalog.

**Files to change:**
- `scripts/day2.sh`: add version-guard before CS application loop (~line 284)
- `scripts/reg-create-imageset-config.sh`: optionally emit dual catalog entries
- `scripts/add-operators-to-imageset.sh`: handle dual catalog version logic
- `templates/imageset-config.yaml.j2`: support dual operator catalog blocks

---

## #B43: E2E: operator set installation smoke tests

**Severity:** MEDIUM — missing operator dependencies silently break bundle builds
**Status:** Planned
**Added:** 2026-07-12

**Problem:** Operator sets (`templates/operator-set-*`) list packages and their
dependencies, but there is no automated test that verifies these sets actually
install correctly. When upstream adds new dependencies (e.g. `ocs-tls-profiles`
in ODF 4.22), the sets become stale and bundle builds fail with cryptic
`ResolutionFailed` errors. This was caught manually; it should be caught by CI.

**Proposed fix:** Add E2E tests that mirror and install the most important
operator sets end-to-end, verifying that all expected CSVs reach `Succeeded`:

- `operator-set-acm` (Advanced Cluster Management)
- `operator-set-ai` (Assisted Installer / Infrastructure Operator)
- `operator-set-odf` (OpenShift Data Foundation)
- `operator-set-odfdr` (ODF Disaster Recovery)
- `operator-set-quay` (Quay)
- `operator-set-sec` (ACS / Compliance / File Integrity)
- `operator-set-virt` (OpenShift Virtualization)

Each test would:
1. Configure `mirror.conf` with the operator set
2. Sync/save + load the operator catalog and images
3. Install the operator(s) on a test cluster
4. Wait for all expected CSVs to reach `Succeeded`
5. Report any `ResolutionFailed` subscriptions (missing dependencies)

**Trigger:** Run at least once per minor OCP version bump (e.g. 4.21 → 4.22)
to catch new dependencies early. Could also run on any change to
`templates/operator-set-*` files.

**Files:**
- New suite(s) under `test/e2e/suites/`
- `templates/operator-set-*` (validated, not changed)

---

## #B44: Bundle additional CLI tools (virtctl, etc.)

**Severity:** LOW — UX convenience for air-gapped users
**Status:** Done
**Added:** 2026-07-25
**Done:** 2026-07-26

**Solution:** Optional `download-extra-clis` / `install-extra-clis` in `cli/Makefile`
(virtctl, kn, tkn, helm, opm, argocd, roxctl). Auto-downloaded on `aba bundle` and
`aba save` via `cli_download_extra_clis` (warn-and-continue). Not part of everyday
`download-all`. Disco installs extras when artifacts already exist under `cli/`.

**Follow-ups (optional):** operator-set-conditioned inclusion to shrink download size.

---

## #B45: Upgrade: Upgradeable=False pre-flight check in CLI

**Severity:** MEDIUM — CLI silently hits confusing OpenShift errors
**Status:** Done (cluster-upgrade.sh now checks Upgradeable=False, warns with reason/message, prompts to continue or aborts)
**Added:** 2026-08-01
**Closed:** 2026-09-09

**Problem:** The TUI checks `Upgradeable=False` before triggering an upgrade
(`_upgrade_preflight_check` in `tui-cluster.sh`), but the CLI path (`aba upgrade`)
does not. When an admin acknowledgment gate is active (e.g. cross-minor upgrade
4.14→4.15 requiring API removal acknowledgment), the CLI upgrade fails with a
confusing OpenShift error instead of a clear ABA message.

**Proposed fix:** Add an `Upgradeable=False` check to `cluster-upgrade.sh` before
executing the upgrade command. If detected:
1. Show the `Upgradeable=False` reason and message
2. For admin ack gates: offer to auto-acknowledge with `oc adm upgrade ack`
3. For other blockers: abort with a clear message

The check already exists in `tui-cluster.sh` (`_upgrade_preflight_check`) — the
logic should be extracted to a shared function in `include_all.sh` or moved
into `cluster-upgrade.sh` itself so both TUI and CLI benefit.

**Files to change:**
- `scripts/cluster-upgrade.sh`: add `Upgradeable=False` check before upgrade
- `tui/v2/tui-cluster.sh`: refactor `_upgrade_preflight_check` to share logic
- `scripts/include_all.sh`: optional shared helper

---

## #B46: Feature: Per-node / per-role cluster configuration

**Severity:** MEDIUM — blocks some bare-metal use cases without `--primed` workaround
**Status:** Planned
**Added:** 2026-08-01

**Problem:** `cluster.conf` provides a single set of config values applied uniformly
to all nodes of a given role. Some bare-metal deployments need:

- **Per-role NIC names** (`ports_master=ens1f0`, `ports_worker=ens2f1`) — masters
  boot from one interface, workers from another.
- **Per-node `rootDeviceHints`** — each physical server has a unique disk identifier
  (e.g. `/dev/disk/by-path/...` or serial number).

**Current workaround:** Use `aba bundle --primed` to supply a hand-crafted
`agent-config.yaml` that ABA bundles as-is (the `.primed` marker skips regeneration).

**Proposed approach:**
- Extend `cluster.conf` syntax to accept per-role and optionally per-node overrides
- Per-role: `ports_master=`, `ports_worker=` (already partially supported)
- Per-node: new config file or extended `macs.conf` format with per-node fields
- Must remain backward compatible with existing single-value `ports=` syntax

**Files likely affected:**
- `scripts/include_all.sh` (`normalize-cluster-conf`): parse new per-role keys
- `templates/agent-config.yaml.j2`: conditional per-node rootDeviceHints
- `scripts/create-cluster-conf.sh`: new prompts/validation
- `devel/01-SPEC.md`: document the extended config model

---

## #B47: TUI upgrade dialog: show conditional versions inline instead of toggle

**Severity:** LOW
**Status:** Planned
**Added:** 2026-08-03

**Problem:** The upgrade dialog uses a "W" toggle to show/hide conditional
(not-recommended) versions. This hides available options behind a toggle the
user may not discover, adding unnecessary complexity.

**Proposed fix:**
- Remove the "Include conditional versions" (W) toggle entirely
- Always show all versions in the list, annotating conditional ones
  (e.g. `4.21.26 (conditional)`)
- When the user selects a conditional version, show a confirmation dialog
  with the specific reason/risk from the OSUS graph before proceeding
- Automatically pass `--allow-not-recommended` to `aba upgrade` for
  conditional versions (already implemented)
- Keep the Force (F) toggle as-is — it serves a different purpose

**Benefit:** Simpler dialog, all options visible at once, user makes an
informed choice without needing to know about the toggle.

## #B48: TUI upgrade dialog: warn when versions cannot be validated without OSUS

**Severity:** MEDIUM
**Status:** Planned
**Added:** 2026-08-03

**Problem:** When OSUS is not installed, the TUI upgrade dialog shows all
mirrored versions as "recommended" because there is no graph to classify
them. The user discovers a version is conditional only AFTER day2 runs and
OSUS is installed mid-upgrade — wasting several minutes. Internet access
cannot be assumed (the cluster being upgraded is disconnected).

**Proposed fix:**
- In the TUI upgrade dialog header (where `[no OSUS]` is shown), add a
  clear warning: "Upgrade recommendations cannot be validated without OSUS.
  Some versions may have known issues."
- In `aba upgrade` CLI output (non-TUI), show a similar warning before
  listing available versions when OSUS is not installed.
- The existing "Tip: Install OSUS..." message should be more prominent
  when showing unvalidated versions.
- Do NOT attempt to query public Cincinnati graph — internet connectivity
  cannot be assumed on a disconnected cluster's bastion.

**Benefit:** User is informed up-front that version classification is
best-effort without OSUS, and is encouraged to install OSUS before
choosing an upgrade target.

---

## #B49: TUI "Test Connection" should validate vSphere/KVM resources, not just connectivity

**Severity:** MEDIUM — user discovers misconfigured resources only at install time
**Status:** Planned
**Added:** 2026-08-08

**Problem:** The TUI's "Test Connection" button in VMware/ESXi Configuration
(`_test_vmw_connection` in `tui-cluster.sh`) only runs `govc about`, which
validates TCP/TLS/auth to vCenter. It does NOT check whether the configured
Datastore, Cluster, Network, Datacenter, or VM Folder actually exist. A user
can enter "Datastore4-S4x" (a typo), see "Connection Successful", and only
discover the error much later during `aba install` when the preflight check
runs.

The comprehensive validation already exists in `scripts/preflight-check-vsphere.sh`
(Layer 3: resource existence checks for datastore, cluster, network, datacenter,
folder, resource pool). The same gap exists for KVM (`_test_kvm_connection`
only runs `virsh version`).

**Proposed fix:**
1. Create an ABA core command `aba preflight-conn` (or a `--light` flag on
   the existing `preflight-check.sh`) that runs only the connectivity and
   resource-existence checks (Layers 1-3), skipping the slower privilege
   validation (Layer 4). Silent on success, shows only errors.
2. TUI's "Test Connection" calls this command via `run_once` in the background.
   Shows an infobox while running, then displays results: either "all OK" or
   a list of resources that don't exist.
3. Extend to KVM: validate that the storage pool, network bridge, and
   libvirt URI target are reachable.
4. Keep the code DRY: the TUI is a dumb consumer — it calls the ABA core
   command, displays the output. No resource validation logic in TUI code.
5. Design for future platforms (e.g. OpenShift Virtualization): the core
   command dispatches to platform-specific checks, TUI doesn't need to know.

**Files to change:**
- `scripts/preflight-check.sh`: add `--light` / `--conn-only` mode
- `scripts/preflight-check-vsphere.sh`: expose Layers 1-3 as a callable subset
- `scripts/aba.sh`: add `preflight-conn` subcommand (or route `--light` flag)
- `tui/v2/tui-cluster.sh`: replace `_test_vmw_connection` / `_test_kvm_connection`
  with calls to the core command
- `tui/v2/tui-lib.sh`: optional shared helper for run_once + display pattern

**Ref:** Discussed in [TUI preflight and DRY refactoring](f52568ba-a878-4dfb-aa3d-dfcd6b0ac759) chat.

---

## #B50: Upgrade: detect stale OSUS graph when cluster version not in graph

**Severity:** MEDIUM — user gets confusing "not an available upgrade" error
**Status:** Partially Done (verify_upgrade_path_exists now does BFS edge validation; remaining: actionable "stale minVersion" diagnostic in cluster-upgrade.sh when source version missing from graph)
**Added:** 2026-08-09

**Problem:** When a cluster is upgraded via a connected path (e.g. z-stream
4.21.27 → 4.21.28) but the mirror's ISC still has `minVersion: 4.21.27` with
`shortestPath: true`, re-syncing the mirror does NOT add 4.21.28 to the OSUS
graph. The shortest path from 4.21.27 → 4.22.8 is direct, skipping 4.21.28
entirely. A subsequent `aba upgrade --to 4.22.8` fails with:

```
[ABA] Error: Version 4.22.8 is not an available upgrade from 4.21.28.
```

The user has no indication that the problem is a stale `minVersion` in the ISC.

**Root cause:** The OSUS graph only contains versions that were mirrored.
With `shortestPath: true`, intermediate z-stream versions (4.21.28) are
excluded from the graph unless `minVersion` matches or includes them.

**Proposed fix (upgrade pre-flight):** In `cluster-upgrade.sh`, when the
upgrade fails because the target version is not in the graph, check whether
the cluster's current version exists as a node in the OSUS graph. If it
doesn't, show an actionable message:

```
[ABA] Error: Your cluster is on 4.21.28 but the local update graph has no
[ABA]        upgrade path from that version (only from 4.21.27).
[ABA]        Update minVersion in your imageset config to 4.21.28 and re-sync:
[ABA]          aba -d mirror sync
```

This tells the user exactly what to fix instead of the generic "not an
available upgrade" message.

**Partially implemented — gap is edge validation:**
`verify_upgrade_path_exists()` in `include_all.sh` already checks that the
source version exists as a **node** in the target channel's Cincinnati graph.
It's already called in `reg-sync.sh`, `reg-save.sh`, and
`reg-create-imageset-config.sh` as a pre-flight before oc-mirror.

However, it only checks **node presence**, not **edge existence**. In the
reproducer scenario, `4.21.28` IS a node in the `candidate-4.22` graph (so
the check passes), but the only edge from `4.21.28` goes to `4.22.9`, not
`4.22.8`. The function doesn't catch that.

**Fix: extend `verify_upgrade_path_exists()` to check edges:**
After confirming the source version is in the graph, also verify that a path
(direct edge or transitive via shortest-path) exists from `current_ver` to
the specific `target_ver`. If no path exists, return failure with a
diagnostic that includes the nearest valid target:

```bash
# Pseudo-logic addition to verify_upgrade_path_exists():
# 1. Fetch graph JSON (already done)
# 2. Check current_ver is a node (already done)
# 3. NEW: Check target_ver is a node
# 4. NEW: Check an edge exists from current_ver → target_ver
#    (walk edges, or at minimum check direct adjacency)
# 5. NEW: If no edge, find the nearest valid target from current_ver
#    and include it in the diagnostic output
```

**Additionally — expose as `aba` subcommand with `--shell` flag:**
Wrap the function as `aba validate-upgrade-path` (or similar) with a
`--shell` flag so the TUI can call it and parse the result to show its own
warning dialog:

```bash
# CLI usage (human-readable output)
aba validate-upgrade-path --from 4.21.28 --to 4.22.8 --channel candidate-4.22

# Shell mode (machine-parseable for TUI consumption)
aba validate-upgrade-path --from 4.21.28 --to 4.22.8 --channel candidate-4.22 --shell
# Output: VALID=0  NEAREST=4.22.9  (exit code 1 if no path)
```

The TUI calls this with `--shell` when the user selects or enters an upgrade
target in the "Prepare Upgrade" dialog, displaying a warning if no path
exists.

**Files to change:**
- `scripts/include_all.sh`: extend `verify_upgrade_path_exists()` to check edges
- `scripts/cluster-upgrade.sh`: add graph-node check when upgrade path not found
- `scripts/aba.sh`: expose as `aba validate-upgrade-path` subcommand with `--shell`
- `tui/v2/tui-mirror.sh`: call validator with `--shell` in upgrade dialog

**Reproducer:**
1. Install cluster at 4.21.27, mirror synced with `minVersion: 4.21.27`
2. Upgrade cluster to 4.21.28 via connected path
3. Re-sync mirror with same ISC (`minVersion: 4.21.27, shortestPath: true`)
4. Run `aba upgrade --to 4.22.8` → fails with "not an available upgrade"
5. Expected: clear message about stale minVersion

**Additional issue — TUI offers stale upgrade target:** The TUI "Prepare
Upgrade" dialog shows "Current target (4.22.8)" because that value is stored
in `mirror.conf` from a previous configuration. The TUI does not validate
whether that target is reachable from the cluster's actual current version.
If the cluster has moved (e.g. z-stream 4.21.27 → 4.21.28), the "current
target" may no longer be a valid upgrade path even though the TUI presents
it as option 1. The user selects it, syncs, and only discovers the problem
at upgrade time.

**Proposed TUI fix:** Validate the upgrade target against the Cincinnati
graph before proceeding with the sync. This applies to both the "Current
target" option and manual entry:

1. **Graph validation:** After the user selects or enters a target version,
   query the upstream Cincinnati graph (bastion is in connected mode, so
   internet is available) to check if a path exists from the cluster's
   actual version to the target. If no path exists, warn (not block):
   ```
   Warning: No upgrade path from 4.21.28 to 4.22.8 found in the
   candidate-4.22 channel. The nearest target is 4.22.9.
   Continue anyway? (y/n)
   ```
   Warn only — the user may have a legitimate reason to mirror specific
   versions even without a direct upgrade path.

2. **"Current target" annotation:** When showing the "Current target" option,
   check if it's still reachable from the cluster's actual version. If not,
   annotate it (e.g. "Current target (4.22.8) — no path from 4.21.28") or
   remove it from the list entirely.

3. **Cluster version discovery:** To determine the cluster's current version,
   use this priority:
   - If only one cluster directory exists, use that cluster
   - If the user last selected a cluster (TUI focus), use that one
   - If the cluster is accessible (kubeconfig works), query `oc get
     clusterversion` for the live version
   - If the cluster is not accessible, fall back to the version recorded
     in the cluster's state (install-time version or last-known version)
   - If no cluster exists yet, skip the validation (fresh install scenario)

**Files to change (TUI):**
- `tui/v2/tui-mirror.sh`: validate target against graph, annotate stale targets
- `tui/v2/tui-cluster.sh` (or shared helper): cluster version discovery logic

**Workaround:** Manually select "Next minor" or "Manual entry" instead of
"Current target" when the cluster has been z-stream upgraded since the last
mirror sync.

---

## #B51: Upgrade: auto-restart OSUS pod when graph-image content changes

**Severity:** MEDIUM — user gets "not an available upgrade" after a successful sync
**Status:** Done (v1.2.5: `day2.sh` proactively restarts OSUS pod when `updateService.yaml` is newer than running pod)
**Added:** 2026-08-16
**Closed:** 2026-09-09

**Problem:** After `aba sync` (or `aba load`) mirrors a new OCP version, the
`graph-image:latest` in the registry is updated with the new version's graph
data. However, the running OSUS pod does not pick up the change because:
- The OSUS operator only redeploys pods when the `graphDataImage` field in the
  `UpdateService` CR changes (different image reference), not when the content
  behind a `:latest` tag changes.
- The OSUS init container has `imagePullPolicy: Always`, but this only takes
  effect when the pod restarts — not while it's already running.

The user runs `aba upgrade --to 4.22.10` and gets "Version 4.22.10 is not an
available upgrade" even though the version was just synced successfully.

**Root cause:** Stale graph data in the running OSUS pod. The init container
cached the old `graph-image:latest` at pod creation time.

**Verified fix (tested on testy@conno 2026-08-16):**
In `cluster-upgrade.sh`, after the initial OSUS graph check fails to find the
target version:
1. Restart the OSUS pod: `oc delete pod -n openshift-update-service -l app=osus`
2. Wait for the new pod to be ready (init container re-pulls `graph-image:latest`)
3. Wait for the target version to appear in the graph
4. If still not found after restart, abort with the existing error message

The pod restart takes ~30-60 seconds (init container pull + graph load).
Graph data is available immediately after the pod reaches Ready state.

**Detection logic:** The graph is "stale" when:
- OSUS is installed and configured (`osus_upstream` is set)
- `oc adm upgrade --include-not-recommended` does not list the target version
- But we know the version was just synced (it's in the mirror registry)

**Implementation notes:**
```bash
# In cluster-upgrade.sh, after initial graph check fails:
if [ -z "$_graph_ok" ] && [ "$osus_upstream" ]; then
    aba_info "Target version not yet in OSUS graph — restarting OSUS pod ..."
    oc delete pod -n openshift-update-service -l app=osus 2>/dev/null || true
    # Wait for new pod Ready, then wait for target in graph
    aba_wait_show "Waiting for OSUS pod" 5 180 _osus_pod_ready || true
    aba_wait_show "Waiting for $target_ver in graph" 5 120 _osus_graph_has_target || true
    _osus_graph_has_target && _graph_ok=1
fi
```

**Design consideration:** Could also be triggered proactively after `aba day2`
(which applies updated CatalogSources/IDMS), since that's the natural point
where the cluster learns about new mirror content. But `cluster-upgrade.sh` is
the place where the failure actually manifests, so reactive restart there is
the minimum viable fix.

**Future enhancement:** Trigger OSUS pod restart from `aba day2` as a
background `run_once` task, so the graph is already fresh by the time the
user runs `aba upgrade`. See "Cluster-mirror auto-actions" below.

**Files to change:**
- `scripts/cluster-upgrade.sh`: add OSUS pod restart logic after graph check
- Also remove the early `aba_abort` that fires before the pod restart logic
  can be reached (the early check short-circuits on "some graph data but no
  target version")

**Workaround:** Manually restart the OSUS pod:
```bash
oc delete pod -n openshift-update-service -l app=osus
# Wait ~60s, then retry:
aba upgrade --to <version>
```

---

## #B52: Feature: Cluster-mirror auto-actions after sync/load

**Severity:** MEDIUM — reduces manual steps, prevents user confusion
**Status:** Planned
**Added:** 2026-08-16

**Problem:** After `aba sync` or `aba load` updates the mirror registry, the
user must manually determine which clusters need updating and run commands on
each one. The CLI just prints generic `aba -d <cluster> day2` hints. The TUI
has `_offer_day2_after_mirror_update()` which discovers clusters, but only
offers day2 — not other post-mirror actions. Several post-mirror actions are
needed depending on context.

**Core missing piece:** A shared `clusters_using_mirror()` function in
`include_all.sh` (not TUI code) that both CLI and TUI can call. The TUI
already has `list_installed_clusters()` + `int_connection` filtering in
`tui-lib.sh` — this logic should move to ABA core.

**Use cases requiring cluster discovery + action:**

| # | Trigger | Action on cluster(s) | Priority |
|---|---------|---------------------|----------|
| 1 | `sync`/`load` completes | Run `aba day2` (IDMS, CatalogSources, signatures) | HIGH — already prompted in TUI, but CLI is manual |
| 2 | `sync`/`load` adds new OCP version to graph-image | Restart OSUS pod to refresh graph data | MEDIUM — see "auto-restart OSUS pod" above |
| 3 | Cross-minor upgrade sync | Update OSUS channel on cluster to match target minor | MEDIUM — currently manual, can break `aba upgrade` |
| 4 | Mirror reinstall (new CA cert) | Warn that old clusters can't reach new mirror | MEDIUM — already in backlog (cert mismatch) |
| 5 | `aba day2` after upgrade sync | Apply as-is (catalogs are backwards-compatible); debug-log mismatch | LOW — reverted version-aware logic (2026-09-10) |
| 6 | `aba upgrade` pre-flight | Query cluster's actual version, not aba.conf | MEDIUM — partially done, needs strengthening |

**Proposed design:**

### Phase 1: Core discovery function (prerequisite for everything else)

```bash
# include_all.sh
clusters_using_mirror() {
    # Returns list of installed cluster dirs that use the mirror
    # (int_connection is empty or unset = mirror mode)
    local _dir
    for _dir in ../*/.install-complete; do
        [ -f "$_dir" ] || continue
        _dir=$(dirname "$_dir")
        _dir=$(basename "$_dir")
        local _int_conn
        _int_conn=$(cd "$_dir" && source <(normalize-cluster-conf) 2>/dev/null && echo "${int_connection:-}") || true
        [ -z "$_int_conn" ] && echo "$_dir"
    done
}
```

Refactor `_offer_day2_after_mirror_update()` in `tui-lib.sh` to call this
function instead of duplicating the discovery logic.

### Phase 2: Post-mirror hook system

After `aba sync` or `aba load`, call a hook that iterates
`clusters_using_mirror()` and performs context-aware actions:

- **Always:** Print which clusters need `aba day2` (current behavior, improved)
- **If OSUS installed:** Restart OSUS pod (via `run_once` background task)
- **If upgrade sync:** Print upgrade command for each cluster
- **Future:** Auto-run day2 on single-cluster setups (with `--yes`)

### Phase 3: CLI `aba mirror clusters` subcommand

Expose cluster discovery as a user-facing command:
```bash
aba -d mirror clusters          # List clusters using this mirror
aba -d mirror clusters --json   # Machine-readable for scripting
```

**Files to change (Phase 1):**
- `scripts/include_all.sh`: add `clusters_using_mirror()` function
- `tui/v2/tui-lib.sh`: refactor `_offer_day2_after_mirror_update()` to use it
- `scripts/reg-sync.sh`: use discovery for smarter post-sync messages
- `scripts/reg-load.sh`: same

**Files to change (Phase 2):**
- `scripts/reg-sync.sh`: add post-sync hook calling discovery + actions
- `scripts/reg-load.sh`: same
- `scripts/cluster-upgrade.sh`: OSUS pod restart (separate backlog item)

**Dependency:** The OSUS pod restart item (above) can be implemented
independently as a reactive fix in `cluster-upgrade.sh`. The full auto-action
framework is additive — it makes the OSUS restart proactive rather than
reactive.

---

## #B53: Feature: Auto-update base version when all clusters have upgraded

**Severity:** MEDIUM — prevents stale base version causing wrong sync behavior
**Status:** Planned
**Added:** 2026-08-18
**Depends on:** Cluster-mirror auto-actions (clusters_using_mirror)

**Problem:** After upgrading all clusters from 4.21.28 to 4.22.9, the base
`ocp_version` in `aba.conf` still says `4.21.28`. Future `aba sync` operations
use this stale base version, and new cluster installs default to 4.21.28. The
user must manually update `aba.conf` on both the disconnected and connected
bastions.

**Proposed behavior:**

1. Query all clusters using this mirror (`clusters_using_mirror()`)
2. Get each cluster's running version (from externalized state in
   `~/.aba/clusters/` or live via `oc get clusterversion`)
3. Find the **lowest** running version across all clusters
4. If lowest > `ocp_version` in `aba.conf`:
   - Auto-update `ocp_version` in `aba.conf` on the local (disco) side
   - Tell the user to do the same on the connected bastion:
     ```
     [ABA] All clusters using this mirror are at 4.22.9 or higher.
     [ABA] Updated ocp_version in aba.conf: 4.21.28 → 4.22.9
     [ABA] Remember to update ocp_version on the connected bastion as well.
     ```

**When to trigger:** After `aba sync`, `aba load`, `aba day2`, or as part of
the post-mirror hook system (Phase 2 of Cluster-mirror auto-actions).

**Considerations:**
- Only update when ALL clusters are confirmed above the old version
- Use lowest version, not highest — safety net for mixed-version environments
- The connected-side update must be manual (ABA can't reach it from disco)
- Could also trigger after a successful `aba upgrade` completes

**Architecture:** All discovery, version comparison, and config update logic
lives in ABA core (`scripts/include_all.sh`, dedicated scripts). The TUI is a
dumb consumer — it calls core functions and displays results. No version
comparison or `aba.conf` mutation logic in TUI code.

**Files likely affected:**
- `scripts/include_all.sh`: version comparison logic across clusters
- `scripts/reg-sync.sh` / `scripts/reg-load.sh`: trigger point
- `scripts/aba.sh`: `ocp_version` update in `aba.conf`

---

## #B54: Feature: Purge unused images from mirror after all clusters upgrade

**Severity:** LOW — UX improvement, reclaims storage on constrained hosts
**Status:** Planned
**Added:** 2026-08-18
**Depends on:** Auto-update base version (above), clusters_using_mirror

**Problem:** After upgrading all clusters from 4.21 to 4.22, the old 4.21
release images and operator catalogs remain in the mirror registry, consuming
10-15GB+ of storage. In disconnected environments where mirror hosts have
limited disk, this waste adds up across multiple upgrade cycles.

**Proposed behavior:**

After confirming all clusters are at a higher version (see auto-update base
version item above), offer to purge unused images:

```
[ABA] Old release images for 4.21.x are no longer used by any cluster.
[ABA] Purge old images to reclaim disk space? (y/n) [n]:
```

**Critical safety warnings (must show before purge):**
- Purging is **destructive and irreversible** in a disconnected environment —
  there is no way to re-download the images without connectivity
- Old images are needed not just for installing new clusters at that version,
  but also for **running** existing clusters — if any cluster still references
  those images (e.g. for pod restarts, node reboots, operator reconciliation),
  pulling will fail
- Only safe when ALL clusters have fully completed the upgrade AND the old
  version's images are no longer referenced by any running workload

**Implementation approach:**
- Default to "no" — opt-in only
- Could use `oc-mirror` pruning or direct registry garbage collection
- Could expose as `aba -d mirror prune` command
- In `--yes`/non-interactive mode: **never auto-purge** — always require
  explicit interactive confirmation for destructive operations

---

## #B55: Feature: Manage additional images in ISC

**Severity:** MEDIUM — reduces manual YAML editing and ISC regeneration issues
**Status:** Planned — design in [ADR-013](devel/adr/013-additional-images-conf.md)
**Added:** 2026-08-18
**Updated:** 2026-09-02

**Problem:** The `additionalImages` section in the imageset-config.yaml (ISC)
is currently just commented-out examples. Users must manually edit the YAML to
add images like UBI, `support-tools`, or OpenShift Virtualization
container disks. Manual edits trip the `.created` guard and ABA stops managing
platform/operators.

**Design:** Do not store extras in the ISC or as an `aba.conf` key. Use
`images.conf` next to `aba.conf` and optional `mirror/images.conf`. Merge
(union, dedupe). Generator renders `additionalImages` with comments naming
the source file(s). See ADR-013. Do not implement until that ADR is accepted.

**Proposed behavior (implementation, after ADR accepted):**

### ABA Core (CLI commands)

- `aba image add <image:tag>` — appends to `images.conf` (flag for mirror file)
- `aba image remove <image:tag>` — removes from tracked list
- `aba image list` — shows merged list (with source)
- Files are the source of truth; CLI is optional. Users may edit the files.

### Auto-add images based on operator sets

When the user selects an operator set, ABA should automatically add commonly
needed companion images. Examples:

| Operator set | Auto-added images |
|---|---|
| `operator-set-virt` | `quay.io/containerdisks/centos-stream:10`, `centos-stream:9`, `fedora:latest` |
| (all) | `registry.redhat.io/rhel9/support-tools:latest` |
| (testing) | `quay.io/openshifttest/hello-openshift:1.2.0` |

Auto-added images should be presented to the user for confirmation (not
silently injected). The user can remove any they don't want.

### TUI (dumb consumer)

- Menu item under Mirror configuration to add/remove/view additional images
- Calls core commands, displays results
- No ISC editing or image list management logic in TUI code

**Architecture:** All image list management, operator-set association, and ISC
rendering lives in ABA core (`scripts/include_all.sh`, ISC template). The TUI
only calls core commands and displays results.

### Remove commented-out image examples from ISC template

Once `aba image add` is implemented, the commented-out `additionalImages`
block in `imageset-config.yaml.j2` (lines 26-35) should be removed. These
comments are currently used as **anchors** by the bundle build scripts
(`bundles/v2/scripts/02-configure-aba-and-imageset.sh` and
`bundles/bundle-create-test.sh`) via `uncomment_line`. Removing them before
migrating the bundle scripts to `aba image add` would **break the bundle
build pipeline**.

**Migration order:**
1. Implement `aba image add/remove/list` in ABA core
2. Migrate bundle scripts from `uncomment_line` to `aba image add`
3. Remove commented-out examples from the ISC template
4. Users who manually uncommented lines in generated ISCs will automatically
   get the clean format on next ISC regeneration

**Files likely affected:**
- `templates/imageset-config.yaml.j2`: render tracked image list, then remove
  commented-out examples (step 3)
- `scripts/reg-create-imageset-config.sh`: export image list for Jinja
- `scripts/aba.sh`: `image add/remove/list` subcommands
- `scripts/include_all.sh`: image list management functions
- `images.conf` / `mirror/images.conf` (new): persistent lists; see ADR-013
- `templates/images.conf` (new): commented examples
- `bundles/v2/scripts/02-configure-aba-and-imageset.sh`: migrate from
  `uncomment_line` to `aba image add` (step 2)
- `bundles/bundle-create-test.sh`: same migration (step 2)
- `tui/v2/tui-mirror.sh`: UI for image management (calls core)

---

**Architecture:** All cluster discovery, version checking, and pruning logic
lives in ABA core. The TUI only calls core commands and displays the result —
no pruning decisions, safety checks, or registry operations in TUI code.

**Files likely affected:**
- `scripts/include_all.sh`: cluster version discovery (shared with auto-update)
- New script `scripts/reg-prune.sh` or addition to existing reg-*.sh
- `scripts/aba.sh`: `prune` subcommand
- `tui/v2/tui-mirror.sh`: optional TUI integration (calls core, displays result)

---

## #B56: TUI upgrade dialog: add option to change OCP channel

**Severity:** LOW — UX convenience
**Status:** Planned
**Added:** 2026-08-26

**Problem:** The "Prepare Upgrade for Transfer" dialog lets the user select a
target version and change the base version, but does not offer a way to change
the OCP channel (`ocp_channel` in `aba.conf`). If the user wants to switch
from `fast` to `stable` (or vice versa), they must exit the TUI, edit
`aba.conf` manually, and restart.

**Proposed fix:** Add a menu item (e.g. `c  Change channel (fast)`) to the
upgrade dialog. When selected, show a sub-dialog listing available channels
(`fast`, `stable`, `candidate`, `eus`) and update `ocp_channel` in `aba.conf`
via `replace-value-conf`. The upgrade target list should then refresh to
reflect the new channel's available versions.

**Files likely affected:**
- `tui/v2/tui-mirror.sh`: add channel menu item to upgrade dialog, call
  `replace-value-conf` to update `aba.conf`, invalidate upgrade target cache
- `scripts/include_all.sh`: no change needed (channel is already read from
  `aba.conf` by `fetch_upgrade_targets`)

---

## #B57: TUI upgrade dialog: auto-refresh cached upgrade targets

**Severity:** MEDIUM — user must restart TUI to see newly available versions
**Status:** Planned
**Added:** 2026-08-26

**Problem:** When a new OCP version becomes available (e.g. 4.22.11 appears
in the Cincinnati graph), the TUI's "Prepare Upgrade" dialog does not show it
until the TUI is restarted. The upgrade targets are cached via `run_once`
under `~/.aba/runner/aba:upgrade-targets:*` and are not refreshed while the
TUI is running.

**Proposed fix:** Invalidate the `run_once` cache for `aba:upgrade-targets:*`
each time the user opens the upgrade dialog, so it always fetches fresh data
from the Cincinnati graph API. This ensures newly released versions appear
without requiring a TUI restart, while still caching within a single dialog
session to avoid redundant API calls.

**Alternative:** Use a TTL-based cache (e.g. 1 hour) in `run_once` for
upgrade targets, so they auto-refresh periodically even if the user stays
in the TUI.

**Files likely affected:**
- `tui/v2/tui-mirror.sh`: clear `run_once` cache before calling
  `fetch_upgrade_targets` in the upgrade dialog
- `scripts/include_all.sh` (`run_once`): optionally support a `--ttl` flag
  for time-based cache invalidation

---

## #B58: Makefile: skip mirror-registry tarball extraction when already extracted

**Severity:** LOW — unnecessary work, adds ~10s to every `aba load`
**Status:** Planned
**Added:** 2026-08-27

**Problem:** Running `aba -d mirror load` always extracts
`mirror-registry-amd64.tar.gz` (1GB) even when the `mirror-registry` binary
already exists and the registry is already installed and running. The user
sees:

```
[ABA] Extracting mirror-registry-amd64.tar.gz into /home/user/aba/mirror
image-archive.tar
execution-environment.tar
mirror-registry
sqlite3.tar
```

**Root cause:** The `mirror-registry` Make target in `Makefile.mirror` has a
normal dependency on `$(MR_TARBALL)`. When the tarball gets a fresh timestamp
(e.g. transferred as part of a bundle, re-downloaded, or touched by a
previous make step), Make sees the tarball is newer than the extracted binary
and re-runs the extraction recipe — even though `.available` (which depends
on `mirror-registry` as order-only) already exists.

**Proposed fix:** Add an existence guard to the `mirror-registry` recipe:

```makefile
mirror-registry: $(MR_TARBALL)
	@[ -f mirror-registry ] && exit 0 || true
	@$(SCRIPTS)/run-once.sh ...
	tar xmvzf $(MR_TARBALL) ...
```

Or change `mirror-registry` from a file target to a `.PHONY` + marker file
pattern, so extraction is skipped once the marker exists.

**Files to change:**
- `templates/Makefile.mirror`: guard the `mirror-registry` recipe

---

## #B59: Optimization: CLI download --wait should be instant after oc-mirror

**Severity:** LOW — UX improvement, saves ~60s during bundle creation
**Status:** Planned
**Added:** 2026-08-21

**Problem:** During `aba bundle` (or `aba save`), CLI downloads are kicked off
in background (`scripts/cli-download-all.sh` without `--wait`) before oc-mirror
starts. oc-mirror typically runs for 10-20 minutes, which should be more than
enough time for all CLI tarballs to finish downloading. However, when
`scripts/cli-download-all.sh --wait` is called after oc-mirror completes,
it blocks for ~60 seconds. The user sees:

```
[ABA] Ensuring all CLI installation files are downloaded...
```

followed by a visible delay before the bundle is written.

**Root cause (likely):** The extra/optional CLIs (`cli_download_extra_clis` —
virtctl, kn, tkn, helm, opm, argocd, roxctl) are 7 additional downloads. If
these aren't already cached, they are started fresh during the `--wait` call
rather than having been started earlier. Each `run_once` invocation also has
overhead (subshell, source scripts, check state files).

**Investigation areas:**
1. Verify that `cli_download_extra_clis` (no `--wait`) at `reg-save.sh` line 94
   actually starts background tasks for all 7 extra CLIs
2. Check if the internet-connectivity cache guard (`aba:check:internet`) is
   blocking the start mode from initiating downloads
3. Profile `run_once` overhead — 7 tools × 2 calls each (start + wait) = 14
   `run_once` invocations, each sourcing `include_all.sh`
4. Consider pre-warming the extra CLI downloads earlier (e.g. in TUI startup
   or `aba bundle` before calling `make -C mirror save`)

**Proposed fixes (pick one or combine):**
- Ensure extra CLI downloads are started alongside regular CLIs at the earliest
  opportunity (currently `make-bundle.sh` line 100-101 starts both — verify
  the extra downloads actually begin)
- Reduce `run_once` per-call overhead for status checks (cached PID file reads
  instead of full subshell + source)
- Show progress during the wait instead of a blank pause

**Files likely affected:**
- `scripts/cli-download-all.sh`: verify start mode initiates all tasks
- `scripts/make-bundle.sh`: ensure early kickoff covers extras
- `scripts/reg-save.sh`: same

---

## #B60: Use FQDN node hostnames in agent-based installs

**Severity:** MEDIUM
**Status:** Planned
**Added:** 2026-09-04

**Problem:** ABA creates nodes with bare short hostnames (e.g. `mesh1`,
`master1`) in the agent-config. These short names are not resolvable via
standard DNS from inside pods. Any in-cluster software that resolves the
Kubernetes node name (e.g. the SPIRE agent's kubelet workload attestor)
fails with `lookup mesh1: no such host`.

**Root cause:** The `agent-config.yaml.j2` template sets
`hostname: {{ cluster_name }}` (SNO) or
`hostname: {{ prefix }}{{ loop.index }}` (multi-node) — no domain suffix.
Since the SPIRE agent (ZTIDM) runs without `hostNetwork` and uses
`dnsPolicy: ClusterFirst`, it resolves node names through CoreDNS, which
cannot resolve bare short names.

**Proposed fix:**
1. Append the base domain to node hostnames in all `agent-config*.yaml.j2`
   templates:
   - SNO: `hostname: {{ cluster_name }}.{{ domain }}`
   - Multi-node: `hostname: {{ prefix }}{{ loop.index }}.{{ domain }}`
2. Add per-node A records to dnsmasq (ABA already knows all node IPs from
   `cluster.conf` and already manages dnsmasq for API/apps records in
   `infra-dns.sh`).
3. Verify the agent-based installer handles FQDN hostnames correctly
   across SNO, compact, and standard topologies.

**Workaround:** Manually add node hostname records to an upstream DNS
server (or dnsmasq on bastion) and configure the OpenShift DNS Operator
to forward to it. See the `ztidm-federation-demo` repo README for
detailed steps.

**Notes:**
- This is a breaking change for new clusters only — existing clusters
  keep their current short hostnames.
- The `{{ domain }}` variable is already available in the Jinja2
  templating context (used by `mirror.conf.j2`).
- IPI and cloud installs already use FQDNs for node names.

**Files likely affected:**
- `templates/agent-config.yaml.j2`
- `templates/agent-config-bond.yaml.j2`
- `templates/agent-config-vlan.yaml.j2`
- `templates/agent-config-vlan-bond.yaml.j2`
- `scripts/infra-dns.sh` (add per-node A records)

---

## #B61: Breaking change: Rename CLI commands for clarity

**Severity:** LOW — cosmetic, but improves discoverability
**Status:** Planned for v1.3.0 or v2.0
**Added:** 2026-09-09

**Problem:** Current naming is unintuitive:
- `aba shell` doesn't give you a shell — it prints `export KUBECONFIG=...`
- `aba login` doesn't log you in — it prints an `oc login` command
- `aba terminal` (new) is the only one that does what the name implies

**Proposed rename:**

| Current | New | What it does |
|---------|-----|-------------|
| `aba shell` | `aba kc` (or `aba kubeconfig`) | Source-able: `. <(aba kc)` |
| `aba login` | `aba env` | Source-able: `. <(aba env)` |
| `aba terminal` | `aba login` | Interactive login + bash shell |

**Implementation plan:**
1. Add new names as primary commands
2. Keep old names as silent aliases for one release cycle (deprecated but working)
3. Log a deprecation notice on first use of old names
4. Remove old aliases in the following release

**Blast radius (all need updating):**
- `scripts/aba.sh` (CLI routing)
- `scripts/show-cluster-login.sh`, `scripts/cluster-terminal.sh`
- `scripts/include_all.sh` (`show_cluster_summary` hints)
- `scripts/cluster-import.sh` (available commands)
- `scripts/cluster-upgrade.sh`, `scripts/day2.sh` (eval login/shell)
- `tui/v2/tui-cluster.sh` (login terminal)
- `others/help-*.txt` (all help files)
- `README.md`, `CHANGELOG.md`
- `test/e2e/suites/*` (all suites using `. <(aba shell)` or `eval "$(aba login)"`)
- `test/func/*`
- User-facing docs and examples

**Risk:** HIGH churn, must be a dedicated commit with full e2e verification.
Do NOT mix with other changes.

---

## #B62: Feature: Unified `aba status` command

**Severity:** MEDIUM — UX improvement, central diagnostic/preflight tool
**Status:** Partially Done (`aba status` and `aba -d <cluster> status` exist. No `status mirror`, `status upgrade`, or `status day2`.)
**Added:** 2026-09-10

**Problem:** ABA lacks a single command to show the state of the mirror,
cluster, upgrade readiness, or day2 prerequisites. Users must piece together
information from multiple commands (`oc get clusterversion`, `oc get
catalogsource`, `skopeo list-tags`, etc.) to diagnose issues like
CatalogSource version mismatches, stale OSUS graphs, or missing mirror
content.

**Proposed design:**

```bash
aba status                    # Overview of everything
aba status mirror             # Registry health, versions synced, catalog versions
aba status cluster            # Cluster version, CO health, CatalogSource versions
aba status upgrade            # OSUS graph, upgrade path, pre-flight
aba status day2               # CS version match check, prerequisites
```

Each subcommand supports:
- **Human-readable output** (default): formatted for the terminal
- **`--shell` output**: key-value pairs for TUI/script consumption

Example `aba status day2 --shell`:
```
CLUSTER_VER=4.21 CS_VER=5.0 CS_MISMATCH=1 CS_MATCH_AVAILABLE=4.21
```

The TUI calls `aba status day2 --shell` before running day2 to detect
mismatches and show a dialog. The CLI prints human-readable diagnostics.

**Architecture:** All logic in ABA core. TUI is a dumb consumer — calls
`aba status <sub> --shell`, parses output, displays result.

**Implementation:** Extract existing diagnostic logic from various scripts
(cluster_is_ready, verify_upgrade_path_exists, warn_if_cluster_unstable,
day2 CS version check) into a unified `scripts/aba-status.sh` dispatcher.

**Files likely affected:**
- New `scripts/aba-status.sh` (or `scripts/status-*.sh` per subcommand)
- `scripts/aba.sh`: route `status` subcommand
- `scripts/include_all.sh`: shared status helpers
- `tui/v2/tui-cluster.sh`: call `aba status --shell` for preflight
- `others/help-aba.txt`: document `aba status`

---

## #B63: Agent-config / install-config: remove "ownership invitation" comment, add dynamic user-managed notice

**Severity:** LOW — UX improvement, consistency with ISC behavior
**Status:** Partially Done (the ownership-invitation line is gone from the agent-config and install-config templates. The dynamic user-managed notice and the sentinel were not added.)
**Added:** 2026-09-24

**Problem:** All agent-config and install-config templates contain a static
comment that reads: `# If you edit this file, ownership transfers to you.
Aba will respect your changes and stop automatic updates.` This line
*invites* users to edit the file directly, when the intended workflow is to
use `cluster.conf` and let ABA regenerate.

The ISC (`imageset-config.yaml`) already had this fixed: the invitation was
removed from the template, and a `# This file is user-managed` notice is
inserted dynamically only when ABA detects user ownership. When the user
deletes the file (or resets via TUI), ABA regenerates from the template and
the notice is naturally absent.

**Proposed fix:** Apply the same pattern to agent-config and install-config:

1. Remove the `# If you edit this file, ownership transfers...` line from
   all agent-config and install-config Jinja2 templates.
2. Add a `.created`-style sentinel for agent-config/install-config ownership
   detection (currently these rely on Make's dependency timestamps, which
   don't distinguish "user edited" from "deps haven't changed").
3. Add a shared `aba_file_is_user_managed()` helper (generalized from
   `aba_isc_is_user_managed()`) that works for any file + sentinel pair.
4. When ownership is detected, dynamically insert: `# This file is
   user-managed. Delete it and re-run to return to aba control.`
5. Update test examples under `test/` and `test/e2e/examples/` to remove
   the old invitation line.

**Gap:** agent-config and install-config have no ownership detection today
beyond Make's dependency system. A sentinel file (e.g.
`.agent-config-created`, `.install-config-created`) is needed, similar to
the ISC's `data/.created`.

**Files likely affected:**
- `templates/agent-config.yaml.j2` (and bond/vlan/vlan-bond variants)
- `templates/agent-config-vlan-bond.yaml.j2.with.NTPSource`
- `templates/install-config.yaml.j2`
- `templates/install-config.yaml.j2.example.for.vsphere`
- `scripts/create-agent-config.sh`: touch sentinel after generation
- `scripts/create-install-config.sh`: touch sentinel after generation
- `templates/Makefile.cluster`: add ownership guard to recipes
- `scripts/include_all.sh`: shared `aba_file_is_user_managed()` helper
- `test/` and `test/e2e/examples/`: update all `.example` files
- `test/func/test-tui-v2-04-isconf.sh`: may need updates for label checks

## #B64: Post-sync/load: offer to run day2 on selected clusters

**Severity:** MEDIUM — reduces manual steps after every sync/load
**Status:** Planned
**Added:** 2026-10-06

**Problem:** After `aba sync` or `aba load`, the "Configure OperatorHub" dialog
lists all installed clusters using this mirror and tells the user to run
`aba day2` on each one. The user must dismiss the dialog, then manually run
`aba --dir <cluster> day2` for each cluster — tedious when 5-7 clusters exist.

**Proposed fix:**

### TUI path
Replace the static msgbox with an interactive checklist of clusters.
The user selects which clusters to update, then ABA runs `aba day2`
on each selected cluster sequentially (with progress):

```
┌─────────── Configure OperatorHub ──────────────┐
│                                                 │
│ Mirror updated. Select clusters to configure:   │
│                                                 │
│ [X] sno.example.com                             │
│ [X] ocp.example.com                             │
│ [X] mesh1.example.com                           │
│ [ ] demo2.example.com                           │
│                                                 │
│         < Run Day-2 >    < Skip >               │
└─────────────────────────────────────────────────┘
```

All clusters pre-selected by default. User deselects any they want to skip.
"Run Day-2" iterates the selected list, running `aba --dir <cluster> day2`
for each one (with progress dialog per cluster, or a combined progress view).
"Skip" dismisses — same as current behavior.

### CLI path
After sync/load completes, prompt interactively (unless `--yes`):

```
[ABA] Run 'aba day2' on these clusters? [Y/n]:
  - sno.example.com
  - ocp.example.com
  - mesh1.example.com
```

With `--yes`: auto-run on all clusters without prompting.

### Architecture
- Cluster discovery via `clusters_using_mirror()` (see "Cluster-mirror
  auto-actions" backlog item — prerequisite)
- All iteration and day2 invocation logic in ABA core, not TUI
- TUI is a dumb consumer: calls core, shows checklist, reports results

**Files likely affected:**
- `scripts/reg-sync.sh` / `scripts/reg-load.sh`: post-action hook
- `scripts/include_all.sh`: `clusters_using_mirror()` (prerequisite)
- `tui/v2/tui-lib.sh`: replace `_offer_day2_after_mirror_update()` msgbox
  with checklist + sequential day2 runner
- `tui/v2/tui-mirror.sh`: wire new flow into sync/load completion

---

## #B65: Clean up cluster install output (like save/sync/load cleanup)

The `aba -d <cluster> install` output is ~49 [ABA] lines from ~10 scripts in the Make chain.
Duplication and noise identified:

1. **Release image sha256 printed twice** — "Extracting openshift-install from release-image: @sha256" then "Release image is available at @sha256"
2. **Empty `[ABA]` lines** — blank lines with just the prefix (around install-config generation)
3. **"Showing existing values in cluster.conf:"** — header with no visible content
4. **CLI extraction verbose** — 3 lines for oc/openshift-install/butane, could be 1 summary
5. **DNS checked twice** — DNS record existence check at config validation AND again in preflight
6. **Consider a cluster-status.sh** — similar to mirror-status.sh, unified status/preflight for cluster operations

Scripts involved: check-cluster-installed.sh, create-cluster-conf.sh, create-install-config.sh,
create-agent-config.sh, preflight-check.sh, generate-image.sh, vmw-*.sh/kvm-*.sh,
wait-agent-up.sh, monitor-install.sh

Reference: mirror save/sync/load cleanup (commit 55c22607) for the pattern to follow.

---

## #B66: Refactor: Docker and Quay vendor files into mirror/<sub-dir>

**Severity:** LOW — consistency and cleanliness
**Status:** Planned
**Added:** 2026-10-08

**Problem:** The OMR vendor already installs into `mirror/<data_dir>/omr/`,
but Docker and Quay (legacy) scatter files directly in `mirror/` or use
inconsistent subdirectory patterns:

- **Docker:** `docker-reg-image.tgz` in `mirror/`, data in `<data_dir>/docker-reg/`
- **Quay (legacy):** `mirror-registry-amd64.tar.gz` + extracted `mirror-registry`,
  `execution-environment.tar`, `image-archive.tar`, `sqlite3.tar`, `quay.tar`,
  `pause.tar`, `postgres.tar`, `redis.tar` all loose in `mirror/`; data in
  `<data_dir>/quay-install/`
- **OMR:** `omr-image.tgz` in `mirror/`, data in `<data_dir>/omr/`
  — cleanest of the three

The loose Quay files in `mirror/` require many per-file exclusions in
`backup.sh` (lines 208-214) and clutter `ls mirror/`.

**Proposed fix:** Move vendor-specific files into per-vendor subdirectories
under `mirror/`:

- `mirror/docker/` — `docker-reg-image.tgz`
- `mirror/quay/` — `mirror-registry-*.tar.gz`, extracted `mirror-registry`,
  `execution-environment.tar`, `image-archive.tar`, `sqlite3.tar`, etc.
- `mirror/omr/` — `omr-image.tgz`

**Benefits:**
- `backup.sh` per-file exclusions become one `! -path "*/vendor/*"` or similar
- `mirror/` directory is clean (only `data/`, `mirror.conf`, `state.sh`, etc.)
- Each vendor's files are self-contained and easy to reason about
- `make reset` / `make clean` can wipe vendor dirs cleanly

**Files likely affected:**
- `templates/Makefile.mirror`: download targets, file paths, clean/reset recipes
- `scripts/reg-install-docker.sh`, `scripts/reg-install-quay.sh`,
  `scripts/reg-install-omr.sh`: load paths for tarballs/images
- `scripts/reg-common.sh`: any shared vendor file references
- `scripts/backup.sh`: simplify exclusions
- `scripts/include_all.sh`: download command paths (`CMD_DL_*`)
- `.gitignore`: update vendor file patterns

---

## #B67: Audit: Error handling and exit code propagation

**Severity:** MEDIUM — silent failures lead to partial state
**Status:** Planned
**Added:** 2026-10-08

**Problem:** Some scripts may use `echo_red` + `exit 1` instead of `aba_abort`
for fatal errors (inconsistent abort pattern). Make targets that call multiple
scripts may silently succeed when an intermediate step fails if `set -e` is not
active or if errors are swallowed by pipes, subshells, or `|| true`.

**Audit scope:**
- Search for `echo_red.*; exit` patterns (should be `aba_abort`)
- Verify `set -e` / `set -eo pipefail` is active in all scripts
- Check Make recipes for unguarded multi-command chains
- Verify `run_once` properly propagates exit codes from background tasks
- Check that `oc` command failures in day2/upgrade scripts are caught

**Files likely affected:**
- All `scripts/*.sh` — grep for `echo_red.*exit`
- `templates/Makefile.*` — check recipe error handling
- `scripts/include_all.sh` (`run_once`): exit code propagation

---

## #B68: Audit: Race conditions and concurrency in run_once / parallel downloads

**Severity:** MEDIUM — potential data corruption or stale results
**Status:** Planned
**Added:** 2026-10-08

**Problem:** `run_once` manages background tasks via PID files and state
markers. Concurrent invocations (e.g. TUI spawning multiple background tasks,
parallel CLI downloads, multiple `aba` invocations) may collide on shared
state files. The per-vendor download split introduced new parallelism that
needs verification.

**Audit scope:**
- Verify `run_once` task ID uniqueness — can two tasks with the same ID run
  simultaneously and corrupt each other's output?
- Check for TOCTOU races in PID file checks (read PID → check alive → act)
- Verify atomic writes in `run_once` output files (mktemp + mv pattern)
- Audit `cli-download-all.sh` parallel downloads — do they share temp dirs?
- Check TUI background tasks that write to the same config files

**Files likely affected:**
- `scripts/include_all.sh` (`run_once`, `run_once_wait`, `run_once_peek`)
- `scripts/cli-download-all.sh`, `scripts/cli-download-extra.sh`
- `scripts/reg-download-all.sh` (per-vendor parallel downloads)

---

## #B69: Audit: Config migration and backward compatibility

**Severity:** MEDIUM — upgrades from older ABA versions may break
**Status:** Planned
**Added:** 2026-10-08

**Problem:** ABA has migrated config formats over time (e.g. `int_connection` +
`mirror_name` → `image_source`). The `normalize-*-conf` functions handle
migration, but edge cases may exist: empty values, corrupt files, mixed old/new
keys, partially migrated configs from interrupted upgrades.

**Audit scope:**
- Test `normalize-cluster-conf` with legacy keys (`int_connection`, `mirror_name`)
- Test `normalize-mirror-conf` with missing or empty `reg_vendor`
- Verify `aba.conf` migration from pre-1.2 formats (missing keys, old defaults)
- Check what happens when config files have Windows line endings (CRLF)
- Verify `.bundle` marker and `state.sh` survive across ABA version upgrades
- Test `--primed` bundles created with older ABA versions on newer ABA

**Files likely affected:**
- `scripts/include_all.sh` (`normalize-cluster-conf`, `normalize-mirror-conf`,
  `normalize-aba-conf`)
- `scripts/create-cluster-conf.sh`
- `scripts/create-mirror-conf.sh`

---

## #B70: Audit: Security surface — unescaped input, temp files, credential leaks

**Severity:** HIGH — potential command injection or credential exposure
**Status:** Planned
**Added:** 2026-10-08

**Problem:** User-controlled values (hostnames, mirror names, cluster names,
paths, passwords) are embedded in shell commands, SSH invocations, `oc` calls,
and Make variables. Improper quoting or escaping could allow command injection.
Temp files may have overly permissive permissions. Credentials (registry
passwords, pull secrets) may leak to stdout or log files.

**Audit scope:**
- Check all `ssh` commands for unquoted variable expansion in remote commands
- Verify `reg_password` / `reg_user` are never logged to stdout
  (only stderr via `aba_debug`)
- Check temp file creation (`mktemp`) for secure permissions (0600)
- Verify pull secret files have restricted permissions
- Audit `eval` usage — any user-controlled strings reaching `eval`?
- Check `replace-value-conf` for values containing shell metacharacters
  (e.g. passwords with `$`, `!`, backticks)
- Verify `.netrc` / `.docker/config.json` permissions after creation

**Files likely affected:**
- `scripts/reg-install-*.sh` (password handling)
- `scripts/include_all.sh` (`replace-value-conf`, SSH helpers)
- `scripts/reg-common.sh` (credential management)
- `scripts/create-pull-secret.sh`
- `tui/v2/tui-mirror.sh` (password input dialog)

---

## #B71: Audit: TUI edge cases — ESC/Cancel, empty states, corrupt config

**Severity:** MEDIUM — crashes or undefined behavior on unexpected input
**Status:** Planned
**Added:** 2026-10-08

**Problem:** The TUI (dialog-based) may not handle all edge cases gracefully:
pressing ESC or Cancel at unexpected points, encountering missing or corrupt
config files, empty operator lists, no clusters defined, no mirror installed.
The TUI should degrade gracefully rather than crash or show raw error output.

**Audit scope:**
- Press ESC/Cancel at every dialog and verify clean exit (no partial state)
- Test TUI startup with missing `aba.conf`, `mirror.conf`, `cluster.conf`
- Test TUI with empty `ops=` (no operators selected)
- Test cluster menu with no cluster directories
- Test mirror menu with no mirror directory
- Verify all `dialog` exit code checks (`$?`) handle 1 (Cancel) and 255 (ESC)
- Check `--default-button` correctness (destructive dialogs should default to No)
- Test wizard flow with all fields empty / at defaults

**Files likely affected:**
- `tui/v2/tui-mirror.sh`, `tui/v2/tui-cluster.sh`, `tui/v2/tui-direct.sh`
- `tui/v2/tui-lib.sh` (shared dialog helpers)
- `tui/v2/abatui2.sh` (main entry, config loading)

---

## #B72: TUI: Interactive cluster checklist after mirror sync/load

**Priority:** MEDIUM
**Effort:** MEDIUM

After mirror sync or load, `_offer_day2_after_mirror_update()` offers to run
Day-2 (OperatorHub config) on clusters using that mirror. Currently:
- 0 clusters → "Success" msgbox
- 1 cluster → "Run Day-2 now?" yesno → runs day2
- **Multiple clusters → static msgbox telling user to run day2 manually (useless)**

**Change:** Replace the multi-cluster msgbox with an interactive checklist:
1. Find all installed clusters whose `image_source` is `mirror`
2. Quick TCP probe of each cluster's API (3s timeout)
3. Show checklist: reachable clusters pre-checked, offline ones unchecked with
   `(offline)` annotation
4. User selects which to update → sequential `_exec_with_progress` per cluster
5. After all done, brief summary

**Design decisions:**
- **Sequential, not parallel** — Day-2 is fast (10-30s per cluster) and
  interleaved progress output would be confusing
- **Foreground** — user just finished sync/load and is right there
- **Only reachable clusters pre-checked** — offline clusters can still be
  checked manually by the user if they know the cluster is coming up
- **Uses existing `_exec_with_progress` → `confirm_and_execute` fallback**

**Files likely affected:**
- `tui/v2/tui-lib.sh` (`_offer_day2_after_mirror_update`)

---

## #B73: Cache pre-operation mirror summary (ADR-008)

**Severity:** LOW
**Status:** Planned
**Added:** 2026-10-10

**Problem:** The pre-operation confirmation dialog (before save/sync/load)
calls `mirror-status.sh --shell` synchronously (~2s), blocking the UI every
time the user opens it.

**Proposed fix:** Cache the full `mirror-status.sh --shell` output via
run_once (`aba:mirror:full-status`). Refresh after state-changing operations.
Pre-op dialog reads from cache instead of blocking. See ADR-008.

**Files likely affected:**
- `scripts/mirror-status.sh` (already exists, just needs caching wrapper)
- `scripts/include_all.sh` (new `aba_mirror_full_status_*` wrappers)
- `tui/v2/tui-mirror.sh` (`_tui_mirror_status_shell` reads from cache)

---

## #B74: Cluster state cache for TUI (ADR-008)

**Severity:** MEDIUM
**Status:** Planned
**Added:** 2026-10-10

**Problem:** The TUI cluster list and day-2 menu read `.install-complete`
marker files directly (~15 places) and probe the cluster API (`oc get`)
synchronously. This mixes business logic into the TUI and makes the cluster
menu slow when clusters are unreachable.

**Proposed fix:** New `cluster-status.sh --state` (or extend existing
cluster status) that produces `cluster_state=installing|ready|degraded|unreachable`.
Cache per-cluster via run_once (`aba:cluster:<name>:state`). TUI reads
cached state only. See ADR-008.

**Files likely affected:**
- New: `scripts/cluster-status.sh` (or extend existing)
- `scripts/include_all.sh` (new `aba_cluster_state_*` wrappers)
- `tui/v2/tui-cluster.sh` (replace `.install-complete` reads)
- `tui/v2/tui-lib.sh` (replace cluster state queries)

---

## #B75: Config mtime caching to avoid redundant subshell spawns (ADR-008)

**Severity:** LOW
**Status:** Planned
**Added:** 2026-10-10

**Problem:** The TUI calls `source <(normalize-aba-conf)` and
`source <(normalize-mirror-conf)` ~30 times per menu cycle. Each spawns a
subshell + sources include_all.sh (~0.15s each). Config rarely changes during
a menu cycle.

**Proposed fix:** Check file mtime before re-sourcing. Cache parsed values in
shell variables. Re-source only when mtime changes. No run_once needed — this
is in-process caching. See ADR-008.

```bash
_aba_conf_mtime=0
_ensure_aba_conf_fresh() {
    local _mt
    _mt=$(stat -c %Y "$ABA_ROOT/aba.conf" 2>/dev/null) || return
    [[ "$_mt" == "$_aba_conf_mtime" ]] && return
    source <(normalize-aba-conf)
    _aba_conf_mtime="$_mt"
}
```

**Files likely affected:**
- `tui/v2/tui-lib.sh` (new `_ensure_aba_conf_fresh`, `_ensure_mirror_conf_fresh`)
- All TUI files that call `source <(normalize-*-conf)` (~30 call sites)

## #B76: Support AWS IPI (openshift-install) as an infrastructure platform

**Severity:** LOW
**Status:** Planned
**Added:** 2026-10-12

**Problem:** ABA currently supports vSphere, KVM (agent-based installer), and bare-metal. Users deploying on AWS cannot use ABA to create clusters, even though the mirror workflow (save/sync/load) already works for any platform.

**Proposed approach:** Add AWS as an infrastructure platform option. The main difference is generating an `install-config.yaml` for AWS IPI (Installer-Provisioned Infrastructure) instead of the agent-based config used for vSphere/KVM/bare-metal. The standard `openshift-install create cluster` flow would be used instead of the agent-based flow.

**Key changes:**
- New `infra_platform=aws` option in `cluster.conf`
- Generate AWS-specific `install-config.yaml` (region, instance types, VPC settings, etc.)
- Use `openshift-install create cluster` instead of `openshift-install agent create image`
- TUI: add AWS as a platform choice in the cluster creation wizard
- Skip agent-based steps (ISO generation, MAC addresses, starting IPs, VIPs) for AWS

**Notes:**
- The mirror registry workflow (connected/disconnected) is platform-independent and already works
- AWS credentials would be configured via `~/.aws/credentials` or environment variables (standard AWS SDK approach)
- Could later extend to other cloud IPI platforms (GCP, Azure) using the same pattern

## #B77: OMR health check timeout too short (30s hardcoded)

**Severity:** MEDIUM
**Status:** Planned (ABA workaround landed 2026-10-15 — still need upstream fix)
**Added:** 2026-10-12

**Problem:** The OMR (`mirror-registry`) binary has a hardcoded 30s health check timeout during `install`. On slower environments (e.g. AWS instances), the quay container takes longer than 30s to become healthy, causing the install to fail with `"install failed","err":"health check: timeout after 30s"`. The quadlet, systemd service, and linger are often set up correctly — starting the service manually afterwards works fine. Diagnostic lines like `Unit quay.service could not be found` in the install dump are misleading (OMR runs `systemctl status` without `--user`).

**Root cause:** The Go source in the quay/quay repo (`mirror-registry` binary) hardcodes the health check timeout at 30 seconds. There is no `--timeout` CLI flag to override it. On failure, OMR does not remove the Quadlet, so a blind second `install` hits "existing installation found".

**Proposed fix (upstream):** Patch the OMR Go source to either:
1. Increase the default health check timeout to 120s (matching ABA's own registry readiness timeout)
2. Add a `-health-timeout` CLI flag so the caller can configure it

Requires rebuilding the OMR image (`quay.io/sjbylo/quay-mirror:dev`) with the patch.

**ABA workaround (temporary):** `reg_omr_install_or_recover()` in `scripts/reg-common.sh` (used by local + remote OMR install): on health-check timeout → start `quay.service` + probe; if still down → uninstall service (keep data) + retry install once. See also entry below to remove this after re-test.

**Manual workaround:** `systemctl --user start quay.service`, then re-run `aba -d mirror install` (ABA skips install when `/v2/` is already up).

---

## #B78: OMR install: remove ABA 30s health-timeout workaround (after re-test)

**Severity:** LOW
**Status:** Planned
**Added:** 2026-10-15

**Problem:** ABA carries a temporary recovery path (`reg_omr_install_or_recover`) around OMR's hardcoded 30s install health check. It should not live forever — it masks an upstream limitation and adds install complexity.

**When to remove:**
1. OMR image ships a longer or configurable health timeout, **and**
2. Re-test locally + remote: fresh install, reinstall-with-preserved-data, and vendor-matrix / bundle OMR paths with the workaround deleted (or gated off)
3. Confirm we no longer see `health check: timeout after 30s` / `timed out waiting for certificate` in normal lab runs

**Where:** `scripts/reg-common.sh` (`reg_omr_install_or_recover`), callers in `scripts/reg-install-omr.sh` and `scripts/reg-install-omr-remote.sh`. Replace with a plain `mirror-registry install` again once upstream is fixed.

---

## #B79: Fully test `aba setup dns` and `aba setup ntp`

**Severity:** MEDIUM — these commands modify system config and can break E2E infrastructure
**Status:** TODO
**Added:** 2026-10-15

**Problem:** Running `setup-dns.sh` on the bastion overwrites `/etc/dnsmasq.d/aba-upstream.conf` with only the auto-detected upstream DNS server. In the lab environment, the E2E pool DNS records live on `10.0.1.8`, but `setup-dns.sh` detects `192.168.2.1` (the default gateway) as the upstream. This silently drops `10.0.1.8`, breaking name resolution for all pool hosts (`conN.example.com`, `disN.example.com`).

**What's needed:**
1. Func tests that verify `setup-dns.sh` and `remove-dns.sh` are idempotent and don't break existing DNS resolution.
2. Tests that verify `setup-ntp.sh` and `remove-ntp.sh` similarly.
3. Consider whether `setup-dns.sh` should preserve existing upstream servers when reconfiguring, rather than replacing them.
4. E2E suites that call these commands should verify DNS still resolves pool hostnames after the call.

---

## #B80: Simplify bare-metal `aba install` into a single continuous process

**Severity:** MEDIUM
**Status:** In Progress (post-1.4.4; branch `bm-install-simplify` — no merge to origin/dev until tests green)
**Added:** 2026-10-15

**Problem:** Installing a bare-metal cluster with `aba -d <cluster> install` currently requires the user to run the command **three separate times**. The Makefile splits the workflow into three phases with hard stops between them:

1. First run: generates agent config YAML, then **stops** and asks the user to review/edit MAC addresses or other settings in the agent-config.yaml file.
2. Second run: creates the ISO file, then **stops** and tells the user to boot their servers with the ISO.
3. Third run: monitors the installation until completion.

This "make dance" is confusing and error-prone — users must remember to re-run `aba install` at each pause.

**Proposed fix:** Collapse the three Makefile phases into a single continuous process using interactive `ask` prompts:

1. Generate agent-config.yaml as today.
2. **Prompt 1:** "If you need to modify the agent config file (e.g. MAC addresses), do so now, then press Enter to continue."
3. Build the ISO.
4. **Prompt 2:** "The ISO has been created at `<path>`. Boot your servers with this ISO, then press Enter to monitor the installation."
5. Monitor the installation to completion.

This keeps the same user checkpoints but removes the need to re-run the command. The Makefile would have a single target that calls a script handling all phases sequentially with `ask` pauses in between.

**Notes:**
- The TUI already handles this more smoothly; this improvement is for the CLI/Makefile path.
- The `ask` function already exists in ABA and supports "press Enter to continue" style prompts.
- Must still work correctly if the process is interrupted (Ctrl-C) at any phase — re-running should resume from the right point.
- **Gate (2026-11-03):** Do not start this until e2e + func + TUI are green again **and** a new ABA release is cut.

---

## #B81: Quay uninstall leaves stale systemd service and quadlet file

**Severity:** MEDIUM
**Status:** Planned
**Added:** 2026-10-15

**Problem:** After `aba -d mirror uninstall` of a Quay registry (local or remote), the `quay.service` systemd user unit and the `~/.config/containers/systemd/quay.container` quadlet file may be left behind. The uninstall reports success because `reg_stale_report quay` does not check for `quay.service` — it only checks containers, port, and `redis_pass` secret. A subsequent install of a different vendor (e.g. OMR) detects the stale state and aborts.

**Root cause:** Two issues:
1. Red Hat's `mirror-registry uninstall` Ansible playbook does not always clean up the systemd service or quadlet file.
2. `reg_stale_report quay` (in `reg-common.sh`) is missing the `quay.service` and quadlet file checks. The `omr` case already has these checks (lines 840-850), but the `quay` case does not.

**Proposed fix:**
1. Add `quay.service` (systemctl) and quadlet file (`quay.container`) checks to `reg_stale_report quay`, matching what the `omr` case already does. This ensures `reg_quay_remove` correctly detects the incomplete cleanup and reports the failure instead of falsely claiming success.
2. Investigate why `mirror-registry uninstall` leaves the systemd service and quadlet file behind. This may be a bug in the `mirror-registry` Ansible playbook (upstream Red Hat issue) or a missing flag/option. ABA must NOT manually clean up after the vendor tool — if `mirror-registry uninstall` leaves stale state, the uninstall must report failure so the user can investigate.

**Reproducer:**
1. `aba -d mirror install` with `reg_vendor=quay` (remote)
2. `aba -d mirror uninstall`
3. Change `reg_vendor=omr` and `aba -d mirror install` → aborts with "quay.service still active".

---

## #B82: Should `platform` be overridable per cluster in cluster.conf?

**Severity:** LOW — design question
**Status:** Discussion
**Added:** 2026-10-14

**Problem:** `--platform bm` (or `vmw`/`kvm`) sets `platform=` in `aba.conf` (global), not per-cluster. This means all clusters share the same platform. But a user might want to run both VMware and bare-metal clusters from the same ABA checkout — e.g. a VMware SNO for dev and a bare-metal standard cluster for production.

**Question:** Should `platform` be overridable in `cluster.conf`? If so, how would it interact with the global `aba.conf` value (default vs override)? Would mirror operations (which don't depend on platform) still read from `aba.conf`? The CLI download logic (`cli/Makefile`) uses `platform` to decide whether to download `govc` — would a per-cluster override affect that?

**Impact:** Currently low — most users target a single platform per environment. But as ABA supports more platforms, this could become a real limitation.

---

## #B83: Operator search should show all catalog matches (cross-catalog dedup)

**Severity:** MEDIUM — UX limitation
**Status:** Needs design
**Added:** 2026-10-28

**Problem:** When the user searches for an operator in the TUI (e.g. "healthcheck"), only one result is shown even when the same operator name exists in multiple catalogs (redhat and community). The `_operator_search()` function in `tui-mirror.sh` deduplicates by operator name (`_seen_ops[$op_name]`), so the first catalog match (redhat) wins and the community version is silently hidden.

**Why it matters:** The user expects search to show all matches. The two versions are different operators with different maintainers and images (e.g. "Node Health Check Operator" vs "Node Health Check Operator - Community Edition").

**Why it's not a simple fix:** The problem runs deeper than the search display:
1. `OP_BASKET` is an associative array keyed by operator name only — no catalog info.
2. `_persist_operator_basket()` writes operator names to `aba.conf` (via op_sets files) without catalog context.
3. `_resolve_op()` in `reg-create-imageset-config.sh` independently looks up the catalog with redhat-first priority — so even if the user "selected" the community version, the ISC would place it under the redhat catalog.
4. The `ops=` and `op_sets=` values in `aba.conf` are flat operator name lists.

**To fix properly, all of these need catalog awareness:**
- `OP_BASKET` → store `op_name:catalog` pairs (or a separate catalog map)
- `aba.conf` serialization → encode catalog preference (e.g. `ops=node-healthcheck-operator@community`)
- `_resolve_op()` → honor the stored catalog instead of doing its own lookup
- Search display → show all matches with catalog labels
- View basket → show which catalog each operator comes from

**Current behavior is at least honest:** showing one result accurately reflects that only one version ends up in the ISC regardless of selection. Showing both without honoring the choice would be worse.

**Design questions:**
- What syntax for catalog-qualified operator names in `aba.conf`? (e.g. `@community` suffix, or separate config key)
- Should the basket allow the same operator from multiple catalogs? (oc-mirror would mirror both)
- How does this interact with operator sets (`templates/operator-set-*`) which are just name lists?
- Should `_resolve_op()` keep its fallback priority when no catalog is specified (backward compat)?

---

## #B84: Should `reg_host` derive its domain from the global `domain`?

**Severity:** LOW — design question
**Status:** Discussion
**Added:** 2026-10-14

**Problem:** `reg_host` in `mirror.conf` is set to a full FQDN (e.g. `registry.example.com`). If the user changes `domain` in `aba.conf` (e.g. from `example.com` to `lab.local`), `reg_host` in `mirror.conf` still has the old domain baked in. This can cause silent mismatches.

**Question:** Should `mirror.conf` store only the hostname part (e.g. `reg_hostname=registry`) and derive the FQDN as `${reg_hostname}.${domain}` at runtime from the global `domain` in `aba.conf`? This would keep the domain consistent across all configs. But it would break the use case where the registry intentionally lives in a different domain than the clusters (e.g. registry in the corporate domain, clusters in a lab domain).

**Alternative:** Keep `reg_host` as a full FQDN but add a validation check that warns if its domain suffix doesn't match `domain` from `aba.conf`.

## #B85: `vmw-delete.sh` should fall back to `cluster.conf` when agent config files are missing

**Severity:** MEDIUM — can leave powered-on VMs when configs were removed first
**Status:** Planned (deferred seatbelt — do **not** implement yet)
**Added:** 2026-10-31
**Updated:** 2026-11-04

**Problem:** `vmw-delete.sh` gets `CLUSTER_NAME` from `install-config.yaml` / `agent-config.yaml`. If those files are gone while VMs still exist, delete prints "Cluster config files missing -- nothing to delete" (exit 0) and orphans the VMs / holds the starting IP.

How configs go missing with VMs still up (historical): Day-2 **Clean** while installed removed agent/install-config but left VMs; then Delete could not find them.

**Primary fix (done 2026-11-04):** Refuse `aba clean` / Day-2 Clean while `.install-complete` exists (`scripts/cluster-clean.sh`). Installed clusters must use `aba delete`. Delete then runs `make clean force=1`.

**This item (seatbelt, later):** In `vmw-delete.sh` / `kvm-delete.sh`, fall back to `cluster.conf` (`normalize-cluster-conf` + `vm_name()`) when agent/install-config are missing so delete still destroys VMs in half-cleaned dirs. Band-aid relative to the Clean gate; keep for defense-in-depth if needed.

**Workaround today:** Regenerate agent-config (`make agent-config.yaml`) then `aba delete`, or `govc`/`virsh` as last resort.

## #B86: Remove extract diagnostics from `download-catalog-index.sh` once stable

**Severity:** LOW — diagnostics only, no functional impact
**Status:** Planned (partially mitigated 2026-11-03)
**Added:** 2026-11-02
**Updated:** 2026-11-03

**Problem:** On podman 5.8.2 (E2E pools), `podman cp` can exit 0 while leaving operator
directory stubs under `/configs` with **no regular files** (no `catalog.json` /
`package.json`). That failed as "parser produced empty index". Bastion (5.4.0) does
not reproduce it.

**Mitigation (2026-11-03):** Prefer `podman unshare` + `mount` + `cp -a`; fall back to
`podman cp`. Validate with `find … -type f` (not just subdirs) and retry on empty.

**Proposed cleanup:** Once the mount path proves stable in E2E (no empty-index
flakes for a few weeks), remove `_dump_diagnostics()` and simplify the retry loop.

## #B87: Revisit `resolved_reg_vendor()` auto-resolution once OMR is GA

**Severity:** LOW — future planning
**Status:** Planned
**Added:** 2026-11-02

**Problem:** `resolved_reg_vendor()` in `scripts/include_all.sh` resolves `auto` to `quay` on x86_64/s390x/ppc64le and `docker` on aarch64. This needs revisiting when:

a) **OMR reaches GA** — should `auto` resolve to `omr` instead of `quay` on x86_64 (and potentially other architectures)? OMR may replace Quay as the default registry.
b) **OMR adds multi-arch support** — check which architectures OMR supports and update the case mapping accordingly.

Current vendor availability by architecture (verified 2026-11-02):
- quay (mirror-registry): x86_64, s390x, ppc64le (no aarch64)
- docker: x86_64, aarch64 only
- omr: x86_64 only (multi-arch planned)

**Proposed fix:** Update the `case` in `resolved_reg_vendor()` to reflect OMR's GA status and supported architectures. Also update the availability comment block above the function.

## #B88: Metadata conduit — use the mirror registry (or file transfer) as a shared channel between connected and disco hosts

**Severity:** LOW — enhancement idea
**Status:** Idea
**Added:** 2026-11-02 (expanded same day)

### Scope

This applies to the **partially-connected** use case: both the connected host and the disconnected bastion can reach the mirror registry, but cannot reach each other directly. The registry is the sole shared resource.

For the **fully air-gapped** use case (no shared mirror), the same protocol/data format applies but the transport is file-based (tar file on physical media) instead of registry push/pull. See "Two transports" below.

### Problem

In partially-connected mode, `aba sync` runs on the connected host and produces oc-mirror workspace output files (IDMS/ITMS manifests, catalog sources, update service config, mapping.txt, etc.). When `aba day2` later runs on the disconnected bastion, those workspace files are missing — they live on the connected host. Currently there is no automatic way to transfer them; `aba-transfer.tar` requires physical media.

### Core idea

After `mirror sync`, pack all metadata into an OCI image and push it to the mirror registry. The disco bastion pulls that image to get everything it needs for day2. No physical media, no file copying — the registry is the sole communication channel for ongoing operations.

### What to pack (connected → disco)

- **oc-mirror workspace artifacts:** IDMS/ITMS manifests, catalog sources, update service config, mapping.txt
- **ABA config metadata:** `ocp_version`, `ocp_channel`, `ocp_upgrade_to`, architecture, imageset-config checksum, timestamp
- **Transfer bundle data:** ISC files, CLI tarball list, upgrade metadata JSON — everything currently in `aba-transfer.tar`

After the initial setup (which may still use a physical bundle), ALL subsequent metadata flows through the registry. Physical `aba-transfer.tar` transfer becomes unnecessary.

### Image naming / tagging

**Version-tagged (preferred):**
```
<registry>/aba/metadata:4.21.40-fast
```
The disco side already knows its version + channel from `aba.conf` (configured during initial setup), so it can always construct the correct tag. Multiple versions coexist in the registry (useful during upgrades — both base and target metadata available).

A `latest` tag can additionally point to the newest for discovery/bootstrapping.

### Bidirectional: disco → connected (future)

The disco side pushes a companion image back:
```
<registry>/aba/disco-state:latest
```
Containing:
- Lowest OCP version still running across all clusters
- List of active cluster versions and their day2 status
- Which operators are deployed

The connected side pulls this before the next `sync` and gains:
- **Pruning intelligence** — knows which old release images are no longer needed by any cluster
- **Upgrade readiness** — whether all clusters have been day2'd to the latest mirrored content
- **Operator drift detection** — whether the disco side has operators the connected side isn't mirroring

Today there is no way for the connected side to know what the disco side still needs, so mirrored images accumulate forever. This closes that feedback loop.

### Flow sketch (partially connected)

```
Connected host                    Registry                     Disco bastion
─────────────────────────────────────────────────────────────────────────────
aba sync               ──push──►  aba/metadata:4.21.40-fast
                                                         ◄──pull──  aba day2
                                  aba/disco-state:latest  ◄──push──  (after day2)
aba sync (next)      ◄──pull──  aba/disco-state:latest
  → knows lowest ver
  → can prune old images
```

### Two transports, one protocol

The metadata payload (manifests, config, state) is identical regardless of transport:

| | Partially connected | Fully air-gapped |
|---|---|---|
| **Transport** | OCI image in mirror registry | Tar file on physical media |
| **Connected → disco** | `podman push aba/metadata:tag` | `cp aba-metadata.tar /media/` |
| **Disco → connected** | `podman push aba/disco-state:latest` | `cp aba-disco-state.tar /media/` |
| **Shared resource** | Mirror registry | Physical media / sneakernet |

Same data format, same directory layout inside the image/tar. Code reads from a local directory after extraction — doesn't care how it got there.

### Fallback

If the metadata image doesn't exist in the registry (first-time setup, older connected host, partially-connected mode not configured), day2 falls back to its current behavior — using whatever workspace files are available locally. Zero impact on existing users.

### Benefits

- **No physical media for ongoing syncs** — the registry handles all communication
- Enables image pruning on the connected side (via disco-state feedback)
- Self-configuring disco side for routine updates
- Atomic — metadata image is versioned alongside the mirrored content
- Same protocol works for both partially-connected and fully air-gapped topologies

## #B89: TUI startup performance — investigated, limited savings available

**Severity:** LOW — note for future reference
**Status:** Investigated (2026-11-02), no action needed
**Added:** 2026-11-02

**Investigated:** Whether TUI startup (`abatui2.sh`) can be made faster by reordering or deferring blocking operations.

**Findings:**

1. **Deferring `aba_inet_check_wait` (line ~326):** Cannot save meaningful time. `_detect_mode()` calls `aba_inet_check_wait_status` which also blocks (`run_once -w`). Moving the wait just shifts where the block happens — total wall-clock time is identical. The ~0.5s of code between the two wait points (printf, sleep 0.3, clear, function definitions) is not worth the risk.

2. **`install-rpms.sh external` (line ~174):** Runs synchronously every startup to check for missing RPMs. Could be cached with a marker file (skip on subsequent starts). Potential savings: 0.5–3s. Worth doing if startup time becomes a priority.

3. **`cli-download-all.sh --no-version` (line ~323):** Runs synchronously but starts background `run_once` tasks internally, so it returns quickly when tools are cached. Minimal savings from backgrounding.

4. **`sleep 0.3` (line ~333):** Cosmetic delay for "Ready." message. 0.3s — trivial.

5. **Operator basket grep loop (lines ~240–278):** N×M greps against `.index/` files. Usually fast (few operators). Could be a single awk pass but savings are negligible for typical use.

**Conclusion:** The main startup bottleneck is the internet connectivity check (~1–5s depending on network). This is inherently I/O-bound and already runs in background from the earliest possible point (line ~160). The only actionable item is #2 (RPM check caching) for ~0.5–3s savings.

---

## #B90: Day-2 / cluster picker UX — stale same-FQDN dirs and install-only validation

**Severity:** LOW–MEDIUM — rare for a single-bastion production user; common when bouncing between bastions/hosts with same cluster names during testing
**Status:** Planned (capture / remember)
**Added:** 2026-11-03

**Problem:** On bastion, Day-2 offered `ocp.example.com` from a local stub `ocp/` dir (TUI draft, empty `mac_prefix`, wrong topology). The real cluster was installed on disco with a full `cluster.conf`. Day-2 failed with `mac_prefix is required for platform=vmw`, and because verify runs before PLAN, the progress dialog silently fell back to “Choose execution mode”.

**Context:** Unlikely when a user runs one ABA instance on one bastion. Easy to hit when testing across connected + disconnected hosts that reuse short names (`ocp`, `sno`, …).

**Note:** ADR-018 (VM ownership / `.cluster-id`) is **orthogonal** — it protects VM check/delete on the hypervisor; it would not stop Day-2 from selecting a wrong/stale local cluster dir.

**Ideas to remember (by value even for single-bastion):**

1. **Relax day2 validation (HIGH value, single-bastion too)** — Day-2 / upgrade / status should not require install-only fields (`mac_prefix`, CPU/mem, …). An already-installed cluster path should not fail on empty VM-create config.
2. **Don’t silently fall back from progress dialog (HIGH value)** — If PLAN never arrives because verify/abort failed fast, surface that error immediately instead of waiting ~10s then showing the execution-mode chooser.
3. **Richer Day-2 picker labels (MEDIUM; more useful multi-host)** — Show type + provenance from `state.sh` (`cluster_type`, `installed_on`, `installed_from`). Flag or hide dirs with `.install-complete` but empty/missing `state.sh`.
4. **Reachability gate (MEDIUM)** — Prefer offering clusters whose API/kubeconfig answers; label unreachable/stale otherwise.
5. **Draft vs installed (MEDIUM)** — TUI draft persist should not leave a dir looking installed. Label `(draft)` and keep drafts out of Day-2 until real install state exists.

**Workaround:** Run Day-2 on the host that owns the real cluster dir (or copy that host’s `cluster.conf` / state). Don’t reuse a TUI draft dir that only shares the FQDN.

**Related:** ADR-018 (VM ownership tag); #B74 (cluster state cache for TUI); #B72 (interactive cluster checklist after sync/load).

---

## #B91: Silent long `curl --connect-timeout N --retry M` probes before first user message

**Severity:** MEDIUM — looks like a hang in TUI Live Output / CLI
**Status:** Planned
**Added:** 2026-11-03

**Problem:** Commands such as `aba startup` can sit for ~15–33s with only `Executing: …` (or after a brief line) before any wait/spinner message. Users perceive a hang.

**Root cause:** “Quick check if already up” probes use `curl --connect-timeout 10 --retry 2` (or higher retry counts) **before** printing “Waiting for…”. When the API is down, curl burns the full connect-timeout × retries with no output. Measured: `--connect-timeout 10 --retry 2` ≈ **33s** silence against an unreachable host.

**Known call sites to review:**

- `scripts/cluster-startup.sh` — API “quick check” before `Waiting for cluster API…` (`--connect-timeout 10 --retry 2`, two places); similar console curl
- `scripts/cluster-graceful-shutdown.sh` — `curl --connect-timeout 10 --retry 8` (potentially ~80s+ silent)
- Other cluster lifecycle paths (`aba ls`, status, day2 access probes) — audit for the same pattern: long silent connect before the first `aba_info` / `aba_wait_show`

**Proposed fix:**

1. Print intent **before** any connect that can block (`aba_info "Checking whether cluster API is already up…"` or go straight to `aba_wait_show`).
2. For “already up?” probes: single attempt, short timeout (e.g. `--connect-timeout 2 --max-time 3`, no multi-retry).
3. Retries belong inside `aba_wait_show` (visible spinner + elapsed/max), not in a silent pre-check curl.

**Related:** #B90 item 2 (don’t leave the user with silent waits).

---

## #B92: TUI creates `mirror.conf` via Make without `force=yes` → opens `vi`

**Severity:** HIGH — blocks DISCO/first-time TUI mirror install; automation hangs
**Status:** Done (fix 2026-11-04 — TUI `make … mirror.conf force=yes`; verify on next DISCO wipe run)
**Added:** 2026-11-04
**Updated:** 2026-11-04

**Problem:** On a fresh host (typical DISCO after bundle unpack — bundle **excludes**
`mirror/mirror.conf`), the TUI Install Mirror path can drop into an interactive
`$editor` (`vi` with stock `editor=vi` + `ask=true`) instead of only showing the TUI
Mirror Configuration dialog. Screen capture may still look like the “Install locally /
remote” menu while the process is actually blocked in `vi`, so keystrokes go into vim
and the wizard appears stuck.

**Root cause:** TUI ensures `mirror.conf` exists with bare Make:

```bash
make -sC "$ABA_ROOT/mirror" mirror.conf 2>/dev/null || true
```

Make defaults `force=no` → `create-mirror-conf.sh` → `edit_file` → with `ask=true` and
`editor=vi`, opens vi. The TUI then shows its own config menu afterward (double prompt).
CLI paths that set registry fields correctly use `force=yes` (e.g. `aba --vendor`,
`--reg-host`, …) and never open an editor. Bundle/`go.sh` often create conf via those
CLI flags, so interactive users who configure via CLI first may never see this; pure
TUI-first after wipe hits it.

**Call sites:**

- `tui/v2/tui-mirror.sh` — `_mirror_config_menu_loop` (missing conf)
- `tui/v2/tui-lib.sh` — settings / vendor path that creates conf

**Proposed fix:** Always create from TUI with skip-edit, matching CLI:

```bash
make -sC "$ABA_ROOT/mirror" mirror.conf force=yes
```

Do **not** change the user’s `editor=` / `ask=` defaults in `aba.conf`. TUI owns the
review UI after the file exists.

**Reproducer:** Wipe disco ABA state, unpack a full bundle (no `mirror.conf`), launch
TUI DISCO, proceed through Install Mirror → Install locally. With `ask=true` /
`editor=vi`, process becomes `vi mirror.conf` before the Mirror Configuration dialog.

**Seen:** 2026-11-04 `test-tui-disco-workflow.sh` gate stuck ~7m; harness Enter keys
went into vim; `:q!` unblocked → Mirror Configuration → install progress.

---

## #B93: Split heavy DISCO TUI workflow into resumable stage tests

**Severity:** LOW — test harness UX / iterate-on-fail only
**Status:** Planned (do **after** TUI ALL-WORKING / full green)
**Added:** 2026-11-04

**Problem:** `test-tui-disco-workflow.sh` is one mega-script (bundle → wipe →
transfer → registry/load → cluster). A failure late in the run makes it easy to
re-run from scratch and redo the expensive bundle (~30–60m) even when mirror+load
already succeeded. Conno is already staged (`cluster` → `day2` → `upgrade` →
`lifecycle`); disco is not.

**Current partial mitigation:** `TUI_BUNDLE_PATH` (reuse tar) and
`TUI_SKIP_SETUP=1` (skip wipe/transfer when `.bundle` + `mirror/.available`).
Works but is easy to forget and still one script.

**Proposed fix (after green):** Split into separate tests that share fixtures via
env/markers, e.g.:

1. `test-tui-disco-bundle.sh` — create/transfer/unpack (rare, expensive)
2. `test-tui-disco-load.sh` — registry install + load (medium)
3. `test-tui-disco-cluster.sh` — cluster wizard + install + verify (usual re-run)

Keep one ordered path in `test-tui-all` / overnight (1→2→3) for release. Does not
shorten a real install failure (~40m); only avoids redoing earlier stages.

---

## #B94: Drop “beta” label from primed workflow once stable

**Severity:** LOW — docs/UX hygiene (do not leave forever-beta)
**Status:** Planned (do **after** BM-simplify #B80 lands, e2e/func approve, ~few weeks soak)
**Added:** 2026-11-04

**Problem:** Primed (`bundle-primed` / `transfer-primed` / `deploy-primed`,
`aba bundle --primed`) is intentionally labeled **beta** so stamp/BM-simplify
changes can ship without migration/BC. That label must not linger after the
workflow is done and approved.

**Proposed fix:** When primed + BM path are stable and approved:

1. Remove “beta” from README (section title, callout, command table) and
   `others/help-{aba,bundle,transfer,deploy}.txt`.
2. Note the graduation in CHANGELOG (Unreleased → release notes).
3. Close this item; keep #B80 related history for context.

**Reminder:** Revisit ~few weeks after #B80 + release soak — do not forget.

---

## #B95: TUI ISC wait dialog — show accurate Generating vs Fetching status

**Severity:** LOW — UX clarity
**Status:** Planned
**Added:** 2026-11-05

**Problem:** While waiting for `aba:isconf:generate`, the TUI shows a static
hedge: "Generating imageset-config.yaml… (May need to wait for operator catalog
indexes to refresh)". The user cannot tell whether catalogs are still
downloading or ISC generation itself is running.

**Root cause:** `TUI2_MSG_ISC_GENERATING` / hard-coded upgrade-path copy is
fixed text. `make isconf` depends on `catalogs-download` + `catalogs-wait`, so
the wait is often catalog fetch — but the dialog never inspects that state.

**Proposed fix:** Pick the infobox from signals already used by
`download-catalogs-wait.sh` / `tui_ensure_catalogs_ready`:

1. `.index/*-operator-index-v${minor}` missing, **or** any
   `run_once -p -i "catalog:${minor}:…"` incomplete →
   `Fetching operator catalog indexes...\n\nPlease wait a short while.`
2. Catalogs ready, `aba:isconf:generate` still running →
   `Generating imageset-config.yaml...`
3. Optional: refresh the infobox when state transitions fetch → generate.

Wire through `tui_wait_isconf`, `mirror_payload_menu`, and the Prepare Upgrade
path; split `TUI2_MSG_ISC_GENERATING` into fetch vs generate strings.

## #B96: Exported cluster.conf values are applied to the next `aba cluster`

**Severity:** HIGH — silent overwrite of another cluster's topology
**Status:** Planned (TUI call sites closed in the working tree; Make still forwards the environment)
**Added:** 2026-11-06

**Problem:** After the TUI loads one cluster, the next `aba cluster` for a different
directory can write the first cluster's API VIP, starting IP, and node counts into
the second `cluster.conf`. The wizard screen still shows the values the user
entered. The install uses the file, so it never reaches the step the user expects
(in the bare-metal case, the MAC check). DNS then fails because the record points
at the second cluster's address while the file still expects the first cluster's.

**Root cause:** `normalize-cluster-conf` prints `export` lines. Sourcing it in a
long-lived shell (the TUI, or a user shell) exports every `cluster.conf` key.
GNU make imports those variables. The root `cluster:` recipe always passes them
to `setup-cluster.sh` (`api_vip=$(api_vip)`, `starting_ip=$(starting_ip)`,
`num_masters=$(num_masters)`, and the same for the other cluster fields).
`setup-cluster.sh` treats any non-empty value as a flag and writes it with
`replace-value-conf`. An explicit `--type` used to lose as well: the type was
applied only when `num_masters` was empty, so a leaked count blocked it.

**Already done (working tree, not a complete fix):**

- `cluster_delete`, cluster startup, and the SSH-key lookup no longer source
  `normalize-cluster-conf` in the TUI process. `cluster_display_name` was
  already a subshell.
- An explicit `type=` now sets `num_masters` and `num_workers` even when those
  variables were already in the environment.

**Proposed fix:** `aba cluster` must apply a cluster field only when that field
was passed on this invocation. Do not let an inherited export through Make count
as a flag. Audit every `source <(normalize-cluster-conf)` that runs in the same
shell as a later `aba` or `make`. Sourcing inside a subshell is safe.

**Workaround:** Run `aba cluster` from a shell that has not sourced a
`cluster.conf`. In the TUI, do not source `normalize-cluster-conf` in the
menu process.

**Reproducer:** Two cluster directories, A (SNO) and B (standard, its own API
VIP and starting IP). In one shell, `source <(cd B && normalize-cluster-conf)`,
then `aba cluster --name A --type sno --step install`. A's `cluster.conf` now
has B's API VIP, starting IP, and node counts. The install checks DNS against
B's API address.

---

## #B97: Bare-metal MAC ask says "placeholders gone" when the list must be complete

**Severity:** MEDIUM — TUI progress dialogs still show CLI next steps (MAC ask and boot ask)
**Status:** Done (2026-11-06 — TUI MAC and boot asks state the continue condition; the error line is the failure; CLI text unchanged)
**Added:** 2026-11-06
**Updated:** 2026-11-06

**Problem:** The fresh-placeholder ask in `scripts/bm-ask-edit.sh` says:

```
Placeholder MAC(s) xx:xx:xx:xx:xx:xx were just written.
Edit macs.conf or agent-config.yaml now, then Yes.
Yes: re-check. Continue only if the placeholders are gone.
```

That sentence is the CLI file-edit instruction, and the TUI progress dialog
shows the same words. The report above it can already say `PARTIAL` and
`WARN: too few` (one real MAC, two ports). A reader cannot tell whether Yes
continues when the placeholder token is deleted, or only when the missing
real MACs have been added.

**What Yes actually does:** After Yes, the script regenerates
`agent-config.yaml` when `macs.conf` should win, then stops if the placeholder
token is still in the YAML. A short `macs.conf` is padded back to placeholders
on that regenerate. Deleting `xx:xx:xx:xx:xx:xx` without adding the missing
real addresses does not continue. "Placeholders gone" is the check. The way
they stay gone is a complete list of real MACs. The sentence does not say that.

The No line is already split (CLI: re-run `aba install`; TUI: wizard, then
Retry). The Yes line is not.

**Error dialog repeats the remedy.** After No, the progress error dialog
uses the right TUI words (wizard, then Retry; buttons Dismiss, Retry, View
Output). The same sentence is shown twice. Seen on
`Install Cluster: standard.example.com: Error`:

```
Failed: Review/generate configs
ERROR: Aborted. Go back to the cluster install wizard and add the MACs
(preferred), then Retry. Or edit macs.conf or agent-config.yaml, then Retry.

Possible next steps:
  • Go back to the cluster install wizard and add the MACs (preferred), then Retry
```

`_bm_fix_text` prints that remedy for `aba_abort` (the ERROR line) and also
emits it as `NEXT` (Possible next steps). `_tp_show_error` displays both.
The ERROR line should say what failed (MAC list still short, or placeholders
still present). The remedy belongs once, under Possible next steps.

The ask shown just before this dialog is a different problem. It still tells
a TUI user to edit the files and to continue when the placeholders are gone,
and the No sentence is cut off (`add the MACs (`).

**Proposed fix:** Say the continue condition in the words the report already
uses: have the required count, and no placeholders. Keep one sentence for the
CLI (edit `macs.conf`, then Yes). When `ABA_PROGRESS_FIFO` is set, do not
reuse that CLI paragraph. Use the same TUI instructions as the error dialog:
the wizard is the preferred place to add the MACs, editing the files is the
alternative, and Yes re-checks only after the list is complete. Do not say
"placeholders are gone" as if that alone were enough. On the error dialog,
do not repeat that remedy in the ERROR line. Say the failure there, and
list the wizard / file-edit steps once under Possible next steps.

**Boot ask, same mistake:** `scripts/bm-ask-boot.sh` has no TUI branch. The
progress dialog shows the CLI paragraph, including "use another terminal" and:

```
Yes: servers are booting (or booted) — start monitoring installation.
No: stop this run only. Boot the servers, then re-run the SAME command:
    aba install
    (or continue later with: aba mon)
```

`aba write-usb` is in that same box. A TUI user has no command to re-run.
Yes and No are the buttons already on screen. No should say: stop this run,
boot the servers, then Retry (or come back and monitor). Keep `aba install`,
`aba mon`, and `aba write-usb` for the CLI only, via `aba_cmd` when
`ABA_PROGRESS_FIFO` is not set.

**Workaround:** Add every missing real MAC, then Yes. Removing only the
placeholder lines leaves the list short and the next check stops again.
On the boot ask, Yes means the servers are already booting. No only stops
this run.

---

## #B98: Offer the old run-mode menu before cluster install, until the progress dialog is trusted

**Severity:** LOW — temporary escape hatch, remove it once the progress dialog is the one we want
**Status:** Planned (after the bare-metal merge to `dev`)
**Added:** 2026-11-06

**Problem:** Cluster install skips `confirm_and_execute` and always uses the
new progress dialog. The older menu is still in the TUI for other actions.
It has three choices:

1. Run in Terminal (interactive) — real terminal, prompts stay
2. Run in Terminal (non-interactive) — same terminal, `--yes`
3. Run in TUI (non-interactive) — the old scrolling box, also `--yes`

That third choice is not the new progress dialog. Do not offer either
`--yes` choice on the install menu. `ask()` checks `ASK_OVERRIDE` (`aba -y`)
before `--always`, and both bare-metal gates are `ask -y --always`
(`bm-ask-edit.sh` MAC check, `bm-ask-boot.sh` boot ask). A terminal started
with `--yes` returns yes immediately. The questions never appear. Placeholders
then fail later in `_bm_stop_if_placeholders`, with no chance to edit. Real
MACs continue straight into monitoring, including the boot ask.

**Proposed fix:** After the user presses Install, and only until we trust the
progress dialog, show:

1. Progress dialog (default) — `_exec_with_progress`
2. Terminal, interactive — prompts stay, no `--yes`

Do not keep the old scrolling box on this menu, and do not add a
non-interactive terminal. The wizard still writes `cluster.conf` and
`macs.conf` first. This choice is only how the install command is shown.
Delete the menu when the progress-dialog asks are good enough (#B97).

---

## #B99: `aba_tip` for optional hints (post-load archive line)

**Severity:** LOW — UX
**Status:** Planned
**Added:** 2026-11-05

**Problem:** After `aba load`, the "archive files can be deleted" note is an
optional hint, but it shares `aba_info` (white) with real next steps. There is
no channel for "safe to ignore".

**Proposed fix:** Add `aba_tip` (cyan) and use it for that line in
`scripts/reg-load.sh` (`Tip: Archive files … can be deleted`). Do not use
`aba_warn` for it. Palette: red = stop (`aba_error` / `aba_abort`), yellow =
attention (`aba_warn`, already the default), white = progress (`aba_info`),
green = success, cyan = tip, magenta = debug.

---

## #B100: Audit ABA output colors and blank lines

**Severity:** LOW — UX
**Status:** Planned
**Added:** 2026-11-05

**Problem:** Color and spacing are inconsistent. Some non-failures still print
with `echo_red` (for example rpm-install and the passwordless-sudo note).
Many scripts emit extra blank lines that make the log look sparse or like a
pause.

**Proposed fix:**

1. Walk operational output and put each line on the palette in #B99. Red only
   when the command failed or will not continue. `aba_warn` is already yellow;
   replace leftover `echo_red` warnings.
2. Review blank `echo` lines. Keep one blank line before a new section or an
   error. Remove blanks that sit between two related lines.

---

## #B101: Accept `aba unstuck` as an alias of `aba unstick`

**Severity:** LOW — UX
**Status:** Planned
**Added:** 2026-11-05

**Problem:** `aba unstuck` (and `aba unstuck -y`) falls through to Make:
`No rule to make target 'unstuck'`. The recovery command was never a Make
target and was never named `unstuck`. It is `aba unstick`, dispatched in
`scripts/aba.sh` to `scripts/cluster-unstick.sh`. Grep of the cluster
`Makefile` and the `aba` wrapper finds nothing, which looks like the command
was removed.

**Proposed fix:** In `scripts/aba.sh`, treat `unstuck` as `unstick` before the
Make handoff. One line on stderr is enough if we want to say which name ran.
Do not add a Make target.

---

## #B102: Non-interactive `ask` should show the answer it took

**Severity:** LOW — UX (test logs and `ask=false`)
**Status:** Planned
**Added:** 2026-11-05

**Problem:** `aba refresh` with `ask=false` prints:

```
Delete the above virtual machine(s)? (y/n) [n]: [default: ask=false]
```

and then deletes the VMs. `[n]` is the interactive default (`ask -n`). `[default: ask=false]` only says prompts are off. It does not say the answer. `vmw-delete.sh` / `kvm-delete.sh` call `ask -n --auto-yes`, so automation proceeds (yes) while the line still looks like "default is no".

**Proposed fix:** In `ask()`, when not reading a tty, print the answer that was used:

- `--auto-yes` → `[auto-yes]`
- `--auto-no` → `[auto-no]`
- no auto flag → the interactive default, `[y]` or `[n]`

Drop `[default: ask=false]`. Same for `ASK_OVERRIDE` / `-y`. Interactive prompts stay `(y/n) [n]:` and wait. Showing the auto override in logs is fine; people running by hand do not hit this path.

---

## #B103: day2-osus progress leaves "Access cluster" In Progress across nested day2

**Severity:** LOW — TUI progress accuracy
**Status:** Planned
**Added:** 2026-11-05

**Problem:** The Day-2: day2-osus dialog shows two access rows at once:

- `Access cluster` — In Progress
- `Accessing cluster` — Succeeded

and the other OSUS rows (`Install OSUS operator`, `Deploy Update Service`, `Wait for cluster stable`) as No-op, while day2 rows continue below.

**Root cause:** A late `DONE` is honored. `DONE|id` sets that row to Succeeded on the next redraw, whatever status it had. The screenshot is from before that event. `scripts/day2-config-osus.sh` sends `START|osus_access` immediately, and `DONE|osus_access` only after the CatalogSource checks (~line 194). If OperatorHub is missing it calls `scripts/day2.sh` in between, which appends `Accessing cluster` and completes it. Until `DONE|osus_access` is written, `Access cluster` stays In Progress, and the dialog auto-marks the not-yet-started OSUS steps No-op. Those No-op rows return to In Progress when their own `START` arrives. The path that never flips is the direct-internet `exit 0` (`image_source` is not a mirror), which returns without `DONE|osus_access`.

**Proposed fix:** Do not `START|osus_access` until OSUS work actually begins (after any nested `day2.sh`). Send `DONE|osus_access` on the early-exit path before `exit 0`. Nested day2 should be the only plan on screen while it runs.

---

## #B104: Accept `~user/...` paths (not only `~/...`)

**Severity:** LOW — path UX
**Status:** Planned
**Added:** 2026-11-09

**Problem:** `_valid_abs_path` and related path handling accept absolute paths and
`~/...` (current user home) but reject `~otheruser/...` (e.g. `~steve/.ssh/id_rsa`).
Users who paste another account's home-relative path get a validation error even
when the path is otherwise well-formed.

**Root cause:** The validator regex is effectively `^(/|~(/|$))…` — tilde is only
allowed as `~` or `~/…`, not `~username/…`. Expansion helpers similarly map only
`~/` → `$HOME`.

**Proposed fix:** Extend `_valid_abs_path` (and any expand helper used for
`data_dir` / `reg_ssh_key` / similar) to accept `~[A-Za-z0-9._-]+(/…)?`, and expand
via `getent passwd` (or equivalent) to that user's home. Keep rejecting bare
relative paths and paths with spaces/metacharacters. Add func coverage for
`~user/…` accept and unknown-user reject/expand failure.

**Workaround:** Use an absolute path (`/home/user/...`) or `~/...` for the
current user.

---

## #B105: Accept hyphen-form MAC addresses (`00-50-…`) on input

**Severity:** LOW — paste UX for bare-metal tools
**Status:** Planned
**Added:** 2026-11-09

**Problem:** `_valid_mac` / `_MAC_ADDR_RE` accept only colon form (`00:50:56:…`).
Hyphen form (`00-50-56-…`), common when pasting from Windows / some BMC UIs, is
rejected — paste friction for BM installs.

**Root cause:** Validators and extractors are colon-only regexes.

**Proposed fix:** On input, normalize `-` → `:` (canonical store/agent-config
form stays colon). Update `_valid_mac`, `_MAC_ADDR_RE` / `macs_list_from_*`,
and any `mac_prefix` checks. Keep placeholders (`xx:xx:…`) invalid. Func tests
for hyphen accept → colon canonicalize, and reject mixed junk.

**Workaround:** Replace hyphens with colons before paste/save.

---

## #B106: Normalize leading zeros on all integer CLI/TUI inputs (incl. `--host-prefix`)

**Severity:** LOW — input consistency
**Status:** Planned
**Added:** 2026-11-09

**Problem:** Most integer fields (VLAN, workers, CPU, memory, disk) and IPv4/CIDR
paths run through `normalize_uint` / `normalize_ipv4` so `08` → `8`. `--host-prefix`
still uses a raw `0-32` grep and **rejects** `08` instead of normalizing. Incomplete
coverage, not intentional.

**Root cause:** `--host-prefix` (and any similar leftover int flags) never got the
shared `normalize_uint` + range-check pattern.

**Proposed fix:** Audit every integer CLI flag and TUI numeric field; route all
through `normalize_uint` (then range-check). At minimum fix `--host-prefix`.
Extend `test-normalize-ipv4.sh` / `test-input-validation-all.sh` (or a small CLI
spot test) so `08` is accepted and stored as `8` for every int path.

**Workaround:** Omit leading zeros (`--host-prefix 8`).

---

## #B107: Remove dead `validate_domain` / `validate_ntp_servers` (DRY)

**Severity:** LOW — code hygiene / DRY
**Status:** Planned
**Added:** 2026-11-09

**Problem:** Live TUI/CLI domain and NTP paths use `_valid_domain` /
`_normalize_ip_or_host_list` (and friends). Legacy `validate_domain` and
`validate_ntp_servers` in `include_all.sh` are stricter (e.g. reject `_` in
domains), unused by product code, and only exercised by func tests under a
misleading “TUI” label — duplicate validators (DRY smell).

**Root cause:** Older TUI-oriented helpers were never deleted after `_valid_*`
became the hot path. `validate_ip` / `validate_cidr` / `validate_ip_list` are
still referenced and must stay.

**Proposed fix:** Delete `validate_domain` and `validate_ntp_servers`. Point
`test-input-validation-all.sh` NTP/domain cases at the live helpers (e.g.
`_valid_domain`, `_normalize_ip_or_host_list` via sourcing tui-lib or a thin
shared helper in `include_all.sh`). Do **not** keep both or “alias” unless a
compat shim is required for an external caller (none known).

**Workaround:** None needed — dead code; behavior users see is already `_valid_*`.

**Note:** Not done in-tree yet — not zero-risk (scripts + test retarget; NTP live
helper currently lives in `tui-lib.sh`). Track here until a focused cleanup PR.

---

## #B108: Non-contiguous node IPs in `starting_ip`

**Severity:** MEDIUM
**Status:** Done (v1.4.7, [#52](https://github.com/sjbylo/aba/pull/52))
**Added:** 2026-11-09
**Updated:** 2026-11-23

**Problem:** `starting_ip` is a single address. ABA then takes the next addresses in order, always `+1`, masters first and workers after them. A 3-master, 3-worker cluster with `starting_ip=10.0.0.10` is forced to use `10.0.0.10` through `10.0.0.15`. There is no way to skip an address already in use, or to place workers on a different prefix from the masters.

**Root cause:** `generate_ip_array` starts at `starting_ip` and emits `num_masters + num_workers` consecutive addresses. Agent config assigns that list in order: masters from the start, workers after them. The same `start + n` span is what preflight, VIP overlap, and `cluster.conf` checks use. The first address is the rendezvous IP.

**Proposed fix:** Keep a single address meaning what it means today. Also accept a list in the same field. A comma means the value is the full set of node addresses, in the same order: masters first, then workers. The expanded list must have one address per node.

Two ways to write the list:

```
starting_ip=10.0.0.10,10.0.0.11,10.0.0.12,10.0.0.50,10.0.0.51,10.0.0.52
```

or the short form, where a bare last octet keeps the prefix of the last full address:

```
starting_ip=10.0.0.10,11,12,10.0.0.50,51,52
```

Both resolve to:

```
10.0.0.10, 10.0.0.11, 10.0.0.12, 10.0.0.50, 10.0.0.51, 10.0.0.52
```

A new full address changes the prefix for the octets that follow:

```
starting_ip=10.0.0.10,11,12,10.0.1.60,61,62,63
```

resolves to:

```
10.0.0.10, 10.0.0.11, 10.0.0.12, 10.0.1.60, 10.0.1.61, 10.0.1.62, 10.0.1.63
```

One function, `expand_starting_ips <spec> <count>`, does this:

- No comma: return `count` contiguous addresses from that IP (`+1` each time), as today.
- Commas: split on commas, ignore spaces, and expand each item.
  - A full address is used as itself and becomes the current prefix.
  - A bare octet (`0`–`255`) is attached to that prefix. `51` after `10.0.0.50` is `10.0.0.51`.
  - The first item must be a full address.
  - The result length must equal `count`.

The first address is still the rendezvous IP. `--starting-ip` accepts the same string. Agent config, preflight, and the VIP overlap check use the expanded list. Each address must be inside `machine_network`, must not be the network or broadcast address, and must not be a duplicate, the gateway, or a VIP. A list that crosses from `10.0.0.x` to `10.0.1.x` is valid only when `machine_network` covers both.

**Workaround:** Use a contiguous block, or edit the generated agent config by hand. Those edits are kept until `cluster.conf` changes.

---

## #B109: Show a 2-3 line agent-config summary on MAC and edit asks

**Severity:** MEDIUM
**Status:** Partial — the review ask prints the compact summary on the CLI and in the progress dialog. The wizard that first collects MAC addresses does not.
**Added:** 2026-11-09

**Problem:** Asks about MAC addresses, and asks that invite an edit of `agent-config.yaml`, name the path and then stop. The user cannot tell which cluster file the question is about without opening it. The bare-metal review ask in `scripts/bm-ask-edit.sh` prints the MAC report and `agent-config.yaml: <path>`, then "Are the MAC addresses correct?" (or the placeholder "have all required MACs been added?" question). The same gap is on the ask that collects MAC addresses, and on any prompt that says the user may edit that file.

**Root cause:** `scripts/agent-config-summary.sh` already prints the compact summary (cluster and role, rendezvous IP, node IPs, gateway, NIC, DNS, NTP) and is not called from these asks. `macs_report` only covers the MAC list.

**Proposed fix:** When `agent-config.yaml` exists, print that compact summary (two or three lines) immediately before the question. Cover:

- Entering MAC addresses
- Confirming the MAC addresses are correct, including the placeholder re-check
- Any ask that offers an edit of `agent-config.yaml`

Skip the summary when the file does not exist yet. Keep MACs in the existing MAC report so the summary does not repeat them. CLI and the progress dialog show the same lines. Do not shell out to an example script that may sit in a cluster directory.

**Workaround:** Open `agent-config.yaml` before answering Yes.

---

## #B110: Power off bare-metal nodes through the BMC

**Severity:** HIGH
**Status:** Done ([#53](https://github.com/sjbylo/aba/pull/53))
**Added:** 2026-11-12
**Updated:** 2026-11-23

**Problem:** `aba stop` and `aba kill` abort on a bare-metal cluster. After a failed or partial install the nodes stay on, still answering on the node IPs and VIPs, so the next install's preflight reports `IP conflict`. `aba shutdown` cannot help: it needs a working API. The user has to power each server off in the BMC UI. ([#49](https://github.com/sjbylo/aba/issues/49), @mateuszslugocki)

**Root cause:** `stop` and `kill` call `_ensure_vm_platform_ready`, and the `platform=bm` branch aborts. Boot already has a Redfish session and `POST /redfish/v1/Systems/{id}/Actions/ComputerSystem.Reset`, but `bmc_power_reset` only sends `On` and `ForceRestart`.

**Proposed fix:** Keep the existing Reset call. Add one function beside `bmc_power_reset` that POSTs `ResetType` `GracefulShutdown` (`aba stop`) or `ForceOff` (`aba kill` / `aba poweroff`). If the power state is already `Off`, return success. If `GracefulShutdown` comes back HTTP 400, send `ForceOff`. Poll `PowerState` until `Off` (same 120s / 2s loop as the existing power-on wait) so the addresses are free before the command returns.

A short script walks `bmc_host_list`, logs in, reads the first System id, calls that function, and logs out. It does not eject media or change the boot override. On `platform=bm`, `stop` and `kill` call that script instead of `_ensure_vm_platform_ready`. No `bmc.conf` hosts: abort and say to power the servers off in the BMC UI. `aba shutdown` stays the cluster-API shutdown.

**Workaround:** Power the servers off in the BMC UI, then rerun the install once the IPs stop answering.

---

## #B111: Point OMR at the official mirror-registry image

**Severity:** MEDIUM
**Status:** Done
**Added:** 2026-11-12
**Updated:** 2026-11-24

**Problem:** The `omr` vendor pulled `quay.io/sjbylo/quay-mirror:dev`. That tag is an unofficial build. Red Hat published the same product as a GA image on 2026-11-11 (`registry.redhat.io/openshift/mirror-registry-rhel9`, advisory RHBA-2026:99105).

**Root cause:** `_OMR_IMAGE` in `scripts/include_all.sh` and `OMR_IMAGE` in `templates/Makefile.mirror` both default to the quay.io development image. `podman pull` in the Makefile does not pass a pull-secret file, which that public image did not need.

**Implemented:** `_OMR_IMAGE` and `OMR_IMAGE` now default to `registry.redhat.io/openshift/mirror-registry-rhel9:v3.0`. The tag is the one published for this release, not the immovable `3.0.0` digest tag. Pull and save are unchanged: `podman pull`, then `podman save` to `omr-image.tgz`, then copy `/mirror-registry` out of the image. The binary from that image reports `mirror-registry 3.0.0` and still accepts the flags the omr install path already passes (`-data-dir`, `-hostname`, `-port`, `-init-user`, `-init-password-stdin`, `-image-archive`, `-auto-approve`, `-purge`). `podman pull` uses the same registry.redhat.io login already used for catalog images. The image is also published on the Red Hat catalog: https://catalog.redhat.com/en/software/containers/openshift/mirror-registry-rhel9/6a6a281d9b745f0cf84bfeac#get-this-image. `mirror_registry_url` is still the Quay 2.0.13 pin (#B121).

**Workaround:** None. The default is the official image.

---

## #B112: Upgrade the installed Quay mirror registry and renew its cert

**Severity:** MEDIUM
**Status:** Planned
**Added:** 2026-11-12

**Problem:** ABA installs and uninstalls the Quay mirror registry, and has no upgrade. A registry left in place after the cluster install stays on the old mirror-registry release. Install also omits `--sslCert`, so mirror-registry makes its own cert (about a year) and nothing renews it. ([#47](https://github.com/sjbylo/aba/issues/47), @mateuszslugocki)

**Root cause:** `aba upgrade` always runs `cluster-upgrade.sh`. Quay install in `scripts/reg-install-quay.sh` calls `./mirror-registry install` and never `upgrade`. The upgrade subcommand already accepts the same hostname and root flags as install, plus `--sslCert` and `--sslKey`.

**Proposed fix:**

1. In the mirror directory, `aba -d mirror upgrade` runs a registry upgrade. A cluster directory still runs the cluster upgrade. This command is the only entry point, on the connected host and on the disconnected host. `aba save`, `aba load`, `aba transfer-primed`, and `deploy-primed` do not refresh the installer and do not upgrade the registry.
2. Only when that registry is already installed. Dispatch by vendor. `existing` stops with a short reason, because ABA did not install it.
   - `quay`: `./mirror-registry upgrade` and a renewed leaf cert (steps 3–5). This is the only vendor with that subcommand.
   - `omr`: the upgrade is a second `install` with a newer `-image-archive`. When `auth/admin-password` exists, install already keeps the data. The Go CLI has no `upgrade` subcommand and no `--sslCert`.
   - `docker`: load the newer `registry` image (tarball or `docker.io/library/registry`), remove the container, and start it again with the same data, cert, and htpasswd volumes. The cert is already 10 years.
3. Re-extract the vendor file in `mirror/` (`mirror-registry-*.tar.gz`, `docker-reg-image.tgz`, or `omr-image.tgz`). Skip `ensure_quay_registry` and `run_once`: those stop after the first extract, so a newer tarball would be ignored. Then run `./mirror-registry upgrade -v --quayHostname $reg_hostport $reg_root_opts --sslCert <leaf> --sslKey <key>` from that extract. Reuse the localhost SSH setup install already requires.
   - Connected host: this command refreshes the vendor file, then upgrades. `aba save` leaves an existing file in place, so this is the request that fetches a newer one.
   - Disconnected host: this command uses the file already in `mirror/`. If it is missing, stop and tell the user to copy it from the connected host, then run the command again.
4. Issue a new server certificate from the existing Quay CA under `quay-rootCA`, and pass that leaf and key. Do not replace the CA, so clusters that already trust `rootCA.pem` keep working. If that CA itself is near expiry, stop and say so. When the registry is remote, sign the leaf on that host: the CA key is there, not on the bastion.
5. A remote registry gets the same file by scp, then the upgrade runs over SSH, the same way remote install does. Do not treat "registry answers on /v2/" as success. Install uses that probe to skip, which would leave the old release in place.
6. After a successful upgrade, store and trust the CA the same way install does, then check that the registry still answers.
7. Air-gapped move is a copy the user asks for, then the same command on the disconnected host. The vendor file can ride in `aba-transfer.tar` the way updated CLI tarballs already do, and only when the user is making that transfer. `aba load` unpacks it into `mirror/` and stops. The user then runs `aba -d mirror upgrade` on the disconnected side. No Quay tarball on aarch64. `existing` stays a stop. The extracted `image-archive.tar` and friends stay out of the tar; the compressed vendor file is what travels.

**Workaround:** Put the new tarball in `mirror/`, extract it, source `~/.aba/mirror/<name>/state.sh`, and run `./mirror-registry upgrade -v --quayHostname $reg_host:$reg_port $reg_root_opts`. Renew the cert by passing `--sslCert` and `--sslKey` on that command.

---

## #B113: Pin oc-mirror to the pub/cgw 2.0 release

**Severity:** MEDIUM
**Status:** Done
**Added:** 2026-11-12
**Updated:** 2026-12-04
**Findings:** `ai/oc-mirror-2.0-findings.md`

**Problem:** `oc-mirror` is still taken from the OpenShift client channel pin `stable-4.22` (`oc-mirror.tar.gz` and `oc-mirror.rhel9.tar.gz`). The binary ABA should ship is the oc-mirror 2.0 release at `https://mirror.openshift.com/pub/cgw/oc-mirror/2.0/`. A move to that URL was implemented and then taken back out. The 21 Oct 2026 tarball (`2.0.0-202610201601`) cannot archive a multi-arch index that contains BuildKit attestation manifests, and filtering those images to one architecture rewrites the index so the load fails. The fix is [oc-mirror pull request 1657](https://github.com/openshift/oc-mirror/pull/1657) (OCPBUGS-136456). It is not in the published tarball.

**Root cause:** `cli/Makefile` sets `oc_mirror_pin = stable-4.22`. The pub/cgw directory uses different filenames (`oc-mirror-rhel8-linux-$(ARCH).tar.gz` and `oc-mirror-rhel9-linux-$(ARCH).tar.gz`), and oc-mirror 2.0 rejects a user `registries.d` file that repeats a registry the packaged files already define under another name. Those two are solvable. The blocker is the published binary: it drops attestation manifests out of the cache and then fails packing the tar, and the only shape that makes the tar succeed on that binary rewrites the manifest list. Details, the build of pull request 1657, and the bastion test are in the findings note.

**Proposed fix:** Wait for a published 2.0 tarball that contains the attestation-archive fix. Then set `oc_mirror_pin = 2.0` and `oc_mirror_base_url = https://mirror.openshift.com/pub/cgw/oc-mirror/$(oc_mirror_pin)`. Do not use floating `latest`. Download both RHEL flavors for this CPU arch and install the one that matches the host. Replace an already-installed oc-mirror that is not that build, and reset the download and install records so a finished 4.22 install does not count. `registries.d` is already split: the Red Hat namespaces are files of the same names oc-mirror 2.0 ships, not keys inside `aba-sigstore.yaml`. Do not add per-image `platforms` to hide attestations. Sparse-manifest architecture pinning is #B122 and waits for oc-mirror 2.0.1.

**Resolution (2026-12-04):** The published `2.0/` tarball is oc-mirror v2.1.0 (commit `9937c916`). It archives and loads the multus attestation index. `cli/Makefile` sets `oc_mirror_pin = 2.0`.

**Workaround:** Stay on the `stable-4.22` client tarballs.

---

## #B114: Find installed VMs from state.sh, not from cluster.conf and agent-config.yaml

**Severity:** MEDIUM
**Status:** Planned
**Added:** 2026-11-13

**Problem:** After a cluster is installed, `aba start`, `aba stop`, `aba ls`, `aba create`, and `aba delete` still need `install-config.yaml` and `agent-config.yaml` in the cluster directory to name the VMs. `cluster.conf` is still required to enter those commands at all. Those files are the inputs that were consumed to build the VMs. Editing them, regenerating them, or removing them makes ABA look up the wrong guests, or report that there is nothing to delete while the VMs are still running. #B85 suggested falling back to `cluster.conf` for delete. That is still the next-install input, not the record of what was installed.

**Root cause:** `vmw-exists.sh`, `kvm-exists.sh`, `vmw-delete.sh`, and `kvm-delete.sh` call `cluster-config.sh` unless `CLUSTER_NAME` is already set. `cluster-config.sh` reads `install-config.yaml` for the cluster name and `agent-config.yaml` for `hosts[].hostname` (`CP_NAMES`, `WORKER_NAMES`). `vm_name` then builds the guest name from those. `_ensure_vm_platform_ready` in `scripts/aba.sh` already takes the installed platform from `state.sh`, then still warns if `agent-config.yaml` is missing. Commands such as `startup` and `delete` also refuse to run when `cluster.conf` is absent, unless a backup copy can be restored.

`externalize_cluster_state` already writes `cluster_name`, `base_domain`, `cluster_type`, `platform`, `cp_names`, and `worker_names` into `~/.aba/clusters/<name>.<domain>/state.sh`. The name fields stay empty. The writer uses lowercase `cp_names` and `worker_names`, and nothing sets those. `monitor-install.sh` has the real lists in `CP_NAMES` and `WORKER_NAMES` at the moment it calls `externalize_cluster_state`. Hostnames cannot be rebuilt from `cluster_name` and replica counts alone, because `master_prefix` and `worker_prefix` in `cluster.conf` are editable. SNO is the exception: the single guest name is the cluster name.

**Proposed fix:** When the cluster is installed, VM lookup reads `state.sh`. At externalize time, store the hostnames that were actually installed (`CP_NAMES` and `WORKER_NAMES`, or the hostnames in the `agent-config.yaml` just consumed). Backfill older state dirs from `backup/agent-config.yaml`, which is already copied there. `vm_exists_any`, start, stop, ls, and delete use `cluster_name`, `cp_names`, `worker_names`, and `cluster_type` from that file. `cluster.conf` stays the input for the next install. A later edit must not change which guests an installed cluster's power and delete commands target. `vmware.conf` and `kvm.conf` stay as they are: they are how ABA reaches the hypervisor, not which guests belong to the cluster. Once `clusterstate` points at `state.sh`, `startup` and `delete` should not need `cluster.conf` in the working directory. #B85's `cluster.conf` fallback is the wrong source for an installed cluster.

Once that record exists, removing `agent-config.yaml` and `install-config.yaml` from the cluster directory is plausible. They have been consumed: the installer already used them, and `externalize_cluster_state` already copies both into `~/.aba/clusters/<name>.<domain>/backup/`. Day-2 power, list, and delete do not need the working copies. The next install regenerates both from `cluster.conf`. Leaving the consumed files in place under their Make input names is what lets a later edit or a timestamp change steer VM lookup and rebuild the ISO from a file that no longer matches the running guests. If an outright delete is too sharp, rename them so they are no longer `agent-config.yaml` and `install-config.yaml` (the backup names already kept under `backup/` are enough). `cluster.conf` stays. It is the editable input, not a consumed output.

**Workaround:** Keep the generated `install-config.yaml` and `agent-config.yaml` that match the running VMs. If they were removed, regenerate them with the same name and prefixes, then retry. Last resort is `govc` or `virsh` with the guest names.

---

## #B115: Move progress-plan wording into the script that owns the work

**Severity:** LOW
**Status:** Planned
**Added:** 2026-11-13

**Problem:** Most `PLAN` lines are written in `scripts/progress-plan.sh`. Save and Day-2 already own theirs: `reg-save.sh plan` and `day2.sh plan` print the lines and exit before the script sources anything, and `progress-plan.sh` sends them. The other workflows should follow that, so the script that runs the work owns the wording.

**Root cause:** The dialog waits about 10 seconds for the first `PLAN`, then falls back to the old full output. Make therefore calls `progress-plan.sh` before the slow prerequisites (registry extract, ISO build, VM boot). The wording and that early send ended up in the same file. The send has to stay early. The words do not.

**Proposed fix:** Keep `progress-plan.sh` as the sender, at the same Makefile target or entry-point call, with the same lines in the same order. Move a list only when it is one contiguous block. Put a `plan` section at the top of the owning script, before `source`, and exit. `bash script plan` must print only `PLAN` lines.

- `reg-sync.sh`, `reg-load.sh`, `reg-uninstall.sh`, `reg-stop.sh`, `reg-start.sh`
- `day2-config-ntp.sh`, `day2-config-osus.sh`, `day2-config-virt.sh`
- `cluster-graceful-shutdown.sh`, `cluster-startup.sh`

Leave these assembled in `progress-plan.sh`:

- Install exits early when `.available` exists, and sends `START|reg_prep` between the first row and the rest. The dialog starts drawing on the first row, so that order stays.
- Bundle and upgrade insert Save or Day-2 in the middle of their own rows. Those inserted lists already live in `reg-save.sh` and `day2.sh`.
- Cluster install is the Make chain. No one script generates the config, builds the ISO, boots the nodes, and monitors. `monitor-install.sh` owns only the last row. Turn the `PLAN` line now inside that script into a `plan` section, and have both the install plan and `aba mon` ask for it.

Prove the dialog sees the same events: capture `progress-plan.sh` output for each workflow before and after. `test/func/test-progress-events.sh` checks the text, the count, and the order. A `plan` guard below the first `source` is the hazard: `progress-plan.sh` forwards every stdout line, and `cluster-upgrade.sh` and `cluster-graceful-shutdown.sh` treat arguments as the real command.

**Workaround:** None. The dialog already shows these steps.

---

## #B116: OKD: same day2-virt command, separate virt image set

**Severity:** MEDIUM
**Status:** Planned
**Added:** 2026-11-17
**Updated:** 2026-11-17

**Problem:** `aba day2-virt` is rejected when `distribution=okd`. An OKD cluster that installs `community-kubevirt-hyperconverged` can publish that operator with `aba day2`, but nothing retargets its guest-disk imports at the mirror. On a disconnected cluster those imports still point at `quay.io` and fail. The current virt image set also lists `registry.redhat.io` RHEL guest images, and mirroring those needs an entitled Red Hat pull secret. A release-only OKD install does not have one.

**Root cause:** `scripts/day2-config-virt.sh` requires the `HyperConverged` object `kubevirt-hyperconverged` in `openshift-cnv` and rewrites that object's boot sources. The rows are three `quay.io/containerdisks` images (`centos-stream:10`, `centos-stream:9`, `fedora:latest`) plus `registry.redhat.io` RHEL 9, 10, and 11 image streams. `templates/image-set-virt` is only the guest disks (RHEL 9, RHEL 10, and the three container disks). The Red Hat operators are a different file, `templates/operator-set-virt`. `dist_stop_unsupported` rejects `day2-virt` for OKD before the script runs. `upgrade`, `upgrade-mon`, and `day2-osus` stay rejected.

**Proposed fix:** Keep the command `aba day2-virt` for OpenShift and OKD. Stop passing `day2-virt` to `dist_stop_unsupported`. Keep one script. Do not test the distribution inside it. The distribution file supplies the operator name to tell the user to install, the `HyperConverged` namespace and name, and the boot-source rows. The script already treats an `imagestream` row differently from a `url` row.

OpenShift answers stay what the script has today: operator `kubevirt-hyperconverged`, object `kubevirt-hyperconverged` in `openshift-cnv`, the three container disks, and the RHEL image streams. OKD answers: operator `community-kubevirt-hyperconverged`, and only the three container-disk rows. No `registry.redhat.io` rows, so the RHEL image-stream half does not run. A RHEL guest disk can boot on the community operator, but OKD does not mirror those disks because of the pull secret.

Keep two image-set files, because the disk lists differ:

- `templates/image-set-virt-ocp` keeps the current `templates/image-set-virt` contents, including the two RHEL disks.
- `templates/image-set-virt-okd` lists only the three `quay.io/containerdisks` images.

The command stays `aba image set add virt`. Do not add `virt-ocp` or `virt-okd` as names the user types. `distribution` in `aba.conf` already says which file `virt` is. Missing or `ocp` uses the OpenShift file. `okd` uses the OKD file. `scripts/image-sets.sh` names a set from the filename suffix and globs `templates/image-set-*`, so those two files must not appear as their own sets. The distribution file selects the file for `virt`.

`aba day2` still only publishes the catalog. `aba day2-virt` still does not install the operator. `templates/operator-set-virt` stays the Red Hat operator list. OKD selects `community-kubevirt-hyperconverged` with `--ops`. On a connected cluster the script already exits and leaves the public imports alone. That stays true for both.

Before writing the OKD answers, confirm the community operator's `HyperConverged` name and namespace. If they are not `openshift-cnv` / `kubevirt-hyperconverged`, the current script would patch the wrong object.

**Workaround:** On a connected OKD cluster, install `community-kubevirt-hyperconverged` and let it import the container disks from `quay.io`. A fully disconnected cluster has no workaround until `aba day2-virt` accepts OKD.

---

## #B117: OKD: install the community virt operator after day2

**Severity:** MEDIUM
**Status:** Planned
**Added:** 2026-11-18
**Updated:** 2026-11-18

**Problem:** The OKD air-gap path stops once `community-kubevirt-hyperconverged` is listed in the catalog. `aba day2` applies the mirrored CatalogSource. The OKD end-to-end suite then checks `oc get packagemanifests` for that name. A package manifest means OperatorHub can offer the operator. It does not mean the operator is installed. Nothing creates the namespace, OperatorGroup, or Subscription, and nothing waits for the CSV to reach Succeeded.

**Root cause:** `scripts/day2.sh` installs CatalogSources and the related mirror resources. It does not create a Subscription. The ACM suite is the existing pattern for the missing step: day2 first, then `oc apply` of a subscription, then a poll until the CSV is Succeeded. The OKD suite has only the catalog half of that. #B116 still assumes the operator is already installed before `aba day2-virt` retargets guest-disk imports. This item is that install. It does not create the HyperConverged operand.

**Proposed fix:** After day2 on the OKD air-gap cluster, install `community-kubevirt-hyperconverged` from the CatalogSource day2 applied. Read the channel and the suggested install namespace from the package manifest before writing the objects. Apply the namespace, OperatorGroup, and Subscription, then wait until the CSV is Succeeded. Extend the OKD suite to assert that CSV, after the existing package-manifest check. Leave `aba day2` as catalog publication. Leave the HyperConverged object and the boot-source rows to #B116.

**Workaround:** After `aba day2`, install `community-kubevirt-hyperconverged` from OperatorHub, or apply a Subscription to the community CatalogSource by hand.

---

## #B118: Reject a `reg_path` that ends with `/`

**Severity:** LOW
**Status:** Done
**Added:** 2026-11-19
**Updated:** 2026-11-20

**Problem:** `aba -d mirror sync` on a bundle host failed inside oc-mirror before any image was copied: `parse reference "bundle.example.com:8449/ocp4/": invalid reference format`. The registry was up. The destination string is not a valid image reference because it ends with `/`.

**Root cause:** `scripts/reg-sync.sh` builds `docker://$reg_host:$reg_port$reg_path` and adds nothing after `reg_path`. On that host `mirror.conf` had `reg_path=/ocp4/`. `_valid_abs_path` treats a trailing slash as a directory, so `verify-mirror-conf` accepts it and oc-mirror is the first thing that rejects it. The same string is passed by `scripts/reg-load.sh`.

**Proposed fix:** One check, `_valid_reg_path`, rejects a final `/`. `verify-mirror-conf` and `--reg-path` abort through `_reg_path_abort_if_slash`. The TUI image-path field uses `_valid_reg_path` and asks again. Do not strip the slash. Leave a path that does not end with `/` unchanged.

**Workaround:** Edit `reg_path` in `mirror.conf` and remove the final `/`, then run sync again.

---

## #B119: Ask to power on bare-metal nodes via the BMC at aba startup

**Severity:** MEDIUM
**Status:** Done
**Added:** 2026-11-20
**Updated:** 2026-11-22

**Problem:** `aba startup` on a bare-metal cluster asks the operator to turn the servers on by hand, then waits for the API. It does that even when `bmc.conf` lists BMC hosts that ABA can already reach. After #B110, `aba stop` and `aba kill` can power those servers off. Startup cannot power them back on.

**Root cause:** `scripts/cluster-startup.sh` has one bare-metal branch. When the API is down it calls `ask -y --always` with the manual "power the servers on yourself" text. The virtual branch calls `aba start`. Nothing in startup looks at `bmc.conf`. The boot helper `bmc_power_reset` is the wrong call here: a machine that is already `On` gets `ForceRestart`.

**Proposed fix:** Three cases, only when startup finds the API down. If the API is already up, do not ask and do not send a Reset.

- BMC: `platform=bm` and `bmc.conf` has at least one `bmc_host_*` entry. Ask "Power on bare-metal nodes via BMC?" with Yes as the default (`ask -y`). Yes powers each listed host on, then the existing API wait runs. The action posts `ResetType On` only when `PowerState` is `Off`. `On` and `PoweringOn` are left alone, then wait until `PowerState` is `On` (same 120s / 2s poll as boot). Do not call `bmc_power_reset`. Do not insert media or set a boot override. No exits non-zero and sends nothing. `aba -y` answers yes and powers the servers on. `ask=false` uses the Yes default and powers them on without a question.
- Bare metal without a BMC: no `bmc_host_*` entries. Keep the current manual prompt and the current wait. No code change on this path.
- Virtual (`vmw` or `kvm`): keep `aba start`. No BMC question.

One question only. A No to the BMC question does not also show the manual prompt. The progress dialog shows the same question text as the CLI.

**Workaround:** Power the servers on in the BMC UI, then run `aba startup` and answer Yes to the manual prompt.

---

## #B120: Bare-metal power-off bugs to fix before merging the BMC stop/kill change

**Severity:** HIGH
**Status:** Done
**Added:** 2026-11-20
**Updated:** 2026-11-22

**Problem:** Pull request 53 ([#53](https://github.com/sjbylo/aba/pull/53), #B110) makes `aba stop` and `aba kill` power off every host in `bmc.conf`. One bug is worth fixing before that merges. If you answer no to the power-off prompt, `scripts/bm-poweroff.sh` exits 0. The servers stay on, and the command looks successful. They keep answering on the node IPs and VIPs. A following install that runs preflight cannot start: `preflight-check.sh` counts each answering address as an IP conflict and aborts. The exit 0 hides that the addresses were not freed. A retry in the same directory can still continue, because `.preflight-done` is already stamped and that check does not run again. `aba --verify conf` also skips it.

**Root cause:** The prompt is `ask "Power off ..." || exit 0`. A no from `ask` is a failure of that command, and the script turns that failure into exit 0. Delete already exits 1 when the operator declines. This prompt does the opposite.

**Proposed fix:** Fix the exit code before merge. A no sends no Reset and exits non-zero. The same rule is already written into #B119 for the startup power-on question.

Two smaller faults in the same change, same script and `bmc_power_off`:

- A 401 during the power-off wait logs in again and calls `bmc_power_off` a second time. The comment says that sends no second Reset. That is true only when the machine is already `Off` or `PoweringOff`. If the session died while `PowerState` was still `On`, the retry posts the Reset again. The test covers the already-off case only.
- One failed power-state read ends the 120 second wait. A 401 is retried once by the script. Any other error, after Redfish's own three tries, fails that node even if time is left. The same poll is used for power-on. A BMC often drops the connection while it is shutting down, so a stop can fail and then suggest `aba kill` for a machine that is already going down.

`aba stop --wait` does nothing on bare metal. The wait is always that 120 second poll, and the help text still shows `--wait`. Leave that out of the pre-merge fix unless the help line is cheap to correct.

**Workaround:** Until the exit code is fixed, do not answer no and then trust the exit code. Answer no only when nothing will run next, or skip the prompt with the servers already off.

---

## #B121: Revisit the Quay 2.0.13 pin once OMR v3 is the installer we use

**Severity:** LOW
**Status:** Planned
**Added:** 2026-11-24

**Problem:** `https://mirror.openshift.com/pub/cgw/mirror-registry/latest` now publishes mirror-registry 3.0.0. That binary is the OMR installer. It rejects the Ansible flags the Quay install and uninstall scripts still pass (`-v`, `--quayHostname`, `--quayRoot`, `--quayStorage`, `--sqliteStorage`, `--autoApprove`). ABA pins the Quay download to 2.0.13 so those commands keep working. The pin is a stopgap. It leaves two installer CLIs in the tree, and a cache check that exists only because `latest` moved.

**Root cause:** `templates/Makefile.mirror` sets `mirror_registry_url` to `.../mirror-registry/2.0.13`. `scripts/quay-tarball-pin.sh` deletes a cached tarball when its checksum is not that pin, and only when `mirror.conf` says `reg_vendor=quay`. The Makefile target then clears `mirror:reg:download:quay` and `mirror:reg:install`, because Make and `run_once` both keep a file that is already present. `ensure_quay_registry` and `start_all_registry_downloads` call that target before the Quay download. `docker` and `omr` files are left alone. The OMR path already speaks the 3.0 flags.

**Proposed fix:** After OMR v3 is the installer ABA actually uses (#B39, #B111, and the `auto` choice in #B87), delete this stopgap and simplify the Quay path.

- Drop the 2.0.13 URL pin and `scripts/quay-tarball-pin.sh`.
- Stop resetting those two `run_once` ids just to replace a stale tarball.
- Point the Quay install, uninstall, and remote install at the 3.0 CLI, or fold that vendor into `omr`, so one installer remains.
- Keep a cached 3.0 tarball when it is the release we intend to run. Do not keep a second copy of the old Ansible flags "just in case."

**Workaround:** None. The pin is the current fix. Do not float `mirror_registry_url` back to `latest` until this item is done.

---

## #B122: Pin mirrored images to one architecture (oc-mirror 2.0.1)

**Severity:** MEDIUM
**Status:** Planned
**Added:** 2026-11-24

**Problem:** oc-mirror 2.0.1 can mirror only the CPU architectures named in the ImageSetConfiguration (sparse manifests). A mirror then stores one architecture for the release, operators, additional images, and Helm charts, instead of every member of a multi-arch index. That cuts disk use and copy time. ABA does not ask for that yet. `templates/imageset-config.yaml.j2` sets `platform.architectures` only for a release digest, and for a channel only when the host is not amd64. Operators and additional images are not pinned. Disk estimates in `catalogs/sizes/` were measured while oc-mirror stored every Linux architecture (`scripts/estimate-isc-size.sh`), so they will be too high once the mirror is pinned.

**Root cause:** The oc-mirror ABA ships is the pub/cgw 2.0 tarball, which is v2.1.0 (#B113). Do not add per-image `platforms` to hide attestations. Sparse filtering is this item, and it is not implemented. The size files (`catalogs/sizes/*-v4.22-amd64.blobs` and `catalogs/sizes/additional-images`) count blobs from that unfiltered mirror.

**Proposed fix:** After ABA runs oc-mirror 2.0.1 (#B113), write the target architecture into the ImageSetConfiguration so the mirror keeps only that architecture for the release, operators, additional images, and Helm charts. Do not reuse the 2.0.0 per-image `platforms` workaround.

Then re-download the main operators with that pin and replace the size data `estimate-isc-size.sh` reads. The current rows are the multi-arch totals. Until they are measured again, mirror disk estimates stay large. Start with the operators already listed in `catalogs/sizes/` for 4.22 amd64 (redhat, certified, community) and `additional-images`. #B18 (packages that have no row, and 5.x) stays separate.

**Workaround:** None until 2.0.1 is the oc-mirror ABA runs. Estimates keep assuming every architecture.

---

## #B123: Show version-cache curl errors only on the CLI terminal

**Severity:** LOW
**Status:** Planned
**Added:** 2026-11-26

**Problem:** When OpenShift or OKD version data is cached to disk and `curl` fails, the user never sees curl's own error (`curl: (6) …`, `curl: (28) …`). The CLI abort says the version fetch failed and then prints the `run_once` error log, which does not contain that line.

**Root cause:** `_fetch_cached` in `scripts/include_all.sh` runs `curl -f -s`. `-s` hides both the progress meter and curl's error. The helper is documented as never printing errors; on failure it only calls `aba_debug`. A stale cache file still counts as success. The fetch is started by `aba_version_fetch_start` through background `run_once`, whose stderr is the task `log.err`, so `[ -t 2 ]` is false even while the `aba` prompt is on screen. `try_cmd -q` records `[ABA] Failed after N attempts: curl` in that log, without curl's reason. Some callers also redirect stderr to `/dev/null`.

**Proposed fix:** Show curl's error only when the CLI terminal can be written. When stdout is a tty, `aba` duplicates it onto `ABA_TTY_FD` and exports that fd. The background fetch inherits it. In `_fetch_cached`, if `ABA_TTY_FD` is a terminal, run curl with `-sS` and send its stderr to that fd, including when a stale cache is kept. Otherwise keep `-s` and stay quiet. Do not key off `[ -t 2 ]`: that fd is the task log, not the terminal. The TUI has a terminal and does not set `ABA_TTY_FD`, so the dialog, tests, and pipes stay quiet.

**Workaround:** `DEBUG_ABA=1` logs `fetch failed: <url>` and still omits curl's reason. Run the same URL with curl by hand to see it.

---

## #B124: Measure `aba` startup and make the slow part faster

**Severity:** LOW
**Status:** Planned
**Added:** 2026-11-27

**Problem:** `aba` does a lot of work before the command the user asked for. There is no measurement of that CLI startup path, so a change that is supposed to make it faster cannot be checked, and a change that makes it slower is easy to miss.

**Root cause:** Every `aba` runs `install -q` first. On a connected host that runs `scripts/install-rpms.sh`, which sources `scripts/include_all.sh`. `aba.sh` then sources `include_all.sh` again. That file is large. Loading it rewrites `~/.aba/ssh.conf` and can start a background version fetch. #B89 timed the TUI (`abatui2.sh`) on 2026-11-02 and found the connectivity wait and the RPM check. It did not time the CLI, and the startup path has grown since then.

**Proposed fix:** Time a command that does no mirror or cluster work, such as `aba -h`, and record each stage: `install -q`, the RPM check, sourcing `include_all.sh`, writing `ssh.conf`, and the version fetch. Keep that breakdown. Speed up the stage that dominates. #B89 already names one candidate: cache the RPM check so later starts skip `dnf`. Do not change behavior until the numbers say which stage is worth it.

**Workaround:** None. The cost is paid on every `aba`.

---

## #B125: Put scripts, templates, and cli under /opt/aba

**Severity:** LOW
**Status:** Planned
**Added:** 2026-11-29

**Problem:** The ABA checkout is both the program and the working directory. `scripts/`, `templates/`, and `cli/` sit next to `mirror/`, cluster directories, and the config files. That mixes the program with the work, and every script has to find the program tree from whatever directory it was started in.

**Root cause:** Repo files are read from `$ABA_ROOT`, and `$ABA_ROOT` is the checkout. The checkout is also where `aba mirror` and `aba cluster` create their directories.

**Proposed fix:** Install `scripts/`, `templates/`, and `cli/` under a prefix such as `/opt/aba`. Scripts read the program from that prefix. The working directory keeps `aba.conf`, `vmware.conf`, `kvm.conf`, mirrors, and clusters. `scripts/init.sh` already sources `$PREFIX/scripts/include_all.sh` with `PREFIX=/opt/aba` for one installed layout. This item is the layout for the whole program, not that one line.

**Workaround:** None. The three directories stay in the checkout.

---

## #B126: Replace direct iptables calls for CentOS Stream 10

**Severity:** LOW
**Status:** Planned
**Added:** 2026-11-30

**Problem:** CentOS Stream 10 deprecates iptables in favor of nftables. A normal ABA registry install does not need a change: it opens the port with `firewall-cmd`, and firewalld already writes nftables. A host that no longer has the `iptables` command will fail the fallback path, the KVM masquerade rule, and the tests that insert rules with iptables.

**Root cause:** `reg_open_firewall` and `reg_close_firewall` in `scripts/reg-common.sh` try firewalld first, then run `iptables -I` / `iptables -D` when firewalld is not installed. The live check already reads the nft table `inet firewalld` before it looks at iptables. Direct iptables also remains in `tools/setup-kvm-host.sh` (NAT masquerade), the LinuxONE steps in `README.md`, the Docker install hint in `scripts/reg-install-docker.sh`, and a few e2e suites that insert and delete iptables rules.

**Proposed fix:** Keep `firewall-cmd` as the way ABA opens a port. When firewalld is not installed, add and remove the port with `nft` instead of `iptables`. Move the KVM masquerade rule and the LinuxONE and Docker hints to nft. Update the e2e suites that currently drive iptables.

**Workaround:** Install firewalld, or keep the iptables compatibility package, so the current commands still run.

---

## #B127: Pass `run_once -O` from callers that write a file

**Severity:** MEDIUM
**Status:** Planned
**Added:** 2026-12-03

**Problem:** `run_once` treats a zero exit as done even after the file that task wrote has been deleted. The next caller skips the work, then fails because the file is gone.

**Root cause:** The `-O` check is in the working copy of `scripts/include_all.sh`. A successful task is run again when a recorded output path is missing. A call with no `-O`, and no stored path, still trusts the exit file alone, which is what every caller does today. `test/func/test-run-once-output-path.sh` covers the engine and is not in `test/func/run-all-tests.sh`. Neither the engine change nor that test is committed.

**Proposed fix:** Land the engine change and add the func test to the unit list. Then pass `-O` from each caller that writes a file, on the start and on a later peek or wait for the same id. A path stored once is honored by a later wait that omits `-O`, so the producing call has to pass it while the task is still successful. Start with the download and install tasks: `oc`, `openshift-install`, `oc-mirror`, the catalog indexes, and the Quay tarball. Leave callers that only record success unchanged. Mirror sync, save, and load need their own pass, because a missing archive should re-run only that task.

**Workaround:** Delete that task's directory under `~/.aba/runner`, or run `run_once -r` for its id, so the task runs again.

---

## #B128: Hidden `aba reset` flag that deletes every mirror and cluster first

**Severity:** LOW
**Status:** Planned
**Added:** 2026-12-03

**Problem:** `aba reset --force` returns the checkout to an unpacked state and leaves registries running and cluster VMs in place. Wiping a lab checkout means repeating `aba -d <mirror> uninstall --delete-data` and `aba -d <cluster> delete --force` by hand, then resetting. Doing the reset first deletes the files those commands need.

**Root cause:** Top-level `reset` is a file wipe. Its Makefile comment says it does not uninstall the mirror. Mirror `reset`, when `.available` is present, only prints that the registry is still running. `~/.aba/` is kept on purpose. `--force` only skips the confirmation.

**Proposed fix:** Add a hidden flag, `--delete-absolutely-everything`, on `aba reset`. Do not mention it in `aba --help` or the README. `aba reset --force` stays the file wipe it is today unless this flag is also present. When it is present, and only then:

1. Print the directory names, even when `-y` was passed.
2. For each immediate child whose Makefile is a mirror: `aba -y -d <dir> uninstall --delete-data`.
3. For each immediate child that has `cluster.conf`: `aba -y -d <dir> delete --force`.
4. Stop on the first failure. Do not continue into reset.
5. Run the existing `aba reset --force`.

Scope is this checkout. Do not search the hypervisor for VMs that have no directory here, and do not remove `~/.aba`. If `agent-config.yaml` is missing, `aba delete` reports nothing to delete and `--force` still removes the directory (#B85, #B114). Treat that as a failure and stop, so the VM is not orphaned and the config needed to retry is still there. Test suites keep deleting the names they own. This flag is for a person standing on a host who wants that checkout empty, including any long-lived cluster directory in the same tree.

**Workaround:** Uninstall each mirror with `--delete-data`, delete each cluster with `--force`, and only then run `aba reset --force`.

---

## #B129: Check the upgrade path before writing `ocp_upgrade_to`

**Severity:** MEDIUM
**Status:** Done
**Added:** 2026-12-04
**Done:** 2026-12-04

**Problem:** `aba -d mirror --upgrade-to <version> save` writes `ocp_upgrade_to` into `mirror/mirror.conf` and then rejects the version. A target that exists but has no path from the current release (for example 4.22.22 to 5.0.9 on fast) still leaves the mirror in upgrade mode. The failed run also waits on operator catalogs for that target minor (`All operator catalogs ready for … 4.22 5.0`) before `save` aborts with `No upgrade path`. The next `save` or `sync` fails the same way until the value is cleared. The value is in `mirror.conf`. `aba.conf` is not the file that changed.

**Root cause:** The `--upgrade-to` handler in `scripts/aba.sh` resolves the version and calls `replace-value-conf` as soon as the version string is valid. `verify_upgrade_path_exists` runs later, from `scripts/reg-save.sh` and `scripts/reg-sync.sh`, after Make has already started. `_catalog_versions_to_mirror` includes the upgrade minor once `mirror.conf` contains it, so `scripts/download-catalogs-wait.sh` fetches that minor before the path check.

**Proposed fix:** In the `--upgrade-to` handler, after the target version is resolved, call `verify_upgrade_path_exists` with the mirror's current `ocp_version` and channel. Write `ocp_upgrade_to` only when that returns 0. On return 1 or 2, abort with the messages `reg-save.sh` already prints and do not call `replace-value-conf`. Clearing with an empty value or `none` stays as it is. Leave the check in `reg-save.sh` and `reg-sync.sh` so a value that is already in the file still fails the command.

**Workaround:** `aba -d mirror --upgrade-to ''`

**Reproducer:** From a mirror whose `ocp_version` is 4.22.22 and whose channel is fast: `aba -d mirror --upgrade-to 5.0.9 save`. The command prints `Added value ocp_upgrade_to=5.0.9` and then `No upgrade path from 4.22.22 to 5.0.9 in channel fast-5.0`. `mirror/mirror.conf` still contains `ocp_upgrade_to=5.0.9`.

---

## #B130: `--upgrade-to` should create `mirror.conf` instead of aborting

**Severity:** MEDIUM
**Status:** Done
**Added:** 2026-12-04
**Done:** 2026-12-04

**Problem:** `aba -d mirror --upgrade-to <version> save` aborts with `No mirror.conf found` when `mirror/mirror.conf` has not been created yet. The user has to produce that file before a save that only pulls images to disk. `save` does not install a registry. `sync` and `load` do, because their Make targets depend on `install`.

**Root cause:** The `--upgrade-to` handler in `scripts/aba.sh` exits when `$WORK_DIR/mirror.conf` is missing, then writes `ocp_upgrade_to` with `replace-value-conf`. The other mirror flags (`--reg-host`, `--reg-path`, `--reg-vendor`, and the rest) run `make -sC $WORK_DIR mirror.conf force=yes` first, which renders the file from `aba.conf` and skips the editor. A checkout ships `mirror/Makefile` and does not ship `mirror.conf`. `verify-mirror-conf` already returns success when the file is absent, and the `save` target does not depend on `install` or on `mirror.conf`. The ImageSet is built from `aba.conf`, with `mirror.conf` optional (`$(wildcard mirror.conf)`). The upgrade target has to live in `mirror.conf`, so this one flag demands the file and refuses to create it.

**Proposed fix:** When `WORK_DIR` is a mirror directory and `mirror.conf` is missing, create it with `make -sC "$WORK_DIR" mirror.conf force=yes`, then write `ocp_upgrade_to`. Do not require `.available` or `aba -d mirror install`. Apply #B129 in the same handler: check the upgrade path after the file exists and before the write. Leave `sync` and `load` depending on `install`.

**Workaround:** `make -sC mirror mirror.conf force=yes`, then run the `--upgrade-to` command again. That writes the config file only. It does not install a registry.

**Reproducer:** In a checkout whose `mirror/` directory has no `mirror.conf`: `aba -d mirror --upgrade-to 5.0.1 save`. The command aborts with `No mirror.conf found` before `save` starts.

---

## #B131: day2 applies oc-mirror manifests that still name the registry they were synced to

**Severity:** MEDIUM
**Status:** Planned
**Added:** 2026-12-08

**Problem:** After a data-directory transfer, or any move that changes the registry hostname or port, `aba day2` applies the IDMS, ITMS, CatalogSource, and UpdateService files from `mirror/data/working-dir/cluster-resources/` as oc-mirror wrote them. Those files name the host and port from the sync. The cluster is then told to pull from that old address, while the blobs are served at the address in the current `mirror.conf`. The repository path (for example `ocp4/openshift4`) is the name stored in the registry and has to stay.

**Root cause:** oc-mirror writes the destination `reg_host:reg_port` into `mirrors:`, `spec.image`, `graphDataImage`, and `releases`. `scripts/day2.sh` applies those files with `oc apply` and does not compare them to `mirror.conf`. Release-signature ConfigMaps do not carry the registry address. `source:` lines name the upstream registry (quay.io, registry.redhat.io) and must be left alone. Shipping the files inside the mirror (#B88) delivers them to another host. It does not change the address written into them.

**Proposed fix:** Before `day2` applies those manifests, rewrite only the mirror authority (`host:port`) to `reg_host` and `reg_port` from the mirror `day2` is using. Leave the repository path, every `source:` value, and the signature ConfigMaps unchanged. Rewrite a temporary copy, apply that, and write the same text back so the next `day2` matches. One host:port appears in a normal oc-mirror set. If a file names two different mirror authorities, abort instead of guessing. A func test can start from a fixture whose mirrors say `registry.example.com:8443` and whose `mirror.conf` says `registry.other.example.com:9443`, and assert that `source:` and the signature file are untouched.

**Workaround:** Edit the mirror `host:port` in the IDMS, ITMS, CatalogSource, and UpdateService files so it matches `mirror.conf`. Do not edit `source:` lines or the signature files. Keep `reg_path` equal to the path used when the images were synced.

**Reproducer:** Sync to `registry.example.com:8443` with `reg_path=/ocp4/openshift4`. Copy the data directory and `cluster-resources/` to a host whose `mirror.conf` uses another hostname or port and the same `reg_path`. Run `aba day2`. The applied ImageDigestMirrorSet and CatalogSource still contain `registry.example.com:8443`.

---

## #B132: Cluster network stays in cluster.conf; aba.conf keeps the host default

**Severity:** LOW
**Status:** Decision
**Label:** dogfood
**Added:** 2026-12-09

**Problem:** On a bastion with two NICs, `aba setup dns --bastion-ip <lab-address>` stores that address as `dns_servers`, then writes the mirror A record as the address on the other NIC. The cluster records (`api` and `*.apps`) use the addresses in that cluster's `cluster.conf`. It looks as if the TUI forgot to update `aba.conf`: the install network was written only into `<cluster>/cluster.conf`, and `aba.conf` still has the network and gateway auto-detected from the host (the NIC that owns the default route).

**Root cause:** The TUI writes `machine_network` and `next_hop_address` into the cluster directory's `cluster.conf`. It does not copy those values back into `aba.conf`. `aba.conf` keeps the host auto-detect. `scripts/infra-dns.sh add-mirror` does not read `--bastion-ip` or `cluster.conf`. It calls `_pick_install_iface`, which prefers the interface that reaches `next_hop_address` in `aba.conf`, then an address inside `machine_network` there, then the default-route interface. `--bastion-ip` is written only to `dns_servers`.

**Proposed fix:** No change. This split is correct. `aba.conf` is the host default. Each `cluster.conf` is that cluster's network. Do not make the TUI write the cluster network into `aba.conf`. Do not "fix" the mirror A record by copying `cluster.conf` over `aba.conf`.

**Workaround:** Before `aba setup dns`, set `machine_network` and `next_hop_address` in `aba.conf` to the network the nodes use, when the mirror name should resolve to that NIC. Otherwise edit the mirror address in the dnsmasq snippet after setup. `dns_servers` can stay on the address passed to `--bastion-ip`.

---

## #B133: Say when the mirror name and `--bastion-ip` are on different CIDRs

**Severity:** MEDIUM
**Status:** Planned
**Label:** dogfood
**Added:** 2026-12-09

**Problem:** On a bastion with two NICs, `aba setup dns --bastion-ip <lab-address>` prints that address as `dns_servers`, then prints the mirror hostname pointing at the other NIC. Both lines look like success. The lab address is on the network the nodes use (for example `198.51.100.10/20`). The mirror address is on the NIC that owns the default route (for example `192.0.2.22/24`, gateway `192.0.2.1`). Cluster `api` and `*.apps` records use `<cluster>/cluster.conf` and can be on the lab CIDR at the same time. Nothing in the output says these three addresses were chosen from three different places, so the mirror name is the one that looks wrong only after reading the dnsmasq file.

**Root cause:** See #B132. The file split is correct and stays: `aba.conf` keeps the host auto-detect (`machine_network` and `next_hop_address` on the default-route CIDR), and the TUI writes the install network only into that cluster's `cluster.conf`. `add-mirror` then follows `aba.conf` through `_pick_install_iface` and writes that NIC's address. `--bastion-ip` is stored only as `dns_servers`. The command never compares the two, so a CIDR mix-up is silent.

**Proposed fix:** Do not change where the values are stored, and do not copy `cluster.conf` into `aba.conf` (#B132). When `aba setup dns` writes the mirror record, and that address is not the `--bastion-ip` just stored (or is outside that address's prefix), print one warning before the success line:

- `dns_servers` and which flag or detection set it
- the mirror name, the address, the interface, and the `aba.conf` field that selected it (`next_hop_address` or `machine_network`)
- that `<cluster>/cluster.conf` is not read for this record

Ask before writing the mirror record when the two addresses differ, unless `-y` was passed. With `-y`, still print the warning. Same warning if `add-mirror` runs later from the mirror install and `dns_servers` is already on another CIDR.

**Workaround:** The #B132 workaround. After setup, compare `dns_servers` in `aba.conf` with the address in the mirror dnsmasq snippet.

**Reproducer:** Host with `198.51.100.10/20` on one NIC and `192.0.2.22/24` on the NIC whose gateway is the default route. `aba.conf` has `machine_network=192.0.2.0/24` and `next_hop_address=192.0.2.1`. A cluster directory has a different `machine_network` in its own `cluster.conf`. Mirror is already installed. Run `aba setup dns --bastion-ip 198.51.100.10`. `dns_servers` becomes `198.51.100.10`. The mirror snippet maps the registry hostname to `192.0.2.22`.

---

## #B134: Warn when cluster DNS is not this bastion's auto-DNS

**Severity:** MEDIUM
**Status:** Planned
**Label:** dogfood
**Added:** 2026-12-09

**Problem:** After `aba setup dns`, this bastion is the DNS server that holds the cluster and mirror records. In the TUI network dialog the DNS field was filled with a different resolver (an upstream server on another network). The dialog accepts any IP list. The cluster is then installed using that other resolver, so the nodes never see the `api`, `*.apps`, and mirror names dnsmasq is serving on this host.

**Root cause:** `tui/v2/tui-cluster.sh` asks for comma-separated DNS IPs and checks only that they are IP addresses. It does not look at the auto-DNS marker `/etc/dnsmasq.d/aba-upstream.conf`. The address the nodes should use is the bastion address stored in `aba.conf` as `dns_servers` by `tools/setup-dns.sh`. A value typed from another lab is stored into `<cluster>/cluster.conf` with no comparison.

**Proposed fix:** When the marker exists, compare the DNS list the user is about to save with `dns_servers` from `aba.conf`. If any address differs, warn in the TUI before the value is kept: this host is the auto-DNS server, the entered address is not it, and cluster nodes will not see the names ABA adds here. Offer the `aba.conf` address as the one to use, and still allow the other address if the user confirms. Do the same check on the CLI when `dns_servers` is written to `cluster.conf`. Do not warn when the marker is absent. Do not change #B132 or #B133: this check is only "is the cluster using this bastion's dnsmasq?"

**Alternative:** When the marker exists, do not ask. Set the cluster `dns_servers` to the auto-DNS address in `aba.conf` and refuse a different value in the TUI and on the CLI until auto-DNS is removed. The field is shown, not edited. This avoids the wrong-resolver install entirely. It is stricter than the warning: a cluster on this bastion cannot be pointed at any other DNS while dnsmasq is the one serving `api`, apps, and the mirror names. The warning leaves an override. The lock does not.

**Alternative — fix detection:** `get_dns_servers` reads the host resolver (the NIC's DNS, then `resolv.conf`). After `aba setup dns` that resolver is either the upstream forwarder or `127.0.0.1`. Nodes cannot use the bastion's loopback, and the upstream server does not have the `api`, apps, and mirror names. When the marker exists, detection should return the bastion address `setup-dns.sh` stored, and skip the host resolver. `scripts/create-cluster-conf.sh` only fills `dns_servers` when the field is empty, so this changes the default, not a value already saved. It does not stop the TUI from accepting a different address afterwards. On the run that motivated this item, `aba setup dns` had already written the bastion address into `aba.conf`, and the dialog was then given another resolver. Detection was not the step that went wrong. Use this so an empty field cannot be filled with the upstream or with `127.0.0.1`. Use the warning or the lock so a typed address cannot replace it. The three ideas are not exclusive.

**Workaround:** In the TUI DNS field, enter the bastion address that `aba setup dns` wrote to `dns_servers` in `aba.conf`, not an upstream resolver from another network.

**Reproducer:** Run `aba setup dns` so `/etc/dnsmasq.d/aba-upstream.conf` exists and `aba.conf` has `dns_servers=198.51.100.10`. In the TUI cluster network dialog, set DNS servers to `203.0.113.8`. The dialog accepts it. `<cluster>/cluster.conf` gets `dns_servers=203.0.113.8`. No warning mentions auto-DNS.

---

## #B135: day2 applies ClusterCatalog when the cluster has the CRD

**Severity:** MEDIUM
**Status:** Planned
**Added:** 2026-12-13

**Problem:** After a mirror that includes operators, oc-mirror v2.1.0 writes two catalog objects. `aba day2` applies the CatalogSource (`working-dir/cluster-resources/cs-*.yaml`). It does not apply the ClusterCatalog (`cc-*.yaml`). On OpenShift 5, OLM v1 reads ClusterCatalog. That path does not see the mirrored catalog until someone applies the file by hand. OperatorHub still uses the CatalogSource.

**Root cause:** `scripts/day2.sh` selects `cs-*-index*yaml` only. oc-mirror's `generateCatalogResources` always writes both files when operators are mirrored, including for a 4.x catalog. The ClusterCatalog is `olm.operatorframework.io/v1`, kind `ClusterCatalog`, with `spec.source.type: Image` and `spec.source.image.ref` set to the mirrored catalog. A 4.x cluster does not have that CRD unless catalogd is installed. The yaml file on disk is not proof the cluster can accept it.

**Proposed fix:** After the CatalogSource step, if the cluster has the CRD (`oc explain clustercatalog.olm.operatorframework.io` succeeds), `oc apply` each `working-dir/cluster-resources/cc-*.yaml`. If the CRD is missing, skip the files and do not warn. Keep applying CatalogSources. Do not fail day2 because a `cc-*.yaml` exists on a cluster that has no CRD.

**Workaround:** On a cluster that has the CRD, apply the file yourself: `oc apply -f mirror/data/working-dir/cluster-resources/cc-redhat-operator-index-v5-0.yaml`.

