#!/bin/sh
set -eu
umask 077

repo="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
work="$(mktemp -d "${TMPDIR:-/tmp}/rd23-compact-storage.XXXXXX")"
trap 'rm -rf "$work"' EXIT
trap 'exit 1' HUP INT TERM
export PREMIER_ROUTER_HOST_TEST=1 VPN_UI_UPDATE_SOURCE_ONLY=1
export VPN_UI_ROOT_PREFIX="$work/root"
export VPN_UI_UPDATE_LIB="$repo/luci-vpn-ui/files/usr/libexec/premier-router/update-lib.sh"
. "$repo/luci-vpn-ui/files/usr/sbin/vpn-ui-update"
. "$repo/scripts/managed-migration.sh"

J_INVOCATION=managed
J_SOURCE_TYPE=ipk
TXN_DIR="$PERSIST_ROOT/20261207T000000Z-0123456789abcdef"
MANAGED_TMP="$work/volatile"
mkdir -p "$ROOT_PREFIX/usr/bin" "$ROOT_PREFIX/usr/lib/opkg/info" "$ROOT_PREFIX/etc/config" \
  "$TXN_DIR/rollback" "$TXN_DIR/downloads" "$MANAGED_TMP" "$work/signed/usr/bin"
: > "$TXN_DIR/compact-ubifs"
printf 'owner policy\n' > "$ROOT_PREFIX/etc/config/network"
printf 'exact source opkg status\n' > "$ROOT_PREFIX/usr/lib/opkg/status"
head -c 27610072 /dev/zero > "$ROOT_PREFIX/usr/bin/xray"
chmod 755 "$ROOT_PREFIX/usr/bin/xray"
printf 'source\n' >> "$ROOT_PREFIX/usr/bin/xray"
source_sha="$(pr_sha256 "$ROOT_PREFIX/usr/bin/xray")"

# Fixture input uses the measured ARM64 executable size and measured allocation
# of the verified bytes on stock UBIFS. The host need not implement UBIFS.
target_size=32964732
head -c "$target_size" /dev/zero > "$work/signed/usr/bin/xray"
target_sha="$(pr_sha256 "$work/signed/usr/bin/xray")"
tar -czf "$work/data.tar.gz" -C "$work/signed" ./usr/bin/xray
tar -czf "$work/candidate.ipk" -C "$work" ./data.tar.gz
jq -n --arg sha "$target_sha" --argjson size "$target_size" \
  '{packages:{"aarch64_cortex-a53":{upgrade:{binary_sha256:$sha,binary_size:$size}}}}' \
  > "$TXN_DIR/downloads/xray-dependency.json"
: > "$TXN_DIR/rollback/source-known-good-path"
: > "$TXN_DIR/rollback/source-manifest.json"
tar -czf "$TXN_DIR/openwrt-configuration-recovery.tar.gz" -C "$ROOT_PREFIX" etc/config
candidate_extraction_bytes() { printf '671744\n'; }
sync() { :; }
stock_free_bytes=$((32 * 1024 * 1024))
target_allocated=$((14664 * 1024))
filesystem_free_bytes() {
  local size=0
  if [ -f "$TXN_DIR/.xray-flash-probe" ]; then
    size="$(pr_size "$TXN_DIR/.xray-flash-probe")"
  fi
  printf '%s\n' "$((stock_free_bytes - size * target_allocated / target_size))"
}

# Exercise the native writer on a deliberately non-seekable stream with
# section boundaries that do not coincide with 1 MiB blocks.
{
  dd if=/dev/zero bs=513 count=2051 2>/dev/null
  printf 'unaligned end marker\n'
} > "$work/irregular-stream"
{
  dd if="$work/irregular-stream" bs=513 count=2003 2>/dev/null
  dd if="$work/irregular-stream" bs=513 skip=2003 2>/dev/null
} | managed_flash_write "$work/irregular-copy" 8388608
cmp "$work/irregular-stream" "$work/irregular-copy"

snapshot_protected_state
[ "$ROOT_PREFIX/usr/bin/xray" -ef "$TXN_DIR/rollback/xray-original" ]
[ "$(pr_size "$TXN_DIR/rollback/protected-state.tar.gz")" -lt 1048576 ]
if tar -tzf "$TXN_DIR/rollback/protected-state.tar.gz" | grep -Fxq usr/bin/xray; then
  printf 'Original executable was copied unnecessarily into the archive\n' >&2
  exit 1
fi
managed_compact_xray_proof "$work/candidate.ipk" "$work/manifest" "$TXN_DIR/downloads"
jq -e --argjson expected "$target_allocated" \
  '.mode == "compact-ubifs" and .probe_allocated_bytes == $expected and
   .free_at_probe_peak_bytes > .working_floor_bytes' "$TXN_DIR/reservation.json" >/dev/null
[ ! -e "$TXN_DIR/.xray-flash-probe" ]
[ ! -e "$TXN_DIR/downloads/candidate.ipk" ]

managed_compact_xray_room "$work/candidate.ipk" before
managed_compact_xray_room "$work/candidate.ipk" after
cp "$work/candidate.ipk" "$work/mismatched.ipk"
printf 'tampering' >> "$work/mismatched.ipk"
if managed_compact_xray_room "$work/mismatched.ipk" before; then
  printf 'An allocation receipt may authorize only its exact signed IPK\n' >&2
  exit 1
fi


stock_free_bytes=$((18 * 1024 * 1024))
if managed_compact_xray_room "$work/candidate.ipk" before; then
  printf 'The immediate opkg check must reject a consumed reservation\n' >&2
  exit 1
fi
if managed_compact_xray_proof "$work/candidate.ipk" "$work/manifest" "$TXN_DIR/downloads"; then
  printf 'Low flash space should refuse before mutation\n' >&2
  exit 1
fi
[ ! -e "$TXN_DIR/.xray-flash-probe" ]
[ "$(pr_sha256 "$ROOT_PREFIX/usr/bin/xray")" = "$source_sha" ]

(
  # With the candidate Xray already installed, the constrained transaction
  # needs only the native app/rollback allowance and the full 8 MiB reserve.
  printf 'required_xray_version=26.11.9-r1\nrequired_xray_arm64=%s\n' "$target_sha" > "$work/preinst"
  tar -czf "$work/control.tar.gz" -C "$work" ./preinst
  tar -czf "$work/core.ipk" -C "$work" ./control.tar.gz
  J_TARGET_APP_VERSION=0.7.13
  J_SOURCE_APP_VERSION=0.7.13
  pr_detect_target() { printf 'mediatek/filogic\n'; }
  installed_xray_status() {
    [ "$*" = 'status xray-core' ] || return 1
    printf 'Status: install user installed\nVersion: 26.11.9-r1\n'
  }
  OPKG_BIN=installed_xray_status
  if managed_compact_xray_proof "$work/candidate.ipk" "$work/manifest" "$TXN_DIR/downloads" "$work/core.ipk"; then
    printf 'A mismatched installed executable still needs a full allocation proof\n' >&2
    exit 1
  fi
  mv "$ROOT_PREFIX/usr/bin/xray" "$work/source-xray"
  trap 'mv -f "$work/source-xray" "$ROOT_PREFIX/usr/bin/xray"' EXIT
  ln "$work/signed/usr/bin/xray" "$ROOT_PREFIX/usr/bin/xray"
  managed_compact_xray_proof "$work/candidate.ipk" "$work/manifest" "$TXN_DIR/downloads" "$work/core.ipk"
  jq -e '.mode == "compact-ubifs" and .probe_allocated_bytes == 0 and
    .working_floor_bytes == (8388608 + 2 * 671744)' "$TXN_DIR/reservation.json" >/dev/null
  [ ! -e "$TXN_DIR/.xray-flash-probe" ]
  managed_xray_apply "$work/candidate.ipk" "$work/core.ipk"
  [ "$ROOT_PREFIX/usr/bin/xray" -ef "$work/signed/usr/bin/xray" ]
  if managed_compact_xray_room "$work/candidate.ipk" before; then
    printf 'A no-write reservation must never authorize forced Xray installation\n' >&2
    exit 1
  fi
  stock_free_bytes=$((8 * 1024 * 1024))
  if managed_compact_xray_proof "$work/candidate.ipk" "$work/manifest" "$TXN_DIR/downloads" "$work/core.ipk"; then
    printf 'An installed Xray does not waive the app and rollback space floor\n' >&2
    exit 1
  fi
)

stock_free_bytes=$((32 * 1024 * 1024))
sed 's/[a-f0-9]\{64\}/0000000000000000000000000000000000000000000000000000000000000000/' \
  "$TXN_DIR/downloads/xray-dependency.json" > "$work/bad-companion"
cp "$work/bad-companion" "$TXN_DIR/downloads/xray-dependency.json"
if managed_compact_xray_proof "$work/candidate.ipk" "$work/manifest" "$TXN_DIR/downloads"; then
  printf 'Unsigned binary mismatch should refuse before mutation\n' >&2
  exit 1
fi
[ ! -e "$TXN_DIR/.xray-flash-probe" ]

managed_compact_detach_xray
[ ! -e "$ROOT_PREFIX/usr/bin/xray" ]
printf 'a new opkg executable\n' > "$ROOT_PREFIX/usr/bin/xray"
printf 'changed policy\n' > "$ROOT_PREFIX/etc/config/network"
rm -rf "$MANAGED_TMP"
restore_protected_state
[ "$(pr_sha256 "$ROOT_PREFIX/usr/bin/xray")" = "$source_sha" ]
[ "$(cat "$ROOT_PREFIX/etc/config/network")" = 'owner policy' ]
managed_verify_xray_preimage

mkdir -p "$PERSIST_ROOT/earlier" "$KNOWN_GOOD/older"
printf 'earlier recovery\n' > "$PERSIST_ROOT/earlier/state.json"
printf 'older package set\n' > "$KNOWN_GOOD/older/source.ipk"
cleanup_successful_storage
[ -f "$PERSIST_ROOT/earlier/state.json" ]
[ -f "$KNOWN_GOOD/older/source.ipk" ]
[ -f "$TXN_DIR/rollback/xray-original" ]
printf 'RD23 32 MiB storage regression, low-space refusal, verified reboot-independent rollback, and retention passed.\n'
