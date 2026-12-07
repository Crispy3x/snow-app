// Quotes the customer accepts and signs from a link (Ridgeline Ops Pro, phase 4). Zero dependencies.
//
// PUT /v1/portal/quotes (business key): { quotes: [{ token, document, validUntil }] }. `document` is the exact quote text
// (canonical JSON made by the app, every amount and date already written out). Its SHA-256 is what the customer signs.
// DELETE /v1/portal/quotes (business key): { tokens } withdraws quotes nobody answered yet.
// GET /v1/portal/quote-events?after=<cursor> (business key): the customers' answers, oldest first, with the signature.
//
// GET /q/<token>: the customer's page: the quote, optional items to tick, the payment schedule and terms, and the signing
// form (typed name, a drawn signature on a canvas, a consent checkbox). POST /q/<token>/sign records the signature with
// the signer's name, the server's time, the IP address, the browser's user agent, the SHA-256 of the exact document and a
// record hash tying them together. POST /q/<token>/decline records a no. GET /q/<token>/copy is a copy to keep or print
// (ESIGN / UETA: the signer can keep the record).
//
// Like the rest of the server, no email addresses or phone numbers are stored. The customer's name, IP address and
// browser are kept with the signature as the record of signing, and deleted with the quote.
import crypto from 'node:crypto';

const TOKEN_RE = /^[A-Za-z0-9]{22,64}$/;
const ID_RE = /^[0-9a-f-]{36}$/;
const DAY = 86_400_000;
export const MAX_DOCUMENT_CHARS = 60_000;
export const MAX_QUOTES_PER_BUSINESS = 2000;
export const QUOTE_KEEP_DAYS = 400;           // a quote is kept this long after its last change, signed or not
export const QUOTE_EVENT_KEEP_DAYS = 120;     // answers wait this long for the app to pull them
const MAX_PNG_BYTES = 150_000;
const MAX_STROKES = 60;
const MAX_POINTS = 400;

export const sha256Hex = (data) => crypto.createHash('sha256').update(data).digest('hex');

/** Same as the app's QuoteESign.recordHash: the document hash, the chosen optional ids (lowercased, sorted, comma
 *  separated), the signer's name, the time (ISO 8601 UTC with milliseconds) and the SHA-256 of the PNG, one per line. */
export function recordHash({ documentHash, selected, signerName, signedAt, png }) {
  const ids = [...selected].map((s) => String(s).toLowerCase()).sort().join(',');
  return sha256Hex([documentHash, ids, signerName, signedAt, sha256Hex(png)].join('\n'));
}

/** A drawn signature: a PNG data URL (real PNG bytes, not too big) and its pen strokes (points 0..1000). Null if not valid. */
export function parseSignature(dataUrl, strokesText) {
  if (typeof dataUrl !== 'string' || !dataUrl.startsWith('data:image/png;base64,')) return null;
  const b64 = dataUrl.slice('data:image/png;base64,'.length);
  if (!/^[A-Za-z0-9+/]+={0,2}$/.test(b64) || b64.length > MAX_PNG_BYTES * 1.4) return null;
  const png = Buffer.from(b64, 'base64');
  if (png.length < 67 || png.length > MAX_PNG_BYTES || png.readUInt32BE(0) !== 0x89504e47 || png.readUInt32BE(4) !== 0x0d0a1a0a) return null;
  let strokes;
  try { strokes = JSON.parse(String(strokesText || '[]')); } catch { return null; }
  if (!Array.isArray(strokes) || strokes.length === 0 || strokes.length > MAX_STROKES) return null;
  let points = 0;
  const clean = [];
  for (const s of strokes) {
    if (!Array.isArray(s) || s.length === 0 || s.length > MAX_POINTS) return null;
    const pts = [];
    for (const p of s) {
      if (!Array.isArray(p) || p.length !== 2 || !p.every((v) => Number.isInteger(v) && v >= 0 && v <= 1000)) return null;
      pts.push([p[0], p[1]]);
    }
    points += pts.length;
    clean.push(pts);
  }
  if (points < 5) return null;                    // a dot is not a signature
  return { png, b64: png.toString('base64'), strokes: clean };
}

/** The document the app published, if it is a quote document. */
export function parseDocument(text) {
  if (typeof text !== 'string' || text.length === 0 || text.length > MAX_DOCUMENT_CHARS) return null;
  let d;
  try { d = JSON.parse(text); } catch { return null; }
  if (!d || typeof d !== 'object' || Array.isArray(d) || !Array.isArray(d.lines) || typeof d.number !== 'string') return null;
  return d;
}

export function createQuotes({ config, getState, save, now, log, sendJson, sendHtml, page, jsonBody, readBody, ipAllowed, escapeHtml, cleanText, clientIp, formatMoney }) {
  const state = () => {
    const s = getState();
    if (!s.quotes || typeof s.quotes !== 'object' || Array.isArray(s.quotes)) s.quotes = {};
    if (!Array.isArray(s.quoteEvents)) s.quoteEvents = [];
    if (!Number.isInteger(s.quoteSeq) || s.quoteSeq < 0) s.quoteSeq = s.quoteEvents.reduce((m, e) => Math.max(m, e.seq || 0), 0);
    return s;
  };
  const scopeOf = (auth) => (auth.owner ? '' : auth.company);
  const mine = (auth, q) => Boolean(q) && (auth.owner ? !q.owner : q.owner === auth.company);

  function purge(t, companies) {
    const s = state();
    for (const [token, q] of Object.entries(s.quotes)) {
      if (t - (q.updatedAt || 0) > QUOTE_KEEP_DAYS * DAY || (q.owner && !companies[q.owner])) delete s.quotes[token];
    }
    s.quoteEvents = s.quoteEvents.filter((e) => t - Date.parse(e.at) <= QUOTE_EVENT_KEEP_DAYS * DAY && (!e.owner || companies[e.owner]));
  }

  function removeBusiness(id) {
    const s = state();
    for (const [token, q] of Object.entries(s.quotes)) if (q.owner === id) delete s.quotes[token];
    s.quoteEvents = s.quoteEvents.filter((e) => e.owner !== id);
  }

  // ---- owner API
  async function putQuotes(req, res, auth) {
    const body = await jsonBody(req, res, Math.max(config.maxBodyBytes, 3_000_000)); if (body === undefined) return;
    if (!body || !Array.isArray(body.quotes) || body.quotes.length === 0 || body.quotes.length > 50) return sendJson(res, 400, { error: 'quotes must be a list of 1 to 50' });
    const s = state();
    const results = [];
    for (const q of body.quotes) {
      const token = q && String(q.token);
      if (!q || !TOKEN_RE.test(token)) { results.push({ token: token || '', ok: false, error: 'invalid_token' }); continue; }
      const doc = parseDocument(q.document);
      if (!doc) { results.push({ token, ok: false, error: 'invalid_document' }); continue; }
      const validUntil = Number.isFinite(q.validUntil) ? q.validUntil : now() + 30 * DAY;
      const old = s.quotes[token];
      if (old && !mine(auth, old)) { results.push({ token, ok: false, error: 'forbidden' }); continue; }
      if (old && old.decision) { results.push({ token, ok: false, error: 'already_answered' }); continue; }
      if (!old && Object.values(s.quotes).filter((x) => (x.owner || '') === scopeOf(auth)).length >= MAX_QUOTES_PER_BUSINESS) {
        results.push({ token, ok: false, error: 'too_many' }); continue;
      }
      s.quotes[token] = { owner: scopeOf(auth), document: q.document, docHash: sha256Hex(q.document), validUntil, createdAt: old?.createdAt || now(), updatedAt: now(), decision: null };
      results.push({ token, ok: true, documentHash: s.quotes[token].docHash });
    }
    save();
    sendJson(res, 200, { results });
  }

  async function deleteQuotes(req, res, auth) {
    const body = await jsonBody(req, res); if (body === undefined) return;
    if (!body || !Array.isArray(body.tokens) || body.tokens.length > 500) return sendJson(res, 400, { error: 'tokens must be a list of at most 500' });
    const s = state();
    let removed = 0;
    for (const token of body.tokens) {
      const q = typeof token === 'string' ? s.quotes[token] : null;
      if (q && mine(auth, q) && !q.decision) { delete s.quotes[token]; removed++; }
    }
    save();
    sendJson(res, 200, { removed });
  }

  function getEvents(req, res, url, auth) {
    const s = state();
    const raw = url.searchParams.get('after');
    let after = 0;
    if (raw !== null) {
      if (!/^\d{1,15}$/.test(raw)) return sendJson(res, 400, { error: 'after must be a cursor from an earlier answer' });
      after = Number(raw);
      if (after > s.quoteSeq) after = 0;
    }
    const scope = scopeOf(auth);
    const newer = s.quoteEvents.filter((e) => (e.owner || '') === scope && e.seq > after).sort((a, b) => a.seq - b.seq);
    const list = newer.slice(0, 50);
    const more = newer.length > 50;
    const cursor = more ? list[list.length - 1].seq : s.quoteSeq;
    sendJson(res, 200, { events: list.map(({ owner, ...e }) => e), cursor, more });
  }

  function addEvent(token, q, e) {
    const s = state();
    s.quoteSeq += 1;
    s.quoteEvents.push({ seq: s.quoteSeq, owner: q.owner || '', token, ...e });
  }

  // ---- the customer's page
  const money = (doc, minor) => formatMoney(minor, doc.currency || 'USD', Number.isInteger(doc.minorUnits) ? doc.minorUnits : 2);
  const list = (items) => (Array.isArray(items) ? items.filter((x) => typeof x === 'string') : []);

  function docHtml(doc, token, { form, chosen }) {
    let h = `<div class="card"><p class="small">${escapeHtml(doc.company || '')}</p><h1>Quote ${escapeHtml(doc.number)}</h1>`;
    h += `<p>${escapeHtml(doc.customer || '')}<br><span class="small">${escapeHtml(doc.address || '')}</span></p>`;
    h += `<p class="small">Season ${escapeHtml(doc.season || '')} · Issued ${escapeHtml(doc.issued || '')} · Valid until ${escapeHtml(doc.validUntil || '')}</p></div>`;
    h += '<div class="card"><h2>Prices</h2><table>';
    for (const l of doc.lines) {
      if (!l || typeof l !== 'object') continue;
      const id = ID_RE.test(String(l.id)) ? l.id : '';
      const title = escapeHtml(l.title || '');
      const price = escapeHtml(l.price || '');
      const notes = l.notes ? `<br><span class="small">${escapeHtml(l.notes)}</span>` : '';
      if (l.optional && id) {
        const on = chosen ? chosen.has(id) : Boolean(l.selected);
        const box = form
          ? `<label class="opt" style="display:flex;gap:.6rem;align-items:flex-start;margin:0"><input type="checkbox" name="opt" value="${id}" data-committed="${Number.isSafeInteger(l.committedMinor) ? l.committedMinor : 0}"${on ? ' checked' : ''} style="width:1.4rem;height:1.4rem;flex:none;margin:.1rem 0 0"><span>${title} <span class="pill">Optional</span></span></label>`
          : `${title} <span class="pill">${on ? 'Optional, chosen' : 'Optional, not chosen'}</span>`;
        h += `<tr><td>${box}${notes}</td><td class="r">${price}</td></tr>`;
      } else {
        h += `<tr><td>${title}${notes}</td><td class="r">${price}</td></tr>`;
      }
    }
    h += '</table>';
    const totals = list(doc.totals);
    if (totals.length) h += `<div id="totals">${totals.map((t) => `<p class="small">${escapeHtml(t)}</p>`).join('')}</div>`;
    if (form && Number.isSafeInteger(doc.committedMinor) && doc.lines.some((l) => l && l.optional && l.committedMinor)) {
      h += `<p><strong>Season total with your choices: <span id="seasontotal">${escapeHtml(money(doc, doc.committedMinor))}</span></strong></p>`;
    } else if (chosen && Number.isSafeInteger(doc.committedMinor) && doc.lines.some((l) => l && l.optional && l.committedMinor)) {
      // The signed choices: the published total, less the optional items ticked when published, plus the ones chosen.
      let sum = doc.committedMinor;
      for (const l of doc.lines) {
        if (!l || !l.optional || !Number.isSafeInteger(l.committedMinor)) continue;
        if (l.selected) sum -= l.committedMinor;
        if (chosen.has(l.id)) sum += l.committedMinor;
      }
      h += `<p><strong>Season total with the chosen items: ${escapeHtml(money(doc, sum))}</strong></p>`;
    }
    h += '</div>';
    const schedule = list(doc.schedule);
    if (schedule.length) h += `<div class="card"><h2>Payment schedule</h2>${schedule.map((t) => `<p>${escapeHtml(t)}</p>`).join('')}${form ? '<p class="small">Amounts change if you change the optional items.</p>' : ''}</div>`;
    const rules = list(doc.rules);
    if (rules.length || doc.notes) {
      h += `<div class="card"><h2>Terms</h2>${rules.length ? `<ul>${rules.map((t) => `<li>${escapeHtml(t)}</li>`).join('')}</ul>` : ''}${doc.notes ? `<p>${escapeHtml(doc.notes)}</p>` : ''}</div>`;
    }
    return h;
  }

  function renderQuote(token, flag) {
    const q = state().quotes[token];
    const doc = parseDocument(q.document);
    if (!doc) return page('Quote not available', '<div class="card"><h1>This quote is not available</h1></div>');
    const t = now();
    const decided = q.decision;
    let h = '';
    if (decided && decided.decision === 'accepted') {
      h += `<div class="card"><h1>Signed. Thank you!</h1><p>Signed by ${escapeHtml(decided.signerName)} on ${escapeHtml(new Date(decided.at).toISOString().replace('T', ' ').slice(0, 16))} UTC.</p>
<p><a class="btn" href="/q/${escapeHtml(token)}/copy">View or save your copy</a><a class="btn alt" href="/q/${escapeHtml(token)}/copy?download=1">Download</a></p>
<p class="small">${escapeHtml(doc.company || 'Your service provider')} will also email you a PDF copy if they have your email address.</p></div>`;
      h += docHtml(doc, token, { form: false, chosen: new Set(decided.selected) });
      return page(`Quote ${doc.number}`, h);
    }
    if (decided && decided.decision === 'declined') {
      return page(`Quote ${doc.number}`, `<div class="card"><h1>Quote declined</h1><p>You declined this quote. ${escapeHtml(doc.company || 'The business')} has been told. Contact them if you change your mind.</p></div>`);
    }
    const expired = t > q.validUntil;
    if (flag === 'error') h += '<div class="card"><p class="err">Please type your full name, draw your signature and tick the consent box.</p></div>';
    if (flag === 'changed') h += '<div class="card"><p class="err">This quote was updated while you were reading it. Please look it over again before signing.</p></div>';
    if (expired) {
      h += docHtml(doc, token, { form: false });
      h += `<div class="card"><h2>This quote has expired</h2><p>Please ask ${escapeHtml(doc.company || 'the business')} for a new one.</p></div>`;
      return page(`Quote ${doc.number}`, h);
    }
    h += `<form method="post" action="/q/${escapeHtml(token)}/sign" id="signform" data-currency="${escapeHtml(doc.currency || 'USD')}" data-minor="${Number.isInteger(doc.minorUnits) ? doc.minorUnits : 2}" data-base="${Number.isSafeInteger(doc.committedMinor) ? doc.committedMinor : 0}">`;
    h += docHtml(doc, token, { form: true });
    h += `<div class="card"><h2>Accept and sign</h2>
<label>Your full name <input name="name" maxlength="120" autocomplete="name" required></label>
<p class="small" style="margin-bottom:.3rem">Draw your signature with your finger or mouse</p>
<canvas id="sig" width="600" height="200" style="width:100%;height:160px;background:#fff;border-radius:14px;touch-action:none;display:block" aria-label="Signature box"></canvas>
<button type="button" id="clearsig" class="btn alt" style="width:auto;margin-top:.5rem">Clear</button>
<input type="hidden" name="signature" id="sigdata"><input type="hidden" name="strokes" id="sigstrokes"><input type="hidden" name="doc" value="${q.docHash}">
<label style="font-weight:400"><input type="checkbox" name="consent" value="yes" style="width:auto;margin-right:.5rem" required>${escapeHtml(doc.consent || '')}</label>
<button type="submit" id="signbtn">Accept and sign</button>
<p class="small">Document fingerprint (SHA-256): <span style="word-break:break-all">${q.docHash}</span>. <a href="/q/${escapeHtml(token)}/copy">View or save a copy</a>.</p>
<noscript><p class="err">Signing needs JavaScript to draw the signature. Please turn it on, or contact the business.</p></noscript></div></form>`;
    h += `<details class="card"><summary>Decline this quote</summary><form method="post" action="/q/${escapeHtml(token)}/decline"><label>Reason (optional) <textarea name="reason" maxlength="300" rows="2"></textarea></label><button type="submit" class="btn alt">Decline</button></form></details>`;
    return page(`Quote ${doc.number}`, h, { tail: '<script src="/assets/sign.js"></script>' });
  }

  function renderCopy(token) {
    const q = state().quotes[token];
    const doc = parseDocument(q.document);
    const d = q.decision && q.decision.decision === 'accepted' ? q.decision : null;
    let h = `<div class="card"><p class="small">Copy for your records. Print or save this page (Share, then Print or Save as PDF).</p></div>`;
    h += docHtml(doc, token, { form: false, chosen: d ? new Set(d.selected) : null });
    h += `<div class="card"><h2>Electronic signature consent</h2><p class="small">${escapeHtml(doc.consent || '')}</p></div>`;
    if (d) {
      h += `<div class="card"><h2>Signed electronically</h2><img alt="Signature" src="data:image/png;base64,${d.png}" style="width:100%;max-width:360px;background:#fff;border-radius:10px">
<p>Signer: ${escapeHtml(d.signerName)}<br>Signed at: ${escapeHtml(d.at)} (UTC)<br><span class="small">IP address: ${escapeHtml(d.ip)}<br>Browser: ${escapeHtml(d.userAgent)}</span></p>
<p class="small" style="word-break:break-all">Document SHA-256: ${escapeHtml(d.documentHash)}<br>Record SHA-256: ${escapeHtml(d.recordHash)}</p></div>`;
    } else {
      h += `<div class="card"><p class="small" style="word-break:break-all">Not signed yet. Document SHA-256: ${q.docHash}</p></div>`;
    }
    return page(`Agreement ${doc.number}`, h);
  }

  async function form(req, res, token) {
    try { return new URLSearchParams(await readBody(req, 600_000)); }
    catch (e) {
      if (e.status === 413) { res.on('finish', () => req.destroy()); sendHtml(res, 413, page('Too large', '<div class="card"><p>That was too large.</p></div>'), { connection: 'close' }); }
      else sendHtml(res, 400, page('Error', '<div class="card"><p>Something went wrong.</p></div>'));
      return null;
    }
  }
  const back = (res, token, flag) => { res.writeHead(303, { location: `/q/${token}${flag ? `?e=${flag}` : ''}`, 'cache-control': 'no-store', 'referrer-policy': 'no-referrer' }); res.end(); };

  async function postSign(req, res, token) {
    const f = await form(req, res, token); if (!f) return;
    const s = state();
    const q = s.quotes[token];
    if (q.decision) return back(res, token);
    if (now() > q.validUntil) return back(res, token);
    if (f.get('doc') !== q.docHash) return back(res, token, 'changed');
    const doc = parseDocument(q.document);
    const name = cleanText(f.get('name'), 120);
    const sig = parseSignature(f.get('signature'), f.get('strokes'));
    if (name.length < 2 || f.get('consent') !== 'yes' || !sig || !doc) return back(res, token, 'error');
    const optional = new Set(doc.lines.filter((l) => l && l.optional && ID_RE.test(String(l.id))).map((l) => String(l.id).toLowerCase()));
    const selected = [...new Set(f.getAll('opt').map((v) => String(v).toLowerCase()))].filter((v) => optional.has(v)).sort();
    const at = new Date(now()).toISOString();
    const decision = {
      decision: 'accepted', at, signerName: name, ip: cleanText(clientIp(req), 64), userAgent: cleanText(req.headers['user-agent'], 300),
      documentHash: q.docHash, selected, png: sig.b64, strokes: sig.strokes, consentText: cleanText(doc.consent, 1200),
    };
    decision.recordHash = recordHash({ documentHash: q.docHash, selected, signerName: name, signedAt: at, png: sig.png });
    q.decision = decision;
    q.updatedAt = now();
    addEvent(token, q, { decision: 'accepted', at, signerName: name, ip: decision.ip, userAgent: decision.userAgent, documentHash: q.docHash,
      recordHash: decision.recordHash, selected, signaturePNG: sig.b64, strokes: sig.strokes, consentText: decision.consentText });
    save();
    log('quote signed');                          // never the name or the document
    back(res, token);
  }

  async function postDecline(req, res, token) {
    const f = await form(req, res, token); if (!f) return;
    const q = state().quotes[token];
    if (q.decision || now() > q.validUntil) return back(res, token);
    const at = new Date(now()).toISOString();
    q.decision = { decision: 'declined', at, reason: cleanText(f.get('reason'), 300) };
    q.updatedAt = now();
    addEvent(token, q, { decision: 'declined', at, reason: q.decision.reason });
    save();
    back(res, token);
  }

  return {
    purge,
    removeBusiness,
    matchesPublic: (path) => path.startsWith('/q/'),
    async handlePublic(req, res, path, url) {
      const m = path.match(/^\/q\/([^/]+)(\/sign|\/decline|\/copy)?$/);
      if (!m) return sendHtml(res, 404, page('Not available', '<div class="card"><h1>This page is not available</h1></div>'));
      if (!ipAllowed(req)) return sendHtml(res, 429, page('Slow down', '<div class="card"><p>Too many requests from your connection. Please try again in a minute.</p></div>'));
      const token = m[1];
      if (!TOKEN_RE.test(token) || !state().quotes[token]) {
        return sendHtml(res, 404, page('Quote not available', '<div class="card"><h1>This quote is not available</h1><p>The link may be old or mistyped. Please contact the business that sent it.</p></div>'));
      }
      if (!m[2] && req.method === 'GET') return sendHtml(res, 200, renderQuote(token, url.searchParams.get('e')));
      if (m[2] === '/copy' && req.method === 'GET') {
        const html = renderCopy(token);
        const extra = url.searchParams.get('download') === '1'
          ? { 'content-disposition': `attachment; filename="agreement-${String(parseDocument(state().quotes[token].document)?.number || 'copy').replace(/[^A-Za-z0-9-]/g, '')}.html"` } : {};
        return sendHtml(res, 200, html, extra);
      }
      if (m[2] === '/sign' && req.method === 'POST') return await postSign(req, res, token);
      if (m[2] === '/decline' && req.method === 'POST') return await postDecline(req, res, token);
      return sendJson(res, 405, { error: 'Method not allowed' });
    },
    /** Owner API paths; returns false when the path is not a quotes path. */
    async handleApi(req, res, path, url, auth) {
      if (path === '/v1/portal/quotes' && req.method === 'PUT') { await putQuotes(req, res, auth); return true; }
      if (path === '/v1/portal/quotes' && req.method === 'DELETE') { await deleteQuotes(req, res, auth); return true; }
      if (path === '/v1/portal/quote-events' && req.method === 'GET') { getEvents(req, res, url, auth); return true; }
      return false;
    },
  };
}
