#!/bin/sh
set -eu
umask 077

repo="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
work="$(mktemp -d "${TMPDIR:-/tmp}/router-updater-dependency.XXXXXX")"
trap 'rm -rf "$work"' EXIT INT TERM
export PREMIER_ROUTER_HOST_TEST=1 VPN_UI_UPDATE_SOURCE_ONLY=1
export VPN_UI_ROOT_PREFIX="$work/root"
export VPN_UI_OPKG_BIN="$work/opkg"
export VPN_UI_UPDATE_LIB="$repo/luci-vpn-ui/files/usr/libexec/premier-router/update-lib.sh"
export PR_OPENWRT_RELEASE_FILE="$VPN_UI_ROOT_PREFIX/etc/openwrt_release"
. "$repo/luci-vpn-ui/files/usr/sbin/vpn-ui-update"

TXN_DIR="$PERSIST_ROOT/20261206T000000Z-0123456789abcdef"
mkdir -p "$TXN_DIR" "$ROOT_PREFIX/etc" "$ROOT_PREFIX/usr/bin" "$work/control"
printf 'amd64 Xray fixture\n' > "$work/amd64"
printf 'arm64 Xray fixture\n' > "$work/arm64"
{
  printf 'required_xray_version=26.11.9-r1\n'
  printf 'required_xray_amd64=%s\n' "$(pr_sha256 "$work/amd64")"
  printf 'required_xray_arm64=%s\n' "$(pr_sha256 "$work/arm64")"
} > "$work/control/preinst"
tar -czf "$work/control.tar.gz" -C "$work/control" ./preinst
tar -czf "$work/core.ipk" -C "$work" ./control.tar.gz
J_TARGET_APP_VERSION=0.7.12
J_SOURCE_APP_VERSION=0.7.11
J_TARGET_MANIFEST_HASH="$(pr_sha256 "$work/core.ipk")"
printf '%s\n' "$J_TARGET_MANIFEST_HASH" > "$PERSIST_ROOT/legacy-vpn-ui-prepared"
cat > "$OPKG_BIN" <<'EOF'
#!/bin/sh
[ "$1:$2" = status:xray-core ] || exit 99
printf 'Package: xray-core\nVersion: %s\nStatus: %s\n' \
  "${TEST_XRAY_VERSION:?}" "${TEST_XRAY_STATUS:?}"
EOF
chmod 700 "$OPKG_BIN"
export TEST_XRAY_VERSION=26.11.9-r1 TEST_XRAY_STATUS='install ok installed'

expect_failure() {
  if package_xray_preflight "$work/core.ipk"; then
    printf 'unexpected Xray preflight success\n' >&2
    exit 1
  fi
}

for hardware in x86/64:amd64 mediatek/filogic:arm64; do
  printf "DISTRIB_TARGET='%s'\n" "${hardware%:*}" > "$PR_OPENWRT_RELEASE_FILE"
  cp "$work/${hardware#*:}" "$ROOT_PREFIX/usr/bin/xray"
  package_xray_preflight "$work/core.ipk"
  TEST_XRAY_VERSION=25.1.30-r1
  expect_failure
  TEST_XRAY_VERSION=26.11.9-r1
  TEST_XRAY_STATUS='install ok unpacked'
  expect_failure
  TEST_XRAY_STATUS='install ok installed'
  printf 'same-version rebuilt executable\n' >> "$ROOT_PREFIX/usr/bin/xray"
  expect_failure
  cp "$work/${hardware#*:}" "$ROOT_PREFIX/usr/bin/xray"
  printf '%064d\n' 0 > "$PERSIST_ROOT/legacy-vpn-ui-prepared"
  expect_failure
  printf '%s\n' "$J_TARGET_MANIFEST_HASH" > "$PERSIST_ROOT/legacy-vpn-ui-prepared"
done
printf '%s\n' 'Xray version, architecture, exact executable and transition receipt preflight passed'
