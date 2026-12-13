restore() {
    cp "$backup/config" "$config.new" && mv "$config.new" "$config" &&
        [ "$(hash "$config")" = "$(hash "$backup/config")" ] &&
        cp "$backup/current" "$state/next" && mv "$state/next" "$state/current" &&
        restart
}
finish() {
    trap - EXIT INT TERM HUP
    if [ "$pending" = yes ]; then
        restore || { echo 'Recovery required' >&2; exit 3; }
        echo 'Restored preimage' >&2
    fi
    rm -rf "$work"
}
activate() {
    cp "$config" "$backup/config"
    echo "$old" >"$backup/current"
    [ "$(hash "$backup/config")" = "$before" ]
    [ "$(hash "$config")" = "$before" ]
    # Store preimage under its immutable name. Switch a regular pointer file.
    basename "$backup" >"$state/next"
    mv "$state/next" "$state/backup-id"
    cp "$work/rules" "$state/rules.$rev"
    cp "$work/candidate.json" "$config.new"
    pending=yes
    mv "$config.new" "$config"
    restart
    echo "$rev" >"$state/next"
    mv "$state/next" "$state/current"
    pending=no
    echo "Applied $rev"
}
