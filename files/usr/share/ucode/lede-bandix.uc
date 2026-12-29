'use strict';

import { cursor } from 'uci';
import { readfile, writefile, popen } from 'fs';
import { trim } from '/usr/share/ucode/lede-metrics.uc';
import { is_lan_dev, lan_ifaces } from '/usr/share/ucode/lede-lans.uc';

const BPLUS_CACHE = '/tmp/lede-bandix-snap.json';
const BPLUS_CACHE_TTL = 4;

function lc(s) {
	s = `${s}`;
	let out = '';
	for (let i = 0; i < length(s); i++) {
		let c = substr(s, i, 1);
		let o = ord(c);
		if (o >= 65 && o <= 90)
			out += sprintf('%c', o + 32);
		else
			out += c;
	}
	return out;
}

export function bandix_port() {
	let ctx = cursor();
	try { ctx.load('bandix_plus'); } catch (e) {}
	let p = ctx.get('bandix_plus', 'general', 'port');
	if (p == null || p == '')
		return 8787;
	return +p;
}

function bplus_up(m) {
	if (type(m) != 'object')
		return 0;
	return +(m.up_v4_bps || 0) + +(m.up_v6_bps || 0);
}

function bplus_down(m) {
	if (type(m) != 'object')
		return 0;
	return +(m.down_v4_bps || 0) + +(m.down_v6_bps || 0);
}

function bplus_iface_is_lan(iface) {
	if (type(iface) != 'object')
		return false;
	let zone = lc(trim(`${iface.zone || ''}`));
	if (zone == 'lan')
		return true;
	let ifname = trim(`${iface.ifname || ''}`);
	return is_lan_dev(ifname);
}

/* Bandix 接口: up=Inbound/RX, down=Outbound/TX。
 * WAN 用户下载=RX；LAN 用户下载=TX。按 zone 换算成拓扑用的 down/up。 */
function bplus_iface_rates(m, lan) {
	if (lan)
		return { down_bps: bplus_down(m), up_bps: bplus_up(m) };
	return { down_bps: bplus_up(m), up_bps: bplus_down(m) };
}

function bplus_client_rates(m) {
	return { down_bps: bplus_down(m), up_bps: bplus_up(m) };
}

function bandix_cache_read() {
	try {
		let c = json(readfile(BPLUS_CACHE) || '{}') || {};
		if (c.ok && c.data)
			return c;
	} catch (e) {}
	return null;
}

/* Bandix 不可用时返回 null，不使用过期缓存兜底。 */
export function bandix_load(use_cache) {
	let cached = bandix_cache_read();
	if (use_cache && cached && time() - +(cached._t || 0) <= BPLUS_CACHE_TTL)
		return cached;

	let port = bandix_port();
	let p = popen(sprintf('curl -sf --connect-timeout 1 --max-time 3 http://127.0.0.1:%d/api/snapshot 2>/dev/null', port), 'r');
	if (!p)
		return null;
	let raw = p.read('all') || '';
	p.close();
	if (raw == '')
		return null;

	let j = null;
	try {
		j = json(raw);
	} catch (e) {
		return null;
	}
	if (!j || !j.ok || type(j.data) != 'object')
		return null;

	j._t = time();
	try {
		writefile(BPLUS_CACHE, sprintf('%J', j));
	} catch (e) {}
	return j;
}

export function bandix_resolve_iface_rates(maps, ifname, extras) {
	let z = { down_bps: 0, up_bps: 0 };
	if (!maps)
		return z;
	ifname = trim(`${ifname || ''}`);
	if (ifname == '')
		return z;
	let rates = maps.if_rates;
	if (type(rates) != 'object' || rates == null)
		return z;
	if (rates[ifname])
		return rates[ifname];
	if (type(extras) == 'array') {
		for (let i = 0; i < length(extras); i++) {
			let e = trim(`${extras[i] || ''}`);
			if (e != '' && rates[e])
				return rates[e];
		}
	}
	for (let k in rates) {
		let kn = trim(`${k || ''}`);
		if (kn == '')
			continue;
		if (index(ifname, kn) >= 0 || index(kn, ifname) >= 0)
			return rates[k];
	}
	return z;
}

export function bandix_build_maps(bj) {
	let if_rates = {};
	let dev_rates = {};

	if (!bj || !bj.data)
		return { if_rates, dev_rates };

	let ifaces = bj.data.interfaces || [];
	for (let i = 0; i < length(ifaces); i++) {
		let iface = ifaces[i];
		if (type(iface) != 'object')
			continue;
		let ifname = trim(`${iface.ifname || ''}`);
		if (ifname == '')
			continue;
		let m = iface.metrics || {};
		if_rates[ifname] = bplus_iface_rates(m, bplus_iface_is_lan(iface));
	}

	let devs = bj.data.devices || [];
	for (let i = 0; i < length(devs); i++) {
		let dev = devs[i];
		if (type(dev) != 'object')
			continue;
		let mac = lc(dev.mac || '');
		let m = dev.metrics || {};
		let rates = bplus_client_rates(m);
		if (mac)
			dev_rates[mac] = rates;
		if (type(dev.ipv4) == 'array') {
			for (let j = 0; j < length(dev.ipv4); j++) {
				let ip = trim(`${dev.ipv4[j] || ''}`);
				if (ip != '')
					dev_rates['ip:' + ip] = rates;
			}
		}
	}
	return { if_rates, dev_rates };
}

export function bandix_iface_rates(maps, ifname, extras) {
	return bandix_resolve_iface_rates(maps, ifname, extras);
}

function bplus_label(dev) {
	let h = trim(dev.hostname || '');
	if (h == '' || h == '-')
		return '';
	return h;
}

export function bandix_clients_list(bj, lan_ip) {
	let clients = [];
	let online = 0;
	let leases = 0;
	if (!bj || !bj.data || type(bj.data.devices) != 'array')
		return { clients, online, leases: 0 };

	let seen = {};
	let gw = {};
	if (lan_ip != '')
		gw[lan_ip] = true;
	try {
		let ctx = cursor();
		for (let lan in lan_ifaces(ctx)) {
			if (lan.ip != '')
				gw[lan.ip] = true;
		}
	} catch (e) {}
	let devs = bj.data.devices || [];
	for (let i = 0; i < length(devs); i++) {
		let dev = devs[i];
		if (type(dev) != 'object')
			continue;
		let iface = dev.logical_iface || '';
		if (iface != '' && !is_lan_dev(iface))
			continue;
		let mac = lc(dev.mac || '');
		if (mac && seen[mac])
			continue;
		let ip = '';
		if (type(dev.ipv4) == 'array') {
			for (let j = 0; j < length(dev.ipv4); j++) {
				let a = trim(`${dev.ipv4[j] || ''}`);
				if (a != '') {
					ip = a;
					break;
				}
			}
		}
		if (ip != '' && gw[ip])
			continue;
		if (!mac && !ip)
			continue;
		leases++;
		if (mac)
			seen[mac] = true;
		let on = (dev.online == true);
		if (!on)
			continue;
		online++;
		let m = dev.metrics || {};
		let cum = dev.cumulative || {};
		let cr = bplus_client_rates(m);
		let label = bplus_label(dev);
		let ifn = trim(`${dev.logical_iface || dev.iface || dev.ifname || ''}`);
		let rx_b = +(cum.down_v4_bytes || 0) + +(cum.down_v6_bytes || 0);
		let tx_b = +(cum.up_v4_bytes || 0) + +(cum.up_v6_bytes || 0);
		push(clients, {
			mac: mac,
			ip: ip,
			ipv4: type(dev.ipv4) == 'array' ? dev.ipv4 : (ip != '' ? [ ip ] : []),
			ipv6: type(dev.ipv6) == 'array' ? dev.ipv6 : [],
			hostname: label,
			name: label,
			iface: ifn,
			logical_iface: ifn,
			online: true,
			metrics: m,
			cumulative: cum,
			rx_bytes: rx_b,
			tx_bytes: tx_b,
			down_bps: cr.down_bps,
			up_bps: cr.up_bps
		});
	}
	return { clients, online, leases };
}

export function bandix_wan_rates(maps, wans) {
	let out = {};
	if (!maps || type(wans) != 'array')
		return out;
	for (let w in wans) {
		let dev = w.device || '';
		let name = w.name || '';
		if (!dev && !name)
			continue;
		out[name] = bandix_resolve_iface_rates(maps, dev || name, [ name, dev ]);
	}
	return out;
}

/* Prefer Bandix WAN-zone interface metrics (same source as pulse.wan_rates). */
export function bandix_wan_rate_for(maps, bj, dev, uci_name) {
	dev = trim(`${dev || ''}`);
	uci_name = trim(`${uci_name || ''}`);
	let r = bandix_resolve_iface_rates(maps, dev || uci_name, [ uci_name, dev ]);
	if (+(r.down_bps || 0) + +(r.up_bps || 0) > 0)
		return r;
	if (!bj || !bj.data || type(bj.data.interfaces) != 'array')
		return r;
	for (let i = 0; i < length(bj.data.interfaces); i++) {
		let iface = bj.data.interfaces[i];
		if (type(iface) != 'object')
			continue;
		if (lc(trim(`${iface.zone || ''}`)) != 'wan')
			continue;
		let ifn = trim(`${iface.ifname || ''}`);
		if (ifn == '')
			continue;
		if (dev != '' && ifn != dev && ifn != uci_name)
			continue;
		if (dev == '' && uci_name != '' && ifn != uci_name)
			continue;
		return bandix_resolve_iface_rates(maps, ifn, [ ifn, dev, uci_name ]);
	}
	return r;
}

export function bandix_rate_meta(bj, wans, lan_dev, clients) {
	let empty = {
		interval: 2,
		n: 0,
		last: time(),
		series_tip: {},
		source: 'bandix'
	};
	if (!bj)
		return empty;

	let maps = bandix_build_maps(bj);
	let tip = {};
	for (let w in wans) {
		let r = bandix_iface_rates(maps, w.device || '');
		tip[w.name] = { rx: r.down_bps, tx: r.up_bps, lat: 0 };
	}
	let down = 0;
	let up = 0;
	let summed = false;
	try {
		let ctx = cursor();
		for (let lan in lan_ifaces(ctx)) {
			let r = bandix_iface_rates(maps, lan.dev || '');
			down += +(r.down_bps || 0);
			up += +(r.up_bps || 0);
			summed = true;
		}
	} catch (e) {}
	if (!summed) {
		let lr = bandix_iface_rates(maps, lan_dev || 'br-lan');
		down = +(lr.down_bps || 0);
		up = +(lr.up_bps || 0);
	}
	tip._lan = { rx: down, tx: up, lat: 0 };
	if (type(clients) == 'array') {
		for (let c in clients) {
			let down = +(c.down_bps || 0);
			let up = +(c.up_bps || 0);
			if (!(down > 0 || up > 0))
				continue;
			if (c.mac)
				tip[c.mac] = { rx: down, tx: up, lat: 0 };
			if (c.ip)
				tip[c.ip] = { rx: down, tx: up, lat: 0 };
		}
	}
	return {
		interval: 2,
		n: 1,
		last: time(),
		series_tip: tip,
		source: 'bandix'
	};
}
