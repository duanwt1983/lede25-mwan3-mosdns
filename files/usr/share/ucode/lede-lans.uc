'use strict';

import { readfile } from 'fs';

function trim(s) {
	return replace(`${s || ''}`, /^\s+|\s+$/g, '');
}

function as_list(v) {
	if (v == null || v == '')
		return [];
	if (type(v) == 'array')
		return v;
	return [ v ];
}

function push_unique(arr, seen, v) {
	v = trim(v);
	if (v == '' || seen[v])
		return;
	seen[v] = true;
	push(arr, v);
}

function is_lan_name(name) {
	name = trim(name);
	return name == 'lan' || match(name, /^lan[0-9]+$/) != null;
}

/* Firewall zones lan / lan2 / … and network interfaces with those names. */
export function lan_iface_names(ctx) {
	let names = [];
	let seen = {};
	try { ctx.load('firewall'); } catch (e) {}
	try { ctx.load('network'); } catch (e) {}
	ctx.foreach('firewall', 'zone', function(s) {
		if (!is_lan_name(s.name || ''))
			return;
		for (let n in as_list(s.network))
			push_unique(names, seen, n);
	});
	ctx.foreach('network', 'interface', function(s) {
		if (is_lan_name(s['.name']))
			push_unique(names, seen, s['.name']);
	});
	if (length(names) == 0)
		push(names, 'lan');
	return names;
}

function first_ip(v) {
	if (type(v) == 'array') {
		for (let x in v) {
			x = trim(x);
			if (x != '')
				return x;
		}
		return '';
	}
	return trim(v || '');
}

export function lan_ifaces(ctx) {
	let out = [];
	for (let name in lan_iface_names(ctx)) {
		let dev = trim(ctx.get('network', name, 'device') || '');
		if (dev == '' && name == 'lan')
			dev = 'br-lan';
		if (dev == '')
			dev = name;
		let safe = replace(dev, /[^A-Za-z0-9._-]/g, '');
		let mac = '';
		if (safe != '')
			mac = trim(readfile('/sys/class/net/' + safe + '/address') || '');
		push(out, {
			name: name,
			dev: dev,
			ip: first_ip(ctx.get('network', name, 'ipaddr')),
			mac: mac
		});
	}
	return out;
}

/* Empty means "not labeled"; callers that already include unlabeled devices
 * should not use this for a blank string. */
export function is_lan_dev(dev) {
	dev = trim(dev);
	if (dev == 'br-lan' || match(dev, /^br-lan/) != null)
		return true;
	if (is_lan_name(dev))
		return true;
	return false;
}
