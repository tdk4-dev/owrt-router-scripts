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
