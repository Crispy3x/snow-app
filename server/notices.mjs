// Automatic customer emails (Ridgeline Ops Pro, phase 6): "On my way", the service report after a visit, and payment
// reminders. Sent from this server through Resend, within the same daily limits as every other email (EMAIL_DAILY_CAP for
// the server, PORTAL_COMPANY_EMAIL_DAILY_CAP per business). Each notice has a key and is never sent twice.
//
// Who gets them: the app sends, per client page, the client's email address, their unsubscribe token (the same token as
// email blasts, blast.mjs) and first name, but only for clients who agreed to email, did not ask to stop and were not
// switched off one by one (PUT /v1/portal/client-data, history.mjs). Each business turns each kind on or off. The address is
// kept encrypted (AES-256-GCM, key from NOTICE_KEY, or from API_TOKENS when that is not set) and is replaced or removed with
// every update from the app; it is deleted with the page or the business. Every email has a one-click unsubscribe link,
// which stops emails only (the client page stays open) and can be undone from the page it leads to (blast.mjs).
//
// When:
//   On my way    a crew phone's live arrival times say a property is the next stop (PUT /v1/portal/eta, stopsAhead 0, at most
//                90 minutes away), or Drive mode reaches it, or the crew taps the button (POST /v1/portal/notices/on-my-way).
//                Once per property per storm or route day.
//   Report       after a visit is marked done (PUT /v1/portal/history), once its verified weather is in or REPORT_DELAY
//                minutes passed. With office review on, it waits as "pending" until the office sends or skips it.
//   Reminders    3 days before the due date, on the due date, and 7, 14 and 30 days after, between 9 AM and 6 PM in the
//                business's time zone. Not for paid invoices, not while the app's invoice data is over 3 days old, not within
//                5 days of a reminder sent from the app, and for invoices paid automatically by saved card not until the
//                charge was tried.
// Owner API (business key; crew keys only for on-my-way):
//   GET  /v1/portal/notices/status    GET /v1/portal/notices/reports    POST /v1/portal/notices/reports/send { ids | all }
//   POST /v1/portal/notices/reports/skip { ids }    GET /v1/portal/notices/log?after=<cursor>
import crypto from 'node:crypto';

const DAY = 86_400_000;
const HOUR = 3_600_000;
const MIN = 60_000;
const REF_RE = /^[A-Za-z0-9-]{8,64}$/;
const TOKEN_RE = /^[A-Za-z0-9_-]{22,64}$/;
const UNSUB_RE = /^[A-Za-z0-9]{22,64}$/;
export const ON_MY_WAY_MAX_MINUTES = 90;
export const REPORT_DELAY_MINUTES = 20;
export const REPORT_WEATHER_GRACE_MINUTES = 2;     // after the weather arrives: time for the photos to upload
export const REPORT_PENDING_DAYS = 7;
export const STALE_DATA_DAYS = 3;
export const MANUAL_REMINDER_GAP_DAYS = 5;
export const REMINDER_HOURS = [9, 18];             // local time: from 9:00, before 18:00
const SENT_KEEP_DAYS = 400;
const LOG_KEEP_DAYS = 120;
const MAX_LOG = 5000;
const KINDS = ['onMyWay', 'report', 'reminder'];

/** The reminder due for an invoice on `today` (both yyyy-MM-dd), or null. Each stage has a window, so a stage that was
 *  missed (the app was not set up yet, or the reminder switch was off) is not sent late. */
export function reminderStage(dueDate, today) {
  if (!/^\d{4}-\d{2}-\d{2}$/.test(String(dueDate)) || !/^\d{4}-\d{2}-\d{2}$/.test(String(today))) return null;
  const d = Math.round((Date.parse(`${today}T00:00:00Z`) - Date.parse(`${dueDate}T00:00:00Z`)) / DAY);
  if (!Number.isFinite(d)) return null;
  if (d >= -3 && d <= -1) return 'dueSoon';
  if (d === 0) return 'dueToday';
  if (d >= 7 && d < 14) return 'overdue7';
  if (d >= 14 && d < 30) return 'overdue14';
  if (d >= 30 && d < 45) return 'overdue30';
  return null;
}

/** "2026-12-08" and the hour in a time zone. */
export function localDay(ms, timeZone) {
  const parts = Object.fromEntries(new Intl.DateTimeFormat('en-CA', { timeZone, year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit', hourCycle: 'h23' })
    .formatToParts(new Date(ms)).map((p) => [p.type, p.value]));
  return { day: `${parts.year}-${parts.month}-${parts.day}`, hour: Number(parts.hour) };
}

/** A key for encrypting stored addresses, or null when the server has no secret to derive it from. */
export function noticeKeyFrom(env) {
  const secret = env.NOTICE_KEY || env.API_TOKENS || '';
  return secret ? crypto.createHash('sha256').update(`ridgeline-notice-email|${secret}`).digest() : null;
}

export function encryptText(key, text) {
  const iv = crypto.randomBytes(12);
  const c = crypto.createCipheriv('aes-256-gcm', key, iv);
  const ct = Buffer.concat([c.update(text, 'utf8'), c.final()]);
  return Buffer.concat([iv, c.getAuthTag(), ct]).toString('base64url');
}

export function decryptText(key, blob) {
  try {
    const b = Buffer.from(String(blob), 'base64url');
    if (b.length < 29) return null;
    const d = crypto.createDecipheriv('aes-256-gcm', key, b.subarray(0, 12));
    d.setAuthTag(b.subarray(12, 28));
    return Buffer.concat([d.update(b.subarray(28)), d.final()]).toString('utf8');
  } catch { return null; }
}

/** A plain, light email that reads well in every mail app: a heading, lines, a table of facts, photos and one button. */
export function emailHtml({ company, heading, lines = [], facts = [], photos = [], button = null, note = '', footer = [] }, esc) {
  const row = (k, v) => `<tr><td style="padding:6px 12px 6px 0;color:#5b6b7e;vertical-align:top;white-space:nowrap">${esc(k)}</td><td style="padding:6px 0;color:#14202e">${esc(v)}</td></tr>`;
  let h = `<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width"><meta name="color-scheme" content="light"><title>${esc(heading)}</title></head>`
    + `<body style="margin:0;background:#f2f2f7;font-family:-apple-system,BlinkMacSystemFont,'Segoe UI',Helvetica,Arial,sans-serif;color:#14202e">`
    + '<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="background:#f2f2f7"><tr><td align="center" style="padding:24px 12px">'
    + '<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="max-width:560px;background:#ffffff;border-radius:18px"><tr><td style="padding:24px">'
    + `<p style="margin:0 0 4px;font-size:14px;color:#5b6b7e">${esc(company)}</p><h1 style="margin:0 0 14px;font-size:24px;line-height:1.2">${esc(heading)}</h1>`;
  for (const l of lines) h += `<p style="margin:0 0 12px;font-size:16px;line-height:1.45">${esc(l)}</p>`;
  if (facts.length) h += `<table role="presentation" cellpadding="0" cellspacing="0" style="margin:4px 0 14px;font-size:15px;line-height:1.4">${facts.map(([k, v]) => row(k, v)).join('')}</table>`;
  if (photos.length) {
    h += '<table role="presentation" cellpadding="0" cellspacing="0" style="margin:0 0 14px"><tr>';
    photos.forEach((p, i) => {
      if (i && i % 2 === 0) h += '</tr><tr>';
      h += `<td style="padding:0 8px 8px 0;vertical-align:top"><a href="${esc(p.href)}"><img src="${esc(p.src)}" alt="${esc(p.alt)}" width="240" style="display:block;width:240px;max-width:100%;height:auto;border-radius:10px;border:0"></a>`
        + `<div style="font-size:13px;color:#5b6b7e;padding-top:4px">${esc(p.label)}</div></td>`;
    });
    h += '</tr></table>';
  }
  if (button) h += `<p style="margin:6px 0 16px"><a href="${esc(button.href)}" style="display:inline-block;background:#0066cc;color:#ffffff;text-decoration:none;font-weight:700;padding:12px 20px;border-radius:999px">${esc(button.label)}</a></p>`;
  if (note) h += `<p style="margin:0 0 4px;font-size:14px;color:#5b6b7e;line-height:1.4">${esc(note)}</p>`;
  h += '</td></tr></table>';
  if (footer.length) h += `<p style="max-width:560px;margin:14px auto 0;font-size:12px;color:#5b6b7e;line-height:1.5">${footer.map((f) => (f.href ? `<a href="${esc(f.href)}" style="color:#5b6b7e">${esc(f.text)}</a>` : esc(f.text))).join(' ')}</p>`;
  return `${h}</td></tr></table></body></html>`;
}

export function createNotices({ config, companyEmailCap = () => config.companyEmailDailyCap, getState, save, now, fetchImpl, log, emailDaily, sendJson, jsonBody, escapeHtml, cleanText, isValidEmail, cleanTimeZone, history }) {
  const key = config.noticeKey || null;
  const base = () => (config.publicUrl || '').replace(/\/+$/, '');
  const emailReady = () => Boolean(key && config.resendKey && config.fromEmail && base());
  const st = () => {
    const s = getState();
    if (!s.notices || typeof s.notices !== 'object' || Array.isArray(s.notices)) s.notices = {};
    const n = s.notices;
    for (const k of ['biz', 'sent', 'reports']) if (!n[k] || typeof n[k] !== 'object' || Array.isArray(n[k])) n[k] = {};
    if (!Array.isArray(n.log)) n.log = [];
    if (!Number.isInteger(n.seq)) n.seq = n.log.reduce((m, e) => Math.max(m, e.seq || 0), 0);
    return n;
  };
  const scopeOf = (auth) => (auth.owner ? '' : auth.company);
  const bizOf = (scope) => st().biz[scope] || null;
  const snapshots = () => getState().snapshots;
  const settingsClean = (v) => ({ onMyWay: v?.onMyWay === true, report: v?.report === true, reportReview: v?.reportReview !== false, reminders: v?.reminders === true,
    sharePhotos: v?.sharePhotos !== false });

  function addLog(scope, e) {
    const n = st();
    n.seq += 1;
    n.log.push({ seq: n.seq, owner: scope, at: new Date(now()).toISOString(), ...e });
    if (n.log.length > MAX_LOG) n.log.splice(0, n.log.length - MAX_LOG);
  }

  function purge(t, companies) {
    const n = st();
    for (const [k, at] of Object.entries(n.sent)) if (typeof at !== 'number' || t - at > SENT_KEEP_DAYS * DAY) delete n.sent[k];
    n.log = n.log.filter((e) => t - Date.parse(e.at) <= LOG_KEEP_DAYS * DAY && (!e.owner || companies[e.owner]));
    for (const [id, r] of Object.entries(n.reports)) if (t - r.createdAt > 30 * DAY || (r.owner && !companies[r.owner])) delete n.reports[id];
    for (const scope of Object.keys(n.biz)) {
      if (scope && !companies[scope]) { delete n.biz[scope]; continue; }
      const b = n.biz[scope];
      for (const token of Object.keys(b.contacts || {})) if (!snapshots()[token]) delete b.contacts[token];
    }
  }

  function removeBusiness(id) {
    const n = st();
    delete n.biz[id];
    for (const [rid, r] of Object.entries(n.reports)) if (r.owner === id) delete n.reports[rid];
    n.log = n.log.filter((e) => e.owner !== id);
    for (const k of Object.keys(n.sent)) if (k.split('|')[1] === id) delete n.sent[k];
  }

  function removePages(tokens) {
    const n = st();
    for (const b of Object.values(n.biz)) for (const t of tokens) delete (b.contacts || {})[t];
    for (const [id, r] of Object.entries(n.reports)) if (tokens.has(r.token)) delete n.reports[id];
  }

  /** The client page (/c/<token>) whose contact uses this unsubscribe token, for the unsubscribe page; null if none. */
  function pageForUnsub(unsub, owner) {
    const b = st().biz[owner];
    if (!b || !b.contacts) return null;
    for (const [token, c] of Object.entries(b.contacts)) {
      const snap = snapshots()[token];
      if (c.u === unsub && snap && (snap.owner || '') === owner) return `/c/${token}`;
    }
    return null;
  }

  /** From PUT /v1/portal/client-data: the business's switches and its contacts (full replace). Returns how many were kept. */
  function setBusiness(scope, { company, timeZone, settings, contacts }) {
    const n = st();
    const old = n.biz[scope] || {};
    const b = { company: company || old.company || '', timeZone: cleanTimeZone(timeZone), settings: settingsClean(settings), contacts: {}, updatedAt: now() };
    let kept = 0;
    if (key) {
      for (const [token, c] of Object.entries(contacts || {})) {
        if (!c || !isValidEmail(c.email) || !UNSUB_RE.test(String(c.unsub || ''))) continue;
        // Keep the same ciphertext while the address is unchanged, so the saved file does not churn.
        const prev = old.contacts && old.contacts[token];
        const e = prev && decryptText(key, prev.e) === c.email ? prev.e : encryptText(key, c.email);
        b.contacts[token] = { e, u: c.unsub, n: cleanText(c.name, 40).split(' ')[0] || '' };
        kept++;
      }
    }
    n.biz[scope] = b;
    // A switch turned off stops what was waiting for it.
    for (const r of Object.values(n.reports)) {
      if (r.owner === scope && (r.status === 'waiting' || r.status === 'pending') && (!b.settings.report || !b.contacts[r.token])) r.status = 'off';
    }
    return { contacts: kept, emailReady: emailReady() };
  }

  // ---- sending
  function roomFor(scope) {
    const day = new Date(now()).toISOString().slice(0, 10);
    const used = emailDaily.get(day) ?? 0;
    if (used >= config.emailDailyCap) return false;
    if (scope && (emailDaily.get(`${day}|${scope}`) ?? 0) >= companyEmailCap(scope)) return false;
    return true;
  }
  function countSent(scope) {
    const day = new Date(now()).toISOString().slice(0, 10);
    emailDaily.set(day, (emailDaily.get(day) ?? 0) + 1);
    if (scope) emailDaily.set(`${day}|${scope}`, (emailDaily.get(`${day}|${scope}`) ?? 0) + 1);
    for (const k of emailDaily.keys()) if (!k.startsWith(day)) emailDaily.delete(k);
  }

  /**
   * Sends one notice. `build(contact, snap, biz)` returns { subject, lines, facts, photos, button, note } or null (nothing
   * to say any more). Answers 'sent', 'duplicate', 'nocontact', 'unsubscribed', 'limited', 'failed', 'off' or 'notready'.
   * The key is taken before the provider is called, so two triggers at once still send one email.
   */
  async function deliver(scope, token, kind, noticeKey, build, logExtra = {}) {
    const n = st();
    if (!emailReady()) return 'notready';
    if (n.sent[noticeKey]) return 'duplicate';
    const biz = bizOf(scope);
    const snap = snapshots()[token];
    const contact = biz && biz.contacts[token];
    if (!snap || (snap.owner || '') !== scope || !contact) return 'nocontact';
    const unsubs = getState().unsubs || (getState().unsubs = {});
    const u = unsubs[contact.u];
    if (u && u.owner !== scope) return 'nocontact';
    if (u && u.out) { n.sent[noticeKey] = now(); addLog(scope, { token, kind, status: 'unsubscribed', ...logExtra }); save(); return 'unsubscribed'; }
    if (!roomFor(scope)) return 'limited';
    const to = decryptText(key, contact.e);
    if (!to || !isValidEmail(to)) return 'nocontact';
    const msg = build(contact, snap, biz);
    if (!msg) return 'off';
    n.sent[noticeKey] = now();
    const company = biz.company || snap.company || 'Your service provider';
    const unsubUrl = `${base()}/u/${contact.u}`;
    const footer = [{ text: `You get these emails from ${company} about ${snap.label}.` }, { text: 'Unsubscribe', href: unsubUrl }];
    const subject = cleanText(msg.subject, 150);
    const text = [`${company}`, '', msg.heading, '', ...msg.lines, '', ...msg.facts.map(([k, v]) => `${k}: ${v}`),
      ...(msg.photos.length ? ['', `Photos: ${msg.photos[0].href}`] : []), ...(msg.button ? ['', `${msg.button.label}: ${msg.button.href}`] : []),
      ...(msg.note ? ['', msg.note] : []), '', '--', footer[0].text, `Unsubscribe with one click: ${unsubUrl}`].join('\n');
    const payload = { from: config.fromEmail, to: [to], subject, text, html: emailHtml({ company, ...msg, footer }, escapeHtml),
      headers: { 'List-Unsubscribe': `<${unsubUrl}>`, 'List-Unsubscribe-Post': 'List-Unsubscribe=One-Click' } };
    if (config.replyTo) payload.reply_to = config.replyTo;
    let ok = false;
    try {
      const r = await fetchImpl(config.emailUrl, { method: 'POST', headers: { 'content-type': 'application/json', authorization: `Bearer ${config.resendKey}` }, body: JSON.stringify(payload) });
      ok = Boolean(r && r.ok);
    } catch { ok = false; }
    if (!ok) { delete n.sent[noticeKey]; addLog(scope, { token, kind, status: 'failed', subject, ...logExtra }); save(); return 'failed'; }
    n.sent[noticeKey] = now();
    countSent(scope);
    // The unsubscribe page needs to know the token (the same store email blasts use).
    if (!u) unsubs[contact.u] = { owner: scope, at: now(), c: company };
    else u.at = now();
    addLog(scope, { token, kind, status: 'sent', subject, ...logExtra });
    save();
    log(`notice: ${kind} sent`);              // never the address
    return 'sent';
  }

  const pageUrl = (token, hash = '') => `${base()}/c/${token}${hash}`;
  const fmt = (ms, tz, opts) => new Intl.DateTimeFormat('en-US', { timeZone: tz, ...opts }).format(new Date(ms)).replace(/[  ]/g, ' ');
  const clock = (ms, tz) => fmt(ms, tz, { hour: 'numeric', minute: '2-digit' });
  const dayText = (ms, tz) => fmt(ms, tz, { weekday: 'short', month: 'short', day: 'numeric' });
  const hello = (c) => (c.n ? `Hi ${c.n},` : 'Hello,');

  // ---- on my way
  /** The crew is heading to this page's property. Sent at most once per page per storm or route day. */
  async function onMyWay(scope, token, { arrival = null, timeZone = null } = {}) {
    const biz = bizOf(scope);
    const snap = snapshots()[token];
    if (!biz || !biz.settings.onMyWay || !snap || (snap.owner || '') !== scope || !biz.contacts[token]) return 'off';
    const t = now();
    const tz = timeZone ? cleanTimeZone(timeZone) : biz.timeZone;
    if (Number.isFinite(arrival) && (arrival - t > ON_MY_WAY_MAX_MINUTES * MIN || arrival < t - 10 * MIN)) return 'off';
    const period = snap.stormId || `day-${localDay(t, tz).day}`;
    return deliver(scope, token, 'onMyWay', `omw|${scope}|${token}|${period}`, (c, s) => {
      const lines = [hello(c), `Our crew is on the way to ${s.label}.`];
      const facts = [];
      if (Number.isFinite(arrival)) {
        const min = Math.max(1, Math.round((arrival - t) / MIN));
        facts.push(['Arriving', `around ${clock(arrival, tz)} (about ${min} min)`]);
      }
      return { subject: `On the way to ${s.label}`, heading: 'Our crew is on the way', lines, facts, photos: [],
        button: { href: pageUrl(token), label: 'Watch the truck live' }, note: 'Times can change with traffic and snow. The live page shows the latest.' };
    });
  }

  /** POST /v1/portal/notices/on-my-way { refs, tokens, arrival }: Drive mode reached the stop, or the crew tapped the button. */
  async function postOnMyWay(req, res, auth) {
    const body = await jsonBody(req, res); if (body === undefined) return;
    const scope = scopeOf(auth);
    const refs = Array.isArray(body?.refs) ? body.refs.slice(0, 5).map((r) => String(r).toLowerCase()).filter((r) => REF_RE.test(r)) : [];
    const tokens = new Set(Array.isArray(body?.tokens) ? body.tokens.slice(0, 5).filter((x) => TOKEN_RE.test(String(x))) : []);
    for (const [token, s] of Object.entries(snapshots())) if ((s.owner || '') === scope && s.ref && refs.includes(s.ref)) tokens.add(token);
    const arrival = Number.isFinite(body?.arrival) ? body.arrival : null;
    const results = {};
    for (const token of tokens) {
      const s = snapshots()[token];
      results[token] = s && (s.owner || '') === scope ? await onMyWay(scope, token, { arrival, timeZone: body?.timeZone }) : 'nocontact';
    }
    const values = Object.values(results);
    sendJson(res, 200, { sent: values.filter((v) => v === 'sent').length, already: values.filter((v) => v === 'duplicate').length, results: values });
  }

  // ---- service reports
  const reportId = (scope, token, visitId) => crypto.createHash('sha256').update(`${scope}|${token}|${visitId}`).digest('hex').slice(0, 24);

  /** From PUT /v1/portal/history: a visit was stored (new or changed). Makes or moves on this visit's reports. */
  function visitStored(scope, ref, visit) {
    const biz = bizOf(scope);
    const n = st();
    const t = now();
    for (const [token, s] of Object.entries(snapshots())) {
      if ((s.owner || '') !== scope || s.ref !== ref) continue;
      const id = reportId(scope, token, visit.id);
      const r = n.reports[id];
      if (r) {
        if (visit.hidden || visit.status !== 'done') { if (r.status === 'waiting' || r.status === 'pending') r.status = 'skipped'; continue; }
        if (r.status === 'waiting' && visit.weather) r.readyAt = Math.min(r.readyAt, t + REPORT_WEATHER_GRACE_MINUTES * MIN);
        continue;
      }
      if (!biz || !biz.settings.report || !biz.contacts[token] || visit.hidden || visit.status !== 'done') continue;
      const doneAt = visit.doneAt || visit.at;
      if (t - doneAt > 36 * HOUR) continue;                              // an old visit synced late: no report now
      if (n.sent[`rep|${scope}|${token}|${visit.id}`]) continue;
      n.reports[id] = { id, owner: scope, token, ref, visit: visit.id, status: 'waiting', createdAt: t, attempts: 0,
        readyAt: visit.weather ? t + REPORT_WEATHER_GRACE_MINUTES * MIN : Math.max(t, doneAt + config.reportDelayMinutes * MIN) };
    }
    save();
  }

  function reportMessage(r) {
    return (c, s, biz) => {
      const v = history().findVisit(r.owner, r.ref, r.visit);
      if (!v || v.hidden || v.status !== 'done') return null;
      const tz = biz.timeZone;
      const facts = [['Date', dayText(v.at, tz)], ['Time', `${clock(v.at, tz)}${v.doneAt && v.doneAt > v.at ? ` to ${clock(v.doneAt, tz)}` : ''}`]];
      if (v.services.length) facts.push(['Services', v.services.join(', ')]);
      if (v.depth !== null) facts.push(['Snow depth', `${Math.round(v.depth * 10) / 10} in (measured by the crew)`]);
      if (v.materials) facts.push(['Materials', v.materials]);
      if (v.weather) facts.push(['Weather', v.weather]);
      if (v.crew.length) facts.push(['Crew', v.crew.join(', ')]);
      const photos = history().reportPhotos(r.owner, r.ref, r.visit).slice(0, 4).map((p) => ({ src: `${base()}/c/${r.token}/photo/${p.id}.jpg`, href: pageUrl(r.token, '#history'),
        alt: `${p.kind === 'before' ? 'Before' : 'After'} photo`, label: p.kind === 'before' ? 'Before' : 'After' }));
      return { subject: `Service report: ${s.label}, ${dayText(v.at, tz)}`, heading: 'Your property was serviced', lines: [hello(c), `Here is the report for ${s.label}.`],
        facts, photos, button: { href: pageUrl(r.token, '#history'), label: 'See your service history' },
        note: v.weather ? 'Weather is from the National Weather Service (nearest station and grid estimate), not a measurement at your property.' : '' };
    };
  }

  async function sendReport(r) {
    const result = await deliver(r.owner, r.token, 'report', `rep|${r.owner}|${r.token}|${r.visit}`, reportMessage(r), { visit: r.visit });
    if (result === 'sent' || result === 'duplicate' || result === 'unsubscribed') { r.status = 'sent'; r.sentAt = now(); }
    else if (result === 'off' || result === 'nocontact') r.status = 'off';
    else { r.attempts = (r.attempts || 0) + 1; r.readyAt = now() + 30 * MIN; if (r.attempts >= 6) r.status = 'failed'; }
    save();
    return result;
  }

  // ---- payment reminders
  const stageText = { dueSoon: 'is due soon', dueToday: 'is due today', overdue7: 'is 7 days past due', overdue14: 'is 14 days past due', overdue30: 'is 30 days past due' };

  async function runReminders(scope, biz) {
    const t = now();
    const { day, hour } = localDay(t, biz.timeZone);
    if (hour < REMINDER_HOURS[0] || hour >= REMINDER_HOURS[1]) return 0;
    if (t - biz.updatedAt > STALE_DATA_DAYS * DAY) return 0;           // the app has not told us about payments for days
    const stripe = getState().stripe || {};
    let sent = 0;
    for (const [token, s] of Object.entries(snapshots())) {
      if ((s.owner || '') !== scope || !biz.contacts[token]) continue;
      for (const b of s.bills || []) {
        if (b.status === 'Paid' || !b.dueDate) continue;
        const stage = reminderStage(b.dueDate, day);
        if (!stage) continue;
        const payTok = /^\/p\/([A-Za-z0-9_-]{22,64})$/.exec(b.payUrl || '')?.[1];
        if (payTok && stripe.invoices?.[payTok]?.paid) continue;
        if (b.autopay) {
          // Paid by saved card on the due day: no reminder before the charge was tried, and none while it can still go through.
          if (stage === 'dueSoon' || stage === 'dueToday') continue;
          if (payTok && stripe.invoices?.[payTok] && !((stripe.charges?.[payTok]?.attempts || 0) >= 1)) continue;
        }
        if (Number.isFinite(b.lastReminderAt) && t - b.lastReminderAt < MANUAL_REMINDER_GAP_DAYS * DAY) continue;
        const k = `rem|${scope}|${token}|${b.number}|${stage}`;
        if (st().sent[k]) continue;
        const r = await deliver(scope, token, 'reminder', k, (c, snap) => {
          const pay = b.payUrl ? (b.payUrl.startsWith('/') ? `${base()}${b.payUrl}` : b.payUrl) : '';
          const facts = [['Invoice', b.number], ...(b.total ? [['Amount', b.total]] : []), ['Due', b.due ? b.due.replace(/^Due /, '') : b.dueDate], ['Property', snap.label]];
          const overdue = stage.startsWith('overdue');
          return { subject: `Invoice ${b.number} ${stageText[stage]}`, heading: overdue ? 'A friendly reminder' : stage === 'dueToday' ? 'Your invoice is due today' : 'Your invoice is due soon',
            lines: [hello(c), `Invoice ${b.number} for ${snap.label} ${stageText[stage]}.`, 'If you have already paid, thank you, and please ignore this note.'],
            facts, photos: [], button: pay ? { href: pay, label: 'Pay now' } : { href: pageUrl(token, '#invoices'), label: 'See your invoices' },
            note: pay ? `All your invoices: ${pageUrl(token, '#invoices')}` : '' };
        }, { invoice: b.number, stage });
        if (r === 'sent') sent++;
        if (r === 'limited' || r === 'notready') return sent;
      }
    }
    return sent;
  }

  // ---- the timer
  let lastReminderRun = new Map();
  /** One pass: reports that are due, and (at most every 30 minutes per business) reminders. Returns what was done. */
  async function tick() {
    const n = st();
    const t = now();
    const out = { reports: 0, pending: 0, reminders: 0 };
    let changed = false;
    for (const r of Object.values(n.reports)) {
      if (r.status === 'pending' && t - (r.pendingAt || r.createdAt) > REPORT_PENDING_DAYS * DAY) { r.status = 'expired'; changed = true; continue; }
      if (r.status !== 'waiting' || r.readyAt > t) continue;
      const biz = bizOf(r.owner);
      if (!biz || !biz.settings.report || !biz.contacts[r.token]) { r.status = 'off'; changed = true; continue; }
      const v = history().findVisit(r.owner, r.ref, r.visit);
      if (!v || v.hidden) { r.status = 'skipped'; changed = true; continue; }
      if (biz.settings.reportReview) {
        r.status = 'pending'; r.pendingAt = t; out.pending++;
        addLog(r.owner, { token: r.token, kind: 'report', status: 'pending', visit: r.visit });
        continue;
      }
      if ((await sendReport(r)) === 'sent') out.reports++;
    }
    for (const [scope, biz] of Object.entries(n.biz)) {
      if (!biz.settings.reminders) continue;
      if (t - (lastReminderRun.get(scope) || 0) < 30 * MIN) continue;
      lastReminderRun.set(scope, t);
      out.reminders += await runReminders(scope, biz);
    }
    if (out.pending || changed) save();
    return out;
  }

  let timer = null;
  function start() {
    if (timer) return;
    timer = setInterval(() => { tick().catch(() => {}); }, MIN);
    timer.unref?.();
  }

  // ---- owner API
  function status(res, auth) {
    const scope = scopeOf(auth);
    const biz = bizOf(scope);
    const day = new Date(now()).toISOString().slice(0, 10);
    sendJson(res, 200, { emailReady: emailReady(), settings: biz ? biz.settings : settingsClean({}), contacts: biz ? Object.keys(biz.contacts).length : 0,
      pendingReports: Object.values(st().reports).filter((r) => r.owner === scope && r.status === 'pending').length,
      sentToday: scope ? emailDaily.get(`${day}|${scope}`) ?? 0 : emailDaily.get(day) ?? 0, dailyCap: scope ? companyEmailCap(scope) : config.emailDailyCap });
  }

  function pendingList(res, auth) {
    const scope = scopeOf(auth);
    const list = Object.values(st().reports).filter((r) => r.owner === scope && r.status === 'pending').sort((a, b) => a.createdAt - b.createdAt).map((r) => {
      const v = history().findVisit(scope, r.ref, r.visit);
      const s = snapshots()[r.token];
      const tz = bizOf(scope)?.timeZone || 'UTC';
      return { id: r.id, token: r.token, visit: r.visit, label: s?.label || '', readyAt: new Date(r.pendingAt || r.readyAt).toISOString(),
        when: v ? `${dayText(v.at, tz)} ${clock(v.at, tz)}` : '', services: v?.services || [], photos: history().reportPhotos(scope, r.ref, r.visit).length,
        weather: Boolean(v?.weather) };
    });
    sendJson(res, 200, { reports: list });
  }

  async function sendPending(req, res, auth) {
    const body = await jsonBody(req, res); if (body === undefined) return;
    const scope = scopeOf(auth);
    const ids = new Set(Array.isArray(body?.ids) ? body.ids.map(String) : []);
    const list = Object.values(st().reports).filter((r) => r.owner === scope && (r.status === 'pending' || r.status === 'waiting') && (body?.all === true ? r.status === 'pending' : ids.has(r.id)));
    const results = [];
    for (const r of list) {
      const result = await sendReport(r);
      results.push({ id: r.id, result });
      if (result === 'limited' || result === 'notready') break;
    }
    sendJson(res, 200, { sent: results.filter((x) => x.result === 'sent').length, results, limited: results.some((x) => x.result === 'limited') });
  }

  async function skipPending(req, res, auth) {
    const body = await jsonBody(req, res); if (body === undefined) return;
    const scope = scopeOf(auth);
    const ids = new Set(Array.isArray(body?.ids) ? body.ids.map(String) : []);
    let skipped = 0;
    for (const r of Object.values(st().reports)) {
      if (r.owner === scope && ids.has(r.id) && (r.status === 'pending' || r.status === 'waiting')) {
        r.status = 'skipped'; skipped++;
        st().sent[`rep|${r.owner}|${r.token}|${r.visit}`] = now();        // never sent later by a retry
        addLog(scope, { token: r.token, kind: 'report', status: 'skipped', visit: r.visit });
      }
    }
    save();
    sendJson(res, 200, { skipped });
  }

  function getLog(res, url, auth) {
    const n = st();
    const raw = url.searchParams.get('after');
    let after = 0;
    if (raw !== null) {
      if (!/^\d{1,15}$/.test(raw)) return sendJson(res, 400, { error: 'after must be a cursor from an earlier answer' });
      after = Number(raw);
      if (after > n.seq) after = 0;
    }
    const scope = scopeOf(auth);
    const newer = n.log.filter((e) => e.owner === scope && e.seq > after).sort((a, b) => a.seq - b.seq);
    const list = newer.slice(0, 200);
    const more = newer.length > 200;
    sendJson(res, 200, { entries: list.map(({ owner, ...e }) => e), cursor: more ? list[list.length - 1].seq : n.seq, more });
  }

  return {
    purge, removeBusiness, removePages, setBusiness, visitStored, onMyWay, tick, start, emailReady, pageForUnsub, KINDS,
    stop() { if (timer) clearInterval(timer); timer = null; },
    async handleApi(req, res, path, url, auth) {
      if (path === '/v1/portal/notices/on-my-way' && req.method === 'POST') { await postOnMyWay(req, res, auth); return true; }
      if (auth.crew || !path.startsWith('/v1/portal/notices/')) return false;
      if (path === '/v1/portal/notices/status' && req.method === 'GET') { status(res, auth); return true; }
      if (path === '/v1/portal/notices/reports' && req.method === 'GET') { pendingList(res, auth); return true; }
      if (path === '/v1/portal/notices/reports/send' && req.method === 'POST') { await sendPending(req, res, auth); return true; }
      if (path === '/v1/portal/notices/reports/skip' && req.method === 'POST') { await skipPending(req, res, auth); return true; }
      if (path === '/v1/portal/notices/log' && req.method === 'GET') { getLog(res, url, auth); return true; }
      return false;
    },
  };
}
