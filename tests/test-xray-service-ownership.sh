#!/bin/sh
set -eu
umask 077

repo="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
work="$(mktemp -d "${TMPDIR:-/tmp}/router-xray-service.XXXXXX")"
trap 'rm -rf "$work"' EXIT INT TERM
export VPN_UI_ROOT_PREFIX="$work/root" TMPDIR="$work"
export VPN_UI_SOURCE_ONLY=1
mkdir -p "$work/bin" "$VPN_UI_ROOT_PREFIX/etc/init.d" "$VPN_UI_ROOT_PREFIX/etc/xray" \
  "$VPN_UI_ROOT_PREFIX/proc/101" "$VPN_UI_ROOT_PREFIX/proc/102"
PATH="$work/bin:$PATH"
export PATH

cat > "$work/bin/pidof" <<'EOF'
#!/bin/sh
[ "$1" = xray-latest ] && printf '%s\n' '102 101'
EOF
cat > "$work/bin/ubus" <<'EOF'
#!/bin/sh
[ "$1:$2:$3" = call:service:list ] || exit 1
printf '%s\n' "${TEST_PROCD_SERVICE:?}"
EOF
cat > "$work/bin/jsonfilter" <<'EOF'
#!/bin/sh
[ "$1" = -e ] && [ "$2" = "@['xray-exit-st'].instances[*].pid" ] || exit 1
exec jq -r '."xray-exit-st".instances[]?.pid // empty'
EOF
chmod 700 "$work/bin/"*
printf '#!/bin/sh\n' > "$VPN_UI_ROOT_PREFIX/etc/init.d/xray-exit-st"
chmod 700 "$VPN_UI_ROOT_PREFIX/etc/init.d/xray-exit-st"
ln -s /usr/local/bin/xray-latest "$VPN_UI_ROOT_PREFIX/proc/101/exe"
ln -s /usr/local/bin/xray-latest "$VPN_UI_ROOT_PREFIX/proc/102/exe"
printf '%s\000' /usr/local/bin/xray-latest run -config /etc/xray/exit-st-cf.json \
  > "$VPN_UI_ROOT_PREFIX/proc/101/cmdline"
printf '%s\000' /usr/local/bin/xray-latest run -confdir /etc/xray/independent \
  > "$VPN_UI_ROOT_PREFIX/proc/102/cmdline"

. "$repo/luci-vpn-ui/files/usr/sbin/vpn-ui"
export TEST_PROCD_SERVICE='{"xray-exit-st":{"instances":{"instance1":{"pid":101}}}}'
discover_active_xray_config
[ "$ACTIVE_XRAY_CONFIG" = /etc/xray/exit-st-cf.json ]

# An unowned PID or conflicting instances must never resolve to the panel config.
expect_discovery_failure() {
  if discover_active_xray_config; then
    printf 'ambiguous Xray configuration was unexpectedly accepted\n' >&2
    exit 1
  fi
}
TEST_PROCD_SERVICE='{"xray-exit-st":{"instances":{"instance1":{"pid":999}}}}'
expect_discovery_failure
TEST_PROCD_SERVICE='{"xray-exit-st":{"instances":{"one":{"pid":101},"two":{"pid":102}}}}'
expect_discovery_failure
TEST_PROCD_SERVICE='{"xray-exit-st":{"instances":{"instance1":{"pid":101}}}}'
printf '%s\000' /usr/local/bin/xray-latest run -config /etc/xray/exit-st-cf.json \
  -config /etc/xray/other.json > "$VPN_UI_ROOT_PREFIX/proc/101/cmdline"
expect_discovery_failure

# Without service ownership, the original global ambiguity check still applies.
TEST_PROCD_SERVICE='{}'
printf '%s\000' /usr/local/bin/xray-latest run -config /etc/xray/side.json \
  > "$VPN_UI_ROOT_PREFIX/proc/102/cmdline"
expect_discovery_failure
# Probe, config validation, and service activation must agree on the managed
# runtime, even when another service still uses the former executable.
mkdir -p "$VPN_UI_ROOT_PREFIX/usr/bin" "$VPN_UI_ROOT_PREFIX/usr/local/bin"
for exe in usr/bin/xray usr/local/bin/xray-latest; do
  printf '#!/bin/sh\nexit 0\n' > "$VPN_UI_ROOT_PREFIX/$exe"
  chmod 700 "$VPN_UI_ROOT_PREFIX/$exe"
done
ln -sf /usr/bin/xray "$VPN_UI_ROOT_PREFIX/proc/101/exe"
TEST_PROCD_SERVICE='{"xray-exit-st":{"instances":{"managed":{"pid":101}}},"md0_cascade_home":{"instances":{"other":{"pid":102}}}}'
XRAY_BIN=""
detect_xray_paths
[ "$XRAY_BIN" = "$VPN_UI_ROOT_PREFIX/usr/bin/xray" ]
[ "$(readlink "$VPN_UI_ROOT_PREFIX/proc/102/exe")" = /usr/local/bin/xray-latest ]

# A stopped service may be validated against its declared fixed command.
TEST_PROCD_SERVICE='{}'
printf 'procd_set_param command /usr/bin/xray run -config /etc/xray/exit-st-cf.json\n' \
  >> "$VPN_UI_ROOT_PREFIX/etc/init.d/xray-exit-st"
XRAY_BIN=""
detect_xray_paths
[ "$XRAY_BIN" = "$VPN_UI_ROOT_PREFIX/usr/bin/xray" ]

TEST_PROCD_SERVICE='{"xray-exit-st":{"instances":{"one":{"pid":101},"two":{"pid":102}}}}'
(
  XRAY_BIN=""
  detect_xray_paths
) > "$work/ambiguous-runtime.json"
grep -Fq 'could not prove the managed Xray service executable' "$work/ambiguous-runtime.json"
printf '%s\n' 'Xray ownership and ambiguous configuration checks passed'
