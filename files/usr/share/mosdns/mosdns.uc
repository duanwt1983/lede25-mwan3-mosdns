#!/usr/bin/env ucode

'use strict';

import { popen, mkdir, unlink, writefile, open, stat, stdout } from 'fs';
import { cursor } from 'uci';
import { connect } from 'ubus';

function to_array(val) {
	let res =[];
	if (type(val) == 'array') {
		for (let i = 0; i < length(val); i++) {
			if (type(val[i]) == 'string') {
				let s = replace(val[i], /^\s+|\s+$/g, '');
				if (s != "") push(res, s);
			}
		}
	} else if (type(val) == 'string') {
		let parts = split(val, /[ \t\n]+/);
		for (let i = 0; i < length(parts); i++) {
			if (parts[i] != "") push(res, parts[i]);
		}
	}
	return res;
}

function exec_sys(cmd) {
	let p = popen(cmd + " 2>&1", "r");
	if (!p) return { code: -1, stdout: "" };
	let stdout = p.read("all");
	let code = p.close();
	if (type(stdout) == 'string') {
		stdout = replace(stdout, /^\s+|\s+$/g, '');
	}
	return { code: code, stdout: stdout || "" };
}

function interface_dns() {
	let uci_cursor = cursor();
	uci_cursor.load('mosdns');
	let dns_list =[];

	if (uci_cursor.get('mosdns', 'config', 'custom_local_dns') === '1') {
		dns_list = to_array(uci_cursor.get('mosdns', 'config', 'local_dns'));
	} else {
		uci_cursor.load('network');
		let peerdns = uci_cursor.get('network', 'wan', 'peerdns');
		let proto = uci_cursor.get('network', 'wan', 'proto');

		if (peerdns === '0' || proto === 'static') {
			dns_list = to_array(uci_cursor.get('network', 'wan', 'dns'));
		} else {
			let ubus_conn = connect();
			if (ubus_conn) {
				let status = ubus_conn.call('network.interface.wan', 'status');
				if (status && type(status['dns-server']) == 'array' && length(status['dns-server']) > 0) {
					dns_list = status['dns-server'];
				}
			}
		}
	}

	if (length(dns_list) === 0) {
		dns_list =['119.29.29.29', '223.5.5.5'];
	}
	print(join(" ", dns_list) + "\n");
}

function get_adlist() {
	let uci_cursor = cursor();
	uci_cursor.load('mosdns');
	let adblock = uci_cursor.get('mosdns', 'config', 'adblock');

	if (adblock !== '1') {
		mkdir('/var/mosdns', 0755);
		exec_sys('rm -rf /etc/mosdns/rule/adlist /etc/mosdns/rule/.ad_source');
		writefile('/var/mosdns/disable-ads.txt', '');
		print("/var/mosdns/disable-ads.txt\n");
		return;
	}

	mkdir('/etc/mosdns/rule/adlist', 0755);
	let ad_source = to_array(uci_cursor.get('mosdns', 'config', 'ad_source'));
	let adlist =[];

	for (let i = 0; i < length(ad_source); i++) {
		let url = ad_source[i];
		if (!url) continue;

		if (url === 'geosite.dat') {
			push(adlist, '/var/mosdns/geosite_category-ads-all.txt');
		} else if (index(url, 'file://') === 0) {
			push(adlist, substr(url, 7));
		} else {
			let parts = split(url, '/');
			let filename = parts[length(parts) - 1];
			let local_path = `/etc/mosdns/rule/adlist/${filename}`;
			if (!stat(local_path)) {
				writefile(local_path, '');
			}
			push(adlist, local_path);
		}
	}
	print(join("\n", adlist) + "\n");
}

function trim_slash(url) {
	return replace(url || '', /\/+$/, '');
}

function wget_file(url, dest, timeout) {
	let sec = timeout || 20;
	let r = exec_sys(`
		rm -f "${dest}"
		wget -4 -q --no-check-certificate -T 12 -O "${dest}" "${url}" &
		pid=\$!
		i=0
		while [ "\$i" -lt ${sec} ]; do
			if ! kill -0 \$pid 2>/dev/null; then
				wait \$pid
				exit \$?
			fi
			sleep 1
			i=\$((i + 1))
		done
		kill \$pid 2>/dev/null
		sleep 1
		kill -9 \$pid 2>/dev/null
		wait \$pid 2>/dev/null
		rm -f "${dest}"
		exit 1
	`);
	return r.code === 0 && stat(dest);
}

function sha256_of(path) {
	let r = exec_sys(`sha256sum "${path}"`);
	let sum = split(r.stdout, /[ \t\n]+/)[0] || '';
	return length(sum) == 64 ? sum : '';
}

/* 国内直连 GitHub 不可用。用户选中的 GitHub 地址原样接在这些代理后面。 */
function github_via_proxy(url, proxy) {
	let prefs = [];
	let seen = {};
	let urls = [];
	proxy = trim_slash(proxy || '');
	if (proxy)
		push(prefs, proxy);
	push(prefs, 'https://gh-proxy.com');
	push(prefs, 'https://ghfast.top');
	push(prefs, 'https://ghproxy.net');
	for (let i = 0; i < length(prefs); i++) {
		let p = trim_slash(prefs[i]);
		if (!p || seen[p])
			continue;
		seen[p] = true;
		push(urls, p + '/' + url);
	}
	return urls;
}

function is_github_url(url) {
	return index(url, 'https://github.com/') === 0 || index(url, 'https://raw.githubusercontent.com/') === 0;
}

function github_file_urls(repo, filename, proxy) {
	let gh = `https://github.com/${repo}/releases/latest/download/${filename}`;
	return github_via_proxy(gh, proxy);
}

function raw_github_urls(url, proxy) {
	if (is_github_url(url))
		return github_via_proxy(url, proxy);
	let urls = [];
	proxy = trim_slash(proxy || '');
	if (proxy)
		push(urls, proxy + '/' + url);
	push(urls, url);
	return urls;
}

function download_first(urls, dest, timeout) {
	for (let i = 0; i < length(urls); i++) {
		print(`Downloading ${urls[i]}\n`);
		stdout.flush();
		if (wget_file(urls[i], dest, timeout))
			return urls[i];
		print(`failed ${urls[i]}\n`);
		stdout.flush();
	}
	return '';
}

/* Download filename and its .sha256sum from the same mirror. Return the remote sum, or ''. */
function pull_verified(repo, filename, dest, part, proxy) {
	let urls = github_file_urls(repo, filename, proxy);
	for (let i = 0; i < length(urls); i++) {
		let url = urls[i];
		let sumfile = part + '.sha256sum';
		print(`Downloading ${url}.sha256sum\n`);
		stdout.flush();
		if (!wget_file(url + '.sha256sum', sumfile, 25))
			continue;
		let raw = exec_sys(`cat "${sumfile}"`).stdout;
		let remote = split(raw, /[ \t\n]+/)[0] || '';
		if (length(remote) != 64)
			continue;
		if (stat(dest) && sha256_of(dest) == remote) {
			print(`${filename} is up to date.\n`);
			stdout.flush();
			return remote;
		}
		print(`Downloading ${url}\n`);
		stdout.flush();
		if (!wget_file(url, part, 50))
			continue;
		if (sha256_of(part) != remote) {
			print(`checksum mismatch ${url}\n`);
			stdout.flush();
			continue;
		}
		exec_sys(`cp -a "${part}" "${dest}"`);
		return remote;
	}
	return '';
}

function file_bytes(path) {
	if (!stat(path))
		return '0';
	let n = replace(exec_sys(`wc -c < "${path}"`).stdout || '', /[^0-9]/g, '');
	return n || '0';
}

function ad_basename(url) {
	let cut = index(url, '?');
	if (cut >= 0)
		url = substr(url, 0, cut);
	cut = index(url, '#');
	if (cut >= 0)
		url = substr(url, 0, cut);
	let parts = split(url, '/');
	let name = parts[length(parts) - 1] || 'adlist.txt';
	name = replace(name, /[^A-Za-z0-9._-]/g, '_');
	if (name == '' || name == '.' || name == '..')
		name = 'adlist.txt';
	return name;
}

/* mkdir lock keyed by this process. A dead holder is cleared so a later update is not skipped. */
function ad_lock_take() {
	let r = exec_sys(`
		dir=/var/lock/mosdns_ad_update.d
		if [ -d "\$dir" ]; then
			pid=\$(cat "\$dir/pid" 2>/dev/null)
			if [ -n "\$pid" ] && kill -0 "\$pid" 2>/dev/null; then
				exit 1
			fi
			rm -rf "\$dir"
		fi
		mkdir "\$dir" || exit 1
		echo \$PPID > "\$dir/pid"
	`);
	return r.code === 0;
}

function ad_lock_release() {
	exec_sys(`
		dir=/var/lock/mosdns_ad_update.d
		pid=\$(cat "\$dir/pid" 2>/dev/null)
		if [ "\$pid" = "\$PPID" ]; then
			rm -rf "\$dir"
		fi
	`);
}

function update_adlist() {
	let uci_cursor = cursor();
	uci_cursor.load('mosdns');

	if (uci_cursor.get('mosdns', 'config', 'adblock') !== '1') {
		print("Ad rules: adblock is off, skipped.\n");
		stdout.flush();
		return false;
	}

	let ad_source = to_array(uci_cursor.get('mosdns', 'config', 'ad_source'));
	let github_proxy = uci_cursor.get('mosdns', 'config', 'github_proxy') || '';
	let total = length(ad_source);

	print(`Ad rules: ${total} configured.\n`);
	stdout.flush();
	if (total === 0) {
		print("Ad rules: none configured.\n");
		stdout.flush();
		return false;
	}

	if (!ad_lock_take()) {
		print("Ad rules: another ad update is still running, skipped.\n");
		stdout.flush();
		return false;
	}

	mkdir('/etc/mosdns/rule', 0755);
	mkdir('/etc/mosdns/rule/adlist', 0755);

	let tmp_res = exec_sys('mktemp -d');
	if (tmp_res.code !== 0) {
		ad_lock_release();
		die("Failed to create temp directory for adlist.");
	}
	let ad_tmpdir = trim_slash(tmp_res.stdout);
	let used = {};
	let keep = {};
	let noted = [];
	let ok_n = 0;
	let fail_n = 0;
	let has_update = false;

	for (let i = 0; i < total; i++) {
		let url = ad_source[i];
		let nth = `${i + 1}/${total}`;
		if (!url)
			continue;

		if (url === 'geosite.dat') {
			print(`Ad rule ${nth}: geosite.dat (extract category-ads-all)\n`);
			stdout.flush();
			push(noted, url);
			ok_n++;
			continue;
		}
		if (index(url, 'file://') === 0) {
			let local = substr(url, 7);
			print(`Ad rule ${nth}: local ${local} (${file_bytes(local)} bytes)\n`);
			stdout.flush();
			push(noted, url);
			ok_n++;
			continue;
		}
		if (index(url, 'http://') !== 0 && index(url, 'https://') !== 0) {
			print(`Ad rule ${nth}: unsupported ${url}\n`);
			stdout.flush();
			fail_n++;
			continue;
		}

		has_update = true;
		let filename = ad_basename(url);
		if (used[filename]) {
			let base = filename;
			let n = 2;
			while (used[filename]) {
				filename = `${base}.${n}`;
				n++;
			}
		}
		used[filename] = true;
		keep[filename] = true;
		push(noted, url);

		let urls = raw_github_urls(url, github_proxy);
		print(`Ad rule ${nth}: ${filename}\n`);
		stdout.flush();
		if (download_first(urls, `${ad_tmpdir}/${filename}`, 40)) {
			exec_sys(`cp "${ad_tmpdir}/${filename}" "/etc/mosdns/rule/adlist/${filename}"`);
			print(`Ad rule ${nth}: ${filename} updated (${file_bytes('/etc/mosdns/rule/adlist/' + filename)} bytes)\n`);
			ok_n++;
		} else if (stat(`/etc/mosdns/rule/adlist/${filename}`)) {
			print(`Ad rule ${nth}: ${filename} download failed, kept previous file\n`);
			fail_n++;
		} else {
			print(`Ad rule ${nth}: ${filename} download failed\n`);
			fail_n++;
		}
		stdout.flush();
	}

	writefile('/etc/mosdns/rule/.ad_source', length(noted) ? join("\n", noted) + "\n" : '');

	let existing = split(exec_sys('ls -1 /etc/mosdns/rule/adlist 2>/dev/null').stdout || '', '\n');
	for (let i = 0; i < length(existing); i++) {
		let name = existing[i];
		if (!name || keep[name])
			continue;
		exec_sys(`rm -f "/etc/mosdns/rule/adlist/${name}"`);
	}

	exec_sys(`rm -rf "${ad_tmpdir}"`);
	ad_lock_release();
	print(`Ad rules done: ${ok_n} ok, ${fail_n} failed.\n`);
	stdout.flush();
	return has_update || ok_n > 0;
}

function update_geodat() {
	let uci_cursor = cursor();
	uci_cursor.load('mosdns');

	let github_proxy = uci_cursor.get('mosdns', 'config', 'github_proxy') || '';
	let geoip_type = uci_cursor.get('mosdns', 'config', 'geoip_type') || 'geoip-only-cn-private';
	let v2dat_dir = '/usr/share/v2ray';

	let tmp_res = exec_sys('mktemp -d');
	if (tmp_res.code !== 0) die("Failed to create temp directory for geodata.");
	let tmpdir = trim_slash(tmp_res.stdout);

	exec_sys(`mkdir -p "${v2dat_dir}"`);

	let geoip_name = geoip_type + '.dat';
	let geoip_before = '';
	if (stat(`${v2dat_dir}/geoip.dat`))
		geoip_before = sha256_of(`${v2dat_dir}/geoip.dat`);
	if (!pull_verified('Loyalsoldier/geoip', geoip_name, `${v2dat_dir}/geoip.dat`, `${tmpdir}/geoip.dat`, github_proxy)) {
		exec_sys(`rm -rf "${tmpdir}"`);
		die("Failed to download geoip.dat");
	}

	let geosite_before = '';
	if (stat(`${v2dat_dir}/geosite.dat`))
		geosite_before = sha256_of(`${v2dat_dir}/geosite.dat`);
	if (!pull_verified('Loyalsoldier/v2ray-rules-dat', 'geosite.dat', `${v2dat_dir}/geosite.dat`, `${tmpdir}/geosite.dat`, github_proxy)) {
		exec_sys(`rm -rf "${tmpdir}"`);
		die("Failed to download geosite.dat");
	}

	exec_sys(`rm -rf "${tmpdir}"`);
	if (sha256_of(`${v2dat_dir}/geoip.dat`) != geoip_before)
		print("geoip.dat updated.\n");
	if (sha256_of(`${v2dat_dir}/geosite.dat`) != geosite_before)
		print("geosite.dat updated.\n");
	stdout.flush();
}

function v2dat_dump() {
	let uci_cursor = cursor();
	uci_cursor.load('mosdns');
	let v2dat_dir = '/usr/share/v2ray';
	let configfile = uci_cursor.get('mosdns', 'config', 'configfile') || '/var/etc/mosdns.json';
	let adblock = uci_cursor.get('mosdns', 'config', 'adblock');
	let ad_source = uci_cursor.get('mosdns', 'config', 'ad_source') || "";
	let streaming_media = uci_cursor.get('mosdns', 'config', 'custom_stream_media_dns');

	mkdir('/var/mosdns', 0755);
	exec_sys('rm -f /var/mosdns/geo*.txt');

	if (configfile === "/var/etc/mosdns.json") {
		exec_sys(`geo2txt geoip -f ${v2dat_dir}/geoip.dat -e cn -o /var/mosdns`);
		exec_sys(`geo2txt geosite -f ${v2dat_dir}/geosite.dat -e cn -e apple -e 'geolocation-!cn' -o /var/mosdns`);

		if (adblock === '1' && index(ad_source, 'geosite.dat') !== -1) {
			exec_sys(`geo2txt geosite -f ${v2dat_dir}/geosite.dat -e category-ads-all -o /var/mosdns`);
			print(`Ad rule geosite.dat: category-ads-all (${file_bytes('/var/mosdns/geosite_category-ads-all.txt')} bytes)\n`);
			stdout.flush();
		}

		if (streaming_media === '1') {
			exec_sys(`geo2txt geosite -f ${v2dat_dir}/geosite.dat -e netflix -e disney -e hulu -o /var/mosdns`);
		} else {
			writefile('/var/mosdns/geosite_disney.txt', '');
			writefile('/var/mosdns/geosite_netflix.txt', '');
			writefile('/var/mosdns/geosite_hulu.txt', '');
		}
	} else {
		exec_sys(`geo2txt geoip -f ${v2dat_dir}/geoip.dat -e cn -o /var/mosdns`);
		exec_sys(`geo2txt geosite -f ${v2dat_dir}/geosite.dat -e cn -e 'geolocation-!cn' -o /var/mosdns`);
		if (adblock === '1' && index(ad_source, 'geosite.dat') !== -1) {
			exec_sys(`geo2txt geosite -f ${v2dat_dir}/geosite.dat -e category-ads-all -o /var/mosdns`);
			print(`Ad rule geosite.dat: category-ads-all (${file_bytes('/var/mosdns/geosite_category-ads-all.txt')} bytes)\n`);
			stdout.flush();
		}

		let geoip_tags = to_array(uci_cursor.get('mosdns', 'config', 'geoip_tags'));
		if (length(geoip_tags) > 0) {
			let tags_str = "-e '" + join("' -e '", geoip_tags) + "'";
			exec_sys(`geo2txt geoip -f ${v2dat_dir}/geoip.dat ${tags_str} -o /var/mosdns`);
		}

		let geosite_tags = to_array(uci_cursor.get('mosdns', 'config', 'geosite_tags'));
		if (length(geosite_tags) > 0) {
			let tags_str = "-e '" + join("' -e '", geosite_tags) + "'";
			exec_sys(`geo2txt geosite -f ${v2dat_dir}/geosite.dat ${tags_str} -o /var/mosdns`);
		}
	}
}


function apply_luci_config() {
	let r = exec_sys('/usr/libexec/mosdns-apply-luci');
	if (r.code != 0)
		print('apply_luci_config: ' + r.stdout + '\n');
	stdout.flush();
}

let action = ARGV[0];

switch (action) {
	case "interface_dns":
		interface_dns();
		break;
	case "get_adlist":
		get_adlist();
		break;
	case "update":
		if (stat('/var/lock/mosdns_update.lock')) {
			print("Another update is already in progress.\n");
			exit(1);
		}
		writefile('/var/lock/mosdns_update.lock', '');
		try {
			update_geodat();
			update_adlist();
			v2dat_dump();
			print("Reloading mosdns config...\n");
			stdout.flush();
			apply_luci_config();
			print("UPDATE_FINISHED\n");
			stdout.flush();
		} catch (e) {
			print("Update failed: " + e + "\n");
			print("UPDATE_EXITED\n");
			stdout.flush();
			unlink('/var/lock/mosdns_update.lock');
			exit(1);
		}
		unlink('/var/lock/mosdns_update.lock');
		break;
	case "update_adlist":
		update_adlist();
		break;
	case "v2dat_dump":
		v2dat_dump();
		break;
	default:
		exit(0);
}
