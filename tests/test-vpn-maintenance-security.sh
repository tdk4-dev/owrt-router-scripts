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
