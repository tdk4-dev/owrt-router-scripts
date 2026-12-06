# Why the Premier Router 0.7.12 qualification did not predict the Home failure

## What the receipts establish

On November 30 the x86/64 lab installed the exact published 0.7.9 archive on
OpenWrt 24.10.5, seeded a single synthetic TCP/REALITY profile, and started
local endpoint and client-network fixtures. The 0.7.9 archive SHA-256 is
`030cab983e87f21d1581d92beacb24928a50dee3fd7b58b5b8e98a4a5365a1dd`.
The installed/Home worker matches the archive at
`99966f0cfe24b37bff4b8619c9c58d8b9021e628e74dfa237451c6cb06a67124`.
The test ran an explicit offline standalone installer for the published
production-signed 0.7.11 bridge. It verified the installed manifest
`d40641ed1892cb9e13ae323261c804e448177a50d30a4fbafdacbad9546ff79a`
and waited for commit after reboot. This bypassed the *legacy discovery path*
while retaining release signature checks.

| Target actually reached | Source commit | Target manifest SHA-256 | Invocation |
| --- | --- | --- | --- |
| Test-signed 0.7.12-rc.2 | `43bec5761b00f11597de2d3855afd63687006b94` | `c9b46b8ae6e8b91f1d8acf7bb43811d5e7d06d853db135e294134aaf25c2342e` | Explicit 0.7.11 bridge, signed Xray preparation, then lab candidate LuCI update |
| Test-signed 0.7.12 stable build | `25abe32caad72e2fe5742d7dda355abaec957603` | `b6230fbd13361199053d71f80a58db3539fad7da835d9835cd5de091daa66713` | Same explicit bridge, signed Xray preparation, then authenticated System Update against a local stable mirror |
| Published 0.7.12 | `c8df4584c8b1b31c676467105d55a6a589f91cd7` | `660f2e287b5bd6bc2e34c7183aa149aad1b68acbc167cf9215c05bfb1a483772` | Production LuCI test started on 0.7.11 with Xray already prepared. A separate version-pinned installer test also started on 0.7.11 |

The full test-signed stable chain is in the archived stable-integration
`QUALIFICATION.log`, lines 36–130. Its archive SHA-256 is
`5a00ac51470e259a3691728ba51e5d670f41b8d7abdd422d369683cc9c9c96d9`.
The test-signed core IPK hash is
`a8f36850f334e3f5d758ac50ef4269e4c913c9856f9d86378029661da7e408e7`.
The published core IPK hash is
`75266f84f63b9aa5c8f82e52b423847bc4e76a0dfb6f6de2c382eba8d1164347`.
The final production archive hash is
`6c8be6718a37b30f128c6df23a6240279cc7415801791b48fe08e396cc542b1a`.
Pin and compare the individual assets via their signed checksums.
[Production artifact verification](https://github.com/tdk4-dev/owrt-router-scripts/actions/runs/46678585633)

The x86 fixture ran packaged Xray `25.1.30-r1` with executable SHA-256
`96429df153eb307d7b1743bc5e98d152dd4dd1fd0d296fa536f4a4efc908572d`.
The signed dependency tool installed `26.11.9-r1`, executable
`e87bce586acdb9136aa5b1f1d9c8db9f1ea1d145b6d86368c7f6f662f9f6a66d`,
before the operator clicked Apply. The test-signed and production upgrade IPKs
for that same executable are different bytes, respectively
`d973fe67ac1f320ce062c0da9c9afb1377d4959dfd88955088d584d209f3ac05`
and `097bdfc68f98c875579f15d80c41ffbe0b172c8c8cf1b035f7d3b2b546f19e21`.
Rollback explicitly ran the application rollback, then the signed dependency
rollback. The receipt confirms both original hashes, protected configuration
and synthetic TCP traffic after reboot. The production RD23 test likewise
prepared stock Xray, then restored that unit's original binary separately.

The test-signed stable run **did** reject a LuCI install after rolling back
Xray. Its LuCI service used a lab trust registry and public-key directory
outside the application packages, and the explicit rollback also passed those
paths. It checked the final restored state. It did not assert that opkg had
never removed the core, or that recovery would work after opkg removed the
packaged key. The 0.7.11 scheduled-updater reproduction used default trust
locations. It reached `restore_ipk_failed` after the core was removed and
the candidate preinstall rejected Xray. Recovery with the same production
public key supplied independently of the missing core restored the fixture.

Home uses the same legacy worker with different runtime state. Its legacy
scheduled check discovered 0.7.10, whose installer removes the status include
the 0.7.9 worker still requires. Its two live Xray services also differ from
the one synthetic service in the lab. Its package database says Xray
`25.1.30-r1`, but its executable is
`275819a9a22e0ce652b055929de806d8771c7392eb4ea437f5b2016dfeef63f0`.
Both live processes use a separate Xray `26.4.25` executable. Consequently
the one-service bridge validator and the stock Xray rollback pair do not cover
Home's starting state.

## Corrective-release regression cases

| Coverage gap | Required regression and assertion |
| --- | --- |
| Explicit bridge versus legacy updater | Boot the archived 0.7.9 and 0.7.10 workers unchanged, run their scheduled check and apply against the proposed default layout, and let the original worker make its final decision. Verify the signed transition, required status includes during handoff, one status card after reboot, and persistence or exact rollback. |
| Lab trust versus installed trust | Run the exact published 0.7.11 and 0.7.12 workers with their built-in package-owned trust paths. Interrupt after removal of the core and its keys. The recovery path must verify the original signed manifest and restore the updater, recovery service and all three IPKs without an external registry. Corrupt the retained trust material and require refusal. |
| Missing dependency rejected after package mutation | Start 0.7.11 with unprepared stock Xray and run the scheduled update path. Check opkg's mutation record and compare the core, updater, package state and boot files on every rejection. Exercise missing prerequisites and insufficient space before mutation. |
| Custom binary with the same version | Seed Xray using a non-stock executable of the same package version and a separate active binary. Capture the precise package and executable state. Require refusal with no mutation when exact recovery material cannot be captured, and byte-exact binary, configuration and package restoration after interruption when it can. |
| One Xray service versus two | Use a procd-owned primary Xray service and a second real process with another configuration. Verify that only the primary belongs to the panel, both stay working, and multiple configurations inside the primary instance still fail closed. |
| Test-signed build versus published bytes | Bind every receipt to source, signed manifest, selected asset hashes, initial version and executable hashes, trust paths, and invoked entry point. Run the updater, boot, recovery, profile and subscription checks again only when those inputs change. |

The legacy VM gate now runs the unchanged worker's `auto` entry point and
requires the exact manifest hash while the status include is still present.
`tests/vm/replay-0712-update-failure.sh` exercises the signed production
dependency rejection and the independent post-removal boot recovery in an
OpenWrt guest. The updater dependency and rollback-trust tests cover both
architecture requirements, tampering, and the loss of installed keys.
`tests/test-xray-service-ownership.sh` covers the service selection and the
ambiguous or unowned configurations that must still fail closed.
