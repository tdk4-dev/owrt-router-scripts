#!/bin/sh
set -eu
root="$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
VPN_UI_SOURCE_ONLY=1 . "$root/luci-vpn-ui/files/usr/sbin/vpn-ui"
SUBSCRIPTION_DIR="$work/subscriptions"
RUNTIME_WORK="$work"
mkdir "$SUBSCRIPTION_DIR"
legacy="$SUBSCRIPTION_DIR/0000000000000001.conf"
cat > "$legacy" <<'SUBSCRIPTION'
S_ID=0000000000000001
S_NAME=user-fixture:pass-fixture@provider.example
S_URL=https://user-fixture:pass-fixture@Provider.Example:443/bundle
S_COUNT=2
S_UPDATED=2026-01-01
SUBSCRIPTION
subscription_json | jq -e '.[0].name == "provider.example" and .[0].count == 2' >/dev/null
test "$(subscription_name_from_url 'https://user%40fixture:secret@[2001:DB8::1]:8443/p?x=y')" = '[2001:db8::1]'
test "$(subscription_name_from_url 'https://Provider.Example./p#segment')" = 'provider.example'
! subscription_name_from_url 'https://bad:malformed/p' >/dev/null
case "$(subscription_json)" in *user-fixture*|*pass-fixture*) exit 1 ;; esac

# Mock only the downloader. Its stream has no length metadata.
curl() { cat "$work/downloader-response"; }
link='vless://00000000-0000-4000-8000-000000000001@fixture.invalid:443'
printf '%s\n' "$link" > "$work/downloader-response"
(fetch_subscription_links 'https://provider.example/bundle' "$work/links")
test "$(cat "$work/links")" = "$link"
printf '%s\n' "$link" | base64 | tr -d '=\n' > "$work/downloader-response"
(fetch_subscription_links 'https://provider.example/bundle' "$work/links")
test "$(cat "$work/links")" = "$link"
# Model BusyBox builds where tr has no POSIX character-class support.
tr() {
  if [ "$1:$2" = '-d:[:space:]' ]; then
    command tr -d '[]:space'
  else
    command tr "$@"
  fi
}
{
  printf ' \t\r\n'
  printf '%s\n' "$link" | base64
  printf '\v\f'
} > "$work/downloader-response"
(fetch_subscription_links 'https://provider.example/bundle' "$work/links")
test "$(cat "$work/links")" = "$link"
unset -f tr
awk 'BEGIN { for (i=0;i<20000;i++) printf "%060d\n", i }' > "$work/downloader-response"
(fetch_subscription_links 'https://provider.example/bundle' "$work/links") |
  jq -e '.ok == false' >/dev/null
test "$(wc -c < "$work/sub-raw")" -le 1048577
awk -v link="$link" 'BEGIN { for (i=0;i<65;i++) print link }' > "$work/downloader-response"
(fetch_subscription_links 'https://provider.example/bundle' "$work/links") |
  jq -e '.ok == false' >/dev/null
printf '%s\n' 'Subscription status redaction, base64, streaming byte cap and item cap passed'
