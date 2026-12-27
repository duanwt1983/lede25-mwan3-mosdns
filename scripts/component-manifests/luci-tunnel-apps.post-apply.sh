#!/bin/sh
export PATH=/usr/sbin:/sbin:/usr/bin:/bin

if [ -f /etc/nginx/conf.d/20-lede-ttyd.conf ]; then
	if [ ! -f /etc/nginx/conf.d/20-lede-ttyd.locations ]; then
		mv /etc/nginx/conf.d/20-lede-ttyd.conf /etc/nginx/conf.d/20-lede-ttyd.locations
	else
		rm -f /etc/nginx/conf.d/20-lede-ttyd.conf
	fi
fi

if [ -x /etc/uci-defaults/51-lede-luci-tunnel-apps ]; then
	sh /etc/uci-defaults/51-lede-luci-tunnel-apps >>/tmp/lede-component-apply.log 2>&1 || true
fi

rm -rf /tmp/luci-*cache* 2>/dev/null || true
[ -x /sbin/luci-clear-cache ] && /sbin/luci-clear-cache >>/tmp/lede-component-apply.log 2>&1 || true
exit 0
