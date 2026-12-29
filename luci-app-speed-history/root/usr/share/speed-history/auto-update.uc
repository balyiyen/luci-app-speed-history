// SPDX-License-Identifier: MIT
// Speed History - background auto-updater
//
// Started by the collector daemon once a day (after the WAN has been up for a
// short while). Checks GitHub Releases for a newer stable tag, downloads the
// matching .ipk/.apk and installs it, then restarts the collector service.
// The installed version and settings/history are kept across the upgrade.

import { access, mkdir, readfile, writefile, unlink, popen } from 'fs';

let PKG = 'luci-app-speed-history';
let REPO = 'balyiyen/luci-app-speed-history';
let RUN_DIR = '/tmp/speed-history';
let STAMP = RUN_DIR + '/auto-update.ok';

function run(cmd) {
	let p = popen(cmd, 'r');
	if (!p)
		return { out: '', rc: -1 };
	let out = p.read('all');
	let rc = p.close();
	return { out: out || '', rc: rc };
}

function log_msg(parts) {
	let line = 'auto-update:';
	for (let i = 0; i < length(parts); i++)
		line += ' ' + parts[i];
	print(line, '\n');
}

function mark_done() {
	if (!access(RUN_DIR))
		mkdir(RUN_DIR, 493);
	writefile(STAMP, sprintf('%d', time()));
}

function installed_version() {
	let raw = readfile('/usr/lib/opkg/info/' + PKG + '.control');
	if (raw != null) {
		let m = match(raw, /\nVersion:\s*([^\r\n]+)/);
		if (!m)
			m = match(raw, /^Version:\s*([^\r\n]+)/);
		if (m)
			return trim(m[1]);
	}

	raw = readfile('/lib/apk/db/installed');
	if (raw != null) {
		let wanted = false;
		for (let line in split(raw, '\n')) {
			let pm = match(line, /^P:(.+)$/);
			if (pm) {
				wanted = (trim(pm[1]) == PKG);
			} else if (wanted) {
				let vm = match(line, /^V:(.+)$/);
				if (vm)
					return trim(vm[1]);
			}
		}
	}

	return '';
}

function ver_parts(v) {
	let m = match('' + v, /^[vV]?([0-9.]+)/);
	let t = [];
	if (m) {
		for (let n in split(m[1], '.')) {
			let d = match(n, /^[0-9]+/);
			push(t, d ? int(d[0]) : 0);
		}
	}
	return t;
}

function ver_cmp(a, b) {
	let x = ver_parts(a);
	let y = ver_parts(b);
	let n = length(x);
	if (length(y) > n)
		n = length(y);
	for (let i = 0; i < n; i++) {
		let xi = 0, yi = 0;
		if (i < length(x))
			xi = x[i];
		if (i < length(y))
			yi = y[i];
		if (xi > yi)
			return 1;
		if (xi < yi)
			return -1;
	}
	return 0;
}

function main() {
	if (!access(RUN_DIR))
		mkdir(RUN_DIR, 493);

	let is_apk = false;
	if (run('command -v apk >/dev/null 2>&1').rc == 0)
		is_apk = true;
	let ext = 'ipk';
	if (is_apk)
		ext = 'apk';
	let asset = PKG + '.' + ext;

	// No network or the repository is not published yet: leave the stamp
	// untouched so the daemon retries later.
	let res = run("curl -fsSL --connect-timeout 8 --max-time 20 -H 'User-Agent: " + PKG +
		"' 'https://api.github.com/repos/" + REPO + "/releases?per_page=30' 2>/dev/null");
	if (res.rc != 0 || res.out == '') {
		log_msg([ 'GitHub check failed (offline, rate limited or repository not published yet)' ]);
		return;
	}

	let rels = null;
	try {
		rels = json(res.out);
	} catch (e) {
		log_msg([ 'invalid GitHub response:', e ]);
		return;
	}
	if (type(rels) != 'array') {
		log_msg([ 'unexpected GitHub response' ]);
		return;
	}

	let best = '';
	for (let rel in rels) {
		if (type(rel) != 'object' || rel.draft || rel.prerelease)
			continue;
		let tag = rel.tag_name;
		if (type(tag) != 'string')
			continue;
		if (match(tag, /^[vV]?[0-9][0-9A-Za-z._-]*$/) == null)
			continue;
		if (best == '' || ver_cmp(tag, best) > 0)
			best = tag;
	}

	if (best == '') {
		log_msg([ 'no stable release found' ]);
		mark_done();
		return;
	}

	let cur = installed_version();
	if (cur == '') {
		log_msg([ 'installed version unknown, skipping' ]);
		return;
	}

	if (ver_cmp(best, cur) <= 0) {
		log_msg([ 'up to date (' + cur + ', latest ' + best + ')' ]);
		mark_done();
		return;
	}

	let url = 'https://github.com/' + REPO + '/releases/download/' + best + '/' + asset;
	// Keep the package outside RUN_DIR so a postrm from the old version can
	// never delete the file that is being installed.
	let file = '/tmp/speed-history-auto-update.' + ext;
	unlink(file);
	log_msg([ 'downloading', best, 'from', url ]);

	let dl = run("curl -fsSL --connect-timeout 8 --max-time 120 -o '" + file + "' '" + url + "' 2>/dev/null");
	let data = readfile(file);
	if (dl.rc != 0 || data == null || length(data) < 4000) {
		log_msg([ 'download failed' ]);
		unlink(file);
		return;
	}

	let install = 'opkg install ' + file;
	if (is_apk)
		install = 'apk add --allow-untrusted ' + file;

	let logfile = RUN_DIR + '/update.log';
	let cmd = install + ' >' + logfile + ' 2>&1; rc=$?; rm -f ' + file +
		'; /etc/init.d/speed_history enable >/dev/null 2>&1; ' +
		'/etc/init.d/speed_history restart >/dev/null 2>&1; exit $rc';

	log_msg([ 'installing', best, 'over', cur ]);
	let r = run(cmd);
	if (r.rc == 0) {
		mark_done();
		log_msg([ 'installed', best ]);
	} else {
		log_msg([ 'install failed (rc=' + r.rc + '), see ' + logfile ]);
	}
}

main();
