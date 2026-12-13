# Signed policy staging on a dedicated RD23

Use the ustar 1-6 staging IPK. Installation alone leaves recovery disabled.
Prepare a read-only baseline capture and independently exercise wired recovery
before activation. The supervised lab uses br-lan and sends all forward traffic
from br-lan to a dedicated drop chain. Management on the router itself uses
INPUT. TProxy plus Xray must handle permitted LAN traffic. A lab with routed
LAN exemptions cannot use this guard without its own reviewed configuration.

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
