# Dedicated spare only

This separate manual IPK is excluded from the ordinary package feed and
images. No boot hook, scheduled sync, firmware change or fleet enrollment.
Use the Premier Control splitstage README for the authenticated writer and
pull client. The admin host pulls and transports only three signed-bundle
files over pinned SSH. Device trust comes from a separately pinned staging
public key. No private signing key or bearer token goes on the router.

## Preview and acceptance

Run sh build.sh from this directory. Verify the package hash after SSH
transfer. For isolated tests extract only in a fresh RAM directory with
fixture, public, revisions 1 through 5 and bench.sh. Run sh bench.sh there.
It never installs packages or restarts the live service. Copy only the
generated fixture config files to a private lab directory for
`python3 probe.py DIRECTORY` on a workstation with curl, IPv6 and stock Xray.
This substitutes a local VLESS hop while exercising the generated rules.
Run sh test.sh on the host for injected restart failure and recovery.

Before installation require an identified disposable RD23, matching SSH pin,
MAC and version, adequate RAM/overlay, tested independent wired access,
verified off-device sysupgrade backup, exact package and configuration
restore rehearsal, working WAN, active TProxy and a proven fail-closed
forwarding policy through Xray stop/restart. Do not activate on the offline
fixture, a production device or a device without a verified guard. This IPK
does not install a firewall. Verify DNS, IPv6, LAN bypasses and management
from independent clients. Hold a maintenance lock on other config writers.

On a qualified spare install only the reviewed IPK with opkg install.
Prepare root-only /etc/premier-split containing pinned public, expected mac,
version, approved-base (SHA-256 of /etc/xray/exit-st-cf.json), and an executable
health hook supplied for this bench. It must exit zero only on verified
protected egress, intact forwarding guard, DNS and recovery connectivity.
The hook is mandatory and must have a bounded runtime. A generic PID check
is insufficient. No unattended activation is supported.

Run `sh courier.sh "$CACHE" "$SPARE_ALIAS"` on the host. Review the preview
and record the private inbox path. The merge admits only a VLESS proxy and
freedom baseline with terminal transparent proxy rule. Local rules retain
priority, managed rules are replaced as a pair and the fallback stays last.
The merger uses IPOnDemand and excludes port 53 from the new bypass.
Local lists, device bypass files, WAN and management configuration stay local.
Use only on the static test configuration. A separate UI regeneration
may invalidate the managed pair and requires a fresh review.

For supervised activation use
`/usr/lib/premier-split/sync apply "$INBOX" "$PREVIEW_SHA256"`.
The script checks identity, free space, baseline, health and candidate,
creates a private backup, switches the file by rename, then restarts Xray.
Failed activation restores the preimage and previous pointer. Use
`/usr/lib/premier-split/sync restore` for manual emergency recovery.
Compare the live hash to backup/config in the backup-id directory, verify
Xray, LAN and recovery, and retain the off-device backup. Power loss or
SIGKILL requires supervised recovery from that directory and removal of
any stale lock only after confirming no operation is running. For normal
rollback publish earlier content at a higher revision and repeat preview
and apply with a newly approved base. Remove private inboxes after use.

## Evidence boundary

The 1-3 package was unpacked in RAM on a spare. Stock Xray accepted all
five fixture candidates. Revisions 1, 3 and 5 produced identical config
bytes. Revisions 2 and 4 differed. Replay, swapped signature and corrupt
rules were rejected. The original service PID and live config digest
were unchanged. Host loopback requests through generated routing used
VLESS, local, VLESS. Unmatched IPv6 always used VLESS, and protected
requests failed with VLESS unavailable. No live installation, real WAN
egress, reboot, firewall failure or mobile acceptance is claimed.

### Package installation checkpoint

Avoid the original 1-3 archive. macOS tar wrote PAX metadata which OpenWrt
24.10.5 opkg reported as unknown typeflag 0x78. Even with exit status zero
and the package listed, the expected runtime directory was missing.
Version 1-4 uses ustar for all three layers. After building, run
`python3 test-package.py premier-split-stage_1-4_all.ipk` from this directory.
Check the real installed files against the source hashes, the executable
bit and the package file list. On a disposable x86 OpenWrt guest the
1-4 payload matched all three source files. Upgrading a previously broken
install can report stale PAX path removal warnings. No physical installation
is qualified by the VM result.
