#!/bin/sh
set -eu
umask 077

repo="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
work="$(mktemp -d "${TMPDIR:-/tmp}/router-legacy-bridge.XXXXXX")"
trap 'rm -rf "$work"' EXIT INT TERM
bridge="$work/bridge"
mkdir "$bridge" "$work/bin"
ln -s "${TEST_USIGN_BIN:-$(command -v usign)}" "$work/bin/usign"
cat > "$work/bin/jsonfilter" <<'EOF'
#!/bin/sh
[ "$1:$3" = '-i:-e' ] || exit 1
exec jq -r "${4#@} // empty" "$2"
EOF
chmod 700 "$work/bin/jsonfilter"
export PATH="$work/bin:$PATH" PREMIER_ROUTER_HOST_TEST=1
export VPN_UI_VERSION_FILE="$work/source-version"
export VPN_UI_OPENWRT_RELEASE_FILE="$work/openwrt_release"
touch "$VPN_UI_OPENWRT_RELEASE_FILE"
usign -G -s "$work/key.sec" -p "$bridge/trusted-release.pub" -c 'test bridge'
fingerprint="$(usign -F -p "$bridge/trusted-release.pub")"
sed -e 's/^TARGET_VERSION=.*/TARGET_VERSION=0.7.13/' \
  -e 's/^TARGET_PACKAGE_VERSION=.*/TARGET_PACKAGE_VERSION=0.7.13-1/' \
  -e 's/^TRUSTED_KEY_ID=.*/TRUSTED_KEY_ID=test-bridge/' \
  -e "s/^TRUSTED_KEY_FINGERPRINT=.*/TRUSTED_KEY_FINGERPRINT=$fingerprint/" \
  "$repo/luci-vpn-ui/install.sh" > "$work/install.sh"
printf '0.7.13\n' > "$work/VERSION"
printf '0.7.13-1\n' > "$work/PACKAGE_VERSION"
printf 'test-bridge\n' > "$bridge/release-key-id"
for file in vpn-ui-update update-lib.sh router-candidate-validator 0.7.9-_35_vpn.js; do
  printf '%s\n' "$file" > "$bridge/$file"
done
for package in premier-router-core luci-app-premier-router premier-router-setup; do
  printf '%s\n' "$package" > "$bridge/${package}_0.7.13-1_all.ipk"
done
asset() {
  jq -n --arg sha "$(sha256sum "$bridge/$1" | cut -d' ' -f1)" \
    --argjson size "$(wc -c < "$bridge/$1" | tr -d ' ')" '{sha256:$sha,size:$size}'
}
manifest="$bridge/router-release-manifest.json"
jq -n --arg fp "$fingerprint" \
  --argjson supervisor "$(asset vpn-ui-update)" --argjson lib "$(asset update-lib.sh)" \
  --argjson validator "$(asset router-candidate-validator)" --argjson adapter "$(asset 0.7.9-_35_vpn.js)" \
  '{schema_version:2,app_version:"0.7.13",package_version:"0.7.13-1",
    signing_key_id:"test-bridge",signing_key_fingerprint:$fp,
    transaction_supervisor:$supervisor,update_library:$lib,candidate_validator:$validator,
    compatibility:{status_0_7_9:$adapter},transitions:[
      {source_version:"0.7.9",source_protocol:1,mode:"compatibility-adapter"},
      {source_version:"0.7.10",source_protocol:1,mode:"rescue"}
    ]}' > "$manifest"
usign -S -s "$work/key.sec" -m "$manifest"
for source in 0.7.9 0.7.10; do
  printf '%s\n' "$source" > "$VPN_UI_VERSION_FILE"
  sh "$work/install.sh" --check-compatibility
done

expect_failure() {
  if sh "$work/install.sh" --check-compatibility > "$work/error" 2>&1; then
    printf 'unexpected legacy compatibility success\n' >&2
    exit 1
  fi
  grep -Fq "$1" "$work/error"
}
printf 'modified supervisor\n' >> "$bridge/vpn-ui-update"
expect_failure 'bridge file verification failed'
printf 'vpn-ui-update\n' > "$bridge/vpn-ui-update"
jq '.transitions = [{source_version:"0.7.11",source_protocol:2,mode:"package-v2"}]' \
  "$manifest" > "$work/unsupported.json"
mv "$work/unsupported.json" "$manifest"
usign -S -s "$work/key.sec" -m "$manifest"
expect_failure 'signed manifest does not authorize'
printf '\n' >> "$manifest"
expect_failure 'signature verification failed'
printf '%s\n' 'Legacy bridge requires a pinned signature, exact assets and an explicit protocol-1 transition'
