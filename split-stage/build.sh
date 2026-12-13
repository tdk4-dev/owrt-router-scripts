#!/bin/sh
set -eu
export COPYFILE_DISABLE=1
out=$PWD/premier-split-stage_1-3_all.ipk
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/data/usr/lib/premier-split" "$work/control"
cp merge.uc sync transaction.sh "$work/data/usr/lib/premier-split/"
chmod 755 "$work/data/usr/lib/premier-split/sync"
cat >"$work/control/control" <<END
Package: premier-split-stage
Version: 1-3
Architecture: all
Maintainer: Premier
Depends: usign, ucode, ucode-mod-fs, jsonfilter
Description: Manual signed routing preview and activation for the staging bench
END
cd "$work"
printf '2.0\n' >debian-binary
tar czf control.tar.gz -C control .
tar czf data.tar.gz -C data .
tar czf "$out" ./debian-binary ./control.tar.gz ./data.tar.gz
