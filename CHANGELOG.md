## [Unreleased](https://github.com/sjbylo/aba/compare/v1.5.2...HEAD)

---

## [1.5.2](https://github.com/sjbylo/aba/releases/tag/v1.5.2) - 2027-01-02

An upgrade waits for the nodes to settle, a patch update proceeds when Upgradeable=False, and a failed VMware create is retried.


### Changed

- **Save, sync, and load show the estimated size before they start** — The confirm and the command line show it when free space is comfortable. A direct or proxy install shows the release download size. A Quay installer download shows the tarball size. After a failure, the dialog names the command to run next. After save, sync, load, or a finished install, it names the next command.
- **Quay installs use mirror-registry 2.0.14** — The download stays pinned. `latest` is still 3.0.0, the OMR installer, which rejects `--quayHostname`.
- **`aba upgrade` leaves custom day-2 manifests for later** — Mirror configuration still runs. Files in `day2-custom-manifests/` are applied by `aba day2` after the upgrade. Before the upgrade starts, MachineConfigPools must be updated. A degraded pool, or an interrupted wait, stops the upgrade. `--force` skips the wait. `--skip-day2` skips day-2 and that wait. Contributed by [Mateusz Slugocki](https://github.com/mateuszslugocki) (@mateuszslugocki) in [#65](https://github.com/sjbylo/aba/pull/65).
- **A `.wait` line is split on whitespace and passed to `oc wait`** — Quotes stay literal. Empty lines and `#` comments are skipped. A whitespace-only line fails the gate. A last line with no newline does not run. A failed gate stops day-2. Contributed by [Mateusz Slugocki](https://github.com/mateuszslugocki) (@mateuszslugocki) in [#63](https://github.com/sjbylo/aba/pull/63).
- **An install bundle records its title** — `README.txt` and the build log show the long name, such as `OpenShift + OCP Virtualization + ODF`. The directory name stays short (`virt`).

### Fixed

- **`aba install` of OMR stops on RHEL 8 before the download and before DNS** — The host that will run the installer is checked. RHEL 9 and RHEL 10 continue. `aba save` and `aba bundle` still download the image, so a RHEL 8 host can build a bundle for a host that runs it on RHEL 9 or 10. On RHEL 8, install the Quay mirror registry.
- **A crashed CLI download's temporary file is removed before the next download** — The file name carries the process id. A process that is still running keeps its file. An extract directory is left alone.
- **A patch upgrade proceeds when Upgradeable=False** — The target is the same minor, and ClusterVersion has no unmanaged override. AdminAckRequired still blocks a minor update. An unmanaged override still blocks the patch. `--force` is the bypass. Contributed by [Mateusz Slugocki](https://github.com/mateuszslugocki) (@mateuszslugocki) in [#64](https://github.com/sjbylo/aba/pull/64).
- **`aba bundle` stops when the Quay tarball, the Docker image, or the OMR image did not download** — `aba bundle --arch` does the same. The bundle is not written. The disconnected host cannot fetch a missing file, so a partial archive would fail there and have to be created again.
- **`aba save` stops when `reg_vendor=omr` and this machine's OMR image did not download** — `aba save --arch` for another architecture still warns and continues. A missing Docker image still warns. A missing Quay tarball still stops the save, except on aarch64. The end of the failed download log is printed. Contributed by [Mateusz Slugocki](https://github.com/mateuszslugocki) (@mateuszslugocki) in [#62](https://github.com/sjbylo/aba/pull/62).
- **`aba day2-osus` skips the install when a Succeeded CSV is already in the namespace** — A second OperatorGroup is not added over a working operator.
- **A failed VMware ISO upload or VM create is not marked done** — The next run retries it. Create stops when the hypervisor cannot be reached. A leftover datastore directory for that VM is removed first. A VM whose file is not `name/name.vmx` is destroyed, and the create stops.
- **Bare-metal sim delete stops when the VM list cannot be read** — A failed search is not treated as an empty host. On standalone ESXi, the datacenter and cluster names in `vmware.conf` are not used for that search. A destroy that fails stops the script.

---

## [1.5.1](https://github.com/sjbylo/aba/releases/tag/v1.5.1) - 2026-12-17

Pin an operator to a channel, cross-build an install bundle for another architecture, and let ABA write passwordless sudo.


### Added

- **An operator can be pinned to a channel** — `ops=cluster-logging:stable-6.6` mirrors that channel instead of the catalog default. When the pin differs from the catalog default, it is also set as the package's `defaultChannel`. An operator set file line takes the same form. The last pin wins. `--op` and `--ops` accept it too. The TUI keeps a `name:channel` entry in the operator selection. Contributed by [Mateusz Slugocki](https://github.com/mateuszslugocki) (@mateuszslugocki) in [#61](https://github.com/sjbylo/aba/pull/61).

### Changed

- **ABA can write the sudoers file** — On a terminal, `./install` and `aba` ask whether to set passwordless sudo, then whether to extend the timeout to 5 hours. They skip both questions when this user's timeout is already at least 3 hours. `abatui` asks before its startup list. It skips those questions when the timeout is already at least 3 hours and sudo works without a password, shows that password-protected sudo is configured and that passwordless sudo is recommended, and waits a second before the startup list. After it writes a sudoers file, it waits for Enter. Choosing passwordless sudo removes that user's timeout file, because passwordless sudo does not use it. A timeout that is already that long is left alone. Answering no to both stops the TUI when the timeout is under 30 minutes. A longer timeout continues, and warns that a task stops if sudo asks. The current timeout is shown in minutes or hours. `aba` and `./install` continue and warn that a later step may ask for a password. Root does not need the file. A host that rejects the write shows the reason and stops. `aba -y`, `ask=false`, and `./install -q` do not ask. The installer fetched with curl asks after the repository is cloned, because that is when the questions are on disk.
- **`--arch` selects the release for one command** — `aba bundle --arch s390x` builds that release, the CLI tarballs, and the registry installers. `aba save --arch` and `aba sync --arch` mirror that release. The next command follows this machine. The architecture is not stored in `aba.conf`.
- **KVM network can be a libvirt network** — VM creation detects a host bridge or a libvirt network. Set `KVM_NETWORK_TYPE=network` in `kvm.conf` when the name is a libvirt network such as `default`.
- **KVM packages install with the rest** — `libvirt-client` and `virt-install` are on both RPM lists. `./install` installs them with the other packages. (Thanks to [@msalmanmasood](https://github.com/msalmanmasood) for [discussion #60](https://github.com/sjbylo/aba/discussions/60).)
- **RPM lists are one package per line** — Each name is marked required by aba, required by the TUI, or optional with the reason. Skip a package at your own risk.
- **Connected hosts install nmstate with the other packages** — `nmstate` is on both RPM lists. A connected host builds the agent ISO, so `./install` installs it up front.
- **TUI progress stops when sudo needs a password** — A progress run checks before it starts, and again before each root command. A password prompt cannot be answered there. The command line still prompts. Opening a firewall port and writing a DNS record are skipped when that port or record is already in place. Checking whether the Quay service is active no longer uses sudo.
- **Shipped Red Hat operator size data for 4.22 and 5.1 is refreshed, and 5.2 is added.** The 5.0 file is unchanged.
- **Shipped operator catalogs are refreshed** — Indexes for 4.18 through 5.1 picked up channel and package changes, including new Red Hat operators on 5.0. The Red Hat operator index for 5.2 is included, with 37 operators.

### Fixed

- **A stopped firewalld still opens the registry port** — `firewall-offline-cmd` only writes the zone file. When firewalld is stopped and the live filter still rejects the port, the install also inserts an iptables ACCEPT.
- **`aba save` continues when the Docker or OMR image is missing** — Quay is still required. A missing Docker image, or a missing OMR image, warns and save goes on.
- **A Docker registry install stops when htpasswd is missing** — The password file is not written until `htpasswd` is on the registry host. A missing command asks for `httpd-tools` and stops, instead of starting a registry with an empty password file.
- **Agent ISO generation stops when nmstatectl is missing** — Building the ISO needs `nmstatectl` from the `nmstate` package. The ISO also includes `libnmstate`. A missing command asks for that package and stops.
- **A refused registry lookup is tried again** — `skopeo` retries twice. RHEL 8 is not passed `--retry-delay`, which that `skopeo` rejects. The channel check and an OKD manifest read wait up to 90 seconds so those retries can finish.
- **`aba install` in a mirror directory creates `mirror.conf`** — The file is created when that directory is a mirror and the file is not there yet.
- **A cross-architecture bundle keeps `cli/Makefile`** — Registry install on that host uses it to choose the downloads.
- **A DNS snippet is written beside the dnsmasq file** — dnsmasq can read that file. A snippet that already matches is left in place.
- **The bundle build sets `ABA_ROOT` before it loads ABA** — `bundles/v2/go.sh` and the image-set steps can source ABA.

---

## [1.5.0](https://github.com/sjbylo/aba/releases/tag/v1.5.0) - 2026-12-13

A single command can be used to generate an ISC file with release, operators and additional images and install the mirror and sync. The mirror image set now also includes auto-resolved operator dependencies


Name images and operators on the command line. The image set also includes their dependencies.


### Added

- **Images and operators are command-line flags** — `--image` and `--img` add one extra image. `--images` and `--imgs` add several, and stop at a word that is not an image, so that word stays the next command. `--image-set` and `--img-set` add one curated set. `--image-sets` and `--img-sets` add several and stop the same way. `--op` and `--operator` add one operator. `--op-set` and `--operator-set` add one set. `--ops`, `--operators`, and `-O` add an operator list. `--op-sets`, `--operator-sets`, and `-P` add a set list. `all` is still accepted for a set.
- **`aba setpassword` changes the kubeadmin password** — The new password is read from standard input. A password on the command line is refused, so it is not left in the shell history. OpenShift rejects a password under 23 characters, and this command does too.
- **The image set includes operator dependencies** — `ops=web-terminal` also adds `devworkspace-operator`. The names in `aba.conf` stay as typed. `op_sets=all` is the whole Red Hat catalog and does not walk dependencies. A catalog that has never been parsed adds nothing extra.

### Changed

- **`--imageset` is now `--imageset-import`** — It still means use this ImageSet file and do not regenerate it.
- **The catalog step says it is refreshing** — The line is `Refreshing catalogs for OCP 4.22.` It does not name each catalog, and it does not print a wait line or a process id. `aba show-operators` and the sync progress row use the same word. Help for `--refresh` says refresh.
- **A missing operator in a set is its own warning** — Image-set generation reads each catalog once. The TUI shows the same miss when a set is turned on.
- **`aba -v` with no value prints the full version** — A channel name that does not exist is reported once, and the command stops before a version lookup.
- **No catalog wait when the image set has no operators** — Operators excluded, or both `ops` and `op_sets` empty, and the indexes already on disk: the wait returns. The downloads can keep running.
- **Shipped operator catalog indexes are current** — Packages and default channels moved. A dependency file sits next to each index.
- **The README recordings have short descriptions** — The star-count chart is linked from the end of the README and refreshed each day.
- **The data-directory transfer write-up matches a tested move.**

### Fixed

- **`aba refresh` records that the install has started** — Recreated VMs can finish day2. If the KVM host cannot be reached, refresh stops, so VMs that are still running are not treated as gone.
- **`aba shell` does not replace the stored kubeconfig** — It writes `iso-agent-based/kubeconfig` in the cluster directory and does not contact the API. Startup skips work that is already finished.
- **A day2 retry waits for the catalog that already has the image** — A skipped CatalogSource is not reported as success while its pod is still crash-looping.
- **A mirror.conf vendor that does not match the installed registry is a warning** — ABA keeps using the installed registry. Change it with `aba uninstall`, or `aba unregister` when the vendor is `existing`, then edit `mirror.conf`. Contributed by [Mateusz Slugocki](https://github.com/mateuszslugocki) (@mateuszslugocki) in [#59](https://github.com/sjbylo/aba/pull/59).
- **The bare-metal MAC warning stays on its own lines** — The save dialog no longer folds that warning into one paragraph.
- **Rewriting `~/.aba/ssh.conf` does not prompt.**
- **A progress gauge that is still moving is not treated as finished.**
- **A vCenter child folder is created with a real path.**
- **`aba verify` shows the release image you asked for** — An OpenShift Mirror Registry certificate problem stops with that reason. Quay start waits up to 60 seconds when the port is still refusing after the pod reports started.

---

## [1.4.12](https://github.com/sjbylo/aba/releases/tag/v1.4.12) - 2026-12-07

You can now easily stop/start & re-install a mirror on top of existing data dir, and aba now uses oc-mirror v2.1.0.


### Changed

- **oc-mirror comes from the pub/cgw 2.0 release** — The download is `https://mirror.openshift.com/pub/cgw/oc-mirror/2.0/`. The files are `oc-mirror-rhel8-linux-<arch>.tar.gz` and `oc-mirror-rhel9-linux-<arch>.tar.gz`. That tarball is oc-mirror v2.1.0. An older `oc-mirror.tar.gz` from the stable-4.22 client is not reused.
- **Operator catalogs stay as tags** — Save, sync, and load pass `imageset-config.yaml`. oc-mirror v2.1.0 resolves the catalog tag itself. ABA no longer writes `imageset-config-digest.yaml` or reads `OC_MIRROR_PIN_CATALOGS`.
- **The README TUI section shows three short recordings** — Create bundle, disconnected load, and cluster install with Day-2.
- **Data-directory transfer runs day2 on clusters that are already up** — The step says to run `aba day2` against existing clusters.
- **The bare-metal MAC check uses color, and can open the two config files** — READY is green. A warning and PARTIAL are amber. ERROR, IMPORTANT, and NOT READY stay red. The dialog opens `agent-config.yaml` and `install-config.yaml`, then returns to Yes or No.

### Fixed

- **The oc-mirror attempt line shows one v** — The line prints `gitVersion` as oc-mirror reports it (`v2.1.0`).
- **Release lookup uses the machine architecture** — The OpenShift mirror path is `uname -m` (`x86_64`, `s390x`, or `aarch64`). It does not use the Go architecture name stored in `ARCH`.
- **An operator list stops where a removed flag was** — `-d`, `--debug`, `--distribution`, and `--imageset` leave a placeholder in the argument list. `aba --ops group-sync-operator -d mirror sync` stores `group-sync-operator` and runs `sync`.
- **A rejected channel leaves `distribution=` unchanged** — `aba --distribution okd --channel fast` stops before the key is written. A channel word that is not a channel name stops the same way. A version lookup does not start.
- **`--upgrade-to` checks the path before it writes** — A target with no path from the current release is rejected and `ocp_upgrade_to` is left unchanged. In a mirror directory with no `mirror.conf`, the flag creates that file and does not install a registry.
- **Remote Quay uninstall uses a temp directory** — The installer tarball is extracted under `/tmp/.aba-<user>/reg-uninstall-<pid>` and removed when the command exits. It is not extracted into the home directory.
- **A drive recording can start a shell** — `tools/tui-record.sh drive --cmd bash` starts in the home directory. The GIF uses the background color from the capture. A shell is black. A dialog that sets a background keeps that color.
- **Install and start reissue the server certificate from the CA in the data directory** — Docker, Quay, and OMR sign a leaf for this host when the current leaf names another host. The CA file stays. A leaf that already names this host is left as it is. OMR install passes that leaf to `mirror-registry` with `-ssl-cert` and `-ssl-key`. Quay's `SERVER_HOSTNAME` is set to this host and port when it does not already match.
- **An existing OpenShift mirror registry CA stays when the key was never stored** — `mirror-registry` writes `rootCA.pem` and does not write `rootCA.key`. Start and install leave that file in place. A leaf that already names this host stays. A leaf for another host stops, because there is no key to sign a replacement.
- **Stop, start, and uninstall see a published registry port** — The check connects to `127.0.0.1`. A port published by netavark has no listen socket for `ss` to list. A connect that times out aborts the uninstall report.
- **An OpenShift mirror registry reinstall waits until the port can be bound** — After the previous registry exits, the port can refuse connections and still be held. The one reinstall waits up to 60 seconds for the port to leave the TCP table.
- **The catalog refresh job can start the download script** — The workflow sets `ABA_ROOT` to the checkout. The script refuses to start until that variable names the repo.
- **A TUI recording keeps the dialog background and the button row** — Spaces that tmux drops keep the color that was in effect. A tab between buttons advances to the next stop. Bold red stays dark red.

---

## [1.4.11](https://github.com/sjbylo/aba/releases/tag/v1.4.11) - 2026-12-03

Upgrade an installed Quay registry in place. Some symlinks removed from cluster/mirror directories.


### Added

- **`aba -d mirror upgrade` upgrades an installed Quay registry** — It runs `mirror-registry upgrade` from the pinned installer and signs a new server certificate with the existing Quay CA. Clusters that already trust `rootCA.pem` keep working. The certificate that was being served is saved as `leaf.pem.prev`. Docker, omr, and a registered registry stop. A CA with 30 days or fewer left stops the command. Started from [pull request #58](https://github.com/sjbylo/aba/pull/58) by [Mateusz Slugocki](https://github.com/mateuszslugocki) (@mateuszslugocki), with later review changes.

### Changed

- **Repo files are read from the ABA checkout** — scripts, Make, and the TUI use that root. A script started on its own finds the root from its own path, walking up to `/`. The help line shows the full path of `README.md`. Files that belong to a mirror or cluster directory stay in that directory.
- **A cluster directory no longer links scripts, templates, or cli** — those files are read from the checkout. The directory still links its Makefile, the image-source mirror, regcreds, and mirror.conf. `vmware.conf` and `kvm.conf` are not linked. A file in the cluster directory overrides the checkout file, and Make depends on whichever of those two is present.
- **`aba install` refuses a new registry vendor or port while one is registered** — the same lock as the host. When the recorded vendor is `existing`, the error says to run `aba unregister`.
- **Installer archives live in mirror/<vendor>** — Quay, Docker, and OMR downloads go to `mirror/quay`, `mirror/docker`, and `mirror/omr`. A command in a named mirror directory uses those same files. A light bundle of the directory named `mirror` includes them. The Quay download follows the redirect to the tarball. The Quay pin checksum is checked in `mirror/quay`, next to the archive. A file left at the top of `mirror/` is not used.
- **A caller-owned ImageSet file skips catalog and version fetches** — `--imageset` copies the file into `mirror/data` and stamps `.created` older than it. The same skip applies when that file is already newer than `.created`.
- **A standalone imageset-config.yaml is caller-owned** — a non-empty `mirror/data/imageset-config.yaml` with no `.created` beside it is kept by save, sync, bundle, and load. A file that is not newer than `.created` is still regenerated. Deleting `.created` no longer causes regeneration.
- **A CentOS container recipe for that bundle** — `byo-imageset-centos-pod.md` runs `aba bundle` in CentOS Stream 9 with a caller-owned ImageSet file. The bundle tar is written on the host.
- **`aba upgrade` re-reads ClusterVersion** — Upgradeable=False is checked again for about 3 minutes. A condition that clears is the post-day2 API blip. A condition that remains, including AdminAckRequired, stops the upgrade. `--force` proceeds without that wait.
- **`aba startup` and `aba rescue` require schedulable nodes** — A fresh read must show `spec.unschedulable` clear and no `node.kubernetes.io/unschedulable` taint. `oc adm uncordon` can exit 0 and leave the cordon, so that exit code is not the result. Startup aborts when nodes are still unschedulable after 10 minutes. Ready=True with SchedulingDisabled does not pass.
- **`~/.aba/ssh.conf` is rewritten when ABA starts** — The options `./install` used to write are written when the scripts load, so a new option arrives without a reinstall. A hand edit of that file is replaced on the next start.
- **An incremental bundle stamps `~/.aba/.previous.backup`** — The cutoff moved inside `~/.aba`. A leftover `~/.aba.previous.backup` is removed so the next incremental bundle uses the new stamp.
- **Disconnected unpack examples remove `aba` first** — The help and the README show `rm -rf aba && tar ...` in the current directory. The tree must not already be there.

### Fixed

- **A bad `-c` value is rejected before a version lookup** — `l` is a version word, not a channel. `aba -v l -c l` stops with `wrong value [l] after option -c` and does not ask the network for a channel named `l`.
- **`aba save load` loads the archive that save just wrote** — A failed save deletes `mirror_*.tar` and leaves `data/.images-loaded`. The next `save load` treated that marker as current and skipped the load. A successful save now removes the marker, so the load in that same command runs.
- **A bundle drops a stale ImageSet pin before tar reads the list** — `find` can name `.isc-pinned` before that file is known to be stale. The name is removed from the list, then the file is deleted, so tar does not exit 2.
- **A closed registry port stops the install** — `aba install` aborts when the live firewall still rejects the registry port. Saving the port with `firewall-offline-cmd` while firewalld is not running does not open that port.
- **An OMR reinstall writes a certificate for the new host** — When `ssl.cert` does not name that host, `ssl.cert`, `ssl.key`, and `rootCA.pem` are removed before install. The database and the admin password stay.
- **The OpenShift Mirror Registry image pull logs in first** — `save` and a local `omr` install write the pull secret into the container auth files before `podman pull`. `registry.redhat.io` rejects the pull without that login.
- **A bundle leaves a caller-owned ImageSet file locked** — `backup.sh` saves the file's timestamps, touches the copy that goes into the archive, then puts the timestamps back. An ABA-written file stays unlocked on the host that built the bundle.

---

## [1.4.10](https://github.com/sjbylo/aba/releases/tag/v1.4.10) - 2026-11-26

Hot fix for index error


### Fixed

- **`aba reset` keeps the catalog index directory** — Catalog downloads write into `.index` and do not create it. Reset deletes the generated files and leaves the directory. A missing directory was reported as an empty index.
- **A short channel is saved before the catalog download** — `-v` is handled before `-c`. `f`, `s`, `e`, and `c` are expanded, and that channel is written to `aba.conf` before the index download starts.

---

## [1.4.9](https://github.com/sjbylo/aba/releases/tag/v1.4.9) - 2026-11-26

RHEL 10 mirror image signature fix and others


### Changed

- **A remote mirror host installs `acl`** — The package list is `templates/rpms-remote.txt`. mirror-registry's Ansible runs `setfacl` on that host. The other packages on the list are the ones a remote mirror already needed: podman, jq, hostname, tar, and openssl.

### Fixed

- **RHEL 10 can copy `registry.access.redhat.com` images** — That registry now asks for sigstore attachments, which is what the RHEL 10 policy requires. The lookaside URL stays, so RHEL 9 can still verify the GPG signature. A lookaside-only copy of the file is rewritten. A file that already sets the flag, or that names another registry, stays.
- **A new registry accepts signed images** — Installing a mirror turns sigstore writes on for that host and port. A signed image copied there no longer stops with "writing sigstore attachments is disabled". Sync and load already did this. Uninstall removes that host and port's file. The Red Hat files and `aba-sigstore.yaml` stay. The next install of the same host and port writes the file again.
- **A retry continues after a half-written release** — When oc-mirror fails and another attempt will run, a `release-images/<repo>/<tag>` directory with no `index.json` is removed. A tag that already has `index.json` stays. The next attempt downloads the release again.
- **`aba password` keeps other registry logins** — Creating the mirror pull secret no longer runs `podman logout --all`. The login is written only to the auth file for that registry.

---

## [1.4.8](https://github.com/sjbylo/aba/releases/tag/v1.4.8) - 2026-11-25

Bare-metal servers can be powered through the BMC, and Quay installs keep working now that mirror-registry 3.0.0 is published as latest.


Bare-metal servers can be powered through the BMC, and Quay installs keep working now that mirror-registry 3.0.0 is published as latest.

### Added

- **Bare-metal power through the BMC** — `aba stop` sends Redfish GracefulShutdown and `aba kill` sends ForceOff, for every host in `bmc.conf`. Each call waits until that node reports the wanted PowerState. A 401 logs in once more and does not send a second Reset. The wait is capped at 120 seconds. Declining the power-off prompt leaves the nodes on and exits non-zero. `--workers` and `--masters` are rejected on bare metal. `aba startup` asks before power-on. Yes, Enter, and `aba -y` power the nodes on and then wait for the API. No stops the run. Without `bmc.conf`, startup still asks you to turn the servers on yourself. Power-off contributed by **Mateusz Slugocki** ([@mateuszslugocki](https://github.com/mateuszslugocki)) in [#53](https://github.com/sjbylo/aba/pull/53).
- **A public SSH key is enough** (Contributed by @mateuszslugocki in [#57](https://github.com/sjbylo/aba/pull/57)) — `ssh_key_file` may name a key whose only file on disk is the `.pub`. That file must be one OpenSSH public key line, and it is copied into `install-config.yaml` as it is. An OpenSSH certificate is rejected. A missing absolute or `~/` path that ends in `.pub` is rejected. `aba ssh`, shutdown, and rescue, when the private key is absent, try ssh-agent and the default keys in `~/.ssh`.

### Changed

- **A removed package is installed again** — On a host that is not an install bundle, every `aba` start installs any missing package from the external list. A bundle is left alone.
- **`aba shutdown` drains one node at a time** — Nodes with the worker role drain one at a time. A drain that does not finish warns, and shutdown continues. Dedicated workers shut down first, then the other control-plane nodes, then the node that holds the API VIP. A node whose VM is already off is left alone. `oc debug` is skipped on a node that is not Ready.
- **`aba ls` and agent-config share one hostname list** — The templates print the names `create-agent-config` built, including the SNO name. After `aba delete`, `aba ls` reads those names from `cluster.conf`. `No resources` means the hypervisor answered and every domain is absent. If the hypervisor cannot be reached, `aba ls` exits with an error and does not print that line.
- **Bare-metal MAC guidance** (Contributed by @mateuszslugocki in [#56](https://github.com/sjbylo/aba/pull/56)) — The README no longer says BMC discovery fills `agent-config.yaml`. Set MACs in `macs.conf` or in that file. `mac_prefix` is for VMware and KVM only. A new bare-metal cluster without `macs.conf` gets placeholder MACs, and `aba install` stops while those placeholders remain.
- **The OKD section sits with the later workflow** — It is no longer the first body heading. The contents list matches.
- **The README names who contributed** — A Contributors section lists pull requests and suggestions that shipped.
- **Feature ideas go to GitHub issues** — The README line that read as a help plea now points at issues.
- **The TUI thumbnail strip is hidden** — The stills under the mirror-sync animation are commented out. The animation stays.
- **The README gif helper takes a width alone** — `tools/tui-record.sh gif RUN_DIR 900` is the README size. The output name is optional, and the destination must end in `.gif`.

### Fixed

- **Sigstore namespaces are one file each** — `registry.redhat.io` and `registry.access.redhat.com` live in files of those names under `~/.config/containers/registries.d`, the same names the OS and oc-mirror 2.0 use. `aba-sigstore.yaml` keeps the quay.io release rule. The next `aba` start splits an older combined file, so those namespaces are not defined twice.
- **Quay installs stay on mirror-registry 2.0.13** — `https://mirror.openshift.com/pub/cgw/mirror-registry/latest` now publishes 3.0.0, the OMR installer, which rejects `--quayHostname`. The Quay download is pinned to 2.0.13, the newest 2.x. A tarball from another release is replaced only when `reg_vendor=quay`. Docker and omr files are left as they are.
- **OMR pulls the official image** — the omr vendor uses `registry.redhat.io/openshift/mirror-registry-rhel9:v3.0` instead of `quay.io/sjbylo/quay-mirror:dev`.
- **A failed VM power-off is a failure** — On VMware and KVM, `aba stop` and `aba kill` no longer treat every provider error as success. Declining that prompt is still success.
- **`imageDigestSources` is lowercase** (Contributed by @mateuszslugocki in [#55](https://github.com/sjbylo/aba/pull/55)) — `install-config.yaml` used `ImageDigestSources`, which the installer does not read. Mirror sources are written as `imageDigestSources`.
- **A primed bundle omits the builder's registry login** (Contributed by @mateuszslugocki in [#54](https://github.com/sjbylo/aba/pull/54)) — The cluster `regcreds` symlink points at that user's `~/.aba/mirror`. The tar leaves the link out. The mirror `regcreds` link was already excluded.

---

## [1.4.7](https://github.com/sjbylo/aba/releases/tag/v1.4.7) - 2026-11-21

OKD installation is now supported, from the command line and various fixes and improvements


### Added

- **OKD from the CLI** — `distribution=okd`, or `aba --distribution okd`, loads one OKD file. Versions come from the OKD graph, `oc` and `openshift-install` come from the OKD GitHub release, and the mirror pins the release digest from `release.txt`. A release-only install fills a placeholder when no Red Hat pull secret is present. VMware is allowed, with secure boot off. x86_64 only. The TUI does not run. Upgrade and Red Hat services abort with the reason. Thanks to **Thanh Q Nguyen** ([@trendlabs](https://github.com/trendlabs)) for the initial work in [#50](https://github.com/sjbylo/aba/pull/50). The merged code follows that pull request and includes the later review changes.
- **A list of node IPs** (Contributed by @mateuszslugocki) — `starting_ip` accepts one address per node, masters first. A bare last octet keeps the prefix of the previous address (`10.0.1.101,102,110`). `--starting-ip` and the TUI take the same list. Resolve-VIPs and preflight use those addresses. Every address must sit inside `machine_network`.
- **Cluster access card** — `aba info` and a finished install print the console URL, kubeadmin user and password, API, kubeconfig path, optional `/etc/hosts` lines, and the terminal, shell, login, and day-2 commands. The type and role come from the installed state.
- **A rough mirror duration** — save and sync assume 10 MB/s, and load assumes 40 MB/s, until a finished mirror has a measured rate. The line says about how many minutes the imageset will take.
- **Distribution facts live in one file each** — OpenShift catalog names and the graph URL are in `scripts/dist-ocp.sh`. OKD replaces that file with `scripts/dist-okd.sh`. Call sites do not test `dist_of`.

### Changed

- **Upgrade progress says it is checking** — The long upgrade row is "Check upgrade progressing". The gauge stays on that row while the cluster reports progress.
- **Prepare Upgrade and monitor use the progress dialog** — Those runs no longer open the old full-output chooser. Mirror install has a Preparation row for the registry extract.
- **`oc adm upgrade` retries twice** — Three attempts after day-2 settle races.
- **The agent is probed once per boot** — `.agent-wait-done` records that `wait-agent-up.sh` already returned, so a later install goes to the monitor. Refresh and a missing VM clear the stamp.
- **Day-2 NTP follows a deep server** — Chrony's local stratum 3 orphan ignores a source at stratum 3 or worse. When the configured server is that deep, day-2 raises the local stratum so the nodes still select it, and says so. A stratum 1 or 2 server stays at local stratum 3. An unreadable server stays at 3 with a warning.
- **Registry installers share one prelude** — Quay, Docker, and the mirror registry share the local install setup. `-u` is the same option as `--reg-user`.
- **Repeated `aba` flags share one parser** — The CLI contract is unchanged. A later edit cannot drift between copies of the same flag.
- **The mirror directory is chosen when Make runs** — Registry targets no longer depend on a `mirror` symlink to themselves. Stale self-links are removed. A `run_once` replay still uses the old link until that task finishes.
- **Port 55000 is seen with `ss`** — The oc-mirror retry does not need `lsof`.
- **Catalog and Quay extracts survive a partial tree** — A running catalog container is left alone. The Quay execution-environment tar is extracted again when the mirror tree is incomplete. `run_once` jobs are stopped before install deletes the runner directory.
- **README shows the TUI** — The mirror-sync clip and six stills. The ask() rules are in the spec. ADR-019 records the OpenShift/OKD split.
- **Catalog indexes refreshed** — Certified 4.18–5.1, community 4.18–4.22 and 5.0–5.1, and Red Hat 4.22, where the channel list changed. Red Hat 4.18–4.21 and 5.0 were unchanged.

### Fixed

- **A mirror path cannot end with `/`** — `verify-mirror-conf`, `aba --reg-path`, and the TUI image-path field reject it. The slash is not stripped. oc-mirror would refuse the empty last segment.
- **Mirror registry 3 trusts `rootCA.pem`** — The leaf in `ssl.cert` is not installed as the trust anchor, so oc-mirror accepts the registry.
- **OKD signatures verify against the CI key** — sync no longer drops signatures and then fails because quay.io/okd published none. save and load still pass `--remove-signatures`. The digest is the one `release.txt` records.
- **Mirror DNS prefers the lab NIC** — On a dual-homed host the default route is often the management network, which guests cannot reach. The registry A record follows `next_hop` / `machine_network`.
- **Old registry tasks are forgotten** — Tasks saved under a deleted or moved aba directory are not replayed.
- **`aba -d` stays inside the repo** — A missing cluster directory is recreated only under the repo root. `-d` does not walk parent directories. `aba cluster` outside the repo root does not rewrite `cluster.conf`.
- **Secrets stay out of the trace and out of log lines** — The access card still prints the kubeadmin password. The trace copy stores `***`. Registry, vSphere, and BMC passwords are hidden in `replace-value-conf` log lines. A bare `--distribution` aborts like every other flag, and OKD pull-secret failures go to stderr.
- **The MAC count is omitted when the list is ready** — The node × port formula is only printed when the list is short.
- **Script start lines name the working directory** — A failing command is easier to place in the trace.
- **Save and sync report curl's own error** — The reachability check no longer replaces that error with a generic line.
- **The release check sees the shared registry prelude** — Local Quay, Docker, and mirror-registry installs close the config step inside `reg_install_begin`. The pre-commit progress check counts that call.

---

## [1.4.6](https://github.com/sjbylo/aba/releases/tag/v1.4.6) - 2026-11-13

General improvements and fixes


### Added

- **Lab helpers to delete a shared-IP cluster** — `test/func/delete-lab-sno.sh` and `test/func/test-delete-sno.sh` run `aba delete` on conno and disco when the cluster directory is still there, so a VM left on one host does not keep the starting IP (sno is 10.0.1.201). Neither script is part of `run-all-tests.sh`.

### Changed

- **MAC ask shows the agent-config summary** — Before Yes, the bare-metal review prints the compact cluster, IP, and NIC lines from `agent-config.yaml`, on the command line and in the progress dialog. MAC addresses stay in the MAC report.
- **Current-directory tips follow how you got here** — Next-step lines use `aba_cmd`. Already in the directory, they print `aba install`. After `aba -d`, they print `aba -d <name> install`. Help text and README examples still show `--dir` / `-d`.
- **`aba ocp-ver` drops Older candidate** — List only Latest and Previous tips; the third candidate offer slot was often an uninteresting interim `-ec` and cluttered the summary.
- **Upgrade and bundle progress lists the child steps up front** — Upgrade draws preflight, the day-2 steps, Trigger upgrade, and Wait for upgrade before any of that work. The "Update mirror resources" wrapper is gone, so Trigger and Wait stay pending while day-2 runs. A connected cluster or `--skip-day2` omits the day-2 steps. Bundle draws save's steps the same way, then packs the bundle.
- **E2E full-suite queue runs recent failures first** — A four-day pass/fail log reorders `run --all` so recent failures run first and clean passes go last. A named suite list and `--resume` keep the order you gave. A missing log leaves the existing order.
- **Catalog indexes refreshed** — Operator catalog indexes updated where the channel list changed: certified 4.19–5.0 and Red Hat 4.18–5.0.

### Fixed

- **Candidate Previous/Older empty after GA catch-up** — `_candidate_offer` now includes the stable CDN minor and keeps candidate tips even when they already match fast/stable (e.g. `5.0.1`), so `aba ocp-ver` / TUI suggestions are not left blank when channels have converged.
- **Previous tip stays on the same major** — After 5.0 GA, the floating `openshift-v4` release file publishes 5.x, so Previous lost the 4.x tip. Tips now use the highest channel directory of the same major. `aba ocp-ver` looks up stable, fast, and candidate together.
- **Parallel catalog extract keeps a live container** — Each download swept every `aba-catalog-*` container at startup, so one version could delete another's mount mid-copy. The sweep now leaves a container whose process is still running.
- **Catalog refresh uses one version walk** — The GitHub workflow had its own minor countdown and aborted on stable 5.0. It now uses `tools/refresh-catalog-indexes.sh --detect`, which steps from `5.0` to `4.22`. The catalog canary reads that same list.
- **Monitor installation starts before the agent wait** — The agent probe runs before `monitor-install.sh`, so that row stayed N/A during "Waiting for Agent". The probe now sends `START|ci_mon`. A second start from the monitor script leaves the row In Progress.
- **Day-2 CatalogSources are named per OpenShift minor** (Contributed by @mateuszslugocki) — An upgrade mirror can carry two minors of the same catalog family. Day-2 names each CatalogSource from the image's minor. The catalog that matches the cluster's completed version keeps the standard name, so Subscriptions follow the cluster. Set `catalog_versions=all` in `mirror.conf` (upgrade mode) to mirror both the source minor and the `ocp_upgrade_to` minor. The default remains the target minor only.
- **Quitting the progress dialog is a stop** — Q, Escape, or Ctrl-C shows "Stopped before all steps finished" and the command returns failure. A quit during mirror sync does not continue into Day-2.
- **Space leaves the progress live-output view** — Space inside that view is read from the terminal, so it returns to the dialog. Enter does not.

---

## [1.4.5](https://github.com/sjbylo/aba/releases/tag/v1.4.5) - 2026-11-09

Improved OpenShift 5 readiness with enhancements and bug fixes.


### Added

- **Input validation func coverage** — `test-normalize-ipv4.sh` and `test-input-validation-all.sh` exercise leading-zero strip, IPv4/CIDR, domain, NTP, hostname, path, and related TUI/CLI validators end-to-end.
- **AgentConfig summary tests** — `test-agent-config-summary.sh` covers the standalone summary script.

### Changed

- **Catalog indexes refreshed** — Operator catalog indexes updated for OCP 4.18–5.0 (GA) and 5.1 (pre-release) content.
- **README: OpenShift 5 Friendly** — Top-of-README callout and badge announce OpenShift 5 (and OpenShift 4) readiness as new releases land.
- **A step with nothing to do reports No-op** — `aba_progress "NOOP|id"` marks that step No-op on the progress dialog. Day-2 custom manifests does this when `day2-custom-manifests/` is missing or has no manifests to apply.
- **AgentConfig summary is a standalone script** — `scripts/agent-config-summary.sh` prints the cluster, gateway, DNS, NTP, IPs, and MACs from an agent-config file. It reads the file with `yaml2json` and formats the lines with `jq`. `-s` adds disk hints. `-v` is one block per node. The review ask does not call it.
- **Bundle rebuild deletes mirror data** — `go.sh` (via Make reset, setup, registry install, and cleanup) uninstalls the mirror with `--delete-data`, so the image store is removed with the registry.
- **Boot ask bolds the ISO path** — The path under "ISO file:" is bold in the progress dialog. The command-line ask stays plain.
- **Progress live output drops Ctrl-C hints** — Waits still say "(Ctrl-C to skip)" on the command line. In the progress dialog that key is not delivered, so the hint is left off.
- **Release-images warning has hotkeys** — I includes release images, K keeps them excluded, D clears the upgrade target.
- **Include release images regenerates the ImageSet file** — Choosing Include starts the usual background ImageSet regen. View Config waits until that file is ready, so the platform section is no longer left commented out.
- **Install-status dialog names more than one cluster** — When only one install is being checked, the box also names up to two other clusters that exist.
- **Terminal runs say Ctrl-C interrupts** — The "Executing:" screen tells you Ctrl-C stops the command and returns to the menu.
- **Prepare Upgrade has a Help button** — Explains the base version, Next minor vs Z-stream, and why the same version can appear twice with `[switch to fast]`.
- **Wait dialogs have a blank line above and below the text** — Infoboxes such as "One moment please...", "Generating ImageSet configuration...", and "Fetching available upgrade versions..." no longer sit flush against the frame.
- **Install success lists the steps like the progress dialog** — Same name and `[ Succeeded ]` / `[   No-op    ]` columns. Real buttons: Enter/Done closes, Output opens the log.
- **Stage nodes is labeled VMs only** — The install progress step says `Stage nodes (VMs only)`, so a bare-metal run showing No-op is the VM step being skipped.
- **Bare-metal install is continuous (#B80)** — One `aba install` / `make install` for BM (edit + boot `ask()` gates) instead of three Make stops (`.bm-message` / `.bm-nextstep` removed). VM stamps renamed to `.vms-stopped` / `.iso-uploaded` / `.vms-ready`; wait-agent on install chain only (`aba mon` skips it). TUI BM runs full install with progress prompts (no forced ISO-only step). Primed beta: no `.bm-message` fabrication; recreate primed/transfer artifacts after upgrade. No BC shims for old stamp names.
- **Skip agent wait on manual BM** — `wait-agent-up.sh` exits immediately when `platform=bm` and `bmc.conf` has no `bmc_host_*` nodes (USB/virtual-media walk-away). Still waits after BMC auto-boot and on vmw/kvm so `openshift-install wait-for` does not race a just-powered node.
- **BMC host helpers** — `bmc_host_list` / `bmc_host_count` / `bmc_has_hosts` in `include_all.sh` replace duplicated `bmc_host_*` greps (wait-agent, ask-boot, preflight, bmc-boot/unmount, cluster-config).
- **Conf reads and derived values (ADR-005)** — `fetch_value` reads one raw key. `normalize-*-conf` still only coerces and defaults the same key: it no longer emits `ocp_major` or splits `machine_network` into `prefix_length`, and `-y` no longer clears `ask` inside normalize. Formulas live in helpers (`ocp_major_of`, `apply_cidr_split`, `cluster_type` / `is_sno`, `ask_is_on`).
- **Warnings are yellow** — `aba_warn` defaults to yellow. Red stays for `aba_error` and `aba_abort`.
- **Live output is Space only** — Space opens the progress dialog's live output and Space returns to the dialog. Other keys no longer leave that view.
- **Short or invalid MAC list asks before it replaces macs.conf** — Save anyway / Cancel uses `macs_report` (too few, duplicate, empty, not hex, not a MAC). Save anyway writes the list with blank lines and surrounding spaces removed; an empty list clears the file. Cancel leaves the previous file unchanged.
- **Cluster install progress starts at config generation** — Generate configs and Preflight checks are their own steps on bare metal, VMware, and KVM. The dialog opens when VIP resolution or DNS starts, instead of staying at 0% through install-config and the vSphere checks. On VMware and KVM, Boot nodes completes when the VMs are powered on.
- **VM Resources shows the MAC template only** — The row is `mac_prefix`. It no longer adds "(from macs.conf)". That file holds real MAC addresses.
- **Bare-metal progress asks say when to continue (#B97)** — The TUI MAC ask continues only when every required MAC is a real address. No returns to the Cluster Install wizard. The boot ask's Yes starts monitoring; No stops the run. The error line states the failure. The remedy is listed once under Possible next steps. CLI text is unchanged.

### Fixed

- **Leading zeros stripped on numeric input** — Integer fields (workers, VLAN, CPU, memory, disk) and IPv4/CIDR values (API/ingress VIP, starting IP, gateway, DNS, machine network) drop leading zeros immediately on TUI and CLI input (`08` → `8`, `10.0.0.08` → `10.0.0.8`, `010.0.0.0/08` → `10.0.0.0/8`).
- **`aba import --force` no longer clobbers a healthy managed cluster** — If ABA already manages the FQDN with a valid kubeconfig, import refuses even with `--force` (use that working directory). `--force` remains for stale/reinstall rebuild only. Import preserves prior `platform` in `state.sh` (or detects VSphere/BareMetal) instead of always writing `platform=bm`.
- **Upgrade without `--force` respects Upgradeable=False** — Admin-ack / Upgradeable=False no longer proceeds via `--auto-yes` when `ask=false`. Re-run with `--force` to bypass intentionally.
- **Bare-metal startup asks you to power on the servers** — Whether a cluster is bare metal comes from that cluster's `state.sh`, not the current `platform` in aba.conf (that setting is for the next install and can change). A leftover `vmware.conf` no longer sends a bare-metal cluster into `aba start`. When the API is down, startup `ask()`s you to turn the servers on, then waits.
- **Install and mirror config render `ocp_major`** — After `ocp_version` is loaded, `create-install-config.sh` and `create-mirror-conf.sh` set `ocp_major` and abort if that number is missing or the template fails. A failed render no longer writes an install config with no `ImageDigestSources`, or a `mirror.conf` with `reg_path=/ocp/openshift`.

---

## [1.4.4](https://github.com/sjbylo/aba/releases/tag/v1.4.4) - 2026-11-04

Mainly improvements, fixes and refactoring


### Added

- **`aba show-op-sets <name>`** — Show the operators in a specific set (e.g. `aba show-op-sets acm`). Without a name, lists all available sets as before.
- **TUI bundle dialog: OMR detection** — The "ABA Install Bundle" summary dialog now detects OMR registry installers alongside Quay and Docker.
- **Catalog extraction diagnostics** — `download-catalog-index.sh` now retries on empty extraction and dumps container diagnostics (filesystem listing, image inspect, disk space) on persistent failure.
- **`aba bundle --replace`** — Rebuild an existing NAS install bundle for the same version; at publish, renames the previous complete cloud dir to `*.replaced-*` immediately before the new dir is published.
- **OCP version tip tests** — `test-ocp-version-tips.sh` (unit), `test-ocp-version-tips-live.sh` (stable/fast/candidate invariants), `test-tui-version-tips-spot.sh` (TUI menu vs `fetch_*`).
- **Cluster clean gate test** — `test-cluster-clean-gate.sh` covers refuse-while-installed and `force=1` post-delete cleanup.

### Changed

- **Primed workflow labeled beta** — `bundle-primed` / `transfer-primed` / `deploy-primed` (and `aba bundle --primed`) are documented as beta in README/help; markers/behavior may change without migration shims.
- **Day-2 CatalogSource wait** — Shared one 8-minute deadline across all CatalogSources (instead of stacking per-catalog timeouts). Spinner via `aba_wait_show`; wait order certified → community → redhat; already-ready catalogs skipped.
- **DRY catalog code** — `list-operators.sh` now delegates to `download-catalog-index.sh` instead of duplicating container management (pull/create/cp/cleanup).
- **Mirror load skip on re-run** — Successful image loads recorded with `data/.images-loaded` and configs tar renamed to `.tar.done` so Day-N / re-load does not redo oc-mirror.
- **Primed / day2 wait gates** — Failed `.wait` gates are fatal (ADR-011).
- **TUI DISCO mirror.conf** — Creates `mirror.conf` with `force=yes` so DISCO never drops into `vi`.
- **Docs: bare-metal disk / MAC guidance** — Prefer `macs.conf` / `bmc.conf` and `disk_hint` over hand-editing `agent-config.yaml`.
- **Catalog indexes refreshed** — Operator catalog indexes updated for OCP 4.17–5.0 (GA) and 5.1 (pre-release) content.
- **TUI progress dialog improvements** — Improved progress step rendering and post-command hook timing.
- **Vendor matrix test updated** — `test-mirror-vendor-matrix.sh` updated with correct per-architecture vendor availability.
- **TUI disco workflow test** — `test-tui-disco-workflow.sh` updated for OMR detection in bundle dialog.
- **TUI test library** — `tui-test-lib.sh` improvements for test reliability.

### Fixed

- **OCP version tips miss next-major GA / sticky forever** — `Latest`/`Previous`/`Older` now prefer a GA next-major Cincinnati tip when the CDN floating tip lags (e.g. `5.0.0` while CDN still on 4.22), step Previous/Older across majors at `X.0`, and refresh via `run_once -t` (`ABA_CACHE_TTL`) instead of caching the first successful tip forever. Shared helpers: `_cdn_tip_version`, `_peek_next_major_ga`, `aba_version_fetch_channel`/`_wait`.
- **Previous empty after 5.0 tips under openshift-v4** — `_cdn_tip_version` now keeps same-major floating tips only; when `openshift-v4/.../ocp/stable` publishes `5.x`, it falls back to the highest `stable-4.Y` release.txt so `--version p` / Previous still resolve (e.g. `4.22.22`).
- **Catalog refresh skipped GA next-major** — `tools/refresh-catalog-indexes.sh` now starts from `fetch_latest_version` (peek-aware) and walks with `_channel_prev_minor`, so GA `5.0` is included when CDN still tips `4.22`; prerelease probes reuse `_next_minor` / `_next_major`.
- **Bundle NAS temp cleanup** — `bundles/v2` startup cleans all stale staging dirs under the NAS temp area (not only the current bundle name), so failed builds of other versions do not linger.
- **Clean while installed orphans VMs** — `make clean` / `aba clean` now refuse when `.install-complete` exists (use `aba delete` first). `cluster-clean.sh` owns cleanup; delete passes `force=1` after VMs are gone. Stale-VM install guard suggests `delete` then `install`.
- **Catalog extract empty-index false pass** — Prefer `podman unshare mount` + `cp -a` over `podman cp` (podman 5.8.2 can exit 0 with operator dirs but no FBC files); validate with `find -type f` and retry.
- **TUI podman preflight blank error** — When `run_once` cannot write error logs (e.g. disk full), the podman preflight dialog now shows a fallback message instead of a blank.
- **Release script stash leak** — `build/release.sh` pre-flight merge check now counts stashes before/after to avoid popping unrelated stashes.
- **Make-regen / install-guard func tests** — Align with `cluster-clean.sh` + `verify_conf=off` / stubbed mirror extract so tests do not depend on a leftover custom `op_sets` or the current `ocp_version` being loaded in the local mirror.

---

## [1.4.3](https://github.com/sjbylo/aba/releases/tag/v1.4.3) - 2026-11-02

TUI reliability, CLI enhancements, and fixes


### Added

- **`aba image set` subcommand** — Manage curated image groups (`ocp`, `virt`, `ai`) with `aba image set add|remove|list`.
- **`--disk-hint` and `--bond-mode` CLI flags** — Set disk selection and bonding mode from the command line with per-role variants (`--disk-hint-master`, `--bond-mode-worker`, etc.). Values are appended to `cluster.conf` on demand.
- **Consolidated storage operator set** — Five vendor-specific sets (dell, netapp, ibmstorage, hpe, portworx) merged into a single `storage` set containing all CSI drivers. Users remove vendors they don't need.

### Changed

- **Preflight error severity** — IP conflicts and unreachable-DNS/NTP conditions now display as `[ABA] Error:` (not `Warning:`) to match the fact that they halt execution.
- **Smart DNS hint in preflight** — When the cluster DNS cannot resolve the registry but the bastion can, ABA detects whether the bastion runs DNS (dnsmasq/auto-DNS) and gives a specific actionable hint (`set dns_servers=<bastion_ip>` or `add a DNS record`).
- **TUI version in status labels** — Sync/Save/Load menu labels now show the OCP version so stale labels are self-evident after a version change (Bug #945).
- **Removed misleading operator count** — The install confirmation summary no longer shows the operator basket count (which reflected config, not actual mirror content).
- **TUI ISC run_once patterns DRY refactor** — Extracted repeated ISC trigger/wait patterns into `tui_ensure_isconf()` (non-blocking ensure+trigger) and `tui_wait_isconf()` (blocking poll+wait with infobox), replacing 7 inline call sites.
- **TUI confirm dialogs faster** — Release-image probe skipped in confirm dialogs (`--skip-release-check`), removing multi-second latency when the mirror is remote or slow.
- **TUI Day-2 pre-checks query actual cluster** — Day-2 menu OSUS/Virt availability checks now query the live cluster instead of relying on cached or config-derived state. Upgrade dialog wording improved.
- **TUI run_once output filtering** — `run_once -o` output cleaned up; progress dialog handles No-op correctly; dead code removed (legacy `scripts/tui-mirror.sh` and `scripts/tui-progress.sh` deleted).
- **DRY: centralize OMR binary extraction** — Repeated OMR binary extraction logic consolidated into `_omr_ensure_binary()` in `reg-common.sh`, shared by local and remote install paths.
- **Bundle trickle-copy to NAS** — Tar chunks are now copied to NAS in the background as they are created, reducing the final transfer time.
- **Bundle README improvements** — Bundle README template now includes operator count and fixed test result formatting.
- **Catalog indexes refreshed** — All 24 operator catalog indexes updated for latest OCP 4.17–5.0 content.

### Removed

- **Operator set: mesh2** — Removed the obsolete `mesh2` operator set template.

### Fixed

- **TUI error dialog buttons (dialog 1.3)** — `--yesno` with `--extra-button` ignored custom labels on RHEL 9 dialog 1.3. Switched to `--msgbox` with `--help-button` for three reliable buttons (Dismiss / Retry / View Output).
- **Parallel ISO generation cache corruption** — Running `aba install` for multiple clusters simultaneously could corrupt `~/.cache/agent/`. ISO generation is now serialized with `flock`.
- **VMs deleted outside ABA** — When cluster VMs are removed via vCenter/virsh directly, the stale `.install-complete` marker caused a confusing dead-end. ABA now detects missing VMs and suggests `clean` then `install`.
- **Unquoted shell variables** — `$ABA_ROOT` (4 sites in aba.sh) and `$ASSETS_DIR` (generate-image.sh) are now properly quoted to prevent word-splitting on paths with spaces (Bugs #1006, #1007, #1010).
- **TUI stale vendor cache** — Mirror vendor shown in the main menu was stale after mirror install; now refreshed in both CONNO and DISCO loops (Bug #1001).
- **TUI wrong config source** — `cluster_delete()` and `_day2_startup()` used awk/globals instead of normalize for the platform variable (Bug #1002).
- **TUI inconsistent channel defaults** — Channel defaults now consistent across wizard and config (Bug #1003).
- **TUI subshell-echo antipattern** — Six `$(source <(normalize-*-conf) && echo "$var")` patterns replaced with direct sourcing (Bugs #1004, #1005).
- **Bundle reset** — Fixed bundle reset operation.
- **TUI editbox "Not a file" error** — The `dlg()` wrapper treated `--editbox` file paths as display text (prepending `\n`), causing dialog to reject the corrupted path. Separated `--editbox` from `--mixedform` so file paths pass through unchanged.
- **TUI duplicate MACs accepted** — The MAC address editor allowed identical MACs for different nodes without warning. Added uniqueness validation with a clear error listing the duplicates.
- **TUI empty ports accepted** — Pressing Next with an empty ports field was silently accepted, producing invalid `cluster.conf`. Now rejected with an actionable error message.
- **TUI bare-metal port default missing** — KVM (`enp1s0`) and VMware (`ens160`) had port defaults but bare-metal did not. Added `eno1` as the default for bare-metal in both the config generator and TUI platform toggle.
- **TUI ISC "View Config" shows "not yet generated"** — Clicking View Config in Sync/Save/Load/Bundle dialogs failed when the ISC hadn't been generated yet. Generation is now triggered at dialog entry (non-blocking) and waited on at View Config click, with stale `run_once` state detection and reset.
- **TUI startup ISC trigger without config guard** — Background ISC generation at TUI startup could fire before the setup wizard completed, failing on missing `ocp_version`/`ocp_channel` and storing a stale error in `run_once` metadata. Now guarded by `_direct_config_complete`.
- **Dangling symlinks in `_ensure_hv_ready`** — Dangling symlinks under the hypervisor directory caused `aba` to fail with a confusing error. Now handled with best-effort delete.
- **`aba.conf` not read from `ABA_ROOT` in delete path** — `kvm-delete.sh` and `vmw-delete.sh` read `aba.conf` from the wrong directory, falling back to `ask=true` and prompting unexpectedly.
- **Operator resolution failure swallowed in ISC generation** — If operator resolution failed inside the subshell in `reg-create-imageset-config.sh`, the error was silently lost. Now propagated correctly.
- **Bundle CHECKSUM.txt missing filenames** — `sed`-based checksum extraction dropped filenames from the checksum file. Replaced with `awk`.
- **Tilde not resolved on remote host** — `~` in `data_dir` was not expanded on the remote host during fallback uninstall, causing path resolution failures.

---

## [1.4.2](https://github.com/sjbylo/aba/releases/tag/v1.4.2) - 2026-10-26

Bare-metal BMC automation, disk hints/bond configuration, and Redfish reliability fixes


Bare-metal BMC automation, disk and bonding configuration, and Redfish reliability fixes

### Added

- **Bare-metal BMC automation via Redfish** — Optional install path that uploads the agent ISO to the server's BMC via Redfish VirtualMedia, sets one-shot boot, power-cycles the node, and ejects the media on completion. Vendor support: Fujitsu iRMC (fully tested), Dell iDRAC9, HPE iLO 5/6, Supermicro X12/X13, Lenovo XCC. Includes 5-level preflight probe, per-node state machine with resume, and session management. (Contributed by @mateuszslugocki, PR #27)
- **BMC-driven MAC auto-discovery** — For nodes with `bmc_host_<node>` set, ABA queries the BMC's Redfish EthernetInterfaces collection during preflight and populates or validates `mac_<node>` automatically.
- **BMC boot from install flow** — `bmc-boot.sh` is now called automatically during bare-metal installs when a `bmc.conf` is present, replacing the manual "boot your servers" step. (Contributed by @zetti12345, PR #45)
- **`disk_hint` support** — New `cluster.conf` variable to specify the target install disk per node, per role, or globally. Supports by-path and by-size hints, resolved via node > role > global precedence.
- **`bond_mode` support** — New `cluster.conf` variable to set the bonding mode per role or globally, rendered into agent install configs via Jinja templates.
- **TUI functional test suite** — 359 assertions across 10 tests covering cluster creation, mirror workflows, and menu navigation.

### Changed

- **Day-2 menu label** — NTP entry now shows the abbreviation for clarity.
- **Dialog sizing** — TUI dialog dimensions adjusted for better readability on various terminal sizes.

### Fixed

- **Underscored hostnames/domains rejected** — Hostnames like `my_vcenter.lab.com` and domains like `my_lab` (common in Windows/AD environments) were incorrectly rejected by validation. Also accepts single-character TLDs (e.g. internal zones `.i`, `.t`) and short hostnames (e.g. `vcenter`, `esxi1`) in the vCenter URL field.
- **Quay start health-check hang on local installs** — Empty SSH command argument shifted the port into the wrong position, causing the health check to run `5333` as a command. The wait loop would hang for 10 minutes before aborting. Now preserves empty args correctly through the eval round-trip.
- **BMC: boot override not cleared on some BMCs** — BMCs that reject `BootSourceOverrideEnabled: Disabled` (e.g. Fujitsu iRMC) are now handled with a fallback strategy. (Contributed by @zetti12345)
- **BMC: media status check too strict** — BMCs that report `Inserted` instead of `Connected` for mounted virtual media are now accepted. (Contributed by @zetti12345)
- **BMC: HTTPS ISO URLs rejected** — An `https://` ISO URL is now accepted and mounted over HTTPS. (Contributed by @zetti12345)
- **BMC: wrong NIC selected on multi-NIC servers** — `mac_<node>` now correctly selects the specified NIC instead of defaulting to the first one. (Contributed by @zetti12345)
- **BMC: MAC discovery not loaded in preflight** — `_bm_state_write_mac` was missing from the preflight, causing MAC auto-discovery to silently skip. (Contributed by @zetti12345)
- **BMC: Redfish session not opened for MAC discovery** — Preflight MAC discovery now opens a proper Redfish session before querying EthernetInterfaces. (Contributed by @zetti12345)
- **BMC: bmc.conf not loaded in caller's shell** — Configuration was loaded in a subshell, making variables invisible to the calling script. (Contributed by @zetti12345)

### Community

- Thanks to **@kahlai** for independently requesting bundle disk space estimation ([#46](https://github.com/sjbylo/aba/issues/46))

---

## [1.4.1](https://github.com/sjbylo/aba/releases/tag/v1.4.1) - 2026-10-16

Mirror lifecycle reliability, stale state detection, and UX improvements


### Added

- **Network cross-validation** — `verify-config` now checks that the gateway is within the machine CIDR, detects IP collisions between nodes, and warns about VIP/node overlap.
- **Shared validation functions** — Common domain and version regex patterns consolidated into reusable helpers, improving consistency across CLI, TUI, and config validation.
- **TUI progress output viewer** — Post-completion output can be reviewed with a scrollable pager (less) from the progress dialog.
- **Developer guide** — New `devel/README.md` documenting catalog refresh and operator sizing data generation procedures.
- **Bundle vendor configurable** — `go.sh --vendor` flag selects the mirror registry vendor (omr, quay, docker) for bundle testing. Default changed from Quay to OMR v3. README template now shows which vendor was used.

### Changed

- **Registry install is fully idempotent** — Removed the fast-path/skip-to-postcfg pattern from all six registry installers. Each step now runs normally and no-ops if already complete, making interrupted installs safely resumable from any point.
- **Quay stop/start reliability** — Stop now waits up to 60 seconds for the port to close (was 2 seconds). Start waits up to 5 minutes for the Quay backend to initialize (was 2 minutes). Prevents the recurring race condition where restart fails because the port hasn't been released.
- **Improved DNS warnings** — Replaced the confusing warn-then-success two-liner with a single actionable message suggesting `aba setup dns` or adding the cluster DNS server to `/etc/resolv.conf`.
- **OMR install robustness** — Eliminated redundant `podman load` that could push the OMR health check past its timeout. Corrupt cached binaries are now detected and re-extracted automatically.

### Fixed

- **Docker registry install not idempotent** — If a Docker container existed but was stopped (e.g. from a failed install), re-running `install` aborted instead of recovering. Now removes the stale container and recreates it. Also added running-container skip to remote Docker install.
- **`aba setup dns` crash on fresh systems** — Script crashed silently when `nmcli` returned no DNS entries due to `pipefail`. Also fixed all `tools/` scripts swallowing messages when run directly.
- **`aba setup ntp` wrong firewall network** — Allow-network was derived from the wrong interface when `--bastion-ip` was specified.
- **Single-label base domains rejected** — Domains like `lab` or `local` were incorrectly rejected by validation in CLI, TUI, and config checks.
- **Whitespace trim stripped all chars** — TUI operator basket names could be silently corrupted when trimming trailing whitespace removed more than one character.
- **`aba import` safety** — Reserved names (`.`, `..`, `/`, empty) are now rejected before `rm -rf`. Kubeconfig directory existence is checked before `cd`. Cluster name is validated. Stale `.available` marker no longer causes wrong image source auto-detection.
- **Day-2 `eval` injection** — `.wait` gate files are now parsed with safe array expansion instead of `eval`.
- **SIGINT in TUI progress** — Ctrl-C during a progress dialog no longer produces a false success exit code.
- **Version dedup substring match** — Version 4.2 could incorrectly match 4.22 in the version list; now uses exact delimited matching.
- **Platform read from wrong config** — TUI cluster menu read the platform from `aba.conf` instead of the cluster's own `cluster.conf`.
- **Mirror status edge cases** — OCP version shows `(not set)` when empty instead of a blank. Operator count handles missing ISC file. Monitor Installation menu only appears for actual installs.
- **Image ref validation** — All additional image references are validated before writing to `images.conf`, preventing later mirror failures from malformed refs.
- **TCP probe port extraction** — Port was incorrectly parsed when the URL had no explicit port. DNS VIP checks now skip CNAME records. IPv4 addresses rejected as base domain. Leading-zero worker counts rejected.
- **oc-mirror download for EC versions** — Engineering candidate builds that don't publish `oc-mirror` now fall back to the pinned stable channel instead of failing.
- **KVM Platform Settings** — Now checks `~/.kvm.conf` before the template, preventing stale defaults.
- **Bundle registry checks** — Made vendor-agnostic instead of assuming Quay, so Docker and OMR bundles work correctly.
- **Quay start readiness IPv6** — `_reg_quay_ready()` used `localhost` which resolved to `::1`; pasta/rootless podman only forwards on IPv4, causing curl TLS failures (HTTP 000). Now uses `127.0.0.1` explicitly.
- **Quay "already running" without backend** — `reg_start_vendor()` declared Quay running when the port was listening, but Quay's nginx opens the port immediately while the backend (quay-app + postgres) takes 2-4 minutes. Now verifies backend health before returning success.

<!-- TODO: BMC PR (from PR #27) references "v1.1" and "v1.2" throughout code
     comments, Troubleshooting.md, and CHANGELOG entries below. Update these
     version references to match ABA's actual versioning before merging into dev. -->

---

## [1.4.0](https://github.com/sjbylo/aba/releases/tag/v1.4.0) - 2026-10-13

OMRv3 registry support, mirror reinstall without data loss, and real-time progress in the TUI


New mirror registry vendor (OMR), TUI progress tracking, mirror stop/start, idempotent install, OCP 5.x readiness, and 60+ bug fixes across 198 commits.


### Added

- **OpenShift Mirror Registry (OMR) vendor** — Third registry option alongside Docker and Quay, using Red Hat's Go-based `mirror-registry` binary. Supports local and remote install, Quadlet-managed systemd services, and rootless operation with automatic linger. Renamed from internal "quay-ng" codename.
- **TUI progress dialog** — Mirror install, save, sync, load, and bundle operations now show a live weighted progress bar with step-by-step status tracking. Includes PTY-based live output viewing (press any key to return), a Retry button on failure, and a Quit shortcut. Built on a PTY + FIFO + Make architecture with progress plan emitters in each Makefile.
- **Mirror stop/start commands** — `aba -d mirror stop` and `aba -d mirror start` for all registry vendors (Docker, Quay, OMR). TUI Advanced menu shows the commands and detects stopped state. Uses `podman pod stop/start` for Quay, `podman stop/start` for Docker, and `systemctl --user stop/start quay.service` for OMR.
- **Mirror registry lifecycle tracking** — `reg_running` state tracked in `state.sh` across start, stop, install, and uninstall. Enables accurate "Stopped" labels in TUI menus and `--runtime` status queries.
- **`--runtime` mode for mirror-status.sh** — Queries live registry state (vendor inference + curl fallback) instead of relying on cached state. Used by TUI for real-time status display.
- **Vendor-aware `check_release_image()`** — Release image verification now dispatches authentication to the correct vendor automatically (Bearer token for Quay/OMR, Basic auth for Docker).
- **Idempotent mirror install** — Writes `reg_status=installing` marker before the vendor install. On retry: if the service came up, skips straight to credential setup; if it didn't, removes the marker and retries from scratch. Prevents "already installed" blocking after a timeout failure.
- **Exclusion contradiction warnings** — CLI and TUI warn when operators or additional images are configured in `aba.conf` but excluded from mirroring (`excl_operators=true` / `excl_additional=true`). Warning replaces the summary bullet so users see why content won't be mirrored.
- **`older` version keyword** — `aba.conf` and the TUI version prompt now accept `older` to select the previous-minus-one release (e.g. 4.16 when latest is 4.18).
- **Per-vendor remote install scripts** — Each vendor (Docker, Quay, OMR) now has dedicated `reg-install-<vendor>-remote.sh` and `reg-uninstall-<vendor>-remote.sh` scripts, replacing the monolithic shared remote installer.
- **Data-directory transfer workflow** — Documented in README: how to move registry data between hosts using `--data-dir`.
- **Catalogs included in bundle** — `aba bundle` now includes `catalogs/` directory and `.index/` in transfer archives for air-gapped operator catalog access.
- **TUI: Disable Upgrade button** — Release images dialog now offers a "Disable Upgrade" button to set `excl_platform=true` directly.
- **TUI: mirror cache** — Single-read mirror status cache shared across TUI menu functions, invalidated on OCP version changes.
- **Preserve user-edited ISC during load** — `aba load` detects a customized imageset-config (newer than `.created` marker) and preserves it instead of overwriting from the transfer archive.
- **ISC disk space estimation** — New `estimate-isc-size.sh` estimates mirror disk usage from operator blob sizes in `catalogs/sizes/` data. Used by mirror status for disk space warnings.
- **Version validation** — Rejects OCP versions not listed in the channel graph, preventing invalid version selection.
- **Mirror status: archive and disk info** — Shows archive count and total size, warns when disk space under `data/` is below 20GB, lists installed clusters that may need day-2 after load, and shows `(user-edited, preserved on load)` for customized ISCs.
- **Bundle disk space guidance** — Bundle README now shows total disk needed (~3× bundle size) alongside per-bundle size.
- **Data-dir conflict detection** — Registry install detects when another mirror workdir already owns the same data directory on the same host, preventing data corruption from concurrent installs.
- **Docker debug port isolation** — Multiple Docker registries on the same host get unique debug/metrics ports derived from their data port, preventing bind collisions.
- **TUI: Tab navigation hint** — All input, editbox, and form dialogs automatically show "Use Tab to navigate to the buttons" in the footer.
- **TUI: ISO-only hint for bare-metal** — Review page shows "Bare-metal (ISO only — you boot servers)" so users know they'll need to boot from the ISO.
- **TUI: Retry button on progress failure** — Error dialog now offers View Output, Retry, and OK buttons instead of just dismissing the error.
- **TUI: vendor-specific install labels** — Mirror install menu shows "Install docker Mirror" or "Install OMR Mirror" instead of the generic "Install Local Mirror".
- **Status: configured-but-not-installed clusters** — `aba status` detects cluster directories that are configured but not yet installed.
- **Functional test restructure** — 78 tests categorized into unit and integration tiers in a restructured test runner. New tests for mirror payload warnings (18 permutations), mirror status keys, derived flags, idempotent install (25 assertions), and registry auth.

### Changed

- **OCP 5.x readiness** — Fixed oc-mirror download URLs and channel handling (`stable-5.0` does not exist; uses `stable-5` instead). RC version URLs also corrected.
- **NTP via ABI-native config** — Switched from writing chrony config files to using `additionalNTPSources` in `agent-config.yaml`, the native Agent-Based Installer mechanism.
- **TUI progress replaces raw output** — Long-running operations (install, save, sync, load) now show progress dialogs instead of raw terminal scroll. Live output still viewable via "View Output" button.
- **TUI upgrade dialog improvements** — Better operator count display, safety defaults (Cancel on destructive dialogs), SNO bare-metal boot guidance with correct node counts, conditional plurals for master/worker.
- **TUI dialog conversions** — Several button-based dialogs converted to menu-based for better keyboard navigation. Extracted `_with_basket_dirty_check` helper (DRY).
- **Quay startup timeout extended** — Increased from 60s to 120s to handle slower environments.
- **OMR uninstall uses `-purge` flag** — Ensures complete cleanup of Quadlet files and container state.
- **ISC terminology cleanup** — User-facing messages now say "imageset-config.yaml" or "image configuration" instead of internal jargon ("ISC", "digest-pinned").
- **Registry backup uses hidden directory** — Credential backups now use dot-prefix (`.mirror.bk`) so the glob `~/.aba/mirror/*/state.sh` won't match stale backups. Backups are cleaned up after successful install.
- **Uninstall preserves data by default** — `aba -d mirror uninstall` now keeps the registry data directory by default, allowing reinstall over existing data. Use `--delete-data` to remove data explicitly. The interactive confirmation prompt was removed in favor of the explicit flag.
- **Container auth merging** — `create-containers-auth.sh` now merges existing container auth instead of replacing it, and checks for kubeconfig before upgrade rewrites.
- **TUI: destructive dialog safety** — All destructive yesno dialogs (Delete Cluster, Clean ABA, Shutdown, Refresh, Clean Cluster, Reset ISC) now default to Cancel, requiring users to actively navigate to the destructive action.
- **Quay pod management** — Uses `podman pod stop/start` instead of individual container stop/start. Fixes port-still-listening bug where the infra container held the port after stopping quay-app.
- **Quay backend readiness** — After pod start, waits up to 60s for Quay backend to return a non-502/503 response before declaring success.
- **Day-2 NTP checks cluster API first** — A down cluster no longer gets new chrony files written then aborts; the API check runs before any file changes.
- **Stopped mirror started before uninstall** — `aba uninstall` detects a stopped registry and starts it first, so the vendor's uninstall tool can clean up properly.
- **Verify is read-only** — `aba verify` no longer generates configs as a side effect.
- **`--vendor existing` rejected from CLI** — Users must use `aba register` instead; `existing` is an internal-only value.
- **Catalog download progress bar during refresh** — Progress bar now also appears when a background catalog refresh is still running, not only when shipped indexes are missing.
- **Help text overhaul** — Curated help text replaces awk-generated Makefile targets across CLI, RPM, and build systems. Clearer download, configure, and DISCO help. Operator help points to `show-operators` and `show-op-sets`.
- **Legacy cleanup** — Removed legacy shim `image_source_mirror_name()`, old bundle scripts, broken TUI keystroke tests (3,956 lines), dead code TUI functions, and deprecated test scripts.

### Fixed

- **Proxy configuration** — Agent IPs added to `no_proxy` when proxy is set but `no_proxy` is empty. Cluster networks (service/cluster CIDR) included in `noProxy` list. Prevents bootstrap failures behind HTTP proxies.
- **Security: eval injection guard** — Positional args sanitized against eval injection in CLI argument parsing.
- **Security: ABA_TMP permissions** — Temporary directory permissions hardened to 700.
- **Security: password masking** — `reg_pw` masked in all log messages (aba_info, aba_debug, progress events).
- **Upgrade dialog bugs** — Fixed day2/preflight messaging, upgrade-mode messages suppressed when release images excluded, imageset regenerated after flipping `excl_platform` for upgrade.
- **Cluster status for shut-down clusters** — Status now skips API probe for shut-down clusters and uses the correct server URL.
- **VIP auto-allocation** — Fixed so an explicitly set VIP is preserved instead of being overwritten.
- **SNO DNS** — Fixed check to test single-node before VIP fields, preventing false DNS failures.
- **Divide-by-zero in cluster-config** — Fixed crash when MAC list is shorter than expected.
- **Container auth nesting** — `auth.backup` replaced instead of nesting duplicate copies inside itself.
- **Ctrl-C false success** — Install and bootstrap no longer stamp `.install-complete` after Ctrl-C.
- **Catalog download stale sweep** — Moved above fast-path exit so stale directories are always cleaned.
- **TUI channel dialog stuck** — Added Exit button and fixed ESC handling so users can leave the channel selection dialog.
- **TUI Back button exits** — Back on the channel page no longer silently exits the entire TUI.
- **Orphaned prefetch processes** — TUI error exit now cleans up background catalog prefetch processes.
- **Day2 exit code propagation** — Failed day2 operations no longer create false `.install-complete` markers.
- **Input validation** — Reject leading zeros in `num_masters`/`num_workers`, duplicate VIPs, invalid IP octets, out-of-range ports (1–65535), zero CPU/memory, and combined duration units. Require 64-hex SHA256 digest on `aba image add`.
- **Legacy cluster.conf** — Strip inline comments in legacy reader. Fix init to read `image_source` only, removing fallback that could read wrong value.
- **Platform Settings** — Now loads `~/.vmware.conf` correctly. Clean help text corrected.
- **Registry state persistence** — `reg_path` now persisted in `state.sh`. `save` updates `last_action`.
- **Data-dir clash guard** — Skips incomplete installs (`reg_status=installing`) from other workdirs. Skips stale entries where data dir no longer exists on disk.
- **USB device override** — `USB_DEVICE` now honored as the system-disk override for bare-metal installs.
- **VLAN bond config** — Uses cluster `prefix_length` in the VLAN bond agent configuration.
- **Multi-line dig answer** — Saves only the first IPv4 address from multi-line DNS responses.
- **`.init` ordering** — Made `.init` an order-only prerequisite for `cluster.conf` to prevent spurious rebuilds.
- **Upgrade dialog wrote to wrong config** — `ocp_upgrade_to` was written to `aba.conf` instead of `mirror.conf`.
- **backup.sh infinite loop** — Unrecognized flags caused an infinite while loop because no shift branch matched. Replaced with a case statement that aborts on unknown options.
- **Register/unregister missing source** — `reg-register.sh` and `reg-unregister.sh` did not source `reg-common.sh`, causing `_regcreds_bk()` not found errors on every call.
- **Docker container detection port-specific** — Stale-state check and pre-install/uninstall detection now match the specific port's container instead of any Docker registry container, fixing concurrent registry scenarios.
- **Quay stale detection** — `reg_stale_report()` used string match on multiline systemctl output that could misdetect active state. Now uses `grep -qx` for exact line match.
- **Empty imageset abort** — `aba sync`/`save`/`load` now check for uncommented content in the imageset before running oc-mirror, preventing cryptic "no images to copy" failures when all sections are excluded.
- **Transfer `.init` cleanup** — `transfer-primed.sh` created `.init` files in cluster dirs to prevent full init during bundling, but the cleanup trap didn't remove them, causing Make to skip the real init recipe.
- **ISC user-managed detection** — `aba_isc_is_user_managed` now requires `.created` marker to exist; missing marker means ABA never generated the ISC, not that the user manages it.
- **Imageset regenerated for upgrade** — After switching `excl_platform=false` for upgrade, the imageset config is now regenerated so oc-mirror doesn't use a stale version with the platform section commented out.
- **Failed release extract false success** — `openshift-install` extract failures no longer silently continue; the error is caught and reported.
- **TUI clean cluster warning missing** — The "cluster is installed/shut-down" warning in day2 clean never appeared due to a wrong variable name.
- **Warn on clean of installed cluster** — `aba clean` now shows a warning when the cluster has been installed or shut down. Install wizard prompts before opening an already-installed cluster.
- **Install/startup hints use correct dir name** — Error messages now suggest the correct `aba -d <dir>` command instead of a misleading generic path.
- **Pending Pods → Non-Ready Pods** — Status section renamed since it also shows Error pods, not just Pending.
- **'OCP version not set' display** — Shows "OCP version not set" instead of cryptic "OCP ?" when version is empty.
- **`all` in operator-set list** — `show-op-sets` now includes `all` at the top of the list.
- **MAC overflow guard** — Aborts if MAC address count exceeds 255 instead of silently wrapping.
- **Exact null check in cluster-config** — `grep -q 'null'` matched substrings like `nullable`; replaced with exact string comparison.
- **Grammar and display cosmetics** — Fixed "1 images" → "1 image" pluralization, "(not set) GB" → "(not set)", and archive size shown in KB when under 1MB.
- **Progress dialog false failure on OMR installs** — OMR and remote install scripts were missing progress events, causing the dialog to show "Stopped before all steps finished" on success.
- **KVM hypervisor unreachable misdetected as "no VMs"** — `vmp_exists` now probes reachability first and returns exit 2 when the KVM host is down, preventing `kvm-delete.sh` from skipping deletion and orphaning running VMs.

---

## [1.3.7](https://github.com/sjbylo/aba/releases/tag/v1.3.7) - 2026-10-03

Unified status command, critical error-handling fix, and disconnected workflow improvements


### Added

- **`aba -d mirror status` command** — New unified mirror intelligence layer showing OCP version, registry, operators, ISC, and exclusion status in a compact summary. Supports human-readable, shell-parseable (`--shell`), and preflight-check (`--preflight`) modes.
- **`aba status` command** — New top-level status showing a one-line milestone summary and actionable next steps. Supports `--all` for full verbose dump with per-cluster health, `--shell` for machine-readable output, and `aba -d <cluster> status` for single-cluster health checks. Fast (~2s) even on disconnected hosts.
- **Pre-operation summaries for save/sync/load** — Each mirror operation now shows a one-liner summary of what it will do (OCP version, operator count, image breakdown) before starting.
- **Save/sync preflight guard** — Interactive check before `aba save` and `aba sync` detects and warns about upgrade + `excl_platform` conflicts before work begins, not after.
- **Config backup on load** — `aba load` now backs up ISC, digest ISC, metadata JSON, `aba.conf`, and `mirror.conf` to `data/.backup/` before unpacking the transfer archive.
- **TUI: upgrade guard dialog** — When an upgrade requires release images but `excl_platform` is set, the TUI now offers a Yes/No dialog (default Yes) to include them, with a clear warning about upgrade failure if declined.
- **TUI: image preview before adding** — Recommended image sets (OCP, Virt, RHOAI) now show the full list of images for review before adding them.
- **Conditional upgrade edge detection** — Upgrade path validation now detects Cincinnati graph conditional edges (known risks) and reports risk names. TUI shows a confirmation dialog; CLI prints warnings.
- **Pre-flight: stale registry directory detection** — Registry install now checks for leftover data directories with wrong ownership (container UID) before installing. Prevents cryptic Ansible PermissionError failures with a clear fix command.
- **Mirror status: missing release image warning** — `aba -d mirror status` now warns when the expected release image is not found in the registry, catching the problem before cluster install fails with a 404.
- **TUI: DISCO mode visual indicator** — Disconnected mode uses a cyan background to visually distinguish from connected mode (blue).

### Changed

- **Cleaner mirror output** — Save, sync, and load operations produce ~40% less output by combining duplicate lines, folding tool versions into attempt lines, and demoting redundant ISC generation details to debug level. All information is still available via `DEBUG_ABA=1`.
- **TUI reset is lighter** — TUI "Reset" now uses `aba clean` (keeps CLI tools and saved images) instead of `aba reset --force` (factory wipe). Full factory reset is still available from the command line.
- **TUI disconnected mode menu** — DISCO mode switch is split into separate menu items for clearer navigation, with mode-specific confirmation dialogs.
- **TUI: context-sensitive Additional Images menu** — Menu items that don't apply when `images.conf` is empty (List, Remove, Delete, Include/Exclude toggle) are hidden until images are added.
- **Auto-DNS messages are more descriptive** — DNS add/remove messages now mention "ABA auto-DNS via dnsmasq" and the specific config file path under `/etc/dnsmasq.d/`, so users understand where the records come from.
- **TUI: clearer menu labels** — "Delete all images" → "Clear all images", "Add Recommended Images" → "Recommended Images". Mirror Payload help text now explains the transfer workflow for air-gapped environments.
- **Removed ERR trap and show_error()** — The generic "Script error in command..." footer added noise without value. Real errors are reported by the failing commands or `aba_abort()`. `set -e` still exits with the correct exit code.

### Fixed

- **Sub-script failures silently ignored** — 27 scripts called sub-scripts without `|| exit 1` and without `set -e`, causing commands like `aba install` to continue after release image 404 errors and `aba upgrade` to proceed after failed day2 configuration.
- **`aba load` hang on disconnected and bundle hosts** — The `exec > >(stdbuf -oL tee ...)` process substitution caused a deadlock: `echo -n` (no newline) through a line-buffered pipe never flushed, blocking `ask()` prompts forever with zero output. Removed all exec tee pipes; trace logging now uses direct `>>` append in logging functions.
- **oc-mirror stale process on port 55000** — oc-mirror panics could leave orphaned child processes holding port 55000, causing subsequent runs to fail. Now detected before retry and cleaned up automatically.
- **oc-mirror terminal animations missing** — Stdout going through a pipe made `isatty()` return false, so oc-mirror disabled spinners and progress bars. Now stdout goes straight to the terminal.
- **RHOAI empty image list handling** — When a published RHOAI version has no additional images, the empty result is now cached correctly (zero-byte file) and the TUI shows an informational row instead of a misleading image count.
- **ISC operator parsing reliability** — Replaced fragile awk-based ISC operator parsing with yaml-to-json + jq across all scripts (save, sync, load, bundle, TUI). Prevents misparsing when operator names resemble channel entries.
- **TUI dialog paragraph breaks** — Multi-paragraph dialog messages now render correctly. Fixed a `printf -v` issue where literal `\n` sequences were converted to real newlines that dialog collapsed into single lines.
- **TUI operator basket count** — Fixed stale operator count display when the basket is emptied, and empty selections now persist correctly.
- **TUI ESC key responsiveness** — ESC key now responds in ~200ms instead of ~1 second. Reduced the ncurses escape sequence disambiguation delay from the default 1000ms.

---

## [1.3.6](https://github.com/sjbylo/aba/releases/tag/v1.3.6) - 2026-09-30

Disconnected mode reliability, Day-2 improvements, bug fixes


### Added

- **TUI: Day-2 Virtualization Boot Sources** — New menu item in Day-2 cluster management for configuring OCP Virtualization boot sources via the TUI.
- **Day-2 success messages** — `aba day2`, `aba shutdown`, and `aba startup` now print a clear success message on completion.
- **MachineConfigPool progress indicator** — Shows when MCP is still reconciling after Day-2 changes, so users know to wait.
- **`excl_platform` bundle guard** — `aba bundle` now warns and prompts for confirmation when release images are excluded, preventing accidental operator-only install bundles.

### Changed

- **`aba.conf` boolean convention** — Normalizer now converts `excl_*=1` to `true` alongside existing `0`/`false` → empty handling, so `excl_platform=1` works the same as `excl_platform=true`.
- **BETA warning removed** — ABA no longer shows the beta disclaimer on startup.
- **Legacy v1 tests moved** — Old test scripts moved to `test/deprecated/` to reduce clutter.
- **Bundle README improvements** — Fixed CLI indent, operator deduplication guidance, and removed dead references.

### Fixed

- **DISCO mode ISC generation hang** — TUI in Fully Disconnected mode attempted background ISC generation and catalog downloads that require internet access, causing hangs. Fixed at three layers: startup guard, mirror menu guard, and core catalog scripts.
- **Stdout buffering hid interactive prompts** — Block-buffered `tee` in the CLI wrapper made `ask` prompts invisible (blank cursor). Now uses line-buffered output.
- **Quay mirror install on air-gapped hosts** — Quay's pasta networking needs a default route for hairpin connections. The installer now auto-creates one if missing.
- **OSUS could undo upgrade channel changes** — `day2-config-osus.sh` and `cluster-upgrade.sh` derived the update channel independently with different logic. Extracted a shared function so both use the same source of truth (the ISC file).

---

## [1.3.5](https://github.com/sjbylo/aba/releases/tag/v1.3.5) - 2026-09-29

Curated image sets, Day-2 OCP Virtualization boot sources, mirror payload menu, many fixes


### Added

- **TUI: Recommended Images** — New `S` menu item in Additional Images lets users add curated image sets (AI/RHOAI, OpenShift Virtualization, OCP utilities) via a checklist dialog. AI set auto-detects the latest RHOAI GA version from GitHub. After adding operator sets, the TUI prompts to add companion image sets for related workloads.
- **Image Sets core** — `scripts/image-sets.sh` provides `image_set_add`, `image_set_remove`, `image_set_list`, and `image_set_is_present` functions for managing curated image blocks in `images.conf`. Templates in `templates/image-set-{ai,ocp,virt}`.
- **TUI: Mirror Payload menu** — New sub-menu (`P` in main menu) consolidates all mirror content controls: OCP version/channel, operator selection, additional images, upgrade prep, inclusion toggles, and advanced ISC options. Replaces the previous flat V/O/G items in the main menu.
- **TUI: OCP version change without full wizard** — `W` in the Mirror Payload menu opens a focused channel → version picker (reusing wizard internals with zero code duplication) instead of re-running the full setup wizard.
- **TUI: Operator images exclusion toggle** — New `K` toggle in Mirror Payload to exclude/include operator images via `excl_operators` in `aba.conf`, matching the existing platform (`P`) and additional images (`T`) toggles.
- **ISC exclusion comments** — When payload sections are excluded via `aba.conf` toggles, the generated `imageset-config.yaml` includes a `# NOTE:` comment indicating what was excluded and which config variable controls it.
- **`excl_operators` / `excl_additional` in `aba.conf` template** — Both variables now ship in `templates/aba.conf.j2` so `replace-value-conf` works on fresh installs.
- **`aba day2-virt` command** — New cluster-level command configures OpenShift Virtualization boot sources to import from the mirror registry in disconnected environments. Creates custom ImageStreams for RHEL images pointing to the mirror, overrides CentOS/Fedora sources with direct mirror URLs, and patches the HyperConverged CR. Automatically skips RHEL versions not yet available in the mirror. Exits gracefully when OCP Virt is not installed.
- **RHEL guest boot source images** — The `virt` image set now includes `rhel9/rhel-guest-image` and `rhel10/rhel-guest-image` alongside the existing CentOS Stream and Fedora container disk images, enabling RHEL-based VM boot sources in disconnected environments.
- **Bundle virt test: boot source verification** — `test-virt.sh` now verifies that `aba day2-virt` succeeds, DataImportCrons import successfully, and a VM can boot from a CentOS Stream 9 boot source DataSource.
- **Bundle README redesign** — `README.txt` template now includes a banner with OCP version, build date, bundle size, and ABA version; a numbered quick start; disk space guidance; and test results. `README_FIRST.txt` includes approximate sizes for each bundle type.
- **Bundle AI test: pre-create hostPath dirs** — `test-ai.sh` pre-creates the 2 required hostPath directories before PV creation, eliminating the two-phase permission fix and reducing test time.

### Changed

- **Branding: "Aba" → "ABA"** — User-facing text in install scripts, bundle README/UNPACK/VERIFY templates, build tools, and configuration file headers now consistently uses "ABA" as the project name. The CLI command remains lowercase `aba`.
- **TUI: De-jargoned user-facing text** — Replaced bare "ISC" abbreviation with "Config", "ImageSet config", or "mirror payload" in all user-facing dialogs, menu items, and help text. The full term "ImageSet Configuration" and the literal filename `imageset-config.yaml` are kept where appropriate.
- **TUI: DISCO mode menu** — "View imageset-config.yaml" renamed to "View Mirror Payload".
- **TUI: Upgrade hint in cluster menu** — Updated from `main menu → U` to `Mirror Payload (P) → Prepare Upgrade (U)`.
- **`aba reset -f` cleanup message** — "Cleaning up background tasks and runner cache..." now only prints when there are actually tasks to clean up.
- **`cluster.conf` template comments** — Improved CPU/memory guidance and fixed trailing whitespace.
- **Operator set validation** — Pre-commit check now validates operators against all shipped catalog versions (not just the latest). Operators found only in older catalogs produce a warning; operators not found anywhere produce a hard failure.
- **`day2-virt` custom ImageStream approach** — Creates mirror-backed ImageStreams for RHEL boot sources instead of relying on IDMS/ITMS (which the ImageStream import controller does not use). CentOS/Fedora images use direct mirror URLs with `pullMethod=node`. Detects the correct HyperConverged CR field path for OCP 4.22+ (`spec.workloadSources`) vs older versions (`spec.dataImportCronTemplates`).
- **Bundle load `--retry` changed to 2** — Balanced between resilience and avoiding redundant retries with oc-mirror's own internal retry logic.
- **Bundle `07-upload` adds size and ABA version** — The upload script now calculates bundle size and reads ABA version, substituting `<SIZE>` and `<ABA_VERSION>` placeholders in the README template.
- **`VERIFY.sh` diff argument order** — Corrected `diff` to compare expected (CHECKSUM.txt) vs actual, so `+`/`-` signs make sense on failure.
- **`UNPACK.sh` mentions `abatui`** — Post-unpack instructions now show `aba or abatui`.

### Fixed

- **TUI: Mirror Payload cursor position** — Toggling P/K/T inclusion switches in the Mirror Payload menu no longer jumps the cursor to the default item; it stays on the toggled item.
- **`aba save`/`load`/`sync` propagate real oc-mirror exit codes** — `_run_oc_mirror_with_retry` was returning 1 on failure instead of the actual oc-mirror bitmask. Now returns the real exit code and writes it to `.oc-mirror-exit-code` so callers (e.g. bundle test scripts) can distinguish failure types through Make's exit-code masking.
- **RHOAI version detection fallback** — The AI image set's auto-detection of the latest RHOAI GA version now falls back to the shipped catalog indexes when `.index/` data is unavailable, preventing empty version errors on freshly installed systems.
- **README: broken proxy docs URL** — Fixed dead link to Red Hat cluster-wide proxy documentation (4.17 URL restructured by Red Hat).
- **README: mDNS blog post link context** — Clarified that the linked VMware blog post covers mDNS under the "DNS" section, not the agent-based installer specifically.
- **Bundle `README_FIRST.txt` corrections** — Fixed incorrect bundle name (`ocpv` → `virt`), removed non-existent `sec` bundle, added ODF to virt/opp descriptions.

---

## [1.3.4](https://github.com/sjbylo/aba/releases/tag/v1.3.4) - 2026-09-25

Operator sets overhaul, TUI operator UX improvements, ISC file ownership UX, preflight and bundle fixes


Operator sets overhaul, TUI operator UX improvements, file ownership UX, preflight and bundle fixes

### Added

- **14 new operator sets** — `backup`, `conf`, `db`, `devtools`, `edge`, `hpe`, `ibmstorage`, `int`, `migration`, `net`, `netapp`, `obs`, `portworx`, and new operators in existing sets (`sec`, `appdev`, `gpu`, `virt`, `ocp`). ABA now ships 27 curated operator sets covering Red Hat, ISV storage, networking, edge/telco, security, observability, migration, databases, and more. Security set expanded with 6 operators (Suggested by [@rach228](https://github.com/rach228) in [#41](https://github.com/sjbylo/aba/issues/41)).
- **TUI: Catalog column in operator selection** — The operator selection and search dialogs now show which catalog each operator belongs to (`redhat`, `certified`, or `community`), making it easy to see at a glance.
- **TUI: Operator Sets help text** — The operator sets checklist now explains that selecting a set adds its operators to the selection.
- **FAQ: Extracting `oc` binary for other OSes** — README FAQ explains how to use `oc adm release extract --tools` to get client binaries (Linux/Mac/Windows) from the mirrored release payload.
- **`aba image add/remove/list` documented** — README now includes an "Additional Container Images" section. Help text for `aba` and `aba mirror` lists the `aba image` commands.
- **Operator dependency tools** — `tools/listopdeps.sh` lists recursive OLM dependencies for any operator. `tools/verify-operator-deps.sh` verifies all operator sets have complete dependencies. Both handle the old (`catalog.json`) and new (`bundles/`) FBC catalog formats.
- **Pre-commit: operator set validation** — `build/pre-commit-checks.sh` step 8 validates every operator name in `templates/operator-set-*` against the shipped catalog indexes. Catches typos and removed operators before release.
- **Functional test for operator sets** — `test/func/test-operator-sets.sh` verifies structure, catalog presence, `cincinnati-operator` inclusion, no duplicates, valid names, and per-set dependency completeness.

### Changed

- **ISC ownership UX overhaul** — Generated `imageset-config.yaml` no longer contains the misleading "If you edit this file, ownership transfers to you" invitation. When the user edits the ISC, ABA dynamically inserts a "user-managed" notice with the file path and exact command to regenerate. The header changes from "File generated by ABA" to "File originally generated by ABA". Leading/trailing blank lines and trailing whitespace from the editbox are cleaned up automatically. Deleting the file or using TUI "Regenerate" restores a clean ABA-managed file.
- **Agent/install-config header updated** — Generated `agent-config.yaml` and `install-config.yaml` now say "Your edits will be preserved unless cluster.conf or mirror.conf changes" instead of the old ownership invitation. This accurately describes Make's dependency-based regeneration.
- **Agent-config apiVersion bumped to `v1beta1`** — All `agent-config.yaml` templates now use `apiVersion: v1beta1` (stable since OCP 4.12, no schema change from `v1alpha1`).
- **Branding: "Aba" → "ABA"** — All user-facing text (help, banners, script output, template headers) now consistently uses "ABA" as the project name. The CLI command remains lowercase `aba`.
- **Template headers include GitHub URL** — All generated files now have `# File generated by ABA (github.com/sjbylo/aba)` as the header line.
- **TUI: "Basket" renamed to "Selection"** — All operator-related dialogs, messages, and help text now use "Selection" instead of "Basket" for a more professional tone.
- **`lightspeed-operator` added to `ocp` set** — OpenShift Lightspeed (AI assistant) is now included in the default OpenShift operators set.
- **Operator set names allow hyphens** — The `op_sets` validation regex and `aba ops` listing now correctly handle set names containing hyphens (e.g., `ibmstorage`).
- **Removed `ose-cli` from ABA** — The `ose-cli` container image is not needed (payload CLI + `oc` binary cover it) and `:latest` is not published by Red Hat. Removed from bundles, templates, and examples.

### Fixed

- **TUI: `images.conf` editbox validates image references** — The editbox now rejects invalid entries (junk text, malformed references) before saving, using the same validation as `aba image add`.
- **Cluster delete skipped leftover VMs when vCenter was flaky** — A vCenter query error was treated as "no VMs exist", so `aba delete` left VMs running. The next install could then rebuild the ISO against a live node and fail with certificate errors. Delete now aborts if vCenter cannot be reached, and only skips cleanup when VMs are confirmed absent.
- **TUI mirror confirm showed a reverse-upgrade arrow** — After editing `aba.conf`, Save/Sync/bundle confirmations could show `5.0 → 4.22`. They now show the versions from the ImageSet Config, and only report an upgrade when the max version is newer than the min.
- **OCP 5 clusters dropped a still-required OCP 4 image source** — The release payload still pulls `ocp-v4.0-art-dev` images. That source is kept in the fallback IDMS/ICSP template so OCP 5 installs can pull them.
- **vSphere preflight: missing folder warns instead of aborting** — The folder is created at install time by `vmw-create-folder.sh`, so a missing folder during preflight is now a warning, not a fatal error.
- **TUI: Operator selection missing catalog labels** — `grep -m1` with multiple files returned one match per file, corrupting the display when an operator existed in more than one catalog. Fixed with `head -1` to ensure a single result.
- **TUI: Operator set selection failed silently** — Padded tag names in the checklist broke the read-back trim (single-character strip vs. multi-character padding). Fixed with proper all-whitespace trim.

---

## [1.3.3](https://github.com/sjbylo/aba/releases/tag/v1.3.3) - 2026-09-16

Version fetch fixes, TUI improvements, contributed fixes


### Added

- **TUI: Additional images exclusion toggle** — Additional images can now be excluded from or included in the ISC via a toggle in the Additional Images menu and the ISC View/Edit menu, mirroring the existing platform images toggle. Uses `excl_additional` in `aba.conf`.
- **TUI: Monitor Installation in main menu** — "Monitor Installation" moved from Advanced to the main Cluster menu section. Automatically highlighted when a cluster is actively installing. The ISO Created dialog now offers "Monitor Installation" and "Back to Menu" buttons.
- **TUI: ISO Created dialog improvements** — Shows correct node count for SNO ("Boot your server") vs multi-node ("Boot all N servers"). Improved Day-2 terminology.

### Fixed

- **Version fetch functions return non-zero on failure** — `fetch_latest_version`, `fetch_previous_version`, `fetch_older_version`, and `fetch_latest_z_version` now return 1 when they cannot produce a valid version string. Previously they always returned 0, causing `run_once` to cache empty or error output as a "successful" result that persisted across restarts.
- **Version output validated before display** — All version fetch functions validate their output with `_is_version_string()` (matches `X.Y.Z` or `X.Y.Z-(rc|ec).N`) before echoing. Error messages from failed HTTP requests can no longer leak into version strings.
- **TUI version wizard ERR trap regression** — The ERR trap from `include_all.sh` was firing when version fetch functions returned 1 (no version found), writing `show_error` output into `run_once` logs. The TUI then displayed error text as the version string. Fixed by adding `trap - ERR` in the `bash -lc` commands at all call sites, including `aba_version_fetch_start()` which runs at TUI boot.
- **CLI download guard against empty version** — `cli-download-all.sh` now skips versioned CLI downloads when `ocp_version` is not set, preventing broken `cli:download:oc:` tasks with empty version strings from being cached after an offline run.
- **TUI screen not clearing after "Internet Access Required"** — The `clear` command was running while stdout was still redirected to a log file. Stdout is now restored before clearing the screen.
- **`check-version-mismatch.sh` regression** — The script required `mirror.conf` to exist, failing when called from contexts where only `aba.conf` and `imageset-config.yaml` are present. `mirror.conf` is now optional; version comparison proceeds without it.
- **`aba image remove` exit code** — `aba image remove` now returns non-zero when the specified image was not found, instead of always returning 0.
- **`aba save` next-steps wording** — After `aba save`, the "Next steps" message now suggests `aba tar --out ...` (the correct two-step flow) instead of `aba bundle --out ...`.
- **Version mismatch warning path** — Warning messages from `check-version-mismatch.sh` now show the correct mirror directory path dynamically instead of a hardcoded `mirror/`.
- **An empty `reg_user` reached the registry install** — When `mirror.conf` left `reg_user` empty, the value was passed through verbatim, so the registry was created with a blank admin user while `reg_post_install()` recorded `init`. `reg_load_config()` now resolves an empty `reg_user` to `init` before any install path reads it. (Contributed by [@mateuszslugocki](https://github.com/mateuszslugocki))
- **`day2` stopped at the first batch of custom manifests that applied cleanly** — The manifest batch helper ended on `[ $_fail -gt 0 ] && aba_warn ...`, so a clean batch returned 1 and aborted the script under `-e`, leaving later waves unapplied. The helper now returns success explicitly. (Contributed by [@mateuszslugocki](https://github.com/mateuszslugocki))
- **`aba image list` column width** — The IMAGE column was hardcoded to 70 characters, pushing SOURCE off-screen in narrow terminals and TUI dialogs. Now dynamically sized to content.
- **TUI: Feedback menu placement** — "Feedback / Issues" moved after "Advanced" in all TUI modes to reduce clutter in the main menu area.

---

## [1.3.2](https://github.com/sjbylo/aba/releases/tag/v1.3.2) - 2026-09-13

Additional images config, AI bundle companions, MCP wait fix

---

## [1.3.1](https://github.com/sjbylo/aba/releases/tag/v1.3.1) - 2026-09-12

Catalog fixes, vCenter 7 support for OCP 4.22+


### Changed

- **OCP 4.22+ on vCenter 7 uses `platform: baremetal`** — OpenShift 4.22 dropped vSphere 7.x CSI support. When `ocp_version` is 4.22+ and vCenter is older than 8.0 U1, `install-config.yaml` is generated with `platform: baremetal` (apiVIPs) instead of `platform: vsphere`, so the storage ClusterOperator is not stuck on vSphere CSI. VMs still run on the existing hypervisor.
- **TUI version picker omits duplicate Previous/Older** — Those extra rows are hidden when they would repeat Latest.

### Fixed

- **Fix catalog index quoted channels aborting sync** — YAML FBC quotes numeric-looking channels (`defaultChannel: "5.1"`). Those quotes were copied into the operator index, and `aba -d mirror sync` aborted on syntax check. Wrapping YAML quotes are stripped before the index is written; package name and channel must still be unquoted in the index.
- **Fix missing operator display names** — Some catalog packages store `displayName` only inside base64 `olm.bundle.object` ClusterServiceVersion data (no `olm.csv.metadata`, and YAML catalogs have no top-level `displayName:`). The extractor now decodes those blobs, so `aba show-operators` and the TUI show the real name instead of `-`. Extract aborts if any display name is still missing or if the operator count does not match the catalog image.
- **Catalog index is not column-padded** — Lines are `package display-name channel` (single spaces). Consumers already use `$1` and `$NF`; padding only fought UTF-8 marks and long names.
- **Catalog index syntax validation** — Downloaded catalog indexes are now validated line-by-line before use. Malformed entries (bad operator name, missing channel, truncated lines) are caught immediately instead of silently breaking downstream commands.

---

## [1.3.0](https://github.com/sjbylo/aba/releases/tag/v1.3.0) - 2026-09-11

Multi-mirror day2, upgrade monitoring, TUI UX improvements, cluster DNS verification


Multi-mirror day2 fixes, import hardening, podman preflight, oc-mirror tuning hints, cluster DNS verification, TUI UX improvements

### Added

- **`aba terminal`** — New command (alias: `aba term`): opens an interactive bash shell logged into the cluster with `oc` bash completion and a cluster-aware PS1 prompt. Retries login if the cluster API is not yet ready. Available from the CLI (`aba -d mycluster terminal`) and the TUI (Day-2 → Login Terminal).
- **OSUS graph auto-refresh** — `aba day2` now detects when the OSUS graph-image was updated (by `aba sync` or `aba load`) and proactively restarts the OSUS pod so the update graph is current before `aba upgrade` runs.
- **NodeDisruptionPolicy for NTP** — `aba day2-ntp` now sets a `NodeDisruptionPolicy` (OCP 4.17+) so that NTP configuration changes restart `chronyd` instead of rebooting nodes. Silently ignored on older clusters.
- **`oc-mirror` tuning hints on failure** — When `oc-mirror` exhausts retries, the failure message now shows the config knobs (`OC_MIRROR_IMAGE_TIMEOUT`, `OC_MIRROR_PARALLEL_IMAGES`, `OC_MIRROR_FLAGS`) and references the README Tuning section. Retry output also shows the escalated timeout and parallelism values. (Contributed by [@eanylin](https://github.com/eanylin), Anthony Lin.)
- **`aba mirror --help` tuning section** — The mirror help output now includes a Tuning section documenting `OC_MIRROR_IMAGE_TIMEOUT`, `OC_MIRROR_PARALLEL_IMAGES`, and `OC_MIRROR_FLAGS`.
- **ISC user-managed detection** — New `aba_isc_is_user_managed()` core function detects when the ImageSet Config has been hand-edited (newer than the `.created` sentinel). Sync/save/bundle confirm dialogs show "(user-edited ISC)" when applicable.
- **`aba upgrade-mon`** — New command to monitor an in-progress upgrade until completion. Polls every 30s showing operator progress. Ctrl-C detaches (upgrade continues). On completion, prompts to run `aba day2` to update CatalogSources. Also available as `aba upgrade --wait` (`-w`) to trigger and monitor in one step.
- **Smarter `aba import` when cluster exists** — When re-importing a cluster that ABA already manages, the error message now checks whether the existing kubeconfig is still valid. If stale (e.g. cluster was reinstalled), suggests `--force` re-import instead of the generic "already managed" message.
- **Fix duplicate CatalogSources in multi-mirror** — Running `aba day2` from the same mirror a second time no longer creates a suffixed duplicate CatalogSource when the unsuffixed original already serves the same image.

### Changed

- **TUI: first-run base domain dialog** — On first launch, the TUI now shows an interactive dialog (after the splash screen) to verify or change the auto-detected base domain before creating `aba.conf`.
- **TUI: structured ISC error handling** — ISC generation failures now show context-aware error dialogs: "Upgrade Path Error" with TUI-specific fix steps vs generic catalog troubleshooting. Uses structured error tags instead of brittle string matching.
- **TUI: improved bundle dialogs** — Light vs Full bundle dialog now explains same-disk duplication trade-off with bold keywords and a Back button. "Start Fresh" (recommended) replaces "Reuse" as the default for image data. Disk space warning only shown when free space is below 50GB.
- **`aba save` next-steps output** — Non-upgrade save now shows both options: portable bundle (first-time only) or manual `cp mirror/data/*.tar` transfer. Explains that `aba-transfer.tar` contains the ISC config. Upgrade save output streamlined.
- **Bundle output streamlined** — Success message appears first, followed by clear numbered next steps. Light bundles emphasize "transfer TWO things". Removed redundant progress messages and alarming warnings for the user's own choices.
- **Disk space warnings in GB** — Low disk space messages now display in GB instead of raw MB values.
- **Day-2 summary banner prints before actions** — The "What this day2 script does" overview now appears before the first step executes, not after the pull-secret injection.
- **`aba import --help` routed to dedicated help file** — `aba import -h` and `aba --help import` now display `help-import.txt` instead of falling through to generic help.
- **Podman preflight redesigned** — Removed the startup podman check (Bug #961). Now fires after internet is confirmed at mode entry, with 2-hour TTL, using a public image (`registry.access.redhat.com`, no auth needed). Shows advisory warning with Continue/Retry/Back and session-level dismissal instead of hard-blocking.
- **Removed unnecessary podman gates** — `mirror_save`, `mirror_sync`, and `prepare_upgrade` no longer call `_require_podman` (they use `oc-mirror`, not podman directly).
- **ADR-011 amendment** — Day-2 wait gate failures changed from non-fatal to fatal, based on end-user feedback.
- **`aba load` archive cleanup is informational** — After a successful load, leftover `mirror_*.tar` files are reported with a delete command instead of an interactive prompt.
- **`aba upgrade` tolerates stale OSUS graph** — Instead of aborting immediately when the target version is not in the OSUS graph, waits up to 5 minutes for the graph to refresh and provides a clear retry hint.
- **Bare-metal startup timeout increased** — `aba startup` now waits up to 20 minutes (was 5) for bare-metal and 10 minutes for virt platforms.
- **Bare-metal shutdown `--wait` message** — `aba shutdown --wait` now informs the user that bare-metal has no hypervisor to query power state, instead of silently ignoring the flag.
- **VIP resolution messages calmer** — Replaced alarming "Attention: inserting actual IP address" warnings with informative "Resolved FQDN → IP" messages.
- **TUI: operator catalog uses upgrade target** — When in upgrade mode, operator selection and basket display now use the target version's catalog, matching ISC generation. Prevents selecting operators that don't exist in the target version.
- **TUI: pull secret via file path** — Replaced the broken `--editbox` paste dialog with a file path `--inputbox`. Shows download instructions on exit if the user backs out.
- **TUI: bare-metal install creates ISO only** — Removed the misleading "Full Install" option for bare-metal. ISO creation dialog now shows boot instructions for virtual media, USB, and PXE.
- **TUI: cluster name defaults to latest** — The cluster name field now defaults to the most recently modified cluster instead of always "ocp".
- **TUI: SSH to rendezvous skips probe** — SSHs directly if only one cluster has a rendezvous IP, instead of running a slow install-status probe.
- **TUI: login terminal delegates to core** — TUI's "Login Terminal" now calls `aba terminal` instead of duplicating the logic. Retries on failure and returns to TUI cleanly.
- **TUI: MAC count warning for bonding** — Warning now accounts for multiple ports per node (nodes × ports), not just node count.
- **TUI: parallel cluster probes with cooldown** — `_probe_undetected_clusters` runs in parallel and caches failed probes for 2 minutes to reduce annoying popups.

### Fixed

- **Fix podman gate blocking ISC view in DISCO mode** — Skip podman check in `mirror_view_isc` when `readonly=true` (Bug #960).
- **Fix multi-mirror day2 CA trust overwrite** — When a cluster already had a `registry-config` configmap from another mirror (e.g. OVE installer), `aba day2` would overwrite it instead of merging. Now uses `oc patch` to add the new CA key alongside existing entries.
- **Fix multi-mirror CatalogSource naming** — `aba day2` now detects existing CatalogSources from other registries and suffixes ABA's CatalogSources with the mirror hostname to avoid collisions.
- **Fix multi-mirror IDMS/ITMS name collisions** — When an existing IDMS or ITMS with the same name serves a different registry, ABA renames its resource (appending `-<hostname>`) instead of overwriting.
- **Fix day2-osus `Argument list too long`** — Large CA bundles (140+ certs from OVE installer) exceeded `ARG_MAX` when passed on the command line. Now uses `oc patch --patch-file` with a temporary file.
- **Fix day2-osus hardcoded CatalogSource name** — OSUS subscription now resolves the CatalogSource from `packagemanifests` instead of hardcoding `redhat-operators`, fixing multi-mirror clusters where ABA's catalog is suffixed.
- **Harden `aba import`** — Abort if cluster state dir already exists (use `--force` to override); create `rendezvousIP` so `aba ssh` works on imported clusters; copy kubeconfig into `iso-agent-based/auth/` for `aba shell`; auto-detect `image_source=mirror` when `mirror/.available` exists; show a clear message when kubeadmin password is unavailable.
- **Fix AI operator set `cert-manager` name** — Corrected `cert-manager` to `openshift-cert-manager-operator` in `operator-set-ai`.
- **Fix cluster DNS verification** — API, apps, and registry hostname checks use cluster `dns_servers` (what nodes use), not bastion `getent`/NSS. Per-nameserver diagnosis when the registry FQDN fails. Hint at `verify_conf=conf` / `aba --verify conf` to skip network checks.
- **Fix `aba shutdown` for imported clusters** — Shutdown no longer requires `install-config.yaml`/`agent-config.yaml`. For imported clusters, node IPs are fetched from the live cluster API.
- **Fix `/tmp` sticky bit permission error** — `reg-install-remote.sh` now uses a `sudo` fallback for `/tmp` probe file cleanup, so the intended "reaches this localhost" error message is shown instead of a raw permission error.
- **Fix `aba upgrade` channel switch** — Added `--allow-explicit-channel` to `oc adm upgrade channel` for cases where the local OSUS graph doesn't list a channel that exists upstream.
- **Fix intermittent catalog download failure** — Serialized podman `create`/`cp` operations with `flock` to prevent BoltDB race conditions when many catalog versions are downloaded in parallel.
- **Fix SSH key overwrite prompt** — `create-install-config.sh` no longer prompts to overwrite an existing SSH private key when only the `.pub` file is missing. Regenerates the public key from the private key instead.
- **Fix TUI delete dialog for bare-metal** — Delete confirmation now shows platform-appropriate messages: bare-metal explains only local state is removed (servers keep running); virt platforms explain VMs are destroyed.
- **Fix TUI Prepare Upgrade shortcut keys** — "Target Version Set" dialog now shows correct main menu shortcuts (`Y` for Sync, `S` for Save).
- **Fix TUI Prepare Upgrade sync without mirror** — Selecting "Sync to registry" when no mirror is installed now shows the mirror config review dialog (same as the main menu Sync path) instead of proceeding blindly.

---

## [1.2.4](https://github.com/sjbylo/aba/releases/tag/v1.2.4) - 2026-08-26

Day-2 pull secret injection, mirror resilience, TUI upgrade cache refresh


### Added

- **Day-2 pull secret injection** — `aba day2` now detects when the cluster's global pull secret is missing mirror registry credentials and merges them automatically. Essential for imported clusters (`aba import`) and externally installed clusters.
- **Registry host resource guidance** — README prerequisites now document minimum (8 GB) and recommended (16–24+ GB) RAM for the mirror registry host, with warnings about OOM-induced corruption for large operators like RHOAI.
- **`skopeo-bulk.sh` utility** — New tool under `tools/` for bulk saving and loading container images via skopeo, useful for manually fixing corrupted mirror images.

### Changed

- **Auto-escalating image timeout** — `oc-mirror` retries now automatically increase `--image-timeout` by 10 minutes per attempt (up to 90m), alongside the existing parallelism reduction and retry backoff.
- **Default image timeout raised to 40m** — Up from 30m (upstream default is 10m), preventing premature timeouts when mirroring large AI/ML operator images.
- **TUI upgrade targets auto-refresh** — The "Prepare Upgrade" dialog now honors the `run_once` TTL cache, so newly released OCP versions appear without restarting the TUI.
- **TUI auto-clear stale upgrade target** — `ocp_upgrade_to` in `mirror.conf` is silently cleared when it's no longer greater than the current base version.
- **TUI init message** — Replaced vague "Please wait..." with "Checking mirror" during TUI startup.
- **Sudo wording** — All prerequisites references changed from "passwordless sudo required" to "recommended".

### Fixed

- **Fix E2E dispatcher race condition** — `_tmux_kill_session()` now waits up to 5 seconds for the tmux session to fully disappear before returning, preventing "INFRA FAIL" when dispatching new suites immediately after cleanup.

## [1.2.3](https://github.com/sjbylo/aba/releases/tag/v1.2.3) - 2026-08-23

aba import, self-healing CLI guards, TUI mirror status fix


### Added

- **Upgrade path preview** — `compute_upgrade_path()` uses BFS on the Cincinnati graph to display the intermediate versions `oc-mirror` will fetch via `shortestPath`, shown in CLI output and as an inline comment in `imageset-config.yaml`.
- **Cluster operator stability waits** — `aba_wait_show` CO stability checks added at the end of `day2`, `day2-ntp`, and `day2-osus`, and at the start of `cluster-upgrade` preflight (Ctrl-C to skip post-day2; mandatory before upgrade).
- **Post-command install marker** — `_post_check_install()` in `aba.sh` creates the `.install-complete` marker after successful `day2`/`day2-ntp`/`day2-osus`/`upgrade` commands, with proper exit code propagation.
- **TUI: upgrade channel-switch note** — The upgrade dialog now shows "Note: The update channel will be switched automatically if needed."
- **`aba import`** — Import existing OpenShift clusters (installed via UPI, IPI, Assisted Installer, or any other method) into ABA for lifecycle management (`day2`, `upgrade`, `shutdown`, etc.). Auto-detects cluster name, base domain, topology, network, and image source from the live cluster API. Supports `--kubeconfig`, `--name`, `--image-source`, and `--force` flags.

### Changed

- **`image_source` replaces `int_connection` + `mirror_name`** — Single `cluster.conf` field (`direct`/`proxy`/`<mirror-name>`) replaces two interdependent fields. Migration shim preserves backward compatibility. CLI flag `--image-source` added; old flags kept as deprecated aliases. (ADR-012)
- **Upgrade retry on transient failure** — `cluster-upgrade.sh` retries once (30s wait) if `oc adm upgrade` rejects the request due to transient `ClusterOperatorsNotAvailable`.
- **Upgradeable=False auto-default changed to yes** — Non-interactive upgrades now proceed past admin-ack gates by default.
- **TUI: auto-select single cluster** — Skip cluster selection dialog when only one cluster is installed.
- **Self-healing CLI guards (`ensure_*()`)** — All downloaded CLI binaries (oc, govc, oc-mirror, openshift-install, butane) are verified before every use and automatically reinstalled if missing, preventing failures after cache invalidation or partial installs. Silent when binaries are present.
- **"Transfer bundle" → "transfer config"** — Renamed user-facing terminology from "transfer bundle" to "transfer config" / "transfer tar" to avoid confusion with install bundles (`aba bundle`).

### Fixed

- **Batch sudo calls to reduce password prompts** — `trust_root_ca()`, `reg_open_firewall()`, `reg_close_firewall()`, and `infra-dns.sh` dnsmasq operations now combine consecutive `$SUDO` calls into single `sudo bash -c` invocations (2-3 prompts → 1 each). (Follow-up to [#36](https://github.com/sjbylo/aba/issues/36), thanks [@msalmanmasood](https://github.com/msalmanmasood).)
- **Fix `install` script premature sudo prompt** — Sudo guidance now appears before the first actual `sudo` usage; deferred sudo validation to point of need.
- **Fix `normalize-cluster-conf` emitting control flow** — Backward-compat shim now resolves `image_source` at emit time so output is pure `export K=V` lines, fixing corrupted "Showing existing values" table display.
- **Fix OSUS error message** — `day2-config-osus.sh` now clearly promotes `aba day2` when `cincinnati-operator` is not available in OperatorHub.
- **Fix bundle install curl robustness** — `01-install-aba-from-git.sh` captures `curl` output before `bash -c` so `set -e` catches download failures and prevents false `.done-` marker creation.
- **Fix TUI menu reference wording** — "Mirror Management menu" → "main menu" in upgrade target dialog.
- **Fix TUI "load/sync mirror first" for operators-only mirrors** — When a mirror was loaded without release images (`excl_platform=true`), the TUI incorrectly showed "load mirror first" or "sync mirror first". Now shows "release image missing" to reflect the configuration, not a failure.
- **Fix ERR trap breaking E2E framework** — Restored conditional ERR trap suppression (`no-trap` argument) in `include_all.sh`, fixing a regression where the unconditional trap caused `exit=127` in test suites that use their own error handling.
- **Fix `aba getco`/`shell` on imported clusters** — These commands now use `normalize-cluster-conf` to resolve the cluster name instead of assuming it matches the directory name.

## [1.2.2](https://github.com/sjbylo/aba/releases/tag/v1.2.2) - 2026-08-16

Sudo UX, upgrade path validation, KVM OVS support, robustness fixes


### Added

- **KVM boot verification and overcommit warnings** — `kvm-create.sh` now verifies all VMs are running after creation, logs CPU/memory allocation, and warns when host resources are overcommitted (>300% CPU or <4GB free RAM).
- **`aba ssh --all`** — New flag iterates SSH commands across all cluster nodes (with `--masters`/`--workers` filtering) and prefixes output with each node's IP.
- **TUI: "Set target only" upgrade option** — The Prepare Upgrade dialog now offers a third option to set the upgrade target version and regenerate the ISC without immediately downloading images.
- **KVM: Open vSwitch bridge support** — New optional `KVM_NETWORK_OPTS` in `kvm.conf` allows appending extra `virt-install --network` sub-options (e.g. `virtualport_type=openvswitch` for OVS bridges). (Thanks to [@msalmanmasood](https://github.com/msalmanmasood) for the suggestion in [#37](https://github.com/sjbylo/aba/discussions/37).)

### Changed

- **Upgrade path validation checks full reachability** — `verify_upgrade_path_exists()` now validates that a complete upgrade path exists from the current version to the target (not just node presence) in the Cincinnati graph, returning distinct error codes for "version not in graph" vs "no path to target". Warns when upgrade requires 3+ hops.
- **`ensure_vmware_conf()` function replaces standalone script** — VMware configuration setup now uses a shared function that calls `ensure_govc()`, eliminating code duplication between the Makefile target and the TUI.
- **Robust CLI download retries** — `atomic-download` macro now retries 3 times (up from 2) with a 5-second delay between attempts, reducing failures from transient network issues.
- **`auto_complete_install` retries in CLI** — The install-completion auto-detection gate in `aba.sh` now retries up to 3 times (with 5s sleep) to handle transient API blips on freshly-installed clusters. TUI path remains single-probe for responsiveness.
- **`fetch_upgrade_targets()` validates graph reachability** — Upgrade target proposals now verify that a complete upgrade path exists before offering versions, preventing proposals of unreachable targets.
- **System CA certificate renamed to `aba-rootCA.pem`** — Avoids potential conflicts with other software using the generic `rootCA.pem` name in `/etc/pki/ca-trust/source/anchors/`.

### Fixed

- **Fix sudo UX for non-root users** — The `aba` CLI no longer prompts for a password on every invocation when passwordless sudo is unavailable; it warns once per session and lets individual commands prompt as needed. Operations that cannot prompt (firewall, CA trust, loginctl linger) degrade gracefully with warnings. (Thanks to [@msalmanmasood](https://github.com/msalmanmasood) for reporting [#36](https://github.com/sjbylo/aba/issues/36).)
- **Fix `install` script sudo usage** — Option parsing now runs before the sudo gate so `-q` (auto-update) skips the password prompt when no update is needed. The `_run()` helper only escalates when the target directory isn't user-writable.
- **Fix Docker registry not surviving reboot** — `podman-restart.service` is now enabled (both root and rootless) alongside `loginctl enable-linger` so Docker registries auto-start after VM reboot. OMR uses systemd quadlets and only needs linger for rootless.
- **Fix remote `reg_rm_data_dir()` tilde expansion** — Single quotes around `$dir` in SSH commands prevented tilde expansion on remote hosts; removed the quotes so `~` is expanded by the remote shell.
- **Fix `reg_open_firewall()` masking failures** — The `&&`-chain between `firewall-cmd` commands masked failures under `set -e`, silently setting `_reg_fw_opened=1` even when sudo failed.
- **Fix OSUS poll loop timeout** — The TUI upgrade dialog now checks both `availableUpdates` and `conditionalUpdates`, reducing the poll wait from 30s to 10s max.
- **Fix `trust_root_ca()` unnecessary sudo** — The `diff` comparing the CA cert against the system trust store is a read-only operation; removed sudo from this check.
- **Fix TUI login contaminating kubeconfig** — The TUI "Login" menu now uses a throwaway kubeconfig copy so `oc login` tokens don't contaminate the original admin kubeconfig, preventing "Unauthorized" errors after token expiry.
- **Fix upgrade path hint messages** — Context-aware messages now distinguish "upgrade to at least X first" (when below entry point) from "version may not be in this channel" (when above).
- **Fix `butane` installed to system path** — `day2-config-ntp.sh` now installs `butane` to `~/bin` instead of requiring sudo for `/usr/local/bin`.
- **Fix `install` script hanging on unknown flags** — Switched option parsing from `if/elif` to `case` with proper `shift`/`break` for unknown flags.

---

## [1.2.1](https://github.com/sjbylo/aba/releases/tag/v1.2.1) - 2026-08-04

Cluster upgrade workflow, TUI v2 rewrite, primed bundles, accumulated signatures, and air-gap transfer improvements


### Added

- **Bundle optional extra CLIs for air-gap** — `aba save` and `aba bundle` now download virtctl, kn, tkn, helm, opm, argocd, and roxctl (soft-fail so flaky CDNs never block transfer). On the disconnected side, `aba load` installs any extras already present. Extras are excluded from everyday `aba` installs to keep startup fast.
- **Primed workflow commands** — New `aba prime` and `aba deploy` commands for pre-staged day-2 manifests in fully disconnected environments.
- **Cluster upgrade support (BETA)** — `aba upgrade` orchestrates disconnected OCP upgrades: mirrors target version images, applies signatures, manages OSUS channel changes, and monitors the upgrade. Supports `--dry-run`, `--dry-run --shell` (machine-readable), `--force`, and `--allow-not-recommended` flags.
- **Guided dependency chains** — `aba upgrade` offers to run `day2-osus` first if OSUS is not installed; `day2-osus` offers to run `day2` first if needed.
- **Cluster-resources backup** — Each `oc-mirror` sync/save/load backs up the `cluster-resources/` directory (last 5 retained) for rollback safety.
- **Accumulated release signatures** — ABA maintains a merged `signature-configmap-merged.json` across syncs so intermediate-version signatures are never lost.
- **Mirror operation summaries** — `aba sync`, `aba load`, and `aba mirror install` now show a summary of what succeeded at the end of each operation.
- **Post-install summary banner** — Successful cluster installs display cluster name, version, type, platform, API endpoint, and context-aware next steps.
- **TUI: Cluster upgrade dialog** — Interactive upgrade version picker with z-stream/minor grouping, OSUS graph validation, conditional version warnings, and force toggle.
- **TUI: Feedback menu** — "Feedback / Issues" menu item in all modes links to GitHub Issues and Discussions.
- **TUI: Execution mode persistence** — Execution mode (interactive/non-interactive/TUI) and oc-mirror retry count are saved to `~/.aba/config` across sessions.
- **TUI: ImageSet Configuration UX** — Improved operator selection dialog with clearer labels, inline help, and catalog refresh hint.
- **CONTRIBUTING.md** — New contributor guidelines for reporting issues and submitting code.

### Changed

- **`aba load` preflight shows transfer summary** — Before unpacking, `aba load` prints what the transfer contains (OCP version, operator catalogs, registry type) so operators know what they're about to apply.
- **User-facing messages hide internal paths** — `aba_info` messages now show "Cluster state saved/removed" instead of exposing `~/.aba/` internal paths. Internal paths moved to `aba_debug`.
- **`aba refresh` single prompt** — Refresh flow asks one confirmation instead of two; the second prompt displays what was auto-answered.
- **TUI: mode switching returns to top-level menu** — Switching modes from the Advanced menu now returns to the correct main action menu instead of staying in Advanced.
- **TUI: startup wait message** — Removed misleading "(Ctrl-C to abort)" from `aba startup` wait messages; Ctrl-C handling still works gracefully.
- **OSUS help tip** — `aba upgrade --help` now explains OSUS benefits, prerequisites, and how to install it.

### Fixed

- **Fix `externalize_cluster_state()` conditional sourcing** — The normalize functions were conditionally skipped when variables (e.g. `platform`) were already set by the Make/aba.sh environment, allowing stale `machine_network` values from `aba.conf` to leak into `state.sh`. Now both normalize functions are always sourced unconditionally so `cluster.conf` values take precedence.
- **Fix stale transfer metadata on `aba load`** — Leftover ISC/metadata from a prior upgrade transfer caused false digest-checksum mismatches when loading a non-upgrade transfer. Stale files are now cleared before unpacking.
- **Fix stale `ansible_runner_instance` blocking mirror-registry** — An interrupted `mirror-registry` install or uninstall left its internal Ansible container behind, causing all subsequent `mirror-registry` calls to fail with "container name already in use". Now consistently cleaned up before every `mirror-registry` invocation (local and remote install/uninstall).
- **Fix upgrade graph classification crash** — `set -e` killed `--dry-run --shell` silently when OSUS graph returned zero versions (empty `_has_graph` subshell exit code 1).
- **Fix signature loss across syncs** — `oc-mirror` regenerates `signature-configmap.json` from scratch each run, losing intermediate-version signatures. ABA now merges into a separate `signature-configmap-merged.json` that accumulates across syncs.
- **Fix OSUS stabilization wait** — Increased post-OSUS-install wait from instant to 15s+5m with `Progressing=False` check, preventing premature upgrade attempts.
- **Fix upgrade early abort** — `aba upgrade` now checks the OSUS graph before running `day2`, failing fast with a clear error if the target version is unreachable.
- **Fix `--dry-run --shell` offers unreachable versions** — Mirrored versions not in the OSUS update graph are now filtered out instead of being shown as available upgrades.
- **Fix `ssh_key_file` tilde expansion** — Literal `~` in `ssh_key_file` and `data_dir` config values is now correctly expanded at use time, not at write time.
- **Fix `day2` oauth-proxy race** — `aba day2` now waits for the `oauth-proxy` imagestream before checking the trust CA, preventing transient `ServiceUnavailable` errors.
- **Fix "No Upgrades" dialog always showing** — TUI mirror upgrade prep dialog incorrectly showed "No Upgrades on candidate" even when own-channel versions existed (stale unused variable).
- **Fix internet check resilience** — Shorter failure TTL and longer curl timeout reduce false "no internet" detection on slow connections.

### Community

- Thanks to **Mateusz Slugocki** (@mateuszslugocki) for the feature ideas that led to the `--primed` bundle workflow.

---

## [1.2.0](https://github.com/sjbylo/aba/releases/tag/v1.2.0) - 2026-07-25

VIP auto-allocation, auto DNS/NTP infrastructure, air-gap transfer guardrails, omr vendor (beta), and VMware reliability fixes.


VIP auto-allocation, auto DNS/NTP infrastructure, air-gap transfer guardrails, omr vendor (beta), and VMware reliability fixes.

### Added

- **VIP auto-allocation** — Multi-node clusters get API/Ingress VIPs auto-allocated from the machine network when ABA manages DNS, eliminating manual VIP assignment.
- **VIP collision detection** — ABA detects IP conflicts (ARP probe) before cluster install and aborts with a clear message rather than proceeding with conflicting addresses.
- **Auto DNS/NTP infrastructure (`aba setup dns/ntp`)** — New commands configure dnsmasq and chronyd on the bastion. Per-cluster DNS records (API, apps wildcard, nodes) are auto-managed at install time and removed on delete.
- **OMR registry vendor [BETA]** — New mirror registry option backed by the Go-based Quay mirror-registry rewrite (Quadlet-based, rootless). Supports custom credentials and remote install.
- **`aba show-operators`** — List all available operators from the cached catalog index without needing internet access.
- **TUI: Cluster Login Terminal** — New "L" menu item in Day-2 menu opens an interactive shell pre-logged into the selected cluster (KUBECONFIG exported, `oc` ready).
- **Air-gap transfer guardrails** — `aba load` aborts if no `mirror_*.tar` files exist, warns if `aba-transfer.tar` is missing, and offers to clean up large archives after successful load.
- **`aba setup/remove` CLI commands** — First-class CLI entry points for DNS and NTP infrastructure management (`aba setup dns`, `aba setup ntp`, `aba remove dns`, `aba remove ntp`).

### Changed

- **Bundle `--force` preserves oc-mirror state** — Only ABA-owned files (`imageset*.yaml`, `mirror_*.tar`, `aba-transfer*.*`, marker files) are removed; `working-dir/` is preserved across retries.
- **Stderr capture for diagnostics** — Internal commands (dig, curl, govc, virsh, skopeo, firewall-cmd, chronyd) now log stderr to `trace.log` via `aba_debug` instead of discarding it silently.
- **Split `verify-config.sh`** — Refactored into `resolve-vips.sh` (VIP allocation logic) and a validation-only `verify-config.sh` for cleaner separation of concerns.
- **Registry uninstall idempotent** — `aba uninstall` succeeds cleanly even when the registry is already removed or partially torn down.
- **`aba-transfer.tar` always created by `aba save`** — No longer conditional on bundle mode; always generated for consistent air-gap workflows.

### Fixed

- **Fix `externalize_cluster_state()` source order** — `normalize-aba-conf` now sourced before `normalize-cluster-conf`, so cluster.conf values correctly override aba.conf for cluster-specific settings. Previously corrupted `machine_network` in `state.sh` on multi-homed bastions.
- **Fix VMware CD-ROM NFS datastore race** — New `vmp_ensure_cdrom_connected()` detects when NFS-backed ISO fails to connect at VM power-on (transient NFS timeout) and recovers by force-connecting the device and resetting the VM.
- **Fix network auto-detection for bridge interfaces** — Correctly identifies the bastion's primary network on hosts using bridge interfaces (e.g. `br-lab`).
- **Fix ISO upload resilience** — Retry logic (`try_cmd`) and post-upload size verification prevent silent zero-byte ISO uploads from proceeding.
- **Fix CLI download race after version switch** — Downloads no longer skipped when `ocp_version` changes between operations (ADR-008 race guard).
- **Fix `_aba_manages_dns` check for SNO** — DNS record management now works for SNO clusters (check moved outside non-SNO block).
- **Fix destructive prompts default to "no"** — Interactive prompts for destructive operations (uninstall, delete VMs) now default to `[n]` instead of `[y]`, preventing accidental actions.
- **Fix ISO certificate expiry warning** — Users are now warned that ISO certificates expire after 24 hours.
- **Fix TUI: don't offer to skip release images when no operators configured** — Menu option hidden when irrelevant.

---

## [1.1.6](https://github.com/sjbylo/aba/releases/tag/v1.1.6) - 2026-07-18

Smart excl_platform guards, ISC generation rewrite, RFC 1123 domain normalization, and reliability fixes.


### Added

- **Smart `excl_platform` guards** — `aba save` and `aba upgrade` auto-exclude platform release images when they are already mirrored, avoiding redundant downloads. TUI offers to exclude when it detects the images are already present.

### Changed

- **ISC generation rewritten** — Imageset config generation is now atomic via Jinja2 templating + JSON data model, replacing the fragile shell script (`add-operators-to-imageset.sh` removed).
- **Output function naming** — `aba_info_ok` renamed to `aba_success`, `aba_warning` to `aba_warn` across the entire codebase for consistency.
- **`try_cmd()` reduced verbosity** — Success messages suppressed on first attempt (no retry = no message); quiet mode suppresses all output including success.

### Fixed

- **Normalize domain to lowercase (RFC 1123)** — Uppercase domain names in `aba.conf` or `cluster.conf` are automatically lowercased at runtime, preventing silent Kubernetes validation failures.
- **TUI DISCO reset dialog** — Reworded the "Switch to connected mode" confirmation so it accurately describes the effect (sync mode changes; registry and clusters are unaffected).
- **`try_cmd()` output to stderr** — Retry/success messages no longer contaminate stdout (broke piped commands).
- **`_fetch_cached` reliability** — Tighter curl timeouts, DNS retry on transient failure, better debug logging.

### Community

- Thanks to @Paymanmah for deployment feedback that drove the domain validation and documentation improvements.
- Thanks to @mateuszdrwal for collaboration on PR #31.

---

## [1.1.5](https://github.com/sjbylo/aba/releases/tag/v1.1.5) - 2026-07-16

Primed bundles (beta), TUI upgrade picker, catalog prefetch, RHEL 10 support, and improved UX


Primed bundles, TUI upgrade picker, catalog prefetch, RHEL 10 support, and improved UX

### New Features

- **TUI upgrade path picker** — Upgrade menu now queries available versions from the mirror registry and validates them against the Cincinnati upgrade graph, showing only safe upgrade targets.
- **Catalog prefetch for next minor** — Background pre-download of operator catalogs for the next OCP minor version (e.g. if on 4.21, prefetch 4.22 catalogs), prioritizing the `redhat` catalog.
- **`aba transfer-info`** — New command to show transfer tar contents, metadata, and cluster directory summary.
- **Suggest `aba unstick` on install failure** — When cluster install fails with stuck pods, the error message now suggests running `aba unstick` as a recovery step.
- **Container image workflow** — Containerfile and documentation for running ABA inside a container for disconnected deployments.
- **`aba bundle --primed` (beta)** — Bundle fully primed cluster directories (with ready-to-deploy `install-config.yaml` and `agent-config.yaml`) alongside the mirror data. On the disconnected side, primed clusters install immediately without regeneration — ready for pre-baked ISOs or automated deployment pipelines. Supports mixed bundles with both primed and unconfigured clusters.

### Improvements

- **RHEL 10 support** — RHEL 10 and CentOS Stream 10 added as supported platforms in documentation and prerequisites.
- **Clarified sudo requirements** — Documentation now emphasizes that ABA runs as a normal user with `sudo` for system operations; root is optional, not required.
- **Context-aware next steps** — `aba load`, `aba save`, and `aba sync` now show condensed, context-appropriate hints (e.g. suggests `day2` + `upgrade` for upgrade loads, or `aba cluster` for new installs) with consistent coloring.
- **TUI: smart DISCO menu focus** — After a state-changing action (e.g. `load`), the menu cursor automatically moves to the logical next step (e.g. "Install cluster").
- **TUI: day2 offer after load** — TUI offers to run `aba day2` immediately after loading images, since it's always the next step.
- **TUI: improved upgrade UX** — Clearer wording, cancel hints, and better dialog flow in the upgrade workflow.
- **Agent wait timeout increased to 5 min** — Accommodates slower VM boot times across all platforms.
- **Skip agent wait on install retry** — When `aba install` is retried after the agent was already detected, the agent wait is skipped.
- **`aba unstick` refactored** — Single-pass pod detection with generic status matching replaces a hardcoded status list.
- **`try_cmd()` retry consolidation** — Common retry logic extracted into a shared `try_cmd()` function, reducing duplication across scripts.
- **Candidate-exclusive version discovery** — `aba ocp-versions` now shows candidate channel versions that are not yet in the fast channel.
- **README: abatui mentioned alongside aba** — Workflow entry points now mention `abatui` as an alternative.
- **README: bare-metal example** — Comprehensive bare-metal configuration example with network diagram, DNS records, and pre-flight checklist.
- **`ocp_version` semantic separation** — `ocp_version` in `aba.conf` is now strictly "user intent" (what to install), cleanly separated from `ocp_version` in `state.sh` (what the mirror currently holds).

### Bug Fixes

- **Fix ODF operator set missing `ocs-tls-profiles`** — Added `ocs-tls-profiles` to `operator-set-odf`, fixing ODF installation failures on recent OCP versions.
- **Fix catalog extraction retry** — Transient Podman "no such container" errors during catalog extraction now trigger automatic retry instead of aborting.
- **Fix Docker registry image download path** — Corrected source path in `download-docker-reg-image.sh`.
- **Fix `--primed` bundle symlink restoration** — EXIT trap now restores the exact original symlink targets (e.g. `mirror/mirror.conf` vs `../vmware.conf`) instead of using a generic `../$name` pattern.
- **Fix `--primed` mirror.conf exclusion** — Resolved `mirror.conf` copies in primed cluster directories are no longer excluded from the tarball when a local registry is installed.
- **Fix `.primed` guard on install-config.yaml** — Removed overly strict `.primed` guard that prevented `install-config.yaml` regeneration when cluster configs changed.
- **Fix `aba save` color output** — Removed stale `PLAIN_OUTPUT=1` export in `reg-save.sh` that suppressed all color output.

---

## [1.1.4](https://github.com/sjbylo/aba/releases/tag/v1.1.4) - 2026-07-11

Disconnected upgrade workflow, mirror state tracking, bare-metal write-usb, and 30+ bug fixes


### New Features

- **Disconnected upgrade transfer config** — `aba save` now creates an `aba-transfer.tar` transfer config containing the ImageSet Config, digest-pinned ISC, CLI binaries, and metadata. On the disconnected host, `aba load` unpacks the transfer config automatically. Transfer is now simply `cp mirror/data/*.tar` — no manual ISC or CLI copying needed. This is not an install bundle (`aba bundle`).
- **Mirror state tracking** — Mirror operational state (`ocp_version`, `last_action`, `last_action_at`) is now tracked in per-mirror `state.sh` files. Previously, `reg-load.sh`/`reg-sync.sh` wrote the loaded version back to `aba.conf`, overwriting user intent with operational fact. State is now cleanly separated from configuration.
- **`aba write-usb`** — New command for bare-metal installs that displays ISO details (path, size, SHA256), lists block devices with mount point warnings, refuses system disks, and shows the exact `dd` command before executing. Improved bare-metal guidance throughout the install flow.
- **`aba unstick`** — New command to bounce not-ready pods during stuck cluster installs. Detects pods in error states (`CrashLoopBackOff`, `ImagePullBackOff`, `ContainerStatusUnknown`, `Init:*` prefixed states) and deletes them to trigger rescheduling.
- **KVM connection pre-flight** — TUI connection test now verifies KVM storage pool exists and is writable (with free space shown) and that the network bridge exists (with link state).
- **`ask()` auto-answer modes** — `--auto-yes` and `--auto-no` flags decouple the interactive default from the non-interactive (automation) response, allowing safe defaults for humans with automatic proceed for scripting.
- **`--lite` alias** — `aba bundle --lite` accepted as synonym for `--light`.

### Improvements

- **Upgrade `--force` tolerates warnings** — `aba upgrade --force` now adds `--allow-upgrade-with-warnings` to bypass transiently degraded operators, matching the intent of forcing an upgrade. Prominent warnings added about `--force` not being for production.
- **Upgrade `--force` bypasses admin ack** — `--force` now skips the interactive `AdminAckRequired` prompt for cross-minor upgrades, enabling fully automated upgrade workflows.
- **Rename `--target-version` to `--upgrade-to`** — The CLI flag and config variable (`ocp_version_target` → `ocp_upgrade_to`) are renamed to unambiguously indicate upgrade intent. Old names are not accepted (clean break).
- **`aba-transfer.tar` always includes ISC** — The transfer config is now created for all save operations (not just upgrades), ensuring incremental saves (e.g. `additionalImages`) transfer the correct ISC to the disconnected host.
- **TUI: Prepare Upgrade (beta) label** — The upgrade workflow menu item is labeled as beta to set expectations.
- **TUI: upgrade hints point to Prepare Upgrade (U)** — Instead of directing users to manually edit ISC → sync → day2, the hint points to the guided Prepare Upgrade flow.
- **TUI: improved DISCO bundle wizard** — Cleaner no-archives path (loop with "Check Again" / "Exit"), tighter payload summary, back-navigation to local/remote choice.
- **TUI: remember execution mode** — The confirm-and-execute dialog highlights the user's previous choice (Terminal / Terminal auto-answer / TUI).
- **TUI: improved Install Cluster dialog** — Shows "VMware/ESXi" (not "vmw"), "sno (single node)" shorthand, "MAC template" instead of "MAC prefix".
- **Cleaner output** — Condensed post-load/sync hints, suppressed next-step hints in TUI mode, cleaner oc-mirror log output, simplified bundle messages.
- **`aba install` idempotent** — Running `aba install` on an already-installed cluster now exits cleanly with guidance instead of cascading through the dependency chain.
- **`run_once()` debug logging** — Comprehensive `aba_debug` logging at all key decision points (TTL expiry, lock contention, wait timeout, reset) with full command strings for troubleshooting.
- **Improved `--help` text** — Rewritten `aba cluster --help` with structured layout, examples, and SSOT reminder. `-y` description updated to "Answer yes to all prompts" across all help files.
- **Post-install instructions mention TUI** — Users see "aba (or abatui)" in bundle instructions.
- **Default `reg_host` to local hostname** — New mirror installs default `reg_host` to the machine's hostname instead of the generic "registry".
- **`govc` only downloaded for VMware** — CLI Makefile and `ensure_govc()` skip `govc` download/install when `platform` is not `vmw`.

### Bug Fixes

- **Fix state.sh overriding `ocp_version` after upgrade** — `_state_override_mirror()` no longer exports `ocp_version` from `state.sh`, which after an upgrade sync held the TARGET version and clobbered the `aba.conf` intent. This caused CLI version mismatch errors ("openshift-install version does not match aba.conf") and broken ISC upgrade-path generation.
- **Fix CLI binary permissions** — Added `--no-same-owner` to all `tar` extractions and `chmod a+rx` for `oc-mirror` and `govc` to prevent UID/GID leaks from third-party tarballs. Previously, `oc-mirror` could extract as `984:984` with mode `rwxr-----`, making it unexecutable by non-root users.
- **Fix state override from cluster directory** — `normalize-mirror-conf()` now follows the `mirror.conf` symlink to resolve the actual mirror directory name, fixing silent state override failures when called from a cluster directory.
- **Fix state.sh silent overwrites** — Registry re-install now aborts if an ABA-managed registry is already installed (prevents orphaning). `reg_detect_existing()` aborts instead of silently deleting state when registry is unreachable.
- **Fix config file `#` in values** — Config parser no longer truncates values containing `#` (e.g. registry passwords like `abc#def`). Single/double-quoted values are extracted verbatim; only unquoted values treat whitespace-preceded `#` as a comment.
- **Fix `ask()` interactive logic (Bug #1024)** — The ask function's interactive path was completely inverted: for `ask -n`, typing "y" returned NO and typing "n" returned YES. Rewritten so return 0 always means "yes/proceed".
- **Fix SSH connection drops** — Added `ServerAliveInterval` to SSH config to prevent long-running connections from being dropped by intermediate firewalls.
- **Fix catalog image corruption** — Keep catalog images cached to prevent "layer not known" errors from podman garbage-collecting layers mid-operation.
- **Fix `day2.sh` CatalogSource wait** — Per-PID exit code collection replaces bare `wait`, so a failing CatalogSource correctly aborts `day2` instead of being silently swallowed.
- **Fix broken regcreds symlink** — Skip broken `regcreds` symlink for connected clusters instead of erroring out.
- **Fix bare-metal CIDR prefix** — `prefix_length` split moved outside the platform conditional so it's always exported, fixing bare-metal cluster installs.
- **Fix `govc` transient failures** — Retry `govc` commands on transient vCenter `TaskInProgress` conflicts.
- **Fix `aba delete` cleanup visibility** — Removed `2>/dev/null` from `make clean` in delete so cleanup failures are visible.
- **Fix TUI SSH deadlock** — Set `StrictHostKeyChecking=accept-new` and `BatchMode=yes` for libvirt connection tests, preventing host-key prompts from deadlocking the TUI.
- **Fix ISC hint crash in bundle mode** — ISC hint guard no longer crashes with `exit 1` when running inside a bundle workflow.
- **Fix stale ISC on incremental save** — Non-upgrade incremental saves now include the ISC in `aba-transfer.tar`, preventing `aba load` from using a stale local ISC that silently skips images.

### Known Issues

- **ISC upgrade mode broken by state.sh override** — After an upgrade sync, re-viewing or regenerating the ImageSet Config may produce a non-upgrade ISC (`minVersion == maxVersion`) because `state.sh` now holds the target version. Workaround: ensure `aba.conf` holds the correct source version before running Prepare Upgrade. A fix using `ocp_upgrade_from` in `state.sh` is planned.
- **`aba day2` / `aba day2-osus` fails after cross-minor upgrade** — The OSUS channel is derived from `aba.conf`'s `ocp_version` (the install version), not the cluster's actual running version. After a cross-minor upgrade (e.g. 4.20 → 4.21), the script tries to set the old channel. Workaround: manually run `oc adm upgrade channel fast-4.21` (or appropriate channel).

---

## [1.1.3](https://github.com/sjbylo/aba/releases/tag/v1.1.3) - 2026-07-01

Bug fix for upgrade path validation


Bug fix for upgrade path validation

### Bug Fixes

- **Fix upgrade path validation crash** — Fixed a bash syntax error in `verify_upgrade_path_exists` where a line continuation (`\`) followed by a comment caused a pipe parse error, breaking upgrade path checks in air-gapped mirror workflows.

---

## [1.1.2](https://github.com/sjbylo/aba/releases/tag/v1.1.2) - 2026-07-01

Operator catalog refresh


### Improvements

- **Pre-release operator catalogs** — `tools/refresh-catalog-indexes.sh` now auto-detects and downloads pre-release catalogs (4.23, 5.0) by probing `registry.redhat.io` for the immediate next minor version beyond the latest GA release. Pre-release catalogs are always re-downloaded (content changes frequently) and use a relaxed operator threshold (`MIN_OPERATORS_PRERELEASE=10`).
- **Updated shipped catalog indexes** — Refreshed all operator catalog indexes; added 4.23 and 5.0 pre-release catalogs for TUI operator browsing.

---

## [1.1.1](https://github.com/sjbylo/aba/releases/tag/v1.1.1) - 2026-06-30

Upgrade robustness, RC/EC pre-release support, catalog performance, TUI hardening, and 80+ bug fixes


Upgrade robustness, RC/EC pre-release support, TUI hardening, catalog performance, and 80+ bug fixes

### New Features

- **RC/EC pre-release version support** — Full support for pre-release OpenShift versions (e.g. `4.22.0-rc.1`, `4.23.0-ec.2`). CLI tools download from `ocp-dev-preview/` paths; TUI wizard and menus handle pre-release version strings correctly.
- **Network auto-detection** — DNS, gateway, and machine network auto-detected at cluster creation time from the host's active interface, instead of at `aba.conf` creation. Existing `cluster.conf` files also get auto-detected values when missing.
- **`aba cluster-version`** — Quick TCP probe to check if a cluster's API is reachable, plus display the cluster's current version without a full `oc` login.
- **Pre-flight version check** — Validate that the source OpenShift version exists in the target channel's Cincinnati graph before running `oc-mirror save/sync`, preventing wasted time on impossible upgrade paths.
- **Upgrade version picker** — TUI upgrade menu queries available versions from the mirror registry and validates them against the Cincinnati upgrade graph before allowing selection.
- **Auto-detect upgrade target from mirror** — `aba upgrade` automatically detects the target version from mirrored release images when no `--to` is specified.
- **Semver-aware version resolution** — Version comparisons and resolution now handle pre-release suffixes (`-rc.N`, `-ec.N`) correctly throughout the codebase.
- **Config drift detection** — Warn when `mirror.conf` or `cluster.conf` values diverge from the installed state (e.g. `reg_host` changed after registry install).
- **`--upgrade-to none`** — Clear the upgrade target version via CLI (`aba --upgrade-to none`) or TUI ("Clear target" option in the upgrade picker).
- **Dynamic oc-mirror URL** — Download URL and version displayed during mirror operations; adapts to the installed OCP version.

### Improvements

- **Structured upgrade pre-flight checks** — Replace brittle string-grepping of `oc adm upgrade` output with structured `ClusterVersion` condition checks (`Failing`, `Upgradeable`, `Progressing`) and `availableUpdates` JSON validation. Clear, actionable error messages with links to Red Hat documentation.
- **Day-2 CA certificate handling** — Detect when the registry CA certificate has changed and append the new CA to the cluster trust bundle (preserving the old CA), preventing `ImagePullBackOff` after registry reinstall.
- **Cluster channel auto-alignment** — `aba day2` automatically sets the cluster's update channel to match `ocp_channel` from `aba.conf`, fixing OSUS graph mismatches when mirrored channel differs from cluster default.
- **Registry SSH pre-flight** — Quay install pre-flight now verifies SSH to localhost, auto-starting `sshd` and configuring keys if SSH fails.
- **TUI upgrade gate dialog** — Word-wrap `oc adm upgrade` output in the upgrade gate dialog for readability; auto-size dialog dimensions.
- **TUI performance** — Eliminate 4-5 second pause on menu return by refactoring mirror recheck to avoid redundant registry probes.
- **Input validation hardening** — 15+ input validation bugs fixed across core scripts and TUI (metacharacter escaping, path validation, format checks).
- **Upgrade safety** — TUI pre-flight gate check rejects downgrades and validates upgrade path before proceeding.
- **Validate upgrade target** — Validate upgrade target version against the channel's Cincinnati graph before `oc-mirror save/sync` operations.
- **Minimum disk reduced** — Minimum disk space requirement reduced from 200 GB to 150 GB.
- **Combined pre-flight** — Internet connectivity and pull-secret checks combined into a single pre-flight for save/sync operations.
- **Disk-space warning** — Disk-space check during `reg-save` changed from abort to warning, allowing the user to proceed.
- **Dynamic vSphere label** — Preflight dialog dynamically shows "ESXi" or "vSphere" based on detected platform.
- **README documentation** — Expanded TUI section, added proxy mode documentation, RC/EC pre-release docs, and fixed broken table/commands.
- **Kubeadmin password masked** — `show_error()` output masks the kubeadmin password to prevent accidental exposure in logs.
- **Catalog download performance** — Skopeo content-layer digest probe (~1s) skips the full podman pull + extract pipeline (~15s/catalog) when catalog data hasn't changed. Repeat `aba mirror isconf` drops from ~39s to ~1.3s. Works across all architectures (amd64, s390x, arm64, ppc64le).
- **Catalog image cleanup** — Catalog container images removed after extraction, saving ~1-2 GB per catalog on disk.

### Bug Fixes

- **ESXi variable leak (Bug #618)** — Clear inherited `GOVC_DATACENTER` and `GOVC_CLUSTER` on standalone ESXi detection, preventing `govc` failures when switching between vCenter and ESXi targets.
- **State override robustness** — State override uses `clusterstate` symlink instead of glob matching, preventing stale state leaks.
- **`replace-value-conf` hardening** — Multiple fixes: auto-quote shell metacharacters, handle tilde in values, correct `-v ''` (empty value) behavior, upsert mode for new keys, comment-out on empty value instead of clearing.
- **Security: config input injection (Bug #405)** — Block backtick, dollar sign, and backslash in TUI config inputs to prevent shell injection.
- **Robust `aba delete` (Bugs #317, #465, #470)** — Kill orphaned monitor processes, handle corrupted state directories, clean stale ISO files.
- **`--type` flag (Bug #313)** — `--type` flag now updates existing `cluster.conf` instead of being ignored.
- **Atomic Docker image save** — `docker-reg-image.tgz` saved atomically to prevent corruption from interrupted writes.
- **Catalog container leak** — Prevent catalog containers from leaking as running processes after index extraction.
- **Skip Quay tarball for Docker** — Skip Quay tarball extraction when `reg_vendor=docker`.
- **Auth backup override (Bug #919)** — Fix `auth.backup` override that could overwrite valid credentials during sync preflight.
- **Conditional update gate (Bug #889)** — Handle `AdminAckRequired` and other conditional update gates in `cluster-upgrade.sh`.
- **DNS/NTP normalization** — Normalize space-separated and tab-separated DNS/NTP input to commas.
- **Pull secret JSON validation (Bug #497)** — Validate JSON format when using an existing pull secret file.
- **DISCO wizard gate (Bugs #571, #880)** — Wizard stays open when install is cancelled; gate drops correctly to action menu on failure.
- **DISCO menu cursor (Bug #886)** — Menu cursor starts on correct item (View ISC) instead of Install Registry.
- **Internet pre-check (Bug #333)** — Pre-check internet connectivity before allowing DISCO-to-Connected mode switch.
- **Upgrade dry-run error (Bug #508)** — Show actual error message when upgrade dry-run fails instead of generic failure.
- **Registry vendor refresh (Bug #516)** — Refresh registry vendor from `mirror.conf` in TUI Settings menu.
- **Operator basket detection (Bug #509)** — Detect operator basket content changes, not just size.
- **Upgrade target persistence (Bug #512)** — Don't persist upgrade target version before user confirms.
- **MAC validation (Bug #514)** — Don't clear all MACs on single validation error.
- **Upgrade cancel (Bug #511)** — Clear target version on Cancel in upgrade manual entry.
- **Day-2 platform message (Bug #515)** — Show platform-appropriate message in Day-2 Startup.
- **Mirror reinstall dialog (Bug #306)** — Show reinstall dialog when mirror is installed but unverified.
- **Bundle path validation (Bug #413)** — Validate bundle path rejects single quotes.
- **Page-1 edits (Bug #506)** — Preserve page-1 wizard edits across `_cluster_generate_defaults` regeneration.
- **Externalized cluster support (Bugs #524, #526)** — `_day2_status()` and related functions use `cluster_kubeconfig()` for externalized clusters.
- **Config comment stripping (Bugs #523, #519)** — Strip inline comments in cluster config drift detection.
- **Install-complete marker (Bug #528)** — Back up `.install-complete` marker and check externalized kubeconfig in auto-detect.
- **Pipefail leak (Bug #525)** — Remove `pipefail` leak from `fetch_all_versions()`.
- **Mirror reg port (Bugs #479, #441)** — Fix mirror registry port parsing; TUI rejects IP address for `reg_host`.
- **VM resources display** — VM resources page shows memory and disk values with correct units.
- **ISC stale cache** — Eliminate stale mirror cache after failed operations and wizard version changes.
- **Dialog spacing** — Consistent dialog spacing via smart `\n<space>` wrapper in `dlg()`.
- **`show_help` blank line (Bug #936)** — Blank line in help text no longer breaks the Interfaces page.
- **`aba tui` guard** — Prevent calling `aba tui` directly (use `abatui` instead).
- **Gateway shift bug** — Fix gateway IP shift when switching between cluster configurations.
- **Stale `ocp_version` in bundle** — Fix stale OCP version in bundle prerequisites.
- **ISC regeneration visibility** — ISC regeneration errors now visible to the user instead of silently swallowed.
- **`run_once` TUI fix** — Skip `run_once` self-healing validation for TUI background checks.
- **Pull-secret diagnostics** — Improved pull-secret mismatch diagnostics with user-facing paths.

---

## [1.1.0](https://github.com/sjbylo/aba/releases/tag/v1.1.0) - 2026-06-15

Major new TUI v2, vSphere preflight, improved upgrade workflow, and reliability improvements


### New Features

- **TUI v2** — Complete rewrite of the interactive terminal UI with shared library (`tui-lib.sh`), wizard mode for guided setup, advanced menu for power users, in-terminal command execution with retry on failure, operator browsing with instant catalog indexes, and dynamic state display in menu titles.
- **vSphere Preflight Validation** — Multi-layer pre-install checks for vSphere environments: TCP/TLS connectivity, authentication, resource existence (datacenter, cluster, datastore, network, resource pool, folder), write-access privilege verification, and DVS-nested network resolution. Emits per-check `[OK]/[FAIL]/[INFO]` report with warning/error counters. Supports both vCenter and standalone ESXi hosts. (@mateuszslugocki)
- **Externalized state management (ADR-007)** — Mirror and cluster state persisted to `state.sh` files, enabling state-aware normalization, automatic detection of background-completed clusters, and directory recreation from state.
- **Pre-built operator catalog indexes** — Ship catalog index files for the latest 6 GA OCP versions, enabling instant operator browsing in the TUI without network access.
- **Smart `starting_ip` default** — Compute starting IP from the machine network CIDR instead of using a static placeholder.
- **Smart catalog refresh** — `tools/refresh-catalog-indexes.sh` now compares the actual operator content digest (not the whole image digest) to detect real operator updates and avoid false re-downloads from base-image security rebuilds.
- **AI/ML operator set** — New `op_sets=ai` option bundles GPU Operator, Node Feature Discovery, SR-IOV, Kueue, cert-manager, and ServiceMesh for AI/ML workloads.
- **Cluster config CLI flags** — New `--host-prefix`, `--master-prefix`, and `--worker-prefix` flags for `aba cluster`.

### Improvements

- **Install script UX** — Styled sequential output with green checkmarks, bold banner, actionable error messages showing the failed command and retry instructions. Git clone progress noise suppressed.
- **CLI version tracking** — `cli/Makefile` and `templates/Makefile.cluster` now rebuild binaries automatically when `ocp_version` changes in `aba.conf`. Stale `openshift-install-mirror` binaries are detected and re-extracted.
- **Quay password validation** — Reject backtick, double-quote, single-quote, and dollar sign characters that break the upstream `mirror-registry` installer. Validated in both CLI (`verify-mirror-conf`) and TUI.
- **CLI flag targeting with `--name`** — `--ntp`, `--dns`, `--gateway`, `--domain`, and `--machine-network` flags now correctly target the named cluster's `cluster.conf` instead of the current directory.
- **TUI lock contention** — Offer to terminate an existing TUI session when the lock is already taken.
- **vSphere folder path** — Automatically append `cluster_name` to vSphere folder path for OCP 4.21+ compatibility.
- **vSphere object validation** — Verify vSphere objects (datacenter, network, datastore, etc.) exist during `vmware.conf` validation with `govc find`.
- **Firewall port cleanup** — Close registry firewall port on `aba uninstall`.
- **CLI tarball corruption recovery** — Detect and re-download corrupt CLI tarballs instead of failing silently.
- **Hardened `replace-value-conf`** — Escape sed/grep metacharacters to prevent config corruption with special-character values.
- **`run_once` surgical kill** — `_kill_id` preserves `cmd.sh` across TTL expiry instead of killing sibling processes.
- **Trace file size guard** — Prevent 29GB trace files when stdout is piped.
- **`aba delete` cleanup** — Now runs `make clean` to remove stale ISO files and build artifacts in addition to deleting VMs.
- **Upgrade CLI binaries** — `aba -d mirror save` downloads CLI binaries for the target version in parallel (via `run_once`), with copy instructions for disconnected upgrades.
- **Cluster creation pipeline** — All `cluster.conf` variables (`mac_prefix`, `ssh_key_file`, `mirror_name`, `hostPrefix`, `master_prefix`, `worker_prefix`) now flow correctly through `aba cluster --name` creation.
- **Bundle ISC protection** — Bundled `imageset-config.yaml` is preserved on the disconnected side until `aba load` completes, preventing ISC regeneration mismatch.
- **v4.22 operator catalogs** — Shipped catalog indexes updated to include OCP v4.22.

### Bug Fixes

- **ESXi detection failure** — `normalize-vmware-conf()` failed to detect standalone ESXi because template defaults (`GOVC_DATACENTER=Datacenter`) caused `govc about` to error out before the HostAgent check could match. All subsequent `govc` commands then failed with "Datacenter not found".
- **ESXi network validation** — Use `host.portgroup.info` instead of `govc find` for network validation on standalone ESXi, where `govc find` may not list all port groups.
- **DNS misconfiguration is fatal** — Reverted DNS checks to `aba_abort` (exit immediately) instead of warning-and-continue.
- **CLI download race condition** — Fix concurrent tarball download corruption and allow `aba delete` without triggering CLI download.
- **`set -e` crash prevention** — Replace `[ ] && cmd` patterns with `if/then/fi` across core scripts to prevent silent crashes under `set -e`.
- **Normalize truncation** — Remove awk field-width bug that truncated long config values.
- **Platform toggle persistence** — TUI platform toggle (`vmw`/`kvm`) now correctly persists to `aba.conf`.
- **Two-tier cert hostname check** — Registry reinstall validates both short and FQDN hostnames against the existing certificate.
- **Orphaned catalog containers** — Use EXIT trap to prevent container leaks during catalog index downloads.
- **MAC prefix uppercase** — Fix MAC address prefix generation to use uppercase hex consistently.
- **TUI auth credential destruction** — Prevent TUI background prefetch from overwriting mirror authentication credentials.
- **TUI SIGPIPE race** — Prevent race condition in `isconf` background tasks that could cause spurious pipe errors.
- **Bundle load failure** — Bundled ISC was regenerated from local config on disconnected side (missing `ocp_upgrade_to`), causing "no release images found" during `oc-mirror load`.
- **Quay `reg_port` ignored** — Mirror-registry install was ignoring custom `reg_port` setting.
- **`make-bundle.sh` crash** — `local` keyword used outside a function caused bash error on bundle creation.
- **Upgrade admin-ack** — Improved guidance when `Upgradeable=False` condition blocks upgrade.
- **Upgrade dry-run** — Always lists available versions; relaxed health check to avoid false blockers.
- **Mirror symlink breakage** — Re-link mirror symlinks in `setup-cluster.sh` after `cluster.conf` creation updates the mirror path.
- **Pull secret hostname mismatch** — `aba register` now reconciles pull secret hostname with current registry configuration.

### Community

- **Mateusz Slugocki** (@mateuszslugocki) — vSphere preflight validation: 42 commits implementing multi-layer connectivity, authentication, resource existence, and privilege verification checks with comprehensive E2E test coverage.
- **Kamil Blaz** (@KamilBlaz) — Mermaid workflow diagram (#29), VM provider refactor with explicit KVM/vSphere contract.

### Added (Phase 10: MAC Auto-Discovery + Real-Hardware Vendor Validation)

- BMC-driven MAC auto-discovery: for nodes with `bmc_host_<node>` set,
  aba queries the BMC's Redfish EthernetInterfaces collection during
  preflight and populates or validates `mac_<node>`. See
  Troubleshooting.md "MAC discovery" subsection for the operator runbook,
  the MAC-* error reference (MAC-03 through MAC-09), and the per-vendor
  validation status.
- New optional bmc.conf field: `mac_discovery_<node>=disabled` to opt
  out per-node (see templates/bmc.conf for usage).
- Real-HW E2E suite: test/e2e/suites/suite-bmc-mac-discovery.sh
  (iRMC-only in v1.1; stretch vendors deferred to v1.2).

### Behavior change (Phase 10)

An existing bmc.conf with operator-set `mac_<node>` values is now
validated against the BMC's EthernetInterfaces report on every preflight
run. A previously-working install can hard-fail at preflight with MAC-03
if the operator's MAC is on a NIC the BMC reports as LinkDown or
InterfaceEnabled=false. Remediation: cable the NIC, enable it in BMC
firmware, update `mac_<node>` to the currently-active NIC's MAC, or set
`mac_discovery_<node>=disabled` in bmc.conf to skip discovery for that
node.

### Deferred to v1.2 (Phase 10)

Real-hardware E2E validation for MAC discovery on Dell iDRAC, HPE iLO,
Supermicro X12/X13, and Lenovo XCC. The MAC discovery code path runs
against any DSP0266-compliant Redfish BMC and is exercised by mocked
tests (test/func/test-bmc-mac-discovery.sh) for all stretch vendors;
only iRMC has a passing real-HW gate in v1.1.

---

## [1.0.2](https://github.com/sjbylo/aba/releases/tag/v1.0.2) - 2026-05-07

New aba upgrade command, trace logging, bug fixes and reliability improvements


New `aba upgrade` command, trace logging, improved error recovery, and future OCP readiness.

### New Features

- `**aba upgrade` command** — Upgrade air-gapped OpenShift clusters via the local mirror registry. Idempotent (exit 0 when already at target), OSUS-aware (uses `oc adm upgrade --to` when a local update graph is detected), resumes monitoring if an upgrade is already in progress. Enriched `--dry-run` queries the mirror registry for available versions higher than current. Flags: `--to <version>`, `--skip-day2`, `--force`, `--dry-run`.
- `**aba show-op-sets` command** — List all available operator sets with their descriptions (parsed from `templates/operator-set-*`). Also available as `aba op-sets`.
- **Trace logging** — Every `aba` invocation captures full stdout+stderr to `~/.aba/logs/trace.log` for post-mortem debugging. Last 5 invocations are rotated (`trace.log.0` through `trace.log.4`).

### Bug Fixes

- **ISC regeneration guard** — `rm mirror/data/.created && aba -d mirror imagesetconf` failed to regenerate because bash `-nt` returns true when the right-hand file is missing. Fixed to explicitly check for `.created` absence.
- `**aba_warning` for user-edited ISC** — When the ISC was manually edited, ABA now warns and preserves edits instead of silently skipping regeneration.
- `**run_once` error recovery** — Add `.DELETE_ON_ERROR` to Makefiles that download files so partial/corrupt downloads are removed on recipe failure. Detect and clean zombie tasks (no exit file, lock free) caused by SIGKILL/OOM/crash. Close lock FD in `setsid` children (`9>&-`) so lock releases immediately. Show stderr tail + yellow recovery hint on failure: *"If this problem persists, re-run './install' from the ABA directory to clear the task cache."*
- **Upgrade flow hardening** — Always run `day2` before upgrade (signatures, IDMS, catalogs). Fix arch mismatch: use `uname -m` (`x86_64`) not Go-style (`amd64`) for release image tags. Add upgrade-already-in-progress preflight check.
- **VM delete guards** — `kvm-delete.sh` and `vmw-delete.sh` exit 0 early if config files are missing (nothing to delete). `kvm-delete.sh` only removes disk volumes, not cdrom ISO.
- **Remote Docker post-install race** — Add 3-attempt retry loop to handle timing race where registry hasn't loaded htpasswd yet. Display actual curl error instead of suppressing with `2>&1`.
- **Sigstore lookaside URLs** — Add `registry.redhat.io` and `registry.access.redhat.com` lookaside URLs so podman signature verification works when ABA's user-level `registries.d` config overrides system defaults.
- **Premature `data_dir` mkdir** — Env var is set early but the directory is only created immediately before oc-mirror runs, preventing empty trees on early abort.
- **Podman catalog error visibility** — Remove `2>/dev/null` from `podman pull/run/cp` commands; capture stderr and pass it to `aba_abort` so the root cause is visible.
- `**oc-command.sh` stdout pollution** — `grep` leaked matched lines to stdout and `aba_info` printed to stdout, corrupting captured command output (e.g. `aba run --cmd 'oc get ...'`). Fixed with `grep -q` and `>&2`.
- **Spinner and color loss after trace logging** — The `exec > >(tee ...)` for trace logging replaced stdout with a pipe, causing `[ -t 1 ]` to return false and disabling the spinner and all colored output. Fixed by saving the original TTY file descriptor before `exec tee` and using it for terminal detection.
- `**ABA_BUILD` stamp opt-in** — `pre-commit-checks.sh` only updates the build timestamp with `--update-build`, avoiding noisy diffs on every commit.

### Improvements

- `**--domain` CLI alias** — `--domain` is now accepted as a synonym for `--base-domain` / `-b`.
- `**.PRECIOUS: mirror.conf`** — Prevents `make` from deleting `mirror.conf` on recipe failure (`.DELETE_ON_ERROR` interaction).
- `**polkit` added to internal RPMs** — Required for Quay rootless registry install (`loginctl enable-linger`).
- `**aba delete --force`** — New `--force` flag removes the entire cluster directory after deleting VMs and stamp files, enabling clean re-creation without manual `rm -rf`.
- **CLI flag refactoring** — Extracted repeated `if cluster.conf else BUILD_COMMAND` pattern into shared `_set_cluster_conf()` helper, reducing ~120 lines of duplication across 15+ flag handlers.
- `**ensure_govc` / `ensure_virsh` in `_ensure_hv_ready`** — Hypervisor CLI tools are automatically ensured before VM operations.
- **Ctrl-C skip hints** — `cluster-startup` adds "(Ctrl-C to skip)" to nodes Ready, console, and cluster operators waits. NTP MCO wait reduced from 60s to 20s.
- **vmw-upload validation** — Validate ISO exists before upload, verify remote size after transfer.
- **README restructure** — New README layout with TUI screenshots, decision tree, dedicated Connected Installation section, operator-set documentation.
- `**macs.conf` documentation** — Added bare-metal MAC address assignment documentation to README (create `macs.conf` in cluster directory with one MAC per node per port).
- **Consecutive `aba_warning` lint** — New pre-commit check detects consecutive `aba_warning`/`aba_abort` calls that should be combined into multi-arg form.

### E2E Testing

- `**set -e` in e2e_run subshells** — Multi-command blocks now fail immediately on first error instead of silently continuing. Exposed and fixed multiple latent test bugs.
- **Cleanup safety** — Dispatcher and framework never `rm -rf` mirror directories; only check `.available` marker to detect stale registries.
- **Mixed cleanup strategies** — Suites exercise `aba reset --force`, `rm -rf`, and `aba clean` to simulate real user behavior.
- **ISC preservation tests** — New tests for back-to-back upgrades and user-edited ISC preservation.
- **Golden VM SSH key deployment** — Copy bastion's `id_rsa` keypair to golden VM instead of generating a new key, so VMs can SSH back to bastion for notification relay. Fail hard if bastion keypair is missing.
- **Upgrade test suites** — New `suite-upgrade` and `cluster-ops` upgrade tests exercise the full `aba upgrade` lifecycle including dry-run, OSUS, and monitoring.
- **DNS auto-detection** — Deploy manifest and pool infra improvements for DNS resolution on conN/disN hosts.
- **Framework improvements** — Adaptive polling, per-pool locks, hung-suite detection, colored banners, deploy manifest updates.

---

## [1.0.1](https://github.com/sjbylo/aba/releases/tag/v1.0.1) - 2026-04-26

Bug fixes and reliability improvements

### Bug Fixes

- **oc-mirror catalog digest pinning** - Workaround for oc-mirror v2 bug ([OCPBUGS-81712](https://issues.redhat.com/browse/OCPBUGS-81712)) where disk2mirror (load) tries to contact upstream registries for catalog tags even in air-gapped environments. ABA now captures image digests during `podman pull` and substitutes them into a temporary `imageset-config-digest.yaml` for all oc-mirror operations (mirror2disk/save, mirror2mirror/sync, disk2mirror/load). The bug only manifests on load, but pinning is applied uniformly for consistency. Transparent to the user; disable with `OC_MIRROR_PIN_CATALOGS=0`.
- **OSUS CSV cleanup** - `day2-config-osus.sh` now deletes stale ClusterServiceVersions during cleanup, preventing `ConstraintsNotSatisfiable` errors on retry.
- **s390x/ppc64le platform selection** - `install-config.yaml` template now forces `platform: none` for System Z and Power architectures (non-SNO), which only support user-provisioned infrastructure.
- **OSUS pre-flight check** - Removed `2>&1` from `oc get` command substitutions in pre-flight checks so stderr messages are visible for debugging and not captured into variables (causing false positives).
- **Bundle archive contents** - `VERSION`, `CHANGELOG.md`, and `LICENSE` now included in bundle archives.
- `**ABA_VERSION` corruption guard** - `pre-commit-checks.sh` now validates that `ABA_VERSION` is a semver string, catching merge conflicts that could overwrite it with a timestamp.
- `**day2-ntp` API unavailable after NTP config** - `day2-config-ntp.sh` now waits for all MachineConfigPools to finish updating (node reboots) before verifying chrony.conf and NTP sources. Previously, the script could exit while the MCO was still rebooting nodes, leaving the API server unreachable for the next command.
- **CLI flag loss via `aba cluster -n`** - When using `-n` (name-based) instead of `-d` (directory-based), 5 CLI flags (`num_workers`, `num_masters`, `vlan`, `ssh_key_file`, `mirror_name`) were silently lost because they weren't forwarded through the Makefile -> `setup-cluster.sh` -> `create-cluster-conf.sh` chain. Additionally, re-running `aba cluster -n` on an existing `cluster.conf` ignored all 13 cluster flags. Fixed by adding a `replace-value-conf` override block in `setup-cluster.sh` that applies CLI-passed values after initial generation.

### Improvements

- `**--mirror-name` flag** - New CLI flag (`aba cluster -n mycluster --mirror-name mymirror`) for named mirror (enclave) workflows. Writes `mirror_name=` to `cluster.conf`.
- **Removed `--proxy`/`--no-proxy` flags** - Dead flags replaced by `--int-connection` (`-I proxy`/`-I direct`/`-I disconnected`).
- `**register`/`unregister` help and docs** - `aba register -h` and `aba unregister -h` now show mirror help (was falling through to generic help). Added `register`/`unregister` to main command list in `aba -h`, added `--reg-port` example to README, fixed error messages to include `register` keyword. Added `OC_MIRROR_PIN_CATALOGS` to `~/.aba/config` template.
- **Graceful Ctrl-C handling** - `aba_wait_show` callers (shutdown, startup, NTP waits) now detect SIGINT/SIGTERM and print "Aborted" instead of "Timed out". Startup messages show actionable errors.
- `**is_bundle_mode()` helper** - New function in `include_all.sh` for clean bundle/DISCO environment detection. `cli-install-all.sh` now skips download waits in bundle mode.
- **Hardened `cli-download-all.sh`** - Added contract header, proper option parsing, `make` error handling, and tool name validation.
- **Reduced default retry counts** - Bundle save and example `--retry` values reduced from 7-8 to 2, matching typical network reliability.

### E2E Testing

- **Infra-owned `aba` binary on disN** - Deployed to `~/.e2e-harness/bin/aba` via `sync_dis_aba()`, ensuring cleanup always has access to `aba uninstall` regardless of user-space state. Fixes INFRA FAIL death spiral when `aba` was missing from PATH on non-interactive SSH.
- `**--fresh` flag** - New `--fresh` (`-F`) alias for `--force` (`-f`) to re-run all suites from scratch with a friendlier name.
- **NTP chronyc verification** - Airgapped suite NTP test switched from `oc debug` to `aba ssh --cmd 'chronyc sources'` with `e2e_poll_remote` for reliable polling.
- **Dispatcher daemon mode** - New `run.sh daemon` auto-restarts the dispatcher on crash with exponential backoff (30s-300s), max 5 consecutive crashes, and Telegram notifications.
- **Early RC write** - `runner.sh` writes the suite exit code immediately after the suite exits, preventing lost PASS results if the runner is killed before final write.
- **Colored banners** - Prominent PASS/FAIL/SKIP/INFRA banners in dispatcher output for suite completion and infrastructure rebuild phases.
- **Per-pool locks** - Replaced global `flock` with per-pool locks, allowing concurrent `run.sh` operations on different pools.
- **Hung-suite detection** - No-output watchdog (default 60 min) notifies operators about potentially hung suites. Fixed false positives caused by `stat` not dereferencing `summary.log` symlinks.
- **Adaptive polling** - Replaced fixed 30-second sleep with adaptive interval (5-30s) that resets on state changes.
- **Cleanup deduplication** - Consolidated 5 duplicated cleanup code blocks into shared `_run_cleanup_on_host()`.
- **Deploy manifest** - Explicit `.deploy-manifest` file lists paths for source deployments.
- **Bundle mode verification** - Airgapped suites now verify `.bundle` flag file and bundle banner after install.

---

## [1.0.0](https://github.com/sjbylo/aba/releases/tag/v1.0.0) - 2026-04-21

Stability, reliability and UX improvements

Stability and reliability improvements.

### Improvements

- **Unified spinner/progress UI (`aba_wait_show`)** - All long-running polling loops (cluster startup, VM power-on/off, OSUS install, day2 operations) now use a consistent background spinner with timeout display, replacing inconsistent dot-printing and silent waits. Includes `parse_duration()` for human-readable time config values.
- **Improved VM annotations** - VMware VM annotations now show richer metadata (cluster name, role, network, install date, console/API URLs). Added `virsh desc` annotations for KVM VMs. Condensed to 5 lines for readability; KVM descriptions persisted to XML.
- **Reliable `aba delete`** - Verified VM destruction with config regeneration. `aba delete` now exits 0 on no-op (already deleted), deregisters deleted clusters properly, and ensures symlinks via `make init` after a clean.
- **Shared oc-mirror retry loop** - Extracted `_run_oc_mirror_with_retry` into `include_all.sh`, consolidating retry logic across save/load/sync. Exit code shown in retry messages. `OC_MIRROR_SINCE` made configurable via `~/.aba/config` (use a far-back date to force full archives instead of differential).
- **Hardened shutdown** - 40-minute timeout with `aba_abort` on failure; exit code properly propagated. VM start/stop scripts converted to `aba_wait_show` with 40-min timeout.
- **Better install failure messages** - Actionable recovery hint shown when `./install` fails, guiding the user to check prerequisites.
- **Cleaner output** - Day2 operations show condensed progress; spinner displays max timeout; startup curl noise suppressed.
- **ESXi compatibility** - `normalize-vmware-conf` adds `VC_FOLDER` fallback for standalone ESXi hosts (no vCenter). Proper ESXi detection for non-VC environments.
- `**GOVC_RESOURCE_POOL` fix** - Removed hardcoded `resourcePool` from example install-configs; simplified placeholder resolution to avoid path duplication.
- **Removed generated mirror scripts** - Eliminated `*-mirror.sh` wrapper scripts; oc-mirror execution is now inlined, reducing confusion about which script actually runs.

### Bug Fixes

- `**reg-save.sh` missing `normalize-mirror-conf`** - `reg-save.sh` did not source `normalize-mirror-conf`, silently ignoring `data_dir` from `mirror.conf`. This caused oc-mirror caches and `TMPDIR` to default to `$HOME` instead of the configured larger partition. Fixed by adding the missing `source`.
- **Bundle builds forced full archives** - `OC_MIRROR_SINCE` was being applied to bundle builds, causing oc-mirror to create full archives on every run instead of reusing cached data across bundle types of the same OCP version. Disabled for bundle workflows.
- `**aba delete` after `aba clean`** - Ensure symlinks are recreated via `make init` so `aba delete` works even after a `make clean`.
- `**sudo` vs `$SUDO` consistency** - Fixed hardcoded `sudo` calls to use `$SUDO` variable, and enabled `loginctl linger` for Docker registry (rootless Podman user session persistence).
- **Grep noise on missing cleanup files** - Silenced harmless grep errors when cleanup state files don't exist yet.
- **Typo in warning messages** - Fixed "IMPORANT" to "IMPORTANT" across warning messages.

### E2E Testing

- **Symlink-safe ABA installation** - New `e2e_install_aba` helper function replaces 12 duplicate inline install blocks across suite files. Uses `rm -rf ~/aba/* ~/aba/.??*` pattern to preserve symlinks for root user disk redirection.
- **Root disk space via symlinks** - Golden VM now creates `/root/aba -> /home/root/aba` and `/root/tmp -> /home/root/tmp` symlinks during provisioning, redirecting disk-heavy directories to the larger `/home` partition. `data_dir` mechanism handles oc-mirror cache redirection.
- **Robust `dnf update` in golden VM** - Uses `nohup` + polling instead of inline execution, preventing SSH timeout during long OS updates.
- **Color-coded output** - Bold blue for remote commands (improved color-blind accessibility), distinct formatting for local vs remote execution.
- **CDN resilience** - Staggered pool startup, `subscription-manager refresh` before installs, fail-on-exhaustion for CDN rate limits.
- **Randomized suite order** - `--all` now randomizes suite execution order to surface ordering-dependent bugs.
- **Pool 4 enabled** - Full 4-pool E2E execution support.
- **Suite notifications** - Command ring buffer, enriched start/done notifications via Telegram, relayed through SSH to bastion for disconnected pools.
- **Bundle improvements** - Delete test cluster before upload to free resources sooner; build oldest/missing bundle types first; clean up work dir after successful upload.

---

## [0.9.9](https://github.com/sjbylo/aba/releases/tag/v0.9.9) - 2026-04-01

Hardening, stability and bug fixes

### Improvements

- **Graceful shutdown resilience** - Debug pod warmup timeout increased to 90s (from 30s) for slow image pulls. Warmup failure now warns and attempts shutdown via SSH fallback instead of aborting. Shutdown `oc debug` timeout increased to 60s. Compact single-line wait progress output.
- **Day2 cluster health checks** - `day2`, `day2-osus`, and `day2-ntp` now show a one-liner warning when cluster operators or MCP are degraded/updating, replacing the blocking 30-minute MCO wait.
- **Updated `operator-set-ai`** - Replaced `serverless-operator` with `gpu-operator-certified` and `nfd`. Updated mesh from v2 to v3 (`servicemeshoperator3`). Added `rhcl-operator` (Red Hat Connectivity Link).
- **Renamed `operator-set-ocpv` → `operator-set-virt`** - Consistent naming for the virtualization operator set.
- **Consistent SSH config** - All `ssh`/`scp` calls in ABA scripts now use `-F ~/.aba/ssh.conf`, eliminating noisy host-key warnings and ensuring uniform connection settings (`cluster-rescue.sh`, `kvm-upload.sh`).

### Bug Fixes

- **False oc-mirror failure from stale error files** - Save, load, and sync share `data/working-dir/logs/`. A leftover `mirroring_errors_*.txt` from a previous operation caused the next run to report failure even when oc-mirror succeeded. Stale error files are now cleared before each oc-mirror attempt with a warning logged.
- **Pasta hairpin fix for rootless Podman 5.x** - `int_down()` now unconditionally adds a device-only default route so `pasta` networking can handle hairpin connections (host connecting to its own FQDN/IP). Fixes "Connection reset by peer" during mirror-registry install on RHEL 9 with rootless Podman.
- **CLI download retry in bundle creation** - `scripts/make-bundle.sh` now retries CLI binary downloads (3 attempts, 30s backoff) to handle transient network failures during `aba bundle`.
- **OSUS operator install resilience** - `day2-config-osus.sh` now waits for MCO rolling updates to complete before creating the OSUS subscription, preventing OLM unpack job failures due to node instability. Includes automatic retry on subscription timeout, pre-flight cleanup of stale subscriptions, and skips the MCO wait entirely on re-run when OSUS is already installed.
- **Stale Quay container on re-install** - `reg-uninstall-quay.sh` now removes leftover containers that block a fresh install.
- **Bundle script idempotency** - `ip route add` no longer fails with "File exists" on re-run; removed unreliable `oc-mirror` executability check.
- **v2 bundle pipeline TEMPLATES_DIR** - Fixed path that incorrectly pointed to old v1 templates. v2 templates (README, VERIFY, UNPACK) are now self-contained under `bundles/v2/templates/`.

### E2E Testing

- **Periodic Telegram notifications** - Dispatcher now sends status updates every 10 minutes from its own in-memory state, replacing the unreliable external monitor script.
- **Pool registry purge** - `setup-pool-registry.sh` now purges extraneous repositories from the pool registry, preventing disk exhaustion on conN hosts.
- **Bundle suite /tmp fix** - Changed bundle tests to use `~/tmp/delete-me` instead of `/tmp/delete-me` to avoid "No space left on device" on small `/tmp` partitions.
- **Refactored `run.sh` deploy tarball** - Consolidated three duplicate `tar` commands into `_make_source_tar()`, ensuring `test/lib.sh` is always deployed to conN hosts (including with `--dev`).
- **Fixed `--pool N` vs `--pools N` semantics** - `--pool N` now targets a single specific pool for all operations (deploy, detect, dispatch); `--pools N` sets the range 1..N. Previously `--pool N` behaved like `--pools N`.
- **Fixed suite completion detection** - `_detect_running_and_completed` now only considers completed results from the target pool when `--pool N` is set, preventing stale results on other pools from blocking dispatch.
- **Bundle maker test hardening** - Removed subshell pattern that silently swallowed test script failures; now relies on `set -e` for immediate abort. Cluster VMs left alive on failure for debugging.
- **ODF StorageCluster timeout** - Increased from 600s to 1800s (30 min) in `test-odf.sh` to accommodate Ceph OSD self-healing during MCO rolling reboots. Outer per-module timeout raised to 2700s (45 min).
- **Banner timing** - `echo_step` in `bundle-test-lib.sh` now shows wall clock time and elapsed since last banner (e.g. `(17:38:45 / 2m10s)`).
- **Log collection fix** - `_collect_pool_logs` no longer prints errors when `~/.e2e-harness/logs/` doesn't exist on disN; logs separated into per-pool subdirectories.

---

## [0.9.8](https://github.com/sjbylo/aba/releases/tag/v0.9.8) - 2026-03-29

KVM platform support, more flexible preflight checks, sigstore-aware oc-mirror 4.21 compatibility, bug fixes and improvements

### New Features

- **KVM/libvirt platform support** - Full KVM hypervisor support as a new platform alongside VMware and bare-metal. Includes 11 `kvm-*.sh` lifecycle scripts (create, delete, start, stop, kill, ls, exists, on, refresh, upload, create-folder), `kvm.conf` template, and `ensure_virsh()` helpers. Supports non-root SSH to the KVM host.
- **Externalized Makefile targets** - 19 targets (info, login, shell, day2, shutdown, startup, create, delete, ls, start, stop, kill, etc.) moved from `Makefile.cluster` into `aba.sh` case handlers, enabling three-way platform dispatch (vmw/kvm/bm) via `_ensure_hv_ready()`.
- **Bundle v2 pipeline** - New idempotent `bundles/v2/` pipeline with numbered phase scripts, per-step log files, and combined log in `work/`. Replaces monolithic `bundle-create-test.sh`. Supports stale work-dir cleanup and retry.
- **Podman-based catalog extraction** - Operator catalog indexes are now extracted directly from container images using podman, replacing the oc-mirror dependency for operator listing. Faster startup, no oc-mirror wait for catalog downloads, and more accurate default channel detection.
- **Display names in TUI** - Operator search results and basket view now show display names (e.g. "Red Hat Integration - AMQ Broker") alongside operator package names.
- **Search by display name** - TUI operator search matches against both operator names and display names (case-insensitive).
- **Catalog extraction hardening** - Generic JSON fallback for unknown directory formats, runtime completeness check, and end-of-extraction summary for any parsing issues.
- **Pre-flight validation** - DNS, NTP reachability and IP conflict detection before ISO generation, integrated as a Make dependency ([#22](https://github.com/sjbylo/aba/pull/22), [@mateuszslugocki](https://github.com/mateuszslugocki)).
- **Configurable preflight strictness** - `verify_conf=all/conf/off` controls validation: `all` (default) runs full network checks, `conf` validates config files only, `off` skips all. Use `aba --verify conf` when the bastion is on a different network than cluster nodes.
- **Sigstore-aware mirroring** - Per-registry sigstore signature control via `~/.config/containers/registries.d/aba-sigstore.yaml`. Preserves cosign signatures for OCP release images (`quay.io/openshift-release-dev`) and Red Hat images (`registry.redhat.io`), required for OCP 4.21+ `ClusterImagePolicy` verification, while allowing unsigned certified/community operator images to mirror without errors. Optional `OC_MIRROR_FLAGS` in `~/.aba/config` for additional oc-mirror flags.
- **Auto-detect network values** - When domain, machinenetwork, dnsservers, nexthopaddress, or ntpservers are empty in `aba.conf` at cluster creation time, they are auto-detected and written back so the user can review before proceeding.

### Changed

- **Consolidated mirror data directories** - `mirror/save/` and `mirror/sync/` merged into single `mirror/data/` directory. Imageset config template renamed to `imageset-config.yaml.j2`.
- `aba reset` now cleans up `.index/` directory (cached catalog indexes).
- Catalog download dialog shows OCP version.
- Error messages reference `aba catalog` instead of `oc-mirror list operators`.
- `aba kill` and `aba delete` now warn (instead of abort) when `agent-config.yaml` is missing.
- Show hint to skip network checks when preflight has warnings or errors.
- ISC reminder message shows operator hint only when no operators are configured.
- Stale podman `render-*` temp dirs cleaned up after catalog extraction.
- Ask user before bumping master memory for OCPBUGS-62790 workaround.
- Release image error message now includes captured skopeo stderr.
- MAC addresses quoted in `agent-config.yaml` example files to match generated YAML.
- `shutdown --wait` properly passed through to `cluster-graceful-shutdown.sh` (was silently dropped). Shutdown now has 5-minute timeout with progress messages instead of infinite silent wait.
- Full banner shown only on first v2 bundle step; short header for subsequent steps.
- Suppress `cd` stderr in `run_once()` to avoid noise in TUI output.

### Bug Fixes

- **SNO install failure with `verify_conf=conf`** - `verify-release-image.sh` was skipping `openshift-install` binary extraction from the mirror when `--verify conf` was used. The fallback generic binary embeds quay.io URLs, causing `SignatureValidationFailed` in OCP 4.21+. Fix: `--verify conf` now only skips the skopeo connectivity check, not binary extraction. Extracted binary filename simplified to `openshift-install-mirror-$reg_host`.
- `**vmware.conf`/`kvm.conf` symlink regression** - Externalization removed auto-symlink creation. `_ensure_hv_ready()` now conditionally creates symlinks if missing.
- **Arping IP conflict detection on multi-homed hosts** - Fixed `arping -I` interface selection.
- **Podman state corruption** - Enable systemd lingering on conN hosts; removed destructive `rm -rf containers/storage` and `systemctl --user stop --all`.
- `**int_down` failing when interface already disconnected** - Graceful handling of already-down interfaces.
- **KVM lifecycle fixes** - Fixed QXL video error on headless hosts, `virsh start` on already-active domains, `on_reboot=restart` alongside `on_poweroff=restart`, SNO VM naming via `vm_name()` helper, and graceful shutdown in disconnected/KVM environments.
- **Cluster startup infinite loops** - Fixed VIP DNS resolution and `int_down` idempotency during startup.
- `**oc debug` in disconnected environments** - Fixed cluster lifecycle commands that failed because `oc debug` tried to pull images from the internet.
- **Bundle pipeline fixes** - Tightened idempotency check in `00-setup-connectivity.sh` (requires `README.txt`), added `exit 1` on make failure in `go.sh`, fixed `oc-mirror v2 --help` requiring `--v2` flag, updated default `GIT_BRANCH`.
- **Bundle Makefile** - Error when `OP_SETS` missing for non-release bundles.

### E2E Testing

- `**--revert` flag** - `run.sh run --revert` reverts all pool VMs (conN+disN) to their `pool-ready` snapshots before starting tests, giving a clean baseline and reclaiming VMware thin-disk bloat.
- **Suite banner** - Banner now reads `SUITE START:` for clearer log boundaries.
- **Live view scrollback** - Removed `tmux clear-history` so scrolling up in the live view shows previous suite output.
- **Dashboard fix** - Fixed stale dashboard content caused by `tail -F` not detecting symlink target changes; background monitor restarts the stream on suite change without screen flicker.
- **DISPATCH colorization** - `DISPATCH:` and `FORCE DISPATCH:` output highlighted in bold cyan.
- **Reduced VM disk size** - `VM_DISK_EXTRA_GB` reduced from 100 to 0; template's 522 GB is sufficient for all suites.
- **Dispatcher audit fixes** - Replaced all `(( var++ ))` with `var=$(( var + 1 ))` (crash under ERR trap), prevented duplicate suite dispatch, fixed CPU spin, fixed final summary to include rescheduled suites.
- **Rescheduled suite priority** - Injected suites now dispatched before the normal work queue.
- **Duplicate operator guard** - Prevents `cincinnati-operator` from being appended twice to `imageset-config.yaml` during upgrade tests.
- **User action logging** - Interactive prompt actions (retry, skip, restart-suite, abort) now reflected in dashboard summary.
- **Cleanup robustness** - `PIPESTATUS[0]` captured in cleanup pipelines to prevent masking failures. Cleanup failures now halt the suite. Removed 137 inappropriate `2>/dev/null` that hid error info. Post-suite integrity checks for orphan VMs and leftover registry containers.
- **KVM lifecycle suite** - SNO full install + VM lifecycle (ls/stop/start/kill/shutdown/startup), plus compact and standard boot validation.
- **Regression test** - `verify_conf=conf` mirror binary extraction test added to prevent SNO install regression.

### Community

- [@mateuszslugocki](https://github.com/mateuszslugocki) - Pre-flight validation for DNS, NTP and IP conflicts ([#22](https://github.com/sjbylo/aba/pull/22))

---

## [0.9.7](https://github.com/sjbylo/aba/releases/tag/v0.9.7) - 2026-03-15

Quay/Docker now first-class, improved abatui, easier existing registry support and many fixes

### New Features

- **Named mirrors** - `aba mirror --name mymirror` creates an isolated mirror directory (like named clusters). Multiple enclaves each get their own credentials and config.
- **Existing-registry registration** - Register an external registry with `--pull-secret-mirror` and `--ca-cert` flags. ABA stores credentials locally and never touches the registry. Deregister with `aba -d mirror unregister`.
- **Docker registry as first-class citizen** - New `reg_vendor` setting in `mirror.conf` (values: `auto`, `quay`, `docker`). `auto` selects Quay on x86_64/s390x/ppc64le, Docker on arm64. All install/uninstall commands now work through a unified dispatcher (`reg-install.sh`) that handles vendor selection, local/remote deployment, and the full lifecycle. Both Quay and Docker registries support remote installation via SSH.
- **Expanded CLI options** - New flags: `--vendor`, `--reg-port`, `--reg-host`, `-A`/`--api-vip`, `-G`/`--ingress-vip`, `-W`/`--num-workers`, `--num-masters`, `--vlan`, `--ssh-key`, `--proxy`, `--no-proxy`, `--data-disk-gb`, `-Y`/`--yes-permanent`. Removed fake short flags that weren't wired up.
- **Idempotent registry install** - If the registry is already healthy, `aba install` continues instead of failing.
- **Wildcard DNS detection** - DNS checks now detect wildcard entries and soften failures to warnings instead of aborting.
- **Shared catalog index** - Catalog index files stored in `aba/.index/` with symlinks per mirror dir, avoiding redundant downloads across mirrors.
- **ISC dependency tracking** - ISC regeneration respects operator and `mirror.conf` changes; configurable catalog TTL.
- **Single RPM install batch** - All RPMs installed in one `dnf` call instead of individually.
- **Release hotfix mode** - `release.sh --hotfix` for quick patch releases.

### Changed

- **Registry credentials moved to persistent location** - `mirror/regcreds/` contents (pull secret, root CA) now stored in `~/.aba/mirror/<mirror-name>/`, surviving `aba clean` and `aba reset`. A convenience symlink `mirror/regcreds -> ~/.aba/mirror/mirror/` is created for browsing.
- **Multi-mirror support foundation** - New `mirror_name` setting in `cluster.conf` (default: `mirror`) binds a cluster to a specific mirror directory. Credentials scoped per mirror name.
- **Registry script architecture** - Monolithic `reg-install.sh` refactored into thin dispatcher + shared library (`reg-common.sh`) + vendor-specific scripts (`reg-install-quay.sh`, `reg-install-docker.sh`) + generic SSH orchestrator (`reg-install-remote.sh`). Same pattern for uninstall. Shared functions extracted and improved (getent fallback for DNS, unified firewall handling).
- **Makefiles consolidated** - Mirror and cluster Makefiles moved to `templates/`; mirror flags respect `-d`.
- **Marker rename** - `.installed`/`.uninstalled` markers renamed to `.available`/`.unavailable` for clarity.
- **Vendor-neutral messages** - Registry log and error messages no longer assume Quay.

### TUI

- **Settings persist** - Registry type (Quay/Docker) and "ask before big steps" saved to and reloaded from config files, including values with inline comments.
- **Exit button on Pull Secret dialog** - Escape is no longer the only way out.
- **ISC race condition fixed** - Background ISC generation no longer deletes save-dir ISC prematurely; System Z timestamp equality handled.
- **Basket works on fresh install** - Empty basket no longer appears when no operators are selected on first run.

### Bug Fixes

- **Quay resource check warns, not aborts** - Pre-flight CPU/memory check logs a warning instead of blocking install.
- **Docker `--network host`** - Docker registry and pool registries use host networking, fixing pasta/hairpin issues.
- **CLI download race fixed** - `oc-mirror` and other CLI downloads complete before catalog fetches start.
- **Stale credential detection** - Fresh installs no longer blocked by leftover credentials from previous runs.
- `**aba reset` guarded** - Won't reset if registry is still installed; `aba clean` removes working-dir properly.
- `**grep -q` removed everywhere** - Eliminates SIGPIPE killing bash in pipelines.
- **Shutdown respects `-y`** - Cluster shutdown prompt honors `-y` flag and `ask=false`.
- **Retry on cluster shutdown** - Retry logic and failure reporting added.
- **Tarball extraction hardened** - Removed `|| true` masks; added gzip integrity guards.
- **Remote registry fixes** - Correct auth/data-dir paths, Docker image tarball existence check before scp, uninstall fallbacks.
- **Stale-state detection** - Reordered before FQDN check in registry install; Quay SSH fallback added.
- **ISC regeneration guard for System Z** - Handles timestamp equality on platforms with coarse clocks.
- **TUI vendor setting applied correctly** - Docker selection no longer lost when `mirror.conf` doesn't exist yet.
- **TUI inline-comment handling** - Settings loaded from config files that have trailing `# comments`.
- **Double `[ABA]` prefix removed** - Clean log output.
- **OSUS error improved** - Mentions CatalogSource sync delay.
- **Registry UX** - Breadcrumb navigation, reinstall warnings, load save-dir guard.
- **Version mismatch check** - No longer skips `save/` when `sync/` is auto-generated.
- `**run_once` validation** - Uses saved command+CWD pair for accurate state tracking.
- **CLI downloads skipped for housekeeping** - `aba clean`, `aba reset`, and similar commands no longer trigger downloads.
- **Catalog YAML always regenerated** - Fresh index download triggers ISC regeneration.
- `**reg_detect_existing()` fixed** - No longer blocks fresh installs due to stale credentials.
- **Docker remote install** - Ensures `docker-reg-image.tgz` exists before scp.
- **Nested directories in custom manifests** - Day2 custom manifest support now handles nested directory structures ([#20](https://github.com/sjbylo/aba/pull/20), [@mateuszslugocki](https://github.com/mateuszslugocki))

---

## [0.9.6](https://github.com/sjbylo/aba/releases/tag/v0.9.6) - 2026-02-25

Custom manifests, oc-mirror tuning, IP validation, and bug fixes

### New Features

- **Custom manifest support (agent-based installer)** - Place `.yaml`/`.yml` files in `openshift/` or `manifests/` directories in a cluster folder to embed custom Kubernetes manifests (MachineConfig, networking, storage) into the agent-based ISO at bootstrap time ([#18](https://github.com/sjbylo/aba/pull/18), [@mateuszslugocki](https://github.com/mateuszslugocki))
- **Custom manifest support (day2)** - Place `.yaml`/`.yml` files in `day2-custom-manifests/` to have them automatically applied during `aba day2`, after oc-mirror resources and signatures ([#19](https://github.com/sjbylo/aba/pull/19), [@mateuszslugocki](https://github.com/mateuszslugocki))
- **oc-mirror parallel images setting** - New `OC_MIRROR_PARALLEL_IMAGES` in `~/.aba/config` (default 8) controls `--parallel-images` for save/load/sync, useful for reducing concurrency on slow or unreliable networks
- **oc-mirror image timeout setting** - New `OC_MIRROR_IMAGE_TIMEOUT` in `~/.aba/config` (default 30m) controls the `--image-timeout` for save/load/sync
- **IP-in-CIDR validation** - `cluster.conf` validation now checks that `starting_ip`, all node IPs, `api_vip`, and `ingress_vip` fall within `machine_network`; error messages show the valid IP range
- **Makefile bootstrap target** - New `aba bootstrap` follows the install dependency chain up to `agents-up`, then monitors bootstrap progress

### Improvements

- `**aba ls` auto-installs govc** - Running `aba ls` now installs `govc` automatically if it is missing
- **Release script `--ref` support** - Release from a specific older commit on dev, useful when dev has moved ahead of what was tested

### Bug Fixes

- **CA cert permissions** - Use `install -m 644` instead of `sudo cp` so CA certs are readable by non-root users; fixes "certificate signed by unknown authority" TLS failures
- `**cluster.conf` override by `aba.conf`** - Fixed source order in `vmw-create.sh` so per-cluster `machine_network` is no longer clobbered by `aba.conf`, fixing IP validation failures for VLAN clusters
- **Congratulations box colors** - Green borders with distinct white, cyan, and yellow text instead of uniform color
- `**ASK_OVERRIDE` unbound variable** - Guarded with `${ASK_OVERRIDE:-}` in four places so scripts are safe under `set -u`

### E2E Test Framework

- `**e2e_poll` / `e2e_poll_remote` helper** - New wall-clock-bounded polling functions replace count-based retries for condition checks (e.g. `e2e_poll 600 30 "desc" "cmd"` = poll every 30s, timeout after 10 minutes)
- `**-q` (quiet) flag for `e2e_run`** - Suppress command output to log file only; used for background wait steps
- **Failure prompt: flush TTY buffer** - Stale keystrokes no longer cause accidental command execution at the interactive `[R]etry` prompt
- **Failure prompt: `!` prefix for commands** - Custom commands now require `!` prefix (e.g. `!ls -la`); unrecognized input shows a hint instead of executing as a shell command
- **Failure prompt: default indicator** - Prompt shows `[R]etry` (uppercase) to indicate Enter defaults to retry
- **Fix pool-specific `mirror.conf` hostname** - `sed` pattern now uses `registry.$(pool_domain)` instead of hardcoded `registry.example.com`, fixing registry hostname replacement for multi-pool runs
- **Fix dnsmasq VLAN binding** - Strip restrictive `listen-address` from `/etc/dnsmasq.conf` after install so dnsmasq listens on all interfaces (lab, VLAN, loopback), fixing DNS resolution for VLAN cluster nodes
- **Fix `run_once` state check pipe** - Removed `| head -3` from `ls` pipeline that masked exit code due to missing `pipefail`
- **Fix missing regcreds for mirror config tests** - `suite-connected-public.sh` test [8] now uses real pool registry credentials (superseded by `DIS_HOST` → `CON_HOST` fix below)
- **Add `assert_file_exists` guards** - File existence checks before `grep` on `install-config.yaml` and `cluster.conf` in `suite-connected-public.sh`, `suite-network-advanced.sh`, and `suite-airgapped-local-reg.sh` to aid debugging
- **Remove `|| cat` anti-pattern** - Removed fallback `|| cat` from `grep` in `suite-airgapped-local-reg.sh` that masked test failures
- **Improve test descriptions across all suites** - Clarified 30+ ambiguous descriptions: "bastion" → "internal bastion", "dir" → "cluster dir", "Verify cluster operators" → "Show cluster operator status", "via sed" → "manually", and other accuracy fixes
- **Rename vCenter folder `abatesting` → `aba-e2e`** - Renamed `VC_FOLDER` default path across all E2E files (13 files, 24 occurrences) for clearer naming
- **Add missing DNS records for SNO variants** - Added dnsmasq entries for `sno-mirror`, `sno-proxyonly`, and `sno-noproxy` cluster types in pool-lifecycle.sh
- `**run.sh dash` command** - New `run.sh dash [N] [log]` opens a multi-pane tmux window tailing test logs on remote conN hosts; auto-detects pool count from `pools.conf`, adapts layout (horizontal for 1-3, grid for 4+)
- **Fix `DIS_HOST` → `CON_HOST` in connected test** - Test [8] in `suite-connected-public.sh` was pointing the mirror at `dis1.example.com` (unreachable) instead of `con1.example.com`; now uses real pool registry credentials instead of dummies
- **Golden VM stays connected** - Removed `_vm_disconnect_internet` from golden VM prep; only disN pool VMs get disconnected after cloning, matching the working v1 approach
- **Snapshot guard before cloning** - Refuse to clone pool VMs if `golden-ready` snapshot doesn't exist, preventing broken pool VMs from incomplete golden prep
- **Add testy user to pool VM configure** - `_vm_create_test_user` added to both `_configure_con_vm` and `_configure_dis_vm` for robust user setup after cloning
- **Conditional network disconnect** - `_vm_disconnect_internet` only modifies `ens224.10` if it exists and only brings down `ens256` if active, avoiding errors on VMs without those interfaces
- **Remove all `grep -q` from e2e scripts** - Removed 91 instances across all test files so command output is always visible for debugging
- **Fix tmux dashboard pane label mismatch** - Panes now self-set titles via OSC escape sequences instead of relying on `tmux select-pane -T` index assumptions
- **Fix `run.sh live` hang on Mac** - Replaced heredoc (`cat <<LIVEOF`) with `echo` block to avoid CRLF line-ending issues that prevented heredoc terminator recognition
- **Improved `--recreate-vms` messaging** - Shows "will be recreated" instead of misleading "VMs not ready" when VMs are about to be refreshed
- **Remove `2>&1` from testy SSH verification** - SSH warnings no longer merged into stdout, preventing string comparison failures

### Documentation

- `**2>&1` rule in Rules of Engagement** - Added: only use `2>/dev/null` or `2>&1` when there is an explicit reason

---

## [0.9.4](https://github.com/sjbylo/aba/releases/tag/v0.9.4) - 2026-02-18

Catalog download fixes, TUI improvements, and reliability bug fixes

### New Features

- **Catalog download throttling** - New `CATALOG_MAX_PARALLEL` setting (default 3) controls parallel operator catalog downloads, preventing 401 authentication errors and timeouts with registry.redhat.io
- **TUI pull-secret-first wizard** - Pull secret moved to the first wizard step, enabling operator catalog prefetch to begin as early as possible

### Improvements

- **First-install congratulations banner** - Improved visual presentation with colored box on successful first install
- **TUI settings display** - Current settings shown inline on the Settings menu item
- **Network configuration display** - Show network configuration during cluster setup
- **Image load retries** - Increased retry count for image loading reliability

### Bug Fixes

- **Catalog download crash** - Fixed arithmetic evaluation (`running++` with `set -e`) that silently aborted catalog downloads after the first catalog, causing "ImageSet configuration file not found" errors
- **Catalog prefetch visibility** - Removed silent `2>/dev/null` suppression from catalog prefetch; errors now visible for debugging
- **Bundle/save without registry** - `aba bundle` and `aba save` no longer fail when the registry binary download is unavailable; the download is attempted but non-fatal
- **Gateway detection** - `get_next_hop()` now correctly identifies the gateway for subnets where the common gateway IP is outside the local range
- **Misleading "Creating cluster.conf"** - No longer shows "Creating" message when `cluster.conf` already exists on retry
- **TUI SIGINT crash** - Ctrl-C during command execution no longer crashes the TUI
- **run_once file descriptor leak** - Closed inherited file descriptors to prevent `tee` blocking on subprocess exit
- **iptables fallback** - Firewall rules now work on systems without firewalld (falls back to iptables directly)
- **Docker registry sync retry** - Added missing retry flag for TUI Docker registry sync operations
- **Docker registry connectivity check** - Early connectivity check prevents cryptic failures during Docker registry install
- **Mirror clean state reset** - `run_once` task state properly reset during mirror clean/reset
- **arm64 mirror-registry** - mirror-registry download now fails gracefully on arm64 instead of downloading the wrong architecture binary
- **Architecture-aware downloads** - Fixed mirror-registry download and SSH check for non-x86 architectures
- **Mirror Makefile cleanup** - Fixed glob bug, typos, and removed dead code

---

## [0.9.3](https://github.com/sjbylo/aba/releases/tag/v0.9.3) - 2026-02-13

Multi-architecture fix, improved release process and docs

### Improvements

- **Release script `--dry-run` flag** - Preview releases safely without making any changes
- **Release post-tag verification** - Automated checks that VERSION, ABA_VERSION, CHANGELOG, and README are correct in the tagged commit
- **Release workflow docs rewritten** - Documents both HEAD and ref-based flows, dry-run usage, common pitfalls, and quick reference
- **Install `gh` CLI** - GitHub CLI now available for automated GitHub release creation
- **README cleanup** - Removed stale content, fixed inconsistencies, broadened architecture references, improved install description

### Bug Fixes

- **s390x/ppc64le architecture support** - Fixed architecture mapping that caused x86 or arm64 binaries to be downloaded on s390x (System Z) and ppc64le (Power) systems
- **Install update detection** - Uses `diff` to compare file contents instead of timestamp comparison, fixing false "up-to-date" when switching between dev and release builds
- **Test SSH scripts** - Added `exit 0` to prevent spurious failures when final informational SSH call times out
- **Duplicate RPM packages in install script** - Deduplicated the package list to avoid redundant entries in the install output

---

## [0.9.2](https://github.com/sjbylo/aba/releases/tag/v0.9.2) - 2026-02-13

TUI polish, new E2E test framework, reliability and UX fixes

### New Features

- **TUI promoted to stable** - Removed "Experimental" label, renamed to `abatui.sh`, added root symlink `./abatui`
- **Older version option** - TUI version selection now offers Latest, Previous, and Older (N-2 minor release)
- **Version display** - `aba --aba-version` now shows the semantic version (e.g. v0.9.2)
- **E2E test framework** - New three-tier architecture (coordinator/connected bastion/internal bastion) with pool-aware helpers, per-pool DNS via dnsmasq, and parallel test execution support
- **TUI automated tests** - New test suites for basic flow, full wizard, and early-exit cleanup

### Bug Fixes

- Fixed `run_once` race condition (TOCTOU) in validation and guarded unbound variables
- Fixed `run_once` "Error: Task not started" message suppressed in quiet wait mode
- Fixed download-before-install sequencing so `ensure_*()` functions wait for downloads
- Fixed TUI network auto-fill: values only populated in bundle mode (disconnected), no longer overwritten in connected environments
- Fixed TUI resume dialog appearing on fresh start when `aba.conf` was auto-created
- Fixed TUI deletes auto-created `aba.conf` on early wizard exit for a clean slate
- Fixed TUI symlink path resolution so `./abatui` works correctly
- Fixed misleading "Downloading CLI" message when CLIs already installed

### Improvements

- TUI exit shows consistent summary with modified files, log path, and help hints
- TUI Settings and action dialogs now have inline Help buttons
- TUI help text clarifies Save/Bundle (mirror-to-disk) vs Sync (mirror-to-mirror) operations
- TUI simplified `isconf` execution by removing unnecessary confirmation dialog
- Shared TUI constants (`tui-strings.sh`) for dialog titles and menu IDs
- `--aba-version` documented in help text
- CLI tools download in parallel via `cli-download-all.sh` filtering
- Version-aware download task IDs prevent stale cache across OCP version changes
- E2E suites use pool-aware helpers instead of hardcoded IPs

### Community

- [@sylviyayy](https://github.com/sylviyayy) - Added FAQ section and Day 2 documentation to README

---

## [0.9.1](https://github.com/sjbylo/aba/releases/tag/v0.9.1) - 2026-02-08

Bug fixes and improvements

### Bug Fixes

- Fixed TUI hang: use dynamic version in catalog peek checks
- Fixed segfault caused by tar extracting incomplete tarball during download
- Fixed bundle creation with non-standard directory names ([#13](https://github.com/sjbylo/aba/pull/13), [@mateuszslugocki](https://github.com/mateuszslugocki))
- Fixed race condition in run_once validation logic
- Use mv instead of cp for error files to prevent false failures
- Added error handling for all ensure_*() function calls
- Fixed 'Version unavailable' error
- Fixed 'missing release image' error for wrong channel/version combination
- Fixed `oc-mirror list operators` requiring `--v1` flag ([#11](https://github.com/sjbylo/aba/pull/11), [@KamilBlaz](https://github.com/KamilBlaz))

### Improvements

- Added log rotation and history file to run_once()
- Always install all RPM packages for both connected and disconnected environments
- Removed oc-mirror v1 mirroring code and oc_mirror_version variable
- Removed duplicate ensure_oc_mirror() call in reg-sync.sh
- Removed redhat-marketplace catalog references

### Community

- [@KamilBlaz](https://github.com/KamilBlaz) - Fixed oc-mirror operator listing ([#11](https://github.com/sjbylo/aba/pull/11))

---

## [0.9.0](https://github.com/sjbylo/aba/releases/tag/v0.9.0) - 2026-01-26

First release

### Core Features

- Air-gapped OpenShift installation and management
- Agent-based installer support (SNO, compact, standard clusters)
- Mirror registry setup (mirror-registry and docker-registry)
- CLI tool management (oc, openshift-install, oc-mirror, govc, butane)
- Bundle creation for disconnected environments
- VMware vCenter/ESXi integration
- Operator catalog management

### New Features

- **TUI** - Interactive wizard for guided disconnected installation setup (`./abatui`)
- **Versioning** - Check your ABA version with `aba --aba-version`

### Improvements

- **Faster bundle creation** - CLI tools now download in parallel
- **Better validation** - Real-time OpenShift version checking with clear error messages
- **Improved feedback** - Progress indicators for long-running tasks, scrollable command output
- **Enhanced UX** - Cleaner screen handling, helpful waiting messages

### Bug Fixes

- Fixed "Task not started and no command provided" error when running `aba -d mirror load` directly
- Fixed `oc-mirror list operators` incorrectly reporting success (exit code 0) when catalog download fails
- Fixed catalog download error detection and reporting
- Corrected bundle filename version suffixing
- Various workflow and error handling improvements

---

## Version Format

`MAJOR.MINOR.PATCH`

- **MAJOR**: Breaking changes (CLI changes, workflow changes)
- **MINOR**: New features (backward compatible)  
- **PATCH**: Bug fixes
