#!/bin/sh
# Included in the signed update library. A managed migration uses this device's
# installed files as its Xray rollback source.
# The compact transaction is selected only when the package destination and
# recovery journal share the stock RD23 UBIFS overlay.
managed_compact_supported() {
  [ "$(pr_detect_target)" = mediatek/filogic ] && [ -z "$ROOT_PREFIX" ] &&
    awk '$5 == "/overlay" && / - ubifs \/dev\/ubi[0-9]+_[0-9]+ rw[, ]/ { found = 1 }
      END { exit !found }' /proc/self/mountinfo &&
    [ "$(df -Pk "$PERSIST_ROOT" | awk 'NR == 2 { print $1 }')" = overlayfs:/overlay ] &&
    [ "$(df -Pk /usr/bin | awk 'NR == 2 { print $1 }')" = overlayfs:/overlay ] &&
    regular_nonsymlink_file /overlay/upper/usr/bin/xray &&
    [ ! -e /etc/rc.d/S05premier-router-update-recovery ] &&
    [ ! -L /etc/rc.d/S05premier-router-update-recovery ]
}

# The UBIFS buffered writer can reserve the uncompressed size in dirty pages
# before writeback settles. Limit each native package write to synchronous
# writeback on the verified stock overlay, then restore its original setting.
managed_compact_opkg_install() (
  if [ -n "$ROOT_PREFIX" ] && [ "${PREMIER_ROUTER_HOST_TEST:-0}" = 1 ]; then
    exec "$OPKG_BIN" install "$@"
  fi
  local options
  read_mount_options() {
    awk '$5 == "/overlay" && / - ubifs \/dev\/ubi[0-9]+_[0-9]+ rw[, ]/ {
      print $NF; found = 1
    } END { exit !found }' /proc/self/mountinfo
  }
  options="$(read_mount_options)" || return 1
  case ",$options," in
    *,sync,*) exec "$OPKG_BIN" install "$@" ;;
  esac
  sync || return 1
  mount -o remount,sync /overlay || return 1
  trap 'rc=$?; trap - EXIT; sync || rc=1; mount -o remount,async /overlay || rc=1; exit "$rc"' EXIT
  trap 'exit 1' HUP INT TERM
  case ",$(read_mount_options)," in
    *,sync,*) ;;
    *) return 1 ;;
  esac
  "$OPKG_BIN" install "$@"
)

# Keep the existing 8 MiB minimum margin. Protect it even when a tar or a
# filesystem probe writes more than expected. Use actual free blocks after
# writeback instead of assuming that any particular compression ratio holds.
managed_flash_write() (
  local output="$1" floor="$2" before=0 after free
  [ ! -e "$output" ] && [ ! -L "$output" ] || exit 1
  : > "$output" || exit 1
  while :; do
    free="$(filesystem_free_bytes "$TXN_DIR")" || exit 1
    [ "$free" -ge "$((floor + 1048576))" ] || exit 1
    # BusyBox head can read past a chunk boundary on a non-seekable input.
    dd bs=1048576 count=1 iflag=fullblock >> "$output" 2>/dev/null || exit 1
    sync || exit 1
    after="$(pr_size "$output")" || exit 1
    [ "$((after - before))" -ge 1048576 ] || exit 0
    before="$after"
  done
)

managed_flash_store() (
  local output="$1" status="$MANAGED_TMP/producer.status"
  shift
  rm -f "$status"
  if ( "$@"; printf '%s\n' "$?" > "$status" ) |
    managed_flash_write "$output" 8388608 &&
    [ "$(pr_read_first "$status")" = 0 ]; then
    exit 0
  fi
  rm -f "$output"
  exit 1
)

managed_prerequisite_dir() {
  printf '%s/openwrt\n' "${MANAGED_TMP:-$TXN_DIR/downloads}"
}

managed_compact_preflight() {
  local package="$1" temporary_free memory_available minimum
  temporary_free="$(filesystem_free_bytes /tmp)" || return 1
  memory_available="$(awk '$1 == "MemAvailable:" { printf "%.0f\n", $2 * 1024 }' /proc/meminfo)" || return 1
  case "$memory_available" in ''|*[!0-9]*) return 1 ;; esac
  # opkg can materialize an inner archive in /tmp. The signed outer IPK has
  # already been staged when this test runs.
  minimum=$(($(pr_size "$package") + 12582912))
  [ "$temporary_free" -ge "$minimum" ] && [ "$memory_available" -ge "$minimum" ]
}

managed_compact_capsule() {
  managed_compact_transaction && [ "$J_SOURCE_APP_VERSION" = 0.7.9.1 ]
}

managed_capsule_decoder_verified() {
  local directory="$1"
  regular_nonsymlink_file "$directory/xz" && [ -x "$directory/xz" ] &&
    regular_nonsymlink_file "$directory/liblzma.so.5" &&
    [ "$(pr_sha256 "$directory/xz")" = f267088a4e4797df3b2dc47d9bc56a408fed3b3fccb492d6ff75736ef80f2411 ] &&
    [ "$(pr_sha256 "$directory/liblzma.so.5")" = ff3c957617d3ca8ccc44e9dece11aef897c3b9429336ce4b53254f3e99395f04 ]
}

managed_capsule_decode() {
  local directory="$1"
  regular_nonsymlink_file "$directory/xray.xz" && managed_capsule_decoder_verified "$directory" &&
    LD_LIBRARY_PATH="$directory" "$directory/xz" --format=xz --memlimit-decompress=8MiB -dc "$directory/xray.xz"
}

managed_capsule_seal() (
  local live="$1" input="${ROUTER_UI_LEGACY_XRAY_CAPSULE_DIR:-}" directory="$TXN_DIR/rollback/xray-capsule"
  local digest available
  [ -d "$input" ] && [ ! -L "$input" ] && managed_capsule_decoder_verified "$input" &&
    regular_nonsymlink_file "$live" && regular_nonsymlink_file "$input/xray.xz" &&
    [ "$(pr_size "$input/xray.xz")" -le 8388608 ] || return 1
  # This legacy layout uses a normal root-owned executable. Verify the mode
  # before choosing reconstruction rather than retaining the original inode.
  [ "$(ls -ldn "$live" | awk '{print $1 ":" $3 ":" $4}')" = '-rwxr-xr-x:0:0' ] || return 1
  digest="$(pr_sha256 "$live")" || return 1
  [ "$digest" = 2aa50ecd52551b5de2260b5f55c081c33fe5dd1ca18ebe0e10e2208174986737 ] &&
    [ "$(managed_capsule_decode "$input" | sha256sum | awk '{print $1}')" = "$digest" ] || return 1
  available="$(filesystem_free_bytes "$TXN_DIR")" || return 1
  [ "$available" -ge 9437184 ] && mkdir -m 700 "$directory" &&
    cp -p "$input/xz" "$input/liblzma.so.5" "$directory/" || return 1
  # Staging on the same UBIFS avoids carrying the capsule in RAM alongside
  # the signed target IPK and avoids counting the same recovery bytes twice.
  if ! ln "$input/xray.xz" "$directory/xray.xz" 2>/dev/null; then
    [ "$available" -ge "$((9437184 + $(pr_size "$input/xray.xz")))" ] &&
      managed_flash_store "$directory/xray.xz" cat "$input/xray.xz" || return 1
  fi
  sync
)

managed_compact_discard_provisional() {
  # These files belong only to the interrupted attempt. Its package mutation
  # was never armed, so the original runtime and older recovery are untouched.
  rm -f "$TXN_DIR/.xray-flash-probe" "$TXN_DIR/rollback/protected-state.tar.gz" \
    "$TXN_DIR/rollback/protected-state.sha256" "$TXN_DIR/rollback/legacy-files.tar.gz" \
    "$TXN_DIR/rollback/xray-original" "$TXN_DIR/rollback/xray-capsule/xz" \
    "$TXN_DIR/rollback/xray-capsule/liblzma.so.5" "$TXN_DIR/rollback/xray-capsule/xray.xz"
  rmdir "$TXN_DIR/rollback/xray-capsule" 2>/dev/null || true
}

# Preserve the existing writable UBIFS inode without storing a second copy.
# The live pathname is detached before opkg starts writing the new package.
managed_compact_seal_xray() {
  local live="${ROOT_PREFIX}/usr/bin/xray" retained="$TXN_DIR/rollback/xray-original"
  if managed_compact_capsule; then managed_capsule_seal "$live"; return $?; fi
  regular_nonsymlink_file "$live" && [ ! -e "$retained" ] && [ ! -L "$retained" ] &&
    ln "$live" "$retained" && [ "$live" -ef "$retained" ] && sync
}

managed_compact_detach_xray() {
  local live="${ROOT_PREFIX}/usr/bin/xray" retained="$TXN_DIR/rollback/xray-original"
  if managed_compact_capsule; then
    [ "$(pr_sha256 "$live")" = 2aa50ecd52551b5de2260b5f55c081c33fe5dd1ca18ebe0e10e2208174986737 ] || return 1
  else
    [ "$live" -ef "$retained" ] || return 1
  fi
  managed_verify_xray_preimage && rm "$live" && sync
}

managed_compact_restore_xray() (
  local retained="$TXN_DIR/rollback/xray-original" live="${ROOT_PREFIX}/usr/bin/xray"
  local replacement="$live.premier-recovery"
  if managed_compact_capsule; then
    if [ -e "$replacement" ] || [ -L "$replacement" ]; then
      regular_nonsymlink_file "$replacement" && rm "$replacement" || exit 1
    fi
    managed_capsule_decode "$TXN_DIR/rollback/xray-capsule" |
      managed_flash_write "$replacement" 8388608 || exit 1
    [ "$(pr_sha256 "$replacement")" = 2aa50ecd52551b5de2260b5f55c081c33fe5dd1ca18ebe0e10e2208174986737 ] &&
      chmod 0755 "$replacement" && sync && mv -f "$replacement" "$live" && sync
    exit $?
  fi
  regular_nonsymlink_file "$retained" || exit 1
  if [ -e "$replacement" ] || [ -L "$replacement" ]; then
    [ "$replacement" -ef "$retained" ] || exit 1
  else
    ln "$retained" "$replacement" || exit 1
  fi
  mv -f "$replacement" "$live" && sync
)

managed_compact_xray_proof() (
  local package="$1" manifest="$2" assets="$3" core="${4:-}" probe="$TXN_DIR/.xray-flash-probe"
  local source_manifest="$TXN_DIR/rollback/source-manifest.json" source_dir
  local companion="$assets/xray-dependency.json" expected_size expected_sha
  local forward rollback dependencies=0 file floor before during after
  expected_size="$(pr_json_get "$companion" "@.packages['aarch64_cortex-a53'].upgrade.binary_size" '.packages["aarch64_cortex-a53"].upgrade.binary_size')" || exit 1
  expected_sha="$(pr_json_get "$companion" "@.packages['aarch64_cortex-a53'].upgrade.binary_sha256" '.packages["aarch64_cortex-a53"].upgrade.binary_sha256')" || exit 1
  forward="$(candidate_extraction_bytes "$TXN_DIR/downloads" "$manifest")" || exit 1
  if [ "$J_SOURCE_TYPE" = ipk ]; then
    source_dir="$(pr_read_first "$TXN_DIR/rollback/source-known-good-path")"
    rollback="$(candidate_extraction_bytes "$source_dir" "$source_manifest")" || exit 1
  else
    rollback="$(gzip -dc "$TXN_DIR/rollback/legacy-files.tar.gz" | wc -c)" || exit 1
  fi
  for file in "$(managed_prerequisite_dir)"/*.ipk; do
    [ -f "$file" ] || continue
    dependencies=$((dependencies +
      $(tar -xzOf "$file" ./data.tar.gz | gzip -dc | wc -c) +
      $(tar -xzOf "$file" ./control.tar.gz | gzip -dc | wc -c)))
  done
  floor=$((8388608 + forward + rollback))
  # The legacy capsule proof runs after prerequisite installation. The
  # measured free blocks already account for those package writes.
  if ! managed_compact_capsule; then floor=$((floor + dependencies)); fi
  before="$(filesystem_free_bytes "$TXN_DIR")" || exit 1
  [ ! -e "$probe" ] && [ ! -L "$probe" ] || exit 1
  if [ -n "$core" ] && package_xray_preflight "$core"; then
    # The same predicate guards the actual Xray install. Reserve all app,
    # prerequisite and rollback space while retaining the verified source inode.
    [ "$before" -ge "$floor" ] || exit 1
    during="$before"
    after="$before"
  else
    trap 'rm -f "$probe"; sync' EXIT
    trap 'exit 1' HUP INT TERM
    tar -xzOf "$package" ./data.tar.gz | tar -xzOf - ./usr/bin/xray |
      managed_flash_write "$probe" "$floor" || exit 1
    [ "$(pr_size "$probe")" = "$expected_size" ] &&
      [ "$(pr_sha256 "$probe")" = "$expected_sha" ] || exit 1
    during="$(filesystem_free_bytes "$TXN_DIR")" || exit 1
    rm -f "$probe" && sync || exit 1
    after="$(filesystem_free_bytes "$TXN_DIR")" || exit 1
    [ "$before" -gt "$during" ] && [ "$after" -ge "$((before - during + floor))" ] || exit 1
  fi
  {
    printf '{"mode":"compact-ubifs","working_floor_bytes":%s,' "$floor"
    printf '"package_sha256":"%s",' "$(pr_sha256 "$package")"
    printf '"free_before_probe_bytes":%s,"free_at_probe_peak_bytes":%s,' "$before" "$during"
    printf '"probe_allocated_bytes":%s,"free_after_probe_bytes":%s,' "$((before - during))" "$after"
    printf '"app_extraction_bytes":%s,"source_rollback_extraction_bytes":%s,' "$forward" "$rollback"
    printf '"prerequisite_extraction_bytes":%s,"protected_archive_bytes":%s,"config_archive_bytes":%s}\n' \
      "$dependencies" "$(pr_size "$TXN_DIR/rollback/protected-state.tar.gz")" \
      "$(pr_size "$TXN_DIR/openwrt-configuration-recovery.tar.gz")"
  } | atomic_from_stdin "$TXN_DIR/reservation.json" || exit 1
)

# opkg's Installed-Size is an uncompressed upper bound. For the one exact
# Xray IPK on stock UBIFS, consume the stronger local allocation proof rather
# than blocking on opkg's generic metadata. Recheck free space on both sides
# of the write. Other packages keep opkg's own space check.
managed_compact_xray_room() {
  local package="$1" phase="$2" reservation="$TXN_DIR/reservation.json" floor allocated available
  regular_nonsymlink_file "$reservation" &&
    [ "$(pr_json_get "$reservation" '@.mode' '.mode')" = compact-ubifs ] &&
    [ "$(pr_json_get "$reservation" '@.package_sha256' '.package_sha256')" = "$(pr_sha256 "$package")" ] ||
    return 1
  floor="$(pr_json_get "$reservation" '@.working_floor_bytes' '.working_floor_bytes')" || return 1
  allocated="$(pr_json_get "$reservation" '@.probe_allocated_bytes' '.probe_allocated_bytes')" || return 1
  case "$floor:$allocated" in *[!0-9:]*) return 1 ;; esac
  [ -n "$floor" ] && [ -n "$allocated" ] && [ "$floor" -ge 8388608 ] && [ "$allocated" -gt 0 ] || return 1
  sync || return 1
  available="$(filesystem_free_bytes "$TXN_DIR")" || return 1
  if [ "$phase" = before ]; then floor=$((floor + allocated)); fi
  [ "$available" -ge "$floor" ]
}

# The flash proof holds the original executable and a candidate executable
# simultaneously. Release the package service's running inode before opkg
# replaces it, and before rollback restores the original. Independent Xray
# services using a different executable retain their state.
managed_compact_xray_quiesce() {
  local link executable
  if service_is_running xray; then
    "${ROOT_PREFIX}/etc/init.d/xray" stop >> "$LOG_FILE" 2>&1 || return 1
  fi
  for link in /proc/[0-9]*/exe; do
    executable="$(readlink "$link" 2>/dev/null)" || continue
    case "$executable" in /usr/bin/xray|'/usr/bin/xray (deleted)') return 1 ;; esac
  done
}

managed_xray_asset() {
  local assets="$1" manifest="$2" companion arch object package version size digest
  companion="$assets/xray-dependency.json"
  regular_nonsymlink_file "$companion" &&
    regular_nonsymlink_file "$companion.sig" &&
    [ "$(pr_size "$companion")" -le 65536 ] &&
    [ "$(pr_size "$companion.sig")" -le 4096 ] &&
    pr_verify_signature "$companion" "$companion.sig" "$PR_TRUSTED_PUBLIC_KEY" || return 1
  [ "$(pr_json_get "$companion" '@.schema_version' '.schema_version')" = 1 ] &&
    [ "$(pr_json_get "$companion" '@.kind' '.kind')" = router-ui-xray-dependency ] &&
    [ "$(pr_json_get "$companion" '@.candidate_manifest_sha256' '.candidate_manifest_sha256')" = "$(pr_sha256 "$manifest")" ] &&
    [ "$(pr_json_get "$companion" '@.source_commit' '.source_commit')" = "$(pr_json_get "$manifest" '@.source_commit' '.source_commit')" ] ||
    return 1
  case "$(pr_detect_target):$(uname -m)" in
    x86/64:x86_64) arch=x86_64 ;;
    mediatek/filogic:aarch64) arch=aarch64_cortex-a53 ;;
    *) return 1 ;;
  esac
  object="packages['$arch'].upgrade"
  version="$(pr_json_get "$companion" '@.xray_version' '.xray_version')"
  [ "$version" = 26.11.9-r1 ] || return 1
  package="$assets/xray-core_${version}_$arch.ipk"
  [ "$(pr_json_get "$companion" "@.$object.filename" ".packages[\"$arch\"].upgrade.filename")" = "${package##*/}" ] ||
    return 1
  size="$(pr_json_get "$companion" "@.$object.size" ".packages[\"$arch\"].upgrade.size")"
  digest="$(pr_json_get "$companion" "@.$object.sha256" ".packages[\"$arch\"].upgrade.sha256")"
  regular_nonsymlink_file "$package" &&
    pr_validate_ipk "$package" xray-core "$version" "$arch" "$size" "$digest" || return 1
  printf '%s\n' "$package"
}

managed_xray_paths() {
  printf '%s\n' \
    /usr/bin/xray /usr/local/bin/xray-latest /etc/init.d/xray /etc/init.d/xray-exit-st \
    /etc/rc.d/S99xray /lib/upgrade/keep.d/xray-core /usr/share/licenses/xray-core/LICENSE \
    /etc/init.d/md0_cascade_home /etc/rc.d/S94md0_cascade_home /etc/rc.d/K09md0_cascade_home \
    /etc/rc.d/S95xray-exit-st /etc/rc.d/K10xray-exit-st \
    /usr/lib/opkg/info/xray-core.control /usr/lib/opkg/info/xray-core.list \
    /usr/lib/opkg/info/xray-core.conffiles /usr/lib/opkg/info/xray-core.prerm \
    /usr/lib/opkg/info/xray-core.postinst
}

managed_xray_preflight() (
  local package="$1" status list info item expected dir dep
  status="$("$OPKG_BIN" status xray-core)" || return 1
  printf '%s\n' "$status" | grep -q '^Status:.* installed$' || return 1
  case "$(printf '%s\n' "$status" | sed -n 's/^Version: //p')" in
    25.1.30-r1|26.11.9-r1) ;;
    *) return 1 ;;
  esac
  [ "$(pr_ipk_field "$package" Depends)" = 'libc, ca-bundle' ] || return 1
  for dep in libc ca-bundle; do
    "$OPKG_BIN" status "$dep" | grep -q '^Status:.* installed$' || return 1
  done
  list="${ROOT_PREFIX}/usr/lib/opkg/info/xray-core.list"
  regular_nonsymlink_file "$list" &&
    regular_nonsymlink_file "${ROOT_PREFIX}/usr/bin/xray" &&
    regular_nonsymlink_file "${ROOT_PREFIX}/etc/config/xray" &&
    [ ! -e "${ROOT_PREFIX}/etc/config/xray-opkg" ] && [ ! -L "${ROOT_PREFIX}/etc/config/xray-opkg" ] ||
    return 1
  while IFS= read -r item; do
    case "$item" in
      /etc/config/xray|/etc/xray/config.json.example|/etc/init.d/xray|/lib/upgrade/keep.d/xray-core|/usr/bin/xray|/usr/share/licenses/xray-core/LICENSE) ;;
      *) return 1 ;;
    esac
  done < "$list"
  for info in "${ROOT_PREFIX}/usr/lib/opkg/info/xray-core."*; do
    item="${info#"$ROOT_PREFIX"}"
    managed_xray_paths | grep -Fqx "$item" && regular_nonsymlink_file "$info" || return 1
  done
  # The signed package may only introduce files accounted for by the preimage.
  dir="$(mktemp -d "$TXN_DIR/.xray-package.XXXXXX")" || return 1
  trap 'rm -rf "$dir"' EXIT
  trap 'exit 1' HUP INT TERM
  tar -xzOf "$package" ./data.tar.gz | tar -tzf - > "$dir/paths" || return 1
  expected="$(sed -e 's#^\./#/#' -e '/\/$/d' "$dir/paths" | LC_ALL=C sort)"
  [ "$expected" = "$(printf '%s\n' /etc/config/xray /etc/init.d/xray /etc/xray/config.json.example \
    /lib/upgrade/keep.d/xray-core /usr/bin/xray /usr/share/licenses/xray-core/LICENSE)" ] || return 1
  tar -xzOf "$package" ./data.tar.gz |
    tar -xzOf - ./etc/xray/config.json.example > "$dir/config.example" &&
    cmp -s "$dir/config.example" "${ROOT_PREFIX}/etc/xray/config.json.example"
)

managed_xray_apply() {
  local package="$1" core="$2" manifest="${3:-}" assets="${4:-}"
  local running enabled pending expected archive_default
  # The subscription repair has no Xray changes when the signed dependency
  # is already installed. Leave its existing services and package untouched.
  if package_xray_preflight "$core"; then
    return 0
  fi
  read -r _ enabled running < "$TXN_DIR/rollback/xray-runtime" || return 1
  if grep -Eq '^xray-transparent (true|false) true$' "$TXN_DIR/rollback/services"; then
    vpn_guard_arm install || return 1
  fi
  set -- --nodeps --force-reinstall
  if managed_compact_transaction; then
    if managed_compact_capsule; then
      # The verified compressed recovery artifact is already durable and the
      # boot rollback is armed. Prove allocation after freeing the old inode.
      managed_compact_xray_quiesce && managed_compact_detach_xray || return 1
      managed_compact_xray_proof "$package" "$manifest" "$assets" || return 1
    else
      # A zero-allocation receipt permits no Xray write. If the installed
      # runtime no longer matches, fail before stopping or detaching it.
      managed_compact_xray_room "$package" before || return 1
      managed_compact_xray_quiesce && managed_compact_detach_xray || return 1
    fi
    managed_compact_xray_room "$package" before || return 1
    IPKG_NO_SCRIPT=1 managed_compact_opkg_install "$@" --force-space "$package" >> "$LOG_FILE" 2>&1 &&
      managed_compact_xray_room "$package" after || return 1
  else
    IPKG_NO_SCRIPT=1 "$OPKG_BIN" install "$@" "$package" >> "$LOG_FILE" 2>&1 || return 1
  fi
  test_boundary after-xray-core || return 1
  package_xray_preflight "$core" || return 1
  archive_default="$TXN_DIR/rollback/xray-package-default"
  tar -xzOf "$package" ./data.tar.gz | tar -xzOf - ./etc/config/xray > "$archive_default" || return 1
  expected="$(pr_sha256 "$archive_default")"
  rm -f "$archive_default"
  pending="${ROOT_PREFIX}/etc/config/xray-opkg"
  if [ -e "$pending" ] || [ -L "$pending" ]; then
    regular_nonsymlink_file "$pending" && [ "$(pr_sha256 "$pending")" = "$expected" ] &&
      rm "$pending" || return 1
  fi
  if [ "$enabled" = true ]; then
    "${ROOT_PREFIX}/etc/init.d/xray" enable >/dev/null 2>&1 || return 1
  else
    "${ROOT_PREFIX}/etc/init.d/xray" disable >/dev/null 2>&1 || return 1
  fi
  if [ "$running" = true ]; then
    "${ROOT_PREFIX}/etc/init.d/xray" restart >/dev/null 2>&1
  else
    "${ROOT_PREFIX}/etc/init.d/xray" stop >/dev/null 2>&1
  fi
}

# Maintenance prerequisites may only add a bounded set of OpenWrt utility
# packages. Verify the retained indexes against the device's OpenWrt keys.
managed_prerequisites_plan() (
  local inputs="${ROUTER_UI_OPENWRT_ASSET_DIR:-}" manifest="$1" assets="$2"
  local work rollback="$TXN_DIR/rollback" arch repo name index record
  local version filename size sha path field dep deps control expected_kernel
  local repositories='base packages'
  local packages='zlib libelf1 libbpf1 ip-full libnetfilter-cttimeout1 libnetfilter-cthelper0 libnetfilter-queue1 conntrack coreutils coreutils-base64 coreutils-nohup flock'
  if managed_compact_capsule; then
    repositories="$repositories kmods"
    packages="libnfnetlink0 kmod-nf-conntrack-netlink libnetfilter-conntrack3 $packages"
  fi
  work="$(managed_prerequisite_dir)"
  dependencies_installed "$manifest" "$assets" && return 0
  [ -d "$inputs" ] && [ ! -L "$inputs" ] || return 1
  case "$(pr_detect_target):$(uname -m)" in
    x86/64:x86_64) arch=x86_64 ;;
    mediatek/filogic:aarch64) arch=aarch64_cortex-a53 ;;
    *) return 1 ;;
  esac
  mkdir "$work" || return 1
  for repo in $repositories; do
    for filename in Packages Packages.sig; do
      path="$inputs/$repo/$filename"
      regular_nonsymlink_file "$path" &&
        [ "$(pr_size "$path")" -le 4194304 ] &&
        cp "$path" "$work/$repo.$filename" || return 1
    done
    usign -q -V -P "${ROOT_PREFIX}/etc/opkg/keys" -m "$work/$repo.Packages" \
      -x "$work/$repo.Packages.sig" || return 1
  done
  : > "$work/package-order"
  : > "$rollback/openwrt-package-paths"
  set --
  for name in $packages; do
    if "$OPKG_BIN" status "$name" | grep -q '^Status:.* installed$'; then
      continue
    fi
    case "$name" in
      zlib|libelf1|libbpf1|ip-full|flock|libnfnetlink0|libnetfilter-conntrack3) repo=base ;;
      kmod-nf-conntrack-netlink) repo=kmods ;;
      *) repo=packages ;;
    esac
    index="$work/$repo.Packages"
    record="$(awk -v wanted="$name" '
      BEGIN { RS=""; FS="\n" }
      {
        name=version=filename=size=sha=""
        for (i=1; i<=NF; i++) {
          if ($i ~ /^Package: /) name=substr($i,10)
          if ($i ~ /^Version: /) version=substr($i,10)
          if ($i ~ /^Filename: /) filename=substr($i,11)
          if ($i ~ /^Size: /) size=substr($i,7)
          if ($i ~ /^SHA256sum: /) sha=substr($i,12)
        }
        if (name == wanted) { count++; print version, filename, size, sha }
      }
      END { if (count != 1) exit 1 }
    ' "$index")" || return 1
    read -r version filename size sha <<VALUES
$record
VALUES
    [ "$filename" = "${name}_${version}_$arch.ipk" ] && pr_safe_asset_name "$filename" || return 1
    path="$inputs/$repo/$filename"
    regular_nonsymlink_file "$path" &&
      [ "$(pr_size "$path")" -le 2097152 ] &&
      pr_validate_ipk "$path" "$name" "$version" "$arch" "$size" "$sha" &&
      cp "$path" "$work/$filename" &&
      pr_validate_ipk "$work/$filename" "$name" "$version" "$arch" "$size" "$sha" || return 1
    deps="$(pr_ipk_field "$work/$filename" Depends | tr ',' '\n')"
    while IFS= read -r field; do
      dep="$(printf '%s\n' "$field" | awk '{$1=$1;print}')"
      case "$name:$dep" in
        'kmod-nf-conntrack-netlink:kernel (='*')')
          expected_kernel="$(printf '%s\n' "$dep" | sed -n 's/^kernel (=\([0-9a-zA-Z._~-]*\))$/\1/p')"
          [ -n "$expected_kernel" ] &&
            [ "$("$OPKG_BIN" status kernel | sed -n 's/^Version: //p')" = "$expected_kernel" ] || return 1
          dep=kernel
          ;;
      esac
      case "$dep" in ''|*[!0-9a-zA-Z+_.-]*) return 1 ;; esac
      "$OPKG_BIN" status "$dep" | grep -q '^Status:.* installed$' ||
        awk -v name="$dep" '$1 == name { found=1 } END { exit !found }' "$work/package-order" || return 1
    done <<VALUES
$deps
VALUES
    control="$(pr_ipk_field "$work/$filename" Alternatives)"
    case "$name:$control" in
      ip-full:300:/sbin/ip:/usr/libexec/ip-full) printf '%s\n' /sbin/ip ;;
      coreutils-base64:300:/bin/base64:/usr/libexec/base64-coreutils) printf '%s\n' /bin/base64 ;;
      coreutils-nohup:300:/usr/bin/nohup:/usr/libexec/nohup-coreutils) printf '%s\n' /usr/bin/nohup ;;
      flock:200:/usr/bin/flock:/usr/bin/util-linux-flock) printf '%s\n' /usr/bin/flock ;;
      *:) ;;
      *) return 1 ;;
    esac >> "$rollback/openwrt-package-paths"
    tar -xzOf "$work/$filename" ./data.tar.gz > "$work/members.data" &&
      tar -tzf "$work/members.data" > "$work/members.list" || return 1
    while IFS= read -r path; do
      path="${path#./}"
      case "$path" in
        ''|*/) continue ;;
        *..*|*[!a-zA-Z0-9_./+-]*) return 1 ;;
      esac
      case "$name:$path" in
        kmod-nf-conntrack-netlink:etc/modules.d/nf-conntrack-netlink|kmod-nf-conntrack-netlink:lib/modules/"$(uname -r)"/nf_conntrack_netlink.ko)
          printf '/%s\n' "$path" ;;
        *:usr/lib/*|*:usr/libexec/*|*:usr/sbin/*|*:usr/bin/util-linux-flock) printf '/%s\n' "$path" ;;
        *) return 1 ;;
      esac
    done < "$work/members.list" >> "$rollback/openwrt-package-paths" || return 1
    rm -f "$work/members.data" "$work/members.list"
    for field in control list preinst postinst prerm postrm conffiles; do
      printf '/usr/lib/opkg/info/%s.%s\n' "$name" "$field"
    done >> "$rollback/openwrt-package-paths"
    set -- "$@" "$work/$filename"
    printf '%s %s\n' "$name" "$filename" >> "$work/package-order"
  done
  [ "$#" -gt 0 ] &&
    "$OPKG_BIN" --noaction install "$@" >> "$LOG_FILE" 2>&1 &&
    PR_MANAGED_DEPENDENCY_PLAN="$work/package-order" dependencies_installed "$manifest" "$assets"
)

managed_prerequisites_apply() {
  local work name filename
  work="$(managed_prerequisite_dir)"
  [ -e "$work/package-order" ] || return 0
  while read -r name filename; do
    "$OPKG_BIN" install --nodeps "$work/$filename" >> "$LOG_FILE" 2>&1 || return 1
    test_boundary "after-dependency-$name" || return 1
  done < "$work/package-order"
}

managed_verify_xray_preimage() (
  local rollback="$TXN_DIR/rollback" path expected actual
  for path in /usr/bin/xray /usr/local/bin/xray-latest /usr/lib/opkg/status; do
    expected="$(awk -v path="$path" '$1 == "file" && $4 == path { print $3 }' "$rollback/protected-source.fingerprint")"
    if [ -z "$expected" ] && [ "$path" = /usr/local/bin/xray-latest ] &&
      [ ! -e "${ROOT_PREFIX}$path" ] && [ ! -L "${ROOT_PREFIX}$path" ]; then
      continue
    fi
    [ "${#expected}" = 64 ] || return 1
    if [ "$path" = /usr/bin/xray ] && managed_compact_transaction; then
      if managed_compact_capsule; then
        actual="$(managed_capsule_decode "$rollback/xray-capsule" | sha256sum | awk '{print $1}')"
      else
        regular_nonsymlink_file "$rollback/xray-original" || return 1
        actual="$(pr_sha256 "$rollback/xray-original")"
      fi
    else
      actual="$(tar -xzOf "$rollback/protected-state.tar.gz" "${path#/}" | sha256sum | awk '{ print $1 }')"
    fi
    [ "$actual" = "$expected" ] || return 1
  done
)
