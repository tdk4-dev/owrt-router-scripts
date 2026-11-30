#!/bin/sh
set -eu
umask 077

ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
WORK="$(mktemp -d)"
complete=false
trap 'rm -rf "$WORK"; [ "$complete" = true ] || exit 1' EXIT
trap 'exit 1' HUP INT TERM
export VPN_UI_SOURCE_ONLY=1 VPN_UI_ROOT_PREFIX="$WORK"
. "$ROOT/luci-vpn-ui/files/usr/sbin/vpn-ui"
RUNTIME_WORK="$WORK"
mkdir -p "$PROFILE_DIR"
IDENTITY="$(printf '00000000-0000-4000-8000-%012d' 1)"
BASE="vless://$IDENTITY@192.0.2.10:443?"
REALITY='sni=server.example.invalid&fp=chrome&pbk=fixture-key&sid=01234567&spx=%2F'
TLS='sni=server.example.invalid&fp=chrome'
PIN="$(printf '%064d' 1)"
export XRAY_TEST_VERSION=25.1.30
cat > "$WORK/xray" <<'MOCK'
#!/bin/sh
case "$1" in
  version) printf 'Xray %s synthetic\n' "$XRAY_TEST_VERSION" ;;
  run) case "$6" in *.json) ;; *) exit 1 ;; esac
       jq -e '.outbounds[0].protocol == "vless"' "$6" >/dev/null ;;
esac
MOCK
chmod 700 "$WORK/xray"
XRAY_BIN="$WORK/xray"

roundtrip() {
  parse_vless_url "$BASE$1"
  render_vless_outbound > "$WORK/original.json"
  write_profile_file
  load_profile_id "$P_ID"
  render_vless_outbound > "$WORK/restored.json"
  cmp "$WORK/original.json" "$WORK/restored.json"
  jq -e "$2" "$WORK/restored.json" >/dev/null
}

roundtrip "type=tcp&security=reality&flow=xtls-rprx-vision&$REALITY" '
  .streamSettings.network == "tcp" and .streamSettings.security == "reality" and
  .settings.vnext[0].users[0].flow == "xtls-rprx-vision"'
roundtrip "type=tcp&security=reality&$REALITY" '
  .streamSettings.network == "tcp" and .streamSettings.security == "reality" and
  (.settings.vnext[0].users[0] | has("flow") | not)'
roundtrip "type=xhttp&security=reality&mode=stream-one&path=%2Ftest%2Babc&$REALITY" '
  .streamSettings.xhttpSettings == {"path":"/test+abc","mode":"stream-one"} and
  .streamSettings.security == "reality" and (.settings.vnext[0].users[0] | has("flow") | not)'
roundtrip "type=xhttp&security=tls&mode=packet-up&alpn=h2%2Chttp%2F1.1&path=%2Fpacket&$TLS" '
  .streamSettings.xhttpSettings.mode == "packet-up" and
  .streamSettings.tlsSettings == {"useSystemCA":true,"serverName":"server.example.invalid","fingerprint":"chrome","alpn":["h2","http/1.1"]}'
roundtrip "type=ws&security=tls&sni=server.example.invalid" '
  .streamSettings.tlsSettings.fingerprint == "chrome"'
roundtrip "type=ws&security=tls&host=web.example.invalid&path=%2Fsocket&alpn=http%2F1.1&$TLS" '
  .streamSettings.wsSettings == {"path":"/socket","host":"web.example.invalid"} and
  .streamSettings.tlsSettings.alpn == ["http/1.1"]'

reject() {
  (cmd_validate_vless "$BASE$1") > "$WORK/failure.json"
  jq -e --arg expected "$2" '.ok == false and (.error | contains($expected))' "$WORK/failure.json" >/dev/null
  ! grep -Fq "$IDENTITY" "$WORK/failure.json"
}
reject "type=xhttp&security=tls&mode=stream-one&$TLS" 'unsupported VLESS transport'
reject "type=xhttp&security=reality&flow=xtls-rprx-vision&$REALITY" 'unsupported VLESS transport'
reject "type=ws&security=tls&allowInsecure=true&$TLS" 'insecure TLS'
reject "type=xhttp&security=tls&extra=%7B%7D&$TLS" 'unsupported VLESS security'
reject "type=ws&security=tls&security=reality&$TLS" 'duplicate'
reject "type=ws&security=tls&path=%2Fbad%0a&$TLS" 'encoding'
reject "type=ws&security=tls&pcs=bad&$TLS" 'unsupported VLESS transport'
reject "type=ws&security=tls&pcs=$PIN&$TLS" '26.7.11'
export XRAY_TEST_VERSION=26.7.10
reject "type=ws&security=tls&pcs=$PIN&$TLS" '26.7.11'
export XRAY_TEST_VERSION=26.7.11
roundtrip "type=ws&security=tls&pcs=$PIN&$TLS" '
  .streamSettings.tlsSettings.pinnedPeerCertSha256 == ("1" | ("0" * 63) + .) and
  .streamSettings.tlsSettings.pinnedPeerCertificateChainSha256 == ["requires-pcs"] and
  (.streamSettings.tlsSettings | has("allowInsecure") | not)'
complete=true
printf '%s\n' 'VLESS transport imports, storage, renderer and TLS rejection tests passed'
