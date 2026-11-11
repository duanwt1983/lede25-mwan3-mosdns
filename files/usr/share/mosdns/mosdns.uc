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
	let r = exec_sys(`wget -4 -q --no-check-certificate -T ${timeout} -O "${dest}" "${url}"`);
	return r.code === 0 && stat(dest);
}

function sha256_of(path) {
	let r = exec_sys(`sha256sum "${path}"`);
	let sum = split(r.stdout, /[ \t\n]+/)[0] || '';
	return length(sum) == 64 ? sum : '';
}

/* GitHub 发布页和 raw 在国内经常中断。先走 jsDelivr，代理和直连只作后备。 */
function github_file_urls(repo, filename, proxy) {
	let gh = `https://github.com/${repo}/releases/latest/download/${filename}`;
	let urls = [
		`https://quantil.jsdelivr.net/gh/${repo}@release/${filename}`,
		`https://cdn.jsdelivr.net/gh/${repo}@release/${filename}`,
		`https://gcore.jsdelivr.net/gh/${repo}@release/${filename}`,
		`https://testingcf.jsdelivr.net/gh/${repo}@release/${filename}`
	];
	proxy = trim_slash(proxy);
	if (proxy)
		push(urls, proxy + '/' + gh);
	push(urls, gh);
	return urls;
}

function raw_github_urls(url, proxy) {
	let urls = [];
	let prefix = 'https://raw.githubusercontent.com/';
	if (index(url, prefix) === 0) {
		let parts = split(substr(url, length(prefix)), '/');
		if (length(parts) >= 4) {
			let path = parts[3];
			for (let j = 4; j < length(parts); j++)
				path += '/' + parts[j];
			let tail = `${parts[0]}/${parts[1]}@${parts[2]}/${path}`;
			push(urls, `https://quantil.jsdelivr.net/gh/${tail}`);
			push(urls, `https://cdn.jsdelivr.net/gh/${tail}`);
			push(urls, `https://gcore.jsdelivr.net/gh/${tail}`);
		}
	}
	proxy = trim_slash(proxy);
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
		if (!wget_file(url, part, 180))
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

function update_adlist() {
	let uci_cursor = cursor();
	uci_cursor.load('mosdns');

	if (uci_cursor.get('mosdns', 'config', 'adblock') !== '1') {
		return false;
	}

	let lock_file = '/var/lock/mosdns_ad_update.lock';
	let ad_source = to_array(uci_cursor.get('mosdns', 'config', 'ad_source'));
	let github_proxy = uci_cursor.get('mosdns', 'config', 'github_proxy') || '';

	mkdir('/etc/mosdns/rule', 0755);
	writefile('/etc/mosdns/rule/.ad_source', '');

	if (stat(lock_file)) return false;
	writefile(lock_file, '');

	let tmp_res = exec_sys('mktemp -d');
	if (tmp_res.code !== 0) {
		unlink(lock_file);
		die("Failed to create temp directory for adlist.");
	}
	let ad_tmpdir = tmp_res.stdout;
	let has_update = false;
	let download_failed = false;

	for (let i = 0; i < length(ad_source); i++) {
		let url = ad_source[i];
		if (!url) continue;

		if (url !== 'geosite.dat' && index(url, 'file://') !== 0) {
			has_update = true;
			exec_sys(`echo "${url}" >> /etc/mosdns/rule/.ad_source`);

			let parts = split(url, '/');
			let filename = parts[length(parts) - 1];
			let urls = raw_github_urls(url, github_proxy);
			if (!download_first(urls, `${ad_tmpdir}/${filename}`, 90))
				download_failed = true;
		}
	}

	if (download_failed) {
		exec_sys(`rm -rf "${ad_tmpdir}"`);
		unlink(lock_file);
		die("Rules download failed.");
	} else {
		if (has_update) {
			mkdir('/etc/mosdns/rule/adlist', 0755);
			exec_sys('rm -rf /etc/mosdns/rule/adlist/*');
			exec_sys(`cp "${ad_tmpdir}"/* /etc/mosdns/rule/adlist/`);
		}
	}

	exec_sys(`rm -rf "${ad_tmpdir}"`);
	unlink(lock_file);

	return has_update;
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
