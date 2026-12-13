#!/bin/sh
# Run on the management host with an already pinned, dedicated SSH alias.
set -eu
cache=${1:?verified cache directory}
host=${2:?staging SSH alias}
case "$host" in -*|*[!a-zA-Z0-9_-]*) exit 2 ;; esac
rev=$(cat "$cache/current")
case "$rev" in ''|*[!0-9]*) exit 2 ;; esac
export COPYFILE_DISABLE=1
tar czf - -C "$cache/$rev" manifest signature rules |
    ssh -o BatchMode=yes -o StrictHostKeyChecking=yes "$host" '
        set -eu
        umask 077
        inbox=$(mktemp -d /tmp/premier-inbox.XXXXXX)
        tar xzf - -C "$inbox"
        /usr/lib/premier-split/sync preview "$inbox"
        echo "$inbox"
    '
