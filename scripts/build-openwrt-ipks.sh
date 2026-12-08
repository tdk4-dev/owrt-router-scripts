#!/bin/sh
set -eu
[ -z "${ROUTER_UI_TIER0_GUARD_LOG:-}" ] || { printf 'product-build:%s\n' "${0##*/}" >> "$ROUTER_UI_TIER0_GUARD_LOG"; exit 97; }

ROOT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
APP_VERSION="$(sed -n '1p' "$ROOT_DIR/luci-vpn-ui/VERSION" | tr -d '\r\n')"
PKG_VERSION="$(sed -n '1p' "$ROOT_DIR/luci-vpn-ui/PACKAGE_VERSION" | tr -d '\r\n')"
case "$APP_VERSION" in
  *-rc.*) BUILD_CHANNEL=candidate ;;
  *) BUILD_CHANNEL=stable ;;
esac
BUILD_DIR="${BUILD_DIR:-$ROOT_DIR/.package-build}"
OUT_DIR="${OUT_DIR:-$ROOT_DIR/dist/ipk}"
FEED_DIR="${FEED_DIR:-$ROOT_DIR/dist/opkg-feed}"
SOURCE_COMMIT="${SOURCE_COMMIT:-$(git -C "$ROOT_DIR" rev-parse HEAD 2>/dev/null || printf unknown)}"
SOURCE_DIRTY="${SOURCE_DIRTY:-}"
SOURCE_DATE_EPOCH="${SOURCE_DATE_EPOCH:-$(git -C "$ROOT_DIR" show -s --format=%ct "$SOURCE_COMMIT" 2>/dev/null || printf 0)}"
UPDATER_PROTOCOL=2
USIGN_BIN="${USIGN_BIN:-usign}"
STRICT_RELEASE="${STRICT_RELEASE:-0}"
ROUTER_UI_RELEASE_ROOT="$ROOT_DIR"
export ROUTER_UI_RELEASE_ROOT
. "$ROOT_DIR/scripts/release-key-lib.sh"

if [ -n "$(git -C "$ROOT_DIR" status --short 2>/dev/null)" ]; then
  ACTUAL_SOURCE_DIRTY=true
else
  ACTUAL_SOURCE_DIRTY=false
fi
if [ "$STRICT_RELEASE" = 1 ] && [ -n "$SOURCE_DIRTY" ] &&
  [ "$SOURCE_DIRTY" != "$ACTUAL_SOURCE_DIRTY" ]; then
  printf 'SOURCE_DIRTY disagrees with the checkout state\n' >&2
  exit 1
fi
SOURCE_DIRTY="${SOURCE_DIRTY:-$ACTUAL_SOURCE_DIRTY}"

need() {
  command -v "$1" >/dev/null 2>&1 || {
    printf 'Missing required command: %s\n' "$1" >&2
    exit 1
  }
}

for tool in awk env find gzip jq sed sha256sum sort tar "$USIGN_BIN"; do
  need "$tool"
done

pr_select_active_public_key || exit 1

[ -n "$APP_VERSION" ] || {
  printf 'luci-vpn-ui/VERSION is empty\n' >&2
  exit 1
}
case "$APP_VERSION:$PKG_VERSION" in
  0.7.13:0.7.13-4|0.7.13:0.7.13-5|0.7.13:0.7.13-6|0.7.13:0.7.13-7|0.7.13:0.7.13-8|0.7.13:0.7.13-9|0.7.12:0.7.12-1|0.7.12-rc.1:0.7.12~rc1-1|0.7.12-rc.2:0.7.12~rc2-1) ;;
  *)
    printf '%s' "$APP_VERSION:$PKG_VERSION" |
      grep -Eq '^0\.7\.11(-rc\.[0-9]+)?:0\.7\.11(~rc[0-9]+)?-[0-9]+$' || {
      printf 'Unsupported package build identity: %s / %s\n' "$APP_VERSION" "$PKG_VERSION" >&2
      exit 1
    }
    ;;
esac
case "$SOURCE_DIRTY" in true|false) ;; *)
  printf 'SOURCE_DIRTY must be true or false\n' >&2
  exit 1
esac
[ -s "$RELEASE_PUBLIC_KEY" ] || {
  printf 'Release verification public key is missing: %s\n' "$RELEASE_PUBLIC_KEY" >&2
  exit 1
}
printf '%s' "$RELEASE_KEY_ID" | grep -Eq '^[A-Za-z0-9._-]+$' || {
  printf 'RELEASE_KEY_ID is malformed\n' >&2
  exit 1
}
if [ "$STRICT_RELEASE" = 1 ]; then
  [ "$SOURCE_DIRTY" = false ] || {
    printf 'Strict package build refuses a dirty source tree\n' >&2
    exit 1
  }
  pr_require_committed_registry || exit 1
fi

rm -rf "$BUILD_DIR"
mkdir -p "$BUILD_DIR" "$OUT_DIR" "$FEED_DIR"

copy_file() {
  src="$1"
  dst="$2"
  mode="$3"
  [ -f "$src" ] || {
    printf 'Missing package source file: %s\n' "$src" >&2
    exit 1
  }
  mkdir -p "$(dirname "$dst")"
  cp "$src" "$dst"
  chmod "$mode" "$dst"
}

render_trust_script() {
  src="$1"
  dst="$2"
  key_comment="$(sed -n '1p' "$RELEASE_PUBLIC_KEY" | tr -d '\r\n')"
  key_data="$(sed -n '2p' "$RELEASE_PUBLIC_KEY" | tr -d '\r\n')"
  printf '%s' "$key_comment" | grep -Eq '^untrusted comment: [A-Za-z0-9 ._:/+-]+$' || {
    printf 'Release public key comment is not safe to embed\n' >&2
    exit 1
  }
  printf '%s' "$key_data" | grep -Eq '^RW[A-Za-z0-9+/=]+$' || {
    printf 'Release public key data is malformed\n' >&2
    exit 1
  }
  awk -v key_id="$RELEASE_KEY_ID" -v fingerprint="$RELEASE_KEY_FINGERPRINT" \
    -v key_comment="$key_comment" -v key_data="$key_data" '
    /^TRUSTED_KEY_ID=/ { print "TRUSTED_KEY_ID=\047" key_id "\047"; next }
    /^TRUSTED_KEY_FINGERPRINT=/ { print "TRUSTED_KEY_FINGERPRINT=\047" fingerprint "\047"; next }
    /^TRUSTED_KEY_COMMENT=/ { print "TRUSTED_KEY_COMMENT=\047" key_comment "\047"; next }
    /^TRUSTED_KEY_DATA=/ { print "TRUSTED_KEY_DATA=\047" key_data "\047"; next }
    { print }
  ' "$src" > "$dst"
  chmod 755 "$dst"
}

copy_tree_file_modes() {
  src="$1"
  dst="$2"
  [ -d "$src" ] || {
    printf 'Missing package source directory: %s\n' "$src" >&2
    exit 1
  }
  mkdir -p "$dst"
  cp -R "$src/." "$dst/"
  find "$dst" -type d -exec chmod 755 {} \;
  find "$dst" -type f -exec chmod 644 {} \;
}

write_control() {
  pkg="$1"
  depends="$2"
  description="$3"
  control_dir="$4"
  mkdir -p "$control_dir"
  cat > "$control_dir/control" <<EOF
Package: $pkg
Version: $PKG_VERSION
Depends: $depends
Source: $SOURCE_COMMIT
Architecture: all
X-Premier-App-Version: $APP_VERSION
X-Premier-Release-Channel: $BUILD_CHANNEL
Maintainer: Premier Router Maintainers <support@example.invalid>
Section: net
Priority: optional
Description: $description
EOF
}

write_core_scripts() {
  control_dir="$1"
  metadata_default_sha256="$(sha256sum \
    "$CORE_ROOT/etc/config/premier_router" | awk '{ print $1 }')"
  update_default_sha256="$(sha256sum \
    "$CORE_ROOT/etc/vpn-ui-update.conf" | awk '{ print $1 }')"
  cat > "$control_dir/preinst" <<'EOF'
#!/bin/sh
set -eu

[ -n "${IPKG_INSTROOT:-}" ] && exit 0

root_prefix=""
if [ "${PREMIER_ROUTER_HOST_TEST:-0}" = 1 ]; then
  root_prefix="${PREMIER_ROUTER_PACKAGE_ROOT:-}"
fi
case "$root_prefix" in ""|/*) ;; *) exit 1 ;; esac

EOF
  if [ "${APP_VERSION%%-rc.*}" = 0.7.12 ] || [ "$APP_VERSION" = 0.7.13 ]; then
    xray_version="$(jq -er .version "$ROOT_DIR/release/xray-core-lock.json")"
    xray_amd64="$(jq -er .architectures.x86_64.binary_sha256 "$ROOT_DIR/release/xray-core-lock.json")"
    xray_arm64="$(jq -er '.architectures["aarch64_cortex-a53"].binary_sha256' "$ROOT_DIR/release/xray-core-lock.json")"
    printf 'required_xray_version=%s\nrequired_xray_amd64=%s\nrequired_xray_arm64=%s\n' \
      "$xray_version" "$xray_amd64" "$xray_arm64" >> "$control_dir/preinst"
    cat >> "$control_dir/preinst" <<'EOF'
if [ -z "$root_prefix" ]; then
  # The outer opkg install holds its lock while executing preinst.
  installed_xray="$(awk '
    BEGIN { RS=""; FS="\n" }
    {
      name=version=status=""
      for (i=1; i<=NF; i++) {
        if ($i ~ /^Package: /) name=substr($i,10)
        if ($i ~ /^Version: /) version=substr($i,10)
        if ($i ~ /^Status: /) status=substr($i,9)
      }
      if (name == "xray-core" && status ~ / installed$/) print version
    }
  ' /usr/lib/opkg/status)"
  case "$(uname -m)" in
    x86_64) required_xray_hash="$required_xray_amd64" ;;
    aarch64) required_xray_hash="$required_xray_arm64" ;;
    *) exit 1 ;;
  esac
  if [ "$installed_xray" != "$required_xray_version" ] ||
    [ "$(sha256sum /usr/bin/xray 2>/dev/null | awk '{print $1}')" != "$required_xray_hash" ]; then
    printf '%s\n' 'Install the verified Xray dependency for this release before applying the Router UI IPKs.' >&2
    exit 1
  fi
fi
EOF
  fi
  if [ "$APP_VERSION" = 0.7.12 ] || [ "$APP_VERSION" = 0.7.13 ]; then
    cat "$ROOT_DIR/luci-vpn-ui/files/usr/libexec/premier-router/maintenance-guard.sh" >> "$control_dir/preinst"
    cat >> "$control_dir/preinst" <<'EOF'
if [ -z "$root_prefix" ] && nft list table inet xray_transparent >/dev/null 2>&1; then
  vpn_guard_arm install || {
    printf '%s\n' 'Could not guard IPv4 forwarding before Router UI maintenance.' >&2
    exit 1
  }
fi
EOF
  fi
  cat >> "$control_dir/preinst" <<'EOF'

snapshot_transparent_init_prestate() {
  active="$root_prefix/root/premier-router-updates/active-transaction"
  [ -f "$active" ] && [ ! -L "$active" ] || return 0
  transaction="$(sed -n '1p' "$active")"
  printf '%s\n' "$transaction" |
    grep -Eq '^[0-9]{8}T[0-9]{6}Z-[0-9a-f]{16}$' || exit 1
  transaction_dir="$root_prefix/root/premier-router-updates/$transaction"
  journal="$transaction_dir/state.json"
  rollback="$transaction_dir/rollback"
  [ -f "$journal" ] && [ ! -L "$journal" ] &&
    [ -d "$rollback" ] && [ ! -L "$rollback" ] || exit 1
  grep -Fqx '  "state":"applying",' "$journal" || return 0
  grep -Fqx '  "mutation_started":true,' "$journal" || exit 1
  snapshot="$rollback/xray-transparent-prestate"
  if [ -e "$snapshot" ] || [ -L "$snapshot" ]; then
    [ -d "$snapshot" ] && [ ! -L "$snapshot" ] &&
      [ -f "$snapshot/state" ] && [ ! -L "$snapshot/state" ] || exit 1
    return 0
  fi
  tmp="$rollback/.xray-transparent-prestate.new.$$"
  [ ! -e "$tmp" ] && [ ! -L "$tmp" ] || exit 1
  mkdir "$tmp"
  cleanup_transparent_snapshot_tmp() {
    [ -z "${tmp:-}" ] || rm -rf "$tmp"
  }
  trap cleanup_transparent_snapshot_tmp EXIT
  trap 'exit 1' HUP INT TERM
  init="$root_prefix/etc/init.d/xray-transparent"

  snapshot_source_package_init() {
    services="$rollback/services"
    source_path_file="$rollback/source-known-good-path"
    source_manifest="$rollback/source-manifest.json"
    [ -f "$services" ] && [ ! -L "$services" ] &&
      grep -Eq '^xray-transparent (true|false) (true|false)$' "$services" || return 1
    [ -f "$source_path_file" ] && [ ! -L "$source_path_file" ] &&
      [ -f "$source_manifest" ] && [ ! -L "$source_manifest" ] || exit 1
    source_dir="$(sed -n '1p' "$source_path_file")"
    case "$source_dir" in
      "$root_prefix/root/premier-router-updates/known-good/"*) ;;
      *) exit 1 ;;
    esac
    [ -d "$source_dir" ] && [ ! -L "$source_dir" ] || exit 1
    source_filename=""
    source_sha256=""
    index=0
    while [ "$index" -lt 16 ]; do
      package="$(jsonfilter -i "$source_manifest" -e "@.packages[$index].name" 2>/dev/null || true)"
      [ -n "$package" ] || break
      if [ "$package" = premier-router-core ]; then
        source_filename="$(jsonfilter -i "$source_manifest" \
          -e "@.packages[$index].filename" 2>/dev/null || true)"
        source_sha256="$(jsonfilter -i "$source_manifest" \
          -e "@.packages[$index].sha256" 2>/dev/null || true)"
        break
      fi
      index=$((index + 1))
    done
    case "$source_filename" in
      ''|*/*|.*) exit 1 ;;
    esac
    printf '%s\n' "$source_sha256" | grep -Eq '^[0-9a-f]{64}$' || exit 1
    source_ipk="$source_dir/$source_filename"
    [ -f "$source_ipk" ] && [ ! -L "$source_ipk" ] || exit 1
    [ "$(sha256sum "$source_ipk" | awk '{ print $1 }')" = "$source_sha256" ] || exit 1
    extract="$tmp/source-package"
    mkdir -p "$extract"
    tar -xzOf "$source_ipk" ./data.tar.gz |
      tar -xzf - -C "$extract" ./etc/init.d/xray-transparent || exit 1
    source_init="$extract/etc/init.d/xray-transparent"
    [ -f "$source_init" ] && [ ! -L "$source_init" ] &&
      [ "$(wc -c < "$source_init" | tr -d ' ')" -le 1048576 ] || exit 1
    sha="$(sha256sum "$source_init" | awk '{ print $1 }')"
    tar -czf "$tmp/file.tar.gz" -C "$extract" etc/init.d/xray-transparent
    [ "$(tar -tzf "$tmp/file.tar.gz")" = etc/init.d/xray-transparent ] &&
      [ "$(tar -xzOf "$tmp/file.tar.gz" etc/init.d/xray-transparent |
        sha256sum | awk '{ print $1 }')" = "$sha" ] || exit 1
    printf 'file %s\n' "$sha" > "$tmp/state"
  }

  if [ -e "$init" ] || [ -L "$init" ]; then
    [ -f "$init" ] && [ ! -L "$init" ] || exit 1
    [ "$(wc -c < "$init" | tr -d ' ')" -le 1048576 ] || exit 1
    sha="$(sha256sum "$init" | awk '{ print $1 }')"
    printf '%s\n' "$sha" | grep -Eq '^[0-9a-f]{64}$' || exit 1
    tar -czf "$tmp/file.tar.gz" -C "${root_prefix:-/}" \
      etc/init.d/xray-transparent
    [ "$(tar -tzf "$tmp/file.tar.gz")" = etc/init.d/xray-transparent ] || exit 1
    [ "$(tar -xzOf "$tmp/file.tar.gz" etc/init.d/xray-transparent |
      sha256sum | awk '{ print $1 }')" = "$sha" ] || exit 1
    printf 'file %s\n' "$sha" > "$tmp/state"
  elif ! snapshot_source_package_init; then
    printf '%s\n' missing > "$tmp/state"
  fi
  chmod 600 "$tmp/state"
  mv "$tmp" "$snapshot"
  tmp=""
  trap - EXIT HUP INT TERM
}

EOF
  cat "$ROOT_DIR/scripts/transparent-init-migration.sh" >> "$control_dir/preinst"
  if [ "$APP_VERSION" = 0.7.12 ]; then
    cat "$ROOT_DIR/scripts/legacy-vpn-gate.sh" >> "$control_dir/preinst"
    cat >> "$control_dir/preinst" <<'EOF'
if [ -z "$root_prefix" ] && [ "$(cat /usr/share/vpn-ui/version 2>/dev/null || true)" = 0.7.11 ]; then
  legacy_gate_prepared /usr/sbin/vpn-ui /root/premier-router-updates || {
    printf '%s\n' 'Run the signed Xray prerequisite to serialize VPN operations before applying 0.7.12.' >&2
    exit 1
  }
fi
EOF
  fi
  cat >> "$control_dir/preinst" <<'EOF'
transparent_init_check "$root_prefix/etc/init.d/xray-transparent" || {
  printf '%s\n' 'unsupported or unsafe transparent-proxy init; refusing migration' >&2
  exit 1
}
snapshot_transparent_init_prestate

marker_dir="$root_prefix/etc/premier-router"
marker="$marker_dir/core-conffile-prestate"
umask 077
mkdir -p "$marker_dir"
[ -d "$marker_dir" ] && [ ! -L "$marker_dir" ] || exit 1
if [ -e "$marker" ] || [ -L "$marker" ]; then
  [ -f "$marker" ] && [ ! -L "$marker" ] || exit 1
fi
tmp="$(mktemp "$marker_dir/.core-conffile-prestate.XXXXXX")"
cleanup_marker_tmp() {
  [ -z "${tmp:-}" ] || rm -f "$tmp"
}
trap cleanup_marker_tmp EXIT
trap 'exit 1' HUP INT TERM
: > "$tmp"
for logical_path in \
  /etc/config/premier_router-opkg \
  /etc/vpn-ui-update.conf-opkg
do
  artifact="$root_prefix$logical_path"
  if [ ! -e "$artifact" ] && [ ! -L "$artifact" ]; then
    printf '%s\n' "$logical_path" >> "$tmp"
  fi
done
chmod 600 "$tmp"
mv "$tmp" "$marker"
tmp=""
exit 0
EOF
  cat > "$control_dir/postinst" <<EOF
#!/bin/sh
set -eu

METADATA_DEFAULT_SHA256='$metadata_default_sha256'
UPDATE_DEFAULT_SHA256='$update_default_sha256'
TRANSPARENT_DEFAULT_SHA256='$(sha256sum "$ROOT_DIR/luci-vpn-ui/files/etc/init.d/xray-transparent" | awk '{print $1}')'
EOF
  cat "$ROOT_DIR/scripts/transparent-init-migration.sh" >> "$control_dir/postinst"
  if [ "$APP_VERSION" = 0.7.12 ] || [ "$APP_VERSION" = 0.7.13 ]; then
    cat >> "$control_dir/postinst" <<'EOF'
restore_source_cron_preimage() (
  local rollback="$1" cron_dir=/etc/crontabs archive expected work
  archive="$rollback/protected-state.tar.gz"
  [ -f "$archive" ] && [ ! -L "$archive" ] &&
    [ -f "$rollback/protected.sha256" ] && [ ! -L "$rollback/protected.sha256" ] || exit 1
  expected="$(awk '$2 == "etc/crontabs/root" { print $1 }' "$rollback/protected.sha256")"
  # A source with no root crontab needs no correction.
  [ -n "$expected" ] || exit 0
  [ -d "$cron_dir" ] && [ ! -L "$cron_dir" ] || exit 1
  [ "$(tar -tzf "$archive" | grep -Fxc etc/crontabs/root)" -eq 1 ] || exit 1
  work="$(mktemp -d "$cron_dir/.source-cron.XXXXXX")" || exit 1
  trap 'rm -rf "$work"' EXIT
  trap 'exit 1' HUP INT TERM
  tar -xzpf "$archive" -C "$work" etc/crontabs/root &&
    [ -f "$work/etc/crontabs/root" ] && [ ! -L "$work/etc/crontabs/root" ] &&
    [ "$(sha256sum "$work/etc/crontabs/root" | awk '{print $1}')" = "$expected" ] &&
    mv "$work/etc/crontabs/root" "$cron_dir/root"
)

attach_guarded_rollback_entrypoint() {
  local active directory transaction rollback tmp
  active=/root/premier-router-updates/active-transaction
  [ -e "$active" ] || return 0
  [ -f "$active" ] && [ ! -L "$active" ] || return 1
  transaction="$(sed -n '1p' "$active")"
  printf '%s\n' "$transaction" | grep -Eq '^[0-9]{8}T[0-9]{6}Z-[0-9a-f]{16}$' || return 1
  directory="/root/premier-router-updates/$transaction"
  rollback="$directory/rollback"
  [ -f "$directory/state.json" ] && [ ! -L "$directory/state.json" ] || return 1
  grep -Fqx '  "state":"applying",' "$directory/state.json" || return 0
  [ -d "$rollback" ] && [ ! -L "$rollback" ] &&
    [ -f "$directory/rollback.sh" ] && [ ! -L "$directory/rollback.sh" ] || return 1
  cp /usr/sbin/vpn-ui-update "$rollback/hardened-supervisor" &&
    cp /usr/libexec/premier-router/update-lib.sh "$rollback/hardened-update-lib.sh" &&
    cp /usr/libexec/premier-router/maintenance-guard.sh "$rollback/maintenance-guard.sh" &&
    chmod 700 "$rollback/hardened-supervisor" "$rollback/hardened-update-lib.sh" "$rollback/maintenance-guard.sh" || return 1
  tmp="$(mktemp "$directory/.rollback.XXXXXX")" || return 1
  {
    printf '%s\n' '#!/bin/sh' 'set -eu'
    printf 'export VPN_UI_UPDATE_LIB=%s/hardened-update-lib.sh\n' "$rollback"
    printf 'export VPN_UI_MAINTENANCE_GUARD_LIB=%s/maintenance-guard.sh\n' "$rollback"
    printf 'exec %s/hardened-supervisor rollback %s\n' "$rollback" "$transaction"
  } > "$tmp" && chmod 700 "$tmp" && mv "$tmp" "$directory/rollback.sh" || {
    rm -f "$tmp"
    return 1
  }
  # 0.7.11's remove hook strips the managed cron lines before installing
  # the candidate. Restore the exact journal preimage before validation.
  restore_source_cron_preimage "$rollback" || return 1
  preserve_source_cron=1
}
EOF
  fi
  cat >> "$control_dir/postinst" <<'EOF'
[ -n "${IPKG_INSTROOT:-}" ] && exit 0

root_prefix=""
if [ "${PREMIER_ROUTER_HOST_TEST:-0}" = 1 ]; then
  root_prefix="${PREMIER_ROUTER_PACKAGE_ROOT:-}"
fi
case "$root_prefix" in ""|/*) ;; *) exit 1 ;; esac

marker="$root_prefix/etc/premier-router/core-conffile-prestate"
cleanup_conffile_marker() {
  if [ -f "$marker" ] && [ ! -L "$marker" ]; then
    rm -f "$marker"
  fi
}
trap cleanup_conffile_marker EXIT
trap 'exit 1' HUP INT TERM
if [ -e "$marker" ] || [ -L "$marker" ]; then
  [ -f "$marker" ] && [ ! -L "$marker" ] || exit 1
  [ "$(wc -c < "$marker" | tr -d ' ')" -le 128 ] || exit 1
  awk '
    BEGIN { metadata = 0; update = 0 }
    $0 == "/etc/config/premier_router-opkg" { metadata++; next }
    $0 == "/etc/vpn-ui-update.conf-opkg" { update++; next }
    { exit 1 }
    END { if (metadata > 1 || update > 1) exit 1 }
  ' "$marker" || exit 1
fi
cleanup_candidate_conffile_artifact() {
  logical_path="$1"
  expected_sha256="$2"
  [ -f "$marker" ] && [ ! -L "$marker" ] || return 0
  grep -Fqx "$logical_path" "$marker" || return 0
  artifact="$root_prefix$logical_path"
  if [ ! -e "$artifact" ] && [ ! -L "$artifact" ]; then
    return 0
  fi
  [ -f "$artifact" ] && [ ! -L "$artifact" ] || exit 1
  [ "$(sha256sum "$artifact" | awk '{ print $1 }')" = "$expected_sha256" ] || exit 1
  rm -f "$artifact"
}
cleanup_candidate_conffile_artifact \
  /etc/config/premier_router-opkg "$METADATA_DEFAULT_SHA256"
cleanup_candidate_conffile_artifact \
  /etc/vpn-ui-update.conf-opkg "$UPDATE_DEFAULT_SHA256"
transparent_init_migrate "$root_prefix/etc/init.d/xray-transparent" "$TRANSPARENT_DEFAULT_SHA256"
cleanup_conffile_marker
trap - EXIT HUP INT TERM

preserve_source_cron=0
if [ -z "$root_prefix" ] && command -v attach_guarded_rollback_entrypoint >/dev/null; then
  attach_guarded_rollback_entrypoint || exit 1
fi

VPN_UI_ROOT_PREFIX="$root_prefix" \
  "$root_prefix/usr/sbin/vpn-ui" metadata-init >/dev/null 2>&1 ||
  logger -t premier-router 'Package metadata initialization failed' || true
VPN_UI_ROOT_PREFIX="$root_prefix" \
  "$root_prefix/usr/sbin/vpn-ui" metadata-installed package-first-local-ipk \
    >/dev/null 2>&1 ||
  logger -t premier-router 'Installed package metadata update failed' || true

if [ "${PREMIER_ROUTER_PRESERVE_CRON:-0}" = 1 ] || [ "$preserve_source_cron" = 1 ]; then
  "$root_prefix/etc/init.d/premier-router-update-recovery" enable
  exit 0
fi

cron="$root_prefix/etc/crontabs/root"
cron_dir="$(dirname "$cron")"
if [ -e "$cron_dir" ] || [ -L "$cron_dir" ]; then
  [ -d "$cron_dir" ] && [ ! -L "$cron_dir" ] || exit 1
else
  mkdir -p "$cron_dir"
fi
if [ -e "$cron" ] || [ -L "$cron" ]; then
  [ -f "$cron" ] && [ ! -L "$cron" ] || exit 1
fi
touch "$cron"
tmp="$cron.new.$$"
[ ! -e "$tmp" ] && [ ! -L "$tmp" ] || exit 1
cleanup_cron_tmp() {
  [ -z "${tmp:-}" ] || rm -f "$tmp"
}
trap cleanup_cron_tmp EXIT
trap 'exit 1' HUP INT TERM
awk 'index($0, "/usr/sbin/vpn-ui auto-tick") == 0 { print }' "$cron" > "$tmp"
printf '%s\n' '*/1 * * * * /usr/sbin/vpn-ui auto-tick >/dev/null 2>&1 || logger -t premier-router "Scheduled VPN operation failed"' >> "$tmp"
chmod 600 "$tmp"
mv "$tmp" "$cron"
tmp=""
VPN_UI_ROOT_PREFIX="$root_prefix" \
  "$root_prefix/usr/sbin/vpn-ui-update" configure-cron
"$root_prefix/etc/init.d/premier-router-update-recovery" enable
exit 0
EOF
  cat > "$control_dir/postrm" <<'EOF'
#!/bin/sh
set -eu

[ -n "${IPKG_INSTROOT:-}" ] && exit 0

root_prefix=""
if [ "${PREMIER_ROUTER_HOST_TEST:-0}" = 1 ]; then
  root_prefix="${PREMIER_ROUTER_PACKAGE_ROOT:-}"
fi
case "$root_prefix" in ""|/*) ;; *) exit 1 ;; esac

restore_transparent_init_prestate() {
  active="$root_prefix/root/premier-router-updates/active-transaction"
  [ -f "$active" ] && [ ! -L "$active" ] || return 0
  transaction="$(sed -n '1p' "$active")"
  printf '%s\n' "$transaction" |
    grep -Eq '^[0-9]{8}T[0-9]{6}Z-[0-9a-f]{16}$' || exit 1
  transaction_dir="$root_prefix/root/premier-router-updates/$transaction"
  journal="$transaction_dir/state.json"
  snapshot="$transaction_dir/rollback/xray-transparent-prestate"
  [ -f "$journal" ] && [ ! -L "$journal" ] || exit 1
  grep -Fqx '  "state":"rolling_back",' "$journal" || return 0
  [ -d "$snapshot" ] && [ ! -L "$snapshot" ] &&
    [ -f "$snapshot/state" ] && [ ! -L "$snapshot/state" ] || return 0
  init="$root_prefix/etc/init.d/xray-transparent"
  state="$(cat "$snapshot/state")"
  case "$state" in
    missing)
      [ ! -d "$init" ] || exit 1
      rm -f "$init"
      [ ! -e "$init" ] && [ ! -L "$init" ] || exit 1
      ;;
    file\ *)
      set -- $state
      [ "$#" = 2 ] && [ "$1" = file ] || exit 1
      sha="$2"
      printf '%s\n' "$sha" | grep -Eq '^[0-9a-f]{64}$' || exit 1
      backup="$snapshot/file.tar.gz"
      [ -f "$backup" ] && [ ! -L "$backup" ] &&
        [ "$(tar -tzf "$backup")" = etc/init.d/xray-transparent ] &&
        [ "$(tar -xzOf "$backup" etc/init.d/xray-transparent |
          sha256sum | awk '{ print $1 }')" = "$sha" ] || exit 1
      [ ! -d "$init" ] || exit 1
      tar -xzpf "$backup" -C "${root_prefix:-/}"
      [ -f "$init" ] && [ ! -L "$init" ] &&
        [ "$(sha256sum "$init" | awk '{ print $1 }')" = "$sha" ] || exit 1
      ;;
    *) exit 1 ;;
  esac
}

restore_transparent_init_prestate
[ "${1:-}" != upgrade ] || exit 0

cron="$root_prefix/etc/crontabs/root"
if [ -f "$cron" ] && [ ! -L "$cron" ]; then
  tmp="$cron.new.$$"
  [ ! -e "$tmp" ] && [ ! -L "$tmp" ] || exit 1
  cleanup_cron_tmp() {
    [ -z "${tmp:-}" ] || rm -f "$tmp"
  }
  trap cleanup_cron_tmp EXIT
  trap 'exit 1' HUP INT TERM
  awk 'index($0, "/usr/sbin/vpn-ui auto-tick") == 0 &&
    index($0, "/usr/sbin/vpn-ui-update auto") == 0 { print }' "$cron" > "$tmp"
  chmod 600 "$tmp"
  mv "$tmp" "$cron"
  tmp=""
fi
exit 0
EOF
  chmod 755 "$control_dir/preinst" "$control_dir/postinst" "$control_dir/postrm"
cat > "$control_dir/conffiles" <<'EOF'
/etc/config/premier_router
/etc/init.d/xray-transparent
/etc/vpn-ui-update.conf
EOF
}

write_luci_scripts() {
  control_dir="$1"
  cat > "$control_dir/postinst" <<'EOF'
#!/bin/sh
set -eu
exit 0
EOF
  cat > "$control_dir/postrm" <<'EOF'
#!/bin/sh
set -eu
exit 0
EOF
  chmod 755 "$control_dir/postinst" "$control_dir/postrm"
}

write_setup_scripts() {
  control_dir="$1"
  cat > "$control_dir/preinst" <<'EOF'
#!/bin/sh
set -eu

[ -n "${IPKG_INSTROOT:-}" ] && exit 0

STATE_DIR=/etc/firstboot-wizard
PACKAGE_GUARD="$STATE_DIR/package-install"

[ ! -L "$STATE_DIR" ] || {
  printf '%s\n' 'refusing symlinked first-boot state directory' >&2
  exit 1
}
if [ -e "$STATE_DIR" ] && [ ! -d "$STATE_DIR" ]; then
  printf '%s\n' 'refusing non-directory first-boot state path' >&2
  exit 1
fi
mkdir -p "$STATE_DIR"
chmod 700 "$STATE_DIR"

[ ! -L "$PACKAGE_GUARD" ] || {
  printf '%s\n' 'refusing symlinked package-setup guard marker' >&2
  exit 1
}
if [ -e "$PACKAGE_GUARD" ] && [ ! -f "$PACKAGE_GUARD" ]; then
  printf '%s\n' 'refusing non-file package-setup guard marker' >&2
  exit 1
fi
if [ ! -f "$PACKAGE_GUARD" ]; then
  temporary="$STATE_DIR/.package-install.$$"
  rm -f "$temporary"
  umask 077
  : > "$temporary"
  chmod 600 "$temporary"
  mv "$temporary" "$PACKAGE_GUARD"
fi
chmod 600 "$PACKAGE_GUARD"
exit 0
EOF
  cat > "$control_dir/postinst" <<'EOF'
#!/bin/sh
set -eu

[ -n "${IPKG_INSTROOT:-}" ] && exit 0
EOF
  cat "$ROOT_DIR/scripts/package-native-init.sh" >> "$control_dir/postinst"
  cat >> "$control_dir/postinst" <<'EOF'
pr_initialize_clean_native_xray
chmod 755 /etc/uci-defaults/99-openwrt-fin0-firstboot 2>/dev/null || true
if [ "${PREMIER_ROUTER_KEEP_UCI_DEFAULTS:-0}" != "1" ]; then
  rm -f /etc/uci-defaults/99-openwrt-fin0-firstboot
fi
exit 0
EOF
  cat > "$control_dir/postrm" <<'EOF'
#!/bin/sh
exit 0
EOF
  chmod 755 "$control_dir/preinst" "$control_dir/postinst" "$control_dir/postrm"
}

write_legacy_manifest() {
  dst="$1"
  mkdir -p "$(dirname "$dst")"
  cat > "$dst" <<'EOF'
/www/luci-static/resources/view/network/vpn-0-6-0.js
/www/luci-static/resources/view/network/tailscale-0-6-0.js
/www/luci-static/resources/view/network/tailscale-0-7-0.js
/www/luci-static/resources/view/network/tailscale-0-7-4.js
/www/luci-static/resources/view/network/vpn-0-5-2.js
/www/luci-static/resources/view/network/tailscale-0-5-2.js
/www/luci-static/resources/view/system/update-0-6-0.js
/www/luci-static/resources/view/system/update-0-7-0.js
/www/luci-static/resources/view/system/update-0-7-1.js
/www/luci-static/resources/view/system/update-0-7-2.js
EOF
  chmod 644 "$dst"
}

create_package() {
  pkg="$1"
  root="$BUILD_DIR/$pkg/root"
  control="$BUILD_DIR/$pkg/control"
  work="$BUILD_DIR/$pkg/archive"
  ipk="$OUT_DIR/${pkg}_${PKG_VERSION}_all.ipk"

  mkdir -p "$work"
  find "$root" -type d -exec chmod 755 {} \;
  find "$control" -type d -exec chmod 755 {} \;
  printf '2.0\n' > "$work/debian-binary"
  create_tar_gz "$control" "$work/control.tar.gz"
  create_tar_gz "$root" "$work/data.tar.gz"
  rm -f "$ipk"
  create_tar_gz "$work" "$ipk" ./debian-binary ./control.tar.gz ./data.tar.gz
  cp "$ipk" "$FEED_DIR/"
  printf '%s\n' "$ipk"
}

create_tar_gz() {
  src_dir="$1"
  dst="$2"
  shift 2
  if [ "$#" -eq 0 ]; then
    set -- .
  fi
  (
    cd "$src_dir"
    if tar --version 2>/dev/null | grep -q 'GNU tar'; then
      tar --sort=name --mtime="@$SOURCE_DATE_EPOCH" \
        --owner=0 --group=0 --numeric-owner -cf - "$@" | gzip -n > "$dst"
    else
      normalized_mtime="$(date -u -r "$SOURCE_DATE_EPOCH" '+%Y%m%d%H%M.%S')"
      find . -exec env TZ=UTC touch -h -t "$normalized_mtime" {} +
      COPYFILE_DISABLE=1 tar --format ustar --no-xattrs --no-mac-metadata \
        --owner=0 --group=0 --numeric-owner -cf - "$@" | gzip -n > "$dst"
    fi
  )
}

CORE_ROOT="$BUILD_DIR/premier-router-core/root"
CORE_CONTROL="$BUILD_DIR/premier-router-core/control"
copy_file "$ROOT_DIR/luci-vpn-ui/files/usr/sbin/vpn-ui" "$CORE_ROOT/usr/sbin/vpn-ui" 755
copy_file "$ROOT_DIR/luci-vpn-ui/files/usr/sbin/vpn-ui-readonly" "$CORE_ROOT/usr/sbin/vpn-ui-readonly" 755
copy_file "$ROOT_DIR/luci-vpn-ui/files/usr/sbin/vpn-ui-update" "$CORE_ROOT/usr/sbin/vpn-ui-update" 755
mkdir -p "$CORE_ROOT/usr/sbin"
render_trust_script "$ROOT_DIR/install-router-ui-release.sh" \
  "$CORE_ROOT/usr/sbin/install-router-ui-release"
update_lib="$CORE_ROOT/usr/libexec/premier-router/update-lib.sh"
mkdir -p "$(dirname "$update_lib")"
cat "$ROOT_DIR/luci-vpn-ui/files/usr/libexec/premier-router/update-lib.sh" \
  "$ROOT_DIR/luci-vpn-ui/files/usr/libexec/premier-router/maintenance-guard.sh" > "$update_lib"
if [ "$APP_VERSION" = 0.7.13 ]; then
  cat "$ROOT_DIR/scripts/managed-migration.sh" >> "$update_lib"
fi
chmod 755 "$update_lib"
copy_file "$ROOT_DIR/luci-vpn-ui/files/usr/libexec/premier-router/candidate-validator" \
  "$CORE_ROOT/usr/libexec/premier-router/candidate-validator" 755
copy_file "$ROOT_DIR/luci-vpn-ui/files/usr/libexec/premier-router/xray-overlay.uc" \
  "$CORE_ROOT/usr/libexec/premier-router/xray-overlay.uc" 755
copy_file "$ROOT_DIR/luci-vpn-ui/files/etc/init.d/premier-router-update-recovery" \
  "$CORE_ROOT/etc/init.d/premier-router-update-recovery" 755
copy_file "$ROOT_DIR/luci-vpn-ui/files/etc/init.d/xray-transparent" \
  "$CORE_ROOT/etc/init.d/xray-transparent" 755
copy_file "$ROOT_DIR/luci-vpn-ui/files/usr/libexec/premier-router/transparent-routing.sh" \
  "$CORE_ROOT/usr/libexec/premier-router/transparent-routing.sh" 755
copy_file "$ROOT_DIR/luci-vpn-ui/files/usr/libexec/premier-router/maintenance-guard.sh" \
  "$CORE_ROOT/usr/libexec/premier-router/maintenance-guard.sh" 755
copy_file "$ROOT_DIR/luci-vpn-ui/files/etc/hotplug.d/dhcp/90-vpn-ui-device-bypass" \
  "$CORE_ROOT/etc/hotplug.d/dhcp/90-vpn-ui-device-bypass" 755
copy_file "$ROOT_DIR/luci-vpn-ui/files/usr/share/vpn-ui/version" "$CORE_ROOT/usr/share/vpn-ui/version" 644
copy_file "$ROOT_DIR/luci-vpn-ui/files/etc/config/premier_router" "$CORE_ROOT/etc/config/premier_router" 600
copy_file "$RELEASE_PUBLIC_KEY" "$CORE_ROOT/usr/share/premier-router/keys/release.pub" 644
mkdir -p "$CORE_ROOT/usr/share/premier-router/keys"
printf '%s\n' "$RELEASE_KEY_ID" > "$CORE_ROOT/usr/share/premier-router/keys/release-key-id"
chmod 644 "$CORE_ROOT/usr/share/premier-router/keys/release-key-id"
mkdir -p "$CORE_ROOT/usr/share/premier-router/keys/release"
jq '.keys |= map(.public_key_path = (.public_key_path | split("/") | last))' \
  "$ROUTER_UI_TRUSTED_KEYS_FILE" > \
  "$CORE_ROOT/usr/share/premier-router/keys/trusted-keys.json"
chmod 644 "$CORE_ROOT/usr/share/premier-router/keys/trusted-keys.json"
jq -r '.keys[].public_key_path' "$ROUTER_UI_TRUSTED_KEYS_FILE" |
  while IFS= read -r repository_public_key; do
    runtime_name="$(basename "$repository_public_key")"
    copy_file "$ROUTER_UI_TRUST_ROOT/$repository_public_key" \
      "$CORE_ROOT/usr/share/premier-router/keys/release/$runtime_name" 644
  done
cat > "$CORE_ROOT/usr/share/premier-router/build-info" <<EOF
APP_VERSION=$APP_VERSION
PACKAGE_VERSION=$PKG_VERSION
RELEASE_CHANNEL=$BUILD_CHANNEL
SOURCE_COMMIT=$SOURCE_COMMIT
SOURCE_DIRTY=$SOURCE_DIRTY
SOURCE_DATE_EPOCH=$SOURCE_DATE_EPOCH
UPDATER_PROTOCOL=$UPDATER_PROTOCOL
RELEASE_KEY_ID=$RELEASE_KEY_ID
RELEASE_KEY_FINGERPRINT=$RELEASE_KEY_FINGERPRINT
EOF
chmod 644 "$CORE_ROOT/usr/share/premier-router/build-info"
if [ -n "${ROUTER_UI_DISPOSABLE_TEST_MARKER:-}" ]; then
  printf '%s' "$ROUTER_UI_DISPOSABLE_TEST_MARKER" | grep -Eq '^[A-Za-z0-9._-]{1,64}$' || {
    printf 'Disposable test marker is malformed\n' >&2
    exit 1
  }
  printf '%s\n' "$ROUTER_UI_DISPOSABLE_TEST_MARKER" > \
    "$CORE_ROOT/usr/share/premier-router/disposable-test-marker"
  chmod 644 "$CORE_ROOT/usr/share/premier-router/disposable-test-marker"
fi
mkdir -p "$CORE_ROOT/etc"
cat > "$CORE_ROOT/etc/vpn-ui-update.conf" <<'EOF'
AUTO_UPDATE='0'
AUTO_SCHEDULE='Sunday 04:17'
EOF
chmod 600 "$CORE_ROOT/etc/vpn-ui-update.conf"
write_legacy_manifest "$CORE_ROOT/usr/share/premier-router/legacy-files.list"
write_control \
  "premier-router-core" \
  "ca-bundle, curl, jsonfilter, usign, nftables-json, kmod-nft-tproxy, ip-full, conntrack, coreutils-base64, coreutils-nohup, flock, ucode, ucode-mod-fs, socat, tailscale, xray-core" \
  "Premier Router $APP_VERSION backend, signed updater, validator, rollback, and boot recovery." \
  "$CORE_CONTROL"
write_core_scripts "$CORE_CONTROL"

LUCI_ROOT="$BUILD_DIR/luci-app-premier-router/root"
LUCI_CONTROL="$BUILD_DIR/luci-app-premier-router/control"
copy_tree_file_modes "$ROOT_DIR/luci-vpn-ui/files/www" "$LUCI_ROOT/www"
copy_file "$ROOT_DIR/luci-vpn-ui/files/usr/share/luci/menu.d/luci-app-vpn-ui.json" "$LUCI_ROOT/usr/share/luci/menu.d/luci-app-vpn-ui.json" 644
copy_file "$ROOT_DIR/luci-vpn-ui/files/usr/share/rpcd/acl.d/luci-app-vpn-ui.json" "$LUCI_ROOT/usr/share/rpcd/acl.d/luci-app-vpn-ui.json" 644
copy_file "$ROOT_DIR/luci-vpn-ui/files/usr/libexec/rpcd/premier-router-tailscale" \
  "$LUCI_ROOT/usr/libexec/rpcd/premier-router-tailscale" 755
write_control \
  "luci-app-premier-router" \
  "luci-base, rpcd, rpcd-mod-file, premier-router-core (= $PKG_VERSION)" \
  "Router UI $APP_VERSION LuCI pages, RPC ACLs, menu entries, and canonical status include." \
  "$LUCI_CONTROL"
write_luci_scripts "$LUCI_CONTROL"

SETUP_ROOT="$BUILD_DIR/premier-router-setup/root"
SETUP_CONTROL="$BUILD_DIR/premier-router-setup/control"
copy_tree_file_modes "$ROOT_DIR/image-overlay" "$SETUP_ROOT"
# /www/index.html is owned by luci-base on OpenWrt images. Keep the root
# setup redirect as an image-only overlay to avoid opkg file clashes.
rm -f "$SETUP_ROOT/www/index.html"
mkdir -p "$SETUP_ROOT/www/setup"
copy_file "$ROOT_DIR/firstboot-wizard/www/index.html" "$SETUP_ROOT/www/setup/index.html" 644
copy_file "$ROOT_DIR/firstboot-wizard/www/styles.css" "$SETUP_ROOT/www/setup/styles.css" 644
copy_file "$ROOT_DIR/firstboot-wizard/www/app.js" "$SETUP_ROOT/www/setup/app.js" 644
for executable in \
  "$SETUP_ROOT/etc/uci-defaults/99-openwrt-fin0-firstboot" \
  "$SETUP_ROOT/www/cgi-bin/firstboot-setup"
do
  [ -f "$executable" ] && chmod 755 "$executable"
done
write_control \
  "premier-router-setup" \
  "cgi-io, uhttpd, premier-router-core (= $PKG_VERSION)" \
  "Router UI $APP_VERSION first-boot setup files for generated images." \
  "$SETUP_CONTROL"
write_setup_scripts "$SETUP_CONTROL"

rm -f "$OUT_DIR"/*.ipk "$FEED_DIR"/*.ipk "$FEED_DIR"/Packages "$FEED_DIR"/Packages.gz "$FEED_DIR"/SHA256SUMS
CORE_IPK="$(create_package premier-router-core)"
LUCI_IPK="$(create_package luci-app-premier-router)"
SETUP_IPK="$(create_package premier-router-setup)"

(
  cd "$FEED_DIR"
  for file in *.ipk; do
    [ -f "$file" ] || continue
    control_tmp="$BUILD_DIR/feed-control"
    rm -rf "$control_tmp"
    mkdir -p "$control_tmp"
    tar -xzOf "$file" ./control.tar.gz | tar -xzf - -C "$control_tmp"
    size="$(wc -c < "$file" | tr -d ' ')"
    sha="$(sha256sum "$file" | awk '{ print $1 }')"
    cat "$control_tmp/control"
    printf 'Filename: %s\n' "$file"
    printf 'Size: %s\n' "$size"
    printf 'SHA256sum: %s\n\n' "$sha"
  done > Packages
  gzip -n -c Packages > Packages.gz
  sha256sum *.ipk Packages Packages.gz > SHA256SUMS
)

PACKAGES_TXT="$OUT_DIR/router-ui-packages.txt"
{
  for ipk in "$CORE_IPK" "$LUCI_IPK" "$SETUP_IPK"; do
    file="$(basename "$ipk")"
    pkg="${file%%_*}"
    sha="$(sha256sum "$ipk" | awk '{ print $1 }')"
    size="$(wc -c < "$ipk" | tr -d ' ')"
    printf '%s %s all %s %s %s\n' "$pkg" "$PKG_VERSION" "$sha" "$size" "$file"
  done
} > "$PACKAGES_TXT"

printf 'Built OpenWrt IPKs in %s\n' "$OUT_DIR"
printf 'Generated local opkg feed in %s\n' "$FEED_DIR"
