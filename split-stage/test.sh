#!/bin/sh
set -eu
. ./transaction.sh
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
state=$tmp
config=$tmp/live.json
txn=$tmp/transaction.8
mkdir "$txn"
mode=boot
verify_bundle() { [ "$1" = "$tmp/bundle.7" ] && [ "$2" = 7 ]; }
validate_xray() { [ -s "$1" ]; }
echo old >"$txn/preimage.json"
echo new >"$txn/candidate.json"
echo 7 >"$txn/active"
(cd "$txn" && sha256sum preimage.json candidate.json active >receipt)
echo 8 >"$tmp/high-water"
echo 8 >"$tmp/pending"
echo corrupted >"$config"
if restore_pending; then exit 1; fi
[ "$(cat "$config")" = corrupted ]
[ -e "$tmp/pending" ]
echo new >"$config"
echo bad >>"$txn/preimage.json"
if restore_pending; then exit 1; fi
[ "$(cat "$config")" = new ]
echo old >"$txn/preimage.json"
restore_pending
[ "$(cat "$config")" = old ]
[ "$(cat "$tmp/active")" = 7 ]
[ "$(cat "$tmp/high-water")" = 8 ]
[ ! -e "$tmp/pending" ]
echo 'PASS interrupted transaction, drift, preimage corruption, active revision and high-water'
