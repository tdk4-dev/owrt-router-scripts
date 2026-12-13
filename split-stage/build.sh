#!/bin/sh
set -eu
export COPYFILE_DISABLE=1
out=$PWD/premier-split-stage_1-6_all.ipk
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/data/usr/lib/premier-split" "$work/control"
cp merge.uc sync transaction.sh watchdog guard.nft "$work/data/usr/lib/premier-split/"
mkdir -p "$work/data/etc/init.d"
cp recovery.init "$work/data/etc/init.d/premier-split-recovery"
chmod 755 "$work/data/usr/lib/premier-split/sync" "$work/data/usr/lib/premier-split/watchdog" "$work/data/etc/init.d/premier-split-recovery"
cat >"$work/control/control" <<END
Package: premier-split-stage
Version: 1-6
Architecture: all
Maintainer: Premier
Depends: flock, coreutils-timeout, usign, ucode, ucode-mod-fs, jsonfilter
Description: Manual signed routing preview and activation for the staging bench
END
cd "$work"
printf '2.0\n' >debian-binary
tar --format=ustar -czf control.tar.gz -C control .
tar --format=ustar -czf data.tar.gz -C data .
tar --format=ustar -czf "$out" ./debian-binary ./control.tar.gz ./data.tar.gz
