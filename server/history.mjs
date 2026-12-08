// Service history, photos, invoice PDFs, quotes and invoices on the client page (Ridgeline Ops Pro, phase 6). Zero dependencies.
//
// Owner API (business key or owner token; crew keys may send history and photos only):
//   PUT /v1/portal/history          { timeZone, sharePhotos, visits: [{ id, ref, at, doneAt, status, reason, services, depthInches,
//                                    materials, weather, crew, hidden, photos: [{ id, kind }] }] }. The last visits of each
//                                    property (by the app's site id, `ref`). Answers which photos the server still needs.
//   PUT /v1/portal/photos/<id>?ref=&visit=&kind=   one JPEG (at most 1600 px a side, 600 KB). Its metadata (EXIF, GPS, XMP)
//                                    is removed before it is stored. Only for a visit already sent with PUT /v1/portal/history.
//   PUT /v1/portal/invoice-pdf?number=   the invoice's PDF, for the Download link on the client page.
//   PUT /v1/portal/client-data      { company, timeZone, settings, pages: [{ token, ref, label, email, unsub, name, bills, quotes }] }:
//                                    each page's invoices and quotes (pages are made for clients that had none yet) and the
//                                    contacts for automatic emails (notices.mjs). Pages left out lose their contact.
// Client page (/c/<token>, the page token is the access):
//   GET /c/<token>/photo/<id>.jpg   a photo of a visit of that property, only while photos are shared and the visit is not hidden.
//   GET /c/<token>/invoice/<n>.pdf  an invoice listed on that page.
//
// Files are kept on disk next to the data file (PORTAL_FILES_DIR), with a cap for the whole server and one per business; a
// business over its cap loses its oldest photos first. A visit dropped from the last MAX_VISITS of its property takes its photos with it.
import crypto from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';

const ID_RE = /^[0-9a-fA-F-]{36}$/;
const PHOTO_RE = /^[0-9a-f]{32}$/;
const REF_RE = /^[A-Za-z0-9-]{8,64}$/;
const TOKEN_RE = /^[A-Za-z0-9_-]{22,64}$/;
const QUOTE_TOKEN_RE = /^[A-Za-z0-9]{22,64}$/;
const DAY = 86_400_000;
export const MAX_VISITS = 12;                 // per property
export const SHOWN_VISITS = 10;               // on the page
export const MAX_PHOTOS_PER_VISIT = 6;
export const MAX_PHOTO_BYTES = 600_000;
export const MAX_PHOTO_SIDE = 1600;
export const MAX_PDF_BYTES = 400_000;
const MAX_QUOTES_PER_PAGE = 10;
const PHOTO_KINDS = new Set(['before', 'after']);
const VISIT_STATUSES = new Set(['done', 'skipped']);

/** Width and height of a JPEG from its frame header, or null when the bytes are not a JPEG. */
export function jpegSize(buf) {
  if (!Buffer.isBuffer(buf) || buf.length < 12 || buf[0] !== 0xff || buf[1] !== 0xd8 || buf[2] !== 0xff) return null;
  let i = 2;
  while (i + 4 <= buf.length) {
    if (buf[i] !== 0xff) return null;
    const m = buf[i + 1];
    if (m === 0xff) { i += 1; continue; }
    if (m === 0x01 || (m >= 0xd0 && m <= 0xd7)) { i += 2; continue; }
    if (m === 0xd9 || m === 0xda) return null;               // end, or image data before any frame header
    const len = buf.readUInt16BE(i + 2);
    if (len < 2 || i + 2 + len > buf.length) return null;
    if (m >= 0xc0 && m <= 0xcf && m !== 0xc4 && m !== 0xc8 && m !== 0xcc) {
      if (len < 7) return null;
      return { height: buf.readUInt16BE(i + 5), width: buf.readUInt16BE(i + 7) };
    }
    i += 2 + len;
  }
  return null;
}

/** The JPEG without its metadata segments (APP1 to APP15: EXIF with GPS, XMP, ICC and the like, and comments). JFIF
 *  (APP0) and everything from the image data on are kept as they are. Null when the bytes are not a JPEG. */
export function stripJpegMetadata(buf) {
  if (!jpegSize(buf)) return null;
  const parts = [buf.subarray(0, 2)];
  let i = 2;
  while (i + 4 <= buf.length) {
    const m = buf[i + 1];
    if (m === 0xda) { parts.push(buf.subarray(i)); return Buffer.concat(parts); }
    if (m === 0xff) { i += 1; continue; }
    if (m === 0x01 || (m >= 0xd0 && m <= 0xd7)) { parts.push(buf.subarray(i, i + 2)); i += 2; continue; }
    const len = buf.readUInt16BE(i + 2);
    const drop = (m >= 0xe1 && m <= 0xef) || m === 0xfe;
    if (!drop) parts.push(buf.subarray(i, i + 2 + len));
    i += 2 + len;
  }
  return null;
}

/** Files on disk under `dir` (one folder per business), or in memory when there is no folder (tests, no data file). */
export function createFileStore(dir) {
  const mem = new Map();
  const folder = (owner) => path.join(dir, owner || '_owner');
  return {
    put(owner, name, buf) {
      if (!dir) { mem.set(`${owner}/${name}`, buf); return; }
      fs.mkdirSync(folder(owner), { recursive: true });
      const file = path.join(folder(owner), name);
      fs.writeFileSync(`${file}.tmp`, buf);
      fs.renameSync(`${file}.tmp`, file);
    },
    get(owner, name) {
      if (!dir) return mem.get(`${owner}/${name}`) || null;
      try { return fs.readFileSync(path.join(folder(owner), name)); } catch { return null; }
    },
    del(owner, name) {
      if (!dir) { mem.delete(`${owner}/${name}`); return; }
      try { fs.unlinkSync(path.join(folder(owner), name)); } catch { /* already gone */ }
    },
    delOwner(owner) {
      if (!dir) { for (const k of [...mem.keys()]) if (k.startsWith(`${owner}/`)) mem.delete(k); return; }
      try { fs.rmSync(folder(owner), { recursive: true, force: true }); } catch { /* ignore */ }
    },
  };
}

const sha = (s) => crypto.createHash('sha256').update(s).digest('hex');
const pdfName = (owner, number) => `${sha(`${owner}|${number}`).slice(0, 32)}.pdf`;

export function createHistory({ config, getState, save, now, log, sendJson, sendHtml, page, jsonBody, readBody, escapeHtml, cleanText, cleanTimeZone,
  formatMoney, parseBills, notices }) {
  const files = createFileStore(config.filesDir || '');
  const st = () => {
    const s = getState();
    for (const k of ['history', 'files', 'historySettings']) if (!s[k] || typeof s[k] !== 'object' || Array.isArray(s[k])) s[k] = {};
    return s;
  };
  const scopeOf = (auth) => (auth.owner ? '' : auth.company);
  const settingsOf = (scope) => st().historySettings[scope] || { sharePhotos: true, timeZone: 'UTC' };
  /** The app's site ids that have a page of this business. */
  const refsOf = (scope) => new Set(Object.values(st().snapshots).filter((s) => s.ref && (s.owner || '') === scope).map((s) => s.ref));
  const visitsOf = (scope, ref) => (st().history[scope] && st().history[scope][ref]) || [];

  // ---- files and caps
  const bytesOf = (owner) => Object.values(st().files).filter((f) => owner === undefined || f.owner === owner).reduce((n, f) => n + (f.bytes || 0), 0);
  function dropFile(key) {
    const f = st().files[key];
    if (!f) return;
    files.del(f.owner, f.name);
    delete st().files[key];
  }
  /** Room for `bytes` more for this business: its oldest photos go first when it is over its share. False when the server is full. */
  function makeRoom(owner, bytes) {
    const businessCap = config.photoBusinessBytes;
    if (bytes > businessCap) return false;
    let mine = bytesOf(owner);
    if (mine + bytes > businessCap) {
      const oldest = Object.entries(st().files).filter(([, f]) => f.owner === owner && f.kind === 'photo').sort((a, b) => a[1].at - b[1].at);
      for (const [key, f] of oldest) { if (mine + bytes <= businessCap) break; dropFile(key); mine -= f.bytes; }
      if (mine + bytes > businessCap) return false;
    }
    return bytesOf() + bytes <= config.photoTotalBytes;
  }
  function dropVisitPhotos(owner, visitId) {
    for (const [key, f] of Object.entries(st().files)) if (f.owner === owner && f.kind === 'photo' && f.visit === visitId) dropFile(key);
  }

  function purge(t, companies) {
    const s = st();
    // A property with no page of its business left for as long as a page lasts is forgotten, photos included.
    for (const [scope, byRef] of Object.entries(s.history)) {
      if (scope && !companies[scope]) { removeBusiness(scope); continue; }
      const refs = refsOf(scope);
      for (const [ref, visits] of Object.entries(byRef)) {
        const last = visits.reduce((m, v) => Math.max(m, v.updatedAt || 0), 0);
        if (!refs.has(ref) && t - last > config.snapshotTtlDays * DAY) {
          for (const v of visits) dropVisitPhotos(scope, v.id);
          delete byRef[ref];
        }
      }
    }
    // An invoice PDF no page lists any more goes after a month.
    for (const [key, f] of Object.entries(s.files)) {
      if (f.owner && !companies[f.owner]) { dropFile(key); continue; }
      if (f.kind === 'pdf' && t - f.at > 30 * DAY && !Object.values(s.snapshots).some((p) => (p.owner || '') === f.owner && (p.bills || []).some((b) => b.number === f.number))) dropFile(key);
    }
  }

  function removeBusiness(id) {
    const s = st();
    delete s.history[id];
    delete s.historySettings[id];
    for (const [key, f] of Object.entries(s.files)) if (f.owner === id) delete s.files[key];
    files.delOwner(id);
  }

  // ---- owner API
  const num = (v, lo, hi) => (Number.isFinite(v) && v >= lo && v <= hi ? v : null);
  const strList = (v, n, max) => (Array.isArray(v) ? v.slice(0, n).map((x) => cleanText(x, max)).filter(Boolean) : []);

  async function putHistory(req, res, auth) {
    const body = await jsonBody(req, res, 1_000_000); if (body === undefined) return;
    if (!body || !Array.isArray(body.visits) || body.visits.length > 300) return sendJson(res, 400, { error: 'visits must be a list of at most 300' });
    const scope = scopeOf(auth);
    const s = st();
    const isCrew = Boolean(auth.crew);
    // Only the business (not a crew phone) chooses whether photos are shown and which visits are hidden.
    if (!isCrew) {
      const old = settingsOf(scope);
      s.historySettings[scope] = { sharePhotos: typeof body.sharePhotos === 'boolean' ? body.sharePhotos : old.sharePhotos !== false,
        timeZone: body.timeZone !== undefined ? cleanTimeZone(body.timeZone) : old.timeZone || 'UTC' };
    } else if (!s.historySettings[scope]) {
      s.historySettings[scope] = { sharePhotos: true, timeZone: cleanTimeZone(body.timeZone) };
    }
    const refs = refsOf(scope);
    const t = now();
    let stored = 0, ignored = 0;
    const touched = [];
    for (const v of body.visits) {
      const ref = v && typeof v.ref === 'string' ? v.ref.toLowerCase() : '';
      if (!v || !ID_RE.test(String(v.id)) || !REF_RE.test(ref) || !refs.has(ref) || !VISIT_STATUSES.has(v.status) || !num(v.at, t - 400 * DAY, t + DAY)) { ignored++; continue; }
      const id = String(v.id).toLowerCase();
      if (!s.history[scope]) s.history[scope] = {};
      const list = s.history[scope][ref] || [];
      const old = list.find((x) => x.id === id);
      const photos = (Array.isArray(v.photos) ? v.photos : []).filter((p) => p && PHOTO_RE.test(String(p.id)) && PHOTO_KINDS.has(p.kind))
        .slice(0, MAX_PHOTOS_PER_VISIT).map((p) => ({ id: p.id, kind: p.kind }));
      const doneAt = num(v.doneAt, t - 400 * DAY, t + DAY);
      const visit = {
        id, at: v.at, doneAt, status: v.status, reason: v.status === 'skipped' ? cleanText(v.reason, 120) : '',
        services: strList(v.services, 12, 60), depth: num(v.depthInches, 0, 200), materials: cleanText(v.materials, 160),
        weather: cleanText(v.weather, 220), crew: strList(v.crew, 6, 30).map((n) => n.split(' ')[0]),
        // A crew phone sends what it has; it never unhides a visit the office hid, nor drops photos another phone listed.
        hidden: isCrew ? Boolean(old?.hidden) : v.hidden === true,
        photos: isCrew && old ? [...old.photos, ...photos.filter((p) => !old.photos.some((o) => o.id === p.id))].slice(0, MAX_PHOTOS_PER_VISIT) : photos,
        updatedAt: t,
      };
      const next = [...list.filter((x) => x.id !== id), visit].sort((a, b) => b.at - a.at);
      for (const gone of next.slice(MAX_VISITS)) dropVisitPhotos(scope, gone.id);
      s.history[scope][ref] = next.slice(0, MAX_VISITS);
      if (s.history[scope][ref].some((x) => x.id === id)) {
        stored++;
        touched.push([ref, visit, old]);
        // Photos no longer listed for the visit (removed in the app) go.
        for (const [key, f] of Object.entries(s.files)) if (f.owner === scope && f.kind === 'photo' && f.visit === id && !visit.photos.some((p) => p.id === f.id)) dropFile(key);
      } else ignored++;
    }
    const share = settingsOf(scope).sharePhotos !== false;
    const needPhotos = [];
    for (const [ref, visit] of touched) {
      if (!share || visit.hidden) continue;
      for (const p of visit.photos) if (!s.files[`p:${p.id}`]) needPhotos.push(p.id);
      void ref;
    }
    save();
    for (const [ref, visit, old] of touched) notices?.visitStored(scope, ref, visit, old);
    sendJson(res, 200, { stored, ignored, needPhotos: [...new Set(needPhotos)] });
  }

  async function putPhoto(req, res, auth, id, url) {
    const scope = scopeOf(auth);
    const ref = String(url.searchParams.get('ref') || '').toLowerCase();
    const visitId = String(url.searchParams.get('visit') || '').toLowerCase();
    const kind = String(url.searchParams.get('kind') || '');
    if (!PHOTO_RE.test(id) || !REF_RE.test(ref) || !ID_RE.test(visitId) || !PHOTO_KINDS.has(kind)) return sendJson(res, 400, { error: 'id, ref, visit and kind (before or after) are required' });
    const visit = visitsOf(scope, ref).find((v) => v.id === visitId);
    // Only a photo the visit lists, for a visit of this business's property: nothing else can be stored.
    if (!visit || !visit.photos.some((p) => p.id === id)) return sendJson(res, 404, { error: 'Send the visit first' });
    const existing = st().files[`p:${id}`];
    if (existing && existing.owner !== scope) return sendJson(res, 403, { error: 'Forbidden' });
    let raw;
    try { raw = await readBodyBuffer(req, MAX_PHOTO_BYTES); }
    catch (e) { if (e.status === 413) { res.on('finish', () => req.destroy()); return sendJson(res, 413, { error: 'Photo too large' }); } return sendJson(res, 400, { error: 'Bad body' }); }
    const size = jpegSize(raw);
    if (!size) return sendJson(res, 415, { error: 'Send a JPEG' });
    if (size.width > MAX_PHOTO_SIDE || size.height > MAX_PHOTO_SIDE || size.width < 16 || size.height < 16) return sendJson(res, 400, { error: `At most ${MAX_PHOTO_SIDE} px a side` });
    const clean = stripJpegMetadata(raw);
    if (!clean) return sendJson(res, 415, { error: 'Send a JPEG' });
    if (existing) dropFile(`p:${id}`);
    if (!makeRoom(scope, clean.length)) { save(); return sendJson(res, 507, { error: 'Photo storage is full' }); }
    const name = `${id}.jpg`;
    files.put(scope, name, clean);
    st().files[`p:${id}`] = { owner: scope, kind: 'photo', name, id, ref, visit: visitId, photoKind: visit.photos.find((p) => p.id === id).kind, bytes: clean.length, width: size.width, height: size.height, at: now() };
    save();
    sendJson(res, 200, { stored: true, bytes: clean.length });
  }

  async function putInvoicePdf(req, res, auth, url) {
    const scope = scopeOf(auth);
    const number = cleanText(url.searchParams.get('number'), 24);
    if (!number) return sendJson(res, 400, { error: 'number is required' });
    let raw;
    try { raw = await readBodyBuffer(req, MAX_PDF_BYTES); }
    catch (e) { if (e.status === 413) { res.on('finish', () => req.destroy()); return sendJson(res, 413, { error: 'PDF too large' }); } return sendJson(res, 400, { error: 'Bad body' }); }
    if (raw.length < 8 || raw.subarray(0, 5).toString('latin1') !== '%PDF-') return sendJson(res, 415, { error: 'Send a PDF' });
    const key = `d:${scope}|${number}`;
    if (st().files[key]) dropFile(key);
    if (!makeRoom(scope, raw.length)) { save(); return sendJson(res, 507, { error: 'Storage is full' }); }
    const name = pdfName(scope, number);
    files.put(scope, name, raw);
    st().files[key] = { owner: scope, kind: 'pdf', name, number, bytes: raw.length, at: now() };
    save();
    sendJson(res, 200, { stored: true });
  }

  function readBodyBuffer(req, limit) {
    return new Promise((resolve, reject) => {
      let size = 0; let tooLarge = false; const chunks = [];
      req.on('data', (c) => {
        if (tooLarge) return;
        size += c.length;
        if (size > limit) { tooLarge = true; reject(Object.assign(new Error('too large'), { status: 413 })); return; }
        chunks.push(c);
      });
      req.on('end', () => resolve(Buffer.concat(chunks)));
      req.on('error', reject);
    });
  }

  const QUOTE_STATUSES = new Set(['open', 'accepted', 'declined', 'expired']);
  function cleanQuotes(list) {
    if (!Array.isArray(list)) return [];
    return list.slice(0, MAX_QUOTES_PER_PAGE).filter((q) => q && QUOTE_TOKEN_RE.test(String(q.token)) && QUOTE_STATUSES.has(q.status))
      .map((q) => ({ token: q.token, number: cleanText(q.number, 24), label: cleanText(q.label, 140), total: cleanText(q.total, 40), status: q.status,
        validUntil: cleanText(q.validUntil, 40) }));
  }

  /** PUT /v1/portal/client-data: invoices, quotes and email contacts for every page of the business (see the top). */
  async function putClientData(req, res, auth) {
    const body = await jsonBody(req, res, 3_000_000); if (body === undefined) return;
    if (!body || !Array.isArray(body.pages) || body.pages.length > config.maxSitesPerCompany) return sendJson(res, 400, { error: `pages must be a list of at most ${config.maxSitesPerCompany}` });
    const scope = scopeOf(auth);
    const s = st();
    const company = cleanText(body.company, 80);
    const timeZone = cleanTimeZone(body.timeZone);
    const t = now();
    let stored = 0, made = 0, ignored = 0;
    const contacts = {};
    const owned = Object.values(s.snapshots).filter((p) => (p.owner || '') === scope).length;
    for (const p of body.pages) {
      const token = p && String(p.token);
      if (!p || !TOKEN_RE.test(token)) { ignored++; continue; }
      const bills = parseBills(p.bills);
      if (bills === null) { ignored++; continue; }
      let snap = s.snapshots[token];
      if (snap && (snap.owner || '') !== scope) { ignored++; continue; }       // another business's page: never touched
      if (!snap) {
        // A client with no page yet (no storm or route published for them): a quiet page with their invoices and history.
        const ref = typeof p.ref === 'string' && REF_RE.test(p.ref) ? p.ref.toLowerCase() : '';
        if (!ref || owned + made >= config.maxSitesPerCompany) { ignored++; continue; }
        snap = { company, stormId: '', stormName: '', expected: '', routeDay: false, label: cleanText(p.label, 120) || 'Your property', status: 'notExpected',
          detail: '', eta: '', summary: '', bills: [], siteLocation: null, stopsAhead: null, weather: null, payApps: [], reviewURL: '', lookupSalt: '', lookup: '',
          publishedAt: t, ref, canRequest: true, updatedAt: t };
        if (scope) snap.owner = scope;
        s.snapshots[token] = snap;
        made++;
      }
      snap.bills = bills;
      snap.quotes = cleanQuotes(p.quotes);
      snap.touchedAt = t;
      if (company) snap.company = company;
      stored++;
      contacts[token] = { email: p.email, unsub: p.unsub, name: p.name };
    }
    s.historySettings[scope] = { ...settingsOf(scope), timeZone, ...(body.settings && typeof body.settings.sharePhotos === 'boolean' ? { sharePhotos: body.settings.sharePhotos } : {}) };
    const emails = notices ? notices.setBusiness(scope, { company, timeZone, settings: body.settings, contacts }) : { contacts: 0, emailReady: false };
    if (scope && s.companies[scope]) s.companies[scope].lastUsedAt = t;
    save();
    sendJson(res, 200, { stored, made, ignored, contacts: emails.contacts, emailReady: emails.emailReady });
  }

  // ---- the client page
  const fmt = (ms, tz, opts) => new Intl.DateTimeFormat('en-US', { timeZone: tz, ...opts }).format(new Date(ms)).replace(/[  ]/g, ' ');
  const dayText = (ms, tz) => fmt(ms, tz, { weekday: 'short', month: 'short', day: 'numeric' });
  const timeText = (ms, tz) => fmt(ms, tz, { hour: 'numeric', minute: '2-digit' });
  const dateText = (ms, tz) => fmt(ms, tz, { month: 'short', day: 'numeric', year: 'numeric' });

  /** The photos of a visit this page may show: shared, visit not hidden, file stored for this business and property. */
  function visiblePhotos(scope, ref, visit) {
    if (settingsOf(scope).sharePhotos === false || visit.hidden) return [];
    return visit.photos.map((p) => ({ ...p, file: st().files[`p:${p.id}`] })).filter((p) => p.file && p.file.owner === scope && p.file.ref === ref && p.file.visit === visit.id);
  }

  function shownVisits(snap) {
    if (!snap.ref) return [];
    return visitsOf(snap.owner || '', snap.ref).filter((v) => !v.hidden).slice(0, SHOWN_VISITS);
  }

  function historyCard(token, snap) {
    const scope = snap.owner || '';
    const tz = settingsOf(scope).timeZone || 'UTC';
    const visits = shownVisits(snap);
    if (!visits.length) return '';
    const tzNote = tz === 'UTC' ? ' (UTC)' : '';
    let h = `<section class="card" id="history" aria-labelledby="historyh"><h2 id="historyh">Service history</h2>`;
    for (const v of visits) {
      const done = v.status === 'done';
      const when = `${dayText(v.at, tz)} · ${timeText(v.at, tz)}${v.doneAt && v.doneAt > v.at ? `–${timeText(v.doneAt, tz)}` : ''}${tzNote}`;
      h += `<article class="visit"><div class="vhead"><h3>${escapeHtml(when)}</h3><span class="pill ${done ? 'paid' : 'overdue'}">${done ? 'Done' : 'Not serviced'}</span></div>`;
      const facts = [];
      if (!done && v.reason) facts.push(['Why', v.reason]);
      if (v.services.length) facts.push(['Services', v.services.join(', ')]);
      if (v.depth !== null && done) facts.push(['Snow depth', `${Math.round(v.depth * 10) / 10} in`]);
      if (v.materials) facts.push(['Materials', v.materials]);
      if (v.weather) facts.push(['Weather', v.weather]);
      if (v.crew.length) facts.push(['Crew', v.crew.join(', ')]);
      if (facts.length) h += `<dl class="facts">${facts.map(([k, val]) => `<dt>${escapeHtml(k)}</dt><dd>${escapeHtml(val)}</dd>`).join('')}</dl>`;
      const photos = visiblePhotos(scope, snap.ref, v);
      if (photos.length) {
        h += '<ul class="photos">';
        for (const p of photos) {
          const label = p.kind === 'before' ? 'Before' : 'After';
          const src = `/c/${escapeHtml(token)}/photo/${p.id}.jpg`;
          const w = 320, ht = p.file.width && p.file.height ? Math.round(320 * p.file.height / p.file.width) : 240;
          h += `<li><a href="${src}"><img src="${src}" alt="${label} photo, ${escapeHtml(dayText(v.at, tz))}" loading="lazy" decoding="async" width="${w}" height="${ht}"></a><span class="small">${label}</span></li>`;
        }
        h += '</ul>';
      }
      h += '</article>';
    }
    h += `<p class="small">The last ${visits.length === 1 ? 'visit' : `${visits.length} visits`}. Weather is from the National Weather Service: the nearest station and its grid estimate, not a measurement at your property.</p></section>`;
    return h;
  }

  function invoicesCard(token, snap, stripeInvoices) {
    if (!snap.bills || !snap.bills.length) return '';
    const scope = snap.owner || '';
    let h = '<section class="card" id="invoices" aria-labelledby="invh"><h2 id="invh">Invoices</h2><table>';
    let anyPay = false;
    for (const b of snap.bills) {
      // A card payment the app has not heard of yet still shows as paid here.
      const payTok = /^\/p\/([A-Za-z0-9_-]{22,64})$/.exec(b.payUrl || '')?.[1];
      const status = payTok && stripeInvoices[payTok]?.paid ? 'Paid' : b.status;
      const cls = status === 'Paid' ? 'paid' : status === 'Overdue' ? 'overdue' : '';
      const pay = status !== 'Paid' && b.payUrl ? `<a class="paybtn" href="${escapeHtml(b.payUrl)}" rel="noopener noreferrer">Pay now</a>` : '';
      if (pay) anyPay = true;
      const pdf = st().files[`d:${scope}|${b.number}`] ? `<a class="pdf" href="/c/${escapeHtml(token)}/invoice/${encodeURIComponent(b.number)}.pdf" download>PDF<span class="sr"> of invoice ${escapeHtml(b.number)}</span></a>` : '';
      const auto = b.autopay && status !== 'Paid' ? '<br><span class="small">Paid automatically on the due date</span>' : '';
      h += `<tr><td><strong>${escapeHtml(b.number)}</strong><br><span class="small">${escapeHtml(b.label)}${b.due && status !== 'Paid' ? ' · ' + escapeHtml(b.due) : ''}</span>${auto}</td>`
        + `<td class="r">${b.total ? escapeHtml(b.total) + '<br>' : ''}<span class="pill ${cls}">${escapeHtml(status)}</span><div class="acts">${pay}${pdf}</div></td></tr>`;
    }
    h += `</table><p class="small">${anyPay ? 'Paying opens a secure payment page. We never see your card number.' : 'Thank you for your business.'}</p></section>`;
    return h;
  }

  function quotesCard(snap, liveQuotes) {
    const list = (snap.quotes || []).map((q) => {
      // The customer's own answer on the quote page counts at once, before the app hears of it.
      const live = liveQuotes[q.token];
      const decided = live && (live.owner || '') === (snap.owner || '') ? live.decision?.decision : null;
      return { ...q, status: decided === 'accepted' ? 'accepted' : decided === 'declined' ? 'declined' : q.status };
    }).filter((q) => q.status === 'open' || q.status === 'accepted');
    if (!list.length) return '';
    let h = '<section class="card" id="quotes" aria-labelledby="quoteh"><h2 id="quoteh">Quotes</h2><table>';
    for (const q of list) {
      const open = q.status === 'open';
      const link = open ? `<a class="paybtn" href="/q/${escapeHtml(q.token)}">Review and sign</a>` : `<a class="pdf" href="/q/${escapeHtml(q.token)}/copy">Signed copy</a>`;
      h += `<tr><td><strong>Quote ${escapeHtml(q.number)}</strong><br><span class="small">${escapeHtml(q.label)}${open && q.validUntil ? ` · Valid until ${escapeHtml(q.validUntil)}` : ''}</span></td>`
        + `<td class="r">${q.total ? escapeHtml(q.total) + '<br>' : ''}<span class="pill ${open ? '' : 'paid'}">${open ? 'Open' : 'Signed'}</span><div class="acts">${link}</div></td></tr>`;
    }
    return `${h}</table></section>`;
  }

  /** The cards the client page adds for phase 6, in order, and the chips that jump to them. */
  function sections(token, snap) {
    const s = st();
    const stripeInvoices = (s.stripe && s.stripe.invoices) || {};
    const parts = { invoices: invoicesCard(token, snap, stripeInvoices), quotes: quotesCard(snap, s.quotes || {}), history: historyCard(token, snap) };
    return parts;
  }

  function timeZoneOf(scope) { return settingsOf(scope).timeZone || 'UTC'; }

  // ---- serving files to the client page
  function servePhoto(req, res, token, id) {
    const snap = st().snapshots[token];
    const f = PHOTO_RE.test(id) ? st().files[`p:${id}`] : null;
    const scope = snap ? snap.owner || '' : null;
    const visit = f && snap && f.owner === scope && f.ref === snap.ref ? visitsOf(scope, snap.ref).find((v) => v.id === f.visit) : null;
    const ok = visit && visiblePhotos(scope, snap.ref, visit).some((p) => p.id === id);
    const body = ok ? files.get(f.owner, f.name) : null;
    if (!body) return sendJson(res, 404, { error: 'Not found' });
    res.writeHead(200, { 'content-type': 'image/jpeg', 'content-length': body.length, 'cache-control': 'private, max-age=86400', 'x-content-type-options': 'nosniff',
      'referrer-policy': 'no-referrer', 'x-robots-tag': 'noindex', 'cross-origin-resource-policy': 'cross-origin' });   // report emails show it from the mail app
    res.end(req.method === 'HEAD' ? undefined : body);
  }

  function servePdf(req, res, token, number) {
    const snap = st().snapshots[token];
    const scope = snap ? snap.owner || '' : null;
    const listed = snap && (snap.bills || []).some((b) => b.number === number);
    const f = listed ? st().files[`d:${scope}|${number}`] : null;
    const body = f && f.owner === scope ? files.get(f.owner, f.name) : null;
    if (!body) return sendJson(res, 404, { error: 'Not found' });
    res.writeHead(200, { 'content-type': 'application/pdf', 'content-length': body.length, 'cache-control': 'private, no-store', 'x-content-type-options': 'nosniff',
      'referrer-policy': 'no-referrer', 'x-robots-tag': 'noindex', 'content-disposition': `attachment; filename="invoice-${number.replace(/[^A-Za-z0-9-]/g, '')}.pdf"` });
    res.end(req.method === 'HEAD' ? undefined : body);
  }

  /** Photos a visit of this property shows on its page, for the report email: absolute links are made by the caller. */
  function reportPhotos(scope, ref, visitId) {
    const visit = visitsOf(scope, ref).find((v) => v.id === visitId);
    return visit ? visiblePhotos(scope, ref, visit).map((p) => ({ id: p.id, kind: p.kind })) : [];
  }
  const findVisit = (scope, ref, visitId) => visitsOf(scope, ref).find((v) => v.id === visitId) || null;

  return {
    purge, removeBusiness, sections, timeZoneOf, reportPhotos, findVisit, servePhoto, servePdf,
    /** Owner API; returns false when the path is not one of these. */
    async handleApi(req, res, path, url, auth) {
      if (path === '/v1/portal/history' && req.method === 'PUT') { await putHistory(req, res, auth); return true; }
      const ph = path.match(/^\/v1\/portal\/photos\/([^/]+)$/);
      if (ph && req.method === 'PUT') { await putPhoto(req, res, auth, ph[1], url); return true; }
      if (auth.crew) return false;
      if (path === '/v1/portal/invoice-pdf' && req.method === 'PUT') { await putInvoicePdf(req, res, auth, url); return true; }
      if (path === '/v1/portal/client-data' && req.method === 'PUT') { await putClientData(req, res, auth); return true; }
      return false;
    },
    _files: () => files,
  };
}
