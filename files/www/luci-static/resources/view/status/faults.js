'use strict';
'require view';
'require rpc';
'require ui';

var callScan = rpc.declare({
	object: 'lede-faults',
	method: 'scan',
	expect: {}
});

var callProbe = rpc.declare({
	object: 'lede-faults',
	method: 'probe',
	params: [ 'url' ],
	expect: {}
});

var LEVEL_LABEL = {
	ok: '正常',
	warn: '警告',
	error: '故障'
};

var LEVEL_COLOR = {
	ok: '#2e7d32',
	warn: '#ed6c02',
	error: '#d32f2f'
};

function renderBadge(level) {
	var lvl = LEVEL_LABEL[level] ? level : 'ok';
	return E('span', {
		style: 'display:inline-block;padding:2px 8px;border-radius:4px;font-size:12px;font-weight:600;color:#fff;background:' + LEVEL_COLOR[lvl]
	}, LEVEL_LABEL[lvl]);
}

function renderGroup(title, items) {
	var rows = (items || []).map(function(it) {
		return E('tr', { 'class': 'tr' }, [
			E('td', { 'class': 'td', style: 'width:72px;' }, renderBadge(it.level)),
			E('td', { 'class': 'td', style: 'font-weight:600;' }, it.title || ''),
			E('td', { 'class': 'td' }, it.detail || ''),
			E('td', { 'class': 'td', style: 'opacity:.85;' }, it.suggestion || '-')
		]);
	});
	return E('div', { 'class': 'cbi-section' }, [
		E('h3', {}, title),
		E('table', { 'class': 'table' }, [
			E('tr', { 'class': 'tr table-titles' }, [
				E('th', { 'class': 'th' }, '状态'),
				E('th', { 'class': 'th' }, '检测项'),
				E('th', { 'class': 'th' }, '详情'),
				E('th', { 'class': 'th' }, '排查建议')
			])
		].concat(rows))
	]);
}

return view.extend({
	load: function() {
		return callScan().catch(function() { return {}; });
	},

	render: function(data) {
		var container = E('div', { id: 'lede-faults-results' }, [
			renderGroup('1. 硬件故障', data.hardware),
			renderGroup('2. 软件故障', data.software),
			renderGroup('3. 外网故障', data.wan),
			renderGroup('4. 内网故障', data.lan)
		]);

		var urlInput = E('input', {
			type: 'text',
			'class': 'cbi-input-text',
			placeholder: '输入慢的网址，例如 https://www.baidu.com',
			style: 'min-width:300px;margin-right:8px;'
		});

		var probeResult = E('div', { style: 'margin-top:10px;' });

		var probeBtn = E('button', {
			'class': 'cbi-button cbi-button-apply',
			click: ui.createHandlerFn(this, function() {
				var u = (urlInput.value || '').trim();
				if (!u) {
					ui.addNotification(null, E('p', '请输入要诊断的网址'));
					return;
				}
				probeResult.textContent = '正在诊断...';
				return callProbe(u).then(function(res) {
					while (probeResult.firstChild)
						probeResult.removeChild(probeResult.firstChild);
					if (!res || !res.ok) {
						probeResult.appendChild(E('div', { style: 'color:#d32f2f;' }, (res && res.error) || '诊断失败'));
						return;
					}
					probeResult.appendChild(E('div', { 'class': 'cbi-value' }, [
						renderBadge(res.level),
						E('span', { style: 'margin-left:8px;font-weight:600;' }, res.reason || ''),
						E('div', { style: 'margin-top:6px;font-size:13px;opacity:.9;' },
							'HTTP ' + res.http_code +
							' | DNS: ' + res.dns_ms + 'ms' +
							' | TCP: ' + res.tcp_ms + 'ms' +
							' | TLS: ' + res.tls_ms + 'ms' +
							' | 首字节(TTFB): ' + res.ttfb_ms + 'ms' +
							' | 总耗时: ' + res.total_ms + 'ms')
					]));
				});
			})
		}, '开始诊断');

		var refreshBtn = E('button', {
			'class': 'cbi-button cbi-button-action',
			click: ui.createHandlerFn(this, function() {
				return callScan().then(function(fresh) {
					while (container.firstChild)
						container.removeChild(container.firstChild);
					container.appendChild(renderGroup('1. 硬件故障', fresh.hardware));
					container.appendChild(renderGroup('2. 软件故障', fresh.software));
					container.appendChild(renderGroup('3. 外网故障', fresh.wan));
					container.appendChild(renderGroup('4. 内网故障', fresh.lan));
				});
			})
		}, '重新检测');

		return E('div', { 'class': 'cbi-map' }, [
			E('h2', {}, '故障检测'),
			E('div', { 'class': 'cbi-map-descr' }, '直观展示硬件、软件、外网与内网故障原因，并支持单网址分段耗时诊断。'),
			E('div', { 'class': 'cbi-section' }, [
				E('h3', {}, '指定网址慢速诊断'),
				E('div', {}, [ urlInput, probeBtn, E('span', { style: 'margin-left:12px;' }, refreshBtn) ]),
				probeResult
			]),
			container
		]);
	},

	handleSaveApply: null,
	handleSave: null,
	handleReset: null
});
