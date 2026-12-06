#!/bin/sh
set -eu
umask 077

# Run inside a disposable OpenWrt guest with the published 0.7.11 baseline,
# original stock Xray, and the published signed 0.7.12 transaction assets.
case "${1:-}" in preflight|interrupt|verify-recovery) ;; *) exit 64 ;; esac
[ -f /root/router-ui-disposable-vm ] && [ ! -L /root/router-ui-disposable-vm ] || exit 65
mode="$1"
evidence=/root/router-ui-0712-replay
mkdir -p "$evidence"

if [ "$mode" = verify-recovery ]; then
  transaction="$(cat "$evidence/transaction")"
  [ "$(cat /proc/sys/kernel/random/boot_id)" != "$(cat "$evidence/boot-id")" ]
  journal="/root/premier-router-updates/$transaction/state.json"
  [ "$(jsonfilter -i "$journal" -e '@.state')" = rolled_back ]
  [ "$(jsonfilter -i "$journal" -e '@.rollback_status')" = succeeded ]
  sha256sum -c "$evidence/preimage.sha256"
  [ ! -e /etc/rc.d/S49premier-router-rollback-resume ]
  exit 0
fi

[ "$#" -eq 5 ] || exit 64
[ "$(cat /usr/share/vpn-ui/version)" = 0.7.11 ]
assets="$2"
export VPN_UI_UPDATE_SELF="$3" VPN_UI_UPDATE_LIB="$4" VPN_UI_MAINTENANCE_GUARD_LIB="$5"
manifest="$assets/router-release-manifest.json"
target_sha=660f2e287b5bd6bc2e34c7183aa149aad1b68acbc167cf9215c05bfb1a483772
source_sha=d40641ed1892cb9e13ae323261c804e448177a50d30a4fbafdacbad9546ff79a
key=/usr/share/premier-router/keys/release/production-2026-07.pub
[ "$(sha256sum "$manifest" | cut -d' ' -f1)" = "$target_sha" ]
[ "$(sha256sum /etc/premier-router/installed-manifest.json | cut -d' ' -f1)" = "$source_sha" ]
[ "$(usign -F -p "$key")" = d055711acf1d9a5b ]
usign -q -V -p "$key" -m "$manifest" -x "$manifest.sig"
[ "$(opkg status xray-core | sed -n 's/^Version: //p')" = 25.1.30-r1 ]
[ "$(sha256sum /usr/bin/xray | cut -d' ' -f1)" = \
  96429df153eb307d7b1743bc5e98d152dd4dd1fd0d296fa536f4a4efc908572d ]

sha256sum /usr/sbin/vpn-ui-update /usr/sbin/vpn-ui /usr/lib/opkg/status \
  /usr/bin/xray "$key" /etc/premier-router/installed-manifest.json > "$evidence/preimage.sha256"
if [ "$mode" = preflight ]; then
  export VPN_UI_QUARANTINE="$evidence/replay-quarantine"
  rc=0
  sh "$VPN_UI_UPDATE_SELF" apply-local "$assets" "$manifest" "$manifest.sig" auto no || rc=$?
  [ "$rc" = 33 ]
  transaction="$(cat /root/premier-router-updates/active-transaction)"
  journal="/root/premier-router-updates/$transaction/state.json"
  [ "$(jsonfilter -i "$journal" -e '@.state')" = failed_before_mutation ]
  [ "$(jsonfilter -i "$journal" -e '@.mutation_started')" = false ]
  [ "$(jsonfilter -i "$journal" -e '@.error_message')" = \
    "verify the signed Xray dependency and preparation receipt before updating" ]
  sha256sum -c "$evidence/preimage.sha256"
  exit 0
fi

# Reproduce a power interruption after removal, independently of the dependency
# gate. The reboot must recover from the local snapshot using default trust.
VPN_UI_UPDATE_SOURCE_ONLY=1 . "$VPN_UI_UPDATE_SELF"
transaction_init "$manifest" auto
space_preflight "$assets" "$manifest"
create_config_recovery
prepare_rollback
rollback_boot_register
printf '%s\n' "$J_TRANSACTION_ID" > "$evidence/transaction"
cat /proc/sys/kernel/random/boot_id > "$evidence/boot-id"
J_MUTATION_STARTED=true
set_state applying
opkg remove --force-depends premier-router-core
[ ! -e /usr/sbin/vpn-ui-update ] && [ ! -e "$key" ]
[ -x "$ROLLBACK_BOOT_HOOK" ]
sync
reboot
