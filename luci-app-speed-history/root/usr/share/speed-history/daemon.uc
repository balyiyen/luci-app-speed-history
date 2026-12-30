// SPDX-License-Identifier: MIT
// Speed History - collector daemon
//
// Every second:
//   - WAN total download/upload comes from /proc/net/dev (works with SQM and
//     even when flow offloading is on, because it reads the interface counter).
//   - Per-LAN-device bytes come from nftables dynamic sets with per-element
//     counters. Only forwarded IPv4 traffic between the LAN bridge and the WAN
//     interface is counted, so LAN-to-LAN and router-originated traffic do not
//     pollute the device list.
//
// History is kept as YYYY-MM-DD.json files with hourly peak throughput
// (bytes/second) and per-device daily peaks (bytes/second). The storage
// location is selectable:
//   ram   - /tmp/speed-history/data/days (default, temporary, written every 60 s)
//   flash - /etc/speed-history/days (internal NAND, written every 30 min)
//   usb   - <external mount>/speed-history/days (default every 10 min,
//           configurable; falls back to RAM when no USB storage is mounted)

import { access, stat, mkdir, writefile, readfile, rename, unlink, lsdir, popen } from 'fs';
import { cursor } from 'uci';

let TABLE = 'speed_history';
let STATE_DIR = '/etc/speed-history';
let FLASH_DAYS_DIR = STATE_DIR + '/days';
let RUN_DIR = '/tmp/speed-history';
let RAM_DAYS_DIR = RUN_DIR + '/data/days';
let STOP_FLAG = RUN_DIR + '/stop';
let HEARTBEAT = RUN_DIR + '/heartbeat';
let STORAGE_STATUS = RUN_DIR + '/storage.json';
let NFT_SCRIPT = RUN_DIR + '/setup.nft';
let HOST_REFRESH_SEC = 30;
let HEARTBEAT_SEC = 2;
let STORAGE_CHECK_SEC = 30;
let RAM_FLUSH_SEC = 60;
let FLASH_FLUSH_SEC = 1800;
let AUTO_UPDATE_DELAY = 90;
let AUTO_UPDATE_INTERVAL = 86400;
let AUTO_UPDATE_RETRY = 21600;

let cfg = {
	interface: '',
	lan_interface: 'br-lan',
	line_speed: 0,
	sample_ms: 1000,
	storage: 'ram',
	usb_flush_seconds: 600,
	retention_days: 30,
	auto_update: true
};

let storage = null;
let wan = '';
let lan = 'br-lan';
let table_key = '';
let day = null;
let dirty = false;
let last_flush = 0;
let last_hb = -100;
let last_hosts = 0;
let last_storage_check = 0;
let hosts = { ip2mac: {}, mac2name: {} };
let hosts_loaded = false;
let last_wan = null;
let last_wan_mono = null;
let last_nft_mono = null;
let prev_up = {};
let prev_down = {};
let last_poll_ok = false;
let last_iface_check = 0;
let last_setup_try = -100;
let last_setup_log = -100;
let wan_since = null;
let last_auto_spawn = null;

function run(cmd) {
	let p = popen(cmd, 'r');
	if (!p)
		return { out: '', rc: -1 };
	let out = p.read('all');
	let rc = p.close();
	return { out: out || '', rc: rc };
}

function auto_update_stamp() {
	let raw = readfile(RUN_DIR + '/auto-update.ok');
	if (raw == null)
		return 0;
	let m = match(trim(raw), /^([0-9]+)$/);
	if (!m)
		return 0;
	return int(m[1]);
}

function spawn_auto_update() {
	run('ucode /usr/share/speed-history/auto-update.uc >' + RUN_DIR + '/auto-update.log 2>&1 </dev/null &');
}

function mono_now() {
	// Monotonic clock with sub-second precision. clock() alone uses integer
	// arithmetic in ucode, which truncated the interval to whole seconds and
	// inflated peak rates whenever a loop took slightly longer than 1 s.
	let c = clock(true);
	return c[0] + c[1] * 1e-9;
}

function date_of(lt) {
	return sprintf('%04d-%02d-%02d', lt.year, lt.mon, lt.mday);
}

function time_of(lt) {
	return sprintf('%02d:%02d:%02d', lt.hour, lt.min, lt.sec);
}

function valid_ifname(name) {
	return name != null && match(name, /^[A-Za-z0-9_.-]+$/) != null;
}

function uci_num(u, key, def, minv, maxv) {
	let raw = u.get('speed_history', 'main', key);
	if (raw == null || raw == '')
		return def;
	let n = int(raw);
	if (n != n)
		return def;
	if (n < minv)
		n = minv;
	if (n > maxv)
		n = maxv;
	return n;
}

function uci_str(u, key, def) {
	let raw = u.get('speed_history', 'main', key);
	if (raw == null)
		return def;
	return trim(raw);
}

function load_cfg() {
	let u = cursor();
	let c = {};
	c.interface = uci_str(u, 'interface', '');
	c.lan_interface = uci_str(u, 'lan_interface', 'br-lan');
	if (!valid_ifname(c.lan_interface))
		c.lan_interface = 'br-lan';
	c.line_speed = uci_num(u, 'line_speed', 0, 0, 100000);
	c.sample_ms = uci_num(u, 'sample_ms', 1000, 250, 10000);
	c.storage = uci_str(u, 'storage', 'ram');
	if (c.storage != 'ram' && c.storage != 'flash' && c.storage != 'usb')
		c.storage = 'ram';
	c.usb_flush_seconds = uci_num(u, 'usb_flush_seconds', 600, 60, 86400);
	c.retention_days = uci_num(u, 'retention_days', 30, 1, 3650);
	let au = uci_str(u, 'auto_update', '1');
	c.auto_update = !(au == '0' || au == 'false' || au == 'off');
	return c;
}

function is_dir(path) {
	let st = null;
	try {
		st = stat(path);
	} catch (e) {
		st = null;
	}
	return st != null && st.type == 'directory';
}

function mkdir_p(path, mode) {
	if (!path || path == '/')
		return true;
	if (is_dir(path))
		return true;
	if (access(path))
		return false;
	let cur = '';
	for (let part in split(path, '/')) {
		if (part == '')
			continue;
		cur += '/' + part;
		if (is_dir(cur))
			continue;
		if (!access(cur)) {
			try {
				mkdir(cur, mode);
			} catch (e) {
			}
		}
		if (!is_dir(cur))
			return false;
	}
	return true;
}

function ensure_dir(path) {
	return mkdir_p(path, 493);
}

function unescape_mount(s) {
	s = replace(s, /\\040/g, ' ');
	s = replace(s, /\\011/g, '\t');
	s = replace(s, /\\012/g, '\n');
	s = replace(s, /\\134/g, '\\');
	return s;
}

function is_external_dev(dev) {
	return match(dev, /^\/dev\/sd[a-z]+[0-9]*$/) != null ||
	       match(dev, /^\/dev\/hd[a-z]+[0-9]*$/) != null ||
	       match(dev, /^\/dev\/mmcblk[1-9][0-9]*(p[0-9]+)?$/) != null;
}

function external_mounts() {
	let raw = readfile('/proc/mounts');
	let out = [];
	if (raw == null)
		return out;
	for (let line in split(raw, '\n')) {
		let m = match(line, /^([^ \t]+)[ \t]+([^ \t]+)[ \t]+([^ \t]+)/);
		if (!m)
			continue;
		let dev = m[1];
		let mp = unescape_mount(m[2]);
		let fstype = m[3];
		if (!is_external_dev(dev))
			continue;
		if (match(fstype, /^(tmpfs|devtmpfs|proc|sysfs|squashfs|overlay|iso9660|udf|autofs|none)$/) != null)
			continue;
		if (mp == '/' || !is_dir(mp))
			continue;
		push(out, mp);
	}
	return out;
}

function resolve_storage() {
	let wanted = cfg.storage;
	if (wanted == 'flash') {
		return {
			mode: 'flash', wanted: 'flash', dir: FLASH_DAYS_DIR,
			flush_sec: FLASH_FLUSH_SEC, mount: '', fallback: false
		};
	}
	if (wanted == 'usb') {
		for (let mp in external_mounts()) {
			let root = mp + '/speed-history';
			let dir = root + '/days';
			if (ensure_dir(root) && ensure_dir(dir)) {
				return {
					mode: 'usb', wanted: 'usb', dir: dir,
					flush_sec: cfg.usb_flush_seconds, mount: mp, fallback: false
				};
			}
		}
		return {
			mode: 'ram', wanted: 'usb', dir: RAM_DAYS_DIR,
			flush_sec: RAM_FLUSH_SEC, mount: '', fallback: true
		};
	}
	return {
		mode: 'ram', wanted: 'ram', dir: RAM_DAYS_DIR,
		flush_sec: RAM_FLUSH_SEC, mount: '', fallback: false
	};
}

function save_storage_status() {
	if (!storage)
		return;
	let obj = {
		mode: storage.mode,
		wanted: storage.wanted,
		dir: storage.dir,
		flush_sec: storage.flush_sec,
		mount: storage.mount || '',
		fallback: storage.fallback ? true : false,
		ts: time()
	};
	let tmp = STORAGE_STATUS + '.tmp';
	try {
		if (writefile(tmp, sprintf('%J', obj)))
			rename(tmp, STORAGE_STATUS);
	} catch (e) {
	}
}

function copy_days_missing(old_dir, new_dir) {
	if (!old_dir || !new_dir || old_dir == new_dir || !is_dir(old_dir))
		return;
	if (!ensure_dir(new_dir))
		return;
	let files = lsdir(old_dir);
	if (type(files) != 'array')
		return;
	for (let f in files) {
		if (match(f, /^[0-9]{4}-[0-9]{2}-[0-9]{2}\.json$/) == null)
			continue;
		let dst = new_dir + '/' + f;
		if (access(dst))
			continue;
		let data = readfile(old_dir + '/' + f);
		if (data == null)
			continue;
		let tmp = dst + '.tmp';
		try {
			if (writefile(tmp, data))
				rename(tmp, dst);
		} catch (e) {
			unlink(tmp);
		}
	}
}

function detect_wan() {
	let res = run('ip -4 route show default 2>/dev/null');
	for (let line in split(res.out, '\n')) {
		let m = match(line, /^default[ \t][^\n]*?dev[ \t]+([A-Za-z0-9_.-]+)/);
		if (m)
			return m[1];
	}
	return '';
}

function day_path(ds) {
	return storage.dir + '/' + ds + '.json';
}

function new_day(ds) {
	let hourly = [];
	for (let i = 0; i < 24; i++)
		push(hourly, { dl: 0, dl_at: '', ul: 0, ul_at: '' });
	return {
		v: 2,
		day: ds,
		iface: wan,
		hourly: hourly,
		devices: {},
		updated: 0
	};
}

function read_json(path) {
	let raw = readfile(path);
	if (raw == null || length(raw) == 0)
		return null;
	try {
		return json(raw);
	} catch (e) {
		print('speed-history: ignoring invalid JSON in ', path, ': ', e, '\n');
		return null;
	}
}

function load_day(ds) {
	let obj = read_json(day_path(ds));
	// Version 1 files were recorded with the old broken interval timer and are
	// ignored (the 1.2.0 migration archives them out of the active days dir).
	if (type(obj) != 'object' || obj.day != ds || obj.v != 2 || type(obj.hourly) != 'array' || length(obj.hourly) != 24)
		return null;
	if (type(obj.devices) != 'object')
		obj.devices = {};
	for (let i = 0; i < 24; i++) {
		let h = obj.hourly[i];
		if (type(h) != 'object') {
			obj.hourly[i] = { dl: 0, dl_at: '', ul: 0, ul_at: '' };
		} else {
			if (!h.dl) h.dl = 0;
			if (!h.ul) h.ul = 0;
			if (!h.dl_at) h.dl_at = '';
			if (!h.ul_at) h.ul_at = '';
		}
	}
	for (let key in obj.devices) {
		let d = obj.devices[key];
		if (type(d) != 'object') {
			delete obj.devices[key];
			continue;
		}
		if (!d.ip) d.ip = '';
		if (!d.mac) d.mac = '';
		if (!d.name) d.name = '';
		if (!d.dl) d.dl = 0;
		if (!d.ul) d.ul = 0;
		if (!d.dl_at) d.dl_at = '';
		if (!d.ul_at) d.ul_at = '';
	}
	obj.v = 2;
	return obj;
}

function flush_day(force) {
	if (!day || !storage)
		return;
	if (!dirty && !force)
		return;
	let now = time();
	day.updated = now;
	day.v = 2;
	if (wan != '')
		day.iface = wan;
	if (!ensure_dir(storage.dir)) {
		last_flush = now;
		print('speed-history: storage directory unavailable: ', storage.dir, '\n');
		return;
	}
	let path = day_path(day.day);
	let tmp = path + '.tmp';
	let ok = false;
	try {
		ok = writefile(tmp, sprintf('%J', day));
		if (ok)
			ok = rename(tmp, path);
	} catch (e) {
		ok = false;
	}
	if (!ok) {
		unlink(tmp);
		last_flush = now;
		print('speed-history: failed to write ', path, '\n');
		return;
	}
	dirty = false;
	last_flush = now;
}

function prune_days() {
	if (!storage)
		return;
	let cutoff = date_of(localtime(time() - ((cfg.retention_days - 1) * 86400)));
	let files = lsdir(storage.dir);
	if (type(files) != 'array')
		return;
	for (let f in files) {
		let m = match(f, /^(\d{4}-\d{2}-\d{2})\.json$/);
		if (m && m[1] < cutoff)
			unlink(storage.dir + '/' + f);
	}
}

function nft_setup(wan_if, lan_if) {
	if (!valid_ifname(wan_if) || !valid_ifname(lan_if))
		return false;
	let script =
		'table inet ' + TABLE + ' {\n' +
		'\tset lan_up {\n' +
		'\t\ttype ipv4_addr\n' +
		'\t\tflags dynamic,timeout\n' +
		'\t\ttimeout 20m\n' +
		'\t\tcounter\n' +
		'\t}\n' +
		'\tset lan_down {\n' +
		'\t\ttype ipv4_addr\n' +
		'\t\tflags dynamic,timeout\n' +
		'\t\ttimeout 20m\n' +
		'\t\tcounter\n' +
		'\t}\n' +
		'\tchain forward {\n' +
		'\t\ttype filter hook forward priority filter + 10; policy accept;\n' +
		'\t\tiifname "' + lan_if + '" oifname "' + wan_if + '" update @lan_up { ip saddr }\n' +
		'\t\tiifname "' + wan_if + '" oifname "' + lan_if + '" update @lan_down { ip daddr }\n' +
		'\t}\n' +
		'}\n';
	try {
		writefile(NFT_SCRIPT, script);
	} catch (e) {
		return false;
	}
	run('nft delete table inet ' + TABLE + ' 2>/dev/null');
	let res = run('nft -f ' + NFT_SCRIPT + ' 2>&1');
	unlink(NFT_SCRIPT);
	if (res.rc != 0) {
		let now = time();
		if (now - last_setup_log >= 60) {
			last_setup_log = now;
			print('speed-history: nft setup failed: ', trim(res.out), '\n');
		}
		return false;
	}
	return true;
}

function read_nft() {
	let res = run('nft list table inet ' + TABLE + ' 2>/dev/null');
	if (res.rc != 0)
		return null;
	let out = res.out;
	let cur = '';
	let r = { up: {}, down: {} };
	for (let line in split(out, '\n')) {
		let sm = match(line, /^[ \t]*set[ \t]+([A-Za-z0-9_]+)[ \t]*\{/);
		if (sm) {
			cur = sm[1];
			continue;
		}
		if (match(line, /^[ \t]*\}[ \t]*$/)) {
			cur = '';
			continue;
		}
		if (cur != 'lan_up' && cur != 'lan_down')
			continue;
		for (let part in split(line, ',')) {
			let em = match(part, /([0-9]+\.[0-9]+\.[0-9]+\.[0-9]+)[ \t]+counter[ \t]+packets[ \t]+[0-9]+[ \t]+bytes[ \t]+([0-9]+)/);
			if (!em)
				continue;
			if (cur == 'lan_up')
				r.up[em[1]] = int(em[2]);
			else
				r.down[em[1]] = int(em[2]);
		}
	}
	return r;
}

function read_wan(ifname) {
	let raw = readfile('/proc/net/dev');
	if (raw == null)
		return null;
	for (let line in split(raw, '\n')) {
		let nm = match(line, /^\s*([^:]+):\s*(.*)$/);
		if (!nm || trim(nm[1]) != ifname)
			continue;
		let mm = match(trim(nm[2]), /^(\d+)\s+\d+\s+\d+\s+\d+\s+\d+\s+\d+\s+\d+\s+\d+\s+(\d+)/);
		if (!mm)
			return null;
		return { rx: int(mm[1]), tx: int(mm[2]) };
	}
	return null;
}

function refresh_hosts() {
	let ip2mac = {};
	let mac2name = {};

	// LuCI host hints combine DHCP leases, static leases and neighbour data.
	let res = run('ubus call luci-rpc getHostHints 2>/dev/null');
	if (res.rc == 0 && res.out != '') {
		let j = null;
		try {
			j = json(res.out);
		} catch (e) {
			j = null;
		}
		if (type(j) == 'object') {
			for (let mac in j) {
				let ent = j[mac];
				if (type(ent) != 'object')
					continue;
				let hm = lc(mac);
				if (ent.name) {
					let nm = replace(ent.name, /\.lan$/, '');
					if (nm != '')
						mac2name[hm] = nm;
				}
				if (type(ent.ipaddrs) == 'array') {
					for (let i = 0; i < length(ent.ipaddrs); i++) {
						let ip = ent.ipaddrs[i];
						if (ip && match(ip, /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/))
							ip2mac[ip] = hm;
					}
				}
			}
		}
	}

	let leases = readfile('/tmp/dhcp.leases');
	if (leases != null) {
		for (let line in split(leases, '\n')) {
			let m = match(line, /^\S+\s+([0-9a-fA-F:]{17})\s+([0-9.]+)\s+(\S+)/);
			if (!m)
				continue;
			let mac = lc(m[1]);
			let ip = m[2];
			let nm = m[3];
			if (nm != '*' && nm != '' && !mac2name[mac])
				mac2name[mac] = replace(nm, /\.lan$/, '');
			if (!ip2mac[ip])
				ip2mac[ip] = mac;
		}
	}

	let arp = readfile('/proc/net/arp');
	if (arp != null) {
		for (let line in split(arp, '\n')) {
			let m = match(line, /^([0-9.]+)\s+0x[0-9a-fA-F]+\s+0x[0-9a-fA-F]+\s+([0-9a-fA-F:]{17})\s+/);
			if (m) {
				let mac = lc(m[2]);
				// Skip incomplete ARP entries (00:00:00:00:00:00) and keep
				// richer mappings from host hints / DHCP leases when present.
				if (mac != '00:00:00:00:00:00' && !ip2mac[m[1]])
					ip2mac[m[1]] = mac;
			}
		}
	}

	hosts = { ip2mac: ip2mac, mac2name: mac2name };
	hosts_loaded = true;
	last_hosts = time();

	if (day) {
		for (let key in day.devices) {
			let d = day.devices[key];
			if (type(d) != 'object')
				continue;
			let mac = ip2mac[d.ip] || d.mac;
			if (mac) {
				mac = lc(mac);
				let nm = mac2name[mac];
				if (nm && d.name != nm) {
					d.name = nm;
					dirty = true;
				}
				if (d.mac != mac) {
					d.mac = mac;
					dirty = true;
				}
			}
		}
	}
}

function ensure_device(ip) {
	let mac = lc(hosts.ip2mac[ip] || '');
	let name = mac ? (hosts.mac2name[mac] || '') : '';
	let key = mac || ('ip:' + ip);

	// If the host map has no MAC for this IP right now, reuse an existing device
	// row for the same IP instead of creating a duplicate.
	if (!mac) {
		for (let k in day.devices) {
			let e = day.devices[k];
			if (type(e) == 'object' && e.ip == ip) {
				key = k;
				mac = e.mac || '';
				name = mac ? (hosts.mac2name[mac] || e.name || '') : (e.name || '');
				break;
			}
		}
	}

	let oldkey = 'ip:' + ip;
	if (key != oldkey && day.devices[oldkey]) {
		let old = day.devices[oldkey];
		let dst = day.devices[key];
		if (type(dst) == 'object') {
			if ((old.dl || 0) > (dst.dl || 0)) {
				dst.dl = old.dl;
				dst.dl_at = old.dl_at || '';
			}
			if ((old.ul || 0) > (dst.ul || 0)) {
				dst.ul = old.ul;
				dst.ul_at = old.ul_at || '';
			}
		} else {
			day.devices[key] = old;
		}
		delete day.devices[oldkey];
		dirty = true;
	}

	let d = day.devices[key];
	if (type(d) != 'object') {
		d = { ip: ip, mac: mac, name: name, dl: 0, dl_at: '', ul: 0, ul_at: '' };
		day.devices[key] = d;
		dirty = true;
	}
	if (mac && d.mac != mac) {
		d.mac = mac;
		dirty = true;
	}
	if (name && d.name != name) {
		d.name = name;
		dirty = true;
	}
	if (d.ip != ip) {
		d.ip = ip;
		dirty = true;
	}
	return d;
}

function update_devices(cur_map, prev_map, field, dt, at) {
	let field_at = field + '_at';
	for (let ip in cur_map) {
		let cur = cur_map[ip];
		let prev = prev_map[ip];
		if (prev == null)
			continue; // baseline for a newly seen IP
		if (cur <= prev)
			continue; // reset / recreated element
		let rate = (cur - prev) / dt;
		if (rate <= 0)
			continue;
		let d = ensure_device(ip);
		if (int(rate) > d[field]) {
			d[field] = int(rate);
			d[field_at] = at;
			dirty = true;
		}
	}
}

function cleanup_nft() {
	run('nft delete table inet ' + TABLE + ' 2>/dev/null');
}

function main() {
	ensure_dir(RUN_DIR);
	unlink(STOP_FLAG);
	unlink(NFT_SCRIPT);
	unlink(STORAGE_STATUS);

	cfg = load_cfg();
	lan = cfg.lan_interface;
	wan = cfg.interface;
	if (wan != '' && !valid_ifname(wan))
		wan = '';

	storage = resolve_storage();
	ensure_dir(storage.dir);
	save_storage_status();

	let now = time();
	let today = date_of(localtime(now));
	day = load_day(today);
	if (!day) {
		day = new_day(today);
		dirty = true;
		flush_day(true);
	} else {
		last_flush = now;
	}
	last_storage_check = now;

	refresh_hosts();
	prune_days();

	if (wan == '' && cfg.interface == '')
		wan = detect_wan();

	print('speed-history: started (wan=', wan, ', lan=', lan, ', sample_ms=', cfg.sample_ms,
		', storage=', storage.mode, ' [', storage.dir, '], auto_update=', cfg.auto_update, ')\n');

	while (true) {
		let loop_start = mono_now();
		let loop_wall = time();

		if (access(STOP_FLAG)) {
			flush_day(false);
			cleanup_nft();
			unlink(HEARTBEAT);
			unlink(STORAGE_STATUS);
			unlink(STOP_FLAG);
			print('speed-history: stopped\n');
			break;
		}

		let lt = localtime(loop_wall);
		let today_now = date_of(lt);
		if (!day || day.day != today_now) {
			flush_day(false);
			day = load_day(today_now);
			if (!day) {
				day = new_day(today_now);
				dirty = true;
				flush_day(true);
			} else {
				last_flush = loop_wall;
			}
			prune_days();
		}

		// Re-check the selected storage (USB mount may appear/disappear).
		if (loop_wall - last_storage_check >= STORAGE_CHECK_SEC) {
			last_storage_check = loop_wall;
			let ns = resolve_storage();
			if (ns.dir != storage.dir) {
				flush_day(false);
				let old_dir = storage.dir;
				storage = ns;
				copy_days_missing(old_dir, storage.dir);
				ensure_dir(storage.dir);
				save_storage_status();
				dirty = true;
				last_flush = 0;
				prune_days();
				print('speed-history: storage switched to ', storage.mode, ' (', storage.dir, ')\n');
			} else if (ns.mode != storage.mode || ns.flush_sec != storage.flush_sec ||
			           ns.fallback != storage.fallback || ns.mount != storage.mount) {
				storage = ns;
				save_storage_status();
			}
		}

		// Auto-detect the WAN interface when left empty in UCI.
		if (cfg.interface == '' && (wan == '' || loop_wall - last_iface_check >= 15)) {
			last_iface_check = loop_wall;
			let d = detect_wan();
			if (d != '' && d != wan) {
				wan = d;
				table_key = '';
				last_poll_ok = false;
				last_wan = null;
				last_wan_mono = null;
				last_nft_mono = null;
				prev_up = {};
				prev_down = {};
			}
		}

		// Create/repair our nftables table when needed.
		if (wan != '' && lan != '' && table_key != (wan + '|' + lan)) {
			if (loop_wall - last_setup_try >= 5) {
				last_setup_try = loop_wall;
				if (nft_setup(wan, lan)) {
					table_key = wan + '|' + lan;
					last_poll_ok = false;
					last_wan = null;
					last_wan_mono = null;
					last_nft_mono = null;
					prev_up = {};
					prev_down = {};
				} else {
					table_key = '';
				}
			}
		}

		if (wan != '' && table_key != '') {
			if (wan_since == null)
				wan_since = loop_wall;
		} else {
			wan_since = null;
		}

		let nft = null;
		let nft_mono = null;
		let wan_now = null;
		let wan_mono = null;
		if (table_key != '' && wan != '') {
			nft = read_nft();
			nft_mono = mono_now();
			if (!nft) {
				table_key = '';
				last_setup_try = -100;
				last_poll_ok = false;
			}
			wan_now = read_wan(wan);
			wan_mono = mono_now();
		}

		if (nft && wan_now && nft_mono != null && wan_mono != null) {
			let min_dt = cfg.sample_ms / 2000;
			if (min_dt < 0.1)
				min_dt = 0.1;
			let wdt = (last_wan_mono != null) ? (wan_mono - last_wan_mono) : 0;
			let ndt = (last_nft_mono != null) ? (nft_mono - last_nft_mono) : 0;
			let can_wan = last_poll_ok && last_wan != null && wdt >= min_dt && wdt <= 10;
			let can_dev = last_poll_ok && ndt >= min_dt && ndt <= 10;
			let at = time_of(lt);
			let h = lt.hour;
			let hour = (h >= 0 && h < 24) ? day.hourly[h] : null;

			if (can_wan) {
				if (hour) {
					if (wan_now.rx >= last_wan.rx) {
						let dl = (wan_now.rx - last_wan.rx) / wdt;
						if (int(dl) > hour.dl) {
							hour.dl = int(dl);
							hour.dl_at = at;
							dirty = true;
						}
					}
					if (wan_now.tx >= last_wan.tx) {
						let ul = (wan_now.tx - last_wan.tx) / wdt;
						if (int(ul) > hour.ul) {
							hour.ul = int(ul);
							hour.ul_at = at;
							dirty = true;
						}
					}
				}
			}
			if (can_dev) {
				update_devices(nft.down, prev_down, 'dl', ndt, at);
				update_devices(nft.up, prev_up, 'ul', ndt, at);
			}

			last_wan = wan_now;
			last_wan_mono = wan_mono;
			last_nft_mono = nft_mono;
			prev_up = nft.up;
			prev_down = nft.down;
			last_poll_ok = true;

			if ((!hosts_loaded || loop_wall - last_hosts >= HOST_REFRESH_SEC)) {
				refresh_hosts();
				last_hosts = loop_wall;
			}
		} else {
			last_poll_ok = false;
			last_wan = null;
			last_wan_mono = null;
			last_nft_mono = null;
			if (!hosts_loaded || loop_wall - last_hosts >= HOST_REFRESH_SEC) {
				refresh_hosts();
				last_hosts = loop_wall;
			}
		}

		if (loop_wall - last_hb >= HEARTBEAT_SEC) {
			writefile(HEARTBEAT, sprintf('%d %s', loop_wall, wan != '' ? wan : '-'));
			last_hb = loop_wall;
		}

		if (dirty && loop_wall - last_flush >= storage.flush_sec)
			flush_day(false);

		// Background auto-update: once the WAN has been up for 90 seconds,
		// check GitHub periodically. The helper writes auto-update.ok on a
		// successful check; failures are retried every 6 hours.
		if (cfg.auto_update && wan_since != null && loop_wall - wan_since >= AUTO_UPDATE_DELAY) {
			let ok_epoch = auto_update_stamp();
			let due = (ok_epoch == 0) || (loop_wall >= ok_epoch + AUTO_UPDATE_INTERVAL);
			if (due && (last_auto_spawn == null || loop_wall - last_auto_spawn >= AUTO_UPDATE_RETRY)) {
				spawn_auto_update();
				last_auto_spawn = loop_wall;
			}
		}

		let elapsed_ms = (mono_now() - loop_start) * 1000;
		let wait_ms = cfg.sample_ms - int(elapsed_ms);
		if (wait_ms < 10)
			wait_ms = 10;
		sleep(wait_ms);
	}
}

main();
