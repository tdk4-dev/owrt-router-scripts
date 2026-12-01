#!/bin/sh
# The include persists across reboot and is loaded by fw4 before network start.
# The separate runtime table also protects maintenance across firewall reloads.
vpn_guard_names() {
  case "$1" in
    dependency|rollback|install) VPN_GUARD_TABLE="premier_xray_$1" ;;
    *) return 1 ;;
  esac
  VPN_GUARD_FILE="${ROOT_PREFIX:-}/etc/nftables.d/00-$VPN_GUARD_TABLE.nft"
}

vpn_guard_rule() {
  printf '%s\n' 'meta nfproto ipv4 iifname { "br-lan", "tailscale0" } counter drop'
}

vpn_guard_include() {
  printf 'chain %s { type filter hook forward priority -300; policy accept;\n' "$VPN_GUARD_TABLE"
  vpn_guard_rule
  printf '}\n'
}

vpn_guard_active() {
  vpn_guard_names "$1" || return 1
  [ -e "$VPN_GUARD_FILE" ] || [ -L "$VPN_GUARD_FILE" ] ||
    nft list table inet "$VPN_GUARD_TABLE" >/dev/null 2>&1 ||
    nft list chain inet fw4 "$VPN_GUARD_TABLE" >/dev/null 2>&1
}

vpn_guard_arm() (
  umask 077
  vpn_guard_names "$1" || exit 1
  includes="$(dirname "$VPN_GUARD_FILE")"
  [ ! -L "$includes" ] && mkdir -p "$includes" || exit 1
  candidate="$(mktemp "$includes/.premier-guard.XXXXXX")" || exit 1
  trap 'rm -f "$candidate"' EXIT
  trap 'exit 1' HUP INT TERM
  vpn_guard_include > "$candidate" || exit 1
  if [ -e "$VPN_GUARD_FILE" ] || [ -L "$VPN_GUARD_FILE" ]; then
    [ -f "$VPN_GUARD_FILE" ] && [ ! -L "$VPN_GUARD_FILE" ] &&
      cmp -s "$candidate" "$VPN_GUARD_FILE" || exit 1
  else
    mv "$candidate" "$VPN_GUARD_FILE" || exit 1
  fi
  # The supported OpenWrt startup sequence enables fw4 before networking.
  "${ROOT_PREFIX:-}/etc/init.d/firewall" enabled >/dev/null 2>&1 || exit 1
  fw4 check >/dev/null 2>&1 || exit 1
  ruleset="$(fw4 print)" || exit 1
  printf '%s\n' "$ruleset" |
    grep -Eq 'include "/etc/nftables\.d/\*\.nft"|chain '"$VPN_GUARD_TABLE"'[[:space:]]' || exit 1
  {
    if nft list table inet "$VPN_GUARD_TABLE" >/dev/null 2>&1; then
      printf 'delete table inet %s\n' "$VPN_GUARD_TABLE"
    fi
    printf 'add table inet %s\n' "$VPN_GUARD_TABLE"
    printf 'add chain inet %s block_forward { type filter hook forward priority -300; policy accept; }\n' "$VPN_GUARD_TABLE"
    printf 'add rule inet %s block_forward ' "$VPN_GUARD_TABLE"
    vpn_guard_rule
  } | nft -f - || exit 1
  sync
)

vpn_guard_clear() {
  vpn_guard_names "$1" || return 1
  if [ -e "$VPN_GUARD_FILE" ] || [ -L "$VPN_GUARD_FILE" ]; then
    [ -f "$VPN_GUARD_FILE" ] && [ ! -L "$VPN_GUARD_FILE" ] &&
      [ "$(vpn_guard_include)" = "$(cat "$VPN_GUARD_FILE")" ] || return 1
    rm "$VPN_GUARD_FILE" || return 1
  fi
  if nft list chain inet fw4 "$VPN_GUARD_TABLE" >/dev/null 2>&1; then
    printf 'flush chain inet fw4 %s\ndelete chain inet fw4 %s\n' \
      "$VPN_GUARD_TABLE" "$VPN_GUARD_TABLE" | nft -f - || return 1
  fi
  if nft list table inet "$VPN_GUARD_TABLE" >/dev/null 2>&1; then
    nft delete table inet "$VPN_GUARD_TABLE" || return 1
  fi
  ! vpn_guard_active "$1"
}
