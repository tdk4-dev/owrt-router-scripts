#!/bin/sh
# The signed 0.7.12 prerequisite and core preinst use the same gate contract.
LEGACY_VPN_UI_SHA256=40f2b360e855bdd5ea9445b790cf2ae1c7001d8e4a8d961be9c309bb4ea0b5e2

legacy_gate_hash() { sha256sum "$1" | awk '{print $1}'; }

legacy_gate_wrapper() {
  cat <<EOF_WRAPPER
#!/bin/sh
set -eu
umask 077
base='$1'
guard="\$base/update.lock.guard"
# The legacy TProxy init invokes this narrow kernel-rule sync itself while
# dependency maintenance holds FD 9. Normal callers must still take the lock.
if [ "\${1:-}" = device-bypass-sync ] && [ "\$#" -eq 1 ] &&
  [ "\$(readlink "/proc/\$\$/fd/9" 2>/dev/null || true)" = "\$guard" ] && flock -n 9; then
  exec /bin/sh "\$base/legacy-vpn-ui-0.7.11" "\$@"
fi
case "\${1:-status}" in
  version|status|vpn-summary|tailscale-status|update-*) ;;
  *)
    if [ -L "\$guard" ] || ! { [ ! -e "\$guard" ] || [ -f "\$guard" ]; }; then
      printf '%s\\n' '{"ok":false,"error":"Router UI maintenance lock is unsafe"}'
      exit 1
    fi
    exec 7>>"\$guard"
    if ! flock -n 7; then
      printf '%s\\n' '{"ok":false,"error":"another Router UI update or VPN operation is running"}'
      exit 1
    fi
    dependency='${1%/root/premier-router-updates}/etc/premier-router/xray-dependency-state'
    forward_guard='${1%/root/premier-router-updates}/etc/nftables.d/00-premier_xray_dependency.nft'
    if [ -e "\$dependency" ] || [ -L "\$dependency" ] ||
      [ -e "\$forward_guard" ] || [ -L "\$forward_guard" ]; then
      printf '%s\\n' '{"ok":false,"error":"An interrupted Xray dependency operation requires recovery"}'
      exit 1
    fi
    ;;
esac
exec /bin/sh "\$base/legacy-vpn-ui-0.7.11" "\$@"
EOF_WRAPPER
}

legacy_gate_original_valid() {
  [ -f "$1" ] && [ ! -L "$1" ] && [ "$(legacy_gate_hash "$1")" = "$LEGACY_VPN_UI_SHA256" ]
}

legacy_gate_ready() {
  local entry="$1" base="$2"
  [ -f "$entry" ] && [ ! -L "$entry" ] && [ -x "$entry" ] &&
    legacy_gate_original_valid "$base/legacy-vpn-ui-0.7.11" &&
    [ "$(legacy_gate_wrapper "$base")" = "$(cat "$entry")" ]
}

legacy_gate_in_flight() {
  local proc="$1" entry="$2" command
  for command in "$proc"/[0-9]*/cmdline; do
    [ -r "$command" ] || continue
    if (tr '\000' '\n' < "$command") 2>/dev/null | awk -v entry="$entry" '
      NR == 1 && $0 == entry { command = 2; next }
      NR == 2 && $0 == entry { command = 3; next }
      command == NR {
        if ($0 !~ /^(version|status|vpn-summary|tailscale-status|update-.*)$/) found = 1
        exit
      }
      END { exit !found }
    '; then
      return 0
    fi
  done
  return 1
}

legacy_gate_install() (
  local entry="$1" base="$2" proc="$3" saved work attempt
  [ -d "$base" ] && [ ! -L "$base" ] || exit 1
  if ! legacy_gate_ready "$entry" "$base"; then
    legacy_gate_original_valid "$entry" || exit 1
    umask 077
    saved="$base/legacy-vpn-ui-0.7.11"
    work="$(mktemp "$(dirname "$entry")/.premier-vpn-gate.XXXXXX")" || exit 1
    trap 'rm -f "$work"' EXIT
    trap 'exit 1' HUP INT TERM
    if [ -e "$saved" ] || [ -L "$saved" ]; then
      legacy_gate_original_valid "$saved" || exit 1
    else
      cp "$entry" "$work" && legacy_gate_original_valid "$work" &&
        chmod 700 "$work" && mv "$work" "$saved" || exit 1
      work="$(mktemp "$(dirname "$entry")/.premier-vpn-gate.XXXXXX")" || exit 1
    fi
    legacy_gate_wrapper "$base" > "$work" && chmod 755 "$work" &&
      mv "$work" "$entry" && legacy_gate_ready "$entry" "$base" || exit 1
    sync
  fi
  # New official entrypoint calls now contend on the held updater lock. Drain
  # mutations that had opened the old implementation before the atomic rename.
  for attempt in $(seq 1 45); do
    legacy_gate_in_flight "$proc" "$entry" || exit 0
    sleep 1
  done
  exit 1
)

legacy_gate_record() (
  local base="$1" manifest_hash="$2" work receipt="$1/legacy-vpn-ui-prepared"
  printf '%s\n' "$manifest_hash" | grep -Eq '^[0-9a-f]{64}$' || exit 1
  [ ! -L "$receipt" ] || exit 1
  umask 077
  work="$(mktemp "$base/.legacy-vpn-ui-prepared.XXXXXX")" || exit 1
  trap 'rm -f "$work"' EXIT
  trap 'exit 1' HUP INT TERM
  printf '%s\n' "$manifest_hash" > "$work" && mv "$work" "$receipt" || exit 1
  sync
)

legacy_gate_prepared() {
  local entry="$1" base="$2" transaction journal expected receipt="$2/legacy-vpn-ui-prepared"
  local dependency="${base%/root/premier-router-updates}/etc/premier-router/xray-dependency-state"
  local forward_guard="${base%/root/premier-router-updates}/etc/nftables.d/00-premier_xray_dependency.nft"
  [ ! -e "$dependency" ] && [ ! -L "$dependency" ] &&
    [ ! -e "$forward_guard" ] && [ ! -L "$forward_guard" ] &&
    legacy_gate_ready "$entry" "$base" && [ -f "$receipt" ] && [ ! -L "$receipt" ] &&
    [ -f "$base/active-transaction" ] && [ ! -L "$base/active-transaction" ] || return 1
  transaction="$(sed -n '1p' "$base/active-transaction")"
  printf '%s\n' "$transaction" | grep -Eq '^[0-9]{8}T[0-9]{6}Z-[0-9a-f]{16}$' || return 1
  journal="$base/$transaction/state.json"
  [ -f "$journal" ] && [ ! -L "$journal" ] &&
    [ "$(jsonfilter -i "$journal" -e '@.state')" = applying ] || return 1
  expected="$(jsonfilter -i "$journal" -e '@.target_manifest_hash')"
  printf '%s\n' "$expected" | grep -Eq '^[0-9a-f]{64}$' &&
    [ "$(cat "$receipt")" = "$expected" ]
}

legacy_gate_restore() (
  local entry="$1" base="$2" work saved="$2/legacy-vpn-ui-0.7.11"
  [ ! -L "$base/legacy-vpn-ui-prepared" ] && rm -f "$base/legacy-vpn-ui-prepared" || exit 1
  if ! legacy_gate_original_valid "$entry"; then
    legacy_gate_ready "$entry" "$base" || exit 1
    umask 077
    work="$(mktemp "$(dirname "$entry")/.premier-vpn-restore.XXXXXX")" || exit 1
    trap 'rm -f "$work"' EXIT
    trap 'exit 1' HUP INT TERM
    cp "$saved" "$work" && legacy_gate_original_valid "$work" &&
      chmod 755 "$work" && mv "$work" "$entry" || exit 1
    sync
  fi
  # Keep the verified old body for readers which had already opened the gate.
)
