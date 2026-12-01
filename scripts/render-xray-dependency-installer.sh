#!/bin/sh
set -eu
root="$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)"
library="$root/luci-vpn-ui/files/usr/libexec/premier-router/maintenance-guard.sh"
[ -s "$library" ]
awk -v lib="$library" '
  $0 == "# MAINTENANCE_GUARD_LIBRARY" {
    while ((getline line < lib) > 0) print line
    close(lib)
    rendered++
    next
  }
  { print }
  END { if (rendered != 1) exit 1 }
' "$root/scripts/apply-xray-dependency.sh"
