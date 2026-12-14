#!/bin/sh
# Run only from a new private fixture directory in RAM.
set -eu
[ ! -e current ] && [ ! -e candidate ] || exit 2
tar xzf ./*.ipk
tar xzf data.tar.gz
bin=./usr/lib/premier-split/sync
cp fixture original
strategy=$(jsonfilter -i original -e '@.routing.domainStrategy')
for n in 1 2 3 4 5; do
    sh "$bin" fixture "$n"
    [ "$(jsonfilter -i candidate -e '@.routing.domainStrategy')" = "$strategy" ]
    cp candidate "config.$n.json"
    cp candidate fixture
    cp "$n/rules" "rules.$n"
    echo "$n" >current
done
cmp config.1.json config.3.json
cmp config.1.json config.5.json
if cmp -s config.1.json config.2.json || cmp -s config.1.json config.4.json; then exit 1; fi
if sh "$bin" fixture 3; then exit 1; fi
echo 0 >current
cp original fixture
cp -R 1 bad
cp 2/signature bad/signature
if sh "$bin" fixture bad; then exit 1; fi
cp 1/signature bad/signature
echo broken >bad/rules
if sh "$bin" fixture bad; then exit 1; fi
cmp original fixture
echo 'PASS preview, incremental merge, geo refresh, rollback, replay, signature and checksum'
