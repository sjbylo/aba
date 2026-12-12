# Bring-your-own ImageSet in a CentOS pod

Run `aba bundle` inside CentOS Stream 9 with a caller-owned ImageSet file.

## 1. ImageSet file

Save this as `imageset.yaml` in the current directory. It must contain a `mirror` object. A platform channel uses the same commands and produces a much larger tar.

```yaml
kind: ImageSetConfiguration
apiVersion: mirror.openshift.io/v2alpha1
mirror:
  additionalImages:
  - name: registry.redhat.io/ubi9/ubi:latest
```

## 2. Start the container

The pull secret is `~/.pull-secret.json` on the host. The bundle tar is written to `~/byo-out` on the host.

```bash
mkdir -p "$HOME/byo-out"
podman run -it --rm \
  --name centos9 \
  --platform linux/amd64 \
  -e ABA_TESTING=1 \
  --device /dev/fuse \
  -v "$HOME/.pull-secret.json":/root/.pull-secret.json:ro,Z \
  -v "$PWD/imageset.yaml":/opt/imageset.yaml:ro,Z \
  -v "$HOME/byo-out":/out:Z \
  quay.io/centos/centos:stream9
```

## 3. Inside the container

`$0` must be `bash`, or the installer does not clone the repo.

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/sjbylo/aba/refs/heads/dev/install)" bash dev

sed -i 's/^#ignore_chown_errors = "false"/ignore_chown_errors = "true"/' /etc/containers/storage.conf

cd /aba
aba -y -v 4.20.20 -c stable --imageset-import /opt/imageset.yaml --pull-secret /root/.pull-secret.json bundle -o /out/byo-bundle.tar
```

The tar on the host is `~/byo-out/byo-bundle.tar`.
