// POST /v1/feedback: "Suggest a feature" and "Report a problem" from the app, emailed to SUPPORT_EMAIL through the same
// email provider (Resend) the portal uses. Nothing is stored: the message is passed on and forgotten. Only daily counts
// (per device, per connection, per business and for the whole server) are kept, in memory, for the limits.
//
// Who may call: the app tokens built into the app (PORTAL_APP_TOKENS and AI_APP_TOKENS), an owner token (API_TOKENS), or a
// business's own key from the client tracker. The app sends a random device id it made, only for the per-device limit.
import crypto from 'node:crypto';
import { cleanSupportEmail } from './legal.mjs';

export const FEEDBACK_KINDS = { idea: 'Idea', problem: 'Problem', confusing: 'Something confusing' };
const SOURCES = new Set(['settings', 'tools', 'usagePrompt', 'troublePrompt']);
const DEVICE_RE = /^[A-Za-z0-9-]{8,64}$/;

export function loadFeedbackConfig(env = process.env) {
  const num = (v, d) => (v !== undefined && v !== '' && Number.isFinite(Number(v)) ? Number(v) : d);
  const list = (v) => (v || '').split(',').map((t) => t.trim()).filter(Boolean);
  return {
    appTokens: [...list(env.PORTAL_APP_TOKENS), ...list(env.AI_APP_TOKENS)],
    ownerTokens: list(env.API_TOKENS),
    supportEmail: cleanSupportEmail(env.SUPPORT_EMAIL),
    resendKey: env.RESEND_API_KEY || '',
    emailUrl: env.EMAIL_API_URL || 'https://api.resend.com/emails',
    fromEmail: env.FROM_EMAIL || '',
    perDevicePerDay: num(env.FEEDBACK_PER_DEVICE_DAY, 10),
    perIpPerDay: num(env.FEEDBACK_PER_IP_DAY, 30),
    dailyCap: num(env.FEEDBACK_DAILY_CAP, 300),
    maxBodyBytes: num(env.FEEDBACK_MAX_BODY_BYTES, 3_000_000),
    maxMessageChars: 4000,
    maxScreenshotChars: 2_100_000,          // base64 of the app's 1.5 MB JPEG limit, with room to spare
    trustProxy: env.TRUST_PROXY === '1',
  };
}

/** Why feedback cannot be sent, in words for the server's owner, or '' when it is ready. */
export function feedbackSetupProblem(config) {
  const missing = [];
  if (!config.supportEmail) missing.push('SUPPORT_EMAIL');
  if (!config.resendKey) missing.push('RESEND_API_KEY');
  if (!config.fromEmail) missing.push('FROM_EMAIL');
  return missing.length ? `Feedback is not set up on this server: set ${missing.join(', ')}.` : '';
}

const digest = (s) => crypto.createHash('sha256').update(s).digest();
const oneLine = (v, max) => (typeof v === 'string' ? v.replace(/[\u0000-\u001f\u007f]/g, ' ').replace(/\s+/g, ' ').trim().slice(0, max) : '');

function isValidEmail(t) {
  if (typeof t !== 'string' || t.length > 254 || t !== t.trim() || /[\s,;<>]/.test(t)) return false;
  const parts = t.split('@');
  if (parts.length !== 2 || !parts[0] || parts[0].length > 64) return false;
  const d = parts[1];
  return d.includes('.') && !d.startsWith('.') && !d.endsWith('.') && !d.includes('..');
}

/** A JPEG or PNG screenshot as real base64, or null. */
function cleanScreenshot(s, maxChars) {
  if (!s || typeof s.content !== 'string') return null;
  const c = s.content;
  if (c.length === 0 || c.length > maxChars || c.length % 4 !== 0 || !/^[A-Za-z0-9+/]+={0,2}$/.test(c)) return null;
  if (c.startsWith('/9j/')) return { filename: 'screenshot.jpg', content: c };
  if (c.startsWith('iVBORw0KGgo')) return { filename: 'screenshot.png', content: c };
  return null;
}

/** Checks the app's JSON. Returns { error } or { value } with only the known, cleaned fields. */
export function cleanFeedback(body, config) {
  if (!body || typeof body !== 'object' || Array.isArray(body)) return { error: 'Body must be a JSON object' };
  if (typeof body.deviceId !== 'string' || !DEVICE_RE.test(body.deviceId)) return { error: 'deviceId is missing' };
  if (!Object.hasOwn(FEEDBACK_KINDS, body.kind)) return { error: 'kind must be idea, problem or confusing' };
  if (typeof body.message !== 'string') return { error: 'message is missing' };
  const message = body.message.replace(/\r\n?/g, '\n').replace(/[\u0000-\u0008\u000b-\u001f\u007f]/g, ' ').trim();
  if (!message) return { error: 'message is empty' };
  if (message.length > config.maxMessageChars) return { error: `message is longer than ${config.maxMessageChars} characters` };
  let contactEmail = '';
  if (body.contactEmail !== undefined && body.contactEmail !== null && body.contactEmail !== '') {
    if (!isValidEmail(body.contactEmail)) return { error: 'contactEmail is not a valid email address' };
    contactEmail = body.contactEmail;
  }
  let screenshot = null;
  if (body.screenshot !== undefined && body.screenshot !== null) {
    screenshot = cleanScreenshot(body.screenshot, config.maxScreenshotChars);
    if (!screenshot) return { error: 'screenshot must be a JPEG or PNG in base64, under 1.5 MB' };
  }
  const c = body.context && typeof body.context === 'object' ? body.context : {};
  const context = {
    appVersion: oneLine(c.appVersion, 40), osVersion: oneLine(c.osVersion, 40), deviceModel: oneLine(c.deviceModel, 40),
    plan: oneLine(c.plan, 40), screen: oneLine(c.screen, 60), source: SOURCES.has(c.source) ? c.source : '',
  };
  return { value: { deviceId: body.deviceId, kind: body.kind, message, contactEmail, screenshot, context } };
}

/** The email to support: a plain-text message, the screenshot attached, replies going to the person when they allowed it. */
export function feedbackEmail(f, config) {
  const firstLine = oneLine(f.message.split('\n')[0], 60);
  const ctx = f.context;
  const lines = [
    `${FEEDBACK_KINDS[f.kind]} from the Ridgeline Ops app`,
    '',
    f.message,
    '',
    '---',
    `Contact: ${f.contactEmail || 'not included (the sender did not ask to be contacted)'}`,
    `App version: ${ctx.appVersion || 'unknown'}`,
    `System: ${ctx.osVersion || 'unknown'}`,
    `Device: ${ctx.deviceModel || 'unknown'}`,
    `Plan: ${ctx.plan || 'unknown'}`,
    `Screen: ${ctx.screen || 'unknown'}`,
    `Opened from: ${ctx.source || 'unknown'}`,
    `Screenshot: ${f.screenshot ? 'attached' : 'none'}`,
  ];
  const payload = { from: config.fromEmail, to: [config.supportEmail], subject: `[Feedback] ${FEEDBACK_KINDS[f.kind]}: ${firstLine}`, text: lines.join('\n') };
  if (f.contactEmail) payload.reply_to = f.contactEmail;
  if (f.screenshot) payload.attachments = [f.screenshot];
  return payload;
}

export function createFeedback(config, deps = {}) {
  const fetchImpl = deps.fetch ?? fetch;
  const now = deps.now ?? (() => Date.now());
  const log = deps.log ?? ((l) => console.log(l));
  const companyForKey = deps.companyForKey ?? (() => null);
  const tokenDigests = [...config.appTokens, ...config.ownerTokens].map(digest);
  const counts = new Map();          // "<yyyy-mm-dd>|<scope>" -> count; only today's are kept

  const send = (res, status, obj, extra = {}) => {
    const body = JSON.stringify(obj);
    res.writeHead(status, { 'content-type': 'application/json', 'content-length': Buffer.byteLength(body), 'cache-control': 'no-store', ...extra });
    res.end(body);
  };

  /** 'app' for a built-in or owner token, 'biz:<id>' for a business key, or null. */
  const callerOf = (req) => {
    const h = req.headers.authorization || '';
    if (!h.startsWith('Bearer ') || h.length <= 7) return null;
    const token = h.slice(7);
    const d = digest(token);
    let ok = false;
    for (const t of tokenDigests) if (crypto.timingSafeEqual(t, d)) ok = true;     // no early exit
    if (ok) return 'app';
    const company = companyForKey(token);
    return company ? `biz:${company}` : null;
  };

  const clientIp = (req) => {
    if (config.trustProxy) { const x = String(req.headers['x-forwarded-for'] || '').split(',')[0].trim(); if (x) return x; }
    return req.socket.remoteAddress || 'unknown';
  };

  const readBody = (req) => new Promise((resolve, reject) => {
    let size = 0; let tooLarge = false; const chunks = [];
    req.on('data', (c) => {
      if (tooLarge) return;
      size += c.length;
      if (size > config.maxBodyBytes) { tooLarge = true; reject(Object.assign(new Error('too large'), { status: 413 })); return; }
      chunks.push(c);
    });
    req.on('end', () => resolve(Buffer.concat(chunks).toString('utf8')));
    req.on('error', reject);
  });

  /** Counts this send against every limit it falls under, or returns false (and counts nothing) when one is full. */
  function allow(scopes) {
    const day = new Date(now()).toISOString().slice(0, 10);
    for (const k of counts.keys()) if (!k.startsWith(day)) counts.delete(k);
    for (const [scope, limit] of scopes) if ((counts.get(`${day}|${scope}`) ?? 0) >= limit) return false;
    for (const [scope] of scopes) counts.set(`${day}|${scope}`, (counts.get(`${day}|${scope}`) ?? 0) + 1);
    return true;
  }

  async function handle(req, res) {
    if (req.method !== 'POST') return send(res, 405, { error: 'Method not allowed' });
    const caller = callerOf(req);
    if (!caller) return send(res, 401, { error: 'Missing or invalid token' });
    const problem = feedbackSetupProblem(config);
    if (problem) return send(res, 503, { error: problem });
    let body;
    try { body = JSON.parse(await readBody(req)); }
    catch (e) {
      if (e.status === 413) { res.on('finish', () => req.destroy()); return send(res, 413, { error: 'Request too large' }, { connection: 'close' }); }
      return send(res, 400, { error: 'Body must be JSON' });
    }
    const checked = cleanFeedback(body, config);
    if (checked.error) return send(res, 400, { error: checked.error });
    const f = checked.value;
    const scopes = [['all', config.dailyCap], [`device:${f.deviceId}`, config.perDevicePerDay], [`ip:${clientIp(req)}`, config.perIpPerDay]];
    if (caller.startsWith('biz:')) scopes.push([caller, config.perDevicePerDay]);
    if (!allow(scopes)) return send(res, 429, { error: 'Too much feedback today. Please try again tomorrow.' });
    try {
      const r = await fetchImpl(config.emailUrl, { method: 'POST', headers: { 'content-type': 'application/json', authorization: `Bearer ${config.resendKey}` }, body: JSON.stringify(feedbackEmail(f, config)) });
      if (!r.ok) { log(`feedback: provider rejected (${r.status})`); return send(res, 502, { error: 'The email provider did not accept the message. Try again later.' }); }
    } catch {
      log('feedback: provider unreachable');
      return send(res, 502, { error: 'Could not reach the email provider. Try again later.' });
    }
    log(`feedback: sent kind=${f.kind} screenshot=${f.screenshot ? 1 : 0}`);      // never the message, address or device id
    return send(res, 202, { ok: true });
  }

  return {
    matches(rawUrl) { return (rawUrl || '').split('?')[0].replace(/\/+$/, '') === '/v1/feedback'; },
    handle(req, res) { handle(req, res).catch(() => send(res, 500, { error: 'Internal error' })); },
    /** For tests: today's counts. */
    _counts: () => counts,
  };
}

