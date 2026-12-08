# Premier Router 0.7.13

Package revision `0.7.13-9` keeps the installed Xray in place on stock RD23
when the managed update requires the identical signed executable. The legacy
RD23 migration reads the two conntrack libraries from the signed OpenWrt base
index and counts installed prerequisites once in the flash budget.

Package revision `0.7.13-8` avoids transient UBIFS exhaustion with synchronous
package writes on the existing stock RD23 overlay. The managed migration accepts
only the recorded signed `0.7.13-4` and `0.7.13-7` revision identities and the
verified manual `0.7.9.1` RD23 source. The manual source retains a compressed,
locally verified copy of its exact original Xray executable for autonomous
recovery. Automatic offers remain disabled.

This maintenance release retains the VLESS transport and XHTTP support from 0.7.12. It defines a signed, operator-initiated package migration for enrolled installations on 0.7.9, 0.7.10, 0.7.11 and 0.7.12. The administrator verifies the staged asset set and migrates a single router at a time. Public automatic offers remain disabled in the release manifest.

The transaction validates the architecture, both signed manifests, the required Xray package, installed dependencies and free space. It saves the router’s actual Xray executable, package files and package metadata before replacement. The retained recovery entry point runs independently of the installed updater. The managed migration requires an off-router backup and wired or independent management access.

See [Managed migration](../docs/router-ui-0.7.13-managed-migration.md) for staging, acceptance and recovery steps.

# Router UI 0.7.12

Application version `0.7.12`, opkg package version `0.7.12-1`. This is a
package-only update for OpenWrt 24.10.5–24.10.8 on x86/64 and
mediatek/filogic.

- VLESS profiles cover TCP/REALITY, XHTTP/REALITY stream-one, XHTTP/TLS
  packet-up, and WebSocket/TLS. The signed Xray dependency is 26.11.9.
- TProxy merges overlapping IPv4 exclusions, including endpoints inside an
  excluded subnet. The update also repairs the set in retained init scripts.
- A cold HTTPS check measures the selected profile without restarting the
  active proxy. IPv4 forwarding stays guarded across a failed TProxy restart.

- Native SOCKS and HTTP listeners use the router loopback. Their destination
  rules block local/private literals and local names. The transparent IPv4
  routing rules are separate.
- Adopted profile switches across endpoints require a dedicated owner-declared
  direct rule with `ruleTag` set to `premier-router-endpoint`, `type` set to
  `field`, and exactly the current endpoint IPv4 /32 in `ip`. Confirm the
  updated adoption configuration in LuCI. Other owner rules are preserved.

## Installation and recovery

The published 0.7.11 updater supports the three application IPKs only. This
release uses a signed Xray preparation step, followed by **System > Update**
on the stable channel. Keep the release assets and matching Xray rollback IPK
available outside the router for the full lifecycle.

1. For 0.7.9, obtain the explicitly versioned published 0.7.11 installer and
   signed assets. Use `sh install-router-ui-release.sh 0.7.11`, reboot, and
   verify that the transaction is committed. A build from a private RC must
   also return to the exact signed 0.7.11 baseline before this update.
2. Obtain the 0.7.12 assets over authenticated HTTPS. Verify
   `SHA256SUMS.sig` using the known production public key and verify the
   listed hashes before running the installer. Stage only the architecture's
   two Xray IPKs and both signed manifests on a non-overlay filesystem.
   Run the verified dependency tool with the same trusted public key:

   ```sh
   sh apply-xray-dependency.sh upgrade XRAY_ASSETS UI_MANIFEST TRUSTED_PUBLIC_KEY
   ```

   The tool verifies both signatures, exact IPK hashes, the installed
   baseline binary, and available rollback space. It also serializes the
   published 0.7.11 VPN helper with the updater and drains earlier VPN
   mutations before any dependency change. The LuCI install verifies this
   preparation against the exact release manifest. If the original binary
   differs from the signed rollback IPK, stop before updating. Keep an
   independently authenticated exact recovery package for that baseline.
3. In **System > Update**, check and apply 0.7.12. Confirm the transaction
   after reboot. The application rejects installation with an unverified
   Xray version or executable.

For exact rollback, run the app transaction's recorded rollback to 0.7.11.
Then run the same dependency tool with `rollback` and the same signed assets.
After reboot verify the app manifest, the original Xray SHA-256, and the
service state. If dependency preparation was completed and the app never
installed, run the dependency rollback directly on 0.7.11.

If an interrupted Xray replacement leaves IPv4 forwarding guarded, use local
management and retry with the exact same signed pair and saved conffile. The
recorded operation can reinstall the signed package even if the interrupted
write left an incomplete ELF. Forwarding resumes after service verification.
An application rollback interrupted after reinstating 0.7.11 resumes through
its retained supervisor on the next boot. For test qualification use the
isolated test signer and test discovery endpoint. Public release metadata and
production key custody are independent.

---

# Router UI 0.7.11

Package-first transition for existing OpenWrt installations. Application
`0.7.11`, opkg version `0.7.11-1`, stable channel.

- Clean installation authenticates the validator against the signed core IPK.
  The signed rescue path carries 0.7.10 into the transactional updater.
- Update and recovery share one lock and retain the active journal until it
  reaches a terminal state. Exact rollback covers the three Premier packages
  and the documented protected configuration, with OpenWrt feed dependencies
  installed before the transaction.
- Failover uses private, structured runtime state. The LuCI route test
  correlates results to its own connection and verifies TLS. Tailscale
  enrollment sends its key through the authorized RPC method and a private
  file.
- The first-boot wizard stays sealed on live package installations. Firmware
  images, Factory commissioning, and physical variant qualification are
  separate deliverables.

The intended qualification profile is vanilla OpenWrt 24.10.5 x86/64 on a
disposable VM. See the [security remediation register](../docs/router-ui-0.7.11-security.md)
for audit dispositions and the deployment boundary.

---

# Router UI 0.7.11 RC24 — RC22 update transition

Application `0.7.11-rc.24`, package `0.7.11~rc24-1`, candidate channel.

- Authorize the installed immutable RC22 source only with updater protocol 2.
- Reject candidate and future stable manifests that omit this required path.
- Preserve RC23's Tailscale lifecycle repair and all package/runtime behavior.

RC23 remains immutable: its signed manifest omitted RC22, so its physical
canary stopped before mutation. RC24 requires new source, artifact and runtime
evidence. Hardware qualification and stable publication remain pending.

Scope: [RC24 decision](../docs/decisions/2026-10-25-router-ui-0.7.11-rc24-transition.md).

---

# Router UI 0.7.11 RC23 — Tailscale restoration lifecycle

Application `0.7.11-rc.23`, package `0.7.11~rc23-1`, candidate channel.

- Wait for asynchronous procd stop completion before restoring Tailscale state.
- Distinguish restoration failure stages and make a bounded final recovery
  attempt for the original running intent after an accepted stop.
- Preserve boot intent, identity/state hashes and strict route invariants.
  Refuse detectable damaged kernel baselines before restart; never equate
  restored identity with reconstructed kernel routing.

All other RC22 behavior is unchanged. This candidate needs its own focused
native qualification and immutable signed hashes. Hardware and full historical
release-matrix qualification are separate; this is not a published release.

Scope: [RC23 decision](../docs/decisions/2026-10-05-router-ui-0.7.11-rc23-tailscale-restoration.md).

---

# Router UI 0.7.11 RC22 — clean package provisioning

Application `0.7.11-rc.22`, package `0.7.11~rc22-1`, candidate channel.
On supported clean OpenWrt, the setup package initializes only untouched,
disabled upstream Xray defaults to the native managed path. Authenticated
LuCI can then create the first profile, select it and enable VPN. Existing
manual/adopted/native state is preserved. No historical Router UI is required.

Online installation guards the public image wizard without falsely marking
first provisioning complete. Package provisioning uses Network > VPN Panel;
the public image wizard cannot change an existing administrator's account or
network. Existing completion markers remain untouched.

This is a focused provisional source/one-VM checkpoint only. No double build,
production signing, full release matrix, hardware or publication is authorized.
[RC22 decision](../docs/decisions/2026-10-05-router-ui-0.7.11-rc22-clean-provisioning.md).

RC21 remains immutable, valid evidence for its separate legacy-upgrade path.
It does not qualify clean provisioning. Updater, migration, Tailscale and LuCI
runtime behavior otherwise remain unchanged.

---

# Router UI 0.7.11 RC21 — signed dependency-feed recovery

Application identity is `0.7.11-rc.21`, package identity is `0.7.11~rc21-1`,
and channel is `candidate`. The rescue path now establishes signed dependency
feeds even when `nohup` survives rollback. It retains and re-verifies the initial
feed indexes and trust/configuration contract across reboot, using the same
isolated opkg context for prerequisite and project installation. Missing or
invalid feeds/dependencies refuse before package installation.

The [RC21 decision](../docs/decisions/2026-10-05-router-ui-0.7.11-rc21-reapply-feeds.md)
records the reproduced RC20 failure and its evidence boundary. RC20 remains
immutable rejected evidence. All RC21 source, build, signing, browser and VM
gates must be completed anew. Installed routing, backend, ACL and UI functionality
is otherwise preserved. The prior RC7 historical correction remains unchanged.

The future stable target remains app `0.7.11`, packages `0.7.11-1`, and `stable`.
A later metadata-only promotion requires fresh source/CI, independent builds,
signatures, and complete exact-byte browser/VM qualification. The deliverable
remains exactly three project IPKs plus signed feed/manifests/checksums,
provenance and installation/update/rollback guidance. Firmware publication and
Factory production qualification remain deferred to `0.8.0`.

RC18 remains unsupported as an updater source; require unchanged pre-mutation
refusal. Version ordering does not authorize a transition. Physical-router
contact, final tags, GitHub Releases, Latest and normal discovery remain prohibited.
One owner-controlled canary using the exact frozen stable bytes remains mandatory
before separately authorized public publication.

## Historical RC18 blocker fixes

This unpublished package-only candidate repairs the legacy routing-init migration,
restores Device VPN bypasses after routing restarts and DHCP lease changes, and
keeps first publication out of GitHub Latest discovery. Legacy routing conffiles
retain their existing rules; package hooks add a shared lifecycle guard and
reject unsupported layouts before installation. No firmware or hardware
qualification is included. Previous stable and RC artifact sets remain immutable.

RC18 also repairs Tailscale restart from a stopped daemon: startup may create
Tailscale-owned rules while management routes stay invariant. A restart of an
already running daemon still verifies the complete routing and identity state.
After an operation error, LuCI refreshes the actual daemon state. RC17 was
rejected on its disposable VM for this cold-start defect; its earlier passing
checks do not qualify RC18. Validation results are recorded separately.

## Earlier stable promotion (historical, unpublished)

Router UI `0.7.11` is the identity-only stable promotion of fully qualified
RC16 code. Its OpenWrt package version is `0.7.11-1`, its channel is `stable`,
and it contains no Router UI 0.8 feature work. Functional product code is
identical to RC16. This source state is not published until separately
authorized merge, tag, and GitHub Release steps are completed.

RC9 was rejected before publication after exact-byte testing from the retained
public 0.7.10 VM origin proved that `coreutils-nohup` was not installed. RC10
authenticated the target, installed that prerequisite and all three project
IPKs, and reached a green candidate validator, but its supervisor then failed
closed with protected-state exit 40. The exact mismatch was the deterministic
first-install creation of `/etc/config/premier_router`: legacy 0.7.10 has no
such file, while the package post-install creates its non-secret metadata.
Automatic rollback still restored the legacy source.

RC11 authenticated and committed the full package transition, passed reboot
validation, and reached the exact signed UI in a real LuCI browser. It was
rejected when the global Enable control returned success while packaged Xray
remained stopped: the helper invoked the init script without changing its
`xray.enabled.enabled` UCI gate.

Stable 0.7.11 keeps the narrow legacy-rescue repair: after authenticating the target manifest
and enforcing a conservative persistent and temporary storage gate, it updates
the configured signed OpenWrt feeds and installs only that missing upstream
worker prerequisite. It never performs a global package upgrade. If the
project transaction then fails, its ordinary exact application/configuration
rollback still applies; the upstream prerequisite remains installed so a retry
and the asynchronous updater have the required worker launcher.

Stable 0.7.11 also treats that metadata creation as one explicit first-install
transition instead of weakening protected-state checks. The supervisor removes
only byte-exact candidate-owned `-opkg` conffile artifacts, requires every
pre-existing protected path to remain exact, validates the new metadata as a
root-owned mode-0600 regular file with exactly the expected 13 non-secret UCI
fields, and freezes the resulting fingerprint for post-reboot validation.
Rollback continues to restore the metadata file's original absence. Any extra
field, unsafe mode, symlink, unexpected protected path, or mismatched conffile
artifact fails closed.

Stable 0.7.11 also makes the global VPN control persistent for the standard OpenWrt
Xray package. Enable sets and commits the package UCI gate before starting the
service, verifies that Xray reached the running state, and restores the prior
gate if Xray or transparent-proxy startup fails. Disable stops the services and
returns the same gate to disabled. Legacy `xray-exit-st` service behavior is
unchanged.

Every Xray and transparent-proxy mutation path now preserves the exact UCI,
daemon, nftables/policy-routing, and reboot pre-state on failure. Start and
restart success require a live daemon postcondition; transparent-proxy success
requires the complete kernel state. The packaged transparent init registers
its `running` command explicitly, preventing an OpenWrt help-text fallback from
returning success while no transparent state exists.

The release source also contains a 46-control, 84-object runtime ownership
contract. Its clean-baseline guest probe installs only the three canonical
project IPKs, resolves their declared dependency closure, fails on missing or
ambiguous owners, and checks Xray process and transparent kernel postconditions
before and after both enabled and disabled reboots.

The VM legacy fixture now renders its selected non-routable test profile and
records the canonical `/etc/xray/exit-st-cf.json` UCI path before candidate
validation. This corrects qualification state only and does not broaden Xray
adoption behavior.

RC13 completed its exact-source, production-signing, package-only, lifecycle,
runtime-ownership, and guest-object gates, but was rejected by real-browser
qualification. A newly started Update Check could accept an older committed
install journal, while Tailscale Stop and Restart could report success before
the displayed service state reached the requested postcondition. The RC13
artifacts and NO-GO evidence remain preserved; no RC13 tag or release exists.

RC14 repaired that shared asynchronous-success defect class. Update Check and
Apply now return and persist an exact operation identity, workers transition
only their own job record, Apply binds that job to its exact transaction, and
the browser polls only the matching ID and kind. Tailscale mutations now use
fresh bounded runtime observations, preserve boot and registered-identity
state, restore the exact pre-state on failure, and require the read-only status
view to agree before the browser announces success. The management-route
invariant excludes only Tailscale's exact policy rules, so an intentional Stop
does not misclassify their removal as unrelated route drift.

RC14 was production-built and signed, completed the exact 0.7.10 package-first
upgrade and reboot commit, and passed Update stale-job isolation plus real
Tailscale Restart convergence. It was rejected when real-browser Stop reached
the correct stopped/disabled runtime state but exceeded LuCI's RPC window.
After the daemon exited, invariant and response serialization still invoked
blocking Tailscale client reads. The browser therefore rendered an XHR timeout
instead of the proven stopped state. RC14 artifacts and NO-GO evidence remain
immutable; no RC14 tag or release exists.

RC15 distinguishes the real `tailscaled` daemon from client lookalike
processes using `/proc` command identity. When the daemon is absent, invariant
and read-only status paths no longer invoke daemon-dependent Tailscale client
commands. Stop can therefore return its already-proven postcondition within
the browser contract, while running-state Restart, registration, identity,
and management-route checks retain their existing observations.

RC15 passed its candidate qualification and remains preserved with its exact
production bytes. The first identity-only stable build exposed a separate
rollback postcondition defect: package bytes returned to RC14/RC15, but the
transaction could not prove exact source init/service state after `opkg` had
removed the old package-owned `xray-transparent` init before target preinstall.
That stable artifact set is immutable rejected evidence and was not published.

RC16 snapshots the exact transparent init before package mutation, reconstructs
it from the authenticated known-good source IPK when package ordering has
already removed it, and verifies restored service state through bounded fresh
observations. Timeout remains fail-closed. RC16 passed production-signed
exact-byte qualification from 0.7.10 and RC15, including controlled rollback,
reapply, reboot commit, updater correlation, Tailscale convergence, lifecycle,
ownership, and the complete browser census. Its immutable artifacts and
evidence remain the functional qualification source for stable 0.7.11.

Stable 0.7.11 preserves RC16 protocol-2 signed-manifest verification, transactional package
updates, reboot validation, exact rollback/recovery, structured asynchronous
Update Check/Apply results, and fail-closed compatibility, checksum, storage,
and signature handling. RC5, both materially different historical RC6 byte
sets, RC14, RC15, and RC16 are supported protocol-2 source states, but their
retained evidence is not substituted for stable qualification. The missing
signed-manifest digest for the first RC6 byte set remains unknown and is never
replaced with the hotfix digest.

Xray ownership has two supported modes. The generated
`/etc/xray/exit-st-cf.json` path remains `native-generated`. A manual active
configuration such as `/etc/xray/config.json` requires an authenticated,
read-only preview and explicit confirmation before becoming an adopted
overlay. Adoption records ownership without rewriting or restarting Xray.

The complete VPN panel is enabled only while an adopted overlay is healthy:
global VPN, profile add/use/delete, subscription import/sync/delete, ping
refresh, automatic switching, direct rules, and device VPN. Adoption-required,
drift/recovery, reboot-pending, and read-only states fail closed. Every adopted
mutation is serialized, rechecks the live hash before persistence, changes only
supported fields, validates Xray, preserves Tailscale and management-route
invariants, and restores exact private preimages on failure.

The active production trust identity remains the public contract for key
`production-2026-07`, fingerprint `d055711acf1d9a5b`. Production-signed
qualification is performed only under Mac Pro signing custody. Signed package
bytes and VM/browser evidence do not authorize images, Factory, hardware,
merge, tags, releases, discovery, or rollout.

Historical 0.7.10 notes

• Supersedes the already shipped 0.7.9.1 candidate with a strictly newer
  updater-visible version because the final payload is materially different.
• Fixes clean installations with no VLESS profile yet configured. Backend
  health checks now report a healthy, disabled state instead of forcing the
  transactional installer to roll back.
• Fixes standalone release validation for the stable unversioned
  `system/update` LuCI route introduced in 0.7.9 while retaining support for
  older version-suffixed Update routes.
• Fixes the VPN service status card appearing twice on LuCI 24.10 Overview by
  installing one canonical status include and removing the obsolete alias.
• Keeps VPN and automatic switching disabled on an unconfigured router and
  does not enroll Tailscale or install AdGuardHome.
• Retains the stable LuCI assets, mandatory verified backups, automatic
  rollback, background update jobs, and routing fixes from Router UI 0.7.9.
• Makes tag publication retry-safe: an already existing release is accepted
  only when its title and every expected asset are byte-identical, and existing
  assets are never overwritten.
