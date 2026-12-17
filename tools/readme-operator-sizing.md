# Operator sizing data

`catalogs/sizes/` is what `scripts/estimate-isc-size.sh` reads when it
predicts how much disk a mirror needs. Shared layers are counted once.
An operator with no row is guessed from the median of the ones that
were measured.

The file the estimator uses is
`catalogs/sizes/<catalog>-v<version>-amd64.blobs`. The sibling file
without `.blobs` is the older per-operator archive list. The estimator
reads that list only when the `.blobs` file is absent.

Run these commands from the top of an ABA checkout.

## Example

Size redhat, certified, and community for 4.22 and 5.0. Each command
writes under `~/aba-operator-mirror-sizes/` and leaves `catalogs/sizes/`
unchanged. Run one catalog at a time.

```bash
root=$HOME/aba-operator-mirror-sizes
for cat in redhat-operator certified-operator community-operator; do
  for ver in 4.22 5.0; do
    tools/size-operators-from-manifests.sh \
      --catalog "$cat" \
      --version "$ver" \
      --arch amd64 \
      --out "$root/${cat}-v${ver}"
  done
done
```

Every line on the terminal starts with the catalog and version:

```text
redhat-operator v4.22	sizing cincinnati-operator (4 images)
redhat-operator v4.22	cincinnati-operator	stable	4	12	123	45
```

`blobs.tsv`, `operators.tsv`, and `images.tsv` stay plain tables.

Compare a fresh file with the one ABA already ships. This prints the
difference and does not copy.

```bash
tools/refresh-release-sizes.sh --check \
  catalogs/sizes/redhat-operator-v4.22-amd64.blobs \
  "$root/redhat-operator-v4.22/blobs.tsv" \
  --max-change 0
```

`--max-change 0` prints every operator that moved. Omit it to print
only operators past 10%. The command exits 1 when the move is over the
line you set. The same command works for certified and community:
put that catalog name and version in both paths. A version with no
file in `catalogs/sizes/` yet has nothing to compare.

After you accept the numbers, publish that `blobs.tsv`:

```bash
cp "$root/redhat-operator-v4.22/blobs.tsv" \
  catalogs/sizes/redhat-operator-v4.22-amd64.blobs
```

One operator, or a check of the size math:

```bash
tools/size-operators-from-manifests.sh --self-test
tools/size-operators-from-manifests.sh \
  --catalog redhat-operator --version 4.22 --arch amd64 \
  --out /tmp/size-cincinnati cincinnati-operator
```

`--self-test` uses sample manifests. It does not contact a registry
and does not write files.

## What the number is

The catalog index names the channel head. That is the bundle image and
its related images. Every architecture in a manifest list is included,
because a mirror stores each member. A blob shared by two images counts
once in the operator total.

The bytes column is that unique registry total. `--arch` adds a second
column for one architecture. The default is amd64. `x86_64` means that
same platform. The catalog index image is not part of these
per-operator rows. `tools/refresh-release-sizes.sh` adds that image's
blobs onto every redhat operator before a release compares or copies.

This is the registry blob total, not the tar file size. A mirror
archive also stores a copy of the catalog files. Signature blobs make
an archive a fraction of a percent larger than the manifest total.

A second run against the same local catalog image writes the same
three files. The image is pulled only when it is not already local.
Deleting that image and pulling again follows the tag, and a moved
tag is a new measurement.

Ctrl-C removes the catalog container and the extracted configs. The
tables in `--out` are written at the end of a finished run, so an
interrupt during `sizing` leaves the previous `blobs.tsv` in place.

## What the machine needs

`skopeo`, a pull secret at `~/.docker/config.json`, and the catalog
index file `catalogs/<catalog>-index-v<version>`. Refresh that file
with `tools/refresh-catalog-indexes.sh` when the index is stale.

The operator list in that index selects the channel. The channel head
comes from this image, which is pulled when it is not already local:

```text
registry.redhat.io/redhat/<catalog>-index:v<version>
```

That pull is the catalog index only. Operator blobs are not downloaded.

Each manifest is stored under `~/.abatest/manifests`, one file per
digest. A later run reads that file instead of asking the registry
again. The files do not expire. A digest's manifest does not change.
`MAN_CACHE` overrides the directory.

## Output

Pass `--out`. The default directory is
`./operator-sizes/<catalog>-v<version>/`. The three files are:

```text
operators.tsv   operator, channel, images, blobs, bytes, <arch>_bytes
images.tsv      operator, bytes, blobs, image reference
blobs.tsv       operator, digest, bytes
```

`blobs.tsv` counts each digest once per operator. Adding the image rows
together counts a shared layer twice.

`--catalog` defaults to `redhat-operator`. `redhat-operators` is that
same catalog. Certified is `certified-operator`. Community is
`community-operator`. `--version` defaults to 4.22. `--parallel`
defaults to 8.

## Check against an archive you already have

`--measured` is optional. It is a `blobs.tsv` built from mirror
archives, and it turns on a comparison. Omit it when you only want the
size. Blobs present in every operator of that file are the catalog and
are left out of the per-operator comparison.

```bash
tools/size-operators-from-manifests.sh --version 4.22 \
  --measured path/to/blobs.tsv \
  lightspeed-operator
```

`missing_bytes` counts digests the manifests name that are not in the
archive. That number should be 0. `extra_bytes` are in the archive and
not named by the manifests. Those are the signature blobs.

## Release

`build/release.sh` runs `tools/refresh-release-sizes.sh` for the
redhat catalog. The versions are the minor in `aba.conf` plus the two
newest `redhat-operator-index` tags. A dry run lists those files and
does not size or copy:

```bash
tools/refresh-release-sizes.sh --dry-run
tools/refresh-release-sizes.sh --detect
```

A real run sizes those minors, adds the catalog index blobs, and
copies `catalogs/sizes/redhat-operator-v<version>-amd64.blobs` when
every shared operator, and their combined size, stays within 10%.
Past that line it prints the operators and leaves `catalogs/sizes/`
as it was. A minor with no file yet is added. An operator that
disappears stops the copy. An operator that is only in the fresh file
is listed and allowed.

`tools/check-operator-sizes.sh` and `tools/refresh-operator-sizes.sh`
still expect `sizes.txt` from a mirror archive. A manifest result has
no `sizes.txt`. Use `--check` and `cp` above for a manifest
`blobs.tsv`.
