// POST /v1/crash: crash and freeze reports from the app (Apple's MetricKit diagnostics, plus "closed while open"),
// emailed in short to SUPPORT_EMAIL through the same email provider (Resend) as feedback. Mirrors feedback.mjs.
//
// What a report holds: the kind of failure, a one-line summary, the top frames of the failing thread, the app version,
// system version, device model, for a close-while-open the screen name, and MetricKit's JSON already cleaned on the
// phone to call stacks and metadata (Sources/RidgelineCore/CrashReports.swift). No business data. The app also sends
// a random device id it made, only for the per-device limit; it is never stored, logged or emailed.
//
// Kept: the latest CRASH_KEEP reports (default 200) for up to 30 days, in CRASH_DATA_FILE when set, otherwise in memory.
// Emailed: one email per crash signature (kind, failure, top frames, app version) per CRASH_DEDUPE_HOURS, and at most
// CRASH_EMAIL_DAILY_CAP emails a day for the whole server. Repeats are counted and reported in the next email.
// Without email settings, reports are still accepted and kept, so the app does not retry them for nothing.
import crypto from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import { cleanSupportEmail } from './legal.mjs';

export const CRASH_KINDS = { crash: 'Crash', hang: 'Hang', cpuException: 'CPU exception', diskWriteException: 'Disk write exception', uncleanExit: 'Unexpected exit' };
const DEVICE_RE = /^[A-Za-z0-9-]{8,64}$/;
const KEEP_DAYS = 30;
const MAX_FRAMES = 12;

export function loadCrashConfig(env = process.env) {
  const num = (v, d) => (v !== undefined && v !== '' && Number.isFinite(Number(v)) ? Number(v) : d);
  const list = (v) => (v || '').split(',').map((t) => t.trim()).filter(Boolean);
  return {
    appTokens: [...list(env.PORTAL_APP_TOKENS), ...list(env.AI_APP_TOKENS)],
    ownerTokens: list(env.API_TOKENS),
    supportEmail: cleanSupportEmail(env.SUPPORT_EMAIL),
    resendKey: env.RESEND_API_KEY || '',
    emailUrl: env.EMAIL_API_URL || 'https://api.resend.com/emails',
    fromEmail: env.FROM_EMAIL || '',
    perDevicePerDay: num(env.CRASH_PER_DEVICE_DAY, 20),
    perIpPerDay: num(env.CRASH_PER_IP_DAY, 60),
    dailyCap: num(env.CRASH_DAILY_CAP, 2000),                 // reports accepted a day, whole server
    emailDailyCap: num(env.CRASH_EMAIL_DAILY_CAP, 50),        // emails a day, whole server
    dedupeHours: num(env.CRASH_DEDUPE_HOURS, 24),
    keep: num(env.CRASH_KEEP, 200),
    dataFile: env.CRASH_DATA_FILE || '',
    maxBodyBytes: num(env.CRASH_MAX_BODY_BYTES, 262_144),
    trustProxy: env.TRUST_PROXY === '1',
  };
}

/** Why crash reports cannot be emailed, in words for the server's owner, or '' when they can. They are kept either way. */
export function crashEmailProblem(config) {
  const missing = [];
  if (!config.supportEmail) missing.push('SUPPORT_EMAIL');
  if (!config.resendKey) missing.push('RESEND_API_KEY');
  if (!config.fromEmail) missing.push('FROM_EMAIL');
  return missing.length ? `Crash reports are kept but not emailed: set ${missing.join(', ')}.` : '';
}

const digest = (s) => crypto.createHash('sha256').update(s).digest();
const oneLine = (v, max) => (typeof v === 'string' ? v.replace(/[\u0000-\u001f\u007f]/g, ' ').replace(/\s+/g, ' ').trim().slice(0, max) : '');

// The phone already reduces MetricKit's JSON to call stacks and metadata. The server checks again before keeping or
// emailing it, so a report from an old or modified app never carries personal details: email addresses, phone
// numbers, long tokens and keys, and web addresses are replaced, keys are limited to plain names, and the depth, size
// and number of values are capped.
const SCRUB_MAX_DEPTH = 24;
const SCRUB_MAX_NODES = 20_000;
const SCRUB_MAX_STRING = 500;
const UUID_ONLY_RE = /^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$/;
const SAFE_KEY_RE = /^[A-Za-z0-9_.\- ]{1,80}$/;
const SCRUB_PATTERNS = [
  [/[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}/g, '[email]'],
  [/\b(?:https?|ftp):\/\/\S+/gi, '[url]'],
  [/\beyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]*/g, '[token]'],
  [/\b(?:sk|pk|rk|whsec|re|sb)[-_][A-Za-z0-9_-]{8,}/g, '[token]'],
  [/[A-Za-z0-9+/_-]{32,}={0,2}/g, (m) => (UUID_ONLY_RE.test(m) ? m : '[token]')],   // binary UUIDs stay for symbolication
  [/\+?\(?\d{3}\)?[\s.-]?\d{3}[\s.-]?\d{4}\b/g, '[phone]'],
];

/** The diagnostic JSON with personal details replaced. Never throws; returns a plain object. */
export function scrubDiagnostic(value) {
  let nodes = 0;
  const text = (s) => {
    let out = s.slice(0, SCRUB_MAX_STRING);
    for (const [re, mark] of SCRUB_PATTERNS) out = out.replace(re, mark);
    return out;
  };
  const walk = (v, depth) => {
    if (++nodes > SCRUB_MAX_NODES || depth > SCRUB_MAX_DEPTH) return null;
    if (typeof v === 'string') return text(v);
    if (typeof v === 'number') return Number.isFinite(v) ? v : null;
    if (typeof v === 'boolean' || v === null) return v;
    if (Array.isArray(v)) return v.slice(0, 2000).map((x) => walk(x, depth + 1));
    if (typeof v === 'object') {
      const out = Object.create(null);
      for (const [k, x] of Object.entries(v)) {
        if (!SAFE_KEY_RE.test(k) || k === '__proto__' || k === 'constructor' || k === 'prototype') continue;
        out[k] = walk(x, depth + 1);
      }
      return { ...out };
    }
    return null;
  };
  const cleaned = walk(value, 0);
  return cleaned && typeof cleaned === 'object' && !Array.isArray(cleaned) ? cleaned : {};
}

/** Checks the app's JSON. Returns { error } or { value } with only the known, cleaned fields. */
export function cleanCrash(body, now = Date.now()) {
  if (!body || typeof body !== 'object' || Array.isArray(body)) return { error: 'Body must be a JSON object' };
  if (typeof body.deviceId !== 'string' || !DEVICE_RE.test(body.deviceId)) return { error: 'deviceId is missing' };
  if (!Object.hasOwn(CRASH_KINDS, body.kind)) return { error: `kind must be one of ${Object.keys(CRASH_KINDS).join(', ')}` };
  if (body.topFrames !== undefined && !Array.isArray(body.topFrames)) return { error: 'topFrames must be a list' };
  const topFrames = (body.topFrames || []).filter((f) => typeof f === 'string').slice(0, MAX_FRAMES).map((f) => oneLine(f, 200)).filter(Boolean);
  let diagnostic = null;
  if (body.diagnostic !== undefined && body.diagnostic !== null) {
    if (typeof body.diagnostic !== 'object' || Array.isArray(body.diagnostic)) return { error: 'diagnostic must be a JSON object' };
    diagnostic = scrubDiagnostic(body.diagnostic);
  }
  const t = typeof body.occurredAt === 'string' ? Date.parse(body.occurredAt) : NaN;
  const occurredAt = new Date(Number.isFinite(t) && t <= now + 86_400_000 ? t : now).toISOString();
  return { value: {
    deviceId: body.deviceId, kind: body.kind,
    summary: oneLine(body.summary, 300) || CRASH_KINDS[body.kind],
    appVersion: oneLine(body.appVersion, 40) || 'unknown', osVersion: oneLine(body.osVersion, 60) || 'unknown',
    deviceModel: oneLine(body.deviceModel, 40) || 'unknown', screen: oneLine(body.screen, 60),
    topFrames, occurredAt, diagnostic,
  } };
}

/** The same failure in the same app version: kind, the summary's first part and the top five frames. */
export function crashSignature(r) {
  const head = r.summary.split(',')[0].trim();
  return crypto.createHash('sha256').update([r.kind, r.appVersion, head, ...r.topFrames.slice(0, 5)].join('\n')).digest('hex').slice(0, 12);
}

/** The short email to support, with the cleaned MetricKit JSON attached when there is one. */
export function crashEmail(r, info, config) {
  const lines = [
    `${CRASH_KINDS[r.kind]} reported by the Ridgeline Ops app`,
    '',
    r.summary,
    '',
    `App version: ${r.appVersion}`,
    `System: ${r.osVersion}`,
    `Device: ${r.deviceModel}`,
    `When: ${r.occurredAt}`,
  ];
  if (r.screen) lines.push(`Screen: ${r.screen}`);
  lines.push(`Signature: ${info.signature}`);
  if (info.suppressed > 0) lines.push(`Also seen ${info.suppressed} more time${info.suppressed === 1 ? '' : 's'} since the last email about it.`);
  lines.push('', 'Top frames (failing thread, innermost first):');
  lines.push(...(r.topFrames.length ? r.topFrames.map((f, i) => `${String(i).padStart(2)}  ${f}`) : ['  (none in this report)']));
  lines.push('', '---',
    'Offsets are from the start of each binary. To symbolicate an app frame: atos -arch arm64 -o RidgelineOps.app.dSYM/Contents/Resources/DWARF/RidgelineOps -l 0x100000000 <0x100000000 + offset>.',
    'The same crashes also reach App Store Connect (TestFlight, Crashes) and the Xcode Organizer, symbolicated.',
    'The report holds no business data: no client names, addresses, notes or positions.');
  const payload = { from: config.fromEmail, to: [config.supportEmail], subject: `[Crash] ${CRASH_KINDS[r.kind]} in ${r.appVersion}: ${oneLine(r.summary, 80)}`, text: lines.join('\n') };
  if (r.diagnostic) payload.attachments = [{ filename: `metrickit-${info.signature}.json`, content: Buffer.from(JSON.stringify(r.diagnostic, null, 1)).toString('base64') }];
  return payload;
}

export function createCrash(config, deps = {}) {
  const fetchImpl = deps.fetch ?? fetch;
  const now = deps.now ?? (() => Date.now());
  const log = deps.log ?? ((l) => console.log(l));
  const companyForKey = deps.companyForKey ?? (() => null);
  const tokenDigests = [...config.appTokens, ...config.ownerTokens].map(digest);
  const counts = new Map();          // "<yyyy-mm-dd>|<scope>" -> count; only today's are kept
  const signatures = new Map();      // signature -> { lastEmailAt, suppressed }
  let reports = loadReports();

  function loadReports() {
    if (!config.dataFile) return [];
    try { const saved = JSON.parse(fs.readFileSync(config.dataFile, 'utf8')); return Array.isArray(saved) ? saved : []; }
    catch { return []; }
  }

  function saveReports() {
    if (!config.dataFile) return;
    try {
      fs.mkdirSync(path.dirname(config.dataFile), { recursive: true });
      const tmp = `${config.dataFile}.tmp`;
      fs.writeFileSync(tmp, JSON.stringify(reports));
      fs.renameSync(tmp, config.dataFile);
    } catch { log('crash: could not save reports'); }
  }

  function store(record) {
    const cutoff = now() - KEEP_DAYS * 86_400_000;
    reports = reports.filter((r) => Date.parse(r.receivedAt) >= cutoff);
    reports.push(record);
    if (reports.length > config.keep) reports = reports.slice(reports.length - Math.max(config.keep, 0));
    saveReports();
  }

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

  const today = () => new Date(now()).toISOString().slice(0, 10);

  /** Counts this report against every limit it falls under, or returns false (and counts nothing) when one is full. */
  function allow(scopes) {
    const day = today();
    for (const k of counts.keys()) if (!k.startsWith(day)) counts.delete(k);
    for (const [scope, limit] of scopes) if ((counts.get(`${day}|${scope}`) ?? 0) >= limit) return false;
    for (const [scope] of scopes) counts.set(`${day}|${scope}`, (counts.get(`${day}|${scope}`) ?? 0) + 1);
    return true;
  }

  /** Whether this signature should be emailed now: not emailed within the dedupe window and under the daily cap. */
  function shouldEmail(signature) {
    const t = now();
    const seen = signatures.get(signature);
    if (seen && t - seen.lastEmailAt < config.dedupeHours * 3_600_000) { seen.suppressed += 1; return null; }
    if (crashEmailProblem(config)) return null;
    const key = `${today()}|emails`;
    if ((counts.get(key) ?? 0) >= config.emailDailyCap) { if (seen) seen.suppressed += 1; else signatures.set(signature, { lastEmailAt: -Infinity, suppressed: 1 }); return null; }
    counts.set(key, (counts.get(key) ?? 0) + 1);
    const suppressed = seen ? seen.suppressed : 0;
    signatures.set(signature, { lastEmailAt: t, suppressed: 0 });
    if (signatures.size > 5000) signatures.delete(signatures.keys().next().value);
    return { suppressed };
  }

  async function handle(req, res) {
    if (req.method !== 'POST') return send(res, 405, { error: 'Method not allowed' });
    const caller = callerOf(req);
    if (!caller) return send(res, 401, { error: 'Missing or invalid token' });
    let body;
    try { body = JSON.parse(await readBody(req)); }
    catch (e) {
      if (e.status === 413) { res.on('finish', () => req.destroy()); return send(res, 413, { error: 'Request too large' }, { connection: 'close' }); }
      return send(res, 400, { error: 'Body must be JSON' });
    }
    const checked = cleanCrash(body, now());
    if (checked.error) return send(res, 400, { error: checked.error });
    const r = checked.value;
    const scopes = [['all', config.dailyCap], [`device:${r.deviceId}`, config.perDevicePerDay], [`ip:${clientIp(req)}`, config.perIpPerDay]];
    if (caller.startsWith('biz:')) scopes.push([caller, config.perDevicePerDay]);
    if (!allow(scopes)) return send(res, 429, { error: 'Too many crash reports today. Try again tomorrow.' });

    const signature = crashSignature(r);
    const { deviceId, ...kept } = r;                          // the device id is only for the limit
    store({ ...kept, signature, receivedAt: new Date(now()).toISOString() });
    const email = shouldEmail(signature);
    let emailed = 0;
    if (email) {
      try {
        const reply = await fetchImpl(config.emailUrl, { method: 'POST', headers: { 'content-type': 'application/json', authorization: `Bearer ${config.resendKey}` }, body: JSON.stringify(crashEmail(r, { signature, suppressed: email.suppressed }, config)) });
        if (reply.ok) emailed = 1;
        else { log(`crash: provider rejected (${reply.status})`); signatures.delete(signature); }
      } catch {
        log('crash: provider unreachable');
        signatures.delete(signature);                          // let the next report of it try again
      }
    }
    log(`crash: kind=${r.kind} sig=${signature} emailed=${emailed}`);      // never the device id
    return send(res, 202, { ok: true, signature });           // kept even when the email failed: the app need not resend
  }

  return {
    matches(rawUrl) { return (rawUrl || '').split('?')[0].replace(/\/+$/, '') === '/v1/crash'; },
    handle(req, res) { handle(req, res).catch(() => send(res, 500, { error: 'Internal error' })); },
    /** For tests and the owner: the kept reports, oldest first. */
    reports: () => reports,
    _counts: () => counts,
  };
}
