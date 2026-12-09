// Ridgeline Ops client portal: the private page each client opens, the request inbox for the owner, and email sending.
// Zero dependencies. Stores no phone numbers or email addresses: only a page token, the address label, a status and requests.
import crypto from 'node:crypto';
import fs from 'node:fs';
import { PRIVACY, TERMS_URL, cleanSupportEmail, privacySections, supportSections } from './legal.mjs';
import { createEmbed, parseEmbedOrigins, cleanPublicUrl } from './embed.mjs';
import { SALT_RE, HASH_RE, cleanReviewUrl } from './lookup.mjs';
import { createBlast } from './blast.mjs';
import { createQuotes } from './quotes.mjs';
import { createStripe, loadStripeConfig } from './stripe.mjs';
import { createQbo, loadQboConfig } from './qbo.mjs';
import { createHistory } from './history.mjs';
import { createNotices, noticeKeyFrom, REPORT_DELAY_MINUTES } from './notices.mjs';
import path from 'node:path';

const TOKEN_RE = /^[A-Za-z0-9_-]{22,64}$/;
// Hosted server: each business (company) gets an id and its own private publish key (POST /v1/portal/companies).
export const COMPANY_RE = /^[0-9a-f]{24}$/;
// A crew key's label: the app uses the team member's id. A site's `ref`: the app's own id for the property (a random UUID),
// so a crew phone, which has its own page tokens, can still send live times for the business's pages.
const LABEL_RE = /^[A-Za-z0-9_-]{1,64}$/;
const REF_RE = /^[A-Za-z0-9-]{8,64}$/;
const MAX_CREW_KEYS = 200;
const STATUSES = new Set(['planned', 'done', 'skipped', 'notExpected']);
const KINDS = new Set(['service', 'urgent', 'skip']);
// The crew's own Venmo, PayPal and Cash App links. Tip and coffee buttons lead to a page that lists them; nothing is paid through this server.
const PAY_APPS = [['venmoURL', 'venmoUrl', 'venmo', 'Venmo'], ['paypalURL', 'paypalUrl', 'paypal', 'PayPal'], ['cashappURL', 'cashAppUrl', 'cashapp', 'Cash App']];
const PAY_REASONS = { tip: ['Tip the crew', '\u{1F4B5}', 'Thank the crew for clearing your property.'], coffee: ['Send a coffee', '\u2615', 'Buy the crew a coffee on a cold morning.'] };
const MAX_THANKS_CHARS = 200;
const REASONS = new Set(['leavingSoon', 'medical', 'visitorOrDelivery', 'other']);
const KIND_TEXT = { thanks: 'Message to your driver', service: 'Please service my property', urgent: 'I need to get out soon (urgent)', skip: 'Skip my property this storm' };
const REASON_TEXT = { leavingSoon: 'I need to leave soon', medical: 'Medical or care visit', visitorOrDelivery: 'Visitor or delivery coming', other: 'Other (explain below)' };
const STATUS_TEXT = { planned: 'Planned for this storm', done: 'Done', skipped: 'Not serviced this visit', notExpected: 'No service expected yet' };
// A day's route with no storm (lawn care, cleanups, a regular plow round): the app sends storm.kind "route".
const ROUTE_STATUS_TEXT = { planned: "On today's route", done: 'Done', skipped: 'Not serviced this visit', notExpected: 'No visit planned today' };
const statusTextOf = (s) => (s.routeDay ? ROUTE_STATUS_TEXT : STATUS_TEXT)[s.status];
const BILL_STATUSES = new Set(['Paid', 'Due', 'Overdue']);
// Same list as the app's PayLink.allowedHosts. The server never trusts the app: https only, known payment sites only.
const PAY_HOSTS = ['stripe.com', 'square.link', 'square.site', 'squareup.com', 'paypal.com', 'paypal.me', 'venmo.com', 'cash.app', 'intuit.com', 'quickbooks.com', 'waveapps.com', 'zellepay.com'];
export function cleanPayUrl(v) {
  if (typeof v !== 'string' || v.length > 500 || /\s/.test(v)) return '';
  let u; try { u = new URL(v); } catch { return ''; }
  if (u.protocol !== 'https:' || u.username || u.password || u.port || u.hash) return '';
  const host = u.hostname.toLowerCase();
  return PAY_HOSTS.some((h) => host === h || host.endsWith('.' + h)) ? u.href : '';
}
// A bill can also point at this server's own card pay page (/p/<token>, Stripe Connect), sent as a relative path.
export const cleanBillPayUrl = (v) => (typeof v === 'string' && /^\/p\/[A-Za-z0-9_-]{22,64}$/.test(v) ? v : cleanPayUrl(v));
const MAX_BILLS = 30;
const DAY = 86_400_000;
// Client activity the app turns into notifications on the owner's phone (GET /v1/portal/events). Only the page token, what
// was tapped or sent, and when: never a name. Tip, coffee and review are links out, so all the server knows is that the
// button was tapped, never whether anything was paid or posted.
const EVENT_KINDS = new Set(['note', 'tip', 'coffee', 'review', 'request']);
const TAP_KINDS = new Set(['tip', 'coffee', 'review']);
const MAX_EVENT_TEXT = 140;
const MAX_EVENTS_PER_BUSINESS = 500;

export function loadPortalConfig(env = process.env) {
  const num = (v, d) => (v !== undefined && v !== '' && Number.isFinite(Number(v)) ? Number(v) : d);
  return {
    ownerTokens: (env.API_TOKENS || '').split(',').map((t) => t.trim()).filter(Boolean),
    // Built into the app so the client tracker works with no setup: they may only register a business (POST
    // /v1/portal/companies), which returns that business's own publish key. Everything else needs that key.
    appTokens: (env.PORTAL_APP_TOKENS || '').split(',').map((t) => t.trim()).filter(Boolean),
    registerPerIpPerHour: num(env.PORTAL_REGISTER_PER_IP_HOUR, 10),
    registerPerHour: num(env.PORTAL_REGISTER_PER_HOUR, 300),        // for the whole server
    maxCompanies: num(env.PORTAL_MAX_COMPANIES, 20_000),
    maxSitesPerCompany: num(env.PORTAL_MAX_SITES_PER_COMPANY, 2000),
    companyEmailDailyCap: num(env.PORTAL_COMPANY_EMAIL_DAILY_CAP, 200),
    // A business registered less than a day ago (anyone with the app can register one) gets a smaller share, so a
    // throwaway registration cannot send hundreds of emails from the business's address straight away.
    newCompanyEmailDailyCap: num(env.PORTAL_NEW_COMPANY_EMAIL_DAILY_CAP, 40),
    dataFile: env.PORTAL_DATA_FILE || '',
    resendKey: env.RESEND_API_KEY || '',
    emailUrl: env.EMAIL_API_URL || 'https://api.resend.com/emails',
    fromEmail: env.FROM_EMAIL || '',
    replyTo: env.REPLY_TO_EMAIL || '',
    emailDailyCap: num(env.EMAIL_DAILY_CAP, 300),
    maxSites: num(env.PORTAL_MAX_SITES, 500),
    ipLimitPerMinute: num(env.PORTAL_IP_LIMIT_PER_MIN, 120),
    requestsPerTokenPerHour: num(env.PORTAL_REQUESTS_PER_HOUR, 3),
    maxPendingPerToken: num(env.PORTAL_MAX_PENDING, 5),
    snapshotTtlDays: num(env.PORTAL_SNAPSHOT_TTL_DAYS, 240),        // a client's link lasts the whole winter
    requestTtlDays: num(env.PORTAL_REQUEST_TTL_DAYS, 30),          // client activity events are kept as long as requests
    eventsPerTokenPerHour: num(env.PORTAL_EVENTS_PER_HOUR, 10),     // per client page: taps, notes and requests together
    eventRepeatMinutes: num(env.PORTAL_EVENT_REPEAT_MIN, 10),       // the same button tapped again within this is one event
    maxBodyBytes: num(env.PORTAL_MAX_BODY_BYTES, 500_000),
    maxEmailBodyBytes: num(env.PORTAL_MAX_EMAIL_BODY_BYTES, 3_000_000),     // owner only: an invoice PDF is attached
    trustProxy: env.TRUST_PROXY === '1',
    // Shown on the public /support page. Left out of the page when unset or not an email address.
    supportEmail: cleanSupportEmail(env.SUPPORT_EMAIL),
    // Websites allowed to show the /embed/* widget in a frame. Unset: any website (see embed.mjs and the README).
    embedOrigins: parseEmbedOrigins(env.EMBED_ORIGINS).origins,
    embedOriginsInvalid: parseEmbedOrigins(env.EMBED_ORIGINS).invalid,
    publicUrl: cleanPublicUrl(env.PUBLIC_URL),
    // Website tracker sign-in (lookup.mjs): email address and house number, checked against salted hashes (see the README).
    lookupPerIp: num(env.PORTAL_LOOKUP_PER_IP, 10),               // tries per connection per window
    lookupGlobal: num(env.PORTAL_LOOKUP_GLOBAL, 300),             // tries for the whole server per window
    lookupWindowMinutes: num(env.PORTAL_LOOKUP_WINDOW_MIN, 10),
    lookupMinMs: num(env.PORTAL_LOOKUP_MIN_MS, 250),              // every answer takes at least this long
    // Card payments through Stripe Connect (stripe.mjs): off until STRIPE_SECRET_KEY and STRIPE_WEBHOOK_SECRET are set.
    stripe: loadStripeConfig(env),
    // QuickBooks Online sync (qbo.mjs): off until QBO_CLIENT_ID, QBO_CLIENT_SECRET and QBO_REDIRECT_URI are set.
    qbo: loadQboConfig(env),
    // Service history photos and invoice PDFs on client pages (history.mjs): on disk next to the data file.
    filesDir: env.PORTAL_FILES_DIR || (env.PORTAL_DATA_FILE ? path.join(path.dirname(env.PORTAL_DATA_FILE), 'portal-files') : ''),
    photoTotalBytes: num(env.PORTAL_PHOTO_MAX_MB, 700) * 1_000_000,          // all businesses together; keep under the disk size
    photoBusinessBytes: num(env.PORTAL_PHOTO_BUSINESS_MB, 150) * 1_000_000,  // one business: its oldest photos go first past this
    // Automatic customer emails (notices.mjs): stored addresses are encrypted with a key from NOTICE_KEY (or API_TOKENS).
    noticeKey: noticeKeyFrom(env),
    reportDelayMinutes: num(env.NOTICE_REPORT_DELAY_MIN, REPORT_DELAY_MINUTES),
  };
}

const digest = (s) => crypto.createHash('sha256').update(s).digest();

/** Text from outside is shown only after this: control characters removed, length limited. */
export function cleanText(v, max) {
  if (typeof v !== 'string') return '';
  return v.replace(/[\u0000-\u001f\u007f]/g, ' ').replace(/\s+/g, ' ').trim().slice(0, max);
}

/** An amount in the business's currency, from the app's whole minor units (cents, or yen for a 0-decimal currency),
 *  ISO code and number of decimals. Returns '' when anything is not valid, so the app's own text is used instead. */
export function formatMoney(minor, currency, minorUnits = 2) {
  if (!Number.isSafeInteger(minor) || typeof currency !== 'string' || !/^[A-Z]{3}$/.test(currency)) return '';
  if (!Number.isInteger(minorUnits) || minorUnits < 0 || minorUnits > 3) return '';
  try {
    const f = new Intl.NumberFormat('en', { style: 'currency', currency, currencyDisplay: 'narrowSymbol', minimumFractionDigits: minorUnits, maximumFractionDigits: minorUnits });
    return f.format(minor / 10 ** minorUnits);
  } catch { return ''; }
}

export function escapeHtml(s) {
  return String(s).replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
}

export function isValidEmail(t) {
  if (typeof t !== 'string' || t.length > 254 || t !== t.trim() || /[\s,;<>]/.test(t)) return false;
  const parts = t.split('@');
  if (parts.length !== 2 || !parts[0] || parts[0].length > 64) return false;
  const d = parts[1];
  return d.includes('.') && !d.startsWith('.') && !d.endsWith('.') && !d.includes('..');
}

const ASSET_TYPES = { 'leaflet.js': 'text/javascript; charset=utf-8', 'leaflet.css': 'text/css; charset=utf-8', 'portal.js': 'text/javascript; charset=utf-8', 'frame.js': 'text/javascript; charset=utf-8', 'sign.js': 'text/javascript; charset=utf-8' };
// A truck position older than this is not shown. The app sends one about every minute while it is sharing (even standing
// still), so four minutes allows a few missed sends and no more: a phone that was locked or lost signal must not leave a truck
// parked on the client's map at a place it left long ago.
const TRUCK_FRESH_MS = 4 * 60_000;
const PUBLIC_PAGES = new Set(['/privacy', '/support', '/terms']);
const MAX_TRUCKS = 10;
// A live arrival time from a crew's phone (PUT /v1/portal/eta) is used while it is this fresh. The phone sends one at least
// every 5 minutes while it shares its position; after that the page goes back to the planned window from the snapshot.
const ETA_FRESH_MS = 8 * 60_000;
const HOUR = 3_600_000;

/** A valid IANA time zone name, or 'UTC'. */
export function cleanTimeZone(v) {
  if (typeof v !== 'string' || v.length > 64 || !/^[A-Za-z0-9_+\-/]+$/.test(v)) return 'UTC';
  try { new Intl.DateTimeFormat('en-US', { timeZone: v }); return v; } catch { return 'UTC'; }
}

/** "8:10 AM" in the business's time zone (sent by the phone). */
export function clockText(ms, timeZone) {
  return new Intl.DateTimeFormat('en-US', { hour: 'numeric', minute: '2-digit', timeZone }).format(new Date(ms)).replace(/[\u202f\u00a0]/g, ' ');
}

/** "25 min", "1 h 5 min". */
function minutesText(min) {
  if (min < 60) return `${min} min`;
  const h = Math.floor(min / 60), m = min % 60;
  return m ? `${h} h ${m} min` : `${h} h`;
}

/**
 * What the page says about the arrival. `live` is the freshest entry a crew phone sent for this property (or null): then
 * "Arriving in about 25 min · around 8:10 AM", "Crew is at your property" or "Done at 8:42 AM". Without one, the snapshot's
 * planned window ("Expected between ...") stays.
 */
export function etaWording(s, live, t) {
  const plan = { eta: s.eta || '', etaLabel: s.eta ? 'Estimated arrival' : '', etaNote: '', etaState: 'plan', etaLive: false };
  if (!live || s.status !== 'planned') return plan;
  if (live.doneAt) return { eta: `Done at ${clockText(live.doneAt, live.timeZone)}`, etaLabel: 'Today', etaNote: '', etaState: 'done', etaLive: true };
  if (live.onSite) return { eta: 'Crew is at your property', etaLabel: 'Right now', etaNote: '', etaState: 'onSite', etaLive: true };
  const min = Math.round((live.arrival - t) / 60_000);
  const around = clockText(live.arrival, live.timeZone);
  const eta = min <= 1 ? `Arriving any minute · around ${around}` : `Arriving in about ${minutesText(min)} · around ${around}`;
  const lo = clockText(live.windowStart, live.timeZone), hi = clockText(live.windowEnd, live.timeZone);
  return { eta, etaLabel: 'Estimated arrival', etaNote: `Live from the crew's phone. Most likely between ${lo} and ${hi}.`, etaState: 'onTheWay', etaLive: true };
}

/** "3 stops before yours." / "You are next." (the website tracker says "before your house" and "You're next."). */
export function aheadText(view, embed) {
  if (!Number.isInteger(view.stopsAhead) || view.status !== 'planned' || view.etaState === 'onSite' || view.etaState === 'done') return '';
  if (view.stopsAhead === 0) return embed ? "You're next." : 'You are next.';
  return `${view.stopsAhead} ${view.stopsAhead === 1 ? 'stop' : 'stops'} ${embed ? 'before your house.' : 'before yours.'}`;
}

const SECURITY_HEADERS = {
  'Cache-Control': 'no-store',
  'X-Content-Type-Options': 'nosniff',
  'Referrer-Policy': 'no-referrer',            // the page address contains the token: never pass it on
  'X-Robots-Tag': 'noindex',
  'Strict-Transport-Security': 'max-age=31536000',     // ignored on plain http (local testing), honoured behind https
  // Scripts only from this server. Map tiles are the one outside request (OpenStreetMap), and only images.
  'Content-Security-Policy': "default-src 'none'; style-src 'self' 'unsafe-inline'; script-src 'self'; img-src 'self' https://tile.openstreetmap.org data:; connect-src 'self'; manifest-src 'self'; form-action 'self'; base-uri 'none'; frame-ancestors 'none'",
};

/** The invoices of one client page, as the app sends them in a snapshot or in client data. Null when the list is not valid. */
export function parseBills(list) {
  if (list === undefined) return [];
  if (!Array.isArray(list) || list.length > MAX_BILLS) return null;
  const out = [];
  for (const b of list) {
    if (!b || !BILL_STATUSES.has(b.status)) return null;
    // Amounts come as minor units plus the business currency (default US dollars) when the app sends them; older apps send text.
    const money = b.amountMinor !== undefined ? formatMoney(b.amountMinor, b.currency ?? 'USD', b.minorUnits ?? 2) : '';
    const bill = { number: cleanText(b.number, 24), label: cleanText(b.label, 120), total: money || cleanText(b.total, 24), status: b.status, due: cleanText(b.due, 40),
      payUrl: b.status === 'Paid' ? '' : cleanBillPayUrl(b.payURL ?? b.payUrl) };
    // For payment reminders (notices.mjs): the due day, automatic payment by saved card, and the app's own last reminder.
    if (typeof b.dueDate === 'string' && /^\d{4}-\d{2}-\d{2}$/.test(b.dueDate)) bill.dueDate = b.dueDate;
    if (b.autopay === true) bill.autopay = true;
    if (Number.isSafeInteger(b.lastReminderAt) && b.lastReminderAt > 0) bill.lastReminderAt = b.lastReminderAt;
    out.push(bill);
  }
  return out;
}

export function createPortal(config, deps = {}) {
  const fetchImpl = deps.fetch ?? fetch;
  const now = deps.now ?? (() => Date.now());
  const log = deps.log ?? ((l) => console.log(l));
  const ownerDigests = config.ownerTokens.map(digest);
  const appDigests = (config.appTokens || []).map(digest);
  const ipHits = new Map();
  const emailDaily = new Map();
  const registerHits = new Map();
  let registerAll = [];
  // companies: id -> { keyHash (sha256 hex of the publish key; the key itself is never stored), createdAt, lastUsedAt, public,
  //   crew: { <label>: { keyHash, createdAt } } }. A crew key (minted with the business key for one team member's phone)
  //   may only send truck positions and live arrival times for that business; it is revoked by deleting it.
  // Snapshots carry `owner` (a company id) once a business's key published them. Without one (written with an owner token,
  // or before companies existed) only owner tokens may change them.
  // events: client activity for the owner's notifications ({ seq, id, token, kind, at, text?, request?, owner }), see recordEvent.
  let state = { snapshots: {}, requests: [], companies: {}, events: [], eventSeq: 0 };
  let keyIndex = new Map();            // keyHash -> { id: company id, crew: label or null }
  let blast = null;                    // email blasts and unsubscribe links (blast.mjs); state.unsubs: token -> { owner, at, c, out? }
  let quotes = null;                   // quotes signed from a link (quotes.mjs); state.quotes, state.quoteEvents
  let stripePay = null;                // card payments through Stripe Connect (stripe.mjs); state.stripe
  let qbo = null;                      // QuickBooks Online sync (qbo.mjs); state.qbo
  let history = null;                  // service history, photos, invoice PDFs, client data (history.mjs); state.history, state.files
  let notices = null;                  // automatic customer emails (notices.mjs); state.notices
  // Truck positions are short-lived, so they live in memory only and are never saved to disk.
  const trucks = new Map();            // "<scope>|<label>" -> { scope, label, latitude, longitude, updatedAt }; scope is the company id, '' for owner tokens
  // Live arrival times from crew phones, also in memory only: page token -> ("<scope>|<truck label>" -> entry). Each phone sends the
  // stops on its own route, so a property's time comes from the crew whose route holds it.
  const etas = new Map();
  const assets = new Map();
  for (const [name, type] of Object.entries(ASSET_TYPES)) {
    try { assets.set(name, { type, body: fs.readFileSync(new URL(`./assets/${name}`, import.meta.url)) }); } catch { /* the page then simply has no map */ }
  }

  // ---- storage
  function load() {
    if (!config.dataFile || !fs.existsSync(config.dataFile)) return;
    try {
      const parsed = JSON.parse(fs.readFileSync(config.dataFile, 'utf8'));
      if (parsed && typeof parsed.snapshots === 'object' && Array.isArray(parsed.requests)) state = parsed;
      else throw new Error('bad shape');
      // Files from before businesses had their own keys have no companies: every snapshot stays owner-token-only.
      if (!state.companies || typeof state.companies !== 'object' || Array.isArray(state.companies)) state.companies = {};
      // Files from before client activity events have none.
      if (!Array.isArray(state.events)) state.events = [];
      if (!Number.isInteger(state.eventSeq) || state.eventSeq < 0) state.eventSeq = state.events.reduce((m, e) => Math.max(m, e.seq || 0), 0);
    } catch {
      // Keep the unreadable file for recovery instead of overwriting it.
      try { fs.renameSync(config.dataFile, `${config.dataFile}.unreadable-${now()}`); } catch { /* ignore */ }
      log('portal data file unreadable: set aside, starting empty');
    }
  }
  function purge() {
    const t = now();
    for (const [token, s] of Object.entries(state.snapshots)) if (t - Math.max(s.updatedAt || 0, s.touchedAt || 0) > config.snapshotTtlDays * DAY) delete state.snapshots[token];
    state.requests = state.requests.filter((r) => t - Date.parse(r.createdAt) <= config.requestTtlDays * DAY);
    state.events = state.events.filter((e) => t - Date.parse(e.at) <= config.requestTtlDays * DAY);
    // A business that has published nothing for as long as a page lasts, and has no page left, is forgotten (its key stops working;
    // the app registers again when it next publishes).
    const owners = new Set(Object.values(state.snapshots).map((s) => s.owner).filter(Boolean));
    for (const [id, c] of Object.entries(state.companies)) {
      if (!owners.has(id) && t - (c.lastUsedAt || c.createdAt || 0) > config.snapshotTtlDays * DAY) delete state.companies[id];
    }
    blast?.purge(t, state.companies);
    quotes?.purge(t, state.companies);
    stripePay?.purge(t, state.companies);
    qbo?.purge(t, state.companies);
    history?.purge(t, state.companies);
    notices?.purge(t, state.companies);
    indexKeys();
  }
  function indexKeys() {
    keyIndex = new Map();
    for (const [id, c] of Object.entries(state.companies)) {
      if (!c || typeof c.keyHash !== 'string') continue;
      keyIndex.set(c.keyHash, { id, crew: null });
      for (const [label, k] of Object.entries(c.crew || {})) if (k && typeof k.keyHash === 'string') keyIndex.set(k.keyHash, { id, crew: label });
    }
  }
  function save() {
    purge();
    if (!config.dataFile) return;
    const tmp = `${config.dataFile}.tmp`;
    fs.writeFileSync(tmp, JSON.stringify(state));
    fs.renameSync(tmp, config.dataFile);
  }
  load();
  purge();

  // ---- helpers
  const sendJson = (res, status, obj) => {
    const body = JSON.stringify(obj);
    res.writeHead(status, { 'content-type': 'application/json', 'content-length': Buffer.byteLength(body), 'cache-control': 'no-store', 'x-content-type-options': 'nosniff' });
    res.end(body);
  };
  const sendHtml = (res, status, html, extra = {}) => {
    res.writeHead(status, { 'content-type': 'text/html; charset=utf-8', 'content-length': Buffer.byteLength(html), ...SECURITY_HEADERS, ...extra });
    res.end(html);
  };
  const bearerDigest = (req) => {
    const h = req.headers.authorization || '';
    return h.startsWith('Bearer ') && h.length > 7 ? digest(h.slice(7)) : null;
  };
  const anyMatch = (list, d) => {
    let ok = false;
    for (const t of list) if (crypto.timingSafeEqual(t, d)) ok = true;
    return ok;
  };
  /** Who is calling: { owner: true } for an owner token (API_TOKENS, full access), { company: id } for a business's own
   *  publish key (only that business's pages), or null. The key is looked up by its SHA-256, so it is never compared as text. */
  const authOf = (req) => {
    const d = bearerDigest(req);
    if (!d) return null;
    if (anyMatch(ownerDigests, d)) return { owner: true, company: null, crew: null };
    const hit = keyIndex.get(d.toString('hex'));
    return hit && state.companies[hit.id] ? { owner: false, company: hit.id, crew: hit.crew } : null;
  };
  const isApp = (req) => { const d = bearerDigest(req); return Boolean(d) && anyMatch(appDigests, d); };
  /** A business may write a page it owns, or claim one nobody has published yet. Owner tokens may write any. */
  const mayWrite = (auth, token) => {
    if (auth.owner) return true;
    const s = state.snapshots[token];
    return !s || s.owner === auth.company;
  };
  /** A page this caller may see the requests of, send live times to, or delete. */
  const mayManage = (auth, token) => {
    const s = state.snapshots[token];
    return Boolean(s) && (auth.owner || s.owner === auth.company);
  };
  const scopeOf = (auth) => (auth.owner ? '' : auth.company);
  const readBody = (req, limit = config.maxBodyBytes) => new Promise((resolve, reject) => {
    let size = 0; let tooLarge = false; const chunks = [];
    req.on('data', (c) => {
      if (tooLarge) return;
      size += c.length;
      if (size > limit) { tooLarge = true; reject(Object.assign(new Error('too large'), { status: 413 })); return; }
      chunks.push(c);
    });
    req.on('end', () => resolve(Buffer.concat(chunks).toString('utf8')));
    req.on('error', reject);
  });
  const clientIp = (req) => {
    if (config.trustProxy) { const x = String(req.headers['x-forwarded-for'] || '').split(',')[0].trim(); if (x) return x; }
    return req.socket.remoteAddress || 'unknown';
  };
  const ipAllowed = (req) => {
    const t = now(); const ip = clientIp(req);
    const recent = (ipHits.get(ip) ?? []).filter((x) => t - x < 60_000);
    if (recent.length >= config.ipLimitPerMinute) return false;
    recent.push(t); ipHits.set(ip, recent);
    if (ipHits.size > 5000) for (const [k, v] of ipHits) if (t - v[v.length - 1] >= 60_000) ipHits.delete(k);   // never grow without bound
    return true;
  };
  async function jsonBody(req, res, limit) {
    try { return JSON.parse(await readBody(req, limit)); }
    catch (e) {
      if (e.status === 413) { res.on('finish', () => req.destroy()); sendJson(res, 413, { error: 'Request too large' }); }
      else sendJson(res, 400, { error: 'Body must be JSON' });
      return undefined;
    }
  }

  // ---- the client page
  function page(title, inner, extra = {}) {
    return `<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">${extra.listed ? '' : '<meta name="robots" content="noindex">'}<meta name="theme-color" content="#1b1b1d"><meta name="color-scheme" content="dark light"><meta name="apple-mobile-web-app-capable" content="yes"><title>${escapeHtml(title)}</title>${extra.head || ''}<style>
:root{--page:#1b1b1d;--card:#2a2a2d;--pill:#38383c;--text:#f5f5f7;--muted:#a1a1a8;--line:rgba(255,255,255,.08);--brand:#0a84ff;--accent:#0070e0;--link:#4da3ff;--accent-soft:rgba(10,132,255,.16);--violet-soft:rgba(125,92,255,.2);--violet-text:#b9a6ff;--ok:#34c759;--ok-soft:rgba(52,199,89,.18);--warn:#ff9f0a;--warn-soft:rgba(255,159,10,.18);--gift:#3a2f17;--gift-text:#ffd27a;--field:#333337}
@media (prefers-color-scheme: light){:root{--page:#f2f2f7;--card:#fff;--pill:#e5e5ea;--text:#14202e;--muted:#5b6b7e;--line:rgba(0,0,0,.08);--accent:#0066cc;--link:#0066cc;--accent-soft:#eaf3fc;--violet-soft:#efeaff;--violet-text:#5b3fd6;--ok-soft:#e3f4ea;--warn-soft:#fde8d2;--gift:#fff3d6;--gift-text:#7a4b00;--field:#fff}}
body{font-family:-apple-system,BlinkMacSystemFont,"SF Pro Text",Helvetica,Arial,sans-serif;margin:0;background:var(--page);color:var(--text);-webkit-font-smoothing:antialiased}main{max-width:34rem;margin:0 auto;padding:16px 16px 40px}
a{color:var(--link)}.card{background:var(--card);border:1px solid var(--line);border-radius:22px;padding:18px;margin:0 0 14px}
h1{font-size:1.75rem;line-height:1.15;margin:.15rem 0 .5rem;font-weight:800;letter-spacing:-.01em}h2{font-size:1.15rem;margin:0 0 .7rem;font-weight:700}
.status{display:inline-block;padding:.35rem .8rem;border-radius:999px;background:var(--accent-soft);color:var(--link);font-weight:700;font-size:.95rem}.done{background:var(--ok-soft);color:var(--ok)}.skipped{background:var(--warn-soft);color:var(--warn)}
#eta{font-size:1.35rem;font-weight:700;margin:.15rem 0 .2rem}.etalabel{margin:.9rem 0 0;text-transform:uppercase;letter-spacing:.08em;font-weight:700;font-size:.75rem}
label{display:block;margin:.6rem 0;font-weight:600}textarea,select,input{width:100%;font:inherit;padding:.8rem 1rem;box-sizing:border-box;border-radius:18px;border:1px solid var(--line);background:var(--field);color:var(--text);margin-top:.35rem}
button{font:inherit;font-weight:700;padding:.85rem 1.3rem;border:0;border-radius:999px;background:var(--accent);color:#fff;margin-top:.8rem;width:100%}
.small{font-size:.88rem;color:var(--muted)}table{width:100%;border-collapse:collapse}td{padding:.6rem 0;border-top:1px solid var(--line);vertical-align:top}td.r{text-align:right}
.pill{font-size:.8rem;font-weight:700;padding:.15rem .55rem;border-radius:999px;background:var(--accent-soft);color:var(--link)}.pill.paid{background:var(--ok-soft);color:var(--ok)}.pill.overdue{background:var(--warn-soft);color:var(--warn)}
.paybtn{display:inline-block;margin-top:.45rem;padding:.5rem 1rem;border-radius:999px;background:var(--accent);color:#fff;font-weight:700;text-decoration:none}
.btn{display:inline-block;box-sizing:border-box;margin:.3rem .4rem 0 0;padding:.8rem 1.3rem;border-radius:999px;background:var(--accent);color:#fff;font-weight:700;text-decoration:none}.btn.alt{background:var(--pill);color:var(--text)}button.alt{background:var(--pill);color:var(--text)}
.btn.payapp{display:block;width:100%;text-align:center;margin:.6rem 0 0;font-size:1.1rem;padding:1rem}
.tipbtn{display:inline-block;margin:.3rem .4rem 0 0;padding:.75rem 1.1rem;border-radius:999px;background:var(--gift);color:var(--gift-text);font-weight:700;text-decoration:none}
#map{height:300px;border-radius:16px;overflow:hidden}.pin-site{display:block;width:18px;height:18px;border-radius:50%;background:var(--brand);border:3px solid #fff;box-shadow:0 0 0 2px var(--brand)}.pin-truck{display:block;font-size:24px;line-height:28px;text-align:center}
input[type=radio]{width:auto;margin:0 .5rem 0 0}
.doc p,.doc li{line-height:1.5}.doc ul{padding-left:1.2rem;margin:.2rem 0}.doc li{margin:.45rem 0}.doc h2{margin-top:1.3rem}.doc h2:first-of-type{margin-top:.4rem}.nav{text-align:center}.nav a{margin:0 .5rem}
.chips{display:flex;flex-wrap:wrap;gap:8px;margin:0 0 14px}.chips a{padding:.55rem 1rem;border-radius:999px;background:var(--card);border:1px solid var(--line);color:var(--text);font-weight:600;text-decoration:none;font-size:.95rem}
h3{font-size:1rem;margin:0;font-weight:700}.visit{border-top:1px solid var(--line);padding:.9rem 0}.visit:first-of-type{border-top:0;padding-top:.2rem}.vhead{display:flex;justify-content:space-between;align-items:center;gap:.6rem}.vhead .pill{white-space:nowrap}
.facts{display:grid;grid-template-columns:auto 1fr;gap:.25rem .8rem;margin:.6rem 0 0;font-size:.95rem}.facts dt{color:var(--muted)}.facts dd{margin:0}
.photos{list-style:none;padding:0;margin:.7rem 0 0;display:grid;grid-template-columns:repeat(2,1fr);gap:8px}.photos li{margin:0}.photos img{display:block;width:100%;height:auto;aspect-ratio:4/3;object-fit:cover;border-radius:12px;background:var(--pill)}.photos .small{display:block;margin-top:.2rem}
.acts{margin-top:.4rem;display:flex;flex-direction:column;align-items:flex-end;gap:6px}.acts a{margin:0;white-space:nowrap}.pdf{display:inline-block;padding:.5rem .9rem;border-radius:999px;background:var(--pill);color:var(--text);font-weight:700;text-decoration:none}
.sr{position:absolute;width:1px;height:1px;overflow:hidden;clip:rect(0 0 0 0);white-space:nowrap}
.reqs{list-style:none;padding:0;margin:0}.reqs>li{border-top:1px solid var(--line);padding:.7rem 0}.reqs>li:first-child{border-top:0;padding-top:0}
.timeline{list-style:none;padding:0;margin:.4rem 0 0}.timeline li{position:relative;padding:0 0 .45rem 1.2rem;font-size:.95rem}.timeline .dot{position:absolute;left:0;top:.4rem;width:.55rem;height:.55rem;border-radius:50%;background:var(--muted)}
.timeline .ok .dot{background:var(--ok)}.timeline .no .dot{background:var(--warn)}.timeline .wait{color:var(--muted)}
.embed main{max-width:none;padding:8px}.embed .card{margin:0 0 10px;padding:16px}.embed h1{font-size:1.35rem}.embed #map{height:220px}.err{color:var(--warn);font-weight:600}</style></head><body${extra.bodyAttrs || ''}><main>${inner}</main>${extra.tail || ''}</body></html>`;
  }
  const notFound = (res) => sendHtml(res, 404, page('Page not available', '<div class="card"><h1>This page is not available</h1><p>The link may be old or mistyped. Please contact your snow service provider.</p></div>'));
  /** Emails a day for one business: PORTAL_COMPANY_EMAIL_DAILY_CAP, or the smaller new-business share in its first day. */
  function companyEmailCap(company) {
    const c = company ? state.companies[company] : null;
    const young = c && Number.isFinite(c.createdAt) && now() - c.createdAt < DAY;
    return young ? Math.min(config.companyEmailDailyCap, config.newCompanyEmailDailyCap ?? config.companyEmailDailyCap) : config.companyEmailDailyCap;
  }
  blast = createBlast({ config, companyEmailCap, getState: () => state, save, now, fetchImpl, log, emailDaily, sendJson, sendHtml, page, jsonBody, readBody, ipAllowed,
    pageFor: (unsub, owner) => (notices ? notices.pageForUnsub(unsub, owner) : null) });
  quotes = createQuotes({ config, getState: () => state, save, now, log, sendJson, sendHtml, page, jsonBody, readBody, ipAllowed, escapeHtml, cleanText, clientIp, formatMoney });
  stripePay = createStripe({ config: config.stripe || loadStripeConfig({}), portalConfig: config, getState: () => state, save, now, fetchImpl, log, sendJson, sendHtml, page,
    jsonBody, ipAllowed, escapeHtml, cleanText, formatMoney, emailDaily });
  qbo = createQbo({ config: config.qbo || loadQboConfig({}), portalConfig: config, getState: () => state, save, now, fetchImpl, log, sendJson, sendHtml, page,
    jsonBody, ipAllowed, escapeHtml });
  notices = createNotices({ config, companyEmailCap, getState: () => state, save, now, fetchImpl, log, emailDaily, sendJson, jsonBody, escapeHtml, cleanText, isValidEmail, cleanTimeZone,
    history: () => history });
  history = createHistory({ config, getState: () => state, save, now, log, sendJson, sendHtml, page, jsonBody, readBody, escapeHtml, cleanText, cleanTimeZone, formatMoney,
    parseBills, notices });
  if (deps.timers !== false) notices.start();

  // ---- map, weather, tips: what the client page adds on top of the status
  const round = (n, d) => Math.round(n * 10 ** d) / 10 ** d;
  const validCoord = (c) => c && typeof c === 'object' && Number.isFinite(c.latitude) && Number.isFinite(c.longitude)
    && Math.abs(c.latitude) <= 90 && Math.abs(c.longitude) <= 180 && !(c.latitude === 0 && c.longitude === 0);
  const cleanSite = (c) => (validCoord(c) ? { latitude: round(c.latitude, 3), longitude: round(c.longitude, 3) } : null);   // about 100 m: the property, not the doorstep
  const cleanWeather = (w) => (w && typeof w === 'object' ? { summary: cleanText(w.summary, 160), alerts: (Array.isArray(w.alerts) ? w.alerts : []).slice(0, 3).map((a) => cleanText(a, 120)).filter(Boolean) } : null);

  /** The live arrival entry to show for a page: done beats on site beats on the way, then the earliest arrival. Only fresh
   *  entries count, and only ones sent after the snapshot was published for the same day's work (a new storm or day starts clean). */
  function liveEta(token, s, t) {
    const per = etas.get(token);
    if (!per) return null;
    let best = null;
    const rank = (e) => (e.doneAt ? 0 : e.onSite ? 1 : 2);
    for (const [label, e] of per) {
      if (t - e.updatedAt > ETA_FRESH_MS || e.stormId !== s.stormId) { per.delete(label); continue; }
      if (!best || rank(e) < rank(best) || (rank(e) === rank(best) && (e.doneAt ? e.doneAt > best.doneAt : e.arrival < best.arrival))) best = e;
    }
    if (per.size === 0) etas.delete(token);
    return best;
  }

  /** What the page and the live updates show. Trucks appear only for a property that is waiting for service, and only while the position is fresh. */
  function liveView(token) {
    const s = state.snapshots[token];
    const t = now();
    // Only this business's trucks: a page published with a business's key shows that business's trucks; an owner-token page shows the owner-token trucks.
    const scope = s.owner || '';
    const live = [...trucks.values()].filter((x) => x.scope === scope && t - x.updatedAt <= TRUCK_FRESH_MS);
    const age = (x) => Math.max(0, Math.round((t - x.updatedAt) / 1000));
    const eta = liveEta(token, s, t);
    const words = etaWording(s, eta, t);
    // A crew phone that saw the visit finish says so at once; the next snapshot from the app agrees.
    const status = words.etaState === 'done' ? 'done' : s.status;
    let stopsAhead = Number.isInteger(s.stopsAhead) ? s.stopsAhead : null;
    if (words.etaState === 'onTheWay') stopsAhead = eta.stopsAhead;
    if (words.etaState === 'onSite' || words.etaState === 'done') stopsAhead = null;
    return {
      status, statusText: status === s.status ? statusTextOf(s) : statusTextOf({ ...s, status }), ...words, stopsAhead,
      site: s.siteLocation || null,
      // ageSeconds lets the page say "seen 2 min ago" instead of showing an old position as if it were live.
      trucks: status === 'planned' ? live.map((x) => ({ label: x.label, latitude: x.latitude, longitude: x.longitude, ageSeconds: age(x) })) : [],
      weather: s.weather || null, updatedAt: s.updatedAt,
    };
  }

  /** The arrival lines of the client page and the website tracker, filled the same way `portal.js` fills them on each poll. */
  function etaHtml(view, embed) {
    const hide = (on) => (on ? '' : ' style="display:none"');
    return `<p class="small etalabel" id="etalabel"${hide(view.eta)}>${escapeHtml(view.etaLabel)}</p><p id="eta"${hide(view.eta)}>${escapeHtml(view.eta)}</p>`
      + `<p class="small" id="etanote"${hide(view.etaNote)}>${escapeHtml(view.etaNote)}</p>`
      + `<p${embed ? '' : ' class="small"'} id="ahead" aria-live="polite">${escapeHtml(aheadText(view, embed))}</p>`;
  }
  const jsonForScript = (o) => JSON.stringify(o).replace(/</g, '\\u003c').replace(/\u2028|\u2029/g, ' ');

  /** "Dec 5, 7:02 AM" in the business's time zone (from the app), or in UTC with the zone said. */
  function whenText(iso, tz) {
    const ms = Date.parse(iso);
    if (!Number.isFinite(ms)) return '';
    const text = new Intl.DateTimeFormat('en-US', { timeZone: tz, month: 'short', day: 'numeric', hour: 'numeric', minute: '2-digit' }).format(new Date(ms)).replace(/[\u202f\u00a0]/g, ' ');
    return tz === 'UTC' ? `${text} UTC` : text;
  }

  /** The client's requests and notes of the last weeks, newest first, each with what happened to it and when. */
  function requestsCard(token, s) {
    const mine = state.requests.filter((r) => r.token === token).sort((a, b) => b.createdAt.localeCompare(a.createdAt)).slice(0, 8);
    if (!mine.length) return '';
    const tz = history.timeZoneOf(s.owner || '');
    let html = '<section class="card" id="requests" aria-labelledby="reqh"><h2 id="reqh">Your requests</h2><ul class="reqs">';
    for (const r of mine) {
      const what = KIND_TEXT[r.kind] + (r.reason ? ` (${REASON_TEXT[r.reason]})` : '');
      const steps = [`<li><span class="dot"></span>Sent <time datetime="${escapeHtml(r.createdAt)}">${escapeHtml(whenText(r.createdAt, tz))}</time>${r.note && r.kind !== 'thanks' ? `<br><span class="small">Your note: ${escapeHtml(r.note)}</span>` : ''}</li>`];
      if (r.kind === 'thanks') {
        steps.push(r.status === 'pending' ? '<li class="wait"><span class="dot"></span>Waiting for the crew to read it</li>' : `<li class="ok"><span class="dot"></span>Read by the crew${r.decidedAt ? ` <time datetime="${escapeHtml(r.decidedAt)}">${escapeHtml(whenText(r.decidedAt, tz))}</time>` : ''}</li>`);
      } else if (r.status === 'pending') {
        steps.push('<li class="wait"><span class="dot"></span>Waiting for an answer</li>');
      } else {
        const word = r.status === 'accepted' ? 'Accepted' : 'Declined';
        steps.push(`<li class="${r.status === 'accepted' ? 'ok' : 'no'}"><span class="dot"></span>${word}${r.decidedAt ? ` <time datetime="${escapeHtml(r.decidedAt)}">${escapeHtml(whenText(r.decidedAt, tz))}</time>` : ''}${r.message ? `<br><span class="small">${escapeHtml(r.message)}</span>` : ''}</li>`);
      }
      html += `<li><strong>${escapeHtml(what)}</strong><ol class="timeline">${steps.join('')}</ol></li>`;
    }
    return `${html}</ul></section>`;
  }

  function renderClientPage(token, sentFlag) {
    const s = state.snapshots[token];
    let html = `<div class="card"><p class="small">${escapeHtml(s.company)}</p><h1>${escapeHtml(s.label)}</h1>`;
    if (s.stormName) html += `<p>${escapeHtml(s.stormName)}${s.expected ? ': ' + escapeHtml(s.expected) : ''}</p>`;
    const view = liveView(token);
    const statusClass = view.status === 'done' ? 'done' : view.status === 'skipped' ? 'skipped' : '';
    html += `<p><span class="status ${statusClass}" id="status">${escapeHtml(view.statusText)}</span></p>`;
    if (s.detail) html += `<p>${escapeHtml(s.detail)}</p>`;
    html += etaHtml(view, false);
    html += `<p>${s.canRequest ? '<a class="btn" href="#ask">Request service</a>' : ''}<a class="btn alt" href="#thanks">Say thanks</a></p>`;
    if (s.summary) html += `<p class="small">${escapeHtml(s.summary)}</p>`;
    // The script rewrites the time in the reader's own time zone; without scripts it stays in UTC, and says so.
    html += `<p class="small">Updated <span id="updated">${escapeHtml(new Date(s.updatedAt).toUTCString())}</span>. Forecasts can change.</p></div>`;
    if (sentFlag === 'thanks') html += '<div class="card" role="status"><p><strong>Message sent.</strong> Thank you! Your driver will see it.</p></div>';
    else if (sentFlag) html += '<div class="card" role="status"><p><strong>Request sent.</strong> Your snow service will review it. This page shows their answer.</p></div>';
    const extra = history.sections(token, s);
    const requests = requestsCard(token, s);
    // Jump links to the parts of a long page, only for the parts that are there.
    const chips = [[extra.invoices, 'invoices', 'Invoices'], [extra.quotes, 'quotes', 'Quotes'], [extra.history, 'history', 'History'], [requests, 'requests', 'Requests']].filter(([h]) => h);
    if (chips.length >= 2) html += `<nav class="chips" aria-label="On this page">${chips.map(([, id, label]) => `<a href="#${id}">${label}</a>`).join('')}</nav>`;
    if (view.site && assets.has('leaflet.js')) {
      html += '<div class="card"><h2>Where is the truck?</h2><div id="map" role="img" aria-label="Map showing your property and the truck"></div><p class="small" id="mapnote"></p></div>';
    }
    if (s.weather && (s.weather.summary || s.weather.alerts.length)) {
      html += `<div class="card"><h2>Weather</h2><p id="wxsummary">${escapeHtml(s.weather.summary)}</p><p class="small" id="wxalerts">${escapeHtml(s.weather.alerts.join(' · '))}</p><p class="small">From the National Weather Service. Forecasts can change.</p></div>`;
    }
    html += extra.invoices + extra.quotes + extra.history;
    html += `<div class="card" id="thanks"><h2>Say thanks</h2>`;
    if (s.payApps && s.payApps.length) {
      html += '<p class="small">Optional. You choose Venmo, PayPal or Cash App on the next page. The money goes straight to the crew.</p><p>';
      for (const [key, [label, emoji]] of Object.entries(PAY_REASONS)) html += `<a class="tipbtn" href="/c/${escapeHtml(token)}/pay?for=${key}">${emoji} ${escapeHtml(label)}</a>`;
      html += '</p>';
    }
    if (s.reviewURL) html += `<p><a class="btn alt" href="/c/${escapeHtml(token)}/review" rel="noopener noreferrer">Leave us a review</a></p>`;
    html += `<form method="post" action="/c/${escapeHtml(token)}/thanks"><label>Send a kind message to your driver
<textarea name="message" maxlength="${MAX_THANKS_CHARS}" rows="3" placeholder="Thank you for clearing the drive so early!"></textarea></label>
<label>Your first name (optional) <input name="from" maxlength="40" autocomplete="given-name"></label>
<button type="submit">Send message</button></form></div>`;
    html += requests;
    if (s.canRequest) {
      html += `<form class="card" id="ask" method="post" action="/c/${escapeHtml(token)}/request"><h2>Ask for something</h2>
<label><input type="radio" name="kind" value="service" checked> ${KIND_TEXT.service}</label>
<label><input type="radio" name="kind" value="urgent"> ${KIND_TEXT.urgent}</label>
<label><input type="radio" name="kind" value="skip"> ${KIND_TEXT.skip}</label>
<label>If urgent, why? <select name="reason"><option value="">Choose</option>${[...REASONS].map((r) => `<option value="${r}">${escapeHtml(REASON_TEXT[r])}</option>`).join('')}</select></label>
<label>Note (optional) <textarea name="note" maxlength="500" rows="3"></textarea></label>
<button type="submit">Send request</button>
<p class="small">Your snow service decides whether and when to come. Sending a request does not guarantee service.</p></form>`;
    }
    const mapOn = Boolean(view.site && assets.has('leaflet.js'));
    return page(`${s.label}: snow update`, html, {
      head: `<link rel="manifest" href="/c/${escapeHtml(token)}/manifest.webmanifest">${mapOn ? '<link rel="stylesheet" href="/assets/leaflet.css">' : ''}`,
      bodyAttrs: ` data-token="${escapeHtml(token)}"`,
      tail: `<script type="application/json" id="live">${jsonForScript(view)}</script>${mapOn ? '<script src="/assets/leaflet.js"></script>' : ''}<script src="/assets/portal.js"></script>`,
    });
  }

  function renderPayPage(token, reason) {
    const s = state.snapshots[token];
    const [label, emoji, line] = PAY_REASONS[reason] || PAY_REASONS.tip;
    let inner = `<div class="card"><h1>${emoji} ${escapeHtml(label)}</h1><p>${escapeHtml(line)} Pick the app you use. It opens the crew's own page there, and you choose the amount.</p><p>`;
    for (const a of s.payApps || []) inner += `<a class="btn payapp" href="${escapeHtml(a.url)}" rel="noopener noreferrer">${escapeHtml(a.label)}</a>`;
    inner += `</p><p class="small">Totally optional. Nothing is charged here. ${escapeHtml(s.company || 'Your snow service')} is told that this page was opened, never whether you paid or how much.</p><p><a href="/c/${escapeHtml(token)}">Back to my page</a></p></div>`;
    return page(`${label}`, inner, { head: '' });
  }

  const embed = createEmbed({ config, getState: () => state, page, escapeHtml, jsonForScript, liveView, etaHtml, ipAllowed, now, readBody, clientIp, securityHeaders: SECURITY_HEADERS,
    payReasons: PAY_REASONS, hasMap: () => assets.has('leaflet.js') });

  // ---- public pages for the App Store listing: no token, no client data, safe to index
  const pageNav = '<p class="small nav"><a href="/privacy">Privacy</a><a href="/support">Support</a><a href="/terms">Terms of use</a></p>';
  function renderPublicPage(path) {
    if (path === '/privacy') {
      const { title, sections } = privacySections(PRIVACY);
      let inner = `<div class="card doc"><h1>${escapeHtml(title)}</h1>`;
      for (const sec of sections) {
        inner += `<h2>${escapeHtml(sec.heading)}</h2>`;
        for (const p of sec.paragraphs) inner += `<p>${escapeHtml(p)}</p>`;
        if (sec.bullets.length) inner += `<ul>${sec.bullets.map((b) => `<li>${escapeHtml(b)}</li>`).join('')}</ul>`;
      }
      if (config.supportEmail) inner += `<h2>Contact</h2><p>Questions about privacy: <a href="mailto:${escapeHtml(config.supportEmail)}">${escapeHtml(config.supportEmail)}</a></p>`;
      return page('Privacy Policy: Ridgeline Ops', `${inner}</div>${pageNav}`, { listed: true });
    }
    if (path === '/support') {
      let inner = '<div class="card doc"><p class="small">Ridgeline Ops</p><h1>Support</h1>';
      for (const [heading, lines] of supportSections(config.supportEmail)) inner += `<h2>${escapeHtml(heading)}</h2>${lines.map((l) => `<p>${escapeHtml(l)}</p>`).join('')}`;
      if (config.supportEmail) inner += `<p><a class="btn" href="mailto:${escapeHtml(config.supportEmail)}">Email support</a></p>`;
      return page('Support: Ridgeline Ops', `${inner}</div>${pageNav}`, { listed: true });
    }
    const inner = `<div class="card doc"><p class="small">Ridgeline Ops</p><h1>Terms of use</h1>
<p>Ridgeline Ops is licensed to you under Apple's standard Licensed Application End User License Agreement (EULA). There are no other terms.</p>
<p><a class="btn" href="${TERMS_URL}" rel="noopener noreferrer">Read Apple's standard EULA</a></p>
<p class="small">${TERMS_URL}</p>
<p>Plans are subscriptions bought with your Apple ID. They renew until you cancel in Settings on your iPhone, at least 24 hours before the renewal date. See <a href="/support">Support</a> for how to cancel or restore a plan, and <a href="/privacy">Privacy</a> for what the app does with your data.</p></div>`;
    return page('Terms of use: Ridgeline Ops', `${inner}${pageNav}`, { listed: true });
  }

  // ---- owner API
  /** A truck's position, sent every half minute while its crew shares location. Each truck is added or updated by its label, so
   *  several trucks can share at once; `remove` takes a truck off the map when its crew stops. Kept in memory only. */
  async function putTrucks(req, res, auth) {
    const body = await jsonBody(req, res); if (body === undefined) return;
    const scope = scopeOf(auth);
    const key = (label) => `${scope}|${label}`;
    if (!body || !Array.isArray(body.trucks) || body.trucks.length > MAX_TRUCKS || (body.remove !== undefined && (!Array.isArray(body.remove) || body.remove.length > MAX_TRUCKS))) {
      return sendJson(res, 400, { error: `trucks and remove must be lists of at most ${MAX_TRUCKS}` });
    }
    const incoming = [];
    for (const x of body.trucks) {
      if (!validCoord(x)) return sendJson(res, 400, { error: 'each truck needs a valid latitude and longitude' });
      incoming.push({ scope, label: cleanText(x.label, 24) || 'Truck', latitude: round(x.latitude, 4), longitude: round(x.longitude, 4), updatedAt: now() });
    }
    for (const label of body.remove || []) trucks.delete(key(cleanText(label, 24) || 'Truck'));
    for (const x of incoming) trucks.set(key(x.label), x);
    for (const [k, x] of [...trucks]) if (now() - x.updatedAt > TRUCK_FRESH_MS) trucks.delete(k);   // stale ones are gone for good
    const mine = [...trucks].filter(([, x]) => x.scope === scope);
    if (mine.length > MAX_TRUCKS) {                          // never grow without bound: drop this business's stalest
      for (const [k] of mine.sort((a, b) => a[1].updatedAt - b[1].updatedAt).slice(0, mine.length - MAX_TRUCKS)) trucks.delete(k);
    }
    sendJson(res, 200, { stored: incoming.length });
  }

  /**
   * Live arrival times from a crew phone that is sharing its position: { source, timeZone, clear, sites: { <page token>:
   * { arrival, windowStart, windowEnd, stopsAhead, onSite, doneAt } } }, times in milliseconds since 1970. Same token as
   * the trucks. Only pages already in a published snapshot are taken (others are counted as ignored, never created), each
   * entry is kept under the phone's truck label (`source`), and `clear` first drops everything that phone sent before
   * (its route changed, or it stopped sharing). Kept in memory only.
   */
  async function putEta(req, res, auth) {
    const body = await jsonBody(req, res); if (body === undefined) return;
    const isMap = (v) => v === undefined || (typeof v === 'object' && v !== null && !Array.isArray(v));
    if (!body || typeof body !== 'object' || !isMap(body.sites) || !isMap(body.refs)) {
      return sendJson(res, 400, { error: 'sites must be an object keyed by page token, refs one keyed by site ref' });
    }
    const entries = Object.entries(body.sites || {});
    const refEntries = Object.entries(body.refs || {});
    if (entries.length + refEntries.length > config.maxSites) return sendJson(res, 400, { error: `at most ${config.maxSites} sites` });
    // Kept per business: one business's "Truck 1" never replaces or clears another's.
    const source = `${scopeOf(auth)}|${cleanText(body.source, 24) || 'Truck'}`;
    const timeZone = cleanTimeZone(body.timeZone);
    const t = now();
    const near = (v) => Number.isFinite(v) && Math.abs(v - t) <= 24 * HOUR;
    const next = [];
    const taken = new Set();
    let ignored = 0;
    const check = (e) => {
      if (!e || typeof e !== 'object') return 'each site needs an arrival time';
      const doneAt = e.doneAt === undefined || e.doneAt === null ? null : e.doneAt;
      if (doneAt !== null && !(near(doneAt) && doneAt <= t + 60_000)) return 'doneAt must be a recent time in milliseconds';
      if (doneAt === null && !(near(e.arrival) && near(e.windowStart) && near(e.windowEnd))) return 'arrival, windowStart and windowEnd must be times in milliseconds within a day';
      return '';
    };
    for (const [, e] of [...entries, ...refEntries]) { const bad = check(e); if (bad) return sendJson(res, 400, { error: bad }); }
    const add = (token, e) => {
      if (taken.has(token)) return;
      taken.add(token);
      const doneAt = e.doneAt === undefined || e.doneAt === null ? null : e.doneAt;
      const arrival = doneAt ?? e.arrival;
      next.push([token, { arrival, windowStart: doneAt ?? Math.min(e.windowStart, arrival), windowEnd: doneAt ?? Math.max(e.windowEnd, arrival),
        stopsAhead: Number.isInteger(e.stopsAhead) && e.stopsAhead >= 0 && e.stopsAhead <= 500 ? e.stopsAhead : null,
        onSite: doneAt === null && e.onSite === true, doneAt, timeZone, stormId: state.snapshots[token].stormId, updatedAt: t }]);
    };
    for (const [token, e] of entries) {
      // Never makes a page; another business's page is ignored exactly like one that does not exist.
      if (!TOKEN_RE.test(token) || !mayManage(auth, token)) { ignored++; continue; }
      add(token, e);
    }
    if (refEntries.length) {
      // By the app's site id: every page of this caller's business (or, for owner tokens, the pages with no business) with that ref.
      const scope = scopeOf(auth);
      const byRef = new Map();
      for (const [token, snap] of Object.entries(state.snapshots)) {
        if (!snap.ref || (snap.owner || '') !== scope) continue;
        if (!byRef.has(snap.ref)) byRef.set(snap.ref, []);
        byRef.get(snap.ref).push(token);
      }
      for (const [ref, e] of refEntries) {
        const tokens = byRef.get(String(ref).toLowerCase());
        if (!tokens) { ignored++; continue; }
        for (const token of tokens) add(token, e);
      }
    }
    if (body.clear === true) for (const [token, per] of [...etas]) { per.delete(source); if (per.size === 0) etas.delete(token); }
    for (const [token, entry] of next) {
      if (!etas.has(token)) etas.set(token, new Map());
      const per = etas.get(token);
      per.set(source, entry);
      if (per.size > MAX_TRUCKS) per.delete([...per].sort((a, b) => a[1].updatedAt - b[1].updatedAt)[0][0]);   // never grow without bound
    }
    sendJson(res, 200, { stored: next.length, ignored });
    // "On my way" emails (notices.mjs): a property that just became this crew's next stop. Sent once per storm or day.
    for (const [token, entry] of next) {
      if (entry.stopsAhead === 0 && !entry.onSite && entry.doneAt === null) {
        notices.onMyWay(state.snapshots[token]?.owner || '', token, { arrival: entry.arrival, timeZone: entry.timeZone }).catch(() => {});
      }
    }
  }

  async function putSnapshot(req, res, auth) {
    const body = await jsonBody(req, res); if (body === undefined) return;
    if (!body || typeof body !== 'object' || !body.storm || !Array.isArray(body.sites)) return sendJson(res, 400, { error: 'company, storm and sites are required' });
    if (body.sites.length > config.maxSites) return sendJson(res, 400, { error: `at most ${config.maxSites} sites` });
    const company = cleanText(body.company, 80);
    const stormId = cleanText(body.storm.id, 64);
    if (!stormId) return sendJson(res, 400, { error: 'storm.id is required' });
    const stormName = cleanText(body.storm.name, 80); const expected = cleanText(body.storm.expected, 120);
    const routeDay = body.storm.kind === 'route';
    const weather = cleanWeather(body.weather);
    const payApps = PAY_APPS.map(([wire, alt, key, label]) => ({ key, label, url: cleanPayUrl(body.tips?.[wire] ?? body.tips?.[alt]) })).filter((g) => g.url);
    // Website tracker sign-in: the business's random salt and, per site, hashes only (never a name or house number).
    const lookupSalt = typeof body.lookupSalt === 'string' && SALT_RE.test(body.lookupSalt) ? body.lookupSalt : '';
    const hash = (v) => (lookupSalt && typeof v === 'string' && HASH_RE.test(v) ? v : '');
    const reviewURL = cleanReviewUrl(body.reviewURL);
    const publishedAt = Math.max(now(), (state.lastPublishedAt || 0) + 1);      // strictly increasing: tells the latest publish apart
    state.lastPublishedAt = publishedAt;
    const next = [];
    for (const s of body.sites) {
      if (!s || !TOKEN_RE.test(String(s.token)) || !STATUSES.has(s.status)) return sendJson(res, 400, { error: 'each site needs a valid token and status' });
      const bills = parseBills(s.bills);
      if (bills === null) return sendJson(res, 400, { error: `bills must be a list of at most ${MAX_BILLS}, each with a status of Paid, Due or Overdue` });
      next.push([s.token, { company, stormId, stormName, expected, routeDay, label: cleanText(s.label, 120) || 'Your property', status: s.status,
        detail: cleanText(s.detail, 200), eta: cleanText(s.eta, 120), summary: cleanText(s.summary, 160), bills,
        siteLocation: cleanSite(s.siteLocation), stopsAhead: Number.isInteger(s.stopsAhead) && s.stopsAhead >= 0 && s.stopsAhead <= 500 ? s.stopsAhead : null,
        weather, payApps, reviewURL, lookupSalt, lookup: hash(s.lookup), publishedAt,
        ref: typeof s.ref === 'string' && REF_RE.test(s.ref) ? s.ref.toLowerCase() : '',
        canRequest: s.canRequest === true, updatedAt: now() }]);
    }
    if (!auth.owner) {
      // A business may replace only its own pages and claim new ones. A page another business (or an owner token) published: 403, nothing stored.
      if (next.some(([token]) => !mayWrite(auth, token))) return sendJson(res, 403, { error: 'Forbidden' });
      const owned = new Set(Object.entries(state.snapshots).filter(([, x]) => x.owner === auth.company).map(([tk]) => tk));
      for (const [token] of next) owned.add(token);
      if (owned.size > config.maxSitesPerCompany) return sendJson(res, 400, { error: `at most ${config.maxSitesPerCompany} pages per business` });
    }
    for (const [token, snap] of next) {
      // Who owns the page: the business whose key published it. An owner token keeps whatever owner the page already had.
      const owner = auth.owner ? state.snapshots[token]?.owner : auth.company;
      // Quotes come with the client data (history.mjs), not with the storm snapshot: keep them.
      const prev = state.snapshots[token];
      const kept = prev && prev.quotes ? { quotes: prev.quotes, touchedAt: prev.touchedAt } : {};
      state.snapshots[token] = owner ? { ...snap, ...kept, owner } : { ...snap, ...kept };
    }
    // What the public tips widget (/embed/tips) may show: no addresses, no tokens, counts only. Kept per business, so one
    // business never shows up on another's website.
    const pub = { company, payApps, stormName, routeDay, planned: next.filter(([, x]) => x.status === 'planned').length,
      done: next.filter(([, x]) => x.status === 'done').length, updatedAt: now() };
    if (auth.owner) state.public = pub;
    else { state.companies[auth.company].public = pub; state.companies[auth.company].lastUsedAt = now(); }
    save();
    sendJson(res, 200, { stored: next.length });
  }

  function getRequests(req, res, url, auth) {
    const since = url.searchParams.get('since');
    let sinceMs = 0;
    if (since) { sinceMs = Date.parse(since); if (!Number.isFinite(sinceMs)) return sendJson(res, 400, { error: 'since must be an ISO date' }); }
    // Oldest first. With `since` the caller is paging forward, so it gets the first 200 after that moment. Without it the caller
    // wants what is current, so it gets the newest 200: the oldest 200 would hide every new request once 200 had piled up.
    // `status` lets the app leave out requests that were already answered (from another device, or before a reinstall).
    const all = state.requests.filter((r) => Date.parse(r.createdAt) > sinceMs && (auth.owner || mayManage(auth, r.token))).sort((a, b) => a.createdAt.localeCompare(b.createdAt));
    const out = (since ? all.slice(0, 200) : all.slice(-200))
      .map((r) => ({ id: r.id, token: r.token, kind: r.kind, reason: r.reason || null, note: r.note, createdAt: r.createdAt, stormId: r.stormId, status: r.status }));
    sendJson(res, 200, { requests: out });
  }

  async function postDecision(req, res, auth) {
    const body = await jsonBody(req, res); if (body === undefined) return;
    if (!body || !['accepted', 'declined'].includes(body.status) || typeof body.id !== 'string') return sendJson(res, 400, { error: 'id and status (accepted or declined) are required' });
    const r = state.requests.find((x) => x.id === body.id);
    if (!r || !(auth.owner || mayManage(auth, r.token))) return sendJson(res, 404, { error: 'No such request' });
    if (r.status !== 'pending') return sendJson(res, 409, { error: 'Already decided' });
    r.status = body.status; r.message = cleanText(body.message, 300); r.decidedAt = new Date(now()).toISOString();
    save();
    sendJson(res, 200, { ok: true });
  }

  /** Takes pages down at once: { tokens: [...] }. Their client requests and live times go too. A page this caller may not
   *  manage, or that does not exist, is counted as ignored (the same answer either way). */
  async function deleteSnapshots(req, res, auth) {
    const body = await jsonBody(req, res); if (body === undefined) return;
    if (!body || !Array.isArray(body.tokens) || body.tokens.length > config.maxSites) return sendJson(res, 400, { error: `tokens must be a list of at most ${config.maxSites}` });
    const gone = new Set();
    let ignored = 0;
    for (const token of body.tokens) {
      if (typeof token === 'string' && TOKEN_RE.test(token) && mayManage(auth, token)) gone.add(token); else ignored++;
    }
    removePages(gone);
    sendJson(res, 200, { removed: gone.size, ignored });
  }

  function removePages(tokens) {
    if (!tokens.size) return;
    for (const token of tokens) { delete state.snapshots[token]; etas.delete(token); }
    notices.removePages(tokens);
    state.requests = state.requests.filter((r) => !tokens.has(r.token));
    state.events = state.events.filter((e) => !tokens.has(e.token));
    save();
  }

  // ---- client activity for the owner's notifications
  /**
   * Notes that a client did something on their page: kind is note, tip, coffee, review or request. Rate limited per page
   * (eventsPerTokenPerHour), and the same button tapped again within eventRepeatMinutes (or the pay page reloaded) is one
   * event. Kept as long as requests (30 days), and at most MAX_EVENTS_PER_BUSINESS per business. Returns true when stored;
   * the caller saves.
   */
  function recordEvent(token, kind, { text = '', request = '' } = {}) {
    const s = state.snapshots[token];
    if (!s || !EVENT_KINDS.has(kind)) return false;
    const t = now();
    const recent = state.events.filter((e) => e.token === token && t - Date.parse(e.at) < HOUR);
    if (recent.length >= config.eventsPerTokenPerHour) return false;
    if (TAP_KINDS.has(kind) && recent.some((e) => e.kind === kind && t - Date.parse(e.at) < config.eventRepeatMinutes * 60_000)) return false;
    state.eventSeq = (state.eventSeq || 0) + 1;
    const e = { seq: state.eventSeq, id: crypto.randomBytes(12).toString('hex'), token, kind, at: new Date(t).toISOString(), owner: s.owner || '' };
    const clean = cleanText(text, MAX_EVENT_TEXT);
    if (clean) e.text = clean;
    if (request && KINDS.has(request)) e.request = request;
    state.events.push(e);
    const mine = state.events.filter((x) => x.owner === e.owner);
    if (mine.length > MAX_EVENTS_PER_BUSINESS) {                // never grow without bound: drop this business's oldest
      const drop = new Set(mine.slice(0, mine.length - MAX_EVENTS_PER_BUSINESS));
      state.events = state.events.filter((x) => !drop.has(x));
    }
    return true;
  }

  /**
   * GET /v1/portal/events?after=<cursor>: client activity on this caller's pages, oldest first, at most 200, with the cursor
   * to send next time. The cursor is the acknowledgement: each of the owner's devices keeps its own, so nothing is deleted
   * on read and an iPad still sees what the phone already collected. Without `after` the newest 100 come back (the app's
   * first look). A cursor beyond anything stored (the server's data file was replaced) starts again from the beginning.
   * Only the business that owns a page sees its events; crew keys are refused before this.
   */
  function getEvents(req, res, url, auth) {
    const raw = url.searchParams.get('after');
    const latest = state.eventSeq || 0;
    let after = null;
    if (raw !== null) {
      if (!/^\d{1,15}$/.test(raw)) return sendJson(res, 400, { error: 'after must be a cursor from an earlier answer' });
      after = Number(raw);
      if (after > latest) after = 0;
    }
    const visible = state.events.filter((e) => auth.owner || mayManage(auth, e.token)).sort((a, b) => a.seq - b.seq);
    let list; let more = false;
    if (after === null) list = visible.slice(-100);
    else { const newer = visible.filter((e) => e.seq > after); list = newer.slice(0, 200); more = newer.length > 200; }
    const cursor = more ? list[list.length - 1].seq : latest;
    sendJson(res, 200, { events: list.map((e) => ({ id: e.id, seq: e.seq, token: e.token, kind: e.kind, at: e.at, text: e.text || null, request: e.request || null })), cursor, more });
  }

  // ---- businesses on a shared (hosted) server
  const newKey = () => {
    const key = crypto.randomBytes(32).toString('base64url');
    return { key, keyHash: digest(key).toString('hex') };
  };

  /** Every try counts: PORTAL_REGISTER_PER_IP_HOUR per connection and PORTAL_REGISTER_PER_HOUR for the whole server. */
  function registerAllowed(req) {
    const t = now(); const ip = clientIp(req);
    registerAll = registerAll.filter((x) => t - x < HOUR);
    const mine = (registerHits.get(ip) ?? []).filter((x) => t - x < HOUR);
    if (mine.length >= config.registerPerIpPerHour || registerAll.length >= config.registerPerHour) { registerHits.set(ip, mine); return false; }
    mine.push(t); registerAll.push(t); registerHits.set(ip, mine);
    if (registerHits.size > 5000) for (const [k, v] of registerHits) if (!v.length || t - v[v.length - 1] >= HOUR) registerHits.delete(k);
    return true;
  }

  /** POST /v1/portal/companies with the app token built into the app (PORTAL_APP_TOKENS), or an owner token. Makes a new
   *  business and its private publish key. The key is returned this once and only its SHA-256 is stored. */
  function postCompany(req, res) {
    if (!isApp(req) && !authOf(req)?.owner) return sendJson(res, 401, { error: 'Missing or invalid token' });
    if (!registerAllowed(req)) return sendJson(res, 429, { error: 'Too many requests' });
    if (Object.keys(state.companies).length >= config.maxCompanies) return sendJson(res, 503, { error: 'Not accepting new businesses right now' });
    let companyId;
    do { companyId = crypto.randomBytes(12).toString('hex'); } while (state.companies[companyId]);
    const { key, keyHash } = newKey();
    const t = now();
    state.companies[companyId] = { keyHash, createdAt: t, lastUsedAt: t };
    indexKeys();
    save();
    log('portal: business registered');                     // never the key
    sendJson(res, 201, { companyId, key });
  }

  /** POST /v1/portal/companies/rotate with a business's key: a new key; the old one stops working at once. */
  function rotateCompanyKey(res, auth) {
    const { key, keyHash } = newKey();
    const c = state.companies[auth.company];
    c.keyHash = keyHash; c.rotatedAt = now(); c.lastUsedAt = now();
    indexKeys();
    save();
    sendJson(res, 200, { companyId: auth.company, key });
  }

  /** DELETE /v1/portal/companies/me with a business's key: the business, its key and all its pages, requests, trucks and live times are deleted. */
  function deleteCompany(res, auth) {
    const id = auth.company;
    const pages = new Set(Object.entries(state.snapshots).filter(([, x]) => x.owner === id).map(([tk]) => tk));
    for (const [k, x] of [...trucks]) if (x.scope === id) trucks.delete(k);
    delete state.companies[id];
    blast.removeBusiness(id);
    quotes.removeBusiness(id);
    stripePay.removeBusiness(id);
    qbo.removeBusiness(id);
    history.removeBusiness(id);
    notices.removeBusiness(id);
    indexKeys();
    removePages(pages);
    save();
    sendJson(res, 200, { removed: pages.size });
  }

  // ---- crew keys: one per team member's phone, minted with the business key
  /** POST /v1/portal/crew-keys { label } with the business key: a key that may only send this business's truck positions and
   *  live arrival times. A label that already has one gets a new key (the old one stops working). Only the hash is stored. */
  async function postCrewKey(req, res, auth) {
    const body = await jsonBody(req, res); if (body === undefined) return;
    const label = body && typeof body.label === 'string' ? body.label : '';
    if (!LABEL_RE.test(label)) return sendJson(res, 400, { error: 'label must be 1 to 64 letters, digits, - or _' });
    const c = state.companies[auth.company];
    c.crew = c.crew || {};
    if (!c.crew[label] && Object.keys(c.crew).length >= MAX_CREW_KEYS) return sendJson(res, 400, { error: `at most ${MAX_CREW_KEYS} crew keys` });
    const { key, keyHash } = newKey();
    c.crew[label] = { keyHash, createdAt: now() };
    c.lastUsedAt = now();
    indexKeys();
    save();
    sendJson(res, 200, { companyId: auth.company, label, key });
  }

  function listCrewKeys(res, auth) {
    sendJson(res, 200, { labels: Object.keys(state.companies[auth.company].crew || {}).sort() });
  }

  /** DELETE /v1/portal/crew-keys/<label>: that phone's key stops working at once (an employee switched off or removed).
   *  Its trucks leave the map with the next update of any other phone, and within minutes anyway. */
  function deleteCrewKey(res, auth, label) {
    const c = state.companies[auth.company];
    const had = Boolean(c.crew && c.crew[label]);
    if (had) { delete c.crew[label]; indexKeys(); save(); }
    sendJson(res, 200, { removed: had ? 1 : 0 });
  }

  /** GET /v1/portal/pages: this business's pages as { token, ref }, so the owner's other devices use the same client links. */
  function getPages(res, auth) {
    const scope = scopeOf(auth);
    const pages = Object.entries(state.snapshots).filter(([, s]) => s.ref && (s.owner || '') === scope)
      .map(([token, s]) => ({ token, ref: s.ref, publishedAt: s.publishedAt || s.updatedAt || 0 }));
    sendJson(res, 200, { pages });
  }

  // ---- email
  /** One PDF at most, a plain file name, real base64 that starts like a PDF, and not too big. Anything else is refused. */
  function cleanAttachments(list) {
    if (!Array.isArray(list) || list.length !== 1) return null;
    const a = list[0];
    if (!a || typeof a.filename !== 'string' || !/^[A-Za-z0-9._-]{1,60}\.pdf$/.test(a.filename)) return null;
    const content = a.content;
    if (typeof content !== 'string' || content.length > 1_500_000 || content.length % 4 !== 0 || !/^[A-Za-z0-9+/]+={0,2}$/.test(content) || !content.startsWith('JVBERi0')) return null;
    return [{ filename: a.filename, content }];
  }

  async function sendEmail(req, res, auth) {
    if (!config.resendKey || !config.fromEmail) return sendJson(res, 503, { error: 'Email is not configured' });
    const body = await jsonBody(req, res, config.maxEmailBodyBytes); if (body === undefined) return;
    if (!body || !Array.isArray(body.messages) || body.messages.length === 0 || body.messages.length > 100) return sendJson(res, 400, { error: 'messages must be a list of 1 to 100' });
    const day = new Date(now()).toISOString().slice(0, 10);
    const used = emailDaily.get(day) ?? 0;
    if (used + body.messages.length > config.emailDailyCap) return sendJson(res, 429, { error: 'Daily email limit reached' });
    // Each business also has its own daily share, so one business cannot use up the server's limit for everyone.
    const companyDay = auth.owner ? '' : `${day}|${auth.company}`;
    const usedByCompany = companyDay ? emailDaily.get(companyDay) ?? 0 : 0;
    if (companyDay && usedByCompany + body.messages.length > companyEmailCap(auth.company)) return sendJson(res, 429, { error: 'Daily email limit reached' });
    const results = [];
    let sent = 0;
    for (let i = 0; i < body.messages.length; i++) {
      const m = body.messages[i];
      const subject = cleanText(m && m.subject, 150); const text = typeof (m && m.text) === 'string' ? m.text.slice(0, 5000) : '';
      if (!m || !isValidEmail(m.to) || !subject || !text) { results.push({ index: i, ok: false, error: 'invalid_message' }); continue; }
      try {
        const payload = { from: config.fromEmail, to: [m.to], subject, text };
        if (m.attachments !== undefined) {
          const att = cleanAttachments(m.attachments);
          if (!att) { results.push({ index: i, ok: false, error: 'invalid_attachment' }); continue; }
          payload.attachments = att;
        }
        if (config.replyTo) payload.reply_to = config.replyTo;
        const r = await fetchImpl(config.emailUrl, { method: 'POST', headers: { 'content-type': 'application/json', authorization: `Bearer ${config.resendKey}` }, body: JSON.stringify(payload) });
        if (r.ok) { sent++; results.push({ index: i, ok: true }); } else results.push({ index: i, ok: false, error: 'provider_rejected' });
      } catch { results.push({ index: i, ok: false, error: 'provider_unreachable' }); }
    }
    emailDaily.set(day, used + sent);
    if (companyDay) emailDaily.set(companyDay, usedByCompany + sent);
    for (const k of emailDaily.keys()) if (!k.startsWith(day)) emailDaily.delete(k);     // only today's counts are kept
    log(`email batch: ${sent} of ${body.messages.length} sent`);          // counts only: never addresses or text
    sendJson(res, 200, { results });
  }

  // ---- a kind message for the driver
  async function postThanks(req, res, token) {
    let form;
    try { form = new URLSearchParams(await readBody(req)); }
    catch (e) { if (e.status === 413) { res.on('finish', () => req.destroy()); return sendHtml(res, 413, page('Too large', '<div class="card"><p>That message was too large.</p></div>'), { connection: 'close' }); } return sendHtml(res, 400, page('Error', '<div class="card"><p>Something went wrong.</p></div>')); }
    const s = state.snapshots[token];
    const message = cleanText(form.get('message'), MAX_THANKS_CHARS);
    // Sent from the website tracker (/embed/tracker): answer back inside the frame, where /c/ pages cannot be shown.
    const back = (flag) => { res.writeHead(303, { location: `/embed/tracker?code=${token}&sent=${flag}`, ...SECURITY_HEADERS }); res.end(); };
    const fromEmbed = form.get('back') === 'embed';
    if (!message && fromEmbed) return back('empty');
    if (!message) return sendHtml(res, 400, page('Check your message', `<div class="card"><p>Please write a message first.</p><p><a href="/c/${escapeHtml(token)}#thanks">Go back</a></p></div>`));
    const from = cleanText(form.get('from'), 40);
    const t = now();
    const mine = state.requests.filter((r) => r.token === token && r.kind === 'thanks');
    if (fromEmbed && mine.filter((r) => t - Date.parse(r.createdAt) < 3_600_000).length >= config.requestsPerTokenPerHour) return back('limit');
    if (mine.filter((r) => t - Date.parse(r.createdAt) < 3_600_000).length >= config.requestsPerTokenPerHour) return sendHtml(res, 429, page('Too many messages', '<div class="card"><p>You have sent a few messages already. Thank you! Please try again later.</p></div>'));
    state.requests.push({ id: crypto.randomBytes(12).toString('hex'), token, kind: 'thanks', reason: '', note: from ? `From ${from}: ${message}` : message,
      createdAt: new Date(t).toISOString(), stormId: s.stormId, status: 'pending', message: '' });
    recordEvent(token, 'note', { text: message });               // the note only: never the first name
    save();
    if (fromEmbed) return back('thanks');
    res.writeHead(303, { location: `/c/${token}?sent=thanks`, ...SECURITY_HEADERS });
    res.end();
  }

  // ---- client request form
  async function postClientRequest(req, res, token) {
    let form;
    try { form = new URLSearchParams(await readBody(req)); }
    catch (e) { if (e.status === 413) { res.on('finish', () => req.destroy()); return sendHtml(res, 413, page('Too large', '<div class="card"><p>That request was too large.</p></div>'), { connection: 'close' }); } return sendHtml(res, 400, page('Error', '<div class="card"><p>Something went wrong.</p></div>')); }
    const s = state.snapshots[token];
    const kind = String(form.get('kind') || ''); const reason = String(form.get('reason') || '');
    const bad = (msg) => sendHtml(res, 400, page('Check your request', `<div class="card"><p>${escapeHtml(msg)}</p><p><a href="/c/${escapeHtml(token)}">Go back</a></p></div>`));
    if (!s.canRequest) return sendHtml(res, 403, page('Not available', '<div class="card"><p>Requests are not available for this property right now.</p></div>'));
    if (!KINDS.has(kind)) return bad('Please choose what you would like to ask for.');
    if (kind === 'urgent' && !REASONS.has(reason)) return bad('For an urgent request, please choose a reason.');
    const t = now();
    // Kind messages have their own limit (postThanks). Counting them here meant three thank-yous blocked an urgent request for an hour.
    const mine = state.requests.filter((r) => r.token === token && r.kind !== 'thanks');
    if (mine.filter((r) => t - Date.parse(r.createdAt) < 3_600_000).length >= config.requestsPerTokenPerHour) return sendHtml(res, 429, page('Too many requests', '<div class="card"><p>You have already sent several requests. Please wait, or contact your snow service directly.</p></div>'));
    if (mine.filter((r) => r.status === 'pending').length >= config.maxPendingPerToken) return sendHtml(res, 429, page('Too many requests', '<div class="card"><p>You already have requests waiting for an answer.</p></div>'));
    state.requests.push({ id: crypto.randomBytes(12).toString('hex'), token, kind, reason: kind === 'urgent' ? reason : '', note: cleanText(form.get('note'), 500),
      createdAt: new Date(t).toISOString(), stormId: s.stormId, status: 'pending', message: '' });
    recordEvent(token, 'request', { text: form.get('note'), request: kind });
    save();
    res.writeHead(303, { location: `/c/${token}?sent=1`, ...SECURITY_HEADERS });
    res.end();
  }

  return {
    /** True for the paths this module owns, so another handler can take everything else. */
    matches(rawUrl) {
      const p = (rawUrl || '').split('?')[0];
      return p.startsWith('/c/') || p.startsWith('/u/') || p.startsWith('/q/') || p.startsWith('/p/') || p.startsWith('/stripe/') || p.startsWith('/v1/stripe/') || p.startsWith('/qbo/') || p.startsWith('/v1/qbo/') || p.startsWith('/assets/') || p.startsWith('/v1/portal/') || p.startsWith('/v1/send/') || p === '/embed.js' || p.startsWith('/embed/') || PUBLIC_PAGES.has(p.replace(/\/+$/, ''));
    },
    async handle(req, res) {
      let url;
      try { url = new URL(req.url, 'http://localhost'); } catch { return notFound(res); }
      const path = url.pathname.length > 1 ? url.pathname.replace(/\/+$/, '') : url.pathname;      // "/c/<token>/" is the same page as "/c/<token>"
      try {
        if (PUBLIC_PAGES.has(path)) {
          if (req.method !== 'GET' && req.method !== 'HEAD') return sendJson(res, 405, { error: 'Method not allowed' });
          if (!ipAllowed(req)) return sendHtml(res, 429, page('Slow down', '<div class="card"><p>Too many requests from your connection. Please try again in a minute.</p></div>'));
          // Not private, so it may be cached and found by search (the client pages stay no-store and noindex).
          const html = renderPublicPage(path);
          res.writeHead(200, { 'content-type': 'text/html; charset=utf-8', 'content-length': Buffer.byteLength(html), ...SECURITY_HEADERS, 'Cache-Control': 'public, max-age=300', 'X-Robots-Tag': 'all' });
          return res.end(req.method === 'HEAD' ? undefined : html);
        }
        if (embed.matches(path)) return await embed.handle(req, res, path, url);
        if (blast.matches(path)) return await blast.handlePublic(req, res, path);
        if (quotes.matchesPublic(path)) return await quotes.handlePublic(req, res, path, url);
        if (stripePay.matchesPublic(path)) return await stripePay.handlePublic(req, res, path, url);
        if (qbo.matchesPublic(path)) return await qbo.handlePublic(req, res, path, url);
        if (path.startsWith('/assets/')) {
          const name = path.slice('/assets/'.length);
          const asset = req.method === 'GET' && /^[a-z.]+$/.test(name) ? assets.get(name) : null;      // only the listed files, never a path
          if (!asset) return notFound(res);
          res.writeHead(200, { 'content-type': asset.type, 'content-length': asset.body.length, 'cache-control': 'public, max-age=86400', 'x-content-type-options': 'nosniff' });
          return res.end(asset.body);
        }
        const sub = path.match(/^\/c\/([^/]+)\/(live\.json|manifest\.webmanifest)$/);
        if (sub) {
          if (req.method !== 'GET') return sendJson(res, 405, { error: 'Method not allowed' });
          if (!ipAllowed(req)) return sendJson(res, 429, { error: 'Too many requests' });
          const token = sub[1];
          if (!TOKEN_RE.test(token) || !state.snapshots[token]) return notFound(res);
          if (sub[2] === 'live.json') return sendJson(res, 200, liveView(token));
          const s = state.snapshots[token];
          const body = JSON.stringify({ name: `${s.company || 'Snow service'}: ${s.label}`.slice(0, 80), short_name: (s.company || 'Snow update').slice(0, 24), start_url: `/c/${token}`, scope: `/c/${token}`, display: 'standalone', background_color: '#1b1b1d', theme_color: '#1b1b1d' });
          res.writeHead(200, { 'content-type': 'application/manifest+json', 'content-length': Buffer.byteLength(body), 'cache-control': 'no-store', 'referrer-policy': 'no-referrer' });
          return res.end(body);
        }
        const file = path.match(/^\/c\/([^/]+)\/(photo|invoice)\/([^/]+)\.(jpg|pdf)$/);
        if (file) {
          if (req.method !== 'GET' && req.method !== 'HEAD') return sendJson(res, 405, { error: 'Method not allowed' });
          if (!ipAllowed(req)) return sendJson(res, 429, { error: 'Too many requests' });
          const token = file[1];
          if (!TOKEN_RE.test(token) || !state.snapshots[token]) return sendJson(res, 404, { error: 'Not found' });
          let name = '';
          try { name = decodeURIComponent(file[3]); } catch { return sendJson(res, 404, { error: 'Not found' }); }
          if (file[2] === 'photo' && file[4] === 'jpg') return history.servePhoto(req, res, token, name);
          if (file[2] === 'invoice' && file[4] === 'pdf') return history.servePdf(req, res, token, name);
          return sendJson(res, 404, { error: 'Not found' });
        }
        const m = path.match(/^\/c\/([^/]+)(\/request|\/thanks|\/pay|\/review)?$/);
        if (m) {
          if (!ipAllowed(req)) return sendHtml(res, 429, page('Slow down', '<div class="card"><p>Too many requests from your connection. Please try again in a minute.</p></div>'));
          const token = m[1];
          if (!TOKEN_RE.test(token) || !state.snapshots[token]) return notFound(res);        // same answer for wrong, old and malformed links
          if (!m[2] && req.method === 'GET') return sendHtml(res, 200, renderClientPage(token, url.searchParams.get('sent') === 'thanks' ? 'thanks' : url.searchParams.get('sent') === '1'));
          if (m[2] === '/pay' && req.method === 'GET') {
            // Opening the pay page is the tap on Tip or Send a coffee. Which app, and whether anything is paid, stays unknown.
            const reason = PAY_REASONS[url.searchParams.get('for')] ? url.searchParams.get('for') : 'tip';
            if (state.snapshots[token].payApps?.length && recordEvent(token, reason)) save();
            return sendHtml(res, 200, renderPayPage(token, reason));
          }
          if (m[2] === '/review' && req.method === 'GET') {
            // The review button goes through here so the business can be told it was tapped; then straight on to the review site.
            const target = state.snapshots[token].reviewURL;
            if (!target) return notFound(res);
            if (recordEvent(token, 'review')) save();
            res.writeHead(303, { location: target, 'content-length': 0, ...SECURITY_HEADERS });
            return res.end();
          }
          if (m[2] === '/request' && req.method === 'POST') return await postClientRequest(req, res, token);
          if (m[2] === '/thanks' && req.method === 'POST') return await postThanks(req, res, token);
          return sendJson(res, 405, { error: 'Method not allowed' });
        }
        // Anything else under /c/ is a mistyped client link: show the plain page, not the owner API's "invalid token".
        if (path.startsWith('/c/') || path === '/c') return notFound(res);
        if (req.method === 'POST' && path === '/v1/portal/companies') return postCompany(req, res);
        const auth = authOf(req);
        if (!auth) return sendJson(res, 401, { error: 'Missing or invalid token' });
        // A crew key: truck positions and live arrival times only.
        // A crew phone may also send its visits and their photos for the client pages, and say it is on the way.
        const crewAllowed = (req.method === 'PUT' && (path === '/v1/portal/trucks' || path === '/v1/portal/eta' || path === '/v1/portal/history' || /^\/v1\/portal\/photos\/[^/]+$/.test(path)))
          || (req.method === 'POST' && path === '/v1/portal/notices/on-my-way');
        if (auth.crew && !crewAllowed) return sendJson(res, 403, { error: 'Forbidden' });
        const crewPath = path.match(/^\/v1\/portal\/crew-keys(?:\/([^/]+))?$/);
        if (crewPath) {
          if (!auth.company) return sendJson(res, 400, { error: 'Only a business key can do this' });
          if (req.method === 'POST' && !crewPath[1]) return await postCrewKey(req, res, auth);
          if (req.method === 'GET' && !crewPath[1]) return listCrewKeys(res, auth);
          if (req.method === 'DELETE' && crewPath[1] && LABEL_RE.test(crewPath[1])) return deleteCrewKey(res, auth, crewPath[1]);
          return sendJson(res, 405, { error: 'Method not allowed' });
        }
        if (req.method === 'GET' && path === '/v1/portal/pages') return getPages(res, auth);
        if (path === '/v1/portal/companies/rotate' || path === '/v1/portal/companies/me') {
          if (!auth.company) return sendJson(res, 400, { error: 'Only a business key can do this' });
          if (req.method === 'POST' && path === '/v1/portal/companies/rotate') return rotateCompanyKey(res, auth);
          if (req.method === 'DELETE' && path === '/v1/portal/companies/me') return deleteCompany(res, auth);
          return sendJson(res, 405, { error: 'Method not allowed' });
        }
        if (req.method === 'PUT' && path === '/v1/portal/snapshot') return await putSnapshot(req, res, auth);
        if (req.method === 'DELETE' && path === '/v1/portal/snapshot') return await deleteSnapshots(req, res, auth);
        if (req.method === 'PUT' && path === '/v1/portal/trucks') return await putTrucks(req, res, auth);
        if (req.method === 'PUT' && path === '/v1/portal/eta') return await putEta(req, res, auth);
        if (req.method === 'GET' && path === '/v1/portal/requests') return getRequests(req, res, url, auth);
        if (req.method === 'GET' && path === '/v1/portal/events') return getEvents(req, res, url, auth);
        if (req.method === 'POST' && path === '/v1/portal/decisions') return await postDecision(req, res, auth);
        if (req.method === 'POST' && path === '/v1/send/email') return await sendEmail(req, res, auth);
        if (req.method === 'POST' && path === '/v1/send/blast') return await blast.sendBlast(req, res, auth);
        if (req.method === 'GET' && path === '/v1/portal/unsubscribes') return blast.getUnsubscribes(res, auth);
        if (await quotes.handleApi(req, res, path, url, auth)) return;
        if (await stripePay.handleApi(req, res, path, url, auth)) return;
        if (await qbo.handleApi(req, res, path, url, auth)) return;
        if (await history.handleApi(req, res, path, url, auth)) return;
        if (await notices.handleApi(req, res, path, url, auth)) return;
        return sendJson(res, 404, { error: 'Not found' });
      } catch {
        return sendJson(res, 500, { error: 'Internal error' });
      }
    },
    /** The business a business key or crew key belongs to (its id), or null. For the assistant's per-business allowance (app.mjs). */
    companyForKey(key) {
      if (typeof key !== 'string' || !key || key.length > 200) return null;
      const hit = keyIndex.get(digest(key).toString('hex'));
      return hit && state.companies[hit.id] ? hit.id : null;
    },
    /** For tests. */
    _state: () => state,
    _stripe: () => stripePay,
    _qbo: () => qbo,
    _notices: () => notices,
    _history: () => history,
  };
}
