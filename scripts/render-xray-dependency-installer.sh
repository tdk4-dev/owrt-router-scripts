#!/bin/sh
set -eu
root="$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)"
library="$root/luci-vpn-ui/files/usr/libexec/premier-router/maintenance-guard.sh"
gate="$root/scripts/legacy-vpn-gate.sh"
[ -s "$library" ] && [ -s "$gate" ]
awk -v lib="$library" -v gate="$gate" '
  $0 == "# MAINTENANCE_GUARD_LIBRARY" {
    while ((getline line < lib) > 0) print line
    close(lib)
    rendered++
    next
  }
  $0 == "# LEGACY_VPN_GATE_LIBRARY" {
    while ((getline line < gate) > 0) print line
    close(gate)
    gates++
    next
  }
  { print }
  END { if (rendered != 1 || gates != 1) exit 1 }
' "$root/scripts/apply-xray-dependency.sh"
