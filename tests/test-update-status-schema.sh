#!/bin/sh
set -eu
umask 077
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
TMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/premier-status-test.XXXXXX")"
trap 'rm -rf "$TMP_ROOT"' EXIT INT TERM
export PREMIER_ROUTER_HOST_TEST=1 VPN_UI_UPDATE_SOURCE_ONLY=1 VPN_UI_ROOT_PREFIX="$TMP_ROOT"
export VPN_UI_UPDATE_LIB="$ROOT/luci-vpn-ui/files/usr/libexec/premier-router/update-lib.sh"
. "$ROOT/luci-vpn-ui/files/usr/sbin/vpn-ui-update"
mkdir -p "$(dirname "$VERSION_FILE")"
printf '0.7.11\n' > "$VERSION_FILE"

assert_status() {
  status_json > "$TMP_ROOT/status.json"
  jq -e --slurpfile contract "$ROOT/release/update-status.schema.json" '
    def conforms($schema):
      if $schema | has("const") then . == $schema.const
      elif ($schema.type == "object") then
        . as $value |
        (type == "object") and (keys == ($schema.required | sort)) and
        all($schema.properties | to_entries[]; . as $property |
          $value[$property.key] | conforms($property.value))
      else (type == $schema.type) and
        (if $schema.enum then . as $value | $schema.enum | index($value) != null else true end)
      end;
    conforms($contract[0])
  ' "$TMP_ROOT/status.json" >/dev/null
  jq -e --arg state "$1" --arg latest "$2" \
    '.release_state == $state and .latest == $latest' "$TMP_ROOT/status.json" >/dev/null
}

assert_status unchecked 0.7.11
jq -e '.job.stage == "idle" and .available == false and .checked_at == ""' "$TMP_ROOT/status.json" >/dev/null
for row in 'offline 0.7.11 offline' 'incompatible 0.8.0 incompatible' 'ahead 0.7.10 ahead' \
  'verified 0.7.11 current' 'verified 0.7.12 available'; do
  set -- $row
  write_discovery_status "$1" "$2"
  assert_status "$3" "$2"
done
jq -e '.available and .compatible_release and (.current_ahead | not)' "$TMP_ROOT/status.json" >/dev/null
# Exercise production reservation math while isolating filesystem and asset
# fixtures. Each exact one-byte boundary gets a distinct failure class.
derive_candidate_owned_paths() { :; }
candidate_extraction_bytes() { printf 0; }
TXN_DIR="$TMP_ROOT/transaction"
J_SOURCE_TYPE=ipk
mkdir -p "$TXN_DIR" "$TMP_ROOT/assets" "$(dirname "$TEST_MARKER")"
: > "$TEST_MARKER"
VPN_UI_TEST_PERSISTENT_FREE_BYTES=99999999
VPN_UI_TEST_TMP_FREE_BYTES=99999999
space_preflight "$TMP_ROOT/assets" "$TMP_ROOT/manifest"
persistent="$(jq -er .persistent_required_bytes "$TXN_DIR/reservation.json")"
temporary="$(jq -er .temporary_required_bytes "$TXN_DIR/reservation.json")"
[ "$persistent" -ge 1680384 ] && [ "$temporary" -ge 1131520 ]
VPN_UI_TEST_PERSISTENT_FREE_BYTES="$persistent"
VPN_UI_TEST_TMP_FREE_BYTES="$temporary"
space_preflight "$TMP_ROOT/assets" "$TMP_ROOT/manifest"
VPN_UI_TEST_PERSISTENT_FREE_BYTES="$((persistent - 1))"
if space_preflight "$TMP_ROOT/assets" "$TMP_ROOT/manifest"; then exit 1; fi
[ "$SPACE_FAILURE_CLASS" = insufficient_persistent ]
VPN_UI_TEST_PERSISTENT_FREE_BYTES="$persistent"
VPN_UI_TEST_TMP_FREE_BYTES="$((temporary - 1))"
if space_preflight "$TMP_ROOT/assets" "$TMP_ROOT/manifest"; then exit 1; fi
[ "$SPACE_FAILURE_CLASS" = insufficient_tmp ]
printf '%s\n' 'Versioned updater status and separate persistent / tmp reservation boundaries passed'
