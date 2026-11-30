#!/bin/sh
# Run on OpenWrt with the trusted signer public key and both offline manifests.
set -eu
umask 077

fail() { printf 'Xray dependency: %s\n' "$*" >&2; exit 1; }
sha() { sha256sum "$1" | awk '{print $1}'; }
get() { jsonfilter -i "$manifest" -e "$1"; }
current_version() { opkg status xray-core | sed -n 's/^Version: //p'; }
safe_file() { [ -f "$1" ] && [ ! -L "$1" ]; }

action="${1:-}"
[ "$#" -eq 4 ] || fail "usage: $0 upgrade|rollback X_RAY_ASSETS UI_MANIFEST TRUSTED_PUBLIC_KEY"
case "$action" in upgrade|rollback) ;; *) fail "invalid action" ;; esac
directory="$2"
candidate="$3"
key="$4"
manifest="$directory/xray-dependency.json"
for file in "$manifest" "$manifest.sig" "$candidate" "$candidate.sig" "$key"; do
  safe_file "$file" || fail "missing regular manifest, signature or public key"
done
usign -q -V -m "$candidate" -x "$candidate.sig" -p "$key" &&
  usign -q -V -m "$manifest" -x "$manifest.sig" -p "$key" || fail "signature verification failed"
case "$(jsonfilter -i "$candidate" -e '@.app_version')" in
  0.7.12-rc.1|0.7.12-rc.2) ;;
  *) fail "unsupported Router UI candidate" ;;
esac

[ "$(get '@.candidate_manifest_sha256')" = "$(sha "$candidate")" ] &&
  [ "$(get '@.kind')" = router-ui-xray-dependency ] &&
  [ "$(get '@.schema_version')" = 1 ] &&
  [ "$(jsonfilter -i "$candidate" -e '@.channel')" = candidate ] || fail "candidate manifest binding mismatch"

# Read identifiers without sourcing /etc/openwrt_release.
target="$(sed -n "s/^DISTRIB_TARGET='\([^']*\)'$/\1/p" /etc/openwrt_release)"
arch="$(sed -n "s/^DISTRIB_ARCH='\([^']*\)'$/\1/p" /etc/openwrt_release)"
case "$target:$arch" in
  x86/64:x86_64|mediatek/filogic:aarch64_cortex-a53) ;;
  *) fail "unsupported target or architecture" ;;
esac
base="@.packages['$arch']"
[ "$(get "$base.target")" = "$target" ] || fail "target mismatch"
new_version="$(get '@.xray_version')"
old_version="$(get '@.rollback_version')"
[ "$new_version:$old_version" = '26.11.9-r1:25.1.30-r1' ] || fail "unsupported Xray identity"

# Verify both package bytes before any mutation so the fallback is available.
for role in upgrade rollback; do
  case "$role" in upgrade) version="$new_version" ;; rollback) version="$old_version" ;; esac
  filename="$(get "$base.$role.filename")"
  file="$directory/$filename"
  [ "$filename" = "xray-core_${version}_$arch.ipk" ] && safe_file "$file" &&
    [ "$(get "$base.$role.sha256")" = "$(sha "$file")" ] &&
    [ "$(get "$base.$role.size")" = "$(wc -c < "$file" | tr -d ' ')" ] ||
    fail "IPK identity or integrity failure for $role"
done

old="$directory/xray-core_${old_version}_$arch.ipk"
new="$directory/xray-core_${new_version}_$arch.ipk"
installed="$(current_version)"
case "$action" in
  upgrade) wanted="$new_version"; source="$old_version"; package="$new"; source_role=rollback ;;
  rollback) wanted="$old_version"; source="$new_version"; package="$old"; source_role=upgrade ;;
esac
app="$(cat /usr/share/vpn-ui/version)"
[ "$app" = 0.7.11 ] || fail "establish the published Router UI 0.7.11 baseline before this dependency operation"
wanted_sha="$(get "$base.$action.binary_sha256")"
if [ "$installed" = "$wanted" ] && [ "$(sha /usr/bin/xray)" = "$wanted_sha" ]; then
  printf 'Xray %s already verified on %s\n' "$wanted" "$target"
  exit 0
fi
[ "$installed" = "$source" ] &&
  [ "$(sha /usr/bin/xray)" = "$(get "$base.$source_role.binary_sha256")" ] ||
  fail "installed Xray is outside the signed upgrade/rollback pair"

# Budget for the complete replacement byte stream while the previous inode
# can still exist. Keep the compressed inputs on a different filesystem.
need="$(get "$base.$action.binary_size")"
printf '%s\n' "$need" | grep -Eq '^[0-9]{1,9}$' || fail "invalid unpacked size"
required_kib="$(( (need + 1023) / 1024 + 1024 ))"
available_kib="$(df -Pk /overlay | awk 'END {print $4}')"
[ "$available_kib" -ge "$required_kib" ] ||
  fail "overlay has ${available_kib} KiB free, needs ${required_kib} KiB"
if [ "$action" = upgrade ]; then
  old_size="$(get "$base.rollback.binary_size")"
  # Space after replacing the old executable must still accommodate its exact rollback.
  projected_kib="$((available_kib - (need - old_size + 1023) / 1024))"
  rollback_kib="$(((old_size + 1023) / 1024 + 1024))"
  [ "$projected_kib" -ge "$rollback_kib" ] || fail "overlay cannot reserve the exact Xray rollback"
fi

config=/etc/config/xray
pending="$config-opkg"
config_before="$(sha "$config")"
safe_file "$config" || fail "Xray conffile is missing or unsafe"
[ ! -e "$pending" ] && [ ! -L "$pending" ] || fail "resolve the existing Xray conffile artifact first"
package_default_hash="$(tar -xzOf "$package" ./data.tar.gz |
  tar -xzOf - ./etc/config/xray | sha256sum | awk '{print $1}')"

if [ "$action" = upgrade ]; then
  opkg install "$package" || {
    opkg install --force-reinstall --force-downgrade "$old" ||
      fail "installation and exact dependency recovery both failed"
    fail "installation failed; original dependency was reinstalled"
  }
else
  opkg install --force-downgrade "$package" || fail "original dependency could not be reinstalled"
fi
[ "$(current_version)" = "$wanted" ] && [ "$(sha /usr/bin/xray)" = "$wanted_sha" ] &&
  [ "$(sha "$config")" = "$config_before" ] ||
  fail "installed Xray dependency or conffile identity check failed"
if [ -e "$pending" ]; then
  safe_file "$pending" && [ "$(sha "$pending")" = "$package_default_hash" ] ||
    fail "unexpected Xray conffile artifact"
  rm "$pending"
fi
printf 'Installed and verified Xray %s on %s\n' "$wanted" "$target"
