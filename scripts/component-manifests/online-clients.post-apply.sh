#!/bin/sh
export PATH=/usr/sbin:/sbin:/usr/bin:/bin
rm -rf /tmp/luci-*cache* /tmp/lede-bandix-snap.json 2>/dev/null || true
[ -x /sbin/luci-clear-cache ] && /sbin/luci-clear-cache 2>/dev/null || true
exit 0
