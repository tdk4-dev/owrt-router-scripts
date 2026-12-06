#!/bin/sh
# Included in the signed update library. A managed migration uses this device's
# installed files as its Xray rollback source.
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
  tar -xzOf "$package" ./data.tar.gz > "$dir/data.tar.gz" &&
    tar -tzf "$dir/data.tar.gz" > "$dir/paths" || return 1
  expected="$(sed -e 's#^\./#/#' -e '/\/$/d' "$dir/paths" | LC_ALL=C sort)"
  [ "$expected" = "$(printf '%s\n' /etc/config/xray /etc/init.d/xray /etc/xray/config.json.example \
    /lib/upgrade/keep.d/xray-core /usr/bin/xray /usr/share/licenses/xray-core/LICENSE)" ] || return 1
  tar -xzOf "$dir/data.tar.gz" ./etc/xray/config.json.example > "$dir/config.example" &&
    cmp -s "$dir/config.example" "${ROOT_PREFIX}/etc/xray/config.json.example"
)

managed_xray_apply() {
  local package="$1" core="$2" running enabled pending expected archive_default
  # The subscription repair has no Xray changes when the signed dependency
  # is already installed. Leave its existing services and package untouched.
  if package_xray_preflight "$core"; then
    return 0
  fi
  read -r _ enabled running < "$TXN_DIR/rollback/xray-runtime" || return 1
  if grep -Eq '^xray-transparent (true|false) true$' "$TXN_DIR/rollback/services"; then
    vpn_guard_arm install || return 1
  fi
  IPKG_NO_SCRIPT=1 "$OPKG_BIN" install --nodeps --force-reinstall "$package" >> "$LOG_FILE" 2>&1 ||
    return 1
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
  local work="$TXN_DIR/downloads/openwrt" rollback="$TXN_DIR/rollback" arch repo name index record
  local version filename size sha path field dep deps control
  dependencies_installed "$manifest" "$assets" && return 0
  [ -d "$inputs" ] && [ ! -L "$inputs" ] || return 1
  case "$(pr_detect_target):$(uname -m)" in
    x86/64:x86_64) arch=x86_64 ;;
    mediatek/filogic:aarch64) arch=aarch64_cortex-a53 ;;
    *) return 1 ;;
  esac
  mkdir "$work" || return 1
  for repo in base packages; do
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
  for name in zlib libelf1 libbpf1 ip-full libnetfilter-cttimeout1 libnetfilter-cthelper0 \
    libnetfilter-queue1 conntrack coreutils coreutils-base64 coreutils-nohup flock; do
    if "$OPKG_BIN" status "$name" | grep -q '^Status:.* installed$'; then
      continue
    fi
    case "$name" in
      zlib|libelf1|libbpf1|ip-full|flock) repo=base ;;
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
        usr/lib/*|usr/libexec/*|usr/sbin/*|usr/bin/util-linux-flock) printf '/%s\n' "$path" ;;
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
  local work="$TXN_DIR/downloads/openwrt" name filename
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
    actual="$(tar -xzOf "$rollback/protected-state.tar.gz" "${path#/}" | sha256sum | awk '{ print $1 }')"
    [ "$actual" = "$expected" ] || return 1
  done
)
