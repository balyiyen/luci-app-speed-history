// SPDX-License-Identifier: MIT
// Speed History anonymous feedback relay.
//
// Receives a multipart form from the LuCI page and forwards the text, optional
// diagnostics and up to two images to a Telegram chat through a bot. The bot
// token and chat id live in Worker secrets (TELEGRAM_BOT_TOKEN, TELEGRAM_CHAT_ID)
// and never appear in the public package. Nothing is stored by this Worker.

const MAX_BODY = 12 * 1024 * 1024;
const MAX_IMAGE = 4 * 1024 * 1024;
const MAX_MESSAGE = 4000;
const MAX_DIAG = 12000;
const TELEGRAM_TEXT_LIMIT = 3900;
const FEEDBACK_PATH = '/feedback';
const TELEGRAM_API_BASE = 'https://api.telegram.org';

const CORS_HEADERS = {
	'Access-Control-Allow-Origin': '*',
	'Access-Control-Allow-Methods': 'GET, POST, OPTIONS',
	'Access-Control-Allow-Headers': 'Content-Type',
	'Access-Control-Max-Age': '86400',
};

function json(data, status = 200) {
	return new Response(JSON.stringify(data), {
		status,
		headers: {
			'Content-Type': 'application/json; charset=utf-8',
			'Cache-Control': 'no-store',
			...CORS_HEADERS,
		},
	});
}

function cleanLabel(value, max = 40) {
	return String(value == null ? '' : value)
		.replace(/[\u0000-\u001f\u007f]+/g, ' ')
		.replace(/\s+/g, ' ')
		.trim()
		.slice(0, max);
}

function cleanMessage(value) {
	return String(value == null ? '' : value)
		.replace(/\r\n?/g, '\n')
		.replace(/[\u0000-\u0008\u000b\u000c\u000e-\u001f\u007f]/g, '')
		.trim();
}

// Trust the file signature, not the client-supplied Content-Type.
function detectImageType(bytes) {
	if (!bytes || bytes.length < 12) return null;
	if (bytes[0] === 0xff && bytes[1] === 0xd8 && bytes[2] === 0xff) return 'image/jpeg';
	if (bytes[0] === 0x89 && bytes[1] === 0x50 && bytes[2] === 0x4e && bytes[3] === 0x47 &&
	    bytes[4] === 0x0d && bytes[5] === 0x0a && bytes[6] === 0x1a && bytes[7] === 0x0a) return 'image/png';
	if (bytes[0] === 0x52 && bytes[1] === 0x49 && bytes[2] === 0x46 && bytes[3] === 0x46 &&
	    bytes[8] === 0x57 && bytes[9] === 0x45 && bytes[10] === 0x42 && bytes[11] === 0x50) return 'image/webp';
	return null;
}

function splitText(text, limit) {
	const parts = [];
	let rest = String(text);
	while (rest.length > limit) {
		let cut = rest.lastIndexOf('\n', limit);
		if (cut < limit * 0.5) cut = rest.lastIndexOf(' ', limit);
		if (cut < limit * 0.5) cut = limit;
		parts.push(rest.slice(0, cut));
		rest = rest.slice(cut).replace(/^\n+/, '');
	}
	if (rest.length) parts.push(rest);
	return parts;
}

async function telegramCall(env, method, payload) {
	const base = cleanLabel(env.TELEGRAM_API_BASE || TELEGRAM_API_BASE, 200) || TELEGRAM_API_BASE;
	const url = `${base}/bot${env.TELEGRAM_BOT_TOKEN}/${method}`;
	const init = payload instanceof FormData
		? { method: 'POST', body: payload }
		: { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(payload) };
	const res = await fetch(url, init);
	let body = null;
	try { body = await res.json(); } catch (_) { body = null; }
	if (!res.ok || !body || body.ok !== true) {
		const desc = (body && body.description) ? String(body.description).slice(0, 200) : 'HTTP ' + res.status;
		throw new Error('telegram ' + method + ' failed (' + res.status + '): ' + desc);
	}
	return body.result;
}

async function sendLongText(env, text) {
	for (const part of splitText(text, TELEGRAM_TEXT_LIMIT)) {
		await telegramCall(env, 'sendMessage', {
			chat_id: env.TELEGRAM_CHAT_ID,
			text: part,
			disable_web_page_preview: true,
		});
	}
}

async function readImage(form, field) {
	const entry = form.get(field);
	if (entry == null || entry === '') return null;
	if (typeof entry === 'string') throw new HttpError(400, 'image');
	if (typeof entry.arrayBuffer !== 'function') throw new HttpError(400, 'image');
	if (!entry.size) return null;
	if (entry.size > MAX_IMAGE) throw new HttpError(413, 'image_size');
	const bytes = new Uint8Array(await entry.arrayBuffer());
	const type = detectImageType(bytes);
	if (!type) throw new HttpError(400, 'image_type');
	const ext = type === 'image/png' ? 'png' : (type === 'image/webp' ? 'webp' : 'jpg');
	return { bytes, type, name: field + '.' + ext };
}

class HttpError extends Error {
	constructor(status, code) {
		super(code);
		this.status = status;
		this.code = code;
	}
}

function formatDiagnostics(raw) {
	const value = cleanMessage(raw || '');
	if (!value) return '';
	let text = value;
	try { text = JSON.stringify(JSON.parse(value), null, 2); } catch (_) { /* keep plain text */ }
	if (text.length > MAX_DIAG) text = text.slice(0, MAX_DIAG) + '\n… (truncated)';
	return text;
}

async function handleFeedback(request, env) {
	if (!env || !env.TELEGRAM_BOT_TOKEN || !env.TELEGRAM_CHAT_ID) {
		console.error('feedback worker: TELEGRAM_BOT_TOKEN / TELEGRAM_CHAT_ID secret missing');
		return json({ ok: false, error: 'config' }, 500);
	}

	const contentLength = Number(request.headers.get('content-length') || '0');
	if (Number.isFinite(contentLength) && contentLength > MAX_BODY) {
		return json({ ok: false, error: 'too_large' }, 413);
	}

	if (env.RATE_LIMITER && typeof env.RATE_LIMITER.limit === 'function') {
		const ip = request.headers.get('CF-Connecting-IP') || 'unknown';
		try {
			const { success } = await env.RATE_LIMITER.limit({ key: 'feedback:' + ip });
			if (!success) return json({ ok: false, error: 'rate' }, 429);
		} catch (e) {
			console.error('feedback worker: rate limiter error: ' + (e && e.message ? e.message : String(e)));
		}
	}

	const ct = String(request.headers.get('content-type') || '').toLowerCase();
	if (!ct.startsWith('multipart/form-data')) {
		return json({ ok: false, error: 'content_type' }, 400);
	}

	let form;
	try {
		form = await request.formData();
	} catch (_) {
		return json({ ok: false, error: 'bad_form' }, 400);
	}

	// Honeypot: real users never see or fill this field. Pretend success so
	// naive bots do not learn anything from the response.
	if (String(form.get('website') || '').trim() !== '') {
		return json({ ok: true });
	}

	const message = cleanMessage(form.get('message'));
	if (!message) return json({ ok: false, error: 'message' }, 400);
	if (message.length > MAX_MESSAGE) return json({ ok: false, error: 'message_too_long' }, 400);

	const diagnostics = formatDiagnostics(form.get('diagnostics'));
	const version = cleanLabel(form.get('version'), 32);
	const lang = cleanLabel(form.get('lang'), 12);

	const screenshot = await readImage(form, 'screenshot');
	const image = await readImage(form, 'image');
	const totalBytes = (screenshot ? screenshot.bytes.length : 0) + (image ? image.bytes.length : 0);
	if (totalBytes > MAX_BODY) return json({ ok: false, error: 'too_large' }, 413);

	const headerBits = [];
	if (version) headerBits.push('v' + version.replace(/^v/i, ''));
	if (lang) headerBits.push(lang);
	const header = '📮 Speed History feedback' + (headerBits.length ? ' · ' + headerBits.join(' · ') : '');

	try {
		await sendLongText(env, header + '\n\n' + message);
	} catch (e) {
		console.error('feedback worker: text delivery failed: ' + (e && e.message ? e.message : String(e)));
		return json({ ok: false, error: 'delivery' }, 502);
	}

	if (diagnostics) {
		try {
			await sendLongText(env, '📊 Diagnostics\n' + diagnostics);
		} catch (e) {
			// The user's text already arrived; do not fail the whole request.
			console.error('feedback worker: diagnostics delivery failed: ' + (e && e.message ? e.message : String(e)));
		}
	}

	const photos = [
		[ screenshot, 'Ekran görüntüsü / screenshot' ],
		[ image, 'Ek görsel / attached image' ],
	];
	let imagesSent = 0;
	for (const [file, caption] of photos) {
		if (!file) continue;
		try {
			const fd = new FormData();
			fd.append('chat_id', env.TELEGRAM_CHAT_ID);
			fd.append('photo', new File([ file.bytes ], file.name, { type: file.type }));
			fd.append('caption', caption);
			await telegramCall(env, 'sendPhoto', fd);
			imagesSent++;
		} catch (e) {
			console.error('feedback worker: photo delivery failed: ' + (e && e.message ? e.message : String(e)));
		}
	}

	return json({ ok: true, images: imagesSent });
}

export default {
	async fetch(request, env) {
		const url = new URL(request.url);
		if (request.method === 'OPTIONS') {
			return new Response(null, { status: 204, headers: CORS_HEADERS });
		}
		if (request.method === 'GET') {
			if (url.pathname === '/' || url.pathname === '/health') {
				return json({ ok: true, service: 'speed-history-feedback' });
			}
			return json({ ok: false, error: 'not_found' }, 404);
		}
		if (request.method !== 'POST') {
			return json({ ok: false, error: 'method' }, 405);
		}
		if (url.pathname !== '/' && url.pathname !== FEEDBACK_PATH) {
			return json({ ok: false, error: 'not_found' }, 404);
		}
		try {
			return await handleFeedback(request, env);
		} catch (e) {
			if (e instanceof HttpError) {
				return json({ ok: false, error: e.code }, e.status);
			}
			console.error('feedback worker: unhandled error: ' + (e && e.message ? e.message : String(e)));
			return json({ ok: false, error: 'internal' }, 500);
		}
	},
};

export { handleFeedback, detectImageType, splitText, formatDiagnostics };
