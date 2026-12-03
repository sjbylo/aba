# ADR-020: Repo files via ABA_ROOT; hypervisor config is resolved

## Status
Accepted

## Context
A mirror directory and a cluster directory used to carry convenience
symlinks (`scripts`, `templates`, `cli`, `aba.conf`, `.index`) so a script
standing in that directory could open repo files by a relative path.

`$ABA_ROOT` is the checkout. `aba.sh` sets it from the current directory.
`scripts/include_all.sh` sets it from the script path when it is empty.
The TUI entry point sets it when it is empty. Scripts read repo files from
that path. The convenience links are not created, and existing ones can be
removed.

Some links are not convenience links. They are how a work directory names
something that lives elsewhere:

- `Makefile` points at `templates/Makefile.mirror` or
  `templates/Makefile.cluster`. Make runs the recipe in the directory that
  holds the Makefile.
- `mirror` points at the image source (`$ABA_ROOT/<image_source>`, default
  `mirror`). Direct and proxy installs do not get this link. Cluster steps
  open `mirror/mirror.conf` and the image tree through it. ADR-017 keeps
  this link, including the backward-compatible primary pointer when a
  cluster has more than one mirror.
- `regcreds` points at `~/.aba/mirror/<image_source>`.
- `mirror.conf` in a cluster directory points at `mirror/mirror.conf` when
  that file exists.

`vmware.conf` and `kvm.conf` were linked the other way around. The repo
file is the default for every cluster. A cluster that needs different
credentials should have its own file. The symlink made those the same
file: editing `aba/<cluster>/vmware.conf` edited `aba/vmware.conf`.

## Decision
Repo files are `$ABA_ROOT/...`. Work-directory files stay relative to the
directory the command runs in.

Do not create `scripts`, `templates`, `cli`, `aba.conf`, or `.index` links
in a mirror or cluster directory. Keep `Makefile`, the image-source
`mirror` link, `regcreds`, and the cluster `mirror.conf` link.

`aba_hv_conf` resolves `vmware.conf` and `kvm.conf`:

1. A file in the current directory, including an existing symlink, is the
   per-cluster override.
2. Otherwise `$ABA_ROOT/vmware.conf` or `$ABA_ROOT/kvm.conf`.

`aba vmw` and `aba kvm` write the repo file. They do not link it into the
cluster directory. Make depends on the file that step 1 or step 2 selects,
so a cluster with no local file does not rebuild on every run.

`normalize-vmware-conf` and `normalize-kvm-conf` read the resolved path.
A cluster that already has the old symlink keeps working until that link
is removed. Removing it falls through to the repo file, which is the same
content when the link pointed at the repo file.

## Consequences
- A script finds the same repo files from a mirror directory, a cluster
  directory, or a direct `./scripts/foo.sh` run.
- Two clusters can share `aba/vmware.conf`. One cluster can override it
  with a real file in its own directory.
- An old symlink in a cluster directory still hides the repo file, because
  a file in the work directory wins. Delete the link to use the repo file.
- The image-source `mirror` link stays. See Follow-up.

## Follow-up
Cluster steps still open the image source as `mirror/` inside the cluster
directory. A later change should open `$ABA_ROOT/<image_source>` from those
steps. Direct and proxy installs have no image-source directory. After that
change the `mirror` symlink can be removed. ADR-017's primary pointer for a
cluster with more than one mirror is part of that change, not a reason to
keep the symlink forever.

## References
- ADR-017: `mirror` and `regcreds` stay
- `scripts/include_all.sh`: `aba_hv_conf`, `normalize-vmware-conf`,
  `normalize-kvm-conf`, `ensure_vmware_conf`
- `templates/Makefile.cluster`: `hv_conf_dep`
- `test/func/test-hv-conf-resolve.sh`
- `test/func/test-hv-conf-make.sh`
- `test/func/test-symlinks-exist.sh`
