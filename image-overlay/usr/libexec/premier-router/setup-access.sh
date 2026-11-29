# Shared by the LuCI write helper and the first-boot CGI.
SETUP_STATE_DIR=/etc/firstboot-wizard
SETUP_REOPEN_DIR=/tmp/premier-setup-reopen
SETUP_REOPEN_TTL=600

setup_initial_open() {
  [ -d "$SETUP_STATE_DIR" ] && [ ! -L "$SETUP_STATE_DIR" ] &&
    [ -f "$SETUP_STATE_DIR/factory-initial" ] && [ ! -L "$SETUP_STATE_DIR/factory-initial" ] &&
    [ ! -e "$SETUP_STATE_DIR/package-install" ] && [ ! -L "$SETUP_STATE_DIR/package-install" ] &&
    [ ! -e "$SETUP_STATE_DIR/complete" ] && [ ! -L "$SETUP_STATE_DIR/complete" ]
}

setup_reopen_lock() {
  [ ! -L "$SETUP_REOPEN_DIR" ] &&
    (mkdir -m 700 "$SETUP_REOPEN_DIR" 2>/dev/null ||
      LC_ALL=C ls -ldn "$SETUP_REOPEN_DIR" 2>/dev/null |
        awk 'NR == 1 { exit !(substr($1, 1, 10) == "drwx------" && $3 == 0); } END { if (NR == 0) exit 1; }') &&
    mkdir "$SETUP_REOPEN_DIR/lock" 2>/dev/null
}

setup_reopen_unlock() {
  rmdir "$SETUP_REOPEN_DIR/lock" 2>/dev/null || true
}

setup_uptime() {
  local uptime
  IFS=' ' read -r uptime _ < /proc/uptime || return 1
  uptime="${uptime%%.*}"
  case "$uptime" in ''|*[!0-9]*) return 1 ;; esac
  printf '%s\n' "$uptime"
}

setup_valid_token() {
  [ "${#1}" -eq 64 ] || return 1
  case "$1" in *[!0-9a-f]*) return 1 ;; esac
}

# Called with the reopen lock held. A valid token remains private to this
# browser until a submission consumes it or the router's uptime passes expiry.
setup_reopen_valid() {
  local token expires now
  setup_valid_token "$1" && ! setup_initial_open || return 1
  [ -f "$SETUP_REOPEN_DIR/grant" ] && [ ! -L "$SETUP_REOPEN_DIR/grant" ] || return 1
  IFS=' ' read -r token expires < "$SETUP_REOPEN_DIR/grant" || return 1
  [ "$token" = "$1" ] || return 1
  case "$expires" in ''|*[!0-9]*) return 1 ;; esac
  now="$(setup_uptime)" || return 1
  [ "$expires" -gt "$now" ] 2>/dev/null &&
    [ "$expires" -le "$((now + SETUP_REOPEN_TTL))" ] 2>/dev/null
}

setup_issue_reopen() (
  set -u
  umask 077
  local token now pending
  [ -x /www/cgi-bin/firstboot-setup ] && ! setup_initial_open || return 1
  setup_reopen_lock || return 1
  pending="$SETUP_REOPEN_DIR/lock/grant"
  trap 'rm -f "$pending"; setup_reopen_unlock' EXIT
  trap 'exit 1' HUP INT TERM
  token="$(hexdump -n 32 -ve '1/1 "%02x"' /dev/urandom)" || return 1
  setup_valid_token "$token" || return 1
  now="$(setup_uptime)" || return 1
  printf '%s %s\n' "$token" "$((now + SETUP_REOPEN_TTL))" > "$pending" &&
    mv -f "$pending" "$SETUP_REOPEN_DIR/grant" || return 1
  printf '{"ok":true,"token":"%s","expires_in":%s}\n' "$token" "$SETUP_REOPEN_TTL"
)
