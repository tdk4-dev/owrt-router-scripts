#!/bin/sh
set -eu

ROOT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
INIT="$ROOT_DIR/luci-vpn-ui/files/etc/init.d/xray-transparent"
TMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/router-ui-transparent-init.XXXXXX")"
trap 'rm -rf "$TMP_ROOT"' EXIT INT TERM
mkdir -p "$TMP_ROOT/bin" "$TMP_ROOT/state" "$TMP_ROOT/usr/sbin" "$TMP_ROOT/etc/xray" \
  "$TMP_ROOT/usr/libexec/premier-router"
cp "$ROOT_DIR/luci-vpn-ui/files/usr/libexec/premier-router/transparent-routing.sh" \
  "$TMP_ROOT/usr/libexec/premier-router/transparent-routing.sh"

cat > "$TMP_ROOT/bin/nft" <<'EOF'
#!/bin/sh
table="$VPN_UI_TEST_KERNEL_STATE/table"
case "$*" in
  '-f -')
    batch="$(cat)"
    case "$batch" in
      *'add table inet premier_ipv6_guard'*)
        printf '%s\n' "$batch" | grep -Fq 'hook forward priority -300' || exit 1
        printf '%s\n' "$batch" | grep -Fq 'meta nfproto ipv6 iifname { "br-lan", "tailscale0" } counter drop' || exit 1
        [ "${VPN_UI_TEST_IPV6_GUARD_FAIL:-0}" != 1 ] || exit 1
        case "$batch" in *'protected_input_mark'*)
          for text in 'priority -302' 'premier-reserved-bit-conflict' 'premier-interception-lost' 'meta mark & 0x7fffffff'; do
            printf '%s\n' "$batch" | grep -Fq "$text" || exit 1
          done
          : > "$VPN_UI_TEST_KERNEL_STATE/reserved-bit" ;;
        esac
        : > "$VPN_UI_TEST_KERNEL_STATE/ipv6-guard"; exit 0 ;;
      *'add chain inet xray_transparent protected_present'*)
        [ "${VPN_UI_TEST_PROOF_FAIL:-0}" != 1 ] || exit 1
        printf '%s\n' "$batch" | grep -Fq 'priority -301' || exit 1
        printf '%s\n' "$batch" | grep -Fq 'meta mark | 0x80000000' || exit 1
        : > "$VPN_UI_TEST_KERNEL_STATE/present"; exit 0 ;;
      *'add table inet premier_xray_restart'*)
        printf '%s\n' "$batch" | grep -Fq 'hook forward priority -300' || exit 1
        printf '%s\n' "$batch" | grep -Fq 'meta nfproto ipv4 iifname { "br-lan", "tailscale0" } counter drop' || exit 1
        : > "$VPN_UI_TEST_KERNEL_STATE/guard"; exit 0 ;;
    esac
    [ "${VPN_UI_TEST_SYNC_FAIL:-0}" != 1 ] || exit 1
    printf '%s\n' "$batch" | awk '/^add element/ {print $7}' > "$VPN_UI_TEST_KERNEL_STATE/members"
    ;;
  'list table inet xray_transparent')
    [ -f "$table" ] && printf '%s\n' 'chain tproxy_prerouting {' 'type filter hook prerouting priority mangle;' ;;
  '-a list chain inet xray_transparent tproxy_prerouting')
    [ -f "$table" ] && printf '%s\n' 'ip saddr @vpn_ui_device_bypass4 accept' ;;
  'flush set inet xray_transparent vpn_ui_device_bypass4') : > "$VPN_UI_TEST_KERNEL_STATE/members" ;;
  'add element inet xray_transparent vpn_ui_device_bypass4 { 192.0.2.25 }')
    [ "${VPN_UI_TEST_SYNC_FAIL:-0}" != 1 ] || exit 1
    printf '%s\n' 192.0.2.25 >> "$VPN_UI_TEST_KERNEL_STATE/members" ;;
  'add set inet xray_transparent bypass4 { type ipv4_addr; flags interval; auto-merge; }')
    : > "$VPN_UI_TEST_KERNEL_STATE/merge" ;;
  'add element inet xray_transparent bypass4 '*192.168.1.2/32*)
    [ -f "$VPN_UI_TEST_KERNEL_STATE/merge" ] ;;
  'add set inet xray_transparent vpn_ui_device_bypass4 { type ipv4_addr; flags interval; }')
    : > "$VPN_UI_TEST_KERNEL_STATE/members" ;;
  'list set inet xray_transparent bypass4'|'list set inet xray_transparent vpn_ui_device_bypass4') [ -f "$table" ] ;;
  'list chain inet xray_transparent dns_prerouting')
    [ -f "$table" ] && printf '%s\n' 'udp dport 53 redirect to :53' ;;
  'list chain inet xray_transparent tproxy_prerouting')
    [ -f "$table" ] && printf '%s\n' \
      'ip saddr @vpn_ui_device_bypass4 accept' \
      'meta l4proto tcp tproxy to :12345' \
      'meta l4proto udp tproxy to :12345'
    if [ -f "$VPN_UI_TEST_KERNEL_STATE/miss-guard" ]; then
      printf '%s\n' 'ip protocol { tcp, udp } counter drop comment "premier-tproxy-miss"'
    fi
    [ -f "$table" ] ;;
  'add rule inet xray_transparent tproxy_prerouting '*'"premier-tproxy-miss"')
    [ -f "$VPN_UI_TEST_KERNEL_STATE/interception" ] || exit 1
    [ "${VPN_UI_TEST_MISS_GUARD_FAIL:-0}" != 1 ] || exit 1
    : > "$VPN_UI_TEST_KERNEL_STATE/miss-guard" ;;
  'add rule inet xray_transparent tproxy_prerouting '*udp*'tproxy ip to :12345'*)
    : > "$VPN_UI_TEST_KERNEL_STATE/interception" ;;
  'list chain inet premier_ipv6_guard protected_input_mark')
    [ -f "$VPN_UI_TEST_KERNEL_STATE/reserved-bit" ] &&
      printf '%s\n' 'drop comment "premier-reserved-bit-conflict"' ;;
  'list chain inet xray_transparent protected_present')
    [ -f "$VPN_UI_TEST_KERNEL_STATE/present" ] &&
      printf '%s\n' 'comment "premier-interception-present"' ;;
  'list chain inet premier_ipv6_guard protected_forward')
    if [ -f "$VPN_UI_TEST_KERNEL_STATE/reserved-bit" ]; then
      printf '%s\n' 'drop comment "premier-interception-lost"' 'comment "premier-clear-bit"'
    fi
    [ -f "$VPN_UI_TEST_KERNEL_STATE/ipv6-guard" ] &&
      printf '%s\n' 'meta nfproto ipv6 counter drop comment "premier-ipv6-fail-closed"' ;;
  'list table inet premier_ipv6_guard') [ -f "$VPN_UI_TEST_KERNEL_STATE/ipv6-guard" ] ;;
  'list table inet premier_xray_restart') [ -f "$VPN_UI_TEST_KERNEL_STATE/guard" ] ;;
  'delete table inet premier_xray_restart') rm "$VPN_UI_TEST_KERNEL_STATE/guard" ;;
  'delete table inet xray_transparent')
    if [ "${VPN_UI_TEST_GUARDED_RESTART:-0}" = 1 ] && [ ! -f "$VPN_UI_TEST_KERNEL_STATE/guard" ]; then
      : > "$VPN_UI_TEST_KERNEL_STATE/unguarded"
    fi
    rm -f "$table" "$VPN_UI_TEST_KERNEL_STATE/present" "$VPN_UI_TEST_KERNEL_STATE/members" "$VPN_UI_TEST_KERNEL_STATE/merge" \
      "$VPN_UI_TEST_KERNEL_STATE/miss-guard" "$VPN_UI_TEST_KERNEL_STATE/interception" ;;
  'add table inet xray_transparent') : > "$table" ;;
  *)
    [ -f "$table" ] || exit 1
    case "$*" in *"${VPN_UI_TEST_NFT_FAIL_ON:-never-match}"*) exit 71 ;; esac
    ;;
esac
EOF

cat > "$TMP_ROOT/bin/ip" <<'EOF'
#!/bin/sh
rule="$VPN_UI_TEST_KERNEL_STATE/rule"
route="$VPN_UI_TEST_KERNEL_STATE/route"
case "$*" in
  '-4 rule show') [ ! -f "$rule" ] || printf '%s\n' '100: from all fwmark 0x1 lookup 100' ;;
  '-4 route show table 100') [ ! -f "$route" ] || printf '%s\n' 'local default dev lo scope host' ;;
  '-4 rule del fwmark 0x1 lookup 100') [ -f "$rule" ] || exit 1; rm -f "$rule" ;;
  '-4 route flush table 100') rm -f "$route" ;;
  '-4 rule add fwmark 0x1 lookup 100 pref 100') : > "$rule" ;;
  '-4 route add local 0.0.0.0/0 dev lo table 100') : > "$route" ;;
  *) exit 1 ;;
esac
EOF
chmod 755 "$TMP_ROOT/bin/nft" "$TMP_ROOT/bin/ip"

cat > "$TMP_ROOT/usr/sbin/vpn-ui" <<'EOF'
#!/bin/sh
[ "$1" = device-bypass-sync ] || exit 1
VPN_UI_SOURCE_ONLY=1 . "$VPN_UI_TEST_HELPER"
DHCP_LEASES_FILE="$VPN_UI_TEST_KERNEL_STATE/dhcp.leases"
ensure_device_bypass_nft
EOF
chmod 755 "$TMP_ROOT/usr/sbin/vpn-ui"
printf '%s\n' '02:00:00:00:00:25' > "$TMP_ROOT/etc/xray/vpn-ui-device-bypass-macs.txt"
printf '%s\n' '0 02:00:00:00:00:25 192.0.2.25 test *' > "$TMP_ROOT/state/dhcp.leases"
VPN_UI_TEST_HELPER="$ROOT_DIR/luci-vpn-ui/files/usr/sbin/vpn-ui"
VPN_UI_ROOT_PREFIX="$TMP_ROOT"
export VPN_UI_TEST_HELPER VPN_UI_ROOT_PREFIX
PATH="$TMP_ROOT/bin:$PATH"
VPN_UI_TEST_KERNEL_STATE="$TMP_ROOT/state"
export PATH VPN_UI_TEST_KERNEL_STATE
. "$INIT"
FIN0_IP=192.168.1.2

grep -Fq 'EXTRA_COMMANDS="running"' "$INIT"
grep -Fq 'running Check whether complete transparent-proxy kernel state is present' "$INIT"
VPN_UI_TEST_IPV6_GUARD_FAIL=1
export VPN_UI_TEST_IPV6_GUARD_FAIL
if start; then exit 1; fi
[ ! -e "$TMP_ROOT/state/table" ]
unset VPN_UI_TEST_IPV6_GUARD_FAIL
start
running
[ -f "$TMP_ROOT/state/ipv6-guard" ]
[ -f "$TMP_ROOT/state/table" ]
[ -f "$TMP_ROOT/state/merge" ]
[ -f "$TMP_ROOT/state/rule" ]
[ -f "$TMP_ROOT/state/route" ]
[ -f "$TMP_ROOT/state/miss-guard" ]
rm "$TMP_ROOT/state/miss-guard"
if running; then exit 1; fi
restart
running
grep -Fqx 192.0.2.25 "$TMP_ROOT/state/members"
export VPN_UI_TEST_GUARDED_RESTART=1
restart
running
[ ! -e "$TMP_ROOT/state/guard" ]
export VPN_UI_TEST_NFT_FAIL_ON='add chain inet xray_transparent tproxy_prerouting'
! restart
[ -e "$TMP_ROOT/state/guard" ]
unset VPN_UI_TEST_NFT_FAIL_ON
restart
running
[ ! -e "$TMP_ROOT/state/guard" ] && [ ! -e "$TMP_ROOT/state/unguarded" ]
unset VPN_UI_TEST_GUARDED_RESTART
grep -Fqx 192.0.2.25 "$TMP_ROOT/state/members"
stop
! running
[ -f "$TMP_ROOT/state/ipv6-guard" ]
[ ! -e "$TMP_ROOT/state/table" ]
[ ! -e "$TMP_ROOT/state/rule" ]
[ ! -e "$TMP_ROOT/state/route" ]

VPN_UI_TEST_NFT_FAIL_ON='add chain inet xray_transparent tproxy_prerouting'
export VPN_UI_TEST_NFT_FAIL_ON
if start; then
  printf 'transparent init accepted an injected partial nft failure\n' >&2
  exit 1
fi
! running
[ ! -e "$TMP_ROOT/state/table" ]
[ ! -e "$TMP_ROOT/state/rule" ]
[ ! -e "$TMP_ROOT/state/route" ]

# Failure to load the listener-miss rule prevents a successful start.
unset VPN_UI_TEST_NFT_FAIL_ON
VPN_UI_TEST_MISS_GUARD_FAIL=1
export VPN_UI_TEST_MISS_GUARD_FAIL
if start; then exit 1; fi
[ ! -e "$TMP_ROOT/state/table" ]
unset VPN_UI_TEST_MISS_GUARD_FAIL

# A failed population is a failed start, with the partial routing table removed.
unset VPN_UI_TEST_NFT_FAIL_ON
VPN_UI_TEST_SYNC_FAIL=1
export VPN_UI_TEST_SYNC_FAIL
! start
! running
[ ! -e "$TMP_ROOT/state/table" ]
unset VPN_UI_TEST_SYNC_FAIL

# Opting into the packet mark requires both halves of the guard.
[ ! -e "$TMP_ROOT/state/reserved-bit" ]
mkdir -p "$TMP_ROOT/etc/premier-router"
flag="$TMP_ROOT/etc/premier-router/vpn-forward-bit"
echo 0x00000001 > "$flag"
if start; then exit 1; fi
echo 0x80000000 > "$flag"
export VPN_UI_TEST_PROOF_FAIL=1
if start; then exit 1; fi
[ -f "$TMP_ROOT/state/reserved-bit" ]
[ ! -f "$TMP_ROOT/state/table" ]
unset VPN_UI_TEST_PROOF_FAIL
start
running
[ -f "$TMP_ROOT/state/present" ]
rm "$TMP_ROOT/state/present"
if running; then exit 1; fi
restart
rm "$flag"
running
nft delete table inet xray_transparent
if running; then exit 1; fi
[ -f "$TMP_ROOT/state/reserved-bit" ]
restart
running
[ -f "$TMP_ROOT/state/present" ]

grep -Fq 'The packaged transparent-proxy service is missing or unsafe.' \
  "$ROOT_DIR/image-overlay/www/cgi-bin/firstboot-setup"
! grep -Fq "cat > /etc/init.d/xray-transparent" \
  "$ROOT_DIR/image-overlay/www/cgi-bin/firstboot-setup"

printf 'Packaged transparent-proxy init postcondition and partial-failure cleanup tests passed\n'
