#!/bin/sh
set -eu

ROOT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
SETUP_CGI="$ROOT_DIR/image-overlay/www/cgi-bin/firstboot-setup"
ACL="$ROOT_DIR/luci-vpn-ui/files/usr/share/rpcd/acl.d/luci-app-vpn-ui.json"
READONLY="$ROOT_DIR/luci-vpn-ui/files/usr/sbin/vpn-ui-readonly"
HELPER="$ROOT_DIR/luci-vpn-ui/files/usr/sbin/vpn-ui"
UPDATER="$ROOT_DIR/luci-vpn-ui/files/usr/sbin/vpn-ui-update"
VPN_VIEW="$ROOT_DIR/luci-vpn-ui/files/www/luci-static/resources/view/network/vpn.js"
TAILSCALE_VIEW="$ROOT_DIR/luci-vpn-ui/files/www/luci-static/resources/view/network/tailscale.js"
UPDATE_VIEW="$ROOT_DIR/luci-vpn-ui/files/www/luci-static/resources/view/system/update.js"
STATUS_INCLUDE="$ROOT_DIR/luci-vpn-ui/files/www/luci-static/resources/view/status/include/35_vpn.js"
TMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/vpn-ui-security-test.XXXXXX")"
trap 'rm -rf "$TMP_ROOT"' EXIT INT TERM

jq -e '
  .["luci-app-vpn-ui"] as $acl |
  ($acl.read.file["/usr/sbin/vpn-ui-readonly"] == ["exec"]) and
  (($acl.read.file | has("/usr/sbin/vpn-ui")) | not) and
  ($acl.write.file["/usr/sbin/vpn-ui"] == ["exec"]) and
  (($acl.read.ubus | has("premier-router-tailscale")) | not) and
  ($acl.write.ubus["premier-router-tailscale"] == ["enroll"])
' "$ACL" >/dev/null

cp "$READONLY" "$TMP_ROOT/vpn-ui-readonly"
cat > "$TMP_ROOT/vpn-ui" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >> "$TMP_ROOT/invocations"
printf '{"ok":true,"command":"%s"}\n' "\$1"
EOF
chmod 755 "$TMP_ROOT/vpn-ui"
sed -i.bak "s|HELPER=\"/usr/sbin/vpn-ui\"|HELPER=\"$TMP_ROOT/vpn-ui\"|" \
  "$TMP_ROOT/vpn-ui-readonly"
rm -f "$TMP_ROOT/vpn-ui-readonly.bak"

for command in status vpn-summary tailscale-status update-status adoption-preview; do
  sh "$TMP_ROOT/vpn-ui-readonly" "$command" |
    grep -Fq '"ok":true'
done
sh "$TMP_ROOT/vpn-ui-readonly" tailscale-ping 100.64.0.1 |
  grep -Fq '"ok":true'
sh "$TMP_ROOT/vpn-ui-readonly" update-job-status \
  aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa check |
  grep -Fq '"ok":true'
[ "$(wc -l < "$TMP_ROOT/invocations" | tr -d ' ')" = 7 ]

before="$(wc -l < "$TMP_ROOT/invocations" | tr -d ' ')"
sh "$TMP_ROOT/vpn-ui-readonly" update-job-status malformed check | grep -Fq '"ok":false'
after="$(wc -l < "$TMP_ROOT/invocations" | tr -d ' ')"
[ "$before" = "$after" ]

for command in init refresh-pings add select delete adoption-confirm overlay-recover apply-rules check device device-bypass-sync xray \
  subscription-add subscription-sync subscription-delete subscription-preview \
  validate-vless auto-config auto-tick test-domain tailscale-up tailscale-enroll tailscale-logout \
  tailscale-restart tailscale-stop update-check-start update-apply-start update-auto
do
  before="$(wc -l < "$TMP_ROOT/invocations" | tr -d ' ')"
  sh "$TMP_ROOT/vpn-ui-readonly" "$command" injected |
    grep -Fq '"ok":false'
  after="$(wc -l < "$TMP_ROOT/invocations" | tr -d ' ')"
  [ "$before" = "$after" ]
done

grep -Fq 'adoption-confirm' "$HELPER"
grep -Fq 'adoption-preview' "$HELPER"
grep -Fq 'profile changes are disabled in adopted-overlay mode' "$HELPER"
sed -n '/^cmd_xray()/,/^}/p' "$HELPER" | grep -Fq 'require_managed_ownership'
sed -n '/^cmd_device()/,/^}/p' "$HELPER" | grep -Fq 'require_managed_ownership'
! sed -n '/^cmd_check()/,/^}/p' "$HELPER" | grep -Fq 'init_state'
sed -n '/^cmd_auto_tick()/,/^}/p' "$HELPER" | grep -Fq 'update_mutation_status && [ "$UPDATE_MUTATIONS_ALLOWED" = true ] || return 0'
sed -n '/^cmd_auto_tick()/,/^}/p' "$HELPER" | grep -Fq 'require_adopted_ownership'
sed -n '/^cmd_auto_tick()/,/^}/p' "$HELPER" | grep -Fq 'auto_switch "$selected" "$best_id"'
sed -n '/^auto_switch()/,/^}/p' "$HELPER" | grep -Fq 'apply_adopted_rules "$DOMAINS_FILE" "$IPS_FILE" "$to"'
sed -n '/^auto_switch()/,/^}/p' "$HELPER" | grep -Fq 'apply_adopted_rules "$DOMAINS_FILE" "$IPS_FILE" "$from"'
sed -n '/^case "${1:-status}" in/,/^[[:space:]]*status)/p' "$HELPER" |
  grep -Fq 'require_native_ownership'
grep -Fq "'disabled': (isReadonlyView || mutationDisabled) ? true : null" "$VPN_VIEW"
grep -Fq "'disabled': (isReadonlyView || !tailscale.running) ? true : null" "$TAILSCALE_VIEW"
grep -Fq "'disabled': (isReadonlyView || !tailscale.connected) ? true : null" "$TAILSCALE_VIEW"
if grep -Eh "'disabled':.*(\|\||rulesDisabled|deviceMutationDisabled|profileMutationDisabled)" \
  "$VPN_VIEW" "$TAILSCALE_VIEW" "$UPDATE_VIEW" |
  grep -Ev '\? true : null|\|\| null'; then
  printf 'reachable HTML boolean attribute can serialize a false disabled value\n' >&2
  exit 1
fi
! grep -Fq '"protocol": ["bittorrent"]' "$HELPER"
! grep -Fq '"port": "8080"' "$HELPER"

grep -Fq "var readonlyHelper = '/usr/sbin/vpn-ui-readonly';" "$VPN_VIEW"
grep -Fq "var readonlyHelper = '/usr/sbin/vpn-ui-readonly';" "$TAILSCALE_VIEW"
grep -Fq "var readonlyHelper = '/usr/sbin/vpn-ui-readonly';" "$UPDATE_VIEW"
grep -Fq "var helper = '/usr/sbin/vpn-ui-readonly';" "$STATUS_INCLUDE"
grep -Fq 'if (!isReadonlyView && !data.checked_at' "$UPDATE_VIEW"
sed -n '/^status_json()/,/^}/p' "$HELPER" | grep -Fq 'read_state'
! sed -n '/^status_json()/,/^}/p' "$HELPER" | grep -Fq 'init_state'
sed -n '/^vpn_summary_json()/,/^}/p' "$HELPER" | grep -Fq 'read_state'
! sed -n '/^vpn_summary_json()/,/^}/p' "$HELPER" | grep -Fq 'init_state'
! sed -n '/^dhcp_devices_json()/,/^}/p' "$HELPER" | grep -Fq 'ensure_device_bypass_nft'
sed -n '/^status_json()/,/^}/p' "$UPDATER" | grep -Fq 'load_config_readonly'
! sed -n '/^status_json()/,/^}/p' "$UPDATER" |
  grep -Eq '^[[:space:]]*load_config[[:space:]]*$'

cp "$SETUP_CGI" "$TMP_ROOT/firstboot-setup"
mkdir -p "$TMP_ROOT/state"
touch "$TMP_ROOT/state/complete"
sed -i.bak \
  -e "s|STATE_DIR=\"/etc/firstboot-wizard\"|STATE_DIR=\"$TMP_ROOT/state\"|" \
  -e "s|PAYLOAD=\"/tmp/firstboot-setup\\.\\$\\$\\.json\"|PAYLOAD=\"$TMP_ROOT/payload.json\"|" \
  -e "s|FILTERS_FILE=\"/tmp/firstboot-adguard-filters\\.\\$\\$\"|FILTERS_FILE=\"$TMP_ROOT/filters\"|" \
  -e 's|^  configure_account |  : > "$STATE_DIR/MUTATION_REACHED"; configure_account |' \
  "$TMP_ROOT/firstboot-setup"
rm -f "$TMP_ROOT/firstboot-setup.bak"

QUERY_STRING='action=apply' CONTENT_LENGTH=0 sh "$TMP_ROOT/firstboot-setup" \
  > "$TMP_ROOT/completed-response"
grep -Fq '"ok":false' "$TMP_ROOT/completed-response"
grep -Fq 'Initial setup is already complete' "$TMP_ROOT/completed-response"
[ ! -e "$TMP_ROOT/state/MUTATION_REACHED" ]
[ ! -e "$TMP_ROOT/state/apply.lock" ]

rm -f "$TMP_ROOT/state/complete"
mkdir "$TMP_ROOT/state/apply.lock"
QUERY_STRING='action=apply' CONTENT_LENGTH=0 sh "$TMP_ROOT/firstboot-setup" \
  > "$TMP_ROOT/concurrent-response"
grep -Fq '"ok":false' "$TMP_ROOT/concurrent-response"
grep -Fq 'another setup request is in progress' "$TMP_ROOT/concurrent-response"
[ ! -e "$TMP_ROOT/state/MUTATION_REACHED" ]

# Ordinary invalid identifiers and invalid failover state must leave the store alone.
(
  export VPN_UI_SOURCE_ONLY=1 VPN_UI_AUTO_STATE="$TMP_ROOT/auto.state"
  . "$HELPER"
  valid_config_id 'custom-profile_2'
  valid_config_id '0123456789abcdef'
  ! valid_config_id 'invalid profile'
  ! valid_config_id 'nested/file'
  # Failover strikes are volatile and scoped to the current profile.
  selected=0123456789abcdef
  for bad in 'not a saved state' '3 1234567890' "$selected 4" "$selected 2 extra"; do
    printf '%s\n' "$bad" > "$AUTO_STATE"
    read_auto_state "$selected"
    [ "$fail_count" = 0 ]
  done
  write_auto_state "$selected" 3
  read_auto_state "$selected"
  [ "$fail_count" = 3 ]
  read_auto_state fedcba9876543210
  [ "$fail_count" = 0 ]

  # A status lookup failure or denied update must stop before any mutation.
  load_auto_config() { AUTO_FAILOVER=1; AUTO_PERIODIC=0; }
  load_health_policy() { return 0; }
  adoption_state_load() { exit 97; }
  init_state() { exit 98; }
  auto_switch() { exit 99; }
  update_mutation_status() { UPDATE_MUTATIONS_ALLOWED=true; return 1; }
  cmd_auto_tick
  update_mutation_status() { UPDATE_MUTATIONS_ALLOWED=false; return 0; }
  cmd_auto_tick
  read_auto_state "$selected"
  [ "$fail_count" = 3 ]
)

printf 'Router UI 0.7.11 setup, runtime-state and read-only ACL security checks passed\n'
