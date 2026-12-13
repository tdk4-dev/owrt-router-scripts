#!/bin/sh
set -eu
. ./transaction.sh
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
hash() { shasum -a 256 "$1" | cut -d' ' -f1; }
state=$tmp/state
config=$tmp/live
work=$tmp/work
backup=$tmp/preimage
mkdir "$state" "$work" "$backup"
echo original > "$config"
echo 7 > "$state/current"
echo changed > "$work/candidate.json"
echo rules > "$work/rules"
old=7 rev=8 pending=no
before=$(hash "$config")
restart() { [ "$(cat "$config")" = original ]; }
# Execute outside an if condition to retain errexit inside activate.
set +e
(
    set -e
    trap finish EXIT
    activate
)
code=$?
set -e
[ "$code" = 1 ]
[ "$(hash "$config")" = "$before" ]
[ "$(cat "$state/current")" = 7 ]
mkdir "$work"
echo changed > "$work/candidate.json"
echo rules > "$work/rules"
restart() { return 0; }
activate
[ "$(cat "$config")" = changed ]
[ "$(cat "$state/current")" = 8 ]
restore
[ "$(hash "$config")" = "$before" ]
[ "$(cat "$state/current")" = 7 ]
echo 'PASS failed activation, success, restore'
