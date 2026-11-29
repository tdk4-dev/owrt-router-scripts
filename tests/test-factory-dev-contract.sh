#!/bin/sh
set -eu
umask 077
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
TMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/premier-factory-contract.XXXXXX")"
trap 'rm -rf "$TMP_ROOT"' EXIT INT TERM
USIGN_BIN="${USIGN_BIN:-$(command -v usign)}"
export USIGN_BIN
export ROUTER_UI_SIGNING_KEY="$TMP_ROOT/test.sec"
export ROUTER_UI_SIGNING_KEY_ID=fixture
export ROUTER_UI_TRUST_ROOT="$TMP_ROOT"
export ROUTER_UI_TRUSTED_KEYS_FILE="$TMP_ROOT/trust.json"
export FACTORY_RELEASE_PUBLISHED_AT=2026-01-01T00:00:00Z
export RELEASE_DIR="$TMP_ROOT/staged"
mkdir "$RELEASE_DIR"
"$USIGN_BIN" -G -p "$TMP_ROOT/test.pub" -s "$TMP_ROOT/test.sec"
chmod 600 "$TMP_ROOT/test.sec"
fingerprint="$("$USIGN_BIN" -F -p "$TMP_ROOT/test.pub")"
jq -n --arg fingerprint "$fingerprint" \
  '{schema_version:1,active_key_id:"fixture",keys:[{key_id:"fixture",fingerprint:$fingerprint,
    status:"active",creation_date:"2026-01-01",public_key_path:"test.pub"}]}' > "$ROUTER_UI_TRUSTED_KEYS_FILE"

packages="$(
  for name in premier-router-core luci-app-premier-router premier-router-setup; do
    file="$name.ipk"
    printf '%s\n' "$name fixture" > "$RELEASE_DIR/$file"
    digest="$(sha256sum "$RELEASE_DIR/$file" | awk '{print $1}')"
    jq -n --arg name "$name" --arg filename "$file" --arg sha256 "$digest" \
      '{name:$name,filename:$filename,sha256:$sha256,version:"0.8.0~dev2-1"}'
  done | jq -s .
)"
printf '%s\n' 'mock x86 image' > "$RELEASE_DIR/image.tar.gz"
digest="$(sha256sum "$RELEASE_DIR/image.tar.gz" | awk '{print $1}')"
stage="$ROOT/scripts/stage-factory-schema2-contract.sh"
manifest="$RELEASE_DIR/router-release-manifest.json"
jq -n --arg source "$(git -C "$ROOT" rev-parse HEAD)" --arg fingerprint "$fingerprint" \
  --arg digest "$digest" --argjson packages "$packages" '{
  app_version:"0.8.0-dev2",package_version:"0.8.0~dev2-1",channel:"candidate",source_commit:$source,
  source_dirty:false,signing_key_id:"fixture",signing_key_fingerprint:$fingerprint,packages:$packages,
  images:[{target:"x86/64",profile:"generic",filename:"image.tar.gz",sha256:$digest}]
}' > "$manifest"
"$USIGN_BIN" -S -s "$ROUTER_UI_SIGNING_KEY" -m "$manifest" -x "$manifest.sig"

if FACTORY_PRODUCT_VERSION=0.8.0-dev2 FACTORY_SEMVER=0.8.0-dev.3 sh "$stage" >"$TMP_ROOT/rejected" 2>&1; then
  exit 1
fi
grep -Fq 'explicitly match' "$TMP_ROOT/rejected"
if FACTORY_PRODUCT_VERSION=0.8.0-dev1 FACTORY_SEMVER=0.8.0-dev.1 sh "$stage" >"$TMP_ROOT/rejected" 2>&1; then
  exit 1
fi
grep -Fq 'archived defect-reproduction' "$TMP_ROOT/rejected"

FACTORY_PRODUCT_VERSION=0.8.0-dev2 FACTORY_SEMVER=0.8.0-dev.2 sh "$stage"
contract="$RELEASE_DIR/factory-release-contract.json"
"$USIGN_BIN" -q -V -p "$TMP_ROOT/test.pub" -m "$contract" -x "$contract.sig"
digest="$(sha256sum "$RELEASE_DIR/image-package-manifest.json" | awk '{print $1}')"
jq -e --arg digest "$digest" '.schema_version == 2 and .prerelease == true and
  .router_version == "0.8.0-dev2" and .factory_semver == "0.8.0-dev.2" and
  .normalization == "explicit-dev-v1" and .artifacts[0].image_package_manifest_digest == $digest' \
  "$contract" >/dev/null
printf '%s\n' 'Factory schema-2 explicitly pairs dev versions and signs the image package digest'
