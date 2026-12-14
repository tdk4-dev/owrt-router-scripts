#!/bin/sh
set -eu
# Payload directory modes must not inherit the operator’s private umask.
umask 022
export COPYFILE_DISABLE=1
out=$PWD/premier-split-stage_1-11_all.ipk
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/data/usr/lib/premier-split" "$work/control"
cp merge.uc sync transaction.sh watchdog guard.nft guard-sync "$work/data/usr/lib/premier-split/"
mkdir -p "$work/data/etc/init.d" "$work/data/etc/hotplug.d/iface"
cp wan.hotplug "$work/data/etc/hotplug.d/iface/91-premier-split-bypass"
cp recovery.init "$work/data/etc/init.d/premier-split-recovery"
chmod 755 "$work/data/usr/lib/premier-split/sync" "$work/data/usr/lib/premier-split/watchdog" "$work/data/usr/lib/premier-split/guard-sync" "$work/data/etc/init.d/premier-split-recovery"
cat >"$work/control/control" <<END
Package: premier-split-stage
Version: 1-11
Architecture: all
Maintainer: Premier
Depends: flock, coreutils-timeout, usign, ucode, ucode-mod-fs, jsonfilter
Description: Manual signed routing preview and activation for the staging bench
END
cd "$work"
printf '2.0\n' >debian-binary
tar --format=ustar --owner=0 --group=0 --numeric-owner -czf control.tar.gz -C control .
tar --format=ustar --owner=0 --group=0 --numeric-owner -czf data.tar.gz -C data .
tar --format=ustar --owner=0 --group=0 --numeric-owner -czf "$out" ./debian-binary ./control.tar.gz ./data.tar.gz
