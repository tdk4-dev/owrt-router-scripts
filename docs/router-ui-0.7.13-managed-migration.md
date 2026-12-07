# Premier Router 0.7.13 managed migration

Apply this procedure to one enrolled router during a maintenance window, with
wired or independent management access and no concurrent administration. Record
the installed version and architecture. Check router, LAN-client, DNS, LuCI,
VPN and Tailscale health, plus the active Xray instance and existing profile and
policy counts. Keep a private off-router copy of the exact app, Xray and
configuration preimage. Verify its digest and archive members before proceeding.

Use the release authority’s pinned public key to verify `SHA256SUMS.sig` and
the release manifest signature. Check `sha256sum -c SHA256SUMS` before executing
the installer. Transfer the verified installer, manifest and signature, three
app IPKs, validator, supervisor, update library, 0.7.9 compatibility asset, and
the signed Xray manifest and IPK for the router architecture. Keep source and
target files in root-only directories.

If the preflight reports missing OpenWrt utilities, prepare an offline
prerequisite directory with `base` and `packages` subdirectories from the
router's official OpenWrt architecture feeds. Each must contain the retained
uncompressed `Packages` index, its `Packages.sig`, and the IPKs needed by the
device. Set `ROUTER_UI_OPENWRT_ASSET_DIR` to that directory. The installer
checks the feed signatures using OpenWrt's installed keys and adds only missing
utilities covered by the same rollback journal.

Stage the verified inputs in a root-only directory under `/tmp` (mode 0700).
On stock RD23 this keeps the large Xray IPK out of flash, including while the
installer verifies it. The previous writable Xray inode and configuration
recovery are sealed locally before mutation. The installer probes real UBIFS
allocation using the exact signed successor executable, then removes the probe
and checks that the package and rollback working space remain available.
If the probe refuses, preserve the earlier recovery directories and address
the cause before retrying. Run the installer as root.

```sh
cd /tmp/managed-0713
ROUTER_UI_ASSET_DIR="$PWD" \
ROUTER_UI_VERIFIED_MANIFEST="$PWD/router-release-manifest.json" \
ROUTER_UI_VERIFIED_MANIFEST_SIGNATURE="$PWD/router-release-manifest.json.sig" \
sh ./install-router-ui-release.sh --managed-migration
```

Record the transaction ID, journal state, and `rollback.sh` location printed by
the installer. Stop on any error until the router has been recovered and the
transaction journal inspected. After installation, check service state and the
authenticated Premier Router interface before rebooting. Verify that the
journal reaches `committed` after reboot. Check LAN/WAN, DNS and AdGuard Home,
Tailscale, existing VPN profiles and device policies, authenticated LuCI,
XHTTP subscription import with actual traffic, and signed update discovery.

If acceptance fails, run the retained `rollback.sh` as root using the
independent management path. Verify `rolled_back`, the prior app and updater,
the exact Xray executable and installed package state, protected configuration
and service health. Keep the off-router preimage private and available for
independent recovery. Obtain OWNER approval before proceeding beyond Home.
