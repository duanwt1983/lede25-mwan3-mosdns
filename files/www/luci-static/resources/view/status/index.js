'use strict';
'require view';
'require rpc';
'require ui';
'require lede-theme-page as ledeTheme';
'require view.status.ratechart as RateChart';
'require tools.topo-bandix-devlist as TopoBandixDevList';

const callSnapshot = rpc.declare({
	object: 'wanmonitor',
	method: 'snapshot',
	expect: {}
});

const callPulse = rpc.declare({
	object: 'wanmonitor',
	method: 'pulse',
	expect: {}
});

const callRateHist = rpc.declare({
	object: 'wanmonitor',
	method: 'rate_hist',
	params: [ 'window' ],
	expect: {}
});

const callBandixDevices = rpc.declare({
	object: 'luci.bandix_plus',
	method: 'getDevices',
	params: [ 'iface', 'period', 'offset', 'limit' ],
	expect: {}
});

const callBandixSchedules = rpc.declare({
	object: 'luci.bandix_plus',
	method: 'getSchedules',
	expect: {}
});

const callBandixOverview = rpc.declare({
	object: 'luci.bandix_plus',
	method: 'getOverview',
	params: [ 'period' ],
	expect: {}
});

const callBandixTrend = rpc.declare({
	object: 'luci.bandix_plus',
	method: 'getTrend',
	params: [ 'iface', 'mac', 'traffic_type', 'direction' ],
	expect: {}
});

const callWanRestart = rpc.declare({
	object: 'wanmonitor',
	method: 'wan_restart',
	params: [ 'name' ]
});

const callGatewayReboot = rpc.declare({
	object: 'wanmonitor',
	method: 'gateway_reboot',
	params: [ 'source' ]
});

const callBoard = rpc.declare({
	object: 'system',
	method: 'board',
	expect: {}
});

const WINDOWS = [
	{ id: '15m', sec: 900, label: '15 分钟' },
	{ id: '1h', sec: 3600, label: '1 小时' },
	{ id: '6h', sec: 21600, label: '6 小时' },
	{ id: '24h', sec: 86400, label: '24 小时' }
];

const WEEKDAY_ZH = ['星期日', '星期一', '星期二', '星期三', '星期四', '星期五', '星期六'];
const COL_RX = '#16a34a';
const COL_TX = '#2563eb';

function pad2(n) {
	n = Math.floor(Number(n) || 0);
	return (n < 10 ? '0' : '') + n;
}

function bitrateParts(bps) {
	if (!isFinite(bps) || bps < 0)
		bps = 0;
	let v = bps / 1e6;
	let decimals = 0;
	if (v >= 10000)
		decimals = 0;
	else if (v >= 1000)
		decimals = 1;
	else if (v >= 100)
		decimals = 2;
	else if (v >= 10)
		decimals = 3;
	else if (v > 0)
		decimals = 4;
	let num = v.toFixed(decimals);
	if (num.indexOf('.') >= 0)
		num = num.replace(/(\.\d*?)0+$/, '$1').replace(/\.$/, '');
	return { num: num, unit: 'Mbps' };
}

function fmtBitrate(bps) {
	const p = bitrateParts(bps);
	return p.num + ' ' + p.unit;
}

function fmtHudCpu(v) {
	if (v == null || v === '' || !isFinite(Number(v)))
		return '  —%';
	const n = String(Math.round(Number(v)));
	return (n.length < 3 ? ' '.repeat(3 - n.length) : '') + n + '%';
}

function fmtHudBitrate(bps) {
	const p = bitrateParts(bps);
	return p.num + ' ' + p.unit;
}

function fmtHudPlain(v, w) {
	const s = (v == null || v === '') ? '—' : String(v);
	return s.length < (w || 4) ? s : s;
}

function fmtBytes(n) {
	n = Number(n) || 0;
	if (n < 0)
		n = 0;
	if (n < 1024)
		return Math.round(n) + ' B';
	const units = ['KB', 'MB', 'GB', 'TB'];
	let i = -1;
	do {
		n /= 1024;
		i++;
	} while (n >= 1024 && i < units.length - 1);
	return n.toFixed(n >= 100 ? 0 : 1) + ' ' + units[i];
}

function fmtBootUptime(s) {
	s = Math.floor(Number(s) || 0);
	if (s < 0)
		s = 0;
	const d = Math.floor(s / 86400);
	const h = Math.floor((s % 86400) / 3600);
	const m = Math.floor((s % 3600) / 60);
	if (d)
		return d + '天 ' + h + '小时 ' + m + '分';
	if (h)
		return h + '小时 ' + m + '分';
	if (m)
		return m + '分';
	return (s % 60) + '秒';
}

function fmtStatusClock(ms) {
	const d = new Date(ms);
	if (!isFinite(d.getTime()))
		return '--';
	return d.getFullYear() + '-' + pad2(d.getMonth() + 1) + '-' + pad2(d.getDate()) + ' '
		+ pad2(d.getHours()) + '：' + pad2(d.getMinutes()) + '：' + pad2(d.getSeconds()) + ' '
		+ WEEKDAY_ZH[d.getDay()];
}

function parseRouterClockMs(sys) {
	sys = sys || {};
	let day = sys.clock_day || '';
	let hms = sys.clock_hms || '';
	if ((!day || !hms) && sys.clock) {
		const m = /^(\d{4}-\d{2}-\d{2}) (\d{2}:\d{2}:\d{2})$/.exec(String(sys.clock));
		if (m) {
			day = m[1];
			hms = m[2];
		}
	}
	const dm = /^(\d{4})-(\d{2})-(\d{2})$/.exec(day);
	const tm = /^(\d{2}):(\d{2}):(\d{2})$/.exec(hms);
	if (!dm || !tm)
		return null;
	const ms = new Date(+dm[1], +dm[2] - 1, +dm[3], +tm[1], +tm[2], +tm[3]).getTime();
	return isFinite(ms) ? ms : null;
}

function protoLabel(p) {
	p = (p || '').toLowerCase();
	if (p === 'pppoe')
		return 'PPPoE';
	if (p === 'dhcp')
		return 'DHCP';
	if (p === 'static')
		return '静态';
	return p || '—';
}

function fmtLatency(v) {
	if (v == null || v === '')
		return '—';
	const n = Number(v);
	if (!isFinite(n) || n <= 0)
		return '—';
	return (n < 10 ? n.toFixed(1) : n.toFixed(0)) + ' ms';
}

function memPct(info) {
	const mem = (info && info.memory) || {};
	const total = Number(mem.total) || 0;
	const avail = Number(mem.available != null ? mem.available : mem.free) || 0;
	return total ? Math.round((Math.max(0, total - avail) / total) * 100) : 0;
}

function isRpcAbort(e) {
	const m = e && e.message ? String(e.message) : String(e || '');
	return /aborted/i.test(m) || e === '0' || (e && e.name === 'AbortError');
}

function rpcSafe(promise, fallback) {
	return Promise.resolve(promise).catch(function(e) {
		if (isRpcAbort(e))
			return fallback;
		throw e;
	});
}

function bandixUnwrap(r, fallback) {
	if (r == null)
		return fallback;
	if (typeof r === 'string') {
		try { r = JSON.parse(r); } catch (e) { return fallback; }
	}
	if (r.ok === false)
			return fallback;
	return r.data == null ? fallback : r.data;
}

const BANDIX_PAGE_SIZE = 150;
const BANDIX_MAX_DEVICES = 50000;

function fetchAllBandixDevices(iface, period) {
	let offset = 0;
	let all = [];
	let prevSig = null;
	const nextPage = function() {
		return callBandixDevices(
			iface || '',
			period || '',
			String(offset),
			String(BANDIX_PAGE_SIZE)
		).then(function(r) {
			if (r == null)
				return null;
			if (typeof r === 'string') {
				try { r = JSON.parse(r); } catch (e) { return null; }
			}
			if (!r || r.ok === false || !Array.isArray(r.data))
				return offset > 0 ? all : null;
			const page = r.data;
			if (offset === 0 && page.length > BANDIX_PAGE_SIZE)
				return page;
			const sig = page.length
				? (bandixDeviceIface(page[0]) + '|' + (page[0].mac || '') + '|' + page.length)
				: '';
			if (offset > 0 && page.length > 0 && sig === prevSig)
				return all;
			prevSig = sig;
			all = all.concat(page);
			if (page.length < BANDIX_PAGE_SIZE || all.length >= BANDIX_MAX_DEVICES)
				return all;
			offset += page.length;
			return nextPage();
		});
	};
	return nextPage();
}

function bandixDeviceIface(d) {
	if (!d || typeof d !== 'object')
		return '';
	let v = d.logical_iface != null ? String(d.logical_iface).trim() : '';
	if (v)
		return v;
	v = d.iface != null ? String(d.iface).trim() : '';
	if (v)
		return v;
	return d.ifname != null ? String(d.ifname).trim() : '';
}

/* getTrend 的速率在采样点上，getOverview 的速率在 metrics 里。两边字段相同。 */
function bandixMetricBps(m, down) {
	let src = m || {};
	const nested = src.metrics;
	const has = function(o) {
		return !!(o && (o.up_v4_bps != null || o.down_v4_bps != null ||
			o.up_v6_bps != null || o.down_v6_bps != null));
	};
	if (!has(src) && has(nested))
		src = nested;
	if (down)
		return (+src.down_v4_bps || 0) + (+src.down_v6_bps || 0);
	return (+src.up_v4_bps || 0) + (+src.up_v6_bps || 0);
}

/* bandix 接口：up = 入站，down = 出站，和总览页同一组字段。
 * 外网 ↓ 用入站（用户下载），内网 ↓ 用出站（发往终端的下载）。 */
function bplusUserRates(metrics, lanSide) {
	const inn = bandixMetricBps(metrics, false);
	const out = bandixMetricBps(metrics, true);
	if (lanSide)
		return { down: out, up: inn };
	return { down: inn, up: out };
}

function bandixFirstIpv4(d) {
	const arr = d && d.ipv4;
	if (!arr || !arr.length)
		return '';
	return String(arr[0]).split('/')[0].trim();
}

function isLanClientIface(iface) {
	if (!iface)
		return true;
	if (iface === 'br-lan' || iface.indexOf('br-lan') === 0)
		return true;
	return iface === 'lan' || /^lan\d+$/.test(iface);
}

function ip4num(ip) {
	const p = String(ip || '').split('.');
	if (p.length !== 4)
		return null;
	let n = 0;
	for (let i = 0; i < 4; i++) {
		const o = +p[i];
		if (!isFinite(o) || o < 0 || o > 255)
			return null;
		n = (n * 256) + o;
	}
	return n >>> 0;
}

function ipInCidr(ip, base, prefix) {
	prefix = Number(prefix) || 0;
	if (prefix <= 0 || prefix > 32)
		return false;
	const a = ip4num(ip);
	const b = ip4num(base);
	if (a == null || b == null)
		return false;
	const shift = 32 - prefix;
	return (a >>> shift) === (b >>> shift);
}

function cidrText(lan) {
	if (!lan || !lan.ipv4)
		return '';
	if (Number(lan.prefix) > 0)
		return lan.ipv4 + '/' + lan.prefix;
	return lan.ipv4;
}

function fmtPortSpeed(n) {
	n = +n || 0;
	if (!(n > 0))
		return '—';
	if (n >= 10000)
		return (n / 1000) + 'G';
	if (n > 1000)
		return (n / 1000) + 'G';
	return n + 'M';
}

function portIpText(p) {
	if (!p || !p.ipv4)
		return '—';
	if (+p.prefix > 0)
		return p.ipv4 + '/' + p.prefix;
	return p.ipv4;
}

function portSpeedColor(speed, on) {
	if (!on)
		return '#9ca3af';
	const n = +speed || 0;
	if (n >= 10000)
		return '#ea580c';
	if (n >= 5000)
		return '#7c3aed';
	if (n >= 2500)
		return '#0284c7';
	if (n >= 1000)
		return '#16a34a';
	if (n > 0)
		return '#ca8a04';
	return '#16a34a';
}

function portSvg(media, on, speed) {
	const c = portSpeedColor(speed, on);
	const sw = '2.4';
	let pins = '';
	for (let i = 0; i < 8; i++)
		pins += '<rect x="' + (20 + i * 5) + '" y="20" width="2.6" height="7" rx="0.4" fill="' + c + '"/>';
	const face = media === 'fiber'
		? '<rect x="20" y="20" width="14" height="26" rx="2" fill="none" stroke="' + c + '" stroke-width="' + sw + '"/>' +
			'<rect x="42" y="20" width="14" height="26" rx="2" fill="none" stroke="' + c + '" stroke-width="' + sw + '"/>' +
			'<circle cx="27" cy="33" r="2.2" fill="' + c + '"/>' +
			'<circle cx="49" cy="33" r="2.2" fill="' + c + '"/>'
		: '<path d="M18 18 H62 V36 H54 V44 H46 V56 H34 V44 H26 V36 H18 Z" fill="none" stroke="' + c + '" stroke-width="' + sw + '" stroke-linejoin="miter"/>' +
			pins;
	const led = on ? c : 'none';
	return '<svg viewBox="0 0 80 80" width="52" height="52" aria-hidden="true">' +
		'<rect x="4" y="4" width="72" height="72" rx="12" fill="none" stroke="' + c + '" stroke-width="2.8"/>' +
		face +
		'<circle cx="62" cy="64" r="4" fill="' + led + '" stroke="' + c + '" stroke-width="1.8"/>' +
		'</svg>';
}

function portUptimeText(p) {
	const on = !!(p && (p.enabled === true || p.enabled === 1));
	if (!on)
		return '—';
	let s = +p.uptime || 0;
	if (!p._uptimeAt)
		p._uptimeAt = Date.now();
	s += (Date.now() - p._uptimeAt) / 1000;
	return fmtBootUptime(s);
}

function portTipLines(p) {
	const lines = [];
	if (p && p.ipv4)
		lines.push('IP地址  ' + portIpText(p));
	if (p && +p.speed > 0)
		lines.push('端口速率  ' + fmtPortSpeed(p.speed));
	if (p && (p.enabled === true || p.enabled === 1))
		lines.push('在线时长  ' + portUptimeText(p));
	return lines;
}

function ledPeriodMs(bps) {
	if (!(bps >= 20000))
		return 0;
	const ms = 2400 - (Math.log10(bps) - 5) * 700;
	return Math.max(320, Math.min(2400, Math.round(ms / 40) * 40));
}

function lanGroupOrder(name) {
	const m = /^lan([0-9]*)$/.exec(name || '');
	if (!m)
		return 10000;
	return m[1] === '' ? 0 : parseInt(m[1], 10);
}

function portGroupTitle(kind, sample) {
	if (kind === 'wan')
		return 'WAN';
	if (kind !== 'lan')
		return '空闲';
	return (sample && sample.ifname) ? String(sample.ifname) : 'lan';
}

/* 每条 LAN 接口单独一框；同一条 LAN 上的网口仍在一起。WAN 口放在一个框里。 */
function portGroups(ports) {
	const lans = {};
	const lanNames = [];
	const wan = [];
	const idle = [];
	(ports || []).forEach(function(p) {
		const kind = p && (p.kind === 'lan' || p.kind === 'wan') ? p.kind : 'idle';
		if (kind === 'wan') {
			wan.push(p);
			return;
		}
		if (kind !== 'lan') {
			idle.push(p);
			return;
		}
		const key = (p && p.ifname) ? String(p.ifname) : 'lan';
		if (!lans[key]) {
			lans[key] = [];
			lanNames.push(key);
		}
		lans[key].push(p);
	});
	lanNames.sort(function(a, b) { return lanGroupOrder(a) - lanGroupOrder(b); });
	const groups = lanNames.map(function(key) {
		return { id: 'lan-' + key, title: portGroupTitle('lan', lans[key][0]), ports: lans[key] };
	});
	if (wan.length)
		groups.push({ id: 'wan', title: 'WAN', ports: wan });
	if (idle.length)
		groups.push({ id: 'idle', title: '空闲', ports: idle });
	return groups;
}

function portCard(p) {
	const on = !!(p && (p.enabled === true || p.enabled === 1));
	const media = (p && p.media === 'fiber') ? 'fiber' : 'copper';
	const icon = E('div', { 'class': 'net-port-icon' });
	icon.innerHTML = portSvg(media, on, p && p.speed).replace('<circle cx="62"', '<circle class="net-port-led" cx="62"');
	const name = (p && p.name) || '';
	return E('div', {
		'class': 'net-port net-port-' + media + (on ? ' is-on' : ' is-off'),
		'data-port': name
	}, [
		E('div', { 'class': 'net-port-tip' }),
		icon,
		E('div', { 'class': 'net-port-name' }, name)
	]);
}

function lineStatusOk(up, health) {
	return up !== false && health !== 'bad' && health !== 'warn';
}

function statusTextNode(text, ok) {
	return E('span', { 'class': ok ? 'net-st-ok' : 'net-st-bad' }, text);
}

function setLineSub(el, statusText, ok, rest) {
	el.textContent = '';
	el.appendChild(statusTextNode(statusText, ok));
	if (rest)
		el.appendChild(E('span', { 'class': 'net-card-meta' }, ' · ' + rest));
}

function drawChart(el, spec) {
	const fn = (RateChart && RateChart.renderInto) ||
		(RateChart && RateChart.prototype && RateChart.prototype.renderInto);
	if (fn && el)
		fn.call(RateChart, el, spec);
}

function histSeries(hist, key) {
	const s = hist && hist.series && hist.series[key];
		return {
		rx: (s && s.rx) || [],
		tx: (s && s.tx) || [],
		lat: (s && s.lat) || []
	};
}

function sumHist(hist, keys) {
	const t = (hist && hist.t) || [];
	const rx = [];
	const tx = [];
	for (let i = 0; i < t.length; i++) {
		let r = null;
		let u = null;
		keys.forEach(function(k) {
			const s = histSeries(hist, k);
			if (s.rx[i] != null && isFinite(Number(s.rx[i])))
				r = (r || 0) + Number(s.rx[i]);
			if (s.tx[i] != null && isFinite(Number(s.tx[i])))
				u = (u || 0) + Number(s.tx[i]);
		});
		rx.push(r);
		tx.push(u);
	}
	return { rx: rx, tx: tx, lat: [] };
}

return view.extend({
	title: null,
	handleSaveApply: null,
	handleSave: null,
	handleReset: null,

	load() {
		const win = this.windowSec();
		return Promise.all([
			rpcSafe(callSnapshot(), {}),
			rpcSafe(callBoard(), {}),
			rpcSafe(callRateHist(win), {})
		]).then(function(res) {
			return [ res[0] || {}, res[1] || {}, res[2] || {} ];
		});
	},

	windowSec() {
		let id = '1h';
		try { id = localStorage.getItem('lede-net-window') || '1h'; } catch (e) {}
		const hit = WINDOWS.find(function(w) { return w.id === id; });
		this._windowId = hit ? hit.id : '1h';
		return hit ? hit.sec : 3600;
	},

	setWindow(id) {
		const hit = WINDOWS.find(function(w) { return w.id === id; });
		if (!hit)
			return;
		this._windowId = hit.id;
		try { localStorage.setItem('lede-net-window', hit.id); } catch (e) {}
		this.markWindow();
		this.fetchHist();
	},

	markWindow() {
		const bar = this.el('range', 'net-range');
		if (!bar)
				return;
		const id = this._windowId || '1h';
		bar.querySelectorAll('[data-win]').forEach(function(btn) {
			btn.classList.toggle('cbi-button-action', btn.getAttribute('data-win') === id);
		});
	},

	noteClock(sys) {
		const ms = parseRouterClockMs(sys);
		if (ms == null)
			return;
		this._clkMs = ms;
		this._clkAt = Date.now();
		this.syncHudClock();
	},

	syncHudClock() {
		this.placeStatusClock();
		const el = document.getElementById('lede-clock');
		if (!el)
				return;
		if (this._clkMs == null) {
			el.textContent = '--';
				return;
		}
		el.textContent = fmtStatusClock(this._clkMs + (Date.now() - (this._clkAt || Date.now())));
	},

	placeStatusClock() {
		let bar = document.querySelector('#maincontent h2[name="content"]')
			|| document.querySelector('#maincontent h2.topo-status-bar');
		const hud = this.el('hud', 'topo-hud');
		if (!bar) {
			const parent = document.querySelector('#maincontent .container')
				|| document.getElementById('maincontent');
			const view = document.getElementById('view');
			if (!parent)
				return;
			bar = E('h2', { 'name': 'content', 'class': 'topo-status-bar' });
			if (view && view.parentNode === parent)
				parent.insertBefore(bar, view);
			else
				parent.insertBefore(bar, parent.firstChild);
		}
		bar.classList.add('topo-status-bar');
		Array.from(bar.childNodes).forEach(function(node) {
			if (node.nodeType === 3) {
				node.textContent = String(node.textContent || '').replace(/状态/g, '');
				return;
			}
			if (node.nodeType !== 1)
				return;
			if (node.id === 'topo-hud' || node.id === 'lede-clock')
				return;
			if (String(node.textContent || '').trim() === '状态')
				node.parentNode.removeChild(node);
		});
		if (hud && hud.parentNode !== bar)
			bar.insertBefore(hud, bar.firstChild);
		let clock = document.getElementById('lede-clock');
		if (!clock)
			clock = E('div', { 'id': 'lede-clock', 'class': 'lede-clock-status' }, '--');
		else
			clock.className = 'lede-clock-status';
		if (clock.parentNode !== bar)
			bar.appendChild(clock);
	},

	startLiveClock() {
		if (this._clkIv)
			return;
		const self = this;
		this._clkIv = window.setInterval(function() { self.syncHudClock(); }, 250);
	},

	lansOf(snap) {
		const rows = snap && Array.isArray(snap.lans) ? snap.lans.filter(function(x) { return x && x.name; }) : [];
		if (rows.length)
			return rows;
		const lan = (snap && snap.lan) || {};
		return [{
			name: 'lan',
			device: lan.device || 'br-lan',
			ipv4: lan.ipv4 || '',
			prefix: 0,
			up: lan.up !== false,
			down_bps: +lan.down_bps || 0,
			up_bps: +lan.up_bps || 0
		}];
	},

	lanIfaceSet() {
		const set = {};
		const add = function(name) {
			name = String(name || '').trim();
			if (name)
				set[name] = true;
		};
		this.lansOf(this.snap).forEach(function(l) {
			add(l.device);
			add(l._bplus);
			add(l.name);
			if (l.name) {
				add('br-' + l.name);
				add('br_' + l.name);
			}
		});
		return set;
	},

	lanGatewaySet() {
		const gw = {};
		this.lansOf(this.snap).forEach(function(l) {
			if (l && l.ipv4)
				gw[String(l.ipv4).trim()] = true;
		});
		const mainIp = this.snap && this.snap.lan && this.snap.lan.ipv4;
		if (mainIp)
			gw[String(mainIp).trim()] = true;
		return gw;
	},

	isLanTerminal(d) {
		if (!d || typeof d !== 'object')
			return false;
		const iface = bandixDeviceIface(d);
		if (iface && !this.lanIfaceSet()[iface])
			return false;
		const ip = bandixFirstIpv4(d) || (d.ip ? String(d.ip).trim() : '');
		if (ip && this.lanGatewaySet()[ip])
			return false;
		return true;
	},

	withoutWanDevices(list) {
		const self = this;
		return (list || []).filter(function(d) { return self.isLanTerminal(d); });
	},

	onlineDevicesFromSnap() {
		const raw = (this.snap && Array.isArray(this.snap.clients)) ? this.snap.clients : [];
		const out = [];
		const seen = {};
		const self = this;
		raw.forEach(function(c) {
			if (!c || typeof c !== 'object' || c.online === false)
				return;
			const iface = bandixDeviceIface(c) || String(c.iface || '').trim();
			const mac = String(c.mac || '').trim().toLowerCase();
			const ip = bandixFirstIpv4(c) || String(c.ip || '').trim();
			if (!mac && !ip)
				return;
			if (mac && seen[mac])
				return;
			const d = {
				logical_iface: iface,
				iface: iface,
				mac: mac,
				hostname: (c.hostname || c.name || '').trim() || '-',
				ipv4: (Array.isArray(c.ipv4) && c.ipv4.length) ? c.ipv4 : (ip ? [ ip ] : []),
				ipv6: Array.isArray(c.ipv6) ? c.ipv6 : [],
				online: true,
				metrics: (c.metrics && typeof c.metrics === 'object') ? c.metrics : {
					down_v4_bps: +c.down_bps || +c.rx || 0,
					up_v4_bps: +c.up_bps || +c.tx || 0,
					down_v6_bps: 0,
					up_v6_bps: 0
				},
				cumulative: (c.cumulative && typeof c.cumulative === 'object') ? c.cumulative : {
					down_v4_bytes: +c.rx_bytes || 0,
					up_v4_bytes: +c.tx_bytes || 0,
					down_v6_bytes: 0,
					up_v6_bytes: 0
				}
			};
			if (!self.isLanTerminal(d))
				return;
			if (mac)
				seen[mac] = true;
			out.push(d);
		});
		return out;
	},

	isLiveOnlineQuery(q) {
		q = q || ((TopoBandixDevList.getQuery && this._bandixDevListMounted)
			? TopoBandixDevList.getQuery() : { iface: '', period: '', status: 'online' });
		return (!q.status || q.status === 'online') && !q.period;
	},

	syncBandixDevListIfLive() {
		if (!this._bandixDevListMounted || !this.isLiveOnlineQuery())
			return;
		const onlineDevs = this.onlineDevicesFromSnap();
		const totalAll = Math.max(
			onlineDevs.length,
			+((this.snap && this.snap.clients_sum && this.snap.clients_sum.leases) || 0)
		);
		TopoBandixDevList.setSharedData(onlineDevs, this._bandixSchedules || [], {
			totalAll: totalAll,
			onlineAll: onlineDevs.length
		});
	},

	onlineClientCount() {
		if (this._bandixDevices && this._bandixDevices.length) {
			return this.clientsFromDevices(this._bandixDevices).filter(function(c) {
				return c.online;
			}).length;
		}
		if (this.snap && Array.isArray(this.snap.clients))
			return this.onlineDevicesFromSnap().length;
		const sumOn = this.snap && this.snap.clients_sum && +this.snap.clients_sum.online;
		return (sumOn > 0) ? sumOn : 0;
	},

	clientsFromDevices(devices) {
		const self = this;
		const out = [];
		(devices || []).forEach(function(d) {
			if (!d || typeof d !== 'object')
				return;
			if (!self.isLanTerminal(d))
				return;
			const iface = bandixDeviceIface(d);
			const mac = String(d.mac || '').trim().toLowerCase();
			const ip = bandixFirstIpv4(d);
			if (!mac && !ip)
				return;
			const met = d.metrics || {};
			const cum = d.cumulative || {};
			let host = d.hostname != null ? String(d.hostname).trim() : '';
			if (host === '-')
				host = '';
			out.push({
				mac: mac,
				ip: ip,
				hostname: host,
				iface: iface,
				online: d.online === true || d.online === 1 || d.online === '1',
				rx: bandixMetricBps(met, true),
				tx: bandixMetricBps(met, false),
				rx_bytes: (+cum.down_v4_bytes || 0) + (+cum.down_v6_bytes || 0),
				tx_bytes: (+cum.up_v4_bytes || 0) + (+cum.up_v6_bytes || 0)
			});
		});
		return out;
	},

	clientsOf() {
		if (this._bandixDevices && this._bandixDevices.length)
			return this.clientsFromDevices(this._bandixDevices);
		return ((this.snap && this.snap.clients) || []).map(function(c) {
		return {
				mac: c.mac || '',
				ip: c.ip || '',
				hostname: c.hostname || c.name || '',
				iface: c.iface || '',
				online: c.online !== false,
				rx: +c.down_bps || +c.rx || 0,
				tx: +c.up_bps || +c.tx || 0,
				rx_bytes: +c.rx_bytes || 0,
				tx_bytes: +c.tx_bytes || 0
			};
		});
	},

	lanKeyFor(c, lans) {
		const iface = String(c.iface || '');
		if (iface) {
			const hit = lans.find(function(l) {
				return iface === l.device || iface === l.name || iface === ('br-' + l.name);
			});
			if (hit)
				return hit.name;
		}
		if (c.ip) {
			const byIp = lans.find(function(l) { return ipInCidr(c.ip, l.ipv4, l.prefix); });
			if (byIp)
				return byIp.name;
		}
		if (lans.length === 1)
			return lans[0].name;
		return '';
	},

	noteLatency(name, value, ts) {
		if (!name || value == null || value === '')
			return;
		const n = Number(value);
		if (!(n > 0))
					return;
		if (!this._latLive)
			this._latLive = {};
		const arr = this._latLive[name] || (this._latLive[name] = []);
		const t = ts || (Date.now() / 1000);
		const last = arr.length ? arr[arr.length - 1] : null;
		if (last && t - last.t < 0.4)
			return;
		arr.push({ t: t, v: n });
		const cut = t - this.windowSec() - 5;
		while (arr.length && arr[0].t < cut)
			arr.shift();
	},

	noteWanLatency(list, ts) {
		const self = this;
		(list || []).forEach(function(w) {
			if (w && w.name)
				self.noteLatency(w.name, w.latency, ts);
		});
	},

	fillWanLatency(series, name) {
		if (!series || !Array.isArray(series.t))
			return series;
		const samples = [];
		const ht = (this.hist && this.hist.t) || [];
		const hl = (histSeries(this.hist, name).lat) || [];
		for (let i = 0; i < ht.length; i++) {
			const n = Number(hl[i]);
			if (!(n > 0) || !(+ht[i] > 0))
				continue;
			samples.push({ t: +ht[i], v: n });
		}
		const live = (this._latLive && this._latLive[name]) || [];
		for (let i = 0; i < live.length; i++)
			samples.push(live[i]);
		samples.sort(function(a, b) { return a.t - b.t; });
		const lat = new Array(series.t.length);
		let j = -1;
		for (let i = 0; i < series.t.length; i++) {
			const ts = +series.t[i];
			while (j + 1 < samples.length && samples[j + 1].t <= ts + 0.25)
				j++;
			if (j >= 0 && samples[j].t <= ts + 0.25 && ts - samples[j].t <= 12)
				lat[i] = samples[j].v;
			else
				lat[i] = null;
		}
		series.lat = lat;
		return series;
	},

	applySnap(snap) {
		if (!snap)
			return;
		this.snap = snap;
		this.noteWanLatency(snap.wans, Date.now() / 1000);
		this.noteClock(snap.sys);
		if (this._overview)
			this.applyOverview(this._overview);
		else
			this.paint();
		this.syncBandixDevListIfLive();
	},

	applyPulse(p) {
		if (!p)
			return;
		this.noteClock(p.sys);
		if (!this.snap)
			this.snap = {};
		if (p.sys)
			this.snap.sys = Object.assign({}, this.snap.sys || {}, p.sys);
		if (p.lan)
			this.snap.lan = Object.assign({}, this.snap.lan || {}, p.lan);
		if (Array.isArray(p.lans) && p.lans.length)
			this.snap.lans = p.lans;
		if (Array.isArray(p.clients))
			this.snap.clients = p.clients;
		if (p.clients_sum)
			this.snap.clients_sum = Object.assign({}, this.snap.clients_sum || {}, p.clients_sum);
		if (p.wan_rates && Array.isArray(this.snap.wans)) {
			this.snap.wans.forEach(function(w) {
				const r = p.wan_rates[w.name];
				if (!r)
				return;
				w.down_bps = +r.down_bps || 0;
				w.up_bps = +r.up_bps || 0;
			});
		}
		this.notePortOctets(p.port_octets);
		if (p.latency && Array.isArray(this.snap.wans)) {
			const now = Date.now() / 1000;
			this.snap.wans.forEach(function(w) {
				if (!w || !w.name || p.latency[w.name] == null || p.latency[w.name] === '')
				return;
				w.latency = p.latency[w.name];
				this.noteLatency(w.name, w.latency, now);
			}, this);
		}
		if (this._overview)
			this.applyOverview(this._overview);
		else
			this.paint();
		this.syncBandixDevListIfLive();
	},

	sameBandixIface(row, ifname) {
		if (!row || !ifname)
			return false;
		return row.device === ifname || row.name === ifname || row._bplus === ifname ||
			('br-' + row.name) === ifname;
	},

	applyOverview(list) {
		if (!Array.isArray(list))
			return;
		this._overview = list;
		if (!this.snap)
			this.snap = {};
		const wans = Array.isArray(this.snap.wans) ? this.snap.wans : [];
		const lans = this.lansOf(this.snap);
		const used = [];
		const self = this;
		list.forEach(function(item) {
			if (!item || !item.ifname)
				return;
			const ifname = String(item.ifname);
			const zone = String(item.zone || '').toLowerCase();
			const wanHit = wans.find(function(w) { return self.sameBandixIface(w, ifname); });
			const lanHit = lans.find(function(l) { return self.sameBandixIface(l, ifname); });
			const lanSide = zone === 'lan' || !!lanHit || ifname === 'br-lan' || ifname.indexOf('br-lan') === 0;
			const wanSide = !lanSide && (zone === 'wan' || !!wanHit);
			if (!lanSide && !wanSide)
				return;
			const rates = bplusUserRates(item.metrics, lanSide);
			if (lanSide) {
				const row = lanHit || {
					name: ifname.replace(/^br-/, '') || ifname,
					device: ifname,
					up: true
				};
				row.device = row.device || ifname;
				row.down_bps = rates.down;
				row.up_bps = rates.up;
				row._bplus = ifname;
				if (!lanHit)
					lans.push(row);
			} else if (wanHit) {
				wanHit.down_bps = rates.down;
				wanHit.up_bps = rates.up;
				wanHit._bplus = ifname;
		} else {
					return;
				}
			used.push(ifname);
		});
		this._bplusIf = used;
		if (lans.length) {
			this.snap.lans = lans;
			let down = 0;
			let up = 0;
			lans.forEach(function(l) {
				down += +l.down_bps || 0;
				up += +l.up_bps || 0;
			});
			this.snap.lan = Object.assign({}, this.snap.lan || {}, {
				down_bps: down,
				up_bps: up
			});
		}
		this.snap.wans = wans;
		this.paint();
	},

	refreshBandixIface() {
		if (this._ovBusy)
			return;
		this._ovBusy = true;
		const self = this;
		callBandixOverview('all').then(function(r) {
			const list = bandixUnwrap(r, []);
			self.applyOverview(Array.isArray(list) ? list : []);
			if (!self._trendOnce) {
				self._trendOnce = true;
				self.refreshWanTrends();
			}
		}).catch(function() {}).finally(function() {
			self._ovBusy = false;
		});
	},

	bandixNames(wantWan) {
		const down = {};
		const wan = {};
		((this.snap && this.snap.wans) || []).forEach(function(w) {
			if (!w || !w._bplus)
				return;
			if (w.up === false)
				down[w._bplus] = true;
			else
				wan[w._bplus] = true;
		});
		const names = (this._bplusIf || []).filter(function(n) { return !down[n]; });
		let marked = false;
		names.forEach(function(n) {
			if (wan[n])
				marked = true;
		});
		if (!marked)
			return wantWan ? names.slice() : [];
		return names.filter(function(n) { return wantWan ? !!wan[n] : !wan[n]; });
	},

	pullTrend(ifname) {
		const self = this;
		if (!ifname)
			return Promise.resolve();
		if (!this._trendBusy)
			this._trendBusy = {};
		if (this._trendBusy[ifname])
			return Promise.resolve();
		this._trendBusy[ifname] = true;
		return callBandixTrend(ifname, '', '', '').then(function(r) {
			const rows = bandixUnwrap(r, []);
			if (!self._trends)
				self._trends = {};
			const prev = self._trends[ifname];
			if (Array.isArray(rows) && (rows.length >= 2 || !(prev && prev.length >= 2)))
				self._trends[ifname] = rows;
			self.paintCharts();
		}).catch(function() {}).finally(function() {
			self._trendBusy[ifname] = false;
		});
	},

	/* 每次只补一条没在请求中的外网。某条趋势卡住时，其它口继续用 Bandix Plus 的数据画。 */
	refreshWanTrends() {
		const list = this.bandixNames(true);
		if (!list.length)
			return;
		const start = (this._wanTurn || 0) % list.length;
		this._wanTurn = start + 1;
		const busy = this._trendBusy || {};
		for (let n = 0; n < list.length; n++) {
			const ifname = list[(start + n) % list.length];
			if (!busy[ifname]) {
				this.pullTrend(ifname);
				return;
			}
		}
	},

	refreshLanTrend() {
		const list = this.bandixNames(false);
		if (!list.length)
			return;
		const i = (this._lanTurn || 0) % list.length;
		this._lanTurn = i + 1;
		this.pullTrend(list[i]);
	},

	trendOf(ifname, lanSide) {
		const rows = (this._trends && this._trends[ifname]) || [];
		const cut = Date.now() - this.windowSec() * 1000;
		const pack = function(list) {
			const t = [];
			const rx = [];
			const tx = [];
			list.forEach(function(p) {
				const ts = +p.ts_ms || 0;
				if (!ts)
					return;
				const rates = bplusUserRates(p, lanSide);
				t.push(ts / 1000);
				rx.push(rates.down);
				tx.push(rates.up);
			});
			return { t: t, rx: rx, tx: tx, lat: [] };
		};
		const fresh = [];
		rows.forEach(function(p) {
			if ((+p.ts_ms || 0) >= cut)
				fresh.push(p);
		});
		return pack(fresh.length >= 2 ? fresh : rows);
	},

	/* Older than the bandix trend buffer stays in rate_hist. The live tail is getTrend, the same series the bandix-plus page draws. */
	mergeSeries(histT, hist, trend) {
		const t = [];
		const rx = [];
		const tx = [];
		const lat = [];
		const cut = trend.t.length ? trend.t[0] : Infinity;
		const ht = histT || [];
		const hr = (hist && hist.rx) || [];
		const hx = (hist && hist.tx) || [];
		const hl = (hist && hist.lat) || [];
		for (let i = 0; i < ht.length; i++) {
			if (!(ht[i] > 0) || ht[i] >= cut - 1)
				continue;
			t.push(ht[i]);
			rx.push(i < hr.length ? hr[i] : null);
			tx.push(i < hx.length ? hx[i] : null);
			lat.push(i < hl.length ? hl[i] : null);
		}
		for (let i = 0; i < trend.t.length; i++) {
			t.push(trend.t[i]);
			rx.push(trend.rx[i]);
			tx.push(trend.tx[i]);
			lat.push(null);
		}
		return { t: t, rx: rx, tx: tx, lat: lat };
	},

	seriesFor(histKey, ifname, lanSide) {
		const trend = ifname ? this.trendOf(ifname, lanSide) : { t: [], rx: [], tx: [], lat: [] };
		const hist = histSeries(this.hist, histKey);
		const ht = (this.hist && this.hist.t) || [];
		let out;
		if (trend.t.length >= 2)
			out = this.mergeSeries(ht, hist, trend);
		else if ((hist.rx && hist.rx.length) || (hist.tx && hist.tx.length))
			out = { t: ht, rx: hist.rx, tx: hist.tx, lat: hist.lat || [] };
		else
			out = trend;
		if (!lanSide && histKey)
			this.fillWanLatency(out, histKey);
		return out;
	},

	sumTrend(ifnames, lanSide) {
		const acc = {};
		const order = [];
		const self = this;
		ifnames.forEach(function(ifname) {
			const s = self.trendOf(ifname, lanSide);
			s.t.forEach(function(ts, i) {
				const k = String(Math.round(ts));
				if (!acc[k]) {
					acc[k] = { t: ts, rx: 0, tx: 0 };
					order.push(k);
				}
				acc[k].rx += +s.rx[i] || 0;
				acc[k].tx += +s.tx[i] || 0;
			});
		});
		order.sort(function(a, b) { return acc[a].t - acc[b].t; });
		return {
			t: order.map(function(k) { return acc[k].t; }),
			rx: order.map(function(k) { return acc[k].rx; }),
			tx: order.map(function(k) { return acc[k].tx; }),
			lat: []
		};
	},

	applyHist(h) {
		if (!h || typeof h !== 'object')
			return;
		this.hist = h;
		this.paintCharts();
	},

	fetchHist() {
		const self = this;
		if (this._histBusy)
				return;
		this._histBusy = true;
		callRateHist(this.windowSec()).then(function(h) {
			self.applyHist(h || {});
				}).catch(function() {}).finally(function() {
			self._histBusy = false;
		});
	},

	el(key, id) {
		if (this._els && this._els[key])
			return this._els[key];
		return document.getElementById(id);
	},

	fillHud() {
		const el = this.el('hud', 'topo-hud');
		const snap = this.snap;
		if (!el || !snap)
			return;
		let wanRx = 0;
		let wanTx = 0;
		(snap.wans || []).forEach(function(w) {
			wanRx += +w.down_bps || 0;
			wanTx += +w.up_bps || 0;
		});
		const sys = snap.sys || {};
		const lan = snap.lan || {};
		const online = this.onlineClientCount();
		const cs = snap.clients_sum || {};
		const dhcpRemain = (cs.dhcp_remain != null && cs.dhcp_remain !== '') ? String(cs.dhcp_remain) : '—';
		const defs = [
			{ id: 'load', k: '15分钟负载', v: fmtHudPlain(sys.load_15, 6) },
			{ id: 'cpu', k: 'CPU', v: fmtHudCpu(sys.cpu_pct) },
			{ id: 'temp', k: '温度', v: sys.temp_c ? Math.round(Number(sys.temp_c)) + '℃' : '—' },
			{ id: 'mem', k: '内存', v: fmtHudCpu(sys.mem_pct != null ? sys.mem_pct : memPct(this.info)) },
			{ id: 'conn', k: '连接数', v: fmtHudPlain(sys.conn != null ? sys.conn : '—', 5) },
			{ id: 'wanrx', k: 'WAN↓', v: fmtHudBitrate(wanRx) },
			{ id: 'wantx', k: 'WAN↑', v: fmtHudBitrate(wanTx) },
			{ id: 'lanrx', k: 'LAN↓', v: fmtHudBitrate(lan.down_bps) },
			{ id: 'lantx', k: 'LAN↑', v: fmtHudBitrate(lan.up_bps) },
			{ id: 'online', k: '在线终端', v: String(online) },
			{ id: 'dhcp_remain', k: 'DHCP可用', v: dhcpRemain },
			{ id: 'uptime', k: '运行时长', v: fmtBootUptime(sys.uptime) }
		];
		if (!this._hudCells || !el.firstChild) {
			el.innerHTML = '';
			this._hudCells = {};
			defs.forEach(function(d) {
				const val = E('div', { 'class': 'v' }, d.v);
				el.appendChild(E('div', { 'class': 'topo-kpi', 'data-hud-id': d.id }, [
					E('div', { 'class': 'k' }, d.k),
					val
				]));
				this._hudCells[d.id] = val;
			}, this);
		}
		const ah = (sys.alert_hud && typeof sys.alert_hud === 'object') ? sys.alert_hud : {};
		defs.forEach(function(d) {
			const node = this._hudCells[d.id];
			if (!node)
				return;
			node.textContent = d.v;
			const on = (d.id === 'load' && ah.load) || (d.id === 'cpu' && ah.cpu) || (d.id === 'temp' && ah.temp);
			node.classList.toggle('topo-kpi-alert', !!on);
		}, this);
	},

	notePortOctets(map) {
		if (!map || typeof map !== 'object')
			return;
		const now = Date.now();
		if (!this._portOctets)
			this._portOctets = {};
		if (!this._portBps)
			this._portBps = {};
		const self = this;
		Object.keys(map).forEach(function(name) {
			const row = map[name] || {};
			const bytes = (+row.rx || 0) + (+row.tx || 0);
			const prev = self._portOctets[name];
			if (prev && now > prev.t) {
				const dt = (now - prev.t) / 1000;
				const delta = bytes - prev.bytes;
				if (delta >= 0 && dt > 0.2 && dt < 10)
					self._portBps[name] = (delta * 8) / dt;
			}
			self._portOctets[name] = { t: now, bytes: bytes };
		});
	},

	fillStructure() {
		const el = this.el('structure', 'net-structure');
		if (!el || !this.snap)
			return;
		const ports = Array.isArray(this.snap.ports) ? this.snap.ports : [];
		const sig = ports.map(function(p) {
			const on = !!(p && (p.enabled === true || p.enabled === 1));
			const kind = p && (p.kind === 'lan' || p.kind === 'wan') ? p.kind : 'idle';
			return (p && p.name) + ':' + kind + ':' + (p && p.ifname) + ':' + (p && p.ipv4) + ':' + (on ? 1 : 0) + ':' + (p && p.media) + ':' + portSpeedColor(p && p.speed, on);
		}).join('|');
		if (this._portSig !== sig) {
			this._portSig = sig;
			el.innerHTML = '';
			if (!ports.length) {
				el.appendChild(E('span', {}, '暂无接口'));
			} else {
				portGroups(ports).forEach(function(g) {
					const row = E('div', { 'class': 'net-port-group-ports' });
					g.ports.forEach(function(p) {
						row.appendChild(portCard(p));
					});
					el.appendChild(E('div', { 'class': 'net-port-group net-port-group-' + g.id }, [
						E('div', { 'class': 'net-port-group-title' }, g.title),
						row
					]));
				});
			}
		}
		const rates = this._portBps || {};
		ports.forEach(function(p) {
			if (!p || !p.name)
				return;
			const card = el.querySelector('.net-port[data-port="' + p.name + '"]');
			if (!card)
				return;
			const tip = card.querySelector('.net-port-tip');
			if (tip) {
				const lines = portTipLines(p);
				tip.classList.toggle('is-empty', !lines.length);
				tip.textContent = '';
				lines.forEach(function(line) {
					tip.appendChild(E('div', {}, line));
				});
			}
			const led = card.querySelector('.net-port-led');
			if (!led)
				return;
			const ms = (p.enabled === true || p.enabled === 1) ? ledPeriodMs(rates[p.name]) : 0;
			if (led._ms === ms)
				return;
			led._ms = ms;
			if (ms) {
				led.style.animationDuration = ms + 'ms';
				led.classList.add('is-active');
			} else {
				led.style.animationDuration = '';
				led.classList.remove('is-active');
			}
		});
	},

	chartSpec(series, withLat, live) {
		const own = series && series.t && series.t.length >= 2;
		const t = own ? series.t : ((this.hist && this.hist.t) || []);
		const n = t.length >= 2 ? t.length : 2;
		const sample = function(v) {
			if (v == null || v === '' || !isFinite(Number(v)))
				return null;
			return Number(v);
		};
		const align = function(arr) {
			const src = arr || [];
			if (src.length === n)
				return src.map(sample);
			const out = [];
			const pad = n - src.length;
			for (let i = 0; i < pad; i++)
				out.push(null);
			for (let i = 0; i < src.length && out.length < n; i++)
				out.push(sample(src[i]));
			return out;
		};
		let rx = align(series.rx);
		let tx = align(series.tx);
		let lat = withLat ? align(series.lat) : [];
		let axis = t.length >= 2 ? t.slice() : [0, 1];
		const filled = rx.some(function(v) { return v != null; }) || tx.some(function(v) { return v != null; });
		if (!filled && live && ((+live.rx || 0) + (+live.tx || 0)) > 0) {
			rx = rx.map(function() { return +live.rx || 0; });
			tx = tx.map(function() { return +live.tx || 0; });
		}
		const winStart = Date.now() / 1000 - this.windowSec();
		if (axis.length >= 2 && axis[axis.length - 1] > 100000) {
			const keptT = [];
			const keptRx = [];
			const keptTx = [];
			const keptLat = [];
			for (let i = 0; i < axis.length; i++) {
				if (axis[i] < winStart)
					continue;
				keptT.push(axis[i]);
				keptRx.push(rx[i]);
				keptTx.push(tx[i]);
				if (withLat)
					keptLat.push(lat[i]);
			}
			if (keptT.length >= 2) {
				axis = keptT;
				rx = keptRx;
				tx = keptTx;
				if (withLat)
					lat = keptLat;
			}
		}
		return {
			t: axis,
			window: null,
			series: [{
				rx: rx,
				tx: tx,
				lat: lat,
				color: COL_RX,
				colorTx: COL_TX,
				label: '流量'
			}]
		};
	},

	ensureCard(grid, key, title, extra) {
		let card = grid.querySelector('[data-card="' + key + '"]');
		if (card)
			return card;
		const chart = E('div', { 'class': 'net-chart' });
		card = E('div', { 'class': 'net-card', 'data-card': key }, [
			E('div', { 'class': 'net-card-h' }, [
				E('div', { 'class': 'net-card-title' }, title),
				E('div', { 'class': 'net-card-rate' })
			]),
			E('div', { 'class': 'net-card-sub' }),
			chart
		]);
		if (extra)
			card.appendChild(extra);
		grid.appendChild(card);
		return card;
	},

	dropStale(grid, keys) {
		Array.from(grid.querySelectorAll('[data-card]')).forEach(function(card) {
			if (keys.indexOf(card.getAttribute('data-card')) < 0)
				card.parentNode.removeChild(card);
		});
	},

	paintCharts() {
		const wanGrid = this.el('wanGrid', 'net-wan-grid');
		const lanGrid = this.el('lanGrid', 'net-lan-grid');
		if (!wanGrid || !lanGrid || !this.snap)
			return;
		const wans = this.snap.wans || [];
		const lans = this.lansOf(this.snap);
		const wanKeys = [];
		if (wans.length > 1)
			wanKeys.push('wan-sum');
		wans.forEach(function(w) { wanKeys.push('wan:' + w.name); });
		const lanKeys = [];
		if (lans.length > 1)
			lanKeys.push('lan-sum');
		lans.forEach(function(l) { lanKeys.push('lan:' + l.name); });
		this.dropStale(wanGrid, wanKeys);
		this.dropStale(lanGrid, lanKeys);

		const self = this;
		if (wans.length > 1) {
			const card = this.ensureCard(wanGrid, 'wan-sum', '外网合计');
			const ifnames = wans.map(function(w) { return w._bplus || w.device || ''; }).filter(Boolean);
			const names = wans.map(function(w) { return w.name; });
			const trend = ifnames.length ? this.sumTrend(ifnames, false) : { t: [], rx: [], tx: [], lat: [] };
			const hist = sumHist(this.hist, names);
			const plotted = trend.t.length >= 2 ? this.mergeSeries((this.hist && this.hist.t) || [], hist, trend) : hist;
			let rx = 0;
			let tx = 0;
			wans.forEach(function(w) { rx += +w.down_bps || 0; tx += +w.up_bps || 0; });
			card.querySelector('.net-card-rate').textContent = '↓ ' + fmtBitrate(rx) + '   ↑ ' + fmtBitrate(tx);
			card.querySelector('.net-card-sub').textContent = wans.length + ' 条外网';
			const sumSpec = this.chartSpec(plotted, false, { rx: rx, tx: tx });
			sumSpec.marks = { rx: rx, tx: tx, label: '合计' };
			drawChart(card.querySelector('.net-chart'), sumSpec);
		}
		wans.forEach(function(w) {
			const card = self.ensureCard(wanGrid, 'wan:' + w.name, w.name, E('button', {
				'class': 'btn net-restart',
				'click': function(ev) {
						ev.preventDefault();
					if (confirm('确定重启 WAN 口 ' + w.name + '？该线路会短暂掉线。'))
						callWanRestart(w.name).catch(function() {});
				}
			}, '重启此线路'));
			card.querySelector('.net-card-title').textContent = w.name;
			card.querySelector('.net-card-rate').textContent = '↓ ' + fmtBitrate(w.down_bps) + '   ↑ ' + fmtBitrate(w.up_bps);
			const wanText = w.up === false ? '离线' : (w.health_text || '在线');
			const wanRest = [
				protoLabel(w.proto),
				w.ipv4 || '无地址',
				'延迟 ' + fmtLatency(w.latency)
			].filter(Boolean).join(' · ');
			setLineSub(card.querySelector('.net-card-sub'), wanText, lineStatusOk(w.up, w.health), wanRest);
			card.classList.toggle('net-card-down', w.up === false || w.health === 'bad');
			drawChart(card.querySelector('.net-chart'), self.chartSpec(self.seriesFor(w.name, w._bplus || w.device, false), true, {
				rx: +w.down_bps || 0,
				tx: +w.up_bps || 0
			}));
		});

		if (lans.length > 1) {
			const card = this.ensureCard(lanGrid, 'lan-sum', '内网合计');
			const lan = this.snap.lan || {};
			const ifnames = lans.map(function(l) { return l._bplus || l.device || ''; }).filter(Boolean);
			const trend = ifnames.length ? this.sumTrend(ifnames, true) : { t: [], rx: [], tx: [], lat: [] };
			const hist = histSeries(this.hist, '_lan');
			const plotted = trend.t.length >= 2 ? this.mergeSeries((this.hist && this.hist.t) || [], hist, trend) : hist;
			card.querySelector('.net-card-rate').textContent = '↓ ' + fmtBitrate(lan.down_bps) + '   ↑ ' + fmtBitrate(lan.up_bps);
			card.querySelector('.net-card-sub').textContent = lans.length + ' 段内网';
			drawChart(card.querySelector('.net-chart'), this.chartSpec(plotted, false, {
				rx: +(lan.down_bps) || 0,
				tx: +(lan.up_bps) || 0
			}));
		}
		lans.forEach(function(l) {
			const card = self.ensureCard(lanGrid, 'lan:' + l.name, l.name);
			card.querySelector('.net-card-title').textContent = l.name;
			card.querySelector('.net-card-rate').textContent = '↓ ' + fmtBitrate(l.down_bps) + '   ↑ ' + fmtBitrate(l.up_bps);
			const addr = cidrText(l);
			const lanOk = l.up !== false;
			const lanRest = [ l.device || '', addr ].filter(Boolean).join(' · ');
			setLineSub(card.querySelector('.net-card-sub'), lanOk ? '在线' : '离线', lanOk, lanRest);
			card.classList.toggle('net-card-down', l.up === false);
			drawChart(card.querySelector('.net-chart'), self.chartSpec(self.seriesFor('lan:' + l.name, l._bplus || l.device, true), false, {
				rx: +l.down_bps || 0,
				tx: +l.up_bps || 0
			}));
		});
	},

	paintTables() {
		const host = this.el('tables', 'net-lan-tables');
		if (!host || !this.snap)
			return;
		const lans = this.lansOf(this.snap);
		const clients = this.clientsOf();
		const gw = {};
		lans.forEach(function(l) { if (l.ipv4) gw[l.ipv4] = true; });
		const groups = {};
		lans.forEach(function(l) { groups[l.name] = []; });
		const stray = [];
		const self = this;
		clients.forEach(function(c) {
			if (c.ip && gw[c.ip])
			return;
			const key = self.lanKeyFor(c, lans);
			if (key && groups[key])
				groups[key].push(c);
			else
				stray.push(c);
		});
		const sections = lans.map(function(l) {
			return { id: l.name, title: l.name, hint: [l.device, cidrText(l)].filter(Boolean).join(' · '), rows: groups[l.name] || [] };
		});
		if (stray.length)
			sections.push({ id: '_other', title: '未归入网段', hint: '地址不在已配置的局域网内', rows: stray });

		const sig = sections.map(function(s) { return s.id; }).join('|');
		if (this._tableSig !== sig) {
			host.innerHTML = '';
			this._tableSig = sig;
			sections.forEach(function(s) {
				host.appendChild(E('section', { 'class': 'net-table-block', 'data-lan': s.id }, [
					E('div', { 'class': 'net-table-h' }, [
						E('h3', {}, s.title),
						E('span', { 'class': 'net-table-hint' })
					]),
					E('div', { 'class': 'net-table-scroll' }, [
						E('table', { 'class': 'table lan-client-table' }, [
							E('thead', {}, [
								E('tr', {}, ['名称', 'IP', 'MAC', '状态', '下行', '上行', '累计下行', '累计上行'].map(function(h) {
									return E('th', {}, h);
								}))
							]),
							E('tbody')
						])
					])
				]));
			});
		}
		sections.forEach(function(s) {
			const block = host.querySelector('[data-lan="' + s.id + '"]');
			if (!block)
				return;
			const rows = s.rows.slice().sort(function(a, b) {
				const on = (a.online === true) - (b.online === true);
			if (on)
				return on;
			return (b.rx + b.tx) - (a.rx + a.tx);
			});
			const online = rows.filter(function(c) { return c.online; }).length;
			block.querySelector('.net-table-hint').textContent = (s.hint ? s.hint + ' · ' : '') + '在线 ' + online + ' / ' + rows.length;
			const body = block.querySelector('tbody');
			body.innerHTML = '';
			if (!rows.length) {
				body.appendChild(E('tr', {}, [
					E('td', { 'colspan': '8', 'class': 'net-empty' }, '这一段暂无终端')
				]));
				return;
			}
			rows.forEach(function(c) {
				body.appendChild(E('tr', { 'class': c.online ? '' : 'net-row-off' }, [
					E('td', {}, c.hostname || '—'),
					E('td', {}, c.ip || '—'),
					E('td', {}, c.mac || '—'),
					E('td', {}, c.online ? '在线' : '离线'),
					E('td', {}, fmtBitrate(c.rx)),
					E('td', {}, fmtBitrate(c.tx)),
					E('td', {}, fmtBytes(c.rx_bytes)),
					E('td', {}, fmtBytes(c.tx_bytes))
				]));
			});
		});
	},

	paint() {
		this.fillHud();
		this.fillStructure();
		this.paintCharts();
	},

	refreshBandixClients() {
		if (this._bandixBusy)
			return Promise.resolve();
		this._bandixBusy = true;
		const self = this;
		const q = (TopoBandixDevList.getQuery && this._bandixDevListMounted)
			? TopoBandixDevList.getQuery() : { iface: '', period: '', status: 'online' };
		const liveOnly = this.isLiveOnlineQuery(q);
		const devPromise = liveOnly
			? Promise.resolve(null)
			: fetchAllBandixDevices('', q.period).catch(function() { return null; });
		return Promise.all([
			devPromise,
			callBandixSchedules().catch(function() { return null; })
		]).then(function(res) {
			self._bandixSchedules = bandixUnwrap(res[1], self._bandixSchedules || []);
			if (liveOnly) {
				self._bandixDevices = null;
				self.syncBandixDevListIfLive();
			} else if (Array.isArray(res[0])) {
				self._bandixDevices = self.withoutWanDevices(res[0]);
				if (self._bandixDevListMounted) {
					TopoBandixDevList.setSharedData(self._bandixDevices, self._bandixSchedules, {
						totalAll: self._bandixDevices.length
					});
				}
			}
			self.fillHud();
		}).finally(function() {
			self._bandixBusy = false;
		});
	},

	mountBandixDevList(host) {
		if (!host || this._bandixDevListMounted || this._bandixDevListMounting)
					return;
		this._bandixDevListMounting = true;
		const self = this;
		TopoBandixDevList.mount(host, {
			title: '',
			externalPoll: true,
			onRefreshRequest: function() { return self.refreshBandixClients(); }
		}).then(function() {
			self._bandixDevListMounted = true;
			self.syncBandixDevListIfLive();
			self.refreshBandixClients();
		}).catch(function(err) {
			const msg = err && err.message ? err.message : String(err);
			if (!/aborted/i.test(msg))
				host.appendChild(E('p', { 'class': 'alert-message warning' }, '终端管理加载失败：' + msg));
		}).finally(function() {
			self._bandixDevListMounting = false;
		});
	},

	startLivePoll() {
		if (this.polling)
				return;
		this.polling = true;
		const self = this;
		let fullBusy = false;
		let pulseBusy = false;
		let fullAge = 0;
		let bandixAge = 0;
		let histAge = 0;
		let ovAge = 0;
		let trendAge = 0;
		let lanTrendAge = 0;
		const tick = function() {
			if (!self.polling)
				return;
			if (!pulseBusy) {
				pulseBusy = true;
				callPulse().then(function(p) { self.applyPulse(p); }).catch(function() {}).finally(function() {
					pulseBusy = false;
				});
			}
			fullAge++;
			if (fullAge >= 15 && !fullBusy) {
				fullAge = 0;
				fullBusy = true;
				callSnapshot().then(function(snap) { self.applySnap(snap); }).catch(function() {}).finally(function() {
					fullBusy = false;
				});
			}
			bandixAge++;
			if (bandixAge >= 5) {
				bandixAge = 0;
				self.refreshBandixClients();
			}
			histAge++;
			if (histAge >= 20) {
				histAge = 0;
				self.fetchHist();
			}
			ovAge++;
			if (ovAge >= 5) {
				ovAge = 0;
				self.refreshBandixIface();
			}
			trendAge++;
			if (trendAge >= 2) {
				trendAge = 0;
				self.refreshWanTrends();
			}
			lanTrendAge++;
			if (lanTrendAge >= 4) {
				lanTrendAge = 0;
				self.refreshLanTrend();
			}
		};
		tick();
		this.refreshBandixIface();
		this._pollIv = window.setInterval(tick, 1000);
	},

	render(data) {
		this.board = data[1] || {};
		this.info = {};
		this.snap = data[0] || {};
		this.hist = data[2] || {};
		this.windowSec();
		const self = this;
		const range = E('div', { 'id': 'net-range', 'class': 'net-range' });
		WINDOWS.forEach(function(w) {
			range.appendChild(E('button', {
				'class': 'btn',
				'data-win': w.id,
				'click': function(ev) {
					ev.preventDefault();
					self.setWindow(w.id);
				}
			}, w.label));
		});
		const bandixHost = E('div', { 'id': 'topo-bandix-devlist', 'class': 'topo-bandix-devlist lan-client-table' });
		this._els = {
			hud: E('div', { 'id': 'topo-hud', 'class': 'topo-hud' }),
			structure: E('div', { 'id': 'net-structure', 'class': 'net-structure' }),
			range: range,
			wanGrid: E('div', { 'id': 'net-wan-grid', 'class': 'net-grid' }),
			lanGrid: E('div', { 'id': 'net-lan-grid', 'class': 'net-grid' })
		};
		const wrap = E('div', { 'id': 'lede-topo-pane', 'class': 'topo-wrap lede-page-panel net-board' }, [
			E('div', { 'class': 'net-structure-row' }, [
				this._els.structure
			]),
			E('div', { 'class': 'net-range-row' }, [
				E('div', { 'class': 'net-legend' }, [
					E('i', { 'class': 'net-swatch', 'style': 'background:' + COL_RX }),
					'下行',
					E('i', { 'class': 'net-swatch', 'style': 'background:' + COL_TX }),
					'上行',
					E('i', { 'class': 'net-swatch net-swatch-lat' }),
					'延迟'
				]),
				range
			]),
			E('h3', { 'class': 'net-h' }, '外网'),
			this._els.wanGrid,
			E('h3', { 'class': 'net-h' }, '内网'),
			this._els.lanGrid,
			E('h3', { 'class': 'net-h' }, '各网段客户端'),
			bandixHost
		]);
		ledeTheme.injectStyles('lede-topo-page-port-groups', [
			'#maincontent h2.topo-status-bar { display:flex; align-items:center; gap:10px; position:static; min-height:0; margin:0 0 12px; font-weight:400; }',
			'#maincontent h2.topo-status-bar .topo-hud { flex:1 1 auto; min-width:0; }',
			'#maincontent h2.topo-status-bar > .lede-clock-status { position:static; left:auto; top:auto; transform:none; margin:0 0 0 auto; text-align:right; pointer-events:none; }',
			'.lede-clock-status { white-space: nowrap; text-align: right; font-size: 18px; font-weight: 750; font-variant-numeric: tabular-nums; font-family: ui-monospace, SFMono-Regular, Consolas, monospace; color: var(--primary, #2563eb); }',
			'.topo-hud { display:flex; flex-wrap:nowrap; gap:8px; flex:1 1 auto; min-width:0; overflow-x:auto; align-items:flex-start; }',
			'#maincontent h2.topo-status-bar .topo-kpi, .topo-kpi { flex:0 0 auto; min-width:88px; min-height:54px; padding:8px 10px 7px; border-radius:8px; border:1px solid rgba(127,127,127,.35); background:transparent; color:inherit; display:flex !important; flex-direction:column !important; align-items:center; justify-content:center; text-align:center; }',
			'#maincontent h2.topo-status-bar .topo-kpi .k, .topo-kpi .k { display:block; font-size:11px; line-height:1.2; opacity:.72; color:inherit; white-space:nowrap; }',
			'#maincontent h2.topo-status-bar .topo-kpi .v, .topo-kpi .v { display:block; margin-top:3px; font-size:15px; line-height:1.2; font-weight:750; font-variant-numeric: tabular-nums; font-family: ui-monospace, SFMono-Regular, Consolas, monospace; color:inherit; opacity:1; white-space:nowrap; }',
			'.topo-kpi .v.topo-kpi-alert { color:#dc2626 !important; }',
			'.net-structure-row, .net-range-row { display:flex; align-items:center; justify-content:space-between; gap:12px; margin:0 0 12px; }',
			'.net-structure { display:flex; flex-wrap:wrap; gap:12px; align-items:stretch; font-size:13px; color:inherit; }',
			'.net-port-group { border:1px solid rgba(127,127,127,.35); border-radius:8px; padding:8px 10px 10px; }',
			'.net-port-group-title { font-size:12px; font-weight:700; line-height:1.2; opacity:.72; margin:0 0 6px; }',
			'.net-port-group-ports { display:flex; flex-wrap:wrap; gap:8px; align-items:flex-start; }',
			'.net-port { position:relative; width:68px; min-height:0; padding:0 2px; border:0; border-radius:0; text-align:center; background:transparent; display:flex; flex-direction:column; align-items:center; justify-content:flex-start; }',
			'.net-port-icon { line-height:0; }',
			'.net-port-icon svg { display:block; width:52px; height:52px; }',
			'.net-port-name { font-size:11px; font-weight:750; line-height:1.15; }',
			'.net-port-tip { display:none; position:absolute; left:50%; bottom:100%; transform:translateX(-50%); margin-bottom:6px; padding:6px 8px; border-radius:6px; background:rgba(15,23,42,.92); color:#fff; font-size:12px; line-height:1.45; white-space:nowrap; text-align:left; pointer-events:none; z-index:6; }',
			'.net-port:hover .net-port-tip:not(.is-empty) { display:block; }',
			'.net-port-led.is-active { animation-name:net-port-blink; animation-timing-function:steps(1,end); animation-iteration-count:infinite; }',
			'@keyframes net-port-blink { 0%,78% { opacity:1; } 82%,100% { opacity:.12; } }',
			'.net-structure-k { font-weight:700; }',
			'.net-st-ok { color:#16a34a; font-weight:700; }',
			'.net-st-bad { color:#dc2626; font-weight:700; }',
			'.net-range { display:flex; gap:6px; }',
			'.net-legend { display:flex; align-items:center; gap:6px; font-size:12px; opacity:.8; }',
			'.net-swatch { display:inline-block; width:14px; height:3px; border-radius:2px; margin-left:8px; }',
			'.net-swatch-lat { background:#ea580c; border:0; height:1px; }',
			'.net-h { margin:16px 0 8px; font-size:15px; }',
			'.net-grid { display:grid; grid-template-columns:repeat(auto-fit, minmax(420px, 1fr)); gap:12px; }',
			'.net-card { padding:10px 12px 6px; border:1px solid rgba(127,127,127,.35); border-radius:8px; background:transparent; color:inherit; }',
			'.net-card-down { opacity:1; }',
			'.net-card-h { display:flex; justify-content:space-between; gap:8px; align-items:baseline; }',
			'.net-card-title, .net-card-rate, .net-card-sub, .net-h, .lan-client-table { color:inherit; }',
			'.net-card-title { font-weight:700; }',
			'.net-card-rate, .net-card-sub { font-variant-numeric: tabular-nums; font-size:13px; }',
			'.net-card-sub { opacity:1; margin:2px 0 4px; }',
			'.net-card-meta { opacity:.75; }',
			'.net-restart { margin-top:4px; }',
			'.ratechart-wrap { position:relative; }',
			'.ratechart-tip { position:absolute; z-index:4; display:none; white-space:pre; font-size:12px; line-height:1.45; padding:6px 8px; border-radius:6px; background:rgba(15,23,42,.92); color:#fff; pointer-events:none; }',
			'.net-table-block { margin:0 0 14px; }',
			'.net-table-h { display:flex; gap:12px; align-items:baseline; }',
			'.net-table-h h3 { margin:0; font-size:14px; }',
			'.net-table-hint { font-size:12px; opacity:.7; }',
			'.net-table-scroll { max-height:360px; overflow:auto; border:1px solid rgba(0,0,0,.08); border-radius:8px; }',
			'.lan-client-table { width:100%; margin:0; }',
			'.lan-client-table td, .lan-client-table th { white-space:nowrap; font-variant-numeric: tabular-nums; }',
			'.net-row-off { opacity:.5; }',
			'.net-empty { text-align:center; opacity:.65; }',
			'.topo-wrap { width:100%; }'
		].join('\n'), [
			'.lede-clock-status { color: var(--primary, #60a5fa); }',
			'.topo-kpi, .net-card, .net-table-scroll, .net-port, .net-port-group { border-color: rgba(255,255,255,.16); }'
		].join('\n'));
		this.noteClock(this.snap.sys || {});
		this.startLiveClock();
		this.markWindow();
		this.paint();
		this.mountBandixDevList(bandixHost);
		this.startLivePoll();
		return ledeTheme.wrapCbiMap(ledeTheme.wrapSection([wrap], 'topo-page'), 'topo-page');
	},

	handleRemove() {
		this.polling = false;
		if (this._pollIv) {
			window.clearInterval(this._pollIv);
			this._pollIv = null;
		}
		if (this._clkIv) {
			window.clearInterval(this._clkIv);
			this._clkIv = null;
		}
		TopoBandixDevList.unmount();
		this._bandixDevListMounted = false;
		this._hudCells = null;
	}
});
