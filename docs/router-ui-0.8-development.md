# Premier Router 0.8.0 development checkpoint

This draft starts at `origin/main` `24dfd74`, which includes the published
`vpn-panel-v0.7.11` commit `2ee70e7`. The old local branch
`feat/router-ui-0.8-on-0.7.11` ends at `95b8a3e`. Its RC1 lineage at
`a1c2137` is absent from current main. This draft carries forward selected
behavior by source commit. Reconciliation and exact artifact qualification
remain candidate gates. Dev1 at `e20d738` is a historical test fixture.

## Dev2

- The public setup CGI requires the factory-image initial marker and seals
  when setup completes. The authenticated LuCI write helper issues one
  ten-minute grant, stored in volatile root-only storage. Apply consumes the
  grant before opening a write path. Reopen updates root credentials and
  optionally replaces SSH keys. Vanilla installation remains closed to
  public setup.
- The versioned updater status and LuCI show release discovery, operation
  activity, storage errors and the backend error. Existing transaction and
  rollback paths remain in use. The minimum reservations are 1,680,384 bytes
  persistent and 1,131,520 bytes temporary. The existing calculated
  reservation can require more.
- Support preview and local export use a fixed diagnostic allowlist with
  software versions, rounded free storage and service state. Refresh
  preserves report fields and unchecked diagnostics.
- The x86 Factory schema-2 staging path validates an explicit
  `0.8.0-devN` <-> `0.8.0-dev.N` pair for N >= 2. Strict staging checks the
  source commit and signs provenance with the staging checkout commit.
  Required evidence includes an actual current Factory import, clean
  double builds, immutable feed locks and signed image provenance for each
  proposed variant.
- Provisional browser packages use the 0.7.11 development checkout packaging
  identity. Dev2 requires a separately assigned prerelease identity and a
  verified 0.7.11-to-0.8 transition. Dev1 stays outside discovery.

## Dev3

The owner requested an editable router name on the first screen, Wi-Fi
network name and security settings, and a fixed `root` account after
reviewing the earlier wizard. The port restores the original hostname and
Wi-Fi capabilities from `e20d738` on the stable package foundation. The
single versioned catalog lists the steps, field normalization, Wi-Fi choices
and existing AdGuard filters. RU/EN uses message IDs. The disposable x86 VM
can prove the no-radio path. A physical Wi-Fi association and radio reload
remain hardware checks.

The earlier request to install AdGuard from the wizard requires a scope
change. 0.8.0 can configure AdGuardHome present in the image and retains a
separate gate for the existing-service LuCI panel, section-aware parsing and
storage display. Full navigation redesign and dynamic installation remain
deferred.

## Failover and panel latency

The automatic switch check requires a TLS-verified HTTP 200, exactly 262,144
bytes and a matching SHA-256 through a profile-specific SOCKS listener. The
scheduler uses consecutive failures, checks the reserve before selecting it,
and keeps the current selection when neither profile proves healthy. The
probe never writes the panel latency cache. An owned HTTPS control asset and
its policy file `/etc/premier-router/vpn-health-target` are required for
automatic switching. The file contains one line with the HTTPS URL, byte count
and lowercase SHA-256, separated by spaces. A missing policy leaves automatic
switching inactive. Policy deployment and exact VM traffic qualification are
release blockers.

PR #35 remains the 0.7.12 latency workstream. After stable patch acceptance,
carry its exact reviewed commit into 0.8 with provenance, reconcile the common
one-outbound probe implementation, and run the same-relay acceptance: A and B
share the first hop, use different exits, and B's panel probe must reach B's
exit while A remains selected. Qualify the failover black hole separately with
scheduled ticks, elapsed time to first valid LAN download, verified reserve,
a both-down case and proof that protected LAN traffic never takes a direct
route. Universal Direct stays a separate investigation.

## 0.8.1 proposal - Premier Control remote administration

Start with one test router with an independently verified management path.
Authorize one explicit operation and record operator, router, prior and
requested profile, timestamps and outcomes. Run `test -> select -> verify`,
then restore the prior selection on a failed verification. Verify access and
the restored data path independently. Review the audit and recovery evidence
before extending beyond one router. Remote profile changes, shell access and
fleet actions are outside the 0.8.0 change set.
