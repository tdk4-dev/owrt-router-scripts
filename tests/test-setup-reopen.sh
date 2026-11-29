#!/bin/sh
set -eu
umask 077

ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
TMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/premier-setup-test.XXXXXX")"
trap 'rm -rf "$TMP_ROOT"' EXIT INT TERM
mkdir "$TMP_ROOT/state" "$TMP_ROOT/bin"

# Exercise the CGI and volatile grant implementation with a private state root
# and deterministic uptime. Stubs ensure reaching mutation has no side effects.
sed -e "s|^SETUP_STATE_DIR=.*|SETUP_STATE_DIR=$TMP_ROOT/state|" \
  -e "s|^SETUP_REOPEN_DIR=.*|SETUP_REOPEN_DIR=$TMP_ROOT/reopen|" \
  -e "s|/www/cgi-bin/firstboot-setup|$TMP_ROOT/cgi|" \
  -e "s|'0:700'|'$(id -u):700'|" \
  -e "s|< /proc/uptime|< $TMP_ROOT/uptime|" \
  "$ROOT/image-overlay/usr/libexec/premier-router/setup-access.sh" > "$TMP_ROOT/access"
sed -e "s|^SETUP_ACCESS_LIB=.*|SETUP_ACCESS_LIB=$TMP_ROOT/access|" \
  -e "s|^SETUP_CATALOG=.*|SETUP_CATALOG=$ROOT/firstboot-wizard/www/catalog.json|" \
  -e 's|^  configure_account .*$|  [ "$login" = root ] \|\| fail "login was not normalized"; [ "$REOPENING" = false ] \|\| [ ! -e "$SETUP_REOPEN_DIR/grant" ] \|\| fail "grant was not consumed"; printf "%s\\n" account >> "$SETUP_STATE_DIR/mutations"|' \
  -e 's|^    configure_network$|    printf "%s\\n" network >> "$SETUP_STATE_DIR/mutations"|' \
  -e 's|^    configure_.*[[:space:]].*$|    :|' \
  -e 's|^    /etc/init.d/firewall restart .*$|    :|' \
  "$ROOT/image-overlay/www/cgi-bin/firstboot-setup" > "$TMP_ROOT/cgi"
chmod 700 "$TMP_ROOT/cgi"
cat > "$TMP_ROOT/bin/jsonfilter" <<'SH'
#!/bin/sh
set -eu
case "$4" in
  '@') jq . "$2" ;;
  *'[*]') jq -r "$(printf '%s' "${4#@}" | sed 's/\[\*\]/[]/g')" "$2" ;;
  *) jq -r "${4#@} // empty" "$2" ;;
esac
SH
cat > "$TMP_ROOT/bin/uci" <<'SH'
#!/bin/sh
case "$1" in set|commit) exit 0 ;; *) exit 1 ;; esac
SH
chmod 700 "$TMP_ROOT/bin/uci"
cat > "$TMP_ROOT/bin/stat" <<'SH'
#!/bin/sh
if [ "$(uname)" = Darwin ]; then
  exec /usr/bin/stat -f '%u:%Lp' "$3"
fi
exec /usr/bin/stat "$@"
SH
chmod 700 "$TMP_ROOT/bin/jsonfilter" "$TMP_ROOT/bin/stat"
export PATH="$TMP_ROOT/bin:$PATH"

printf '%s\n' '1000.00 1000.00' > "$TMP_ROOT/uptime"
body='{"catalogVersion":1,"language":"en","router":{"hostname":"  premier-test  "},"account":{"login":"  root \t","password":"fixture-password","passwordConfirm":"fixture-password"},"vpn":{"enabled":false},"adguard":{"enabled":false},"tailscale":{"enabled":false}}'

request() {
  local method="$1" action="$2" secret="${3:-}"
  printf '%s' "$body" |
    REQUEST_METHOD="$method" QUERY_STRING="action=$action" HTTP_X_PREMIER_SETUP_TOKEN="$secret" \
    CONTENT_LENGTH="${#body}" sh "$TMP_ROOT/cgi" > "$TMP_ROOT/response"
}

assert_status() {
  sed -n '1s/\r$//p' "$TMP_ROOT/response" | grep -Fxq "Status: $1"
}

response_json() {
  sed '1,4d' "$TMP_ROOT/response"
}

issue() {
  ( . "$TMP_ROOT/access"; setup_issue_reopen ) | jq -er '.token | select(test("^[a-f0-9]{64}$"))'
}

# Missing image marker closes the public CGI even without a completion marker.
request POST apply
assert_status '403 Forbidden'
request GET status
response_json | jq -e '.complete == true' >/dev/null
[ ! -e "$TMP_ROOT/state/mutations" ]

: > "$TMP_ROOT/state/factory-initial"
request GET status
response_json | jq -e '.complete == false' >/dev/null
request GET bootstrap
response_json | jq -e '.ok and (.data.reopened | not)' >/dev/null
request GET apply
assert_status '405 Method Not Allowed'
mkdir -p "$TMP_ROOT/reopen/lock"
request POST apply
assert_status '409 Conflict'
rmdir "$TMP_ROOT/reopen/lock"
request POST apply
assert_status '200 OK'
response_json | jq -e '.ok' >/dev/null
[ -f "$TMP_ROOT/state/complete" ]
[ "$(cat "$TMP_ROOT/state/mutations")" = "$(printf 'account\nnetwork')" ]

for action in apply bootstrap reopen language-set adguard-install skip; do
  request POST "$action"
  assert_status '403 Forbidden'
done

token="$(issue)"
request GET bootstrap "$token"
response_json | jq -e '.ok and .data.reopened and (.data.defaults.vpnEnabled | not)' >/dev/null
request POST apply "$(printf '%064d' 0)"
assert_status '403 Forbidden'
[ -f "$TMP_ROOT/reopen/grant" ]
request POST apply "$token"
assert_status '200 OK'
response_json | jq -e '.ok' >/dev/null
request POST apply "$token"
assert_status '403 Forbidden'
[ "$(cat "$TMP_ROOT/state/mutations")" = "$(printf 'account\nnetwork\naccount')" ]

first="$(issue)"
second="$(issue)"
[ "$first" != "$second" ]
request POST apply "$first"
assert_status '403 Forbidden'
printf '%s\n' '1600.00 1600.00' > "$TMP_ROOT/uptime"
request POST apply "$second"
assert_status '403 Forbidden'
[ -f "$TMP_ROOT/state/complete" ]
[ "$(wc -l < "$TMP_ROOT/state/mutations" | tr -d ' ')" = 3 ]

# Adding the setup package to an existing install remains closed by default.
rm "$TMP_ROOT/state/complete"
: > "$TMP_ROOT/state/package-install"
request POST apply
assert_status '403 Forbidden'
token="$(issue)"
request GET bootstrap "$token"
response_json | jq -e '.ok and .data.reopened' >/dev/null

printf '%s\n' 'First-boot and authenticated one-time reopen boundary checks passed'
