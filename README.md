# openwrt-tailscale-build

Unofficial custom builds of [Tailscale](https://tailscale.com) for OpenWrt,
plus a router-side auto-updater.

**Not affiliated with or endorsed by Tailscale Inc. or the OpenWrt project.**
Tailscale is a trademark of Tailscale Inc.

## Why

- The OpenWrt package repository lags upstream Tailscale releases.
- The official Tailscale binaries are large for router flash storage.
- Writing a ~28 MB binary to onboard ROM on every update is undesirable.

## How it works

1. A GitHub Actions workflow runs every 6 hours. It reads the latest
   stable version from `https://pkgs.tailscale.com/stable/?mode=json`
   and, if this repository has no release for it yet, builds it.
2. The build is a single combined `tailscale`/`tailscaled` binary
   (`ts_include_cli` plus `ts_omit_*` tags, see `config/build-tags.txt`),
   cross-compiled for `arm64`. Taildrop, the web client, Kubernetes,
   AWS/BIRD integration and other features not needed on a router are
   omitted; Tailscale SSH, serve/ACME, Wake-on-LAN and Peer Relay are kept.
3. The release assets are a tarball, `SHA256SUMS`, and a usign
   (signify-compatible) signature `SHA256SUMS.sig`. A build provenance
   attestation is generated for audit.
4. On the router, `tailscale-update` runs daily from cron. It checks the
   latest release, waits out a soak period (default 3 days from first
   sighting), downloads to external storage, verifies the signature and
   checksum, switches a `current` symlink, restarts the service, and
   health-checks it. On failure it rolls back to the previous version
   and never retries the failed one.
5. Binaries live versioned on external storage
   (`/mnt/external/tailscale/versions/`); node state stays on internal
   storage (`/etc/tailscale/`), so external media failure does not lose
   the node identity and does not affect the router's core functions.

## Setup

### 1. Signing key

On the router:

```sh
usign -G -s /root/update.sec -p /root/update.pub
cat /root/update.pub   # commit this as keys/update.pub
```

Register the contents of `/root/update.sec` as the GitHub Actions secret
`USIGN_PRIVATE_KEY` (Settings → Secrets and variables → Actions), then
delete `/root/update.sec` from the router. Never commit the secret key.

### 2. Repository settings

- Actions → General: allow only actions created by GitHub
  (`actions/*`), workflow permissions read-only by default.
- Protect the `main` branch against force-push and deletion.
- Note: scheduled workflows in public repositories are disabled after
  60 days without repository activity. The updater logs a warning if it
  detects this; re-enable the workflow from the Actions tab.

### 3. Router

Copy this repository to the router (or download the release tarball of
this repo) and run:

```sh
sh router/install.sh
tailscale version
tailscale status
/usr/sbin/tailscale-update --check
```

`install.sh` backs up the current init script and config, installs the
custom init script and updater, adds UCI settings, a cron entry and
sysupgrade keep-list entries, pins the apk `tailscale` package version
(so `apk upgrade` cannot overwrite the external binary through the
symlinks), and performs the first download.

The apk package is left installed as a fallback: removing the
`/usr/sbin/tailscale{,d}` symlinks and restoring the backed-up init
script returns to the stock setup.

After a sysupgrade, reinstall dependency packages if needed
(`apk add curl usign ca-bundle`) and check that the external storage is
mounted at `/mnt/external`.

## Configuration

UCI section `tailscale.update` in `/etc/config/tailscale`:

| Option | Default | Meaning |
|---|---|---|
| `repo` | `konpe/openwrt-tailscale-build` | GitHub repository to fetch releases from |
| `target` | `arm64` | Build target name |
| `auto` | `1` | Apply updates from cron |
| `soak_days` | `3` | Days to wait after first seeing a release |
| `hold_version` | (empty) | Version to never apply automatically |
| `health_peer` | (empty) | Peer to `tailscale ping` after update |

Manual use: `tailscale-update --check` reports only;
`tailscale-update --force` applies immediately, ignoring the soak period.

## Key rotation

1. Generate a new key pair; add the new public key to
   `/etc/tailscale/update-keys/` on the router (the updater tries every
   `*.pub` there) and commit it under `keys/`.
2. Replace the `USIGN_PRIVATE_KEY` secret.
3. After the next successful update, remove the old public key.

## License

The scripts and workflow in this repository are MIT-licensed (see
`LICENSE`). Tailscale itself is BSD-3-Clause; its `LICENSE` is included
in each release tarball.
