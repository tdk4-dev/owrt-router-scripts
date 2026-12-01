#!/bin/sh
set -eu
archive="$1"
digest="$2"
destination="$3"
[ -f "$archive" ] && [ ! -L "$archive" ] && [ -d "$destination" ] && [ ! -L "$destination" ]
printf '%s\n' "$digest" | grep -Eq '^[0-9a-f]{64}$'
printf '%s  %s\n' "$digest" "$archive" | sha256sum -c -
exec tar --use-compress-program=unzstd -xf "$archive" -C "$destination"
