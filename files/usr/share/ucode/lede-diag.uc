'use strict';

import { readfile, writefile, lsdir, popen, stat } from 'fs';
import { cursor } from 'uci';
import { trim, now_fmt } from '/usr/share/ucode/lede-metrics.uc';
import { shutdown_mark_path, logread_cmd } from '/usr/share/ucode/lede-log.uc';

function join_sp(arr) {
	let s = '';
	for (let i = 0; i < length(arr); i++) {
		if (i > 0)
			s += '；';
		s += arr[i];
	}
	return s;
}

function cmd_out(cmd, maxb) {
	let p = popen(cmd, 'r');
	if (!p)
		return '';
	let t = replace(p.read('all') || '', /\r/g, '');
	p.close();
	maxb = +maxb;
	if (maxb > 0 && length(t) > maxb)
		t = substr(t, length(t) - maxb);
	return t;
}

function is_boot_noise(line) {
	if (match(line, /ACPI: LAPIC_NMI/))
		return true;
	if (match(line, /VF BAR .*failed to assign/))
		return true;
	if (match(line, /failed to assign/))
		return true;
	if (match(line, /rdinit=\/init failed/))
		return true;
	if (match(line, /ignoring$/))
		return true;
	if (match(line, /Known but unused|PCI: Using CONFIG|ENERGY_PERF_BIAS/))
		return true;
	/* GPT bios_grub (sda128): block/fs probe tries F2FS/exFAT/NTFS — not disk failure. */
	if (match(line, /\(sda128\)|bios_grub|partition 128/i))
		return true;
	if (match(line, /F2FS-fs.*Magic Mismatch|exFAT-fs.*invalid boot record|exFAT-fs.*failed to read boot sector|exFAT-fs.*failed to recognize|ntfs3\(sda/))
		return true;
	return false;
}

function is_serious_kmsg(line) {
	if (is_boot_noise(line))
		return false;
	return match(line, /Kernel panic|Oops:|BUG: |general protection fault|Machine Check|mce:|Hardware Error|I\/O error|EXT4-fs error|XFS \(.*\): error|Remounting filesystem read-only|Out of memory|oom-kill|hung_task|Blocked for more than|Watchdog detected|soft lockup|hard LOCKUP|thermal trip|critical temperature|AER:.*Uncorrected|NVMe.*timeout|unrecovered read error|ata[0-9].*FAILED/i) ? true : false;
}

function strip_kstamp(line) {
	return trim(replace(line, /^\[[\s0-9.]+\]\s*/, ''));
}

function kmsg_stamp(line) {
	let m = match(line, /^\[\s*([0-9]+[.][0-9]+)\]/);
	return m ? +m[1] : -1;
}

function mem_kb_text(kb) {
	kb = +kb;
	if (!(kb > 0))
		return '';
	if (kb >= 1048576)
		return sprintf('%.2f GB', kb / 1048576.0);
	if (kb >= 1024)
		return sprintf('%d MB', int((kb + 512) / 1024));
	return sprintf('%d KB', int(kb));
}

function oom_info(body) {
	let info = null;
	let m = match(body, /^(\S+) invoked oom-killer/);
	if (m) {
		info = { kind: 'invoke', invoker: m[1] };
		if (match(body, /order=0/))
			info.page = true;
		return info;
	}
	m = match(body, /oom-kill:.*task=([^,]+),pid=([0-9]+)/);
	if (m)
		return { kind: 'pick', name: m[1], pid: m[2] };
	m = match(body, /Out of memory: Killed process ([0-9]+) \(([^)]+)\)/);
	if (!m)
		m = match(body, /Out of memory: Kill process ([0-9]+) \(([^)]+)\)/);
	if (!m)
		return null;
	info = { kind: 'kill', pid: m[1], name: m[2] };
	m = match(body, /anon-rss:([0-9]+)kB/);
	if (m)
		info.rss = m[1];
	m = match(body, /file-rss:([0-9]+)kB/);
	if (m)
		info.file = m[1];
	return info;
}

function page_kb() {
	let p = popen('getconf PAGESIZE 2>/dev/null', 'r');
	let n = 4096;
	if (p) {
		let s = trim(p.read('all') || '');
		p.close();
		if (match(s, /^[0-9]+$/))
			n = +s;
	}
	let kb = int(n / 1024);
	return kb > 0 ? kb : 4;
}

function mem_numbers() {
	let total = 0, avail = 0;
	for (let line in split(readfile('/proc/meminfo') || '', '\n')) {
		let m = match(line, /^MemTotal:\s+([0-9]+)/);
		if (m)
			total = +m[1];
		m = match(line, /^MemAvailable:\s+([0-9]+)/);
		if (m)
			avail = +m[1];
	}
	let used = total > avail ? total - avail : 0;
	return { total, used };
}

function rank_merge(rows) {
	let by = {};
	let names = [];
	for (let r in rows) {
		if (!r || !r.name || r.name == '')
			continue;
		if (by[r.name] == null) {
			by[r.name] = 0;
			push(names, r.name);
		}
		by[r.name] += +r.kb || 0;
	}
	let out = [];
	for (let name in names)
		push(out, { name, kb: by[name] });
	return out;
}

function rank_top(rows, limit) {
	rows = rank_merge(rows);
	let out = [];
	for (let n = 0; n < limit; n++) {
		let best = -1, bi = -1;
		for (let i = 0; i < length(rows); i++) {
			if (rows[i] == null)
				continue;
			if (rows[i].kb > best) {
				best = rows[i].kb;
				bi = i;
			}
		}
		if (bi < 0 || best <= 0)
			break;
		push(out, rows[bi]);
		rows[bi] = null;
	}
	return out;
}

function rank_text(rows) {
	let top = rank_top(rows, 6);
	if (length(top) == 0)
		return '';
	let s = '占用从高到低：';
	for (let i = 0; i < length(top); i++) {
		if (i > 0)
			s += '、';
		s += sprintf('%s %s', top[i].name, mem_kb_text(top[i].kb));
	}
	return s;
}

function mem_rank_now() {
	let rows = [];
	let dirs = lsdir('/proc') || [];
	for (let d in dirs) {
		if (!match(d, /^[0-9]+$/))
			continue;
		let st = readfile('/proc/' + d + '/status') || '';
		let name = '';
		let rss = 0;
		for (let line in split(st, '\n')) {
			let m = match(line, /^Name:\s+(\S+)/);
			if (m)
				name = m[1];
			m = match(line, /^VmRSS:\s+([0-9]+)/);
			if (m)
				rss = +m[1];
		}
		if (name != '' && rss > 0)
			push(rows, { name, kb: rss });
	}
	return rows;
}

function oom_rank_dump() {
	let text = cmd_out('dmesg 2>/dev/null', 160000);
	let lines = split(text, '\n');
	let start = -1;
	for (let i = 0; i < length(lines); i++) {
		if (index(lines[i], 'invoked oom-killer') >= 0)
			start = i;
	}
	if (start < 0)
		return [];
	let kb = page_kb();
	let rows = [];
	for (let i = start + 1; i < length(lines); i++) {
		let body = strip_kstamp(lines[i]);
		if (match(body, /invoked oom-killer|Out of memory:/))
			break;
		let m = match(body, /^\[\s*[0-9]+\]\s+[0-9]+\s+[0-9]+\s+[0-9]+\s+([0-9]+)\s+.*\s(\S+)\s*$/);
		if (!m)
			continue;
		push(rows, { name: m[2], kb: (+m[1]) * kb });
	}
	return rows;
}

export function mem_situation(exhausted, killed_name, killed_kb) {
	let n = mem_numbers();
	let used = exhausted ? n.total : n.used;
	let detail = sprintf('物理内存：%s，实际使用：%s',
		n.total > 0 ? mem_kb_text(n.total) : '未知',
		used > 0 ? mem_kb_text(used) : '未知');
	if (exhausted)
		detail += '（当时已用尽）';
	let rows = exhausted ? oom_rank_dump() : [];
	if (length(rows) == 0)
		rows = mem_rank_now();
	if (exhausted && killed_name && killed_name != '' && +killed_kb > 0) {
		let found = false;
		for (let r in rows) {
			if (r.name == killed_name)
				found = true;
		}
		if (!found)
			push(rows, { name: killed_name, kb: +killed_kb });
	}
	let rank = rank_text(rows);
	if (rank != '')
		detail += '，' + rank;
	detail += '。';
	return detail;
}

function oom_detail(oom) {
	return mem_situation(true, oom.name || '', oom.rss || 0);
}

function oom_merge(oom, info) {
	if (!oom)
		oom = {};
	if (info.invoker)
		oom.invoker = info.invoker;
	if (info.page)
		oom.page = true;
	if (info.name) {
		oom.name = info.name;
		oom.pid = info.pid;
	}
	if (info.rss)
		oom.rss = info.rss;
	if (info.file)
		oom.file = info.file;
	return oom;
}

export function format_kmsg(line) {
	let raw = trim(line);
	let body = strip_kstamp(raw);
	let m;

	m = match(body, /^traps:\s+(\S+)\[(\d+)\]\s+general protection fault/);
	if (m) {
		let name = m[1];
		let libm = match(body, / in ([A-Za-z0-9._+-]+\.so)/);
		if (!libm)
			libm = match(body, / in ([A-Za-z0-9._+-]+)/);
		let lib = libm ? libm[1] : '';
		let logish = match(name, /^(logread|logd|syslogd|klogd)$/) ? true : false;
		let libtxt = lib != '' ? sprintf('，出错位置在 %s', lib) : '';
		return {
			title: logish ? '读日志进程崩溃' : '用户进程崩溃',
			level: '中等',
			cat: '内核',
			detail: sprintf('程序 %s 触发内存保护错误后退出%s。这是该程序自己出错，不是整机死机，转发和拨号一般不受影响。', name, libtxt),
			raw
		};
	}

	m = match(body, /(\S+)\[(\d+)\]:\s+segfault at/);
	if (!m)
		m = match(body, /^(\S+)\[(\d+)\]\s+segfault/);
	if (m)
		return {
			title: '用户进程崩溃',
			level: '中等',
			cat: '内核',
			detail: sprintf('程序 %s 自己出错后退出。一般不影响整机。', m[1]),
			raw
		};

	if (match(body, /Kernel panic/i))
		return { title: '内核崩溃', level: '严重', cat: '内核', detail: '内核停止运行，设备随后会重启。', raw };
	if (match(body, /Oops:/))
		return { title: '内核出错', level: '严重', cat: '内核', detail: '内核执行出错，设备可能不稳定。', raw };
	if (match(body, /BUG: /))
		return { title: '内核出错', level: '严重', cat: '内核', detail: '内核发现内部错误。', raw };
	if (match(body, /soft lockup|hard LOCKUP|hung_task|Blocked for more than|Watchdog detected/i))
		return { title: '内核卡住', level: '严重', cat: '内核', detail: '有任务长时间没有响应。', raw };
	if (match(body, /Machine Check|mce:|Hardware Error|AER:.*Uncorrected/i))
		return { title: '硬件报错', level: '严重', cat: '硬件', detail: '硬件报告了错误，需要检查内存、处理器或扩展卡。', raw };
	if (match(body, /thermal trip|critical temperature/i))
		return { title: '温度保护', level: '严重', cat: '硬件', detail: '温度达到保护阈值，设备可能降频或关机。', raw };

	let oom = oom_info(body);
	if (oom)
		return {
			title: '内存耗尽',
			level: '中等',
			cat: '内核',
			detail: oom_detail(oom),
			raw
		};
	if (match(body, /oom-kill|Out of memory/i))
		return { title: '内存耗尽', level: '中等', cat: '内核', detail: mem_situation(true, '', 0), raw };

	if (match(body, /nf_conntrack: table full/i))
		return { title: '连接跟踪表满', level: '中等', cat: '内核', detail: '同时连接太多，可能影响转发。', raw };

	if (match(body, /I\/O error|EXT4-fs error|XFS \(.*\): error|unrecovered read error|Buffer I\/O error|Remounting filesystem read-only/i))
		return { title: '磁盘读写出错', level: '严重', cat: '硬件', detail: '磁盘读写失败，文件系统可能已变成只读。', raw };
	if (match(body, /ata[0-9].*FAILED|NVMe.*timeout/i))
		return { title: '磁盘控制器异常', level: '严重', cat: '硬件', detail: '磁盘控制器超时或报告失败。', raw };

	if (match(body, /F2FS-fs.*Magic Mismatch|Unknown parameter 'discard'/))
		return {
			title: '挂载探测提示',
			level: '一般',
			cat: '内核',
			detail: 'block 挂载时尝试识别文件系统产生的提示；/data 已是 ext4 时可忽略，不是磁盘损坏。',
			raw
		};
	if (match(body, /\(sda128\)|bios_grub/i))
		return {
			title: 'BIOS 引导分区探测',
			level: '一般',
			cat: '内核',
			detail: 'sda128 是 GPT 的 BIOS 引导区（约 239KB），不是数据盘。系统自动尝试识别文件系统时会报 F2FS/exFAT/NTFS 失败，可忽略，不是磁盘损坏。',
			raw
		};
	if (match(body, /exFAT-fs|ntfs3\(|failed to recognize|Primary boot signature is not NTFS|try to read out of volume/))
		return { title: '磁盘分区无法识别', level: '一般', cat: '内核', detail: '这块分区不是当前系统能识别的文件系统，不是整机崩溃。', raw };
	if (m)
		return { title: 'USB 设备拔出', level: '一般', cat: '内核', detail: '有 USB 设备被拔出。', raw };
	if (match(body, /new (high-speed|SuperSpeed|full-speed) USB|USB device found/i))
		return { title: 'USB 设备接入', level: '一般', cat: '内核', detail: '有 USB 设备接入。', raw };

	m = match(body, /([A-Za-z0-9_]+): link (is )?(up|down)/i);
	if (m)
		return {
			title: m[3] == 'up' || m[3] == 'Up' ? '网线连通' : '网线断开',
			level: '一般',
			cat: '网络',
			detail: sprintf('网卡 %s 链路 %s。', m[1], (m[3] == 'up' || m[3] == 'Up') ? '恢复' : '断开'),
			raw
		};

	let short = body;
	if (length(short) > 180)
		short = substr(short, 0, 180) + '…';
	return { title: '内核', level: '一般', cat: '内核', detail: short, raw };
}

function hits_from(text, maxn) {
	let out = [];
	for (let line in split(text, '\n')) {
		line = trim(line);
		if (line == '')
			continue;
		if (!is_serious_kmsg(line))
			continue;
		let f = format_kmsg(line);
		let bit = f.detail;
		if (length(bit) > 240)
			bit = substr(bit, 0, 240) + '…';
		push(out, bit);
		if (length(out) >= maxn)
			break;
	}
	return out;
}

export function mem_cause() {
	return mem_situation(false, '', 0);
}

export function disk_cause(path) {
	path = path || '/overlay';
	let p = popen(sprintf("du -d1 -k '%s' 2>/dev/null | sort -n", replace(path, /'/g, '')), 'r');
	if (!p)
		return '';
	let text = p.read('all') || '';
	p.close();
	let rows = [];
	for (let line in split(text, '\n')) {
		let m = match(trim(line), /^([0-9]+)[ \t]+(.*)$/);
		if (!m)
			continue;
		push(rows, { kb: +m[1], p: m[2] });
	}
	let n = length(rows);
	if (n < 1)
		return '';
	let bits = [];
	let i = n - 1;
	let shown = 0;
	while (i >= 0 && shown < 4) {
		if (rows[i].p != path)
			push(bits, sprintf('%s %dMB', rows[i].p, int(rows[i].kb / 1024)));
		shown++;
		i--;
	}
	if (length(bits) == 0)
		return '';
	return '目录占用：' + join_sp(bits);
}

export function temp_cause() {
	let bits = [];
	let zones = lsdir('/sys/class/thermal') || [];
	for (let z in zones) {
		if (!match(z, /^thermal_zone/))
			continue;
		let t = +trim(readfile('/sys/class/thermal/' + z + '/temp') || '0');
		if (t > 200)
			t = int(t / 1000);
		if (t < 1)
			continue;
		let ty = trim(readfile('/sys/class/thermal/' + z + '/type') || z);
		push(bits, sprintf('%s %d℃', ty, t));
	}
	let hw = lsdir('/sys/class/hwmon') || [];
	for (let h in hw) {
		let dir = '/sys/class/hwmon/' + h;
		let name = trim(readfile(dir + '/name') || h);
		let files = lsdir(dir) || [];
		for (let f in files) {
			if (!match(f, /^temp[0-9]+_input$/))
				continue;
			let t = +trim(readfile(dir + '/' + f) || '0');
			if (t > 200)
				t = int(t / 1000);
			if (t >= 1)
				push(bits, sprintf('%s %d℃', name, t));
		}
	}
	if (length(bits) == 0)
		return '无可用温度传感器';
	return '传感器：' + join_sp(bits);
}

export function wan_cause(iface) {
	let bits = [];
	let ctx = cursor();
	try { ctx.load('network'); } catch (e) {}
	let dev = ctx.get('network', iface, 'device') || ctx.get('network', iface, 'ifname') || '';
	if (dev == '' || dev == '@' + iface) {
		let p = popen(sprintf("ubus call network.interface.%s status 2>/dev/null", iface), 'r');
		let js = p ? (p.read('all') || '') : '';
		if (p)
			p.close();
		let m = match(js, /"l3_device":\s*"([^"]+)"/);
		if (m)
			dev = m[1];
		m = match(js, /"device":\s*"([^"]+)"/);
		if ((dev == '' || dev == null) && m)
			dev = m[1];
		if (match(js, /"up":\s*false/))
			push(bits, '这条线路没有连上');
		else if (match(js, /"up":\s*true/))
			push(bits, '这条线路显示已连接');
	}
	if (dev != '') {
		let car = trim(readfile('/sys/class/net/' + dev + '/carrier') || '');
		let op = trim(readfile('/sys/class/net/' + dev + '/operstate') || '');
		if (car == '0')
			push(bits, sprintf('网卡 %s 没有检测到网线，可能是网线或光猫断开', dev));
		else if (car == '1' && (op == 'up' || op == 'unknown' || op == ''))
			push(bits, sprintf('网卡 %s 网线已接通，外网不通多半是拨号、认证或对端故障', dev));
		else if (car == '1')
			push(bits, sprintf('网卡 %s 网线已接通，但网口状态异常', dev));
		else if (op == 'down')
			push(bits, sprintf('网卡 %s 网口已断开', dev));
	}
	let log = cmd_out(logread_cmd('-l 80'), 20000);
	let auth = false, hang = false, track = false;
	for (let line in split(log, '\n')) {
		if (iface != '' && index(line, iface) < 0 && index(line, 'pppd') < 0 && index(line, 'pppoe') < 0 && index(line, 'mwan3') < 0)
			continue;
		if (match(line, /auth.*fail|CHAP|PAP|Unable to authenticate/i))
			auth = true;
		if (match(line, /Timeout|terminated|hangup|LCP|not connected/i))
			hang = true;
		if (match(line, /lost tracking|tracking is down|offline/i))
			track = true;
	}
	if (auth)
		push(bits, '拨号认证失败');
	else if (hang)
		push(bits, '拨号连接中断或超时');
	if (track)
		push(bits, '外网探测失败');
	if (length(bits) == 0)
		return '没有定位到更具体的原因。';
	return join_sp(bits) + '。';
}

const LOGREAD_CRASH_TS = '/tmp/lede-logread-crash-alert.ts';

export function kernel_new_faults() {
	let text = cmd_out('dmesg 2>/dev/null', 80000);
	let lines = split(text, '\n');
	let newest = -1;
	for (let line in lines) {
		let ts = kmsg_stamp(line);
		if (ts > newest)
			newest = ts;
	}
	if (newest < 0)
		return null;
	let saved = trim(readfile('/tmp/lede-kmsg.cursor') || '');
	let last = match(saved, /^[0-9]+([.][0-9]+)?$/) ? +saved : -1;
	writefile('/tmp/lede-kmsg.cursor', sprintf('%.6f\n', newest));
	/* Migrate the old length:byte cursor and baseline after a reboot. */
	if (last < 0 || newest < last)
		return null;
	let bits = [];
	let worst = '中等';
	let title = '';
	let titles = {};
	let ntitle = 0;
	let oom = null;
	for (let line in lines) {
		line = trim(line);
		if (line == '' || kmsg_stamp(line) <= last || !is_serious_kmsg(line))
			continue;
		let info = oom_info(strip_kstamp(line));
		if (info) {
			oom = oom_merge(oom, info);
			continue;
		}
		if (oom) {
			let ot = '内存耗尽';
			if (titles[ot] == null) {
				titles[ot] = true;
				ntitle++;
				if (title == '')
					title = ot;
			}
			push(bits, oom_detail(oom));
			oom = null;
			if (length(bits) >= 6)
				break;
		}
		let f = format_kmsg(line);
		if (f.level == '严重')
			worst = '严重';
		if (titles[f.title] == null) {
			titles[f.title] = true;
			ntitle++;
			if (title == '')
				title = f.title;
		}
		push(bits, f.title == '内核' ? '系统出现内核异常。' : f.detail);
		if (length(bits) >= 6)
			break;
	}
	if (oom && length(bits) < 6) {
		let ot = '内存耗尽';
		if (titles[ot] == null) {
			titles[ot] = true;
			ntitle++;
			if (title == '')
				title = ot;
		}
		push(bits, oom_detail(oom));
	}
	if (length(bits) == 0)
		return null;
	if (title == '读日志进程崩溃' || match(title, /logread/i)) {
		let last = +(trim(readfile(LOGREAD_CRASH_TS) || '0'));
		if (last > 0 && time() - last < 3600)
			return null;
		writefile(LOGREAD_CRASH_TS, sprintf('%d\n', time()));
	}
	if (ntitle != 1)
		title = '内核异常';
	return {
		level: worst,
		title,
		detail: join_sp(bits)
	};
}

export function pstore_bits() {
	let dir = '/sys/fs/pstore';
	let names = lsdir(dir) || [];
	let bits = [];
	for (let n in names) {
		if (n == '.' || n == '..')
			continue;
		let body = trim(readfile(dir + '/' + n) || '');
		if (body == '')
			continue;
		if (length(body) > 400)
			body = substr(body, 0, 400) + '…';
		body = replace(body, /\n/g, ' / ');
		push(bits, n + '：' + body);
		if (length(bits) >= 2)
			break;
	}
	return join_sp(bits);
}

export function reboot_report() {
	let mark = readfile(shutdown_mark_path()) || '';
	let reason = '';
	let mark_time = '';
	for (let line in split(mark, '\n')) {
		let m = match(line, /^reason=(.*)$/);
		if (m)
			reason = trim(m[1]);
		m = match(line, /^time=(.*)$/);
		if (m)
			mark_time = trim(m[1]);
	}
	let kmsg = cmd_out('dmesg 2>/dev/null', 60000);
	let pstore = pstore_bits();
	let kfaults = hits_from(kmsg, 8);
	let kind = '';
	let title = '设备重启';
	let detail = '';
	let blob = join_sp(kfaults) + ' ' + pstore;
	let op = '';
	for (let line in split(mark, '\n')) {
		let m = match(line, /^operator=(.*)$/);
		if (m)
			op = trim(m[1]);
	}

	if (match(reason, /^user-/) || (mark != '' && reason != '')) {
		kind = 'user';
		title = match(reason, /^user-/) ? '用户主动重启' : '有序重启';
		detail = '有正常关机记录，属于主动重启或关机流程走完。';
		if (op != '')
			detail += '操作端：' + op + '。';
		if (mark_time != '')
			detail += '关机时间 ' + mark_time + '。';
	} else if (pstore != '' || match(blob, /Kernel panic|Oops:|BUG: |soft lockup|hard LOCKUP|hung_task|Watchdog detected/i)) {
		if (match(blob, /Machine Check|mce:|Hardware Error|I\/O error|thermal trip|AER:.*Uncorrected|unrecovered read error/i)) {
			kind = 'hardware';
			title = '硬件故障重启';
			detail = '重启前出现硬件错误，随后设备复位。';
		} else {
			kind = 'software';
			title = '软件故障重启';
			detail = '重启前系统卡住或内核出错，随后设备复位。';
		}
	} else {
		kind = 'power';
		title = '疑似断电重启';
		detail = '没有正常关机记录，更像停电、拔电或直接断电。';
	}

	let up = split(trim(readfile('/proc/uptime') || '0'), '.')[0];
	detail += sprintf('本次已运行 %s 秒。', up);
	return { kind, title, detail, level: (kind == 'user') ? '一般' : '严重' };
}

export function dhcp_cause(pool) {
	return sprintf('地址池 %s：总数 %d，已用 %d。租约已经占满，需要加大地址池，或清掉不用的租约。',
		pool.name, pool.limit, pool.used);
}
