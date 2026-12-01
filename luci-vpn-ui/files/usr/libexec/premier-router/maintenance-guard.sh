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

# OpenWrt's firewall shutdown may call fw4 flush, which deletes every nft
# table, including an independently armed maintenance table. Block forwarding
# at the routed interfaces before K05xray-transparent and the later teardown.
vpn_guard_shutdown_script() {
  cat <<'EOF'
#!/bin/sh
case "${1:-}" in shutdown|stop) ;; *) exit 0 ;; esac
for kind in dependency rollback install; do
  [ ! -f "/etc/nftables.d/00-premier_xray_$kind.nft" ] || break
done
[ -f "/etc/nftables.d/00-premier_xray_$kind.nft" ] || exit 0
for iface in br-lan tailscale0 /sys/class/net/br-lan/brif/*; do
  case "$iface" in
    /*) [ -e "$iface" ] || continue; iface="${iface##*/}" ;;
  esac
  forwarding="/proc/sys/net/ipv4/conf/$iface/forwarding"
  [ ! -w "$forwarding" ] || printf '0\n' > "$forwarding" || exit 1
done
EOF
}

vpn_guard_shutdown_install() (
  local directory="${ROOT_PREFIX:-}/etc/rc.d" hook work
  [ -d "$directory" ] && [ ! -L "$directory" ] || exit 1
  hook="$directory/K04premier-router-guarded-shutdown"
  umask 077
  work="$(mktemp "$directory/.premier-guarded-shutdown.XXXXXX")" || exit 1
  trap 'rm -f "$work"' EXIT
  trap 'exit 1' HUP INT TERM
  vpn_guard_shutdown_script > "$work" || exit 1
  if [ -e "$hook" ] || [ -L "$hook" ]; then
    [ -f "$hook" ] && [ ! -L "$hook" ] && [ -x "$hook" ] && cmp -s "$work" "$hook" || exit 1
  else
    chmod 700 "$work" && mv "$work" "$hook" || exit 1
  fi
)

# nftables is not the final authority during netifd/firewall teardown. Preserve
# the original per-interface forwarding value for this boot and hold it off
# while any maintenance guard exists. TProxy routes to INPUT, not FORWARD.
vpn_guard_hold_forwarding() (
  local directory="${ROOT_PREFIX:-}/var/run/premier-router-forwarding" iface flag saved value work
  umask 077
  [ ! -L "$directory" ] && mkdir -p "$directory" && chmod 700 "$directory" || exit 1
  # Netifd can detach a LAN port before carrier goes away. Preserve the
  # same forwarding hold on the members while that port can still receive.
  for iface in br-lan tailscale0 "${ROOT_PREFIX:-}/sys/class/net/br-lan/brif/"*; do
    case "$iface" in
      /*) [ -e "$iface" ] || continue; iface="${iface##*/}" ;;
    esac
    case "$iface" in ''|.*|*[!A-Za-z0-9._-]*) exit 1 ;; esac
    flag="${ROOT_PREFIX:-}/proc/sys/net/ipv4/conf/$iface/forwarding"
    [ -e "$flag" ] || continue
    saved="$directory/$iface"
    [ ! -L "$saved" ] || exit 1
    if [ ! -f "$saved" ]; then
      value="$(cat "$flag")" || exit 1
      case "$value" in 0|1) ;; *) exit 1 ;; esac
      work="$(mktemp "$directory/.forwarding.XXXXXX")" || exit 1
      if ! printf '%s\n' "$value" > "$work" || ! mv "$work" "$saved"; then
        rm -f "$work"
        exit 1
      fi
    fi
    printf '0\n' > "$flag" || exit 1
  done
)

vpn_guard_release_forwarding() (
  local directory="${ROOT_PREFIX:-}/var/run/premier-router-forwarding" iface flag saved value
  [ ! -L "$directory" ] || exit 1
  [ -d "$directory" ] || exit 0
  # Use the saved names because a port may have detached in the meantime.
  for saved in "$directory/"*; do
    [ ! -L "$saved" ] || exit 1
    [ -f "$saved" ] || continue
    iface="${saved##*/}"
    case "$iface" in ''|.*|*[!A-Za-z0-9._-]*) exit 1 ;; esac
    value="$(cat "$saved")" || exit 1
    case "$value" in 0|1) ;; *) exit 1 ;; esac
    flag="${ROOT_PREFIX:-}/proc/sys/net/ipv4/conf/$iface/forwarding"
    [ ! -e "$flag" ] || printf '%s\n' "$value" > "$flag" || exit 1
    rm "$saved" || exit 1
  done
  rmdir "$directory"
)

vpn_guard_shutdown_cleanup() (
  local hook="${ROOT_PREFIX:-}/etc/rc.d/K04premier-router-guarded-shutdown" kind
  for kind in dependency rollback install; do
    vpn_guard_active "$kind" && exit 0
  done
  vpn_guard_release_forwarding || exit 1
  if [ -e "$hook" ] || [ -L "$hook" ]; then
    [ -f "$hook" ] && [ ! -L "$hook" ] &&
      [ "$(vpn_guard_shutdown_script)" = "$(cat "$hook")" ] && rm "$hook" || exit 1
  fi
)

vpn_guard_arm() (
  umask 077
  vpn_guard_names "$1" || exit 1
  includes="$(dirname "$VPN_GUARD_FILE")"
  [ ! -L "$includes" ] && mkdir -p "$includes" || exit 1
  vpn_guard_shutdown_install || exit 1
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
  vpn_guard_hold_forwarding || exit 1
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
  ! vpn_guard_active "$1" && vpn_guard_shutdown_cleanup
}
