#!/bin/sh
# Lifecycle guard for retained legacy xray-transparent conffiles.
# Native interception is IPv4-only. Keep the IPv6 forward block outside
# xray_transparent so stopping or rebuilding interception cannot remove it.
vpn_ui_guard_ipv6_forward() {
  if nft list chain inet premier_ipv6_guard protected_forward 2>/dev/null |
      grep -q 'drop comment "premier-ipv6-fail-closed"'; then
    return 0
  fi
  {
    if nft list table inet premier_ipv6_guard >/dev/null 2>&1; then
      printf '%s\n' 'delete table inet premier_ipv6_guard'
    fi
    printf '%s\n' \
      'add table inet premier_ipv6_guard' \
      'add chain inet premier_ipv6_guard protected_forward { type filter hook forward priority -300; policy accept; }' \
      'add rule inet premier_ipv6_guard protected_forward meta nfproto ipv6 iifname { "br-lan", "tailscale0" } counter drop comment "premier-ipv6-fail-closed"'
  } | nft -f -
}

# nft's tproxy statement falls through when there is no listening socket.
# Place the drop after the TProxy attempts and their existing exemptions.
vpn_ui_guard_tproxy_miss() {
  local chain
  chain="$(nft list chain inet xray_transparent tproxy_prerouting 2>/dev/null)" || return 1
  printf '%s\n' "$chain" | grep -q 'drop comment "premier-tproxy-miss"' && return 0
  nft add rule inet xray_transparent tproxy_prerouting \
    iifname '{ "br-lan", "tailscale0" }' ip protocol '{ tcp, udp }' \
    counter drop comment '"premier-tproxy-miss"'
}

vpn_ui_transparent_running() {
  nft list table inet xray_transparent >/dev/null 2>&1 &&
    nft list set inet xray_transparent bypass4 >/dev/null 2>&1 &&
    nft list chain inet xray_transparent dns_prerouting 2>/dev/null |
      grep -q "redirect to :${ROUTER_DNS_PORT:-53}" &&
    nft list set inet xray_transparent vpn_ui_device_bypass4 >/dev/null 2>&1 &&
    nft list chain inet xray_transparent tproxy_prerouting 2>/dev/null |
      grep -q 'ip saddr @vpn_ui_device_bypass4' &&
    [ "$(nft list chain inet xray_transparent tproxy_prerouting 2>/dev/null |
      grep -c "tproxy.*:${XRAY_PORT:-12345}")" -ge 2 ] &&
    nft list chain inet xray_transparent tproxy_prerouting 2>/dev/null |
      grep -q 'drop comment "premier-tproxy-miss"' &&
    ip -4 rule show 2>/dev/null | grep -Eq 'fwmark (0x0*1|1)(/0xffffffff)? .*lookup 100' &&
    ip -4 route show table 100 2>/dev/null |
      grep -Eq '^local (default|0\.0\.0\.0/0) dev lo( |$)'
}

vpn_ui_start_legacy() {
  if vpn_ui_guard_ipv6_forward && vpn_ui_legacy_start "$@" &&
    vpn_ui_guard_tproxy_miss &&
    "${VPN_UI_ROOT_PREFIX:-}/usr/sbin/vpn-ui" device-bypass-sync &&
    vpn_ui_transparent_running; then
    return 0
  fi
  stop >/dev/null 2>&1 || true
  return 1
}

# A restart may remove the interception rules and policy route before adding
# them back. Block IPv4 forwarding from the intercepted interfaces throughout
# that window. Traffic to the router itself still uses the input hook.
vpn_ui_restart_transparent() (
  umask 077
  local runtime="${VPN_UI_ROOT_PREFIX:-}/var/run" guard=premier_xray_restart
  mkdir -p "$runtime" || return 1
  exec 9>"$runtime/premier-xray-restart.lock" || return 1
  flock -x 9 || return 1
  vpn_ui_guard_ipv6_forward || return 1

  {
    # A failed restart can leave the guard armed. Replace it atomically.
    if nft list table inet "$guard" >/dev/null 2>&1; then
      printf 'delete table inet %s\n' "$guard"
    fi
    printf 'add table inet %s\n' "$guard"
    printf 'add chain inet %s block_forward { type filter hook forward priority -300; policy accept; }\n' "$guard"
    printf 'add rule inet %s block_forward meta nfproto ipv4 iifname { "br-lan", "tailscale0" } counter drop\n' "$guard"
  } | nft -f - || return 1

  # Retain the guard on any failure. A successful retry removes it.
  stop && start && running || return 1
  nft delete table inet "$guard"
)
