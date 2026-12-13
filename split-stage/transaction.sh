# State is root-only. The journal is published before any live mutation.
hash() { set -- "$(sha256sum "$1")" || return 1; printf '%s\n' "${1%% *}"; }
number() {
    case "$1" in ''|*[!0-9]*|0[0-9]*) return 1 ;; esac
    [ "${#1}" -le 9 ]
}
put() {
    printf '%s\n' "$2" >"$1.next" && sync && mv -f "$1.next" "$1" && sync
}
verify_bundle() {
    usign -V -p "$state/public" -m "$1/manifest" -x "$1/signature" >/dev/null 2>&1 &&
        [ "$(jsonfilter -i "$1/manifest" -e '@.version')" = 1 ] &&
        [ "$(jsonfilter -i "$1/manifest" -e '@.revision')" = "$2" ] &&
        [ "$(jsonfilter -i "$1/manifest" -e '@.rules')" = "$(hash "$1/rules")" ]
}
validate_xray() {
    if ! ucode "$here/merge.uc" --validate "$1" >"$work/validation.json" ||
        ! timeout -s KILL 20 xray run -test -c "$work/validation.json" >"$work/test" 2>&1 ||
        grep -Eiq '\[error\]|ignore domain rule' "$work/test"; then
        echo 'Xray rejected candidate' >&2
        return 1
    fi
}
restore_pending() {
    [ -f "$state/pending" ] || return 0
    rev=$(cat "$state/pending")
    number "$rev" || return 1
    txn="$state/transaction.$rev"
    (cd "$txn" && sha256sum -c receipt >/dev/null) || return 1
    previous=$(cat "$txn/active")
    number "$previous" || return 1
    if [ "$previous" != 0 ]; then
        verify_bundle "$state/bundle.$previous" "$previous" || return 1
    fi
    live=$(hash "$config") || return 1
    [ "$live" = "$(hash "$txn/preimage.json")" ] ||
        [ "$live" = "$(hash "$txn/candidate.json")" ] || return 1
    validate_xray "$txn/preimage.json" || return 1
    replace_config "$txn/preimage.json" || return 1
    put "$state/active" "$previous" || return 1
    if [ "$mode" != boot ]; then restart || return 1; fi
    clear_pending
    echo "Restored active revision $previous"
}
replace_config() {
    cp "$1" "$config.split-next" && sync &&
        mv -f "$config.split-next" "$config" && sync
}
clear_pending() { rm -f "$state/pending" && sync; }
