# Signed policy staging on a dedicated RD23

Use the ustar 1-11 staging IPK. Installation alone leaves recovery disabled.
Prepare a read-only baseline capture and independently exercise wired recovery
before activation. The supervised lab uses br-lan and sends protected forward traffic
from br-lan to a dedicated drop chain. Management on the router itself uses
INPUT. TProxy plus Xray must handle permitted LAN traffic. Other routed
LAN exemptions require their own reviewed configuration.

Provision a private /etc/premier-split with the pinned public key, expected mac
and version, an approved-base hash and a site-specific executable health probe.
The health hook receives no arguments. It must verify current protected egress
with a controlled destination through the router, then exit zero. Sync also
checks process, TProxy, default route and guard. Hook runtime is capped at ten
seconds.

Under supervised authorization, arm the service with the root-only armed
marker, enable premier-split-recovery and start it. Verify its independent
watchdog and early boot ordering. The watchdog handles an abandoned persistent
journal, including after the SSH process is killed. A guarded restart failure
restores the preimage and checks health again. Boot recovery restores bytes
before the usual Xray startup. A conflict or invalid receipt leaves the journal
and forwarding guard in place for wired recovery.

Pull on the management host and use the pinned SSH courier for preview.
Compare the approved config digest and preview candidate digest before invoking
sync apply. The durable high-water mark reserves a revision before mutation.
It can exceed the active revision after failure. Never lower it. Retry policy
by publishing a new revision. Active bundles retain manifest, signature and
rules. State from previous package versions needs a supervised migration.
A complete rollback of the bench itself requires the off-device preimage.

For a normal policy rollback, republish prior content with a higher revision.
Emergency restoration uses sync restore only with a pending journal. Keep the
forwarding guard and independent management path during investigation. Package
removal does not restore Xray or remove the guard.

## Continuity for explicit device bypass

The armed forwarding guard permits only existing VPN Panel device opt-outs
that have an unambiguous active finite IPv4 lease. It binds the Ethernet
source MAC and IPv4 source address together, and the egress must be the
current WAN interface. The normal firewall still applies. DHCP and WAN
events reuse the existing device-bypass synchronization path. On revoke,
the Panel clears permissions under the same lock before editing policy.
The watchdog starts the guard closed and the Panel reconciles its entries.
The guard remains closed if the compatible VPN Panel hook is absent.

Signed destination rules and local Xray destination rules remain within Xray.
A domain or IP exception cannot be promoted to routed forwarding just because
it resolved to an IP address. All such traffic remains closed during daemon
loss, including ambiguous shared addresses. IPv6 and devices without a
confirmed IPv4 lease gain no exception. The admitted MAC/IP pair identifies
a LAN device administratively and is not cryptographic authentication.
Use a trusted LAN or enforce anti-spoofing at the access layer.

Install the matching VPN Panel from this reviewed source before arming on a
qualified spare. First verify `vpn-ui split-guard-capability` returns
`device-bypass-v1`. The stage IPK does not replace the ordinary VPN Panel.
Restart the staging recovery service after upgrading from 1-6 to install
the new guard atomically. Do not remove the guard while an activation journal
exists.

Build 1-11 preserves the existing Xray routing DNS strategy. The earlier
1-10 build fixes archive ownership and the directory modes that a private builder umask could write
into 1-8. Do not install the affected 1-8 archive. Check the stage IPK with
test-package.py before installation, including the shared root directories.
