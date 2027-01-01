<!--
  IMPORTANT: This file contains HTML anchors (<a id="...">) that serve as stable
  permalink targets for external articles. Do NOT remove or rename them — doing so
  will break inbound links. Each anchor has an inline "this is a perma-link" comment
  explaining its source.

  Sources that link here:
    - Red Hat Developers blog (Oct 2025):
      https://developers.redhat.com/articles/2025/10/14/simplify-openshift-installation-air-gapped-environments
      Links to: #day-2-operations, #common-prerequisites-for-both-environments,
      #existing-registry-prerequisites, #internal-bastion-prerequisites,
      #downloading-an-install-bundle
    - Red Hat Developers article (Mar 2026):
      https://developers.redhat.com/articles/2026/03/19/how-operate-openshift-air-gapped-environments
      Referenced from: "Further Reading" section (before FAQ). That article does not link back.
    - Bundle maker bundles/v2/templates/README_FIRST.txt (shipped as aba/README_FIRST.txt):
      Links to: #custom-bundles

  Other anchors (#partially-disconnected-scenario, #fully-disconnected-air-gapped-scenario,
  #installing-openshift, #how-to-customize-the-agent-based-configuration-files,
  #enable-openshift-update-service-osus, #advanced-use, #frequently-asked-questions-faq)
  are kept for backward compatibility with any shared or bookmarked URLs.
-->

# ABA — Install and Manage OpenShift in Disconnected Environments <!-- omit in toc -->

> **OpenShift 5 Friendly!** — ready for OpenShift 5!!!

[![OpenShift 5 Friendly!](https://img.shields.io/badge/OpenShift_5-Friendly!-2ea44f.svg)](#aba--install-and-manage-openshift-in-disconnected-environments-)
[![License](https://img.shields.io/badge/License-Apache_2.0-blue.svg)](LICENSE)
[![Release](https://img.shields.io/github/v/release/sjbylo/aba)](https://github.com/sjbylo/aba/releases)
[![Platform](https://img.shields.io/badge/Platform-RHEL_8%20|%209%20|%2010-red.svg)](#common-requirements)
[![OpenShift](https://img.shields.io/badge/OpenShift-4.16--4.22%20|%205.0-ee0000.svg)](https://www.redhat.com/en/technologies/cloud-computing/openshift)

The complete disconnected OpenShift workflow — from mirror to cluster to Day-2 — in a single tool.

- **Mirror** — sync or bundle OpenShift releases, operators, and catalogs for air-gapped transfer
- **Install** — agent-based clusters on bare-metal, VMware, or KVM (no bootstrap, no DHCP)
- **Day-2** — ongoing content updates, cluster upgrades (OSUS), OperatorHub, NTP, shutdown/startup

<div align="center">
<img src="https://github.com/sjbylo/aba/releases/download/readme-media/aba-mirror-sync.gif" alt="ABA TUI mirror sync" title="ABA TUI mirror sync">
<br><sub>The ABA TUI — a guided wizard for the complete OpenShift installation workflow (<code>abatui</code>)</sub>
<table>
<tr>
<td align="center"><a href="docs/tui.md#create-bundle"><img src="images/tui-thumb-create-bundle.png" alt="Create bundle" width="280"></a><br><sub>Create bundle</sub></td>
<td align="center"><a href="docs/tui.md#load-mirror"><img src="images/tui-thumb-load-mirror.png" alt="Disconnected load" width="280"></a><br><sub>Disconnected load</sub></td>
<td align="center"><a href="docs/tui.md#cluster-install"><img src="images/tui-thumb-cluster-day2.png" alt="Cluster install and Day-2" width="280"></a><br><sub>Cluster install and Day-2</sub></td>
</tr>
</table>
<!--
<table>
<tr>
<td align="center"><a href="docs/tui.md#mirror-sync"><img src="images/tui-thumb-mirror.png" alt="Mirror sync" width="280"></a><br><sub>Mirror sync</sub></td>
<td align="center"><a href="docs/tui.md#mirror-sync"><img src="images/tui-thumb-version.png" alt="Version" width="280"></a><br><sub>Version</sub></td>
<td align="center"><a href="docs/tui.md#mirror-sync"><img src="images/tui-thumb-operators.png" alt="Operators" width="280"></a><br><sub>Operators</sub></td>
</tr>
<tr>
<td align="center"><a href="docs/tui.md#mirror-sync"><img src="images/tui-thumb-cluster.png" alt="Cluster install" width="280"></a><br><sub>Cluster install</sub></td>
<td align="center"><a href="docs/tui.md#mirror-sync"><img src="images/tui-thumb-day2.png" alt="Day-2" width="280"></a><br><sub>Day-2</sub></td>
<td align="center"><a href="docs/tui.md#mirror-sync"><img src="images/tui-thumb-load.png" alt="Disconnected load" width="280"></a><br><sub>Disconnected load</sub></td>
</tr>
</table>
-->
</div>

> **Download ready-made ABA install bundles from: [https://red.ht/disco-easy](https://red.ht/disco-easy) (requires Google account)**

# Quick Start

> **Prerequisites:** RHEL 8/9/10, sudo access (passwordless recommended) or root, Internet access, and a Red Hat pull secret at `~/.pull-secret.json` ([download here](https://console.redhat.com/openshift/install/pull-secret)). See the full [Prerequisites](#prerequisites) section for details.

> **Installing OKD?** A release-only install needs no Red Hat pull secret. Run `aba --distribution okd`. The TUI does not run for OKD. See [OKD](#okd).

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/sjbylo/aba/refs/heads/main/install)"
cd aba
aba          # Interactive CLI — ABA guides you through the workflow
abatui       # Or use the TUI wizard for a guided experience
```

That's it. ABA will prompt you for your OpenShift version, operators, registry type, and deployment scenario.

**Contents** <!-- omit in toc -->

- [Quick Start](#quick-start)
- [What ABA Does](#what-aba-does)
- [Install Bundles](#install-bundles)
- [Install ABA](#install-aba)
- [Partially Disconnected Installation](#partially-disconnected-installation)
- [Air-Gapped Installation](#air-gapped-installation)
  - [Air-Gapped Transfer](#air-gapped-transfer)
  - [Custom Bundles](#custom-bundles)
  - [Light Bundles](#light-bundles-when-disk-space-or-portable-media-is-limited)
  - [Data-Directory Transfer](#data-directory-transfer-workflow)
- [Connected Installation (No Mirror)](#connected-installation-no-mirror)
- [Installing a Cluster](#installing-a-cluster)
  - [Automatic DNS and NTP Setup](#automatic-dns-and-ntp-setup)
  - [Pre-flight Validation](#pre-flight-validation)
  - [Customizing Install Configuration](#customizing-install-configuration)
  - [Embedding Custom Manifests (Day-0)](#embedding-custom-manifests-day-0)
- [OKD](#okd)
- [Day-2 Operations](#day-2-operations)
  - [Login and Verify Cluster State](#login-and-verify-cluster-state)
  - [Adding Operators to the Mirror Registry](#adding-operators-to-the-mirror-registry)
  - [Connect OperatorHub to Internal Mirror Registry](#connect-operatorhub-to-internal-mirror-registry)
  - [Custom Manifests for Day-2](#custom-manifests-for-day-2)
  - [Synchronize NTP Across Cluster Nodes](#synchronize-ntp-across-cluster-nodes)
  - [OpenShift Virtualization Boot Sources](#openshift-virtualization-boot-sources)
  - [Cluster Updates (OSUS)](#cluster-updates-osus)
  - [Cluster Shutdown & Startup](#cluster-shutdown--startup)
- [Prerequisites](#prerequisites)
  - [Common Requirements](#common-requirements)
  - [Air-Gapped Prerequisites](#air-gapped-prerequisites)
  - [Partially Disconnected Prerequisites](#partially-disconnected-prerequisites)
- [Command Reference](#command-reference)
- [Advanced Topics](#advanced-topics)
  - [Named Mirror Directories (Enclaves)](#named-mirror-directories-enclaves)
  - [Supported Architectures](#supported-architectures)
  - [Running ABA in a Container](#running-aba-in-a-container)
  - [Sigstore Signature Handling](#sigstore-signature-handling)
  - [Prompt Control](#prompt-control)
  - [User Configuration](#user-configuration)
  - [How Make Drives ABA](#how-make-drives-aba)
  - [Externalized State (`~/.aba/`)](#externalized-state-aba)
  - [Installing RPMs](#installing-rpms)
  - [Pre-release Versions (RC / EC)](#pre-release-versions-rc--ec)
  - [Installing from the Dev Branch](#installing-from-the-dev-branch)
  - [Uninstalling ABA](#uninstalling-aba)
- [Further Reading](#further-reading)
- [FAQ](#faq)
  - [Setup and Platform](#setup-and-platform)
  - [Configuration](#configuration)
  - [Troubleshooting](#troubleshooting)
- [Feature Backlog and Ideas](#feature-backlog-and-ideas)
- [Contributors](#contributors)
- [License](#license)

[Back to top](#quick-start)

# What ABA Does

ABA integrates several [Red Hat preferred methods and tools](https://docs.redhat.com/en/documentation/openshift_container_platform/latest/html/disconnected_environments/about-disconnected-environments#preferred-methods_about-disconnected-environments) into a single workflow, built on the [Agent-based installer](https://www.redhat.com/en/blog/meet-the-new-agent-based-openshift-installer-1).

**Getting Started**

- [Interactive TUI wizard](#install-aba) for guided setup, or full CLI for scripting and automation
- Supports fully [air-gapped](#air-gapped-installation), [partially disconnected](#partially-disconnected-installation), and [direct Internet install](#connected-installation-no-mirror)
- [Multiple architectures](#supported-architectures): x86_64, ARM, s390x, ppc64le
- Automatically downloads and installs matching versions of required tools (`oc`, `oc-mirror`, `openshift-install`) and RPM packages

**Mirror Registry**

- Three vendor choices: **OMR** (v3, Tech Preview), **Quay** (v1, stable), or **Docker** registry — locally or remotely, or connect to an existing registry
- **OMR** (*OpenShift Mirror Registry* v3) is the next-generation mirror registry, currently in Tech Preview. ABA pulls `registry.redhat.io/openshift/mirror-registry-rhel9:v3.0` ([catalog](https://catalog.redhat.com/en/software/containers/openshift/mirror-registry-rhel9/6a6a281d9b745f0cf84bfeac))
- **OMR v3 does not run on RHEL 8.** Use **Docker** or **Quay** on that host. OMR v3 runs on RHEL 9 and RHEL 10.
- Handles pull secret merging and registry certificate trust automatically
- Works with oc-mirror v2; incremental image and Operator loading (day-1/day-2)
- [Named mirror directories](#named-mirror-directories-enclaves) for multiple enclaves

**Cluster Installation**

- SNO (1-node), Compact (3-nodes), Standard (3 masters + workers)
- Generates ImageSetConfiguration and Agent-based Installer config from your settings
- [Bonds, VLANs](#q-can-bonds-andor-vlan-be-configured-on-my-nodes), static IPs, and proxy support
- Bare-metal is the default; optional automated VM creation on [VMware vSphere](#common-requirements) or KVM/libvirt
- [Pre-flight validation](#pre-flight-validation) before ISO generation — checks DNS/NTP reachability and IP conflicts
- ["Install bundle"](#custom-bundles) for fully disconnected transfers

**Day-2 Operations**

- Cluster [OperatorHub integration](#connect-operatorhub-to-internal-mirror-registry) with the mirror registry
- [NTP configuration](#synchronize-ntp-across-cluster-nodes) during install and day-2
- [OpenShift Update Service (OSUS)](#cluster-updates-osus) for single-click upgrades
- [Custom Kubernetes manifests](#custom-manifests-for-day-2) applied during day-2
- Graceful cluster shutdown and startup

**Advanced**

- [Custom config files](#customizing-install-configuration) (ImageSetConfiguration, agent-based config)
- [Custom manifests embedded in the boot ISO](#embedding-custom-manifests-day-0) (e.g. MachineConfig)
- Automatic handling of disconnected-environment pitfalls (catalog sources, release signatures)
- Full cluster lifecycle management: install, configure, upgrade, delete (VMs) and clean up

All ABA commands are designed to be idempotent. If something goes wrong, fix it and run the command again.

## How It Works

<div align="center">
<img src="images/air-gapped.jpg" alt="Air-gapped data transfer" title="Air-gapped data transfer" width="75%">
</div>

Two scenarios for installing OpenShift in a disconnected environment:

- **Top**: The *Partially Disconnected* scenario (limited network access, e.g. via a proxy).
- **Bottom**: The *Fully Disconnected (Air-Gapped)* scenario (data transfer only through physical means, such as "[sneaker net](https://en.wikipedia.org/wiki/Sneakernet)").

Each scenario has two network zones: a **Connected Network** (left side, Internet access) and a **Private Network** (right side, isolated).

**Linux OS Requirements:**

- **Workstation** (connected bastion in diagram): RHEL 8, 9, or 10, CentOS Stream 8, 9, or 10, or Fedora.
- **Bastion** (internal bastion in diagram): RHEL 8, 9, or 10 for disconnected OpenShift installation.

## Choose Your Path

> **Which scenario matches your environment?**
>
>
> |       | Scenario                                                           | Your environment                                                                                | Next step                                                |
> | ----- | ------------------------------------------------------------------ | ----------------------------------------------------------------------------------------------- | -------------------------------------------------------- |
> | **A** | **[Air-Gapped Installation](#air-gapped-installation)**            | No network between connected and disconnected sides. Data moves via USB, S3, or physical media. | Save images to disk, create a bundle, transfer it        |
> | **B** | **[Partially Disconnected](#partially-disconnected-installation)** | Bastion can reach both the Internet (or proxy) and the private network.                         | Sync images directly to the mirror registry              |
> | **C** | **[Connected (no mirror)](#connected-installation-no-mirror)**     | Cluster nodes can pull images from the Internet directly or via a proxy.                        | Set `image_source=direct` or `proxy` in `cluster.conf`   |
>
>
> **Not sure?** Run `aba` (CLI) or `abatui` (guided wizard) — both walk you through the decision.
>
> Already have a ready-made bundle? Start at **[Install Bundles](#install-bundles)**.

### ABA Workflow Diagram

This chart shows the complete flow — fully disconnected, partially disconnected, connected, and platform choices (bare-metal, VMware, KVM). Running `aba` or `abatui` (guided wizard) follows this workflow. See also: [interactive Mermaid version](docs/aba-flow.md).

<div align="center">
<img src="images/aba-flow-diagram.png" alt="ABA Flow Chart" title="ABA Flow Chart" width="75%">
</div>

#### Demo: Air-Gapped Bundle Workflow

![Demo](https://github.com/sjbylo/aba/releases/download/readme-media/aba-bundle-demo.gif)

[Download Demo Video](https://github.com/sjbylo/aba/releases/download/readme-media/aba-bundle-demo-v5-low.mp4)

[Back to top](#quick-start)

<!-- perma-link: bundle README_FIRST.md -->
<a id="downloading-an-install-bundle"></a>
<!-- this is a perma-link from the bundle maker README_FIRST.md file -->

# Install Bundles

An ABA `Install Bundle` is a single archive containing everything required to install OpenShift in an air-gapped environment for a specific use case. 
It includes platform and operator images, matching OpenShift CLI installation tools, registry configuration for OMR, Quay, and Docker, and automation to set up a mirror registry and generate the configuration files needed for installation — tested, repeatable, and ready to use.

Download the latest Install Bundles from: [https://red.ht/disco-easy](https://red.ht/disco-easy)

If these bundles don't suit your needs, [let us know](https://github.com/sjbylo/aba/issues/new) your requirements — including the use case and which images or operators are needed. Alternatively, join the [Slack Channel](https://red.ht/slack-forum-aba).

You can also [create your own bundle](#custom-bundles).
<!-- this is a perma-link from the bundle maker README_FIRST.md file --> 

[Back to top](#quick-start)

# Install ABA

> ABA runs as a normal user and uses `sudo` for system-level operations (e.g. installing RPMs, firewall rules). Alternatively, it can run as root. See [How to configure passwordless sudo](#q-how-to-configure-passwordless-sudo).

> **Upgrading:** When upgrading ABA to a new version, backward compatibility is not guaranteed. It is recommended to start with a fresh clone rather than updating in-place.

### Prerequisites

- RHEL 8/9/10, CentOS Stream 8/9/10, or Fedora (see [Supported Architectures](#supported-architectures))
- Sudo or root access (passwordless sudo recommended)
- Internet access (for download)
- Red Hat pull secret saved to `~/.pull-secret.json` ([download here](https://console.redhat.com/openshift/install/pull-secret))

## Method 1: Single command

```
bash -c "$(curl -fsSL https://raw.githubusercontent.com/sjbylo/aba/refs/heads/main/install)"
```

```
cd aba
aba          # Interactive mode — ABA guides you through the workflow
```

## Method 2: Git clone

**For production use, install from a specific release version:**

<!-- note that the below versions (vX.Y.Z) are updated at release time -->
```bash
wget https://github.com/sjbylo/aba/archive/refs/tags/v1.5.1.tar.gz
tar xzf v1.5.1.tar.gz
cd aba-1.5.1
./install
aba
```

Or clone a specific release tag:

```bash
git clone --branch v1.5.1 https://github.com/sjbylo/aba.git
cd aba
./install
aba
```

**For development or testing, install from the main or dev branch:**

```bash
git clone -b main https://github.com/sjbylo/aba.git
cd aba
./install
aba
```

- See all available releases at: [https://github.com/sjbylo/aba/releases](https://github.com/sjbylo/aba/releases)
- Check your installed version: `aba version`
- Show available OpenShift versions: `aba ocp-versions`
- Show available operator sets: `aba show-op-sets` (includes `ocp`, `odf`, `virt`, `ai`, `mesh3`, and more)

Running `aba` (or `abatui`) creates the `aba.conf` file. Review and update values such as your preferred platform, base domain, network address, and required operators. If needed, add operators by setting `op_sets=` and/or `ops=` in `aba.conf`. To bundle another architecture, see [Architecture](#mirror-arch).

**TUI (Text User Interface):** For a guided wizard experience:

```bash
abatui             # Interactive wizard — auto-detects mode
abatui --direct    # Force direct-from-internet mode
abatui --disco     # Force fully disconnected mode
abatui --conno     # Force partially disconnected mode
```

The `abatui` command is installed to your `$PATH` alongside `aba` and can be run from any directory within the ABA repository.

The TUI covers the complete workflow: mode selection (partially disconnected, fully disconnected, or direct), channel/version/platform wizard, operator selection, mirror installation (local or remote OMR/Quay/Docker), image sync/save/load, bundle creation, cluster installation (multi-page wizard for name, type, platform, networking, interfaces, VM resources), Day-2 operations, and cluster lifecycle management (delete, monitor, shell).

Navigate using `Tab`, `Enter`, arrow keys, `Space` (to toggle selections), and `Escape` (to go back or quit). Menu items have single-key shortcuts shown as highlighted letters.

Requires `dialog` package (`dnf install dialog`). Internet access is needed for connected modes; fully disconnected mode works offline with a bundle.

Now, continue with [Partially Disconnected Installation](#partially-disconnected-installation), [Air-Gapped Installation](#air-gapped-installation), or [Connected Installation (No Mirror)](#connected-installation-no-mirror) below.

[Back to top](#quick-start)

<!-- perma-link: backward compatibility -->
<a id="partially-disconnected-scenario"></a>

# Partially Disconnected Installation

In this scenario, the connected bastion has access to both the Internet and the internal subnet (but not necessarily at the same time).

<div align="center">
<img src="images/make-sync.jpg" alt="Partially Disconnected Scenario" title="Partially Disconnected Scenario" width="75%">
</div>

> **Before you begin:** Ensure you have met the [Partially Disconnected Prerequisites](#partially-disconnected-prerequisites) and the [Common Requirements](#common-requirements). If using an existing registry, [register it first](#using-an-existing-registry).

Copy images from the Red Hat registry to your *internal mirror registry*:

```
aba -d mirror sync
```

This command:

  - triggers `aba -d mirror install` (to configure or install the mirror registry).
  - for an existing registry, checks that the connection is available and working.
  - or, installs *Mirror Registry for Red Hat OpenShift* (OMR, Quay, or Docker) on the local bastion. For remote host installation, see [Load images to a remote host](#load-images-to-a-remote-host).
  - pulls images from the Internet and stores them in the registry.

```
aba -d cli download
```

- *Optionally* download the CLI binaries into `aba/cli`. Only needed if you plan to disconnect from the Internet before installing OpenShift.

**Tip:** The TUI wizard can also configure and execute registry sync operations interactively: `abatui`

Now continue with [Installing a Cluster](#installing-a-cluster) below.

[Back to top](#quick-start)

<!-- perma-link: backward compatibility -->
<a id="fully-disconnected-air-gapped-scenario"></a>

# Air-Gapped Installation

**It is recommended to use the `aba bundle` [command](#custom-bundles) to create an *install bundle* for a fully air-gapped installation.** It automatically completes the steps below (`aba -d mirror save` and `aba tar`). If you cannot use `aba bundle`, follow the manual steps below.

> **Download ready-made ABA install bundles from: [https://red.ht/disco-easy](https://red.ht/disco-easy) (requires Google account)**

> **Before you begin:** Ensure your *connected workstation* and your *internal bastion* are correctly configured. See the [Air-Gapped Prerequisites](#air-gapped-prerequisites) and the [Common Requirements](#common-requirements).

To download and save the platform and any operator images to disk, run:

```
aba -d mirror save
```

- Pulls the images from the Internet and saves them into `aba/mirror/data/mirror_000001.tar`. Make sure there is [enough disk space](#q-how-much-disk-space-do-i-need-when-using-aba)!

Then, create the *install bundle* using `aba tar`. This copies the entire `aba/` repository (including templates, scripts, images, CLIs, and other install files) into a single archive. Transfer the bundle to your disconnected bastion via a portable storage device or other method.

> You must use `aba tar` to create the *install bundle*. Do not copy the repository yourself — some files and directories must be excluded.

Example — on the *connected workstation*, mount your thumb drive and run:

```
aba tar --out /path/to/large/media-drive/my_bundle   # Write archive 'my_bundle.tar' to device
```

Transfer the bundle file (e.g. `my_bundle.tar`) to your *internal bastion*, then run:

```
tar xvf my_bundle.tar        # Preserve file timestamps
cd aba
./install
aba                           # Starts the disconnected workflow
```

Running `aba` (or `abatui`) detects the install bundle, verifies that the image-set archive file(s) are present under `mirror/data/`, and walks you through the disconnected installation — including registry setup, image loading, and cluster creation.

### Load the images from disk into the mirror registry on the local bastion

```
aba -d mirror load -H registry.example.com --retry 3
```

- `--retry 3` retries the image load up to 3 times on transient failures.
- The `-H` flag sets the registry FQDN (in this case, `registry.example.com` resolves to the local bastion).
- Uses the install bundle to:
  - check if the mirror registry is already installed and accessible. If not, installs it.
  - install *Mirror Registry for Red Hat OpenShift* (OMR, Quay, or Docker) onto the local bastion and load the images.
  - verify the FQDN `registry.example.com` is resolvable *and* reachable via SSH.

> Tip: If you experience issues pushing images into Quay, consider using OMR (v3, Tech Preview) or Docker Registry instead — set `reg_vendor=omr` or `reg_vendor=docker` in `mirror.conf`, or select the vendor in the TUI. OMR v3 runs on RHEL 9 or RHEL 10. On RHEL 8, use Docker or Quay. See the [FAQ](#q-pushing-images-to-the-quay-mirror-eg-aba-loadsync-often-fails-even-after-re-trying-several-times-what-can-i-do) for details.

### Load images to a remote host

```
aba -d mirror load -H registry.example.com -k ~/.ssh/id_rsa
```

- `-k ~/.ssh/id_rsa` specifies the private SSH key used to connect to the remote host for registry installation and image loading.
- Installs OMR, Quay, or Docker Registry onto the remote host `registry.example.com` and loads the images.

After loading, verify connectivity: `aba -d mirror verify`

### Air-Gapped Transfer

After the initial bundle install, use **save/transfer/load** for all subsequent updates (upgrades, additional operators). See [Cluster Updates](#cluster-updates-osus) and [Adding Operators](#adding-operators-to-the-mirror-registry) for detailed workflows.

The universal rule:

```
# On connected host:  aba -d mirror save
# Transfer:           cp mirror/data/*.tar /media/       (always ALL *.tar files)
# On disconnected:    cp /media/*.tar ~/aba/mirror/data/ && aba -d mirror load
```

**Notes:**

- Always copy ALL `*.tar` files from `mirror/data/` — both `mirror_*.tar` (images) and `aba-transfer.tar` (transfer config: matching ISC and CLIs).
- `aba-transfer.tar` is a small transfer config created by `aba save`. It is **not** an install bundle. The install bundle (`aba bundle` / `aba tar`) is the full archive used for first-time air-gapped bootstrap.
- It is safe to overwrite existing tar files on the disconnected side — each `aba save` produces a fresh set. Back up old files first if you need them (e.g. for another mirror).
- After a successful load, you will be asked whether to delete the archive files to free disk space.
- `aba bundle` is for initial bootstrap only. Use save/transfer/load for all ongoing updates.

Now continue with [Installing a Cluster](#installing-a-cluster) below.

<div align="center">
<img src="images/make-install.jpg" alt="Loading Images to Mirror Registry" title="Loading Images to Mirror Registry" width="50%">
</div>

[Back to top](#quick-start)

<!-- perma-link: bundles/v2/templates/README_FIRST.txt -->
<a id="custom-bundles"></a>
<!-- perma-link: backward compatibility -->
<a id="creating-a-custom-install-bundle"></a>

## Custom Bundles

You can create an install bundle with everything you need to install OpenShift in a fully disconnected (air-gapped) environment.

`aba bundle` does not write the archive if a registry installer or the mirrored images failed to download. The disconnected host cannot fetch the missing file. The install would fail there, and you would have to come back to this host and create the bundle again. `--arch` does not change that. `aba bundle --light` still leaves the image archives out on purpose.

> **Download ready-made install bundles from: [https://red.ht/disco-easy](https://red.ht/disco-easy) (requires Google account)**

**Tip:** You can also use the TUI wizard to configure and create an install bundle interactively: `abatui`

#### Prerequisites

- ABA installed on a connected RHEL 8/9/10 or Fedora host (see [Install ABA](#install-aba))
- Red Hat pull secret saved to `~/.pull-secret.json`
- Sufficient disk space (500 GB+ recommended for operators) — see [disk space FAQ](#q-how-much-disk-space-do-i-need-when-using-aba)
- Portable storage device mounted (USB drive, external disk, etc.)

Connect a large USB media stick (or other device) to your VM and write the `install bundle` to it:

> It is recommended to run `aba bundle` on a fresh install of ABA or use the --force flag to overwrite any existing image-set files under aba/mirror/data.

Create the install bundle with a single command, for example:

```
aba bundle \
    --pull-secret "~/.pull-secret.json" \
    --channel stable \
    --version latest \
    --operator-sets ocp odf virt \
    --operators web-terminal devworkspace-operator \
    --images registry.redhat.io/ubi9/ubi:latest \
    --image-set virt \
    --base-domain example.com \
    --machine-network 10.0.0.0/20 \
    --dns 10.0.1.8 \
    --ntp 10.0.1.8 ntp.example.com \
    --platform bm \
    --force \
    --out - | split -b 10G - /path/to/your/large/portable/media/ocp_mycluster_
```

- This generates several 10 GB files named `ocp_mycluster_aa`, `ocp_mycluster_ab`, and so on. `split` adds `aa`, `ab`, `ac` to the prefix you gave it. The version is not part of the name.
- Check the pieces with `cat /path/to/your/large/portable/media/ocp_mycluster_* | tar tvf -`, and record `cksum` of those files. On the disconnected bastion, run `cksum` again and compare. Extract with `cat /path/to/ocp_mycluster_* | tar xvf -`, then `cd aba` and `./install`.
- The OpenShift version can be set to the most recent previous point version (`--version p`) or to the latest (`--version l`).
- `--operator-sets` adds several predefined operator sets (run `aba show-op-sets` to list them). `--operator-set` adds one. `--op-sets` and `--op-set` are the same flags. Create your own operator set file in `aba/templates/` if needed.
- `--operators` adds several operators (run `aba show-operators` to list them, or use `abatui` to select interactively). `--operator` adds one. `--ops` and `--op` are the same flags. Names after `--operators` are read until the next flag, so put the command first or put another flag after the list.
- `--images` adds several extra container images. A word that is not an image stays the command. `--image` adds one image and rejects a value that is not an image. `aba image add` does the same add.
- `--image-sets` adds several curated image sets (`ocp`, `virt`, or `ai`). A word that is not a set stays the command. `--image-set virt` adds the guest disk images. `--operator-set virt` adds the Virtualization operators.
- *If known*, set `--base-domain`, `--machine-network`, `--dns` and `--ntp` (otherwise, set them in `aba.conf` after unpacking the bundle).
- Set `--platform`: `bm` (bare-metal), `vmw` (vSphere/ESXi), or `kvm` (KVM/libvirt).
- Warning: `--force` overwrites any existing image-set files under `aba/mirror/data`.
- See `aba bundle --help` for more.

<a id="mirror-arch"></a>

#### Architecture

A mirror follows the local machine's CPU architecture. `--arch` selects a different architecture for one run.

`aba bundle --arch s390x` builds the s390x release, the CLI tarballs, and the registry installers. The archive name includes that architecture. `aba save --arch s390x` and `aba sync --arch s390x` mirror that release. The value is `amd64`, `arm64`, `ppc64le`, or `s390x`.

Copy the archive to a host of that architecture, extract it, and load the mirror there. An agent ISO for that architecture is created on a host of that architecture.

```
# This machine is amd64. This bundle is for s390x.
aba bundle --arch s390x --out /path/to/bundle-s390x.tar
```

`--out /path/to/bundle-s390x.tar` writes that one file. The name is used as given when it already ends in `.tar`.

After the bundle is created, verify the archive:

```
tar tvf /path/to/bundle-s390x.tar
cksum /path/to/bundle-s390x.tar | tee CHECKSUM.txt
```

Copy the archive and `CHECKSUM.txt` to your RHEL 8/9/10 bastion in the disconnected environment. Verify integrity:

```
cksum /path/to/bundle-s390x.tar
```

Compare that line with `CHECKSUM.txt`. If it matches, extract and install:

```
tar xvf /path/to/bundle-s390x.tar
cd aba
./install
aba         # Follow the instructions (or use: abatui)
```

The image-set archive file(s) are located under the `mirror/data/` directory inside the expanded ABA repository (e.g. `aba/mirror/data/mirror_000001.tar`). Install the mirror registry and load images:

```
aba -d mirror -H registry.example.com load --retry 1
```

To create a cluster configuration and install OpenShift:

```
aba cluster \
    --name mycluster \
    --type compact \
    [--starting-ip <ip|ip-list>] \
    [--api-vip <ip>] \
    [--ingress-vip <ip>]
aba -d mycluster install
```

`--starting-ip` takes the first node IP (the other nodes get the next addresses), or a comma list with one IP per node, masters first. In a list, a bare last octet keeps the prefix of the previous full address: `10.0.0.10,11,12,10.0.1.60,61,62`.

For VMware/KVM, this creates VMs and completes the installation automatically.
For bare metal, set MACs (`macs.conf` or `agent-config.yaml`) before install; optionally set `disk_hint` in `cluster.conf` if the default install disk is wrong. One continuous `aba install` prompts you to review config and confirm servers are booted.
Run `aba cluster --help` or see the [Installing a Cluster](#installing-a-cluster) section for more details.

### Bring your own imageset-config.yaml

To create an install bundle from an ImageSetConfiguration file you already have, pass it with `--imageset-import`:

```
aba bundle \
    --pull-secret "~/.pull-secret.json" \
    --channel stable \
    --version 4.18.12 \
    --imageset-import ~/imageset.yaml \
    --platform bm \
    --out ~/ocp-bundle
```

`aba save` and `aba sync` can use your imageset-config.yaml in the same way.

You can also copy the file into place:

```
cp ~/imageset.yaml mirror/data/imageset-config.yaml
```

## Light Bundles (When Disk Space or Portable Media Is Limited)

Use light bundles when the standard `aba bundle` is impractical — typically because:

- **Disk space is limited:** The standard bundle writes a full copy of the image-set archives alongside the ABA repository. On partitions that also hold the repo, this can double storage requirements (20–200+ GB depending on selected operators).
- **No portable media available:** On cloud instances or remote VMs there is no physical USB drive to write to. Instead, transfer the bundle and image archives separately — for example via S3, `scp`, or a shared filesystem.

In both cases, `--light` creates a small bundle containing only the repository, CLIs, and configuration, while the large image-set archive file(s) are kept separately.

#### Prerequisites

- Same prerequisites as [Custom Bundles](#custom-bundles), **except** portable storage is unavailable or disk space is constrained
- Sufficient temporary space on local disk to hold the light bundle and/or image-set archives before transfer

### Using `aba bundle --light`

Use `aba bundle --light` to create a *light install bundle* that **excludes** the large image-set archive file(s).

```
aba bundle --light \
    --channel stable \
    --version l \
    --platform vmw \
    --out $HOME/temp/dir/my_bundle
```

The image-set archive file(s) remain under `aba/mirror/data/` and must be transferred separately.
See `aba bundle --help` for all available options.

### Using manual steps (for full flexibility)

This approach gives you full control — for example, you can generate and then edit the ImageSetConfiguration file to add specific operator versions or individual images before saving.

```
aba -d mirror imagesetconf                            # 1. Generate ImageSetConfiguration
# ... edit mirror/data/imageset-config.yaml as needed ...
aba -d mirror save                                    # 2. Pull and save images to aba/mirror/data/
aba tarrepo --out $HOME/temp/dir/aba.tar              # 3. Create bundle excluding image-set archives
```

### Transferring to the disconnected environment

Copy both the light bundle and the image-set archive file(s) separately to the *internal bastion* — via S3, USB, or other method.

On the *internal bastion*:

```
tar xvf aba.tar
mv /path/to/mirror_000001.tar aba/mirror/data/
cd aba
./install
aba
```

Then continue from the [Load the images from disk into the mirror registry](#load-the-images-from-disk-into-the-mirror-registry-on-the-local-bastion) step above.

[Back to top](#quick-start)

## Data-Directory Transfer Workflow

An alternative to `aba bundle` for air-gapped environments: instead of saving images to tar archives, copy the registry's **data directory** directly.
This avoids the extra disk space requirements when using the oc-mirror workflow, which can be useful when the registry data is very large.

Run the commands below from the aba repository. The `mirror` directory must already exist (`aba`, or `aba mirror --name mirror`).

### How it works

1. Install a mirror registry on the connected side and sync images into it.
2. Stop the registry so the data directory is consistent (no writes during copy).
3. Transfer the data directory and a small metadata directory to the disconnected side.
4. Install (or restart) the registry on the disconnected side using the transferred data.
5. Run `aba day2` against any existing and running clusters to configure OperatorHub, IDMS/ITMS, release signatures, and registry CA trust.

### Scenario A: Fresh install on disconnected side

Use this when the disconnected side has no registry yet.

Use the **same vendor** on both sides. `reg_vendor=auto` installs Quay on x86_64 and Docker on ARM. Select OMR with `--vendor omr`. OMR v3 runs on RHEL 9 or RHEL 10. On RHEL 8 use `--vendor quay` or `--vendor docker`.

`--data-dir` is the parent directory. The registry stores its files in a subdirectory of that parent:

- Quay: `$data_dir/quay-install`
- OMR: `$data_dir/omr`
- Docker: `$data_dir/docker-reg`

Copy the parent (the value of `--data-dir`), and pass that same parent on the disconnected side. With the default `data_dir=~`, a Quay registry's files are `~/quay-install` and an OMR registry's files are `~/omr`.

```bash
# ── Connected side ──
aba -d mirror install --vendor omr --data-dir ~/regdata
aba -d mirror sync
aba -d mirror stop                  # Quiesce registry for safe copy

# Transfer to portable media:
#   1. ~/regdata/                                         — the data_dir parent (large)
#   2. mirror/data/working-dir/cluster-resources/         — ~20KB (needed for day2)

aba -d mirror start                 # Resume connected registry

# ── Disconnected side ──
# ABA is already installed from a light bundle. That bundle must include the
# registry installer under mirror/omr, mirror/quay, or mirror/docker, which
# `aba -d mirror install` downloads on the connected side.
# Copy ~/regdata from portable media to the same path on this host.

aba -d mirror install --reg-host registry.disco.com --vendor omr --data-dir ~/regdata

# cluster-resources is not inside the registry data directory.
# Create the destination first, from the aba repo root:
mkdir -p mirror/data/working-dir
cp -a /media/cluster-resources/ mirror/data/working-dir/cluster-resources/

# Now cluster install + day2 work:
aba -d <cluster> install
aba -d <cluster> day2
```

### Scenario B: Update an existing registry on disconnected side

When the disconnected side **already has a running registry** (from an earlier bundle, data-dir transfer, or `aba load`). Stop it before replacing the data directory. Replace the same `--data-dir` parent, using the same vendor.

```bash
# ── Connected side ──
aba -d mirror sync                  # Get latest images
aba -d mirror stop

# Transfer to portable media:
#   1. The data_dir parent (for example ~/regdata/)
#   2. mirror/data/working-dir/cluster-resources/

aba -d mirror start

# ── Disconnected side ──
aba -d mirror stop                  # Quiesce existing registry
# Replace the data_dir parent from portable media (cp or rsync)
mkdir -p mirror/data/working-dir
cp -a /media/cluster-resources/ mirror/data/working-dir/cluster-resources/
aba -d mirror start                 # Restart with updated data
aba -d <cluster> day2               # Apply updated IDMS/CatalogSource/signatures and CA trust
```

### Important notes

- **Stop before copying:** `aba -d mirror stop` ensures the data directory is consistent (no in-flight writes). `aba -d mirror start` brings it back afterward.
- **Same vendor, same parent:** The disconnected `aba install` or `aba start` must use the vendor and `--data-dir` parent that produced the copy.
- **Server certificate:** `aba install` and `aba start` reissue the server certificate for this host from the CA in the data directory. The CA file is kept. `aba day2` updates the cluster's trust of that CA when the CA has changed.
- **cluster-resources is required for day2:** The `mirror/data/working-dir/cluster-resources/` directory (~20KB, 5 files) contains IDMS/ITMS, CatalogSource, and release signature manifests generated by oc-mirror. It is not inside the registry data directory. `mirror/data/working-dir` has to exist before the `cp`. Without these files, `aba day2` cannot configure the cluster.
- **Subsequent updates:** After the initial data-dir transfer, you can either repeat the data-dir transfer workflow or switch to the standard [save/transfer/load](#air-gapped-transfer) protocol.

[Back to top](#quick-start)

<a id="primed-bundles"></a>
## Primed Bundles (beta) — DevOps / Hands-Off Deployment

> **Beta:** `bundle-primed` / `transfer-primed` / `deploy-primed` (and `aba bundle --primed`) are **beta**. Behavior and on-disk markers may change without migration shims; recreate primed/transfer artifacts after upgrading ABA.

Use primed bundles when ALL cluster configuration is prepared in advance on the connected side — ideal for DevOps pipelines, factory imaging, or any hands-off deploy where `install-config.yaml` / `agent-config.yaml` are finalized before transfer (including edits beyond what `cluster.conf` can express).

### Day 0: Create and deploy a primed bundle

```bash
# Connected side: create cluster, configure everything, then bundle
aba cluster -n factory -t compact --starting-ip 10.0.1.50
# Edit agent-config.yaml, install-config.yaml as needed...
aba bundle-primed --out /media/usb/ocp-bundle

# Transfer the install bundle + images to the disconnected side

# Disconnected side: one-command deployment
rm -rf aba && tar xf ocp-bundle.tar && cd aba && ./install
cp /media/usb/mirror_*.tar mirror/data/
aba -d factory deploy-primed
```

The `deploy-primed` command runs the full pipeline: mirror install → image load → cluster install → day-2 config. Each step is idempotent — safe to re-run after interruption.

### Day N: Transfer new cluster configs without re-mirroring images

```bash
# Connected side: create a new cluster dir
aba cluster -n edge1 -t sno --starting-ip 10.0.2.10
aba transfer-primed                    # Creates mirror/data/aba-transfer-configs.tar

# Transfer only the small configs tar (a few KB)
cp mirror/data/aba-transfer-configs.tar /media/usb/

# Disconnected side:
cp /media/usb/aba-transfer-configs.tar mirror/data/
aba -d mirror load                     # Extracts configs; renames tar to .tar.done
aba -d edge1 deploy-primed             # Deploy the new cluster
```

### Commands reference (beta)

| Command | Alias | Purpose |
|---------|-------|---------|
| `aba bundle-primed` | `aba bundle --primed` | Full bundle with pre-configured cluster dirs **(beta)** |
| `aba transfer-primed` | `aba transfer` | Create configs-only tar for day-N updates **(beta)** |
| `aba -d <cluster> deploy-primed` | `aba -d <cluster> deploy` | One-command deployment pipeline **(beta)** |

Primed bundles started from [pull request #31](https://github.com/sjbylo/aba/pull/31) by [Mateusz Slugocki](https://github.com/mateuszslugocki) (@mateuszslugocki). The merged code follows that work and includes the later review changes.

[Back to top](#quick-start)

# Connected Installation (No Mirror)

In a connected environment, cluster nodes pull images directly from the Internet (or via an HTTP proxy). No mirror registry is needed.

> **No external portals required.** Unlike hosted installer services, ABA runs entirely on your infrastructure. No network details, credentials, or configuration need to be entered into any external system or web portal.

#### Prerequisites

- ABA [installed](#install-aba) and `aba.conf` configured (OpenShift version, base domain, machine network, etc.)
- Cluster nodes can reach the Internet directly or via a proxy
- DNS A records created for API (`api.<cluster>.<domain>`) and Ingress (`*.apps.<cluster>.<domain>`) -- see [Network Configuration](#network-configuration)
- See [Common Requirements](#common-requirements)

#### Steps

1. Create the cluster directory:

```
cd aba
aba cluster --name mycluster [--type sno|compact|standard] [--starting-ip <ip|ip-list>]
```

2. Edit `mycluster/cluster.conf` and set the connection type:

```
image_source=direct        # Nodes pull from the Internet directly (no proxy needed)
```

or, if your nodes require a proxy:

```
image_source=proxy         # Nodes pull via your HTTP proxy
http_proxy=http://proxy.example.com:3128
https_proxy=http://proxy.example.com:3128
no_proxy=.example.com,.lan,10.0.0.0/8
```

If `http_proxy`/`https_proxy`/`no_proxy` are not set in `cluster.conf`, ABA uses the corresponding environment variables from the bastion host, where you run the `aba` or `abatui` commands.

> **proxy vs direct:** Use `proxy` when cluster nodes cannot reach public registries (`quay.io`, `registry.redhat.io`) without an HTTP proxy. Use `direct` only when nodes have unrestricted internet access. In both modes, no mirror registry is required — images are pulled from public Red Hat registries.

3. Install the cluster:

```
cd mycluster
aba install
```

For bare-metal, ABA generates the ISO for you to boot your servers. For VMware/KVM, installation is fully automated.

4. Access the cluster:

```
. <(aba -d mycluster shell)
oc whoami
```

See [Installing a Cluster](#installing-a-cluster) for the full list of flags, customization options, and Day 2 operations.

[Back to top](#quick-start)

<!-- perma-link: backward compatibility -->
<a id="installing-openshift"></a>

# Installing a Cluster

<div align="center">
<img src="images/make-cluster.jpg" alt="Installing OpenShift" title="Installing OpenShift" width="50%">
</div>

> **Before you begin** (choose one):
>
> - **Disconnected / partially disconnected:** Mirror registry installed and images loaded (`aba -d mirror sync` or `aba -d mirror load` completed).
> - **Connected (no mirror):** See [Connected Installation](#connected-installation-no-mirror) for the streamlined path.
>
> **All modes:** DNS A records created for API (`api.<cluster>.<domain>`) and Ingress (`*.apps.<cluster>.<domain>`) — see [Network Configuration](#network-configuration).

```
cd aba
aba cluster \
    --name mycluster \
    [--type sno|compact|standard] \
    [--starting-ip <ip>] \
    [--api-vip <ip>] \
    [--ingress-vip <ip>] \
    [--step <step>]
```

This is a **one-time** command that creates the cluster directory and `cluster.conf`. After the directory exists, all further operations use `aba -d mycluster <command>` (or `cd mycluster && aba <command>`).

- Review `cluster.conf` to verify the cluster name, base domain (must be lowercase), networking, node sizes, bonding/VLAN, and connection mode.
- If `domain`, `machine_network`, `dns_servers`, `next_hop_address`, or `ntp_servers` are empty in `aba.conf`, ABA auto-detects them from the host network.
- Run `aba cluster --help` for the full list of options and examples.

Optionally, add `--step <step>` to continue beyond configuration and into the installation pipeline in a single command (e.g. `--step install` for a full end-to-end install on VMware/KVM).

#### Installation stages

Once the cluster directory exists, run `aba -d mycluster install` (or `cd mycluster && aba install`) to proceed through the installation pipeline. ABA processes these stages in order; on bare-metal, interactive asks let you review config and confirm boot without re-running install:

| Stage         | What it does                                                | What to review / do |
| -----         | ------------                                                | ------------------- |
| **agentconf** | Generates `install-config.yaml` and `agent-config.yaml` from `cluster.conf` / `macs.conf`. | Confirm **MAC addresses**. Optionally set `disk_hint` if needed (rendered as `rootDeviceHints`). Prefer config/CLI over hand-editing YAML. |
| **iso**       | Runs pre-flight checks, then builds the bootable Agent ISO. | For bare-metal: write the ISO to your servers' boot media and boot them (see [below](#booting-bare-metal-servers)). For VMware/KVM: nothing — ABA proceeds automatically. |
| **mon**       | Monitors host discovery, validation, bootstrap, and installation progress. | Observe progress until `Install complete!`. |

For **VMware/KVM**, `aba install` runs all stages end-to-end (creates VMs, attaches the ISO, boots, and monitors).
For **bare-metal**, one continuous `aba install` asks you to review generated config, then confirms servers are booted (or drives BMC boot), then monitors.

You can stop at a specific stage to review and customize before continuing — see [Modifying Agent-based Configuration](#modifying-agent-based-configuration) for the workflow and examples.

> **Note:** `aba cluster` is only for initial setup. Once the cluster directory exists, always use
> `aba -d mycluster <command>` (or `cd mycluster && aba <command>`) for install, monitor, upgrade, delete, and all other operations.

#### Booting bare-metal servers

For bare-metal (`platform=bm`, the default), ABA generates the configuration and ISO — you boot your servers and monitor installation.
The ISO must be written as a raw disk image (byte-for-byte), not extracted or "burned" in file-copy mode.
Use `aba write-usb` for guided USB writing, or `dd if=agent.x86_64.iso of=/dev/sdX bs=4M conv=fsync status=progress`.
Most server management interfaces (iLO, iDRAC, BMC) can also mount the ISO as virtual media — no USB required.

> **BMC automation (beta):** ABA can automate ISO mounting and one-shot boot via Redfish VirtualMedia — no manual BMC interaction required. Supports Dell iDRAC, HPE iLO, Fujitsu iRMC, Supermicro, Lenovo, and generic Redfish BMCs. Only Fujitsu iRMC is validated on real hardware; other vendors are code-complete with full test coverage. See [devel/test-redfish-support.md](devel/test-redfish-support.md) for setup and testing details. Please [report results](https://github.com/sjbylo/aba/issues) for your hardware.

Redfish BMC automation started from [pull request #27](https://github.com/sjbylo/aba/pull/27) by [Mateusz Slugocki](https://github.com/mateuszslugocki) (@mateuszslugocki). [Peter](https://github.com/zetti12345) (@zetti12345) tested it on Fujitsu iRMC and contributed the fixes in [pull request #43](https://github.com/sjbylo/aba/pull/43) and [pull request #45](https://github.com/sjbylo/aba/pull/45).

> **USB boot note:** If booting from USB, prepare **one USB drive per server**. The Agent-based Installer waits until all hosts have registered, synced NTP, and passed validation before proceeding — you cannot boot servers sequentially with a single USB drive because removing the drive from one server to boot another will stall the installation.

For VMware or KVM, installation is fully automated (VM creation, ISO attach, and boot).

After OpenShift installs, access the cluster:

```
. <(aba -d mycluster shell)   # Set KUBECONFIG
oc whoami
```

or:

```
. <(aba -d mycluster login)   # Log in via oc login
oc whoami
```

Example output on successful install:

```
[ABA] Cluster installed successfully!

[ABA] mycluster.example.com    4.21.20    KVM    sno, 1 master
[ABA] Console     https://console-openshift-console.apps.mycluster.example.com
[ABA] User        kubeadmin
[ABA] Password    xxxxx-xxxxx-xxxxx-xxxxx
[ABA] API         https://api.mycluster.example.com:6443
[ABA] Kubeconfig  /home/user/aba/mycluster/iso-agent-based/auth/kubeconfig

[ABA] Optionally, set these values in /etc/hosts to access the cluster.
192.168.1.10 api.mycluster.example.com
192.168.1.10 console-openshift-console.apps.mycluster.example.com
192.168.1.10 oauth-openshift.apps.mycluster.example.com

[ABA] Terminal    aba terminal
[ABA] Shell       . <(aba shell)
[ABA] Login       . <(aba login)
[ABA] Later       aba day2, aba day2-osus, aba day2-ntp
[ABA] Help        /home/user/aba/README.md, Day-2 Operations
```

If OpenShift fails to install or is not progressing, see the [Troubleshooting](Troubleshooting.md) guide.

**vSphere-specific:** See [vSphere Preflight Validation](Troubleshooting.md#vsphere-preflight-validation) for how to read vSphere preflight output and how to grant the required vCenter privileges.

## Automatic DNS and NTP Setup

If your environment does not have a DNS server configured for your cluster, ABA can set one up automatically using `dnsmasq`.
Once configured, ABA will **automatically create and remove DNS records** (`api.<cluster>.<domain>` and `*.apps.<cluster>.<domain>`) during cluster install and delete — no manual DNS management required.

### Quick setup

```bash
# Set up dnsmasq as local DNS resolver (auto-detects upstream and bastion IP)
aba setup dns

# Set up chronyd as NTP server for the cluster network
aba setup ntp
```

After running these, `aba.conf` is automatically updated with `dns_servers` and `ntp_servers` pointing to the bastion IP.

### What happens automatically

| Event | Action |
| ----- | ------ |
| `aba -d mirror install` | DNS record for `reg_host` is created |
| `aba -d mirror uninstall` | DNS record for `reg_host` is removed |
| Cluster install (ISO generation) | DNS records for `api.<name>` and `*.apps.<name>` are created |
| `aba --dir <cluster> delete` | DNS records for the cluster are removed |

All DNS management is **no-op** when `dnsmasq` is not managed by ABA (safe by default).

### VIP auto-allocation for multi-node clusters

When ABA manages DNS and you create a multi-node cluster (compact or standard) **without** specifying `api_vip` and `ingress_vip`, ABA will automatically allocate two VIP addresses:

- **Preferred**: two IPs just before `starting_ip` (e.g. `starting_ip=10.0.2.100` → `api_vip=10.0.2.98`, `ingress_vip=10.0.2.99`)
- **Fallback**: if "before" would wrap out of the subnet, ABA places VIPs after the last node IP (with a +10 gap)

The auto-allocated VIPs are written to `cluster.conf` and corresponding DNS records are created automatically.
This only applies when ABA manages DNS (`aba setup dns` was run). With external DNS, you must provide VIPs explicitly or create DNS records manually.

SNO clusters do not require VIPs — `starting_ip` is used for everything.

### Removal

```bash
# Remove dnsmasq config and restore original DNS settings
aba remove dns

# Remove NTP server configuration (chronyd continues as client)
aba remove ntp
```

### Options

```bash
aba setup dns -y                          # Skip interactive prompt
aba setup dns --upstream 10.0.1.8         # Override upstream DNS server
aba setup dns --bastion-ip 10.0.0.10      # Override bastion IP
aba setup ntp --allow-network 10.0.0.0/16 # Override allowed network CIDR
```

## Pre-flight Validation

Before generating the ISO, ABA automatically runs pre-flight checks:


| Check            | What it does                                                 |
| ---------------- | ------------------------------------------------------------ |
| **DNS**          | Verifies each DNS server in `dns_servers` is reachable       |
| **NTP**          | Verifies each NTP server in `ntp_servers` is reachable       |
| **IP conflicts** | Checks that planned node IPs and VIPs are not already in use |


- **Warnings** (e.g. one DNS server down) are reported but do not block installation.
- **Errors** (e.g. all DNS servers down, or IP conflicts) abort before ISO generation.

ABA also validates DNS records for the API and Apps ingress endpoints and verifies the release image exists in the mirror registry.

#### Controlling validation with `verify_conf`

If the bastion is on a different network than the cluster nodes, network checks will fail.
Use `verify_conf` in `aba.conf`:


| Value           | Config validation | Network checks       |
| --------------- | ----------------- | -------------------- |
| `all` (default) | Yes               | Yes                  |
| `conf`          | Yes               | Skipped with warning |
| `off`           | Skipped           | Skipped              |


```
aba --verify conf    # Config only, skip network checks
aba --verify off     # Skip all validation
```

Use `aba -D iso` for debug output.

<!-- perma-link: backward compatibility -->
<a id="how-to-customize-the-agent-based-configuration-files"></a>

## Customizing Install Configuration

### Configuration Files


| Config file                  | Description                                                                                   |
| ---------------------------- | --------------------------------------------------------------------------------------------- |
| `aba/aba.conf`               | Global settings: OpenShift channel/version, base domain, machine network, DNS, NTP, operators |
| `aba/mirror/mirror.conf`     | Mirror registry settings. Can override `ops` and `op_sets` from `aba.conf` per mirror.        |
| `aba/<cluster>/cluster.conf` | Cluster topology, node sizes, IPs, bonding, VLAN, `image_source`                             |
| `aba/vmware.conf`            | Optional vCenter/ESXi configuration for `govc` CLI                                            |
| `aba/kvm.conf`               | Optional KVM/libvirt hypervisor configuration (connection URI, storage pool, bridge)          |


> **ABA treats config files as the single source of truth.** Values like base domain, machine network, DNS servers, and registry host are properties of your *environment* — they rarely change once set. Config files are the natural home for these stable settings: set them once, and every subsequent `aba` command reads them automatically.
>
> Most CLI flags (e.g. `--base-domain`, `--dns`, `--platform`, `--reg-host`) simply **write their values into the appropriate config file**. You can always achieve the same result by editing the file directly. This design also means:
> - **Bundle portability** — config files travel inside the install bundle, so the disconnected bastion gets the exact settings without re-typing flags.
> - **Idempotency** — re-run any command without remembering which flags you used last time. Instead of `aba --channel stable --version 4.19 --platform bm --base-domain example.com --dns 10.0.1.1 --op-set ocp -d mirror sync`, you run that once to set up, then every subsequent invocation is just `aba -d mirror sync`.
> - **Multiple entry points** — both `aba` CLI and raw `make` targets read the same config files.
> - **Auditability** — `cat aba.conf` shows the main settings at a glance. Some runtime state (credentials, markers, `~/.aba/config` overrides) lives elsewhere, but the core environment configuration is always in these files.
>
> A few flags are **runtime-only** (per-invocation choices that do not modify any config file):
> `-d` (directory), `-D` (debug), `-y` (suppress prompts for this run), `--arch`, `--light`, `--retry`, `--force`, `--out`, `--step`, `--cmd`, `--help`, and the upgrade flags (`--to`, `--dry-run`, `--shell`, `--skip-day2`).

> **Tip — Per-mirror operator override:** Set `op_sets=` and/or `ops=` in `mirror.conf` to override global values for that specific mirror. Useful for different operators per team or enclave.

### Modifying Agent-based Configuration

If you modify `install-config.yaml` or `agent-config.yaml`, ABA detects and preserves your changes for future runs.

Typical workflow — stop at `agentconf`, review and edit, then continue:

```
aba cluster \
    --name mycluster \
    --type compact \
    --starting-ip 10.0.1.100 \
    --step agentconf
cd mycluster
# Prefer macs.conf / disk_hint; aba install asks once to review before ISO, then again after boot
aba install
```

**What bare-metal users typically configure (prefer `cluster.conf` / `macs.conf` over hand-editing YAML):**

- **MAC addresses** — must match your physical servers. Use a [`macs.conf`](#target-platform) file in the cluster directory, or edit them in `agent-config.yaml`. BMC MAC discovery (when `bmc.conf` is set) runs at preflight and does not fill `agent-config.yaml`.
- **Installation disk (optional)** — only if the default disk is wrong: set `disk_hint` in `cluster.conf` (or CLI `--disk-hint` / `--disk-hint-master` / `--disk-hint-worker`). Supports a device path or criteria (`path=…,minSizeGigabytes=200`). Per-node overrides: `disk_hint_node_<hostname>=…` (node > role > global). A hyphen in the hostname is written as an underscore in that name (`e2e-bm-sno1` → `disk_hint_node_e2e_bm_sno1`). ABA renders these into `rootDeviceHints` in `agent-config.yaml`.
- **Hostnames** — defaults are generated from the cluster name. If you need different hostnames, update `cluster.conf` and re-run `aba install` (which regenerates `agent-config.yaml`) rather than editing `agent-config.yaml` directly.

For scenarios still beyond `cluster.conf` (fully custom NMState, non-standard agent fields), edit `agent-config.yaml` / `install-config.yaml` directly — or use a [primed bundle (beta)](#primed-bundles). ABA detects and preserves your YAML edits across re-runs.

For VMware/KVM, these are typically generated correctly and rarely need editing.

## Embedding Custom Manifests (Day-0)

You can embed custom Kubernetes manifests directly into the agent-based ISO. These are applied during cluster bootstrap, before Day-2 operations.

**Supported directories:** `openshift/` and `manifests/` — both are checked automatically during ISO generation.

#### Hello World Example

```bash
cd mycluster
mkdir -p openshift

cat > openshift/hello-world.yaml <<'EOF'
apiVersion: v1
kind: ConfigMap
metadata:
  name: bootstrap-config
  namespace: openshift-config
data:
  message: "Hello from Day-0 custom manifests"
EOF

aba iso                    # Regenerate the ISO with embedded manifests
```

After installing the cluster and waiting for it to come up, verify the manifest was applied:

```bash
. <(aba -d mycluster shell)
oc get configmap bootstrap-config -n openshift-config
```

#### Notes

- Both `.yaml` and `.yml` extensions are supported
- Files are applied in alphabetical order during cluster bootstrap
- Empty directories are silently skipped
- Use `aba -D iso` for debug output showing which manifests were embedded
- **Important**: Day-0 manifests are applied before the mirror registry is integrated with OpenShift. Resources referencing mirrored images may not work until `aba day2` connects OperatorHub to the mirror.

[Back to top](#quick-start)

# OKD

ABA can install OKD. A fresh cluster is supported. `aba day2`, `aba day2-ntp`, `aba shutdown`, and `aba startup` still work.

```bash
aba --distribution okd --channel stable --version latest
```

That stores `distribution=okd` in `aba.conf`. `aba --distribution ocp` switches back. Channels are `stable` and `candidate`. `--version` takes `latest`, `previous`, `older`, `X.Y`, or a full `X.Y.Z-okd-scos.N`. On `candidate`, a pre-release is `X.Y.Z-okd-scos.ec.N`.

`oc` and `openshift-install` come from the [OKD GitHub release](https://github.com/okd-project/okd/releases). OKD does not publish `oc-mirror`, so ABA uses the OpenShift build from `mirror.openshift.com`. Release images come from `quay.io/okd`. The update graph is `updates.okd.io`.

A release-only install needs no Red Hat pull secret. The community catalog index on `registry.access.redhat.com` is anonymous. Choosing an operator needs a real pull secret: ABA rejects the placeholder once `ops` is set. Connected install (direct or through a proxy) and mirror save and load work on x86_64. Bare metal, VMware, and KVM are included. VMware VMs are created with secure boot off.

`aba -d mirror sync` checks the release signature against the OpenShift CI signature store. `save` and `load` pass `--remove-signatures`, because `quay.io/okd/scos-content` has no cosign tags. The key ABA ships is `templates/okd-release-signing-key.asc`, and it expires on 2027-03-31. If `OCP_SIGNATURE_URL` does not end with `/`, ABA warns. `oc-mirror` appends the release digest to that URL as written.

```bash
aba --distribution okd --operators cert-manager community-kubevirt-hyperconverged
aba -d mirror sync
aba -d mycluster install
aba -d mycluster day2
```

Pass either operator name, or both. `aba -d mirror sync` runs oc-mirror and pushes those images into the mirror. Install the cluster from that mirror, then run `aba day2`. For an air-gapped host, use `aba -d mirror save` and then `aba -d mirror load` instead of sync. `aba day2` publishes the community catalog. It does not install the operator. In the console, open Operators, then OperatorHub, and install it there.

These stop: `upgrade`, `upgrade-mon`, `--upgrade-to`, `day2-virt`, and `day2-osus`. `fast` and `eus` are not OKD channels. Other CPU architectures are not supported. The TUI exits when `distribution=okd`. Use `aba`.

OKD support started from [pull request #50](https://github.com/sjbylo/aba/pull/50) by [Thanh Q Nguyen](https://github.com/trendlabs) (@trendlabs). The merged code follows that work and includes the later review changes.

[Back to top](#quick-start)

<!-- perma-link: Red Hat Developers blog, Oct 2025 -->
<a id="day-2-operations"></a>
<!-- this is a perma-link from ABA blog, Oct 2025 -->

# Day-2 Operations

> **Before you begin:** OpenShift cluster installed and running. Cluster access available (`aba login` or `aba shell` working). Mirror registry accessible from the cluster network. `aba day2` must be run from the host that has `oc-mirror`'s output directory (`mirror/data/working-dir/`) — see [FAQ: Why does aba day2 need the working-dir?](#q-why-does-aba-day2-need-the-working-dir).

Once your OpenShift cluster is installed, there are several recommended Day-2 tasks.

Start with:

```
aba info
```

- Displays access information: Console URL, kubeadmin credentials, and next-step guidance.

## Importing Existing Clusters

If you already have a running OpenShift cluster — installed via UPI, IPI, Assisted Installer, or any other method — you can import it into ABA so you can use `day2`, `upgrade`, `shutdown`, and other lifecycle commands.

```bash
aba import --kubeconfig /path/to/kubeconfig
```

ABA auto-detects the cluster name, base domain, network topology (SNO/compact/standard), machine network, and image source (mirror/direct/proxy) from the live cluster API. It creates a fully managed cluster directory with all the symlinks and configuration needed for ABA operations.

Options:

```
--name <dir-name>                     Override the cluster directory name (default: cluster_name from API)
--image-source <mirror|direct|proxy>  Override image source detection
--force                               Overwrite an existing cluster directory
```

After import:

```bash
aba -d mycluster day2          # Integrate with mirror registry (IDMS, CatalogSources, signatures)
aba -d mycluster upgrade       # Upgrade the cluster
aba -d mycluster getco         # Show cluster version and operators
aba -d mycluster shell         # Get KUBECONFIG export
aba -d mycluster shutdown      # Graceful shutdown
aba -d mycluster startup       # Start up the cluster
```

> **Note:** VM lifecycle commands (`create`, `delete`, `refresh`) are not available for imported clusters — those apply only to clusters whose VMs were created by ABA.

---

## Login and Verify Cluster State

### Option A: Use kubeadmin credentials

```
. <(aba -d mycluster login)
oc whoami
```

### Option B: Use kubeconfig export

```
. <(aba -d mycluster shell)
oc whoami
oc get co
```

## Checking Status

`aba status` shows where you are in the setup workflow and what to do next:

```bash
aba status                    # One-line milestone + next steps
aba status --all              # Full verbose dump with per-cluster health
aba -d mirror status          # Mirror registry summary (version, operators, images)
aba -d mycluster status       # Single cluster health check (version, nodes, operators)
```

All status commands support `--shell` for machine-readable key=value output (see [FAQ](#q-can-i-get-machine-readable-output-from-aba-commands)).

## Adding Operators to the Mirror Registry

ABA mirrors Operators alongside the OpenShift platform images. Operators are configured in `aba.conf` (or overridden per mirror in `mirror.conf`) using two variables:

| Variable | Purpose | Example |
| -------- | ------- | ------- |
| `op_sets` | Predefined sets of related operators | `op_sets=ocp,odf,virt` |
| `ops` | Individual operator package names, optionally `name:channel` | `ops=web-terminal,cluster-logging:stable-6.6` |

**Step-by-step:**

1. **List available operator sets:**

```
aba show-op-sets
```

2. **Add operators to `aba.conf`:**

```bash
# Predefined sets (recommended starting point)
op_sets=ocp

# Individual operators (comma-separated, no spaces)
ops=web-terminal,devworkspace-operator
```

You can use `op_sets`, `ops`, or both together.

To pin an operator to a channel other than the catalog default, write `name:channel`, for example `ops=cluster-logging:stable-6.6`. The image set then holds only that channel, so a Subscription to that channel resolves on a disconnected cluster. When the pin differs from the catalog default, the image set also sets it as the package's `defaultChannel`. A line in an operator set file takes the same form. If an operator is pinned more than once, the last pin wins (set files are read first, then `ops`). aba does not check that the channel exists: oc-mirror reports a channel that is not in the catalog.

These settings control which operators are *mirrored* to your registry and made available in OperatorHub — operators must still be installed via the OpenShift console or `oc apply`.

3. **Mirror the operator images:**

For partially disconnected (direct sync):
```
aba -d mirror sync
```

For fully disconnected (save to disk, transfer, load):
```
aba -d mirror save    # on the connected workstation
# Transfer mirror/data/*.tar to the bastion (mirror_*.tar images + aba-transfer.tar config)
aba -d mirror load    # on the internal bastion
```

4. **Apply to the cluster:**

```
aba -d <cluster> day2
```

This connects OperatorHub to your mirror and applies the CatalogSource files generated by `oc-mirror`.

> **Finding operator names for `ops=`:**
> - **Quickest:** Browse `catalogs/redhat-operator-index-v4.21` (or the version matching your OCP release). These shipped indexes are available immediately on a fresh clone — no download wait. Three-column format: package name, display name, channel. Use the first column (package name) for `ops=`.
> - **Grep example:** `grep -i kafka catalogs/redhat-operator-index-v4.21` finds all Kafka-related operators.
> - **Live indexes:** `.index/redhat-operator-index-v4.21` is downloaded in the background for freshness — identical format, updated automatically.
> - **Full catalog YAML:** `mirror/imageset-config-redhat-operator-catalog-v4.21.yaml` lists every operator with its channels — useful for advanced `imageset-config.yaml` edits.
> - **Online:** Search the Red Hat [Ecosystem Catalog](https://catalog.redhat.com/software/operators/search). Use the *package name* (e.g. `odf-operator`, not the display name).

> **Per-mirror override:** Set `op_sets=` and/or `ops=` in a mirror's `mirror.conf` to use different operators per enclave. See [Named Mirror Directories](#named-mirror-directories-enclaves).

### Additional Container Images

To mirror extra container images (UBI, `support-tools`, container disks, etc.) alongside OpenShift platform and operator images, use `images.conf`:

```bash
aba --images registry.redhat.io/ubi9/ubi:latest registry.redhat.io/rhel9/support-tools:latest
aba --image registry.redhat.io/ubi9/ubi:latest              # One image. Repeat the flag for another.
aba image add registry.redhat.io/ubi9/ubi:latest            # Same add as --image
aba image list                                              # Show all configured additional images
aba image remove <image:tag>                                # Remove an image
```

Images are stored in `images.conf` (next to `aba.conf`). With no `-d`, `--image`, `--images`, and `--image-set` write that file. With `-d mirror`, they write `mirror/images.conf`. Both files are merged at ISC generation time. Edit the files directly, or use the commands above.

After adding images, run `aba -d mirror sync` (or `save`/`load`) to mirror them.

### Image Sets (Curated Image Groups)

ABA ships curated image sets — predefined groups of related images that can be added or removed as a unit via the TUI or by editing `images.conf`.

| Set | Description | Type |
| --- | ----------- | ---- |
| **ocp** | General-purpose utility images (UBI, `support-tools`) | Static |
| **virt** | OpenShift Virtualization VM boot-source images (RHEL, CentOS, Fedora guest images). After mirroring, run `aba day2-virt` to configure boot sources. | Static |
| **ai** | Red Hat OpenShift AI (RHOAI) companion images required for disconnected RHOAI deployment. ABA auto-detects the RHOAI version from the operator catalog and fetches the matching image list from [GitHub](https://github.com/red-hat-data-services/rhoai-disconnected-install-helper). | Dynamic |

Use the CLI or TUI to manage image sets:

```bash
aba --image-sets virt ocp              # Add several curated sets
aba --image-set virt                   # Add one set. Repeat the flag for another.
aba --image-set ai                     # Add RHOAI images (auto-detects version)
aba --image-set ocp                    # Add general-purpose utility images
aba image set add virt                 # Same add as --image-set
aba image set list                     # Show available sets and their status
aba image set remove virt              # Remove the virt image set
```

The TUI (`abatui`) also provides a guided experience. Image sets are stored as marked blocks in `images.conf`:

```
# image-set: virt
registry.redhat.io/rhel9/rhel-guest-image:latest
registry.redhat.io/rhel10/rhel-guest-image:latest
quay.io/containerdisks/centos-stream:10
quay.io/containerdisks/centos-stream:9
quay.io/containerdisks/fedora:latest
# end-image-set: virt
```

After adding an image set, mirror the images with `aba -d mirror sync` (or `save`/`load`).

### Excluding Image Categories (`excl_*`)

Three boolean variables in `aba.conf` control which image categories are included in the ImageSetConfiguration:

| Variable | Default | Description |
| -------- | ------- | ----------- |
| `excl_platform` | `false` | Exclude OCP platform/release images. Set to `true` to mirror only operators and additional images (e.g. operator-only updates to an air-gapped host that already has release images). |
| `excl_operators` | `false` | Exclude operator images. |
| `excl_additional` | `false` | Exclude additional images (`images.conf`). |

These can also be set via CLI flags: `aba save --excl-platform`, `aba bundle --excl-platform`, etc.

> **Caution:** With `excl_platform=true`, cluster installation is not possible — the TUI will show `[release image missing]` on the Install Cluster item. Leave all three at `false` (the default) unless you have a specific reason to exclude a category.

[Back to top](#quick-start)

## Connect OperatorHub to Internal Mirror Registry

```
aba day2
```

Configures OpenShift to use your *internal mirror registry* as the source for OperatorHub content.

**Important:** Re-run this command whenever new Operators are added or updated in your mirror registry — for example, after running `aba -d mirror load` or `aba -d mirror sync` again.

> **First time?** If you haven't mirrored any operators yet, see [Adding Operators to the Mirror Registry](#adding-operators-to-the-mirror-registry) first.

## Custom Manifests for Day-2

You can automatically apply your own Kubernetes manifests during `aba day2` by placing them in the `day2-custom-manifests/` directory within your cluster folder. `aba upgrade` runs day-2 without them; run `aba day2` after the upgrade completes to apply them.

```bash
cd <cluster-name>
mkdir day2-custom-manifests

cat > day2-custom-manifests/my-resource.yaml <<EOF
apiVersion: v1
kind: ConfigMap
metadata:
  name: my-custom-config
  namespace: default
data:
  message: "Hello from custom manifest"
EOF
```

Or organize into subdirectories for dependency control:

```bash
mkdir -p day2-custom-manifests/00-namespaces
mkdir -p day2-custom-manifests/01-gitea

cat > day2-custom-manifests/00-namespaces/gitea-ns.yaml <<EOF
apiVersion: v1
kind: Namespace
metadata:
  name: gitea
EOF

cat > day2-custom-manifests/01-gitea/deployment.yaml <<EOF
apiVersion: apps/v1
kind: Deployment
metadata:
  name: gitea
  namespace: gitea
spec:
  replicas: 1
  selector:
    matchLabels:
      app: gitea
  template:
    metadata:
      labels:
        app: gitea
    spec:
      containers:
      - name: gitea
        image: registry.example.com:8443/gitea/gitea:latest
EOF
```

Run `aba day2` as normal — manifests are applied after oc-mirror resources (IDMS, ITMS, CatalogSources, signatures).

#### Notes

- The `day2-custom-manifests/` directory is optional
- Files are discovered recursively and applied in alphabetical order by full path
- Use directory naming prefixes (e.g. `00-namespaces/`, `01-app/`) to control order
- Empty files are skipped with a warning
- If a manifest fails to apply, day2 continues with the remaining files
- Manifests are applied **after** the mirror registry is configured, so they can reference mirrored images

#### Ordered Waves with Readiness Gates

For more advanced deployments requiring ordered dependencies with readiness checks, use numbered subdirectories with optional `.wait` gates:

```bash
day2-custom-manifests/
  10-namespaces/
    ns.yaml
  20-operator/
    subscription.yaml
    .wait                    # Gate: wait for operator before applying wave 30
  30-app/
    deployment.yaml
```

When numbered subdirectories (`[0-9]*`) are present, ABA switches to **waved mode**:

- Waves are applied in numeric order (`sort -V` handles 1, 2, 10, 20 correctly)
- Top-level flat files are applied before any waves
- An optional `.wait` file in a wave directory gates the next wave

The `.wait` file contains `oc wait` arguments, one invocation per line. Each line is split on whitespace and passed to `oc wait` as is. Shell quoting is not processed, so quotes reach `oc` literally. Empty lines and `#` comment lines are skipped. A whitespace-only line is not skipped and fails the gate. A last line without a trailing newline is ignored, so that gate does not run.

```bash
# Wait for the operator deployment to be available (timeout 2 min)
--for=condition=available deployment/my-operator -n my-namespace --timeout=120s

# Wait for the namespace to become Active (timeout 2 min)
--for=jsonpath={.status.phase}=Active namespace/my-ns --timeout=120s
```

If a wait gate fails, day-2 stops with an error. Fix the issue and re-run `aba -d <cluster> day2`.

If no numbered subdirectories exist, the flat (legacy) mode is used automatically.

## Synchronize NTP Across Cluster Nodes

```
aba day2-ntp
```

- Ensures all nodes are connected to NTP servers. Time drift can cause installation or operation failures.

## OpenShift Virtualization Boot Sources

```
aba day2-virt
```

- Makes it easy to create RHEL, CentOS, or Fedora VMs from boot source images in your disconnected environment.
- Configures OpenShift Virtualization VM boot sources (RHEL, CentOS, Fedora) to import from your mirror registry instead of the unreachable upstream registries.
- **Prerequisite:** OpenShift Virtualization (`kubevirt-hyperconverged`) installed, and the boot source images from `templates/image-set-virt` mirrored (via `aba -d mirror sync` or `save`/`load`).

> **Why is this needed?** The OpenShift ImageStream import controller does [not use IDMS/ITMS mirror rules](https://docs.redhat.com/en/documentation/openshift_container_platform/4.22/html/postinstallation_configuration/post-install-image-config) — it contacts upstream registries directly. This command works around that limitation.

<!-- perma-link: backward compatibility -->
<a id="enable-openshift-update-service-osus"></a>

## Cluster Updates (OSUS)

#### Prerequisites

- `cincinnati-operator` included in the mirror
- `aba day2` already run (OperatorHub connected to mirror)

```
aba day2-osus
```

- Configures OpenShift to receive updates via your *internal mirror*. Enables controlled cluster upgrades from the OpenShift Console in disconnected environments.

### Updating a cluster in a fully disconnected environment

> **Important — channel must cover both versions:**
> The OpenShift channel configured in `aba.conf` (`ocp_channel`) must contain both your *current* cluster version and the *target* upgrade version in its upgrade graph.
> - **Z-stream** (e.g. 4.21.4 → 4.21.20): the `stable` channel for that minor version covers this automatically.
> - **Cross-minor** (e.g. 4.21.x → 4.22.1): set `ocp_channel=stable` (or `fast`), which includes upgrade paths from the previous minor version.
> - **Pre-release** (e.g. → 4.23.0-ec.2): use `ocp_channel=candidate`.
>
> If the channel does not include the current version as a valid starting point, the upgrade path will not be available — even if the target version's images are mirrored.

#### Using `--upgrade-to`

1. On the *connected workstation*, set the target version and save the upgrade images:

```bash
aba -d mirror --upgrade-to 4.22.1 save
```

This automatically configures the ImageSetConfiguration with `shortestPath`, `minVersion` (current) and `maxVersion` (target), then mirrors the required release images. A transfer config (`aba-transfer.tar`) is also created alongside the image archives, containing the ISC files, CLI binaries for the target version, and metadata. This is not an install bundle (`aba bundle`).

2. Copy all `*.tar` files to the *internal bastion*: `cp aba/mirror/data/*.tar /transfer-media/`
   - `mirror_*.tar` — OCP images archive
   - `aba-transfer.tar` — transfer config (ISC, CLIs, metadata)
3. On the bastion, place files in `mirror/data/`: `cp /transfer-media/*.tar ~/aba/mirror/data/`
4. (Optional) Inspect the transfer config: `aba -d mirror transfer-info`
5. Load images: `aba -d mirror load` (automatically unpacks the transfer config, updates version)
6. Integrate new mirrored content with the cluster: `aba -d <cluster name> day2`
7. Upgrade the cluster:

```bash
aba -d <cluster name> upgrade --dry-run        # List available versions in the mirror
aba -d <cluster name> upgrade                  # Upgrade to latest z-stream in mirror (e.g. 4.21.4 → 4.21.20)
aba -d <cluster name> upgrade --to 4.22.1      # Upgrade to a specific version (e.g. cross-minor)
```

> **Alternative upgrade methods:** Once the mirror is loaded and `day2` has been applied, you can also trigger the upgrade via:
> - **`oc adm upgrade --to <version>`** — standard OpenShift CLI (ensure `aba day2` has been run first)
> - **OpenShift Console** — if [OSUS](#cluster-updates-osus) is configured, available updates appear in the console for one-click upgrades
>
> `aba upgrade` is recommended because it handles `day2` integration and preflight checks automatically.

#### Manual method


1. Edit `aba/aba.conf` on the *connected workstation* to add operators/operator sets, then run `aba -d mirror save`.
  - Or, manually edit `aba/mirror/data/imageset-config.yaml` to add images or newer platform versions. To mirror for upgrades, adjust `min` and `max` versions manually — ABA does not manage these.
2. Copy all tar files to the *internal bastion*: `cp aba/mirror/data/*.tar /transfer-media/` (includes `mirror_*.tar` images and `aba-transfer.tar` transfer config with ISC, CLIs, and metadata).
3. On the bastion, place files in `mirror/data/`: `cp /transfer-media/*.tar ~/aba/mirror/data/`
4. (Optional) Inspect the transfer config: `aba -d mirror transfer-info`
5. Load images: `aba -d mirror load`
6. Integrate new mirrored content (operators, release images) with the cluster: `aba -d <cluster name> day2`
7. Add operators or upgrade OpenShift via the Console, `oc adm upgrade`, or `aba upgrade` (see [alternative upgrade methods](#updating-a-cluster-in-a-fully-disconnected-environment)).

### Updating a cluster in a partially disconnected environment

> **Important — channel must cover both versions:**
> The channel in `aba.conf` must contain both your current cluster version and the target version in its upgrade graph. See the note in [Updating a cluster in a fully disconnected environment](#updating-a-cluster-in-a-fully-disconnected-environment) for details.

#### Using `--upgrade-to`

1. On the *connected bastion*, set the target version and sync directly to the registry:

```bash
aba -d mirror --upgrade-to 4.22.1 sync
```

2. Integrate new mirrored content with the cluster: `aba -d <cluster name> day2`
3. Upgrade the cluster:

```bash
aba -d <cluster name> upgrade --dry-run        # List available versions in the mirror
aba -d <cluster name> upgrade                  # Upgrade to latest z-stream in mirror (e.g. 4.21.4 → 4.21.20)
aba -d <cluster name> upgrade --to 4.22.1      # Upgrade to a specific version (e.g. cross-minor)
```

Or use any of the [alternative upgrade methods](#updating-a-cluster-in-a-fully-disconnected-environment) (Console, `oc adm upgrade`) after running `aba day2`.

#### Manual method

1. Edit `aba/mirror/data/imageset-config.yaml` on the *connected bastion*.
2. Run: `aba -d mirror sync`
3. Integrate new mirrored content (operators, release images) with the cluster: `aba -d <cluster name> day2`
4. Add operators or upgrade OpenShift via the Console, `oc adm upgrade`, or `aba upgrade` (see [alternative upgrade methods](#updating-a-cluster-in-a-fully-disconnected-environment)).

[Back to top](#quick-start)

## Cluster Shutdown & Startup

### Graceful Shutdown

```bash
aba shutdown          # Cordon, drain, and shut down all nodes
aba shutdown --wait   # Same, but wait until all VMs are powered off
```

- Cordons all nodes (marks them unschedulable)
- Drains all pods from worker nodes
- Shuts down every node via SSH (falls back to `oc debug` if SSH is unavailable)
- Shows certificate expiry warnings — never leave a cluster shut down beyond the certificate renewal window
- With `--wait`: polls VMware/KVM until all VMs are powered off (bare-metal skips this)

### Startup

```bash
aba startup           # Power on VMs, uncordon nodes, approve CSRs, wait for Ready
```

- Powers on all cluster VMs (bare-metal: asks to power on the `bmc.conf` nodes through the BMC, else prompts you to power on servers manually)
- Waits for the cluster API to become reachable
- Uncordons all nodes and approves any pending CSRs
- Waits for all nodes to reach `Ready` state and all cluster operators to become available

### Rescue (Lost kubeconfig / Forgotten Password)

```bash
aba rescue
```

Use `aba rescue` when you have **lost the kubeconfig** or **forgotten the kubeadmin password** and cannot access the cluster through normal means. It works by:

1. SSHing into the first control-plane node (rendezvous IP) using the cluster SSH key
2. Using the node's local recovery kubeconfig (`localhost-recovery.kubeconfig`)
3. Uncordoning any nodes that are `SchedulingDisabled`
4. Approving any pending CSRs

After rescue completes, the cluster should be operational again. You can then retrieve credentials from `~/.aba/clusters/<name>/` or regenerate them.

### VM-Level Power Commands

These commands control VMs directly without performing any OpenShift-level drain or cordon:

| Command | Description |
|---------|-------------|
| `aba start` | Power on all cluster VMs |
| `aba stop` | Guest shutdown (VMware Tools / QEMU agent) — no drain. Bare metal: Redfish GracefulShutdown of each `bmc.conf` node |
| `aba poweroff` / `aba kill` | Immediate power off — no drain, no guest shutdown. Bare metal: Redfish ForceOff of each `bmc.conf` node |

> **Tip:** Prefer `aba shutdown` / `aba startup` for routine maintenance. Use `aba stop`/`aba start` only when you need quick VM-level power cycling without the full graceful workflow.

[Back to top](#quick-start)

# Prerequisites

<!-- perma-link: Red Hat Developers blog, Oct 2025 -->
<a id="common-prerequisites-for-both-environments"></a>
<!-- this is a perma-link from ABA blog, Oct 2025 -->

## Common Requirements

#### Root Access

- ABA runs as a normal (non-root) user and only invokes `sudo` for system-level operations (e.g. installing RPMs, configuring firewall rules, managing libvirt VMs). Alternatively, ABA can run entirely as root if preferred.
- Passwordless sudo is recommended for non-root operation but not required — ABA will prompt for a password when needed. See [How to configure passwordless sudo](#q-how-to-configure-passwordless-sudo).

#### Registry Host Resources

The registry (mirror) host is the server that runs your container image registry (OMR, Quay, or Docker) and stores all mirrored OpenShift and operator images.

- **Minimum**: 4 vCPUs, 8 GB RAM — sufficient for platform release images and most operators.
- **Recommended for large operator workloads** (e.g. RHOAI, GPU, AI/ML): 16 GB RAM minimum, ideally 24+ GB. These operators include very large image layers that cause Quay's gunicorn workers to buffer significant data in memory during upload. Insufficient RAM can trigger OOM kills mid-upload, leading to mirroring failures and corrupted image data in the registry that persists across retries — see the [troubleshooting FAQ](#q-aba-load-or-aba-sync-fails-with-context-deadline-exceeded-when-pushing-large-images-eg-rhoai).
- **Docker Registry** has a much lower memory footprint than Quay and is a good alternative when resources are constrained.
- **OMR v3** runs only on RHEL 9 or RHEL 10. On RHEL 8, use Docker or Quay.

#### Registry Password

The registry password (`reg_pw` in `mirror.conf`) is auto-generated if left empty. A password you set must be at least 8 characters, contain no whitespace, and must not include a single quote (`'`), a double quote (`"`), a backtick, or a dollar sign (`$`). `aba --reg-password` rejects those for every vendor. When the password is already in `mirror.conf`, Quay rejects the same four characters at install time. Docker and OMR do not.

#### Registry Storage

- Registry images are stored by default under your home directory. Use `data_dir=` in `mirror.conf` to change this.
- Minimum 30 GB for platform release images. 500 GB+ recommended when including Operators.
- The bastion running `oc-mirror` needs additional disk space for its cache and working directory (`mirror/data/`).

#### Network Configuration

- **DNS**: Configure the following A records matching your cluster name and base domain:
  - `api.<cluster>.<domain>` pointing to a free IP address (not assigned to any host — the cluster will host it as a virtual IP)
  - `*.apps.<cluster>.<domain>` (wildcard) pointing to a free IP address (same — a cluster-managed virtual IP)
  - For SNO: both records point to the *same IP address*
  - `registry.example.com` pointing to your mirror registry host
- **Registry Connectivity**: Cluster nodes must have network access to the mirror registry on its configured port (default 8443).
- **mDNS (Multicast DNS)**: The agent-based installer requires mDNS (UDP port 5353) to be allowed between cluster nodes. Ensure firewalls and switch ACLs do not block multicast traffic on the cluster network. See the "DNS" section in [this blog post](https://www.redhat.com/en/blog/fully-automated-openshift-deployments-with-vmware-vsphere) for details on how mDNS works in OpenShift deployments.
- **NTP**: An NTP server is required for time synchronization across all nodes.
- **Hardened hosts (DISA STIG, fapolicyd)**: ABA has been tested with DISA STIG profiles. If `fapolicyd` is active, you may need to add allow rules for ABA's tools and `openshift-install` under `/etc/fapolicyd/rules.d/`.

#### Example: Bare-metal Compact Cluster

See [Bare-metal Network Planning Example](docs/bare-metal-example.md) for a complete worked example showing a 3-node compact cluster with network topology diagram, DNS records, matching config files (`aba.conf`, `cluster.conf`, `mirror.conf`, `macs.conf`), firewall ports, and a pre-flight checklist.

#### Target Platform

- **Bare-metal**: Set `platform=bm` in `aba.conf` and manually boot nodes using the generated ISO.
  To assign specific MAC addresses to nodes (matching your DHCP reservations or physical NICs), create a `macs.conf` file in the cluster directory:
  ```
  cat > mycluster/macs.conf <<EOF
  00:50:56:20:ab:01
  00:50:56:20:ab:02
  00:50:56:20:ab:03
  EOF
  ```
  ABA extracts MAC addresses from this file and writes them into `agent-config.yaml`.
  Provide one MAC per node per network port (e.g., 3 masters × 1 port = 3 MACs; with port bonding, 3 masters × 2 ports = 6 MACs).
  MACs are assigned top-to-bottom, grouped by host — for example, with 2 bonded ports per node, the first 2 MACs go to host 1, the next 2 to host 2, and so on.
  The file format is flexible — MACs can appear anywhere on each line (surrounding text is ignored).
  For a new bare-metal cluster without `macs.conf`, ABA writes placeholder MACs (`xx:xx:xx:xx:xx:xx`) into `agent-config.yaml`. In a cluster directory without a `.primed` marker, `aba install` then pauses at the config review (unless `-y`) and stops if placeholders remain, before preflight (including BMC checks) runs and before the ISO is built.
  Provide the MACs in `macs.conf`, or replace the placeholders in `agent-config.yaml`, then re-run `aba install`. Without `macs.conf`, ABA keeps an existing `agent-config.yaml` unless `cluster.conf` is newer.
  The `mac_prefix` template in `cluster.conf` generates MACs only for VMware and KVM VMs.
- **VMware**: Ensure sufficient [vCenter privileges](https://docs.redhat.com/en/documentation/openshift_container_platform/latest/html/installing_on_vmware_vsphere/installer-provisioned-infrastructure#installation-vsphere-installer-infra-requirements_ipi-vsphere-installation-reqs). ABA uses [govc](https://github.com/vmware/govmomi/tree/main/govc) to create and manage VMs. Run `aba vmw` for interactive vCenter/ESXi configuration, or edit `vmware.conf` directly. See the [OpenShift documentation](https://docs.redhat.com/en/documentation/openshift_container_platform/latest).
- **KVM/libvirt**: Passwordless SSH from the bastion to the KVM host is required. Run `aba kvm` for interactive configuration, or edit `kvm.conf` directly to set the connection URI, storage pool, and bridge network.

<!-- perma-link: Red Hat Developers blog, Oct 2025 -->
<a id="existing-registry-prerequisites"></a>
<!-- this is a perma-link from ABA blog, Oct 2025 -->

#### Using an Existing Registry

   If you're using an existing registry, register it with ABA:
   ```
   aba -d mirror register --reg-host registry.example.com --pull-secret-mirror /path/to/pull-secret.json --ca-cert /path/to/rootCA.pem
   ```

   If the registry uses a non-default port:
   ```
   aba -d mirror register --reg-host registry.example.com --reg-port 5000 --pull-secret-mirror /path/to/ps.json --ca-cert /path/to/ca.pem
   ```

   Verify the connection: `aba -d mirror verify`

   After verification, proceed with `aba -d mirror load` or `aba -d mirror sync`.

   To deregister (removes local credentials only): `aba -d mirror unregister`

   Other useful commands: `aba -d mirror password` (regenerate pull secret), `aba -d mirror tidy` (clean stale metadata).

#### Example Credentials for an Existing Mirror Registry

   - `~/.aba/mirror/mirror/pull-secret-mirror.json`
      ```
      {
        "auths": {
          "registry.example.com:8443": {
            "auth": "aW5pdDpwNHNzdzByZA=="
          }
        }
      }
      ```
   - `~/.aba/mirror/mirror/rootCA.pem`
      ```
      -----BEGIN CERTIFICATE-----
      MIID5TCCAs2gAwIBAgIUH2G9oqba4oaGXagGL+nNe9mukyIwDQYJKoZIhvcNAQEL
      ...
      y8ohEyYwjm1acZDwgezz88bku+c4RHp7HOgb6r6zsvrYfuH3tKykDak=
      -----END CERTIFICATE-----
      ```

## Air-Gapped Prerequisites

To install OpenShift in a fully disconnected environment, you need one connected workstation and one disconnected bastion.

#### Connected Workstation

- RHEL 8/9/10 or Fedora with Internet access. See [Supported Architectures](#supported-architectures).
- Sudo or root access; passwordless sudo recommended (see [Common Requirements](#common-requirements)).
- [Install ABA](#install-aba).
- Red Hat pull secret saved to `~/.pull-secret.json` ([download here](https://console.redhat.com/openshift/install/pull-secret)).
- Install RPMs listed in `aba/templates/rpms-external.txt`, or let ABA use dnf. See [Installing RPMs](#installing-rpms).

<!-- perma-link: Red Hat Developers blog, Oct 2025 -->
<a id="internal-bastion-prerequisites"></a>
<!-- this is a perma-link from ABA blog, Oct 2025 -->

#### Internal Bastion

- RHEL 8, 9, or 10 within the disconnected environment.
- OMR v3 on this host requires RHEL 9 or RHEL 10. On RHEL 8, use Docker or Quay.
- Sudo or root access; passwordless sudo recommended (see [Common Requirements](#common-requirements)).
- Install RPMs listed in `aba/templates/rpms-internal.txt`. See [Installing RPMs](#installing-rpms).
- For OMR, Quay, or Docker on the Internal Bastion: passwordless SSH from the bastion to itself.
- For OMR, Quay, or Docker on a remote host: passwordless SSH from the Internal Bastion to that host.

After configuring these prerequisites, run `aba` (or `abatui`) to start the workflow.

## Partially Disconnected Prerequisites

In a *partially disconnected environment*, the *connected bastion* has limited (or proxy-based) Internet access.

> **Proxy note:** If the bastion reaches the Internet through a proxy, you can either export the standard proxy environment variables (`http_proxy`, `https_proxy`, `no_proxy`) in your shell before running ABA, or set them in `cluster.conf`. Either way, set `image_source=proxy` in `cluster.conf` — this tells ABA to configure the [Cluster-wide Proxy](https://docs.redhat.com/en/documentation/openshift_container_platform/4.16/html/networking/enable-cluster-wide-proxy) so cluster nodes route traffic through the proxy. CLI tools on the bastion (`oc-mirror`, `oc`, `curl`, etc.) inherit proxy settings from the shell environment.

#### Connected Bastion

- RHEL 8, 9, or 10 with access to both the Internet and the disconnected environment.
- OMR v3 on this host requires RHEL 9 or RHEL 10. On RHEL 8, use Docker or Quay.
- Sudo or root access; passwordless sudo recommended (see [Common Requirements](#common-requirements)).
- [Install ABA](#install-aba).
- Red Hat pull secret saved to `~/.pull-secret.json` ([download here](https://console.redhat.com/openshift/install/pull-secret)).
- Install RPMs listed in `aba/templates/rpms-external.txt`, or let ABA use dnf. See [Installing RPMs](#installing-rpms).
- For OMR, Quay, or Docker locally: passwordless SSH from the bastion to itself.
- For OMR, Quay, or Docker on a remote host: passwordless SSH from the bastion to that host.

After configuring these prerequisites, run `aba` (or `abatui`) to start the workflow.

# Command Reference

### Mirror Registry Commands


| Command                    | Description                                                   |
| -------------------------- | ------------------------------------------------------------- |
| `aba -d mirror install`    | Install OMR, Quay, or Docker registry (locally or remotely)   |
| `aba -d mirror sync`       | Copy images from the Internet into the mirror (mirror2mirror) |
| `aba -d mirror save`       | Copy images from the Internet to disk (mirror2disk)           |
| `aba -d mirror load`       | Copy images from disk to the mirror (disk2mirror)             |
| `aba -d mirror verify`     | Verify mirror registry connection                             |
| `aba -d mirror register`   | Register an existing registry                                 |
| `aba -d mirror unregister` | Deregister a registry (removes local creds only)              |
| `aba -d mirror password`   | Regenerate pull secret for existing registry                  |
| `aba -d mirror tidy`       | Clean up stale metadata from a previous run                   |
| `aba -d mirror transfer-info` | Inspect a pending transfer config (version, operators, upgrade target) |
| `aba -d mirror uninstall`  | Uninstall the registry (data directory is preserved)          |
| `aba -d mirror uninstall --delete-data` | Uninstall the registry and remove all data          |
| `aba -d mirror stop`      | Stop the mirror registry (data preserved; safe to copy data dir) |
| `aba -d mirror start`     | Start a previously stopped mirror registry                    |
| `aba -d mirror upgrade`   | Upgrade the installed Quay registry and renew its server cert (CA unchanged) |


### Cluster Commands


| Command                         | Description                                                   |
| ------------------------------- | ------------------------------------------------------------- |
| `aba cluster --name <name> --type <sno\|compact\|standard>` | Create cluster directory and configure |
| `aba info`                      | Display kubeadmin password and cluster information            |
| `aba terminal`                  | Interactive shell logged into the cluster (oc ready, bash completion) |
| `aba login`                     | Display `oc login` command. Use: `. <(aba login)`             |
| `aba setpassword`               | Set the kubeadmin password (at least 23 characters, read from stdin). |
| `aba shell`                     | Display kubeconfig export. Use: `. <(aba shell)`              |
| `aba day2`                      | Integrate mirror into OpenShift (IDMS, catalogs, signatures)  |
| `aba day2-ntp`                  | Configure cluster NTP                                         |
| `aba day2-virt`                 | Configure OpenShift Virtualization boot sources for disconnected |
| `aba day2-osus`                 | Configure OpenShift Update Service                            |
| `aba upgrade [--to <ver>]`      | Upgrade cluster via local mirror. Auto-detects latest z-stream if `--to` omitted. `--dry-run` lists versions. `--dry-run --shell` for machine-readable output. |
| `aba shutdown`                  | Gracefully shut down a cluster. `--wait` waits for power-off. |
| `aba startup`                   | Gracefully start up a cluster                                 |
| `aba rescue`                    | Recover a cluster (uncordon nodes, approve pending CSRs)      |
| `aba run --cmd "oc get nodes"`  | Run an arbitrary `oc` command (default: `oc get co`)          |
| `aba ssh`                       | SSH to the rendezvous node                                    |
| `aba mon`                       | Monitor cluster installation                                  |
| `aba -d <cluster> unstick`      | Recover a stalled cluster install by recycling crashlooping and failed pods |


### VM Commands (VMware / KVM)


| Command        | Description                                              |
| -------------- | -------------------------------------------------------- |
| `aba ls`       | List cluster VMs and their state                         |
| `aba create`   | Create cluster VMs. Use `--start` to also power them on. |
| `aba start`    | Power on all cluster VMs                                 |
| `aba stop`     | Guest shutdown VMs (no OpenShift drain/cordon)           |
| `aba poweroff` | Power off VMs immediately                                |
| `aba kill`     | Same as `poweroff`                                       |
| `aba refresh`  | Delete, re-create, and start VMs (reinstalls cluster)    |
| `aba upload`   | Re-upload the agent ISO without recreating VMs           |
| `aba delete`   | Delete all cluster VMs                                   |


### Bundle Commands


| Command              | Description                                                |
| -------------------- | ---------------------------------------------------------- |
| `aba bundle`         | Create an install bundle archive. See `aba bundle --help`. |
| `aba bundle --light` | Create a light bundle (excludes image-set archives)        |
| `aba tar`            | Create an install bundle from the current repo             |
| `aba tarrepo`        | Create a bundle excluding image-set archives               |


### Other Commands


| Command               | Description                                                        |
| --------------------- | ------------------------------------------------------------------ |
| `aba`                 | Interactive mode — guides you through the workflow                 |
| `abatui`              | TUI wizard — full guided workflow (`--direct`, `--disco`, `--conno`) |
| `aba ocp-versions`    | Show a table of latest OpenShift versions per channel              |
| `aba show-operators`  | List available operators (`--certified`, `--community`, `--all`)   |
| `aba show-op-sets`    | List available operator sets and their descriptions                |
| `aba -d cli download` | Download all required CLI tools                                    |
| `aba -d cli install`  | Download and install CLI binaries to `~/bin`                       |
| `aba clean`           | Remove generated files, preserving configuration                   |
| `aba reset --force`   | Full reset — returns directory to unpacked state (**destructive**) |
| `aba --help`          | Show help and available options                                    |
| `aba help`            | Alias for `--help`                                                 |
| `aba --version`       | Print ABA version                                                  |


[Back to top](#quick-start)

<!-- perma-link: backward compatibility -->
<a id="advanced-use"></a>

# Advanced Topics

## Named Mirror Directories (Enclaves)

ABA supports named mirror directories for managing multiple independent registries — useful for serving different enclaves, teams, or use-cases from a single bastion host.

**Create a named mirror:**

```bash
aba mirror --name mymirror
```

This creates a `mymirror/` directory with a fresh `mirror.conf`. Edit it to set registry host, port, vendor, etc.

**One-liner with options:**

```bash
aba mirror --name mymirror --vendor docker --reg-port 5000
```

**Use the named mirror:**

```bash
aba -d mymirror install     # Install the registry
aba -d mymirror sync        # Sync images
aba -d mymirror verify      # Verify registry access
aba -d mymirror uninstall   # Uninstall the registry
```

**Register an existing external registry as a named mirror:**

```bash
aba mirror --name enclave1
aba -d enclave1 register \
    --reg-host registry.enclave1.example.com \
    --pull-secret-mirror /path/to/ps.json \
    --ca-cert /path/to/ca.pem
aba -d enclave1 verify
```

**Create a cluster that uses the named mirror:**

```bash
aba cluster \
    -n mycluster \
    --type sno \
    --image-source enclave1 \
    --starting-ip 10.0.1.50
```

The `--image-source` flag (or legacy `--mirror-name`) sets `image_source=enclave1` in `cluster.conf`. Each named mirror has its own `mirror.conf` and credentials stored in `~/.aba/mirror/<name>/`.

You can also override `ops` and `op_sets` in each mirror's `mirror.conf` to use different operators per mirror.

## Externalized State (`~/.aba/`)

ABA stores the installed state of mirrors and clusters externally in `~/.aba/`, separate from the working directories.
This means:

- **Clusters survive directory deletion.** If you delete a cluster directory (e.g. `rm -rf sno/`), ABA can recreate it from the saved state and still delete the VMs: `aba --dir sno delete`.
- **Config drift is detected.** If you edit `cluster.conf` after install (e.g. change `base_domain`), ABA warns you and uses the installed values.
- **Auth files are safe.** `kubeconfig` and `kubeadmin-password` are stored in `~/.aba/clusters/<name>/` (mode 700).

**What's stored:**

| Location | Contents |
|---|---|
| `~/.aba/clusters/<name>/` | `state.sh`, `kubeconfig`, `kubeadmin-password`, `backup/` (config snapshots) |
| `~/.aba/mirror/<name>/` | `state.sh`, `rootCA.pem`, `pull-secret-mirror.json`, `backup/` (config snapshots) |

**Note:** `aba reset` does **not** delete `~/.aba/` — externalized state is preserved across resets.
Convenience symlinks (`clusterstate`, `regcreds`) in the working directory point to the external state for easy browsing.

## Supported Architectures

ABA supports the following architectures, automatically detecting the host and downloading the correct OpenShift binaries. A mirror follows this machine. Use `aba bundle --arch` to build a bundle for another architecture ([Architecture](#mirror-arch)).


| Architecture     | `uname -m` | Status                                              |
| ---------------- | ---------- | --------------------------------------------------- |
| Intel/AMD        | `x86_64`   | Fully tested                                        |
| ARM              | `aarch64`  | Mirror sync, ISO creation and SNO install on Mac M1 |
| IBM Z (System Z) | `s390x`    | Mirror sync and ISO creation, tested                |
| IBM Power        | `ppc64le`  | Supported and working                               |


**Notes on s390x and ppc64le:**

- Only `platform: none` is supported. ABA automatically selects this for non-SNO deployments.
- For compact and standard clusters, you must provide an external load balancer for API and Ingress VIPs.

**Notes on arm64:**

- Tested on Mac M1 with arm64 VMware Fusion VMs. The generated ISO was used to complete OpenShift installation in a second arm64 VM on the same private network.

## Running ABA in a Container

```
podman run -it --rm --name centos9 quay.io/centos/centos:stream9
bash-5.1# bash -c "$(curl -fsSL https://raw.githubusercontent.com/sjbylo/aba/refs/heads/main/install)"
bash-5.1# cd aba
bash-5.1# aba
```

Tested on Mac M1 (`arm64`). Caveats: installing *Mirror Registry for Red Hat OpenShift* (OMR or Quay) on a remote host from inside the container may not work on arm64.

**Tested use case:** An ISO generated from within the arm64 container successfully installed OpenShift on an M1 Mac using VMware Fusion.

## Sigstore Signature Handling

ABA installs a per-user [registries.d](https://github.com/containers/image/blob/main/docs/containers-registries.d.5.md) configuration that controls sigstore OCI signature fetching during mirroring.

`aba-sigstore.yaml` disables sigstore by default and enables it for OpenShift release images (`quay.io/openshift-release-dev`). `registry.redhat.io.yaml` and `registry.access.redhat.com.yaml` carry the Red Hat registries. Those are the same filenames the OS and oc-mirror 2.0 already use, so the namespace is defined once when the files are copied into one directory.

> **Note:** Starting with OpenShift 4.21, image signatures are verified for Red Hat images via `ClusterImagePolicy`.
> ABA ensures Red Hat signatures are mirrored alongside images so verification works in disconnected environments.
> See [Manage secure signatures with sigstore](https://docs.redhat.com/en/documentation/openshift_container_platform/4.21/html/nodes/nodes-sigstore-using) for background.
> To disable signature verification, see [How to disable container image signature verification](https://access.redhat.com/solutions/7047477).

To customise, edit the files in `~/.config/containers/registries.d/`.
For full details, see [containers-registries.d(5)](https://github.com/containers/image/blob/main/docs/containers-registries.d.5.md) and the [Red Hat container signing documentation](https://docs.redhat.com/en/documentation/red_hat_enterprise_linux/8/html/building_running_and_managing_containers/assembly_signing-container-images_building-running-and-managing-containers).

## Prompt Control

ABA prompts the user for confirmation at key steps. These flags control that behavior:


| Flag                    | Effect                                                         |
| ----------------------- | -------------------------------------------------------------- |
| `-y`                    | Accept defaults for this invocation only                       |
| `-Y`, `--yes-permanent` | Accept defaults permanently (writes `ask=false` to `aba.conf`) |
| `--ask`, `-a`           | Re-enable prompts permanently                                  |
| `--noask`               | Disable prompts permanently                                    |
| `--interactive`         | Force interactive mode for this invocation                     |


For CI/CD or scripted usage, use `-y` or `-Y` to avoid interactive prompts. **Use with caution** — some default answers are destructive (e.g. overwriting existing configuration or deleting resources).

## User Configuration

ABA creates a user-level configuration file at `~/.aba/config` during installation. Settings here apply system-wide for the current user. Values are commented out by default.


| Setting                          | Default      | Description                                                                                             |
| -------------------------------- | ------------ | ------------------------------------------------------------------------------------------------------- |
| `CATALOG_INDEX_DOWNLOAD_TIMEOUT` | `20m`        | Timeout for catalog index downloads                                                                     |
| `CATALOG_CACHE_TTL`              | `12h`        | Cache TTL for downloaded catalog indexes                                                                |
| `CATALOG_MAX_PARALLEL`           | `3`          | Concurrent catalog downloads (max 3)                                                                    |
| `OC_MIRROR_IMAGE_TIMEOUT`        | `40m`        | Per-image timeout for `oc-mirror` — increase for large operators (e.g. RHOAI); see [FAQ](#q-aba-load-or-aba-sync-fails-with-context-deadline-exceeded-when-pushing-large-images-eg-rhoai) |
| `OC_MIRROR_PARALLEL_IMAGES`      | `8`          | Concurrent images during mirroring                                                                      |
| `OC_MIRROR_SINCE`                | `2020-01-01` | Date for `--since` during save (ensures self-contained archives)                                        |
| `OC_MIRROR_FLAGS`                | *(empty)*    | Extra flags for every `oc-mirror` invocation (e.g. `--remove-signatures=true`)                          |


**Environment variables** (export in `~/.bashrc` or shell):


| Variable            | Default     | Description                                     |
| ------------------- | ----------- | ----------------------------------------------- |
| `ABA_CACHE_TTL`     | `100m`      | Cache TTL for release and Cincinnati graph data |
| `ABA_INSTALL_IFACE` | *(auto)*    | Override network interface for auto-detection   |
| `PLAIN_OUTPUT`      | *(unset)*   | Disable color output (for CI/CD)                |
| `OC_MIRROR_CACHE`   | *(derived)* | Override oc-mirror cache location               |
| `TMPDIR`            | *(derived)* | Override temp directory for oc-mirror           |


To change cache and temp directories, set `data_dir` in `mirror.conf`. To override independently, export `OC_MIRROR_CACHE` and/or `TMPDIR`.

**oc-mirror cache and TMPDIR:** By default, ABA sets these under the `data_dir` path in `mirror.conf` (e.g. `data_dir=/mnt/large/disk` puts cache at `/mnt/large/disk/.oc-mirror/.cache`).

## How Make Drives ABA

ABA uses `make` to define and process all dependencies. Because of this, ABA usually knows what to do next — just run `aba` again after making changes or fixing issues.

`make` tracks file dependencies and only re-runs steps when inputs change, a natural fit for ABA's multi-stage workflow (configure, mirror, install).

## Installing RPMs

- The *bastion* must be able to install required RPM packages.
- If RPMs cannot be installed using `sudo dnf install ...`, ensure they are pre-installed.
- For disconnected RPM transfer: `aba -d rpms download` on the *connected workstation*, then copy to bastion and install with `dnf localinstall rpms/*.rpm`.
**Note:** This works only if the workstation and bastion are running the **exact same RHEL version**.

## Installing from the Dev Branch

```
bash -c "$(curl -fsSL https://raw.githubusercontent.com/sjbylo/aba/refs/heads/dev/install)" -- dev
```

## Pre-release Versions (RC / EC)

ABA supports installing OpenShift Release Candidates (RC) and Engineering Candidates (EC) for testing purposes:

```bash
aba --channel candidate --version 4.22.0-rc.1
aba --channel candidate --version 4.23.0-ec.3
```

Or set directly in `aba.conf`:

```
ocp_channel=candidate
ocp_version=4.22.0-rc.1
```

- Pre-release format: `X.Y.Z-rc.N` (release candidate) or `X.Y.Z-ec.N` (engineering candidate). The suffix must be lowercase.
- Use the `candidate` channel for pre-release versions.
- ABA shows a warning: `Pre-release version '…' — not for production use.`
- EC versions automatically download CLI tools from the `ocp-dev-preview/` CDN path.
- Pre-release versions follow the same workflow as GA versions — no special steps required.

## Uninstalling ABA

Run on the disconnected bastion:

```
cd aba
aba -d mirror uninstall    # Uninstall the registry (data directory is preserved by default)
aba -d mirror unregister   # Or, deregister an existing registry (removes creds only)
cd ..
rm -rf aba
sudo rm -f "$(which aba)" "$(which abatui 2>/dev/null)"
rm -rf ~/.aba              # Remove externalized state (kubeconfigs, cache, runner state, logs)
```

> **Note:** `aba -d mirror uninstall` preserves the registry data directory so you can reinstall later without re-mirroring images. To remove everything: `aba -d mirror uninstall --delete-data`.

Run on the workstation or laptop:

```
rm -rf aba
sudo rm -f "$(which aba)" "$(which abatui 2>/dev/null)"
rm -rf ~/.aba              # Remove externalized state
```

> **Warning:** `~/.aba/` contains externalized cluster state (kubeconfigs, passwords, registry credentials), runner locks, cache, and logs. Back up `~/.aba/clusters/` before removing — you will need the kubeconfig and kubeadmin password to access any running clusters. It survives `aba reset` and must be removed separately for a full uninstall.

To re-install ABA, see [Install ABA](#install-aba).

[Back to top](#quick-start)

# Further Reading

- [How to operate OpenShift in air-gapped environments](https://developers.redhat.com/articles/2026/03/19/how-operate-openshift-air-gapped-environments) (Red Hat Developers, Mar 2026)
- [Simplify OpenShift installation in air-gapped environments](https://developers.redhat.com/articles/2025/10/14/simplify-openshift-installation-air-gapped-environments) (Red Hat Developers, Oct 2025)

<!-- perma-link: backward compatibility -->
<a id="frequently-asked-questions-faq"></a>

# FAQ

### Setup and Platform

## Q: How do I set up DNS and NTP for my clusters automatically?

**Use `aba setup dns` and `aba setup ntp`.**
These configure your bastion as the DNS and NTP server for the cluster network.
Once DNS is set up, ABA automatically manages per-cluster DNS records (api and apps wildcard) during cluster install and delete.
See [Automatic DNS and NTP Setup](#automatic-dns-and-ntp-setup) for details and options.

---

## Q: Does ABA know what RPM packages to install?

**Yes.** ABA uses predefined package lists:

- *Connected workstation*: `aba/templates/rpms-external.txt`
- *Disconnected bastion*: `aba/templates/rpms-internal.txt`
- *Remote mirror host*: `aba/templates/rpms-remote.txt`

---

## Q: Does ABA support ARM, s390x, or ppc64le?

**Yes.** ABA supports x86_64, aarch64 (ARM), s390x (IBM Z), and ppc64le (IBM Power). ABA automatically detects the host architecture. For ARM, use an existing registry or the Docker registry (no official Quay installer). For s390x/ppc64le, ABA uses `platform: none` for non-SNO clusters — you need an external load balancer.

---

## Q: How do I run ABA on LinuxONE Community Cloud?

The [LinuxONE Community Cloud](https://github.com/linuxone-community-cloud/technical-resources) ships with iptables rules that only allow SSH by default. You must manually open the registry port:

```bash
sudo iptables -I INPUT 1 -p tcp --dport 8443 -j ACCEPT
sudo nft flush chain ip raw PREROUTING
sudo nft flush chain ip raw OUTPUT
sudo iptables -P FORWARD ACCEPT && sudo iptables -F FORWARD
sudo bash -c "iptables-save > /etc/sysconfig/iptables.save"
```

See `scripts/reg-install-docker.sh` and `scripts/reg-install.sh` for details.

---

## Q: Can ABA run inside a container?

**Preferably, run ABA on an x86 or ARM RHEL 8/9/10 host.** ABA has been tested in a container (see [Running ABA in a Container](#running-aba-in-a-container)), but be aware of storage, permission, and tool compatibility caveats.

---

## Q: Can I use ABA to install OpenShift on User Provisioned Infrastructure (UPI)?

**Yes.** ABA can set up the registry and generate `install-config.yaml` for UPI. Once your cluster is running (regardless of how it was installed — UPI, IPI, Assisted Installer, or any other method), use `aba import` to bring it under ABA management:

```bash
aba import --kubeconfig /path/to/kubeconfig
```

This auto-detects the cluster's identity, network topology, and image source from the live API, then creates a fully managed cluster directory. After import, all ABA lifecycle commands work: `day2`, `upgrade`, `getco`, `shell`, `shutdown`, `startup`, etc. See `aba import --help` for all options.

---

### Configuration

## Q: Can I install a pre-release (RC or EC) version of OpenShift?

**Yes.** Use `--channel candidate --version X.Y.Z-rc.N` (or `-ec.N`). See [Pre-release Versions (RC / EC)](#pre-release-versions-rc--ec) in Advanced Topics for details.

---

## Q: Can bonds and/or VLAN be configured on my nodes?

**Yes.** Configure bonds and/or VLAN in `cluster.conf`. If you list more than one network interface in `ports` (comma-separated), ABA creates a bond. If you provide a `vlan` tag, ABA configures VLAN. Both can be used together.
ABA configures the machine network for installation — optionally with one bond and/or one VLAN. Additional networks (storage, backup, application) can be added after OpenShift is running using [NMState](https://docs.redhat.com/en/documentation/openshift_container_platform/latest/html/kubernetes_nmstate/k8s-nmstate-updating-node-network-config). For more complex pre-install networking, edit `agent-config.yaml` directly.

---

## Q: How can I determine the network interface names of my bare-metal servers?

Boot your servers using the Red Hat CoreOS live DVD and check `ip a`.

---

## Q: How much disk space do I need when using ABA?

Running out of disk space is the most common issue!

**Minimum:** 30 GB for OpenShift base images only.
**Recommended:** 500 GB -- 1 TB if including Operators, CLI tools, or full install bundles.

Note that `oc-mirror` maintains its own image cache (by default under `~/.oc-mirror/.cache/`). This cache can grow to the same size as the image-set archives themselves, so plan for approximately double the image data when estimating disk requirements.

---

## Q: Can I install Operators from community catalogs?

**Yes.** ABA supports three Red Hat operator catalogs: redhat-operator, certified-operator, and community-operator.

---

## Q: What is a CatalogSource and why does `aba day2` warn about missing CatalogSource files?

A **CatalogSource** is an OpenShift resource that tells OperatorHub where to find the operator catalog index image in your mirror registry. Without it, OperatorHub cannot discover or install mirrored operators.

`oc-mirror` generates CatalogSource files (named `cs-*-index*.yaml`) automatically when it mirrors operator images. If you see `aba day2` warn about missing CatalogSource files, it means your `imageset-config.yaml` includes operators but the CatalogSource files were not generated — typically because `aba -d mirror sync` or `aba -d mirror save`/`aba -d mirror load` has not yet been run with operators configured.

**To fix:** Follow the steps in [Adding Operators to the Mirror Registry](#adding-operators-to-the-mirror-registry), then re-run `aba day2`.

If your mirror was populated with only platform release images (no operators), this warning does not appear.

---

## Q: Where are cluster types (SNO, compact, standard) configured?

Set during cluster creation:

```
aba cluster --name mycluster --type sno|compact|standard
```

In `cluster.conf`: `num_masters` and `num_workers` define the topology.

---

## Q: How to configure passwordless sudo?

```
echo "$(whoami) ALL=(root) NOPASSWD:ALL" | sudo tee -a /etc/sudoers.d/$(whoami)
```

Or as root:

```
echo "username ALL=(root) NOPASSWD:ALL" > /etc/sudoers.d/username
```

---

## Q: Is there a discussion forum?

Post to [GitHub Discussions](https://github.com/sjbylo/aba/discussions).
Post issues to [GitHub Issues](https://github.com/sjbylo/aba/issues).
Join the Red Hat [Slack Channel](https://red.ht/slack-forum-aba).

---

## Q: Can ABA be used to manage the full lifecycle of the oc-mirror image configuration (image-config.yaml)?

ABA helps jumpstart installations by generating day-zero image-set configurations. For ongoing maintenance and lifecycle management, try the [oc-mirror Web App](https://github.com/yakovbeder/oc-mirror-web-app/).

---

## Q: Why does `aba day2` need the working-dir?

`aba day2` applies IDMS/ITMS, CatalogSources, and signatures generated by `oc-mirror` during `sync`, `save`, or `load`. These artifacts live in `mirror/data/working-dir/`.

In standard workflows, the host running `oc-mirror` is the same host running `aba day2`, so the directory is already present. If the mirror was set up from a different host, copy `mirror/data/working-dir/` to the host running `aba day2`.


## Q: Can I get machine-readable output from aba commands?

Some commands support `--shell` for sourceable key=value output, useful for scripting:

```bash
eval "$(aba -d mycluster upgrade --dry-run --shell)"
echo "Current: $upgrade_current_ver"
echo "Available: $upgrade_versions"
echo "Conditional: $upgrade_conditional"

eval "$(aba -d mirror transfer-info --shell)"
echo "OCP version: $transfer_ocp_version"
```

The `--shell` flag is currently supported by `status`, `mirror status`, `cluster status`, `upgrade --dry-run`, and `transfer-info`.

---

### Troubleshooting

> See also the [Troubleshooting guide](Troubleshooting.md) for cluster install issues (bootstrap failures, stuck pods, rendezvous node debugging, vSphere preflight).

## Q: Pushing images to the Quay mirror (e.g. aba load/sync) often fails, even after re-trying several times! What can I do?

Docker Registry is supported by ABA as a lighter alternative (note: Red Hat does not officially support Docker Registry for OpenShift mirroring):

```
aba -d mirror uninstall                        # Uninstall Quay
aba -d mirror install --vendor docker          # Install Docker Registry
aba -d mirror verify                           # Verify, then use as usual
```

Or try OMR (v3, Tech Preview) — the next-generation mirror registry:

```
aba -d mirror uninstall                        # Uninstall Quay
aba -d mirror install --vendor omr             # Install OMR (Tech Preview, RHEL 9 or RHEL 10)
aba -d mirror verify                           # Verify, then use as usual
```

To uninstall: `aba -d mirror uninstall`

Note: The Quay mirror registry is supported by Red Hat. OMR (v3) is in Tech Preview and runs on RHEL 9 or RHEL 10. On RHEL 8, use Docker or Quay. Docker Registry is not officially supported by Red Hat.

---

## Q: `aba load` or `aba sync` fails with "manifest invalid" for NVIDIA GPU images from `nvcr.io`

When using the **Quay** mirror registry, loading NVIDIA GPU operator images may fail with errors like:

```
error: unable to push manifest list ... manifest invalid
error: unable to push ... manifest list cannot be converted
```

Images from `nvcr.io` (e.g. `dra-driver-nvidia-gpu`, `dcgm-exporter`, `kubevirt-gpu-device-plugin`) use multi-arch manifest lists that the Quay appliance cannot handle correctly. The `aba save` step works fine — the error only appears during `aba load` or `aba sync` when pushing to the registry.

**Fix:** Switch to **OMR v3** or **Docker Registry**, which handle multi-arch manifest lists correctly:

```
aba -d mirror uninstall                        # Uninstall Quay
aba -d mirror install --vendor omr             # Install OMR v3 (RHEL 9 or RHEL 10)
aba -d mirror load                             # Reload — all images succeed
```

On RHEL 8, OMR v3 will not start. Use the Docker commands below.

Or use Docker Registry:

```
aba -d mirror uninstall
aba -d mirror install --vendor docker
aba -d mirror load
```

This is especially important for **NVIDIA DRA (Dynamic Resource Allocation)** workflows — the `dra-driver-nvidia-gpu` image is critical for the DRA controller and will not load into Quay.

---

## Q: `aba load` or `aba sync` fails with "context deadline exceeded" when pushing large images (e.g. RHOAI)

This typically means the Quay registry ran out of memory. Quay's gunicorn workers buffer upload data in memory, and large image layers (common with AI/ML operators like RHOAI) can cause the Linux OOM killer to terminate the registry process mid-upload.

**Diagnose** by checking the kernel log on the registry host:

```
sudo dmesg -T | grep -iE 'out of mem|killed'
```

If you see output like this, the OOM killer terminated Quay:

```
[Mon Aug 24 20:37:15 2026] Out of memory: Killed process 1482427 (gunicorn) total-vm:22652560kB, anon-rss:10455192kB
```

**Fixes** (in order of preference):

1. **Add more RAM** to the registry host — at least 16 GB, ideally 24+ GB for AI/ML operator workloads.
2. **Increase swap space** — a larger swap partition lets gunicorn survive memory spikes (slower but prevents OOM kills).
3. **Switch to Docker Registry** — much lower memory footprint (see the FAQ entry above).
4. **Increase the per-image timeout** — if transfers are slow but not OOM-related, increase the timeout by adding `OC_MIRROR_IMAGE_TIMEOUT=60m` (or higher) to `~/.aba/config`. The default is `40m`; the upstream `oc-mirror` default is only `10m`.

In general, if you experience timeouts or failures during mirroring, consider increasing the registry host's resources — more RAM, faster CPUs, and better disk I/O (e.g. SSD) all help with large image workloads.

After fixing the issue, retry with `aba -d mirror load --retry` (or `sync --retry`).

---

## Q: `aba -d mirror load` fails with "network is unreachable" in an air-gapped environment

Known `oc-mirror v2` issue where load incorrectly contacts the source registry. ABA has implemented a permanent workaround by using manifests instead of tags for image references, which avoids the network lookup entirely.

**Manual workaround** (if you still encounter this with older ABA versions):

```
aba -d mirror clean                            # Clear oc-mirror working state
aba -d mirror load                             # Retry
```

`clean` removes stale state (`data/working-dir/`) while preserving saved images and configuration.

---

## Q: `aba load` or `aba sync` fails with "manifest unknown" or "localhost:55000" errors

`oc-mirror` uses an internal cache registry on port 55000. Stale or corrupt cache data can cause "manifest unknown" errors. To fix:

```
rm -rf ~/.oc-mirror/.cache                     # Clear the oc-mirror cache
aba -d mirror load                             # Retry
```

If the error persists, also kill any stale `oc-mirror` processes (`pkill -f oc-mirror`) and retry.

---

## Q: My bastion is on a different network than the cluster nodes. Pre-flight checks fail — what can I do?

Set `verify_conf=conf` to validate only configuration files:

```
aba --verify conf
```

Or edit `aba.conf`: `verify_conf=conf`

See [Controlling validation with verify_conf](#controlling-validation-with-verify_conf) for details.

---

## Q: I accidentally uninstalled my mirror registry, how can I recover?

Since `aba -d mirror uninstall` preserves the data directory by default, simply re-install and your images are intact:

1. Re-install: `aba -d mirror install`
2. Verify: `aba -d mirror verify`
3. Start the cluster. Check `oc whoami`.
4. Delete old config:
  ```
   oc delete cm registry-config -n openshift-config
   oc delete catalogsource redhat-operators -n openshift-marketplace
  ```
5. Re-create cluster.conf: `rm -rf sno; aba cluster -n sno -t sno -i 10.0.1.202 -s cluster.conf`
6. Run: `aba -d sno day2`
7. Wait 2-3 minutes and check OperatorHub in the Console.

> If you used `--delete-data`, the image data is gone. You will need to re-mirror images with `aba -d mirror sync` or `aba -d mirror load` before the registry is usable again.

---

## Q: I see the error *load pubkey "/home/joe/.ssh/quay_installer": Invalid key length* when installing Quay/loading images, what can I do?

Delete and re-create the key:

```
rm -f $HOME/.ssh/quay_installer*
ssh-keygen -t ed25519 -f $HOME/.ssh/quay_installer -N ''
cat $HOME/.ssh/quay_installer.pub >> $HOME/.ssh/authorized_keys
```

[Back to top](#quick-start)

---

## Q: How do I get a trace log for debugging?

Every `aba` invocation logs full output to `~/.aba/logs/trace.log` (last 5 rotated as `trace.log.0` … `trace.log.4`). When requesting help, attach the relevant trace file — but **review and redact sensitive data first** (kubeadmin passwords, registry credentials).

---

## Q: How can I get the `oc` binary for other operating systems (e.g. Windows or Mac)?

The OpenShift release payload includes a `cli-artifacts` image that contains pre-built binaries for Linux, Mac, and Windows.
After mirroring images to your internal registry, extract all tool archives with:

```bash
# Extract all tool archives from the mirrored release payload
oc adm release extract --tools \
   --from=<registry>:<port>/<path>/release-images:<version>-<arch> \
   --to=/tmp/ocp-tools

# Example with a typical ABA mirror setup
oc adm release extract --tools \
   --from=registry.example.com:8443/openshift/release-images:4.22.14-x86_64 \
   --to=/tmp/ocp-tools
```

This produces archives for every OS and architecture, including:

| Archive | Contents |
|---|---|
| `openshift-client-linux-amd64-*.tar.gz` | `oc` + `kubectl` for Linux x86_64 |
| `openshift-client-linux-amd64-rhel8-*.tar.gz` | `oc` built for RHEL 8 (older glibc) |
| `openshift-client-linux-amd64-rhel9-*.tar.gz` | `oc` built for RHEL 9 |
| `openshift-client-mac-*.tar.gz` | `oc` + `kubectl` for macOS (Intel) |
| `openshift-client-mac-arm64-*.tar.gz` | `oc` + `kubectl` for macOS (Apple Silicon) |
| `openshift-client-windows-*.zip` | `oc.exe` for Windows |
| `openshift-install-linux-*.tar.gz` | `openshift-install` |
| `ccoctl-linux-*.tar.gz` | Cloud Credential Operator utility (`ccoctl`) |
| `sha256sum.txt` | Checksums for all archives |

For example, to get the Windows `oc.exe`:

```bash
unzip /tmp/ocp-tools/openshift-client-windows-*.zip -d /tmp/oc-windows
```

---

[Back to top](#quick-start)

# Feature Backlog and Ideas

Have an idea for a feature or found something that could work better? Create a [GitHub issue](https://github.com/sjbylo/aba/issues/new) and tell us about it.

- ~~Support libvirt (as well as vSphere).~~
- Generally improve the user experience (UX) of ABA.
- Offer PXE boot as alternative to ISO.
- Prompt user to run `aba day2` (or run it automatically), after (new) operators have been pushed to the registry.
- Configure htpasswd login, add users, disable kubeadmin.
- Enable aba to work in a container (this has been partially verified/implemented, see below).
- Keep platform and operator image types separate in the registry and not all under the same path.
- Using oc-mirror v2, fetch all operator dependencies automatically.
- Configure ACM (if installed) to be ready to install clusters from the mirror registry (HostInv).
- ~~Finish full testing for arm64, partial testing complete.~~
- ~~Added ability to use the Docker Registry instead of Quay — now first-class with remote install, CLI, and TUI support.~~
- ~~Auto-refresh the Operator Catalogs (indexes) after they become stale (e.g. after 1 day).~~
- ~~Named mirror directories for managing multiple enclaves (`aba mirror --name mymirror`).~~
- ~~`aba register`/`unregister` for externally-managed registries.~~
- ~~Graceful cluster shutdown retry logic with per-node failure reporting.~~
- Improve `day2.sh` screen output and UX (clearer step headers, less noise).
- Warn when registry data directory already contains data from a previous installation.
- ~~Enable any number of ports for interface bonding, using `ports` value instead of `port0` and `port1` values in `cluster.conf`.~~
- ~~Support all three operator catalogs (indexes), e.g. "certified-operator" & "community-operator" and not just "redhat-operator".~~
- ~~Allow to specify the path to a large data volume (and not only the top dir of the Quay registry). Store all large files/cache there.~~
- ~~Assist in adding OpenShift Update Service (OSUS) to the cluster.~~
- ~~Support bonding and vlan.~~
- ~~Make it easier to integrate with vSphere, including storage.~~
- ~~Disable public OperatorHub and configure the internal registry to serve images.~~
- ~~Make it easier to populate the imageset config file with current values, i.e. download the values from the latest catalog and insert them into the image-set archive file.~~

[Back to top](#quick-start)

# Contributors

## Pull requests

Code that landed from a pull request.

- **Mateusz Slugocki** ([@mateuszslugocki](https://github.com/mateuszslugocki)) — DNS, NTP, and IP preflight ([#22](https://github.com/sjbylo/aba/pull/22)), vSphere preflight ([#25](https://github.com/sjbylo/aba/pull/25)), custom manifests ([#18](https://github.com/sjbylo/aba/pull/18), [#19](https://github.com/sjbylo/aba/pull/19), [#20](https://github.com/sjbylo/aba/pull/20)), bundle directory names ([#13](https://github.com/sjbylo/aba/pull/13)), an empty registry user and day-2 manifest batches ([#40](https://github.com/sjbylo/aba/pull/40)), the mirror self-link ([#51](https://github.com/sjbylo/aba/pull/51)), a list of node IPs ([#52](https://github.com/sjbylo/aba/pull/52)), bare-metal power-off on `aba stop` and `aba kill` ([#53](https://github.com/sjbylo/aba/pull/53)), a public SSH key ([#57](https://github.com/sjbylo/aba/pull/57)), lowercase `imageDigestSources` ([#55](https://github.com/sjbylo/aba/pull/55)), bare-metal MAC guidance ([#56](https://github.com/sjbylo/aba/pull/56)), a warning when mirror.conf names a different registry vendor ([#59](https://github.com/sjbylo/aba/pull/59)), pinning an operator channel ([#61](https://github.com/sjbylo/aba/pull/61)), showing why a registry download failed during save ([#62](https://github.com/sjbylo/aba/pull/62)), the day-2 `.wait` line format ([#63](https://github.com/sjbylo/aba/pull/63)), a patch upgrade on Upgradeable=False ([#64](https://github.com/sjbylo/aba/pull/64)), waiting for machine config pools before an upgrade ([#65](https://github.com/sjbylo/aba/pull/65)), and leaving the builder's registry login out of a primed bundle ([#54](https://github.com/sjbylo/aba/pull/54)). Initial work, with later review changes: Redfish BMC automation ([#27](https://github.com/sjbylo/aba/pull/27)), primed bundles ([#31](https://github.com/sjbylo/aba/pull/31)), CatalogSources per minor ([#44](https://github.com/sjbylo/aba/pull/44)), and the Quay registry upgrade ([#58](https://github.com/sjbylo/aba/pull/58)).
- **Thanh Q Nguyen** ([@trendlabs](https://github.com/trendlabs)) — the initial OKD work ([#50](https://github.com/sjbylo/aba/pull/50)), with later review changes.
- **Peter** ([@zetti12345](https://github.com/zetti12345)) — Fujitsu iRMC Redfish testing and fixes ([#43](https://github.com/sjbylo/aba/pull/43), [#45](https://github.com/sjbylo/aba/pull/45)).
- **Kamil Błaż** ([@KamilBlaz](https://github.com/KamilBlaz)) — `oc-mirror --v1` ([#11](https://github.com/sjbylo/aba/pull/11)), the workflow diagram ([#29](https://github.com/sjbylo/aba/pull/29)), and the VM provider seam ([#30](https://github.com/sjbylo/aba/pull/30)).
- **Sylvia Goh** ([@sylviyayy](https://github.com/sylviyayy)) — the FAQ and the Day-2 README ([#6](https://github.com/sjbylo/aba/pull/6), [#7](https://github.com/sjbylo/aba/pull/7)).

## Suggestions

Issues and discussions that led to improvements.

- **Anthony Lin** ([@eanylin](https://github.com/eanylin)) — mirror help ([#38](https://github.com/sjbylo/aba/issues/38))
- **Rachel Ma** ([@rach228](https://github.com/rach228)) — security operators ([#41](https://github.com/sjbylo/aba/issues/41))
- **[@kahlai](https://github.com/kahlai)** — disk estimates ([#46](https://github.com/sjbylo/aba/issues/46))
- **skhan** ([@msalmanmasood](https://github.com/msalmanmasood)) — sudo that does not ask for a password on every command ([#36](https://github.com/sjbylo/aba/issues/36)), Open vSwitch bridges for KVM ([discussion #37](https://github.com/sjbylo/aba/discussions/37)), downloading `govc` only for VMware ([discussion #32](https://github.com/sjbylo/aba/discussions/32)), and installing `libvirt-client` and `virt-install` with the other packages ([discussion #60](https://github.com/sjbylo/aba/discussions/60))
- **Payman** ([@Paymanmah](https://github.com/Paymanmah)) — bare metal ([discussion #33](https://github.com/sjbylo/aba/discussions/33))
- **Vinnie** ([@vinniet](https://github.com/vinniet)) — s390x ([discussion #16](https://github.com/sjbylo/aba/discussions/16))
- **[@pdfruth](https://github.com/pdfruth)** — architectures ([discussion #17](https://github.com/sjbylo/aba/discussions/17))
- **Peter** ([@zetti12345](https://github.com/zetti12345)) — sigstore ([#21](https://github.com/sjbylo/aba/issues/21))
- **Stephan** ([@sbrunsch2024](https://github.com/sbrunsch2024)) — sigstore, govc ([#26](https://github.com/sjbylo/aba/issues/26), [#8](https://github.com/sjbylo/aba/issues/8))
- **JT** ([@jayteaftw](https://github.com/jayteaftw)) — fapolicyd ([#24](https://github.com/sjbylo/aba/issues/24))

Thanks to numerous others too, for reports, questions, and ideas.

[Repo stars over time](docs/stars.md)

[Back to top](#quick-start)

---

# License

ABA is open source software licensed under the [Apache License 2.0](LICENSE).
