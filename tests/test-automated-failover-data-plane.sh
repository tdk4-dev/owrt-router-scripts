#!/bin/sh
set -eu
umask 077

ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
TMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/premier-failover-test.XXXXXX")"
trap 'rm -rf "$TMP_ROOT"' EXIT INT TERM
export VPN_UI_SOURCE_ONLY=1 VPN_UI_ROOT_PREFIX="$TMP_ROOT"
. "$ROOT/luci-vpn-ui/files/usr/sbin/vpn-ui"
RUNTIME_WORK="$TMP_ROOT"
mkdir -p "$PROFILE_DIR" "$RUNTIME_DIR" "$(dirname "$AUTO_HEALTH_POLICY")"
dd if=/dev/zero of="$TMP_ROOT/expected" bs=1024 count=256 2>/dev/null
digest="$(sha256sum "$TMP_ROOT/expected" | awk '{print $1}')"
printf '%s 262144 %s\n' 'https://fixture.example/health' "$digest" > "$AUTO_HEALTH_POLICY"
printf '%s 262144 %s\n' 'https://other.example/health' "$digest" > "$AUTO_HEALTH_ALTERNATE"
load_health_policy
[ "$HEALTH_BYTES" = 262144 ]

curl() {
  local body= proxy= bypass= protocol= max=
  while [ "$#" -gt 0 ]; do
    case "$1" in
      -o) body="$2"; shift ;;
      --proxy) proxy="$2"; shift ;;
      --noproxy) bypass="$2"; shift ;;
      --proto) protocol="$2"; shift ;;
      --max-filesize) max="$2"; shift ;;
    esac
    shift
  done
  [ "$proxy" = socks5h://127.0.0.1:54321 ] && [ -z "$bypass" ] &&
    [ "$protocol" = '=https' ] && [ "$max" = 262144 ] || return 1
  case "$FIXTURE" in
    full) cp "$TMP_ROOT/expected" "$body" ;;
    timeout) return 28 ;;
    truncated) head -c 100 "$TMP_ROOT/expected" > "$body" ;;
    wrong_body) { printf 'X'; tail -c 262143 "$TMP_ROOT/expected"; } > "$body" ;;
    redirect) printf '302'; return 0 ;;
  esac
  printf 200
}
FIXTURE=full health_response socks5h://127.0.0.1:54321 fixture "$TMP_ROOT/body"
for FIXTURE in timeout truncated wrong_body redirect; do
  ! health_response socks5h://127.0.0.1:54321 fixture "$TMP_ROOT/body"
done

# Exercise the real decision function with mocked transport and native apply.
update_mutation_status() { UPDATE_MUTATIONS_ALLOWED=true; }
adoption_state_load() { return 1; }
discover_active_xray_config() { ACTIVE_XRAY_CONFIG="$NATIVE_XRAY_CONFIG"; }
service_enabled() { :; }
transparent_running() { :; }
ip() { printf 'default via 192.0.2.1\n'; }
init_state() { :; }
load_profile_file() { profile="${1##*/}"; }
active_profile_health() {
  case "$(cat "$SELECTED_FILE")" in primary) [ "$primary_healthy" = true ];; backup) [ "$backup_healthy" = true ];; esac
}
confirm_active_profile_health() {
  printf '%s\n' confirmation >> "$TMP_ROOT/confirmations"
  [ "${recovers_on_confirmation:-false}" = true ]
}
sleep() {
  [ "$1" = 2 ]
  printf '%s\n' gap >> "$TMP_ROOT/gaps"
}
with_profile_health_proxy() { [ "$profile" = backup.conf ] && [ "$backup_healthy" = true ]; }
render_and_apply() {
  printf '%s\n' "$1" >> "$TMP_ROOT/switches"
  printf '%s\n' "$1" > "$SELECTED_FILE"
}
printf '%s\n' foreign primary backup > "$AUTO_POOL_FILE"
for id in primary backup foreign; do printf '%s\n' "$id" > "$PROFILE_DIR/$id.conf"; done
for pair in 'primary LT' 'backup LT' 'foreign FI'; do
  set -- $pair
  sum="$(sha256sum "$PROFILE_DIR/$1.conf" | awk '{print $1}')"
  printf '%s %s %s\n' "$1" "$2" "$sum"
done > "$AUTO_ELIGIBLE"
printf '%s\n' primary > "$SELECTED_FILE"
cat > "$AUTO_CONFIG" <<'CONF'
AUTO_FAILOVER=1
AUTO_PERIODIC=0
AUTO_FAILURE_LIMIT=2
CONF

# Healthy ticks make no extra requests or changes.
primary_healthy=true
backup_healthy=true
(cmd_auto_tick)
[ ! -e "$TMP_ROOT/confirmations" ]

# The proxy is healthy. A local NXDOMAIN must be visible, never a strike
# or a reason for a scheduled switch. Keep requests on the test fixture.
printf '%s\n' control.example > "$AUTO_HEALTH_POLICY.dns"
nslookup() {
  case "$answer" in
    nx) echo 'server returned NXDOMAIN'; return 1 ;;
    sink) printf 'Name: control.example\nAddress: 0.0.0.0\n' ;;
    valid) printf 'Name: control.example\nAddress: 192.0.2.1\n' ;;
  esac
}
path_https() {
  case "$1" in
    '') [ "$wan_ok" = true ] ;;
    socks5://127.0.0.1:11808) [ "$app_ok" = true ] ;;
    *) return 1 ;;
  esac
}
for answer in nx sink; do
  (cmd_auto_tick)
  auto_json | grep -q '"wan":"unknown","dns":"unavailable","vpn":"operational","application_https":"unknown"'
  read_auto_state primary
  [ "$fail_count" = 0 ] && [ ! -e "$TMP_ROOT/switches" ]
done
answer=valid wan_ok=true app_ok=false
(cmd_auto_tick)
auto_json | grep -q '"wan":"operational","dns":"operational","vpn":"operational","application_https":"unavailable"'
wan_ok=false app_ok=true
(cmd_auto_tick)
auto_json | grep -q '"wan":"unavailable","dns":"operational","vpn":"operational","application_https":"operational"'
echo backup > "$SELECTED_FILE"
auto_json | grep -q '"path":null'
echo primary > "$SELECTED_FILE"
echo '1 primary operational operational operational operational' > "$RUNTIME_DIR/path-state"
auto_json | grep -q '"path":null'
printf 'invalid-option\n' > "$AUTO_HEALTH_POLICY.dns"
auto_json | grep -q '"path":null'
rm -f "$AUTO_HEALTH_POLICY.dns"
printf '%s\n' 'Local DNS, WAN, remote SOCKS and local-resolution HTTPS are separate. No DNS-only switch.'

# A transient failure clears hysteresis in the same scheduled invocation.
primary_healthy=false
recovers_on_confirmation=true
(cmd_auto_tick)
read_auto_state primary
[ "$fail_count" = 0 ]
[ ! -e "$TMP_ROOT/switches" ]
[ "$(wc -l < "$TMP_ROOT/confirmations" | tr -d ' ')" = 1 ]

# Three strikes require two independently spaced confirmations in one tick.
recovers_on_confirmation=false
backup_healthy=false
sed 's/AUTO_FAILURE_LIMIT=2/AUTO_FAILURE_LIMIT=3/' "$AUTO_CONFIG" > "$TMP_ROOT/auto-config"
mv "$TMP_ROOT/auto-config" "$AUTO_CONFIG"
(cmd_auto_tick)
[ "$(cat "$SELECTED_FILE")" = primary ]
[ ! -e "$TMP_ROOT/switches" ]
read_auto_state primary
[ "$fail_count" = 3 ]
[ "$(wc -l < "$TMP_ROOT/confirmations" | tr -d ' ')" = 3 ]
[ "$(wc -l < "$TMP_ROOT/gaps" | tr -d ' ')" = 3 ]

# Refreshed bytes cannot silently enter the allowlisted pool.
cp "$PROFILE_DIR/backup.conf" "$TMP_ROOT/backup.orig"
printf 'changed\n' >> "$PROFILE_DIR/backup.conf"
backup_healthy=true
(cmd_auto_tick)
[ "$(cat "$SELECTED_FILE")" = primary ]
cp "$TMP_ROOT/backup.orig" "$PROFILE_DIR/backup.conf"
(cmd_auto_tick)
[ "$(cat "$SELECTED_FILE")" = backup ]
[ "$(cat "$TMP_ROOT/switches")" = backup ]
[ -s "$AUTO_LAST_SWITCH" ]

# Cooldown still holds during a fresh fault with a valid reserve.
primary_healthy=true
backup_healthy=false
(cmd_auto_tick)
[ "$(cat "$SELECTED_FILE")" = backup ]
[ "$(wc -l < "$TMP_ROOT/confirmations" | tr -d ' ')" = 3 ]

# A healthy path stays selected. A lone endpoint outage uses the other origin.
backup_healthy=true
for tick in 1 2; do (cmd_auto_tick); done
[ "$(wc -l < "$TMP_ROOT/switches" | tr -d ' ')" = 1 ]
( health_response() { case "$HEALTH_URL" in https://other.example/*) return 0;; *) return 1;; esac; }
  unset -f active_profile_health
  . "$ROOT/luci-vpn-ui/files/usr/sbin/vpn-ui"
  health_response() { case "$HEALTH_URL" in https://other.example/*) return 0;; *) return 1;; esac; }
  active_profile_health 4
  confirm_active_profile_health )
printf '%s\n' 'Verified payload, independent health fallback, bounded failover and hash-bound reserve'
