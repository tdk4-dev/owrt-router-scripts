#!/bin/sh
# Run on OpenWrt with the trusted signer public key and both offline manifests.
set -eu
umask 077

# MAINTENANCE_GUARD_LIBRARY
if ! command -v vpn_guard_arm >/dev/null 2>&1; then
  . "$(dirname "$0")/../luci-vpn-ui/files/usr/libexec/premier-router/maintenance-guard.sh"
fi

# LEGACY_VPN_GATE_LIBRARY
if ! command -v legacy_gate_install >/dev/null 2>&1; then
  . "$(dirname "$0")/legacy-vpn-gate.sh"
fi

fail() { printf 'Xray dependency: %s\n' "$*" >&2; exit 1; }
sha() { sha256sum "$1" | awk '{print $1}'; }
get() { jsonfilter -i "$manifest" -e "$1"; }
current_version() { opkg status xray-core | sed -n 's/^Version: //p'; }
safe_file() { [ -f "$1" ] && [ ! -L "$1" ]; }

action="${1:-}"
[ "$#" -eq 4 ] || fail "usage: $0 upgrade|rollback X_RAY_ASSETS UI_MANIFEST TRUSTED_PUBLIC_KEY"
case "$action" in upgrade|rollback) ;; *) fail "invalid action" ;; esac
inputs="$2"
candidate_input="$3"
key_input="$4"
directory="$(mktemp -d /tmp/premier-xray-dependency.XXXXXX)" || fail "could not allocate private staging"
trap 'rm -rf "$directory"' EXIT
trap 'exit 1' HUP INT TERM
manifest="$directory/xray-dependency.json"
candidate="$directory/router-release-manifest.json"
key="$directory/trusted.pub"

copy_input() {
  local input="$1" output="$2" limit="$3"
  safe_file "$input" && head -c "$((limit + 1))" "$input" > "$output" &&
    [ "$(wc -c < "$output" | tr -d ' ')" -le "$limit" ]
}
copy_input "$inputs/xray-dependency.json" "$manifest" 65536 &&
  copy_input "$inputs/xray-dependency.json.sig" "$manifest.sig" 4096 &&
  copy_input "$candidate_input" "$candidate" 65536 &&
  copy_input "$candidate_input.sig" "$candidate.sig" 4096 &&
  copy_input "$key_input" "$key" 4096 || fail "invalid manifest, signature or public key"
usign -q -V -m "$candidate" -x "$candidate.sig" -p "$key" &&
  usign -q -V -m "$manifest" -x "$manifest.sig" -p "$key" || fail "signature verification failed"
app_version="$(jsonfilter -i "$candidate" -e '@.app_version')"
channel="$(jsonfilter -i "$candidate" -e '@.channel')"
case "$app_version:$channel" in
  0.7.12:stable|0.7.12-rc.1:candidate|0.7.12-rc.2:candidate) ;;
  *) fail "unsupported Router UI release identity" ;;
esac
[ "$(get '@.candidate_manifest_sha256')" = "$(sha "$candidate")" ] &&
  [ "$(get '@.kind')" = router-ui-xray-dependency ] &&
  [ "$(get '@.schema_version')" = 1 ] &&
  [ "$(get '@.source_commit')" = "$(jsonfilter -i "$candidate" -e '@.source_commit')" ] ||
  fail "release manifest binding mismatch"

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

# Bound and verify both private copies before consuming either package.
upgrade_bytes="$(get "$base.upgrade.size")"
rollback_bytes="$(get "$base.rollback.size")"
for size in "$upgrade_bytes" "$rollback_bytes"; do
  printf '%s\n' "$size" | grep -Eq '^[1-9][0-9]{0,7}$' || fail "invalid signed package size"
done
staging_kib="$(df -Pk "$directory" | awk 'END {print $4}')"
[ "$staging_kib" -ge "$(((upgrade_bytes + rollback_bytes + 1023) / 1024 + 1024))" ] ||
  fail "not enough temporary space for both verified packages"
for role in upgrade rollback; do
  case "$role" in upgrade) version="$new_version"; size="$upgrade_bytes" ;; rollback) version="$old_version"; size="$rollback_bytes" ;; esac
  filename="$(get "$base.$role.filename")"
  file="$directory/$filename"
  [ "$filename" = "xray-core_${version}_$arch.ipk" ] &&
    copy_input "$inputs/$filename" "$file" "$size" &&
    [ "$(get "$base.$role.sha256")" = "$(sha "$file")" ] &&
    [ "$size" = "$(wc -c < "$file" | tr -d ' ')" ] ||
    fail "IPK identity or integrity failure for $role"
done

# Share the default Router UI updater lock. None of the operations below takes
# the application lock again, so opkg still manages its own separate lock.
update_root=/root/premier-router-updates
[ -d "$update_root" ] && [ ! -L "$update_root" ] &&
  [ ! -L "$update_root/update.lock.guard" ] || fail "unsafe or missing updater state"
exec 9>>"$update_root/update.lock.guard"
flock -xn 9 || fail "another Router UI update or dependency operation is running"
active="$update_root/active-transaction"
if [ -e "$active" ] || [ -L "$active" ]; then
  safe_file "$active" || fail "unsafe updater transaction pointer"
  transaction="$(sed -n '1p' "$active")"
  printf '%s\n' "$transaction" | grep -Eq '^[0-9]{8}T[0-9]{6}Z-[0-9a-f]{16}$' ||
    fail "invalid updater transaction pointer"
  status_file="$update_root/$transaction/state.json"
  safe_file "$status_file" || fail "missing updater journal"
  case "$(jsonfilter -i "$status_file" -e '@.state')" in
    committed|rolled_back|failed_before_mutation) ;;
    *) fail "finish pending Router UI reboot validation or recovery first" ;;
  esac
fi

xray_running() { /etc/init.d/xray running >/dev/null 2>&1; }
transparent_running() {
  [ "$(nft list chain inet xray_transparent tproxy_prerouting 2>/dev/null |
    grep -c 'tproxy.*:12345')" -ge 2 ] &&
    nft list chain inet xray_transparent dns_prerouting 2>/dev/null | grep -q 'redirect to :53' &&
    ip -4 rule show 2>/dev/null | grep -Eq 'fwmark (0x0*1|1)(/0xffffffff)? .*lookup 100' &&
    ip -4 route show table 100 2>/dev/null | grep -Eq '^local (default|0\.0\.0\.0/0) dev lo( |$)'
}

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
source_sha="$(get "$base.$source_role.binary_sha256")"
current_hash=""
if [ -e /usr/bin/xray ] || [ -L /usr/bin/xray ]; then
  safe_file /usr/bin/xray || fail "unsafe installed Xray executable"
  current_hash="$(sha /usr/bin/xray)"
fi
config=/etc/config/xray
pending="$config-opkg"
safe_file "$config" || fail "Xray conffile is missing or unsafe"
config_before="$(sha "$config")"
guard_state=/etc/premier-router/xray-dependency-state
pair_hash="$(sha "$manifest")"
guarded=false
if [ -e "$guard_state" ] || [ -L "$guard_state" ]; then
  safe_file "$guard_state" || fail "unsafe forwarding guard state"
  read -r previous_pair previous_config was_xray was_tproxy extra < "$guard_state" ||
    fail "could not read forwarding guard state"
  [ "$previous_pair:$previous_config:$extra" = "$pair_hash:$config_before:" ] ||
    fail "a prior dependency operation requires its exact signed pair and conffile"
  case "$was_xray:$was_tproxy" in 0:0|1:0|0:1|1:1) ;; *) fail "invalid forwarding guard state" ;; esac
  guarded=true
fi

if [ "$installed" = "$wanted" ] && [ "$current_hash" = "$wanted_sha" ]; then
  replace=false
else
  # A persisted guard without an operation record is a preparation interrupted
  # before package mutation. The exact pre-mutation ELF check still applies.
  if [ "$guarded" = false ]; then
    [ "$installed" = "$source" ] && [ "$current_hash" = "$source_sha" ] ||
      fail "installed Xray is outside the signed upgrade/rollback pair"
  fi
  # Only an operation that saved this exact signed pair and conffile may
  # recover a partially written package whose version or ELF is incomplete.
  replace=true
fi

# Budget for the complete replacement byte stream while the previous inode
# can still exist. Keep the compressed inputs on a different filesystem.
if [ "$replace" = true ]; then
  need="$(get "$base.$action.binary_size")"
  printf '%s\n' "$need" | grep -Eq '^[0-9]{1,9}$' || fail "invalid unpacked size"
  required_kib="$(( (need + 1023) / 1024 + 1024 ))"
  sync
  available_kib="$(df -Pk /overlay | awk 'END {print $4}')"
  [ "$available_kib" -ge "$required_kib" ] ||
    fail "overlay has ${available_kib} KiB free, needs ${required_kib} KiB"
  if [ "$action" = upgrade ]; then
    old_size="$(get "$base.rollback.binary_size")"
    printf '%s\n' "$old_size" | grep -Eq '^[0-9]{1,9}$' || fail "invalid rollback size"
    projected_kib="$((available_kib - (need - old_size + 1023) / 1024))"
    rollback_kib="$(((old_size + 1023) / 1024 + 1024))"
    [ "$projected_kib" -ge "$rollback_kib" ] || fail "overlay cannot reserve the exact Xray rollback"
  fi
fi
tar -xzOf "$package" ./data.tar.gz |
  tar -xzOf - ./etc/config/xray > "$directory/default-xray" &&
  [ -s "$directory/default-xray" ] || fail "invalid package conffile"
package_default_hash="$(sha "$directory/default-xray")"
rm "$directory/default-xray"
clean_conffile_artifact() {
  [ ! -L "$pending" ] || return 1
  [ -e "$pending" ] || return 0
  safe_file "$pending" && [ "$(sha "$pending")" = "$1" ] && rm "$pending"
}
if [ "$guarded" = false ] && [ "$replace" = true ]; then
  [ ! -e "$pending" ] && [ ! -L "$pending" ] || fail "resolve the existing Xray conffile artifact first"
fi

# Arm protection only after the current binary, signed rollback, conffile and
# disk reservation have passed. Drain legacy writes before recording services.
legacy_gate_ready /usr/sbin/vpn-ui "$update_root" ||
  legacy_gate_original_valid /usr/sbin/vpn-ui ||
  fail "the installed VPN helper is outside the supported migration"
if vpn_guard_active dependency || nft list table inet xray_transparent >/dev/null 2>&1; then
  vpn_guard_arm dependency || fail "could not protect forwarding during the published VPN handoff"
fi
legacy_gate_install /usr/sbin/vpn-ui "$update_root" /proc ||
  fail "the published 0.7.11 VPN helper could not be serialized; let in-flight VPN operations finish and retry"
safe_file "$config" && [ "$(sha "$config")" = "$config_before" ] ||
  fail "Xray conffile changed during serialization"

if [ "$guarded" = true ]; then
  clean_conffile_artifact "$package_default_hash" || fail "unexpected Xray conffile artifact"
else
  was_xray=0
  was_tproxy=0
  xray_running && was_xray=1
  nft list table inet xray_transparent >/dev/null 2>&1 && was_tproxy=1
  [ "$(current_version)" = "$installed" ] && safe_file /usr/bin/xray &&
    [ "$(sha /usr/bin/xray)" = "$current_hash" ] ||
    fail "Xray executable changed during serialization"
  if [ "$replace" = false ]; then
    if [ "$was_tproxy" = 1 ]; then
      transparent_running || fail "could not verify transparent forwarding after the legacy handoff"
    fi
    vpn_guard_clear dependency || fail "could not remove the guarded legacy handoff"
    sync
    if [ "$action" = upgrade ]; then
      legacy_gate_record "$update_root" "$(sha "$candidate")" || fail "could not record the prepared migration"
    else
      legacy_gate_restore /usr/sbin/vpn-ui "$update_root" || fail "could not restore the published VPN helper"
    fi
    printf 'Xray %s already verified on %s\n' "$wanted" "$target"
    exit 0
  fi
fi

resuming="$guarded"
if [ "$guarded" = false ]; then
  state_temp="$(mktemp "${guard_state}.XXXXXX")" || fail "could not stage forwarding guard state"
  printf '%s %s %s %s\n' "$pair_hash" "$config_before" "$was_xray" "$was_tproxy" > "$state_temp" &&
    mv "$state_temp" "$guard_state" || fail "could not save forwarding guard state"
  sync
fi
if [ "$was_tproxy" = 1 ] || vpn_guard_active dependency; then
  vpn_guard_arm dependency || fail "could not persist and arm the forwarding guard"
fi

restore_services() {
  if [ "$was_xray" = 1 ]; then
    /etc/init.d/xray restart >&2 || return 1
    for wait_step in 1 2 3 4 5; do
      xray_running && break
      sleep 1
    done
    xray_running || return 1
  elif xray_running; then
    /etc/init.d/xray stop >&2 && ! xray_running || return 1
  fi
  if [ "$was_tproxy" = 1 ]; then
    transparent_running ||
      /etc/init.d/xray-transparent start >&2 || return 1
    transparent_running || return 1
  fi
}

release_guard() {
  vpn_guard_clear dependency && rm "$guard_state" || return 1
  sync
}

if [ "$replace" = true ]; then
  if [ "$resuming" = true ]; then
    opkg install --force-reinstall --force-downgrade "$package" ||
      fail "could not resume the exact signed Xray dependency operation"
  elif [ "$action" = upgrade ]; then
    if ! opkg install "$package"; then
      opkg install --force-reinstall --force-downgrade "$old" &&
        [ "$(current_version)" = "$old_version" ] && [ "$(sha /usr/bin/xray)" = "$source_sha" ] &&
        [ "$(sha "$config")" = "$config_before" ] &&
        clean_conffile_artifact "$package_default_hash" && restore_services && release_guard &&
        legacy_gate_restore /usr/sbin/vpn-ui "$update_root" ||
        fail "installation and exact dependency recovery failed"
      fail "installation failed; original dependency and services were restored"
    fi
  else
    opkg install --force-downgrade "$package" || fail "original dependency could not be reinstalled"
  fi
fi
[ "$(current_version)" = "$wanted" ] && [ "$(sha /usr/bin/xray)" = "$wanted_sha" ] &&
  [ "$(sha "$config")" = "$config_before" ] ||
  fail "installed Xray dependency or conffile identity check failed"
clean_conffile_artifact "$package_default_hash" || fail "unexpected Xray conffile artifact"
restore_services || fail "could not recover the recorded Xray service state"
release_guard || fail "could not remove the forwarding guard after service verification"
if [ "$action" = rollback ]; then
  legacy_gate_restore /usr/sbin/vpn-ui "$update_root" || fail "could not restore the published VPN helper"
else
  legacy_gate_record "$update_root" "$(sha "$candidate")" || fail "could not record the prepared migration"
fi
printf 'Installed and verified Xray %s on %s\n' "$wanted" "$target"
