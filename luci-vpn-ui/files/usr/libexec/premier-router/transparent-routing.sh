#!/bin/sh
# Lifecycle guard for retained legacy xray-transparent conffiles.
# Native interception is IPv4-only. Keep the IPv6 forward block outside
# xray_transparent so stopping or rebuilding interception cannot remove it.
# A dedicated packet-mark bit is opt-in. The two independent chains bracket
# a third hook owned by the interception table. No mark survives this window.
# An already marked packet on protected ingress is a conflict, never a pass.
vpn_ui_forward_guard_mode() {
  local file="${VPN_UI_ROOT_PREFIX:-}/etc/premier-router/vpn-forward-bit"
  if [ -e "$file" ] || [ -L "$file" ]; then
    [ -f "$file" ] && [ ! -L "$file" ] &&
      [ "$(cat "$file")" = 0x80000000 ] || return 1
    printf enabled
  elif nft list chain inet premier_ipv6_guard protected_input_mark >/dev/null 2>&1; then
    # Keep the guard after configuration removal until explicit VPN Off.
    printf enabled
  else
    printf disabled
  fi
}

vpn_ui_ipv4_guard_ready() {
  nft list chain inet premier_ipv6_guard protected_input_mark 2>/dev/null |
    grep -q 'drop comment "premier-reserved-bit-conflict"' &&
    nft list chain inet premier_ipv6_guard protected_forward 2>/dev/null |
      grep -q 'drop comment "premier-interception-lost"' &&
    nft list chain inet premier_ipv6_guard protected_forward 2>/dev/null |
      grep -q 'comment "premier-clear-bit"'
}

vpn_ui_forward_guard_ready() {
  local mode
  mode="$(vpn_ui_forward_guard_mode)" || return 1
  [ "$mode" = disabled ] || {
    vpn_ui_ipv4_guard_ready &&
      nft list chain inet xray_transparent protected_present 2>/dev/null |
        grep -q 'comment "premier-interception-present"'
  }
}

vpn_ui_forward_guard_confirm() {
  local mode
  mode="$(vpn_ui_forward_guard_mode)" || return 1
  [ "$mode" = enabled ] || return 0
  vpn_ui_ipv4_guard_ready || return 1
  if ! nft list chain inet xray_transparent protected_present >/dev/null 2>&1; then
    nft -f - <<'RULES' || return 1
add chain inet xray_transparent protected_present { type filter hook forward priority -301; policy accept; }
add rule inet xray_transparent protected_present iifname { "br-lan", "tailscale0" } ip protocol { tcp, udp } meta mark set meta mark | 0x80000000 comment "premier-interception-present"
RULES
  fi
  vpn_ui_forward_guard_ready
}

vpn_ui_guard_ipv6_forward() {
  local mode
  mode="$(vpn_ui_forward_guard_mode)" || return 1
  if nft list chain inet premier_ipv6_guard protected_forward 2>/dev/null |
      grep -q 'drop comment "premier-ipv6-fail-closed"' &&
      { [ "$mode" = disabled ] || vpn_ui_ipv4_guard_ready; }; then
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
    if [ "$mode" = enabled ]; then
      cat <<'RULES'
add chain inet premier_ipv6_guard protected_input_mark { type filter hook forward priority -302; policy accept; }
add rule inet premier_ipv6_guard protected_input_mark iifname { "br-lan", "tailscale0" } ip protocol { tcp, udp } meta mark & 0x80000000 != 0 counter drop comment "premier-reserved-bit-conflict"
add rule inet premier_ipv6_guard protected_forward iifname { "br-lan", "tailscale0" } ip protocol { tcp, udp } meta mark & 0x80000000 == 0 counter drop comment "premier-interception-lost"
add rule inet premier_ipv6_guard protected_forward iifname { "br-lan", "tailscale0" } ip protocol { tcp, udp } meta mark set meta mark & 0x7fffffff comment "premier-clear-bit"
RULES
    fi
  } | nft -f -
}

# nft's tproxy statement falls through when there is no listening socket.
# Place the drop after the TProxy attempts and their existing exemptions.
vpn_ui_guard_tproxy_miss() {
  local chain
  chain="$(nft list chain inet xray_transparent tproxy_prerouting 2>/dev/null)" || return 1
  if ! printf '%s\n' "$chain" | grep -q 'drop comment "premier-tproxy-miss"'; then
    nft add rule inet xray_transparent tproxy_prerouting \
      iifname '{ "br-lan", "tailscale0" }' ip protocol '{ tcp, udp }' \
      counter drop comment '"premier-tproxy-miss"' || return 1
  fi
  vpn_ui_forward_guard_confirm
}

vpn_ui_transparent_running() {
  vpn_ui_forward_guard_ready || return 1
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
