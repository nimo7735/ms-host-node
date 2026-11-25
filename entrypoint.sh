#!/bin/sh
# The VLESS UUID is supplied at deploy time through the UUID
# environment variable, so the published image contains no secrets.

set -e

CFG=/tmp/sing-box-config.json
cp /etc/sing-box/config.json "$CFG"

if [ -n "$UUID" ]; then
    sed -i "s/__UUID__/$UUID/g" "$CFG"
fi

/usr/local/bin/sing-box check -c "$CFG"

( while true; do
    /usr/local/bin/sing-box run -c "$CFG"
    echo "sing-box exited, restarting in 2s..." >&2
    sleep 2
  done ) &

exec nginx -g 'daemon off;'
