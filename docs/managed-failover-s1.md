# Managed Fleet S1 local failover

S1 uses the existing package-first Panel and its minute cron job. The
scheduled task probes the active local SOCKS listener and checks that
transparent routing is running. It validates HTTPS, a complete 262,144-byte
payload and SHA-256. A failure at the primary origin is corroborated at a
second HTTPS hostname. Reserve validation uses the installed Xray and the
same outbound renderer in its bounded private SOCKS probe.

The operator configures two independent owned HTTPS origins in
`/etc/premier-router/vpn-health-target` and its `.alternate` companion.
Each contains a single line of URL, byte count and lowercase SHA-256,
separated by spaces. Use separate failure domains for the two origins.
An exact authorization record in `/etc/premier-router/vpn-failover-eligible`
contains one line per locally permitted profile with its ID, uppercase
two-letter country and SHA-256 of the current profile file. Only include
profiles assigned to this router and customer. Rotation changes the
profile digest and requires renewal of the operator record.

The existing Panel pool controls candidate order. Automatic switching is
off by default. Country crossing is off unless the operator sets
`AUTO_CROSS_COUNTRY=1` in the existing auto configuration. Failure
hysteresis is two or three consecutive failed checks. The default is three.
An ordinary healthy check still runs once per minute. A dual-origin failure
triggers confirmation inside the same cron invocation, with a two-second gap
between checks and independent four-second requests to both origins during
confirmation. Either successful origin clears the strike count. The reserve
validation and post-apply checks retain their existing budgets. A 120-second cooldown covers failed
apply attempts and successful switches. Periodic return to the first
eligible priority is opt-in and uses the existing periodic interval.
The selected profile and the last attempted transition survive reboot.
In-progress failure counts reset with volatile state.

The shared updater lock serializes Panel and scheduler mutations.
Unverified candidates are skipped. The Panel validates and applies a
candidate through the existing guarded native or adopted path. A failed
post-switch proxy probe invokes the same apply path for the prior
profile. S2 telemetry, signed split-rule integration and fleet management
remain separate.

## Optional router-originated checks

After provisioning both health origins, an operator can opt into additional
diagnostics by placing one public positive-control hostname followed by a
newline in `/etc/premier-router/vpn-health-target.dns`. Use a name that
returns a routable A record and is not filtered by local policy. The primary
health URL must also support a TLS-verified HEAD with HTTP 200 on both
the WAN and the VPN. The diagnostics are disabled by default.

After a successful SOCKS5h payload check, S1 queries the local IPv4 resolver
and runs two bounded HEAD requests in parallel using local resolution. The
first bypasses the explicit proxy and the second uses SOCKS5. The status
field `auto.path` reports `wan`, `dns`, `vpn` and `application_https`. A DNS
failure suppresses the two local-resolution checks and periodic switching
for that tick. Only the original VPN probe controls failover strikes. WAN
and application failures describe reachability of the configured HTTPS
origin. They cannot establish a general WAN outage. Router-originated probes
cannot establish LAN interception or a particular client's DNS settings.
Results expire after 110 seconds, a profile change or reboot. The sample
stays local. Remove the optional file to disable and hide it immediately.

## Optional IPv4 guard against interception table loss

The TProxy listener-miss rule resides inside the interception table. If
that whole table disappears, so does the rule. In a disposable lab, this
allowed IPv4 UDP to reach the WAN with the original LAN source address.

An additional guard is available for isolated qualification. It requires
an explicit reservation of packet mark bit 31. The opt-in file is
`/etc/premier-router/vpn-forward-bit` with the single value
`0x80000000`. Shipping packages do not set it. Enable only on a test
network where these forward priorities and this bit are unused, forwarded
traffic traverses the kernel hooks, and software and hardware flow
offloading are disabled. Keep independent administrator access. Audit other
firewall managers, policy routing, routing marks, kernel modules and
traffic shaping before any trial.

When enabled, forward hooks at priorities -302, -301 and -300 span two
tables. For IPv4 TCP and UDP from br-lan or tailscale0, the first rejects
a conflicting high bit. The second tags packets that reached the forward
hook owned by the interception table. The third drops untagged traffic
and strips the temporary bit on accepted traffic. Lower mark bits are
preserved. Existing TProxy and device exceptions remain authoritative
while the table is present. If the table disappears, forwarding stops
for all covered packets, including bypassed clients. Router-local input
and output remain outside this check. IPv6 keeps its separate rule.

This tests loss of the complete interception table. It cannot detect every
partial chain edit, loss of a route, or a full ruleset flush. It cannot
protect traffic that skips these hooks. A conflicting mark causes a drop.
The opt-in file must be present at boot for protection after restart. A
live guard remains active after the file is removed until the existing
explicit VPN Off action removes the independent table. That action permits
direct forwarding. For lab rollback, isolate the test WAN first, then
restore the clean snapshot. Keep physical rollout blocked until target
hardware, boot ordering, upgrade and rollback are separately qualified.
