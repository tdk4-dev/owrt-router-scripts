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

# Make the entry point run its normal minute-tick decision logic. This model
# keeps TCP open on both profiles and makes only the selected data path hang.
update_mutation_status() { UPDATE_MUTATIONS_ALLOWED=true; }
adoption_state_load() { return 1; }
discover_active_xray_config() { ACTIVE_XRAY_CONFIG="$NATIVE_XRAY_CONFIG"; }
init_state() { :; }
runtime_memory_maintenance() { :; }
tcp_probe_ms() { printf '25 ms\n'; }
load_profile_file() { P_HOST=shared-first-hop.test; P_PORT=443; profile="${1##*/}"; }
with_profile_health_proxy() { [ "$profile" = 'backup.conf' ] && [ "$backup_healthy" = true ]; }
render_and_apply() {
  printf '%s\n' "$1" >> "$TMP_ROOT/switches"
  printf '%s\n' "$1" > "$SELECTED_FILE"
}
printf '%s\n' primary backup > "$AUTO_POOL_FILE"
: > "$PROFILE_DIR/primary.conf"
: > "$PROFILE_DIR/backup.conf"
printf '%s\n' primary > "$SELECTED_FILE"
cat > "$AUTO_CONFIG" <<'CONF'
AUTO_FAILOVER=1
AUTO_PERIODIC=0
AUTO_FAILURE_LIMIT=3
CONF

backup_healthy=false
for tick in 1 2 3; do (cmd_auto_tick); done
[ "$(cat "$SELECTED_FILE")" = primary ]
[ ! -e "$TMP_ROOT/switches" ]
read_auto_state
[ "$fail_count" = 3 ]
backup_healthy=true
(cmd_auto_tick)
[ "$(cat "$SELECTED_FILE")" = backup ]
[ "$(cat "$TMP_ROOT/switches")" = backup ]
for tick in 1 2 3 4; do (cmd_auto_tick); done
[ "$(wc -l < "$TMP_ROOT/switches" | tr -d ' ')" = 1 ]
read_auto_state
[ "$fail_count" = 0 ]
[ ! -e "$PING_DIR/primary" ] && [ ! -e "$PING_DIR/backup" ]

printf '%s\n' 'Failover requires a complete pinned HTTPS response and a proven reserve'
