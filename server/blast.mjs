// Email blasts from a business to its clients, and the one-click unsubscribe link in each one.
//
// POST /v1/send/blast (business key): one email per client, never CC or BCC, each with its own unsubscribe link and the
// List-Unsubscribe / List-Unsubscribe-Post headers (RFC 8058). Counts against the business's daily email share and the
// server's daily limit; when only part fits, the first ones go and the rest come back as daily_limit.
// GET|POST /u/<token>: the client's unsubscribe link. GET shows one button (so a mail scanner that opens links cannot
// unsubscribe anyone), POST records it; a mail app's one-click POST (List-Unsubscribe=One-Click) records it at once.
// GET /v1/portal/unsubscribes (business key): the tokens this business's clients used, so the app marks them as stopped.
//
// Like the rest of the server this stores no email addresses: they pass through to the email provider and are gone. Only
// the random token from each link is kept, with the business it belongs to, its name for the page, and when it was used.
//
// Not built: hosted text messages (for example through Twilio) would need carrier 10DLC registration and per-message fees.
import { cleanText, escapeHtml, isValidEmail } from './portal.mjs';

const TOKEN_RE = /^[A-Za-z0-9]{22,64}$/;
const DAY = 86_400_000;
export const UNSUB_TTL_DAYS = 400;              // a token unused for this long is forgotten
export const MAX_TOKENS_PER_BUSINESS = 20_000;
const MAX_PER_REQUEST = 100;

export function createBlast({ config, getState, save, now, fetchImpl, log, emailDaily, sendJson, sendHtml, page, jsonBody, readBody, ipAllowed }) {
  const unsubs = () => {
    const s = getState();
    if (!s.unsubs || typeof s.unsubs !== 'object' || Array.isArray(s.unsubs)) s.unsubs = {};
    return s.unsubs;
  };
  const scopeOf = (auth) => (auth.owner ? '' : auth.company);

  function linkBase(req) {
    if (config.publicUrl) return config.publicUrl.replace(/\/+$/, '');
    const host = String(req.headers.host || '').replace(/[^A-Za-z0-9.:[\]-]/g, '');
    return `https://${host}`;
  }

  /** Drops tokens nobody used for UNSUB_TTL_DAYS, and those of a business that is gone. */
  function purge(t, companies) {
    const all = unsubs();
    for (const [token, u] of Object.entries(all)) {
      const last = Math.max(u.at || 0, u.out || 0);
      if (t - last > UNSUB_TTL_DAYS * DAY || (u.owner && !companies[u.owner])) delete all[token];
    }
  }

  function removeBusiness(id) {
    const all = unsubs();
    for (const [token, u] of Object.entries(all)) if (u.owner === id) delete all[token];
  }

  /** Keeps a business under MAX_TOKENS_PER_BUSINESS by forgetting its oldest unused tokens. */
  function trim(owner) {
    const mine = Object.entries(unsubs()).filter(([, u]) => u.owner === owner && !u.out).sort((a, b) => a[1].at - b[1].at);
    const total = Object.values(unsubs()).filter((u) => u.owner === owner).length;
    for (let i = 0; i < total - MAX_TOKENS_PER_BUSINESS && i < mine.length; i++) delete unsubs()[mine[i][0]];
  }

  async function sendBlast(req, res, auth) {
    if (!config.resendKey || !config.fromEmail) return sendJson(res, 503, { error: 'Email is not configured' });
    const body = await jsonBody(req, res); if (body === undefined) return;
    const list = body && Array.isArray(body.messages) ? body.messages : null;
    if (!list || list.length === 0 || list.length > MAX_PER_REQUEST) return sendJson(res, 400, { error: `messages must be a list of 1 to ${MAX_PER_REQUEST}` });
    const company = cleanText(body.company, 80) || 'Your service provider';
    const day = new Date(now()).toISOString().slice(0, 10);
    const used = emailDaily.get(day) ?? 0;
    const companyDay = auth.owner ? '' : `${day}|${auth.company}`;
    const usedByCompany = companyDay ? emailDaily.get(companyDay) ?? 0 : 0;
    let room = Math.max(0, config.emailDailyCap - used);
    if (companyDay) room = Math.min(room, Math.max(0, config.companyEmailDailyCap - usedByCompany));
    if (room === 0) return sendJson(res, 429, { error: 'Daily email limit reached', sent: 0, limited: list.length, remainingToday: 0 });

    const owner = scopeOf(auth);
    const base = linkBase(req);
    const all = unsubs();
    const t = now();
    const results = [];
    let sent = 0; let limited = 0; let changed = false;
    for (let i = 0; i < list.length; i++) {
      const m = list[i];
      const subject = cleanText(m && m.subject, 150);
      const text = typeof (m && m.text) === 'string' ? m.text.slice(0, 5000).trim() : '';
      const token = m && typeof m.unsubscribe === 'string' ? m.unsubscribe : '';
      if (!m || !isValidEmail(m.to) || !subject || !text || !TOKEN_RE.test(token)) { results.push({ index: i, ok: false, error: 'invalid_message' }); continue; }
      const known = all[token];
      if (known && known.owner !== owner) { results.push({ index: i, ok: false, error: 'invalid_message' }); continue; }
      // The client already used the link, and the app has not heard yet: never email them again.
      if (known && known.out) { results.push({ index: i, ok: false, error: 'unsubscribed' }); continue; }
      if (sent >= room) { limited++; results.push({ index: i, ok: false, error: 'daily_limit' }); continue; }
      const url = `${base}/u/${token}`;
      const footer = `\n\n--\nYou get these emails because you agreed to hear from ${company}.\nUnsubscribe with one click: ${url}`;
      const payload = {
        from: config.fromEmail, to: [m.to], subject, text: text + footer,
        headers: { 'List-Unsubscribe': `<${url}>`, 'List-Unsubscribe-Post': 'List-Unsubscribe=One-Click' },
      };
      if (config.replyTo) payload.reply_to = config.replyTo;
      try {
        const r = await fetchImpl(config.emailUrl, { method: 'POST', headers: { 'content-type': 'application/json', authorization: `Bearer ${config.resendKey}` }, body: JSON.stringify(payload) });
        if (r.ok) {
          sent++; results.push({ index: i, ok: true });
          all[token] = { owner, at: t, c: company, ...(known && known.out ? { out: known.out } : {}) };
          changed = true;
        } else results.push({ index: i, ok: false, error: 'provider_rejected' });
      } catch { results.push({ index: i, ok: false, error: 'provider_unreachable' }); }
    }
    emailDaily.set(day, used + sent);
    if (companyDay) emailDaily.set(companyDay, usedByCompany + sent);
    for (const k of emailDaily.keys()) if (!k.startsWith(day)) emailDaily.delete(k);
    if (changed) { trim(owner); save(); }
    log(`email blast: ${sent} of ${list.length} sent, ${limited} over the daily limit`);      // counts only
    sendJson(res, 200, { results, sent, limited, remainingToday: Math.max(0, room - sent) });
  }

  function getUnsubscribes(res, auth) {
    const owner = scopeOf(auth);
    const out = Object.entries(unsubs()).filter(([, u]) => u.owner === owner && u.out)
      .map(([token, u]) => ({ token, at: new Date(u.out).toISOString() })).sort((a, b) => a.at.localeCompare(b.at));
    sendJson(res, 200, { unsubscribes: out });
  }

  const gone = '<div class="card"><h1>This link is not available</h1><p>It may be old or mistyped. To stop emails, reply to one and ask the sender.</p></div>';

  /** /u/<token>: the unsubscribe page and its button. */
  async function handlePublic(req, res, path) {
    const token = path.slice('/u/'.length);
    if (!ipAllowed(req)) return sendHtml(res, 429, page('Slow down', '<div class="card"><p>Too many requests from your connection. Please try again in a minute.</p></div>'));
    const u = TOKEN_RE.test(token) ? unsubs()[token] : null;
    if (req.method === 'GET') {
      if (!u) return sendHtml(res, 404, page('Not available', gone));
      const name = escapeHtml(u.c || 'this business');
      if (u.out) return sendHtml(res, 200, page('Unsubscribed', `<div class="card"><h1>You are unsubscribed</h1><p>${name} will not email you again.</p></div>`));
      return sendHtml(res, 200, page('Unsubscribe', `<div class="card"><h1>Stop emails from ${name}?</h1><p>One tap and they will not email you again.</p>
<form method="post" action="/u/${escapeHtml(token)}"><button type="submit">Unsubscribe</button></form></div>`));
    }
    if (req.method !== 'POST') return sendJson(res, 405, { error: 'Method not allowed' });
    let form = '';
    try { form = await readBody(req, 2_000); } catch { /* the token alone is enough */ }
    const oneClick = new URLSearchParams(form).get('List-Unsubscribe') === 'One-Click';
    if (!u) return oneClick ? sendJson(res, 404, { error: 'Not found' }) : sendHtml(res, 404, page('Not available', gone));
    if (!u.out) { u.out = now(); save(); log('email blast: a client unsubscribed'); }
    if (oneClick) return sendJson(res, 200, { ok: true });
    return sendHtml(res, 200, page('Unsubscribed', `<div class="card"><h1>You are unsubscribed</h1><p>${escapeHtml(u.c || 'This business')} will not email you again.</p></div>`));
  }

  return { purge, removeBusiness, sendBlast, getUnsubscribes, handlePublic, matches: (p) => p.startsWith('/u/') };
}
