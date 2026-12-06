#!/bin/sh
set -eu

ROOT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
HELPER="$ROOT_DIR/luci-vpn-ui/files/usr/sbin/vpn-ui"
TMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/router-ui-native-apply.XXXXXX")"
trap 'rm -rf "$TMP_ROOT"' EXIT INT TERM

mkdir -p "$TMP_ROOT/etc/xray/vless-profiles.d" "$TMP_ROOT/etc/init.d" "$TMP_ROOT/state"
printf '%s\n' old-config > "$TMP_ROOT/etc/xray/exit-st-cf.json"
printf '%s\n' old.example.invalid > "$TMP_ROOT/etc/xray/direct-domains.txt"
printf '%s\n' 198.51.100.0/25 > "$TMP_ROOT/etc/xray/direct-ips.txt"
printf '%s\n' current > "$TMP_ROOT/etc/xray/vless-selected"

cat > "$TMP_ROOT/etc/init.d/xray" <<'EOF'
#!/bin/sh
running="$VPN_UI_ROOT_PREFIX/state/xray-running"
case "${1:-}" in
  running) [ -f "$running" ] ;;
  restart)
    if [ "${VPN_UI_TEST_XRAY_RESTART_NO_DAEMON_ONCE:-0}" = 1 ] &&
      [ ! -f "$VPN_UI_ROOT_PREFIX/state/xray-failed-once" ]; then
      : > "$VPN_UI_ROOT_PREFIX/state/xray-failed-once"
      rm -f "$running"
      exit 0
    fi
    : > "$running"
    ;;
  start) : > "$running" ;;
  stop) rm -f "$running" ;;
  *) exit 1 ;;
esac
EOF

cat > "$TMP_ROOT/etc/init.d/xray-transparent" <<'EOF'
#!/bin/sh
FIN0_IP="198.51.100.10"
running="$VPN_UI_ROOT_PREFIX/state/transparent-running"
case "${1:-}" in
  running) [ -f "$running" ] ;;
  restart)
    rm -f "$VPN_UI_ROOT_PREFIX/state/external-policy" "$VPN_UI_ROOT_PREFIX/state/managed-endpoint"
    : > "$running"
    ;;
  start) : > "$running" ;;
  stop) rm -f "$running" ;;
  *) exit 1 ;;
esac
EOF
chmod 755 "$TMP_ROOT/etc/init.d/xray" "$TMP_ROOT/etc/init.d/xray-transparent"

VPN_UI_SOURCE_ONLY=1 VPN_UI_ROOT_PREFIX="$TMP_ROOT" . "$HELPER"
export VPN_UI_ROOT_PREFIX
init_state() { XRAY_SERVICE=xray; }
load_profile_id() {
  reset_profile_vars
  P_PUBLIC_KEY=synthetic-key
  P_SHORT_ID=01234567
  P_VPS_IP=198.51.100.20
  [ "$1" = current ] && P_VPS_IP=198.51.100.10
  return 0
}
ensure_domain_rule_data() { :; }
render_xray_config() { printf 'config-for-%s\n' "$P_VPS_IP" > "$1"; }
xray_test() { [ -s "$1" ]; }

flock() { [ "$*" = "-x 9" ]; }

nft() {
  local state="$TMP_ROOT/state" endpoint
  case "$1 $2" in
    '-a list')
      [ "$*" = '-a list chain inet xray_transparent tproxy_prerouting' ] || return 1
      printf '%s\n' 'ip saddr 192.0.2.90 accept comment "operator-policy" # handle 20'
      if [ -f "$state/managed-endpoint" ]; then
        printf 'ip daddr %s return comment "premier-router-selected-endpoint" # handle 30\n' \
          "$(cat "$state/managed-endpoint")"
        if [ "${VPN_UI_TEST_DUPLICATE_MANAGED_ENDPOINT:-0}" = 1 ]; then
          printf '%s\n' 'ip daddr 192.0.2.31 return comment "premier-router-selected-endpoint" # handle 31'
        fi
      fi
      printf '%s\n' 'ip protocol tcp tproxy ip to :12345 meta mark set 1 accept # handle 40'
      ;;
    'insert rule'|'replace rule')
      if [ "$1" = insert ]; then
        [ "$6 $7" = 'position 40' ] || return 1
      else
        [ "$6 $7" = 'handle 30' ] || return 1
      fi
      [ "${VPN_UI_TEST_ENDPOINT_UPDATE_FAIL:-0}" = 0 ] || return 1
      shift 11
      endpoint="$1"
      printf '%s\n' "$endpoint" >"$state/managed-endpoint"
      ;;
    *) return 1 ;;
  esac
}

state_hash() {
  (
    for file in \
      "$TMP_ROOT/etc/xray/exit-st-cf.json" \
      "$TMP_ROOT/etc/xray/direct-domains.txt" \
      "$TMP_ROOT/etc/xray/direct-ips.txt" \
      "$TMP_ROOT/etc/xray/vless-selected" \
      "$TMP_ROOT/etc/init.d/xray-transparent" \
      "$TMP_ROOT/state/external-policy" \
      "$TMP_ROOT/state/managed-endpoint"; do
      sha256sum "$file"
    done
    for marker in xray-running transparent-running; do
      [ -f "$TMP_ROOT/state/$marker" ] && printf '%s=present\n' "$marker" || printf '%s=absent\n' "$marker"
    done
  ) | sha256sum | awk '{print $1}'
}

# Profile selection while globally disabled must not activate either runtime.
render_and_apply alternate "$TMP_ROOT/etc/xray/direct-domains.txt" \
  "$TMP_ROOT/etc/xray/direct-ips.txt" 0
[ "$(cat "$TMP_ROOT/etc/xray/vless-selected")" = alternate ]
grep -Fqx 'config-for-198.51.100.20' "$TMP_ROOT/etc/xray/exit-st-cf.json"
grep -Fq 'FIN0_IP="198.51.100.20"' "$TMP_ROOT/etc/init.d/xray-transparent"
[ ! -e "$TMP_ROOT/state/xray-running" ]
[ ! -e "$TMP_ROOT/state/transparent-running" ]

# With VPN active, profile selection and direct-rule Apply preserve both live
# runtimes and commit only after their postconditions hold.
: > "$TMP_ROOT/state/xray-running"
: > "$TMP_ROOT/state/transparent-running"
printf 'operator-owned DNS redirect, LAN exception and bypass entry\n' >"$TMP_ROOT/state/external-policy"
cp "$TMP_ROOT/state/external-policy" "$TMP_ROOT/external-policy.before"
render_and_apply current "$TMP_ROOT/etc/xray/direct-domains.txt" \
  "$TMP_ROOT/etc/xray/direct-ips.txt" 0
[ -f "$TMP_ROOT/state/xray-running" ]
[ -f "$TMP_ROOT/state/transparent-running" ]
grep -Fxq 198.51.100.10 "$TMP_ROOT/state/managed-endpoint"
cmp "$TMP_ROOT/external-policy.before" "$TMP_ROOT/state/external-policy"
printf '%s\n' new.example.invalid > "$TMP_ROOT/new-domains"
printf '%s\n' 203.0.113.0/25 > "$TMP_ROOT/new-ips"
render_and_apply alternate "$TMP_ROOT/new-domains" "$TMP_ROOT/new-ips" 1
cmp -s "$TMP_ROOT/new-domains" "$TMP_ROOT/etc/xray/direct-domains.txt"
cmp -s "$TMP_ROOT/new-ips" "$TMP_ROOT/etc/xray/direct-ips.txt"
grep -Fxq 198.51.100.20 "$TMP_ROOT/state/managed-endpoint"
cmp "$TMP_ROOT/external-policy.before" "$TMP_ROOT/state/external-policy"

# A restart command that returns zero while the daemon is absent must fail and
# restore files plus both runtime states exactly.
before="$(state_hash)"
(
  VPN_UI_TEST_XRAY_RESTART_NO_DAEMON_ONCE=1
  export VPN_UI_TEST_XRAY_RESTART_NO_DAEMON_ONCE
  render_and_apply current "$TMP_ROOT/new-domains" "$TMP_ROOT/new-ips" 0
) > "$TMP_ROOT/xray-zero-absent.json"
grep -Fq '"ok":false' "$TMP_ROOT/xray-zero-absent.json"
grep -Fq 'exact Xray configuration, route, selection, daemon, and transparent-proxy pre-state restored' \
  "$TMP_ROOT/xray-zero-absent.json"
rm -f "$TMP_ROOT/state/xray-failed-once"
[ "$(state_hash)" = "$before" ]

# An atomic endpoint update failure cannot change the prior kernel policy.
before="$(state_hash)"
(
  VPN_UI_TEST_ENDPOINT_UPDATE_FAIL=1
  export VPN_UI_TEST_ENDPOINT_UPDATE_FAIL
  render_and_apply current "$TMP_ROOT/new-domains" "$TMP_ROOT/new-ips" 0
) > "$TMP_ROOT/transparent-failure.json"
grep -Fq '"ok":false' "$TMP_ROOT/transparent-failure.json"
grep -Fq 'exact Xray configuration, route, selection, daemon, and transparent-proxy pre-state restored' \
  "$TMP_ROOT/transparent-failure.json"
[ "$(state_hash)" = "$before" ]

# A duplicate ownership marker is ambiguous. Fail without changing either
# endpoint rule or any operator policy.
before="$(state_hash)"
(
  VPN_UI_TEST_DUPLICATE_MANAGED_ENDPOINT=1
  export VPN_UI_TEST_DUPLICATE_MANAGED_ENDPOINT
  render_and_apply current "$TMP_ROOT/new-domains" "$TMP_ROOT/new-ips" 0
) > "$TMP_ROOT/duplicate-endpoint.json"
grep -Fq 'transparent selected-endpoint update failed' "$TMP_ROOT/duplicate-endpoint.json"
[ "$(state_hash)" = "$before" ]

printf 'Native profile and direct-rule runtime preservation and exact rollback tests passed\n'
