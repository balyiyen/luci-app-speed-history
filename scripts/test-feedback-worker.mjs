// SPDX-License-Identifier: MIT
// Tests for feedback-worker/worker.js with Telegram calls mocked (no network).
import assert from 'node:assert/strict';
import worker, { detectImageType, splitText } from '../feedback-worker/worker.js';

const realFetch = globalThis.fetch;
const now = () => new Date().toISOString();

const JPEG = new Uint8Array([ 0xff, 0xd8, 0xff, 0xe0, 0, 16, 0x4a, 0x46, 0x49, 0x46, 0, 1, 2, 3 ]);
const PNG = new Uint8Array([ 0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0, 0, 0, 13, 1, 2 ]);
const WEBP = new Uint8Array([ 0x52, 0x49, 0x46, 0x46, 0, 0, 0, 0, 0x57, 0x45, 0x42, 0x50, 1, 2 ]);
const TEXT = new Uint8Array([ 0x68, 0x65, 0x6c, 0x6c, 0x6f, 0x20, 0x77, 0x6f, 0x72, 0x6c, 0x64, 0x21 ]);

let calls = [];
let failPhotos = false;

function installFetchMock() {
	calls = [];
	globalThis.fetch = async (url, init = {}) => {
		const u = String(url);
		const rec = { url: u, method: init.method || 'GET', body: init.body, headers: init.headers || {} };
		calls.push(rec);
		if (u.includes('/sendPhoto')) {
			if (failPhotos) {
				return new Response(JSON.stringify({ ok: false, description: 'photo rejected' }), { status: 400 });
			}
			return new Response(JSON.stringify({ ok: true, result: { message_id: calls.length } }), {
				status: 200, headers: { 'Content-Type': 'application/json' },
			});
		}
		if (u.includes('/sendMessage')) {
			const payload = JSON.parse(init.body);
			return new Response(JSON.stringify({ ok: true, result: { message_id: calls.length, text: payload.text } }), {
				status: 200, headers: { 'Content-Type': 'application/json' },
			});
		}
		return new Response('not found', { status: 404 });
	};
}

const env = () => ({
	TELEGRAM_BOT_TOKEN: 'TEST-TOKEN',
	TELEGRAM_CHAT_ID: '12345',
	RATE_LIMITER: {
		limited: false,
		lastKey: '',
		async limit({ key }) {
			this.lastKey = key;
			return { success: !this.limited };
		},
	},
});

function makeRequest(form, { path = '/feedback', method = 'POST', headers = {} } = {}) {
	return new Request('https://feedback.example.workers.dev' + path, {
		method,
		body: form,
		headers: { 'CF-Connecting-IP': '192.0.2.10', ...headers },
	});
}

function assertNoSecrets(obj) {
	const text = JSON.stringify(obj);
	assert.ok(!text.includes('TEST-TOKEN'), 'bot token must not leak');
	assert.ok(!text.includes('12345'), 'chat id must not leak');
}

const results = [];
async function test(name, fn) {
	try {
		fn && await fn();
		results.push([ 'PASS', name ]);
	} catch (e) {
		results.push([ 'FAIL', name + ': ' + (e && e.stack ? e.stack : e) ]);
	}
}

installFetchMock();

await test('image type detection ignores declared mime', () => {
	assert.equal(detectImageType(JPEG), 'image/jpeg');
	assert.equal(detectImageType(PNG), 'image/png');
	assert.equal(detectImageType(WEBP), 'image/webp');
	assert.equal(detectImageType(TEXT), null);
});

await test('splitText keeps chunks under the limit and preserves content', () => {
	const text = Array.from({ length: 200 }, (_, i) => 'line ' + i + ' ' + 'x'.repeat(60)).join('\n');
	const parts = splitText(text, 500);
	assert.ok(parts.length > 1);
	assert.ok(parts.every((p) => p.length <= 500));
	assert.equal(parts.join('\n').replace(/\n+/g, '\n'), text.replace(/\n+/g, '\n'));
});

await test('GET health check and CORS preflight', async () => {
	const e = env();
	const r1 = await worker.fetch(new Request('https://feedback.example.workers.dev/'), e);
	assert.equal(r1.status, 200);
	const j1 = await r1.json();
	assert.equal(j1.ok, true);
	assertNoSecrets(j1);

	const r2 = await worker.fetch(new Request('https://feedback.example.workers.dev/feedback', { method: 'OPTIONS' }), e);
	assert.equal(r2.status, 204);
	assert.equal(r2.headers.get('Access-Control-Allow-Origin'), '*');
});

await test('full feedback sends text, diagnostics and both photos', async () => {
	installFetchMock();
	const e = env();
	const fd = new FormData();
	fd.append('website', '');
	fd.append('message', 'Merhaba, cihaz listesi bazen boş görünüyor.');
	fd.append('diagnostics', JSON.stringify({ version: '1.3.0-r1', model: 'Test Router' }));
	fd.append('version', '1.3.0-r1');
	fd.append('lang', 'tr');
	fd.append('screenshot', new File([ JPEG ], 'shot.jpg', { type: 'image/jpeg' }));
	fd.append('image', new File([ PNG ], 'extra.png', { type: 'image/png' }));

	const res = await worker.fetch(makeRequest(fd), e);
	const body = await res.json();
	assert.equal(res.status, 200);
	assert.deepEqual(body, { ok: true, images: 2 });
	assertNoSecrets(body);
	assert.equal(e.RATE_LIMITER.lastKey, 'feedback:192.0.2.10');

	const sends = calls.filter((c) => c.url.includes('/sendMessage'));
	const photos = calls.filter((c) => c.url.includes('/sendPhoto'));
	assert.equal(sends.length, 2);
	assert.equal(photos.length, 2);
	const first = JSON.parse(sends[0].body);
	assert.ok(first.text.startsWith('📮 Speed History feedback · v1.3.0-r1 · tr'));
	assert.ok(first.text.includes('Merhaba, cihaz listesi bazen boş görünüyor.'));
	assert.equal(first.chat_id, '12345');
	const second = JSON.parse(sends[1].body);
	assert.ok(second.text.includes('"model": "Test Router"'));
	assert.ok(photos[0].url.endsWith('/botTEST-TOKEN/sendPhoto'));
	assert.ok(photos[0].body instanceof FormData);
	assert.equal(photos[0].body.get('photo').type, 'image/jpeg');
	assert.equal(photos[1].body.get('photo').type, 'image/png');
});

await test('empty message is rejected before any Telegram call', async () => {
	installFetchMock();
	const fd = new FormData();
	fd.append('message', '   \n  ');
	const res = await worker.fetch(makeRequest(fd), env());
	assert.equal(res.status, 400);
	assert.deepEqual(await res.json(), { ok: false, error: 'message' });
	assert.equal(calls.length, 0);
});

await test('message longer than 4000 chars is rejected', async () => {
	installFetchMock();
	const fd = new FormData();
	fd.append('message', 'a'.repeat(4001));
	const res = await worker.fetch(makeRequest(fd), env());
	assert.equal(res.status, 400);
	assert.deepEqual(await res.json(), { ok: false, error: 'message_too_long' });
	assert.equal(calls.length, 0);
});

await test('honeypot silently drops the submission', async () => {
	installFetchMock();
	const fd = new FormData();
	fd.append('message', 'buy cheap stuff');
	fd.append('website', 'http://spam.example');
	const res = await worker.fetch(makeRequest(fd), env());
	assert.equal(res.status, 200);
	assert.deepEqual(await res.json(), { ok: true });
	assert.equal(calls.length, 0);
});

await test('rate limit returns 429 without calling Telegram', async () => {
	installFetchMock();
	const e = env();
	e.RATE_LIMITER.limited = true;
	const fd = new FormData();
	fd.append('message', 'hello');
	const res = await worker.fetch(makeRequest(fd), e);
	assert.equal(res.status, 429);
	assert.deepEqual(await res.json(), { ok: false, error: 'rate' });
	assert.equal(calls.length, 0);
});

await test('invalid image signature and oversize image are rejected', async () => {
	installFetchMock();
	const bad = new FormData();
	bad.append('message', 'hello');
	bad.append('screenshot', new File([ TEXT ], 'fake.jpg', { type: 'image/jpeg' }));
	let res = await worker.fetch(makeRequest(bad), env());
	assert.equal(res.status, 400);
	assert.deepEqual(await res.json(), { ok: false, error: 'image_type' });

	const huge = new FormData();
	huge.append('message', 'hello');
	const big = new Uint8Array(4 * 1024 * 1024 + 1);
	big.set(JPEG);
	huge.append('screenshot', new File([ big ], 'big.jpg', { type: 'image/jpeg' }));
	res = await worker.fetch(makeRequest(huge), env());
	assert.equal(res.status, 413);
	assert.deepEqual(await res.json(), { ok: false, error: 'image_size' });
	assert.equal(calls.length, 0);
});

await test('oversized Content-Length is rejected early', async () => {
	installFetchMock();
	const fd = new FormData();
	fd.append('message', 'hello');
	const req = new Request('https://feedback.example.workers.dev/feedback', {
		method: 'POST',
		body: fd,
		headers: { 'content-length': String(20 * 1024 * 1024), 'CF-Connecting-IP': '192.0.2.11' },
	});
	const res = await worker.fetch(req, env());
	assert.equal(res.status, 413);
	assert.deepEqual(await res.json(), { ok: false, error: 'too_large' });
	assert.equal(calls.length, 0);
});

await test('missing Telegram secrets returns 500 without leaking details', async () => {
	installFetchMock();
	const fd = new FormData();
	fd.append('message', 'hello');
	const res = await worker.fetch(makeRequest(fd), {});
	assert.equal(res.status, 500);
	assert.deepEqual(await res.json(), { ok: false, error: 'config' });
	assert.equal(calls.length, 0);
});

await test('Telegram text failure returns 502 and photo failure still succeeds', async () => {
	installFetchMock();
	const fd = new FormData();
	fd.append('message', 'hello');
	fd.append('screenshot', new File([ JPEG ], 'shot.jpg', { type: 'image/jpeg' }));
	failPhotos = true;
	const res = await worker.fetch(makeRequest(fd), env());
	assert.equal(res.status, 200);
	assert.deepEqual(await res.json(), { ok: true, images: 0 });
	failPhotos = false;

	installFetchMock();
	globalThis.fetch = async () => new Response(JSON.stringify({ ok: false, description: 'bad token' }), { status: 401 });
	const fd2 = new FormData();
	fd2.append('message', 'hello');
	const res2 = await worker.fetch(makeRequest(fd2), env());
	assert.equal(res2.status, 502);
	assert.deepEqual(await res2.json(), { ok: false, error: 'delivery' });
});

await test('long message and diagnostics are split into several Telegram messages', async () => {
	installFetchMock();
	const fd = new FormData();
	fd.append('message', ('uzun mesaj satırı ' + 'x'.repeat(60) + '\n').repeat(40));
	fd.append('diagnostics', JSON.stringify({ log: 'y'.repeat(8000) }));
	const res = await worker.fetch(makeRequest(fd), env());
	assert.equal(res.status, 200);
	const sends = calls.filter((c) => c.url.includes('/sendMessage'));
	assert.ok(sends.length >= 4, 'expected split messages, got ' + sends.length);
	for (const c of sends) {
		assert.ok(JSON.parse(c.body).text.length <= 3900);
	}
});

globalThis.fetch = realFetch;

let failed = 0;
for (const [ status, name ] of results) {
	if (status === 'FAIL') failed++;
	console.log((status === 'PASS' ? 'ok   ' : 'FAIL ') + name);
}
console.log(failed ? `${failed} test(s) failed` : `all ${results.length} tests passed`);
process.exitCode = failed ? 1 : 0;
