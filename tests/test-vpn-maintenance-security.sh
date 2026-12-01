#!/bin/sh
set -eu
root="$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
helper="$root/luci-vpn-ui/files/usr/sbin/vpn-ui"
VPN_UI_SOURCE_ONLY=1 . "$helper"
LAN_IP=192.168.1.1
P_VPS_IP=203.0.113.10
render_vless_outbound() { printf '%s\n' '{"tag":"proxy"}'; }
: > "$work/domains"
: > "$work/ips"
render_xray_config "$work/config" "$work/domains" "$work/ips"
jq -e '
  [.inbounds[] | select(.tag=="socks-in" or .tag=="http-in")] |
  length == 2 and all(.[]; .listen == "127.0.0.1" and .sniffing.enabled == false)
' "$work/config" >/dev/null
jq -e '
  .routing.rules |
  (.[0].inboundTag == ["socks-in","http-in"] and
    .[0].outboundTag=="block" and (.[0].ip | index("192.168.0.0/16")) != null) and
  (.[1].outboundTag=="block" and (.[1].domain | index("domain:home.arpa")) != null) and
  (.[2].outboundTag=="proxy" and .[2].inboundTag==["socks-in","http-in"]) and
  .[-1].inboundTag == ["transparent-in"]
' "$work/config" >/dev/null

prefix="$work/fake"
mkdir -p "$prefix/root/premier-router-updates" "$prefix/tmp"
(
  exec 9>>"$prefix/root/premier-router-updates/update.lock.guard"
  flock -n 9
  : > "$work/locked"
  while [ ! -e "$work/release" ]; do sleep 0.1; done
) &
holder=$!
trap ': > "$work/release"; wait "$holder"; rm -rf "$work"' EXIT
for n in 1 2 3 4 5 6 7 8 9 10; do
  [ -f "$work/locked" ] && break
  sleep 0.1
done
[ -f "$work/locked" ]
for operation in 'xray off' 'select fixture' 'auto-tick' 'overlay-recover'; do
  VPN_UI_ROOT_PREFIX="$prefix" VPN_UI_SOURCE_ONLY=0 sh "$helper" $operation |
    jq -e '.ok == false and (.error | contains("another Router UI update"))' >/dev/null
done
: > "$work/release"
wait "$holder"
trap 'rm -rf "$work"' EXIT
printf '%s\n' 'Explicit proxy listen and destination policy and updater/VPN lock contention tests passed'

# Simulate a published entrypoint that was already running when the gate lands.
. "$root/scripts/legacy-vpn-gate.sh"
base="$prefix/root/premier-router-updates"
entry="$prefix/usr/sbin/vpn-ui"
proc="$prefix/proc"
mkdir -p "$(dirname "$entry")" "$proc/123" "$prefix/etc/premier-router"
cat > "$entry" <<'LEGACY'
#!/bin/sh
printf '%s\n' "${1:-status} from 0.7.11"
LEGACY
chmod 755 "$entry"
LEGACY_VPN_UI_SHA256="$(legacy_gate_hash "$entry")"
printf '/bin/sh\000%s\000select\000synthetic\000' "$entry" > "$proc/123/cmdline"
(
  exec 9>>"$base/update.lock.guard"
  flock -n 9
  legacy_gate_install "$entry" "$base" "$proc"
  : > "$work/drained"
) &
wrapper_pid=$!
for n in 1 2 3 4 5 6 7 8 9 10; do
  legacy_gate_ready "$entry" "$base" && break
  sleep 0.1
done
legacy_gate_ready "$entry" "$base"
[ ! -e "$work/drained" ]
if sh "$entry" select synthetic > "$work/blocked"; then exit 1; fi
jq -e '.ok == false and (.error | contains("another Router UI update"))' "$work/blocked" >/dev/null
[ "$(sh "$entry" version)" = 'version from 0.7.11' ]
rm "$proc/123/cmdline"
wait "$wrapper_pid"
[ -f "$work/drained" ]
[ "$(sh "$entry" select synthetic)" = 'select from 0.7.11' ]
: > "$prefix/etc/premier-router/xray-dependency-state"
if sh "$entry" select synthetic > "$work/blocked"; then exit 1; fi
jq -e '.ok == false and (.error | contains("requires recovery"))' "$work/blocked" >/dev/null
if [ -d /proc/$$/fd ]; then
  (
    exec 9>>"$base/update.lock.guard"
    flock -n 9
    [ "$(sh "$entry" device-bypass-sync)" = 'device-bypass-sync from 0.7.11' ]
    if sh "$entry" xray off > "$work/blocked"; then exit 1; fi
    jq -e '.ok == false and (.error | contains("another Router UI update"))' "$work/blocked" >/dev/null
  )
fi
rm "$prefix/etc/premier-router/xray-dependency-state"
legacy_gate_restore "$entry" "$base"
legacy_gate_original_valid "$entry"
printf '%s\n' 'Published VPN handoff drains old calls, rejects concurrent mutations and restores exact bytes'

VPN_UI_UPDATE_SOURCE_ONLY=1 \
  VPN_UI_UPDATE_LIB="$root/luci-vpn-ui/files/usr/libexec/premier-router/update-lib.sh" \
  . "$root/luci-vpn-ui/files/usr/sbin/vpn-ui-update"
J_TRANSACTION_ID=20261201T120000Z-0000000000000001
rollback_boot_script > "$work/resume"
sh -n "$work/resume"
sh "$work/resume" stop
grep -Fxq 'transaction=20261201T120000Z-0000000000000001' "$work/resume"
grep -Fq 'exec /bin/sh "$resume"' "$work/resume"
grep -Fq 'rollback_pending|rolling_back|rolled_back' "$work/resume"
boot_order="$(printf '%s\n' S5premier-router-update-recovery S50uhttpd S20network S19firewall \
  "${ROLLBACK_BOOT_HOOK##*/}" | LC_ALL=C sort)"
[ "$boot_order" = "$(printf '%s\n' S19firewall S20network "${ROLLBACK_BOOT_HOOK##*/}" \
  S50uhttpd S5premier-router-update-recovery)" ]
printf '%s\n' 'Rollback boot continuation pins the active transaction and dispatches the retained supervisor'

. "$root/luci-vpn-ui/files/usr/libexec/premier-router/maintenance-guard.sh"
vpn_guard_shutdown_script > "$work/guard-shutdown"
sh -n "$work/guard-shutdown"
sh "$work/guard-shutdown" boot
grep -Fq 'for iface in br-lan tailscale0' "$work/guard-shutdown"
grep -Fq '/proc/sys/net/ipv4/conf/$iface/forwarding' "$work/guard-shutdown"
printf '%s\n' 'Guarded shutdown is limited to maintained ingress interfaces and never acts on boot'

ROOT_PREFIX=$prefix
members="$prefix/sys/class/net/br-lan/brif"
mkdir -p "$members/lan3"
for interface in br-lan tailscale0 lan3 isolated-internal; do
  directory="$prefix/proc/sys/net/ipv4/conf/$interface"
  mkdir -p "$directory"
  printf '1\n' > "$directory/forwarding"
done
printf '0\n' > "$prefix/proc/sys/net/ipv4/conf/tailscale0/forwarding"
vpn_guard_hold_forwarding
vpn_guard_hold_forwarding
[ "$(cat "$prefix/proc/sys/net/ipv4/conf/br-lan/forwarding")" = 0 ]
[ "$(cat "$prefix/proc/sys/net/ipv4/conf/lan3/forwarding")" = 0 ]
[ "$(cat "$prefix/proc/sys/net/ipv4/conf/isolated-internal/forwarding")" = 1 ]
rmdir "$members/lan3"
vpn_guard_release_forwarding
[ "$(cat "$prefix/proc/sys/net/ipv4/conf/lan3/forwarding")" = 1 ]
[ "$(cat "$prefix/proc/sys/net/ipv4/conf/br-lan/forwarding")" = 1 ]
[ "$(cat "$prefix/proc/sys/net/ipv4/conf/tailscale0/forwarding")" = 0 ]
printf '%s\n' 'Forwarding hold is idempotent and restores each ingress setting without touching other interfaces'
