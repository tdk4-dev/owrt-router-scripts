#!/bin/sh
set -eu
here=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
temp=$(mktemp -d)
trap 'rm -rf "$temp"' EXIT
export PATH="$temp:$PATH" GUARD_TEST_OUTPUT="$temp/output"
cat >"$temp/nft" <<'STUB'
#!/bin/sh
[ "$*" = '-f -' ]
cat >>"$GUARD_TEST_OUTPUT"
STUB
cat >"$temp/ubus" <<'STUB'
#!/bin/sh
[ "$*" = 'call network.interface.wan status' ]
printf '%s\n' '{"up":true,"l3_device":"eth1"}'
STUB
cat >"$temp/jsonfilter" <<'STUB'
#!/bin/sh
cat >/dev/null
case "$2" in '@.up') echo true ;; '@.l3_device') echo eth1 ;; *) exit 1 ;; esac
STUB
cat >"$temp/date" <<'STUB'
#!/bin/sh
echo 1000
STUB
chmod +x "$temp/nft" "$temp/ubus" "$temp/jsonfilter" "$temp/date"
cat >"$temp/policy" <<'DATA'
# Explicit device-wide IPv4 opt-outs
02:00:00:00:00:01
02:00:00:00:00:02
02:00:00:00:00:03
02:00:00:00:00:04
02:00:00:00:00:06
DATA
cat >"$temp/leases" <<'DATA'
1040 02:00:00:00:00:01 192.0.2.10 allowed *
1040 02:00:00:00:00:02 192.0.2.20 ambiguous *
1040 02:00:00:00:00:05 192.0.2.20 conflict *
1000 02:00:00:00:00:03 192.0.2.30 expired *
0 02:00:00:00:00:04 192.0.2.40 infinite *
1040 02:00:00:00:00:06 192.0.2.999 invalid *
1040 02:00:00:00:00:07 192.0.2.70 protected *
DATA
sh "$here/guard-sync" "$temp/policy" "$temp/leases"
cat >"$temp/expected" <<'DATA'
flush set inet premier_split_guard device_bypass4
flush set inet premier_split_guard wan_path
add element inet premier_split_guard wan_path { "eth1" }
add element inet premier_split_guard device_bypass4 { 02:00:00:00:00:01 . 192.0.2.10 timeout 40s }
DATA
cmp "$temp/expected" "$GUARD_TEST_OUTPUT"
: >"$GUARD_TEST_OUTPUT"
sh "$here/guard-sync" "$temp/policy" "$temp/leases" clear
head -2 "$temp/expected" >"$temp/expected-clear"
cmp "$temp/expected-clear" "$GUARD_TEST_OUTPUT"
echo 'PASS explicit paired lease, conflicts, expired and infinite leases, and synchronous clear'
