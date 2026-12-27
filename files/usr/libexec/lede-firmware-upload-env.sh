#!/bin/sh
# On-demand prep for multi-GB LuCI cgi-upload → /data/firmware.bin (call before upload/validate).
# Occasional use: grow /tmp tmpfs in RAM for nginx/uWSGI/cgi-io spool; teardown restores size.
set -eu
export PATH=/usr/sbin:/sbin:/usr/bin:/bin

LEDE_FW_UPLOAD_ACTIVE=/var/run/lede-fw-upload-active
LEDE_FW_TMP_PREV=/var/run/lede-fw-upload-tmp-prev-kb
LEDE_FW_NGINX_LOC=/etc/nginx/conf.d/luci.locations
LEDE_FW_NGINX_STAGE=/www/luci-static/resources/lede-firmware/nginx-luci.locations

[ -x /usr/libexec/lede-firmware-restore-upgrade.sh ] && \
	/usr/libexec/lede-firmware-restore-upgrade.sh || true

mkdir -p "$(dirname "$LEDE_FW_UPLOAD_ACTIVE")"
: >"$LEDE_FW_UPLOAD_ACTIVE"

# Do NOT run bootstrap here — copying uwsgi vassals makes emperor reload mid-upload.

_data_ok() {
	grep -q ' /data ' /proc/mounts 2>/dev/null && return 0
	[ -d /data ] && [ -w /data ]
}

# True when the cgi-upload location itself allows any body size.
_cgi_upload_unlimited() {
	awk '
		$0 ~ /location[[:space:]]+~[[:space:]]+\/cgi-bin\/cgi-/ { inblk = 1; next }
		inblk && /client_max_body_size[[:space:]]+0[[:space:]]*;/ { found = 1 }
		inblk && /^[[:space:]]*}[[:space:]]*$/ { inblk = 0 }
		END { exit found ? 0 : 1 }
	'
}

_nginx_dump() {
	nginx -T 2>/dev/null && return 0
	nginx -T -c /etc/nginx/uci.conf 2>/dev/null
}

_nginx_disk_upload_open() {
	grep -q 'client_max_body_size 0' /etc/nginx/uci.conf 2>/dev/null || return 1
	[ -f "$LEDE_FW_NGINX_LOC" ] || return 1
	_cgi_upload_unlimited <"$LEDE_FW_NGINX_LOC"
}

_nginx_running_upload_open() {
	local dump
	dump=$(_nginx_dump) || return 1
	printf '%s\n' "$dump" | _cgi_upload_unlimited
}

lede_fix_luci_locations() {
	local tmp
	if [ ! -f "$LEDE_FW_NGINX_LOC" ]; then
		[ -f "$LEDE_FW_NGINX_STAGE" ] || return 0
		mkdir -p /etc/nginx/conf.d
		cp -f "$LEDE_FW_NGINX_STAGE" "$LEDE_FW_NGINX_LOC"
		return 0
	fi
	_cgi_upload_unlimited <"$LEDE_FW_NGINX_LOC" && return 0
	tmp="$LEDE_FW_NGINX_LOC.lede-fw.$$"
	if awk '
		BEGIN { inblk = 0; saw = 0 }
		$0 ~ /location[[:space:]]+~[[:space:]]+\/cgi-bin\/cgi-/ {
			inblk = 1
			saw = 1
			print
			next
		}
		inblk && /client_max_body_size/ { next }
		inblk && /^[[:space:]]*}[[:space:]]*$/ {
			print "\t\tclient_max_body_size 0;"
			print
			inblk = 0
			next
		}
		{ print }
		END { exit saw ? 0 : 2 }
	' "$LEDE_FW_NGINX_LOC" >"$tmp"; then
		mv -f "$tmp" "$LEDE_FW_NGINX_LOC"
		return 0
	fi
	rm -f "$tmp"
	[ -f "$LEDE_FW_NGINX_STAGE" ] && cp -f "$LEDE_FW_NGINX_STAGE" "$LEDE_FW_NGINX_LOC"
	return 0
}

lede_nginx_body_unlimited() {
	local f
	for f in /etc/nginx/uci.conf /etc/nginx/uci.conf.template /etc/nginx/nginx.conf; do
		[ -f "$f" ] || continue
		if grep -q 'client_max_body_size' "$f"; then
			sed -i 's/client_max_body_size[^;]*;/client_max_body_size 0;/g' "$f"
		else
			sed -i '/http {/a\        client_max_body_size 0;' "$f" 2>/dev/null || true
		fi
	done
	lede_fix_luci_locations
}

# Decide before rewriting files. A previous run may have written
# client_max_body_size 0 without reloading, so also inspect the live nginx dump.
# The upload page waits on this script over the same nginx; reload only when needed.
need_nginx_reload=0
if ! _nginx_disk_upload_open || ! _nginx_running_upload_open; then
	need_nginx_reload=1
fi

lede_nginx_body_unlimited

# Reload only when nginx was still limiting upload size. Skip when already open.
if [ "$need_nginx_reload" = 1 ]; then
	/etc/init.d/nginx reload 2>/dev/null || /etc/init.d/nginx restart 2>/dev/null || true
fi

if ! _data_ok; then
	echo "lede-firmware-upload-env: /data not ready (run lede-firmware-bootstrap.sh or lede-data-setup)" >&2
	exit 1
fi

lede_upload_tmpfs_bump() {
	[ -f "$LEDE_FW_TMP_PREV" ] && return 0
	local mt cur_kb target_kb reserve_kb min_kb max_kb
	mt=$(awk '/MemTotal:/ {print $2}' /proc/meminfo 2>/dev/null) || return 0
	[ -n "$mt" ] || return 0
	reserve_kb=$((384 * 1024))
	min_kb=$((2600 * 1024))
	target_kb=$(( mt * 80 / 100 ))
	[ "$target_kb" -ge "$min_kb" ] || target_kb=$min_kb
	max_kb=$(( mt - reserve_kb ))
	[ "$max_kb" -gt "$target_kb" ] || target_kb=$max_kb
	cur_kb=$(df -k /tmp 2>/dev/null | awk 'NR==2 {print $2}')
	[ -n "$cur_kb" ] || return 0
	[ "$target_kb" -gt "$cur_kb" ] || return 0
	echo "$cur_kb" >"$LEDE_FW_TMP_PREV"
	mount -o remount,size="${target_kb}k" /tmp 2>/dev/null || {
		rm -f "$LEDE_FW_TMP_PREV"
		echo "lede-firmware-upload-env: could not grow /tmp tmpfs (need ~2.6G+ RAM headroom)" >&2
		return 1
	}
}

lede_upload_tmpfs_bump

rm -f /tmp/sysupgrade.img /tmp/image.bs 2>/dev/null || true
exit 0
