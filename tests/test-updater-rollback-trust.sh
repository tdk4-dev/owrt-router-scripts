#!/bin/sh
set -eu
umask 077

repo="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
work="$(mktemp -d "${TMPDIR:-/tmp}/router-rollback-trust.XXXXXX")"
trap 'rm -rf "$work"' EXIT INT TERM
export PREMIER_ROUTER_HOST_TEST=1 VPN_UI_UPDATE_SOURCE_ONLY=1
export PR_USIGN_BIN="${TEST_USIGN_BIN:-usign}"
export VPN_UI_ROOT_PREFIX="$work/root"
export VPN_UI_UPDATE_LIB="$repo/luci-vpn-ui/files/usr/libexec/premier-router/update-lib.sh"
. "$repo/luci-vpn-ui/files/usr/sbin/vpn-ui-update"

TXN_DIR="$PERSIST_ROOT/20261206T000000Z-0123456789abcdef"
mkdir -p "$TXN_DIR/rollback" "$(dirname "$PUBLIC_KEY")"
"$PR_USIGN_BIN" -G -s "$work/source.sec" -p "$PUBLIC_KEY" -c source
"$PR_USIGN_BIN" -G -s "$work/other.sec" -p "$work/other.pub" -c other
printf 'trusted-source\n' > "$KEY_ID_FILE"
manifest="$TXN_DIR/rollback/source-manifest.json"
fingerprint="$("$PR_USIGN_BIN" -F -p "$PUBLIC_KEY")"
jq -n --arg fingerprint "$fingerprint" \
  '{signing_key_id:"trusted-source", signing_key_fingerprint:$fingerprint}' > "$manifest"
"$PR_USIGN_BIN" -S -s "$work/source.sec" -m "$manifest"
verify_update_manifest "$manifest" "$manifest.sig" recovery
snapshot_source_rollback_key "$manifest" "$manifest.sig"

# Simulate opkg removing the core and its release keys.
rm -f "$PUBLIC_KEY" "$KEY_ID_FILE"
verify_transaction_source_manifest "$manifest" "$manifest.sig"

expect_verification_failure() {
  if verify_transaction_source_manifest "$manifest" "$manifest.sig"; then
    printf 'tampered rollback trust was unexpectedly accepted\n' >&2
    exit 1
  fi
}
rollback_key="$TXN_DIR/rollback/source-release.pub"
cp "$rollback_key" "$work/saved.pub"
cp "$work/other.pub" "$rollback_key"
expect_verification_failure
rm "$rollback_key"
ln -s "$work/saved.pub" "$rollback_key"
expect_verification_failure
rm "$rollback_key"
cp "$work/saved.pub" "$rollback_key"
printf '\n' >> "$manifest"
expect_verification_failure

J_TRANSACTION_ID="${TXN_DIR##*/}"
printf '%s\n' "$J_TRANSACTION_ID" > "$ACTIVE_FILE"
rollback_boot_script | sed "s#^base=.*#base=$PERSIST_ROOT#" > "$work/boot-hook"
mkdir "$work/bin"
cat > "$work/bin/jsonfilter" <<'EOF'
#!/bin/sh
[ "$1:$3:$4" = '-i:-e:@.state' ] || exit 1
exec jq -er .state "$2"
EOF
cat > "$TXN_DIR/rollback.sh" <<'EOF'
#!/bin/sh
printf '%s\n' called > "${TEST_RECOVERY_RECEIPT:?}"
EOF
chmod 700 "$work/bin/jsonfilter"
export PATH="$work/bin:$PATH" TEST_RECOVERY_RECEIPT="$work/receipt"
printf '{"state":"snapshot_ready"}\n' > "$TXN_DIR/state.json"
sh "$work/boot-hook" boot
[ ! -e "$TEST_RECOVERY_RECEIPT" ]
printf '{"state":"applying"}\n' > "$TXN_DIR/state.json"
sh "$work/boot-hook" boot
[ "$(cat "$TEST_RECOVERY_RECEIPT")" = called ]
printf '%s\n' 'Rollback retains independent trust and boot recovery and rejects tampering'
