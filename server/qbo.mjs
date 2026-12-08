// QuickBooks Online sync (Ridgeline Ops Pro, phase 8). Zero dependencies: Intuit's OAuth 2.0 and Accounting API are called
// with fetch. Off until QBO_CLIENT_ID, QBO_CLIENT_SECRET and QBO_REDIRECT_URI are set (and a key to encrypt the stored
// tokens: QBO_TOKEN_KEY, else NOTICE_KEY or API_TOKENS).
//
// Each business connects its own QuickBooks company. The app sends clients, invoices and payments; this server creates or
// updates them in QuickBooks and remembers, per business, each record's QuickBooks id, SyncToken and fingerprint:
// - Idempotent: a record whose fingerprint did not change is answered "unchanged" without calling QuickBooks; creates carry
//   a requestid that QuickBooks uses to drop repeats; payments are created once and never changed.
// - Conflicts: updates use the SyncToken from our last write. If QuickBooks says it is stale (someone changed the record in
//   QuickBooks, or a payment touched an invoice), the record is read again and the fields this sync manages are compared
//   with what we last wrote. Only a real change to those fields is a conflict; the app asks the owner which version to
//   keep and may send the record again with force.
// - A client whose name is already in QuickBooks is linked to that customer, not duplicated. An invoice number already in
//   QuickBooks is a conflict (force links it and writes over it).
//
// Owner API (business key or owner token):
//   GET  /v1/qbo/status       configured, connected, company name, environment.
//   POST /v1/qbo/connect      { url }: the Intuit sign-in page. The app opens it in Safari.
//   PUT  /v1/qbo/sync         { currency, minorUnits, customers, invoices, payments, force } -> { results: [{ key, status, qboId?, message? }] }
//   POST /v1/qbo/disconnect   revokes the tokens with Intuit and forgets them.
// Public pages: /qbo/callback (Intuit sends the owner back here), /qbo/launch and /qbo/disconnected (Intuit app settings).
import crypto from 'node:crypto';
import { encryptText, decryptText } from './notices.mjs';

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;
const DAY_RE = /^\d{4}-\d{2}-\d{2}$/;
const STATE_TTL_MS = 15 * 60_000;
const MAX_RECORDS = 100;
const MINOR_VERSION = '73';
export const QBO_SCOPE = 'com.intuit.quickbooks.accounting';
export const ITEM_NAME = 'Snow and ice services';

export function loadQboConfig(env = process.env) {
  const secret = env.QBO_TOKEN_KEY || env.NOTICE_KEY || env.API_TOKENS || '';
  const environment = env.QBO_ENVIRONMENT === 'production' ? 'production' : 'sandbox';
  return {
    clientId: env.QBO_CLIENT_ID || '',
    clientSecret: env.QBO_CLIENT_SECRET || '',
    redirectUri: env.QBO_REDIRECT_URI || '',
    environment,
    tokenKey: secret ? crypto.createHash('sha256').update(`ridgeline-qbo-token|${secret}`).digest() : null,
    apiUrl: (env.QBO_API_URL || (environment === 'production' ? 'https://quickbooks.api.intuit.com' : 'https://sandbox-quickbooks.api.intuit.com')).replace(/\/+$/, ''),
    authUrl: env.QBO_AUTH_URL || 'https://appcenter.intuit.com/connect/oauth2',
    tokenUrl: env.QBO_TOKEN_URL || 'https://oauth.platform.intuit.com/oauth2/v1/tokens/bearer',
    revokeUrl: env.QBO_REVOKE_URL || 'https://developer.api.intuit.com/v2/oauth2/tokens/revoke',
  };
}

const sha = (s) => crypto.createHash('sha256').update(s).digest('hex');
const str = (v, max) => (typeof v === 'string' ? v.replace(/[\u0000-\u001f\u007f]/g, ' ').trim().slice(0, max) : '');
const amount = (minor, units) => Number((minor / 10 ** units).toFixed(units));
const fixed = (n) => (Number.isFinite(Number(n)) ? Number(n).toFixed(2) : '0.00');
/** QuickBooks names cannot hold a colon (it separates sub-customers) or tabs and line breaks. */
export const qboName = (s) => str(s, 100).replace(/:/g, '-').replace(/\s+/g, ' ') || 'Client';
const q = (s) => String(s).replace(/\\/g, '\\\\').replace(/'/g, "\\'");

// ---- mapping app records to QuickBooks objects (pure, tested)

export function customerBody(c) {
  const body = { DisplayName: qboName(c.name), Taxable: c.taxExempt !== true };
  if (str(c.email, 100)) body.PrimaryEmailAddr = { Address: str(c.email, 100) };
  if (str(c.phone, 30)) body.PrimaryPhone = { FreeFormNumber: str(c.phone, 30) };
  if (str(c.address, 500)) body.BillAddr = { Line1: str(c.address, 500) };
  if (str(c.notes, 2000)) body.Notes = str(c.notes, 2000);
  return body;
}

/** Lines in QuickBooks form. `us`: a US company, where lines carry the TAX/NON code and QuickBooks works out the tax. */
export function invoiceBody(inv, { customerRef, itemRef, minorUnits = 2, us = true }) {
  const taxed = us && inv.taxMinor > 0;
  const Line = (inv.lines || []).slice(0, 250).map((l) => {
    const amt = amount(l.amountMinor, minorUnits);
    const detail = { ItemRef: { value: itemRef }, Qty: 1, UnitPrice: amt };
    if (us) detail.TaxCodeRef = { value: taxed && l.taxable ? 'TAX' : 'NON' };
    return { DetailType: 'SalesItemLineDetail', Amount: amt, Description: str(l.description, 4000) || 'Service', SalesItemLineDetail: detail };
  });
  if (inv.discountMinor > 0) Line.push({ DetailType: 'DiscountLineDetail', Amount: amount(inv.discountMinor, minorUnits), DiscountLineDetail: { PercentBased: false } });
  const body = { CustomerRef: { value: customerRef }, TxnDate: inv.date, Line, PrivateNote: `Ridgeline Ops invoice ${str(inv.number, 40)}`.slice(0, 4000) };
  if (DAY_RE.test(inv.dueDate)) body.DueDate = inv.dueDate;
  if (str(inv.number, 21)) body.DocNumber = str(inv.number, 21);
  if (str(inv.memo, 1000)) body.CustomerMemo = { value: str(inv.memo, 1000) };
  return body;
}

export function paymentBody(p, { customerRef, invoiceRef, minorUnits = 2 }) {
  const amt = amount(p.amountMinor, minorUnits);
  const body = { CustomerRef: { value: customerRef }, TotalAmt: amt, TxnDate: p.date,
    Line: [{ Amount: amt, LinkedTxn: [{ TxnId: invoiceRef, TxnType: 'Invoice' }] }],
    PrivateNote: `Ridgeline Ops payment: ${str(p.method, 40)}`.trim() };
  if (str(p.reference, 21)) body.PaymentRefNum = str(p.reference, 21);
  return body;
}

/** The fields this sync writes, read from a QuickBooks object (or the body we send), as one hash. A change to anything
 *  else in QuickBooks (its balance, its own memo fields, a payment linked to an invoice) is not a conflict. */
export function managedHash(kind, o) {
  if (!o || typeof o !== 'object') return '';
  if (kind === 'customer') {
    return sha(JSON.stringify([o.DisplayName || '', o.PrimaryEmailAddr?.Address || '', o.PrimaryPhone?.FreeFormNumber || '', o.BillAddr?.Line1 || '', o.Notes || '']));
  }
  if (kind === 'invoice') {
    const lines = (o.Line || []).filter((l) => l.DetailType === 'SalesItemLineDetail' || l.DetailType === 'DiscountLineDetail')
      .map((l) => [l.DetailType, (l.Description || '').trim(), fixed(l.Amount)]);
    return sha(JSON.stringify([o.CustomerRef?.value || '', o.DocNumber || '', o.TxnDate || '', o.DueDate || '', lines]));
  }
  return '';
}

/** The fingerprint of a record as the app sent it. */
export const recordHash = (r) => sha(JSON.stringify(r, Object.keys(r).sort()));

export function createQbo({ config, portalConfig, getState, save, now, fetchImpl, log, sendJson, sendHtml, page, jsonBody, ipAllowed, escapeHtml }) {
  const configured = () => Boolean(config.clientId && config.clientSecret && config.redirectUri && config.tokenKey);
  const st = () => {
    const s = getState();
    if (!s.qbo || typeof s.qbo !== 'object') s.qbo = {};
    const x = s.qbo;
    for (const k of ['conns', 'links', 'pending']) if (!x[k] || typeof x[k] !== 'object' || Array.isArray(x[k])) x[k] = {};
    return x;
  };
  const scopeOf = (auth) => (auth.owner ? '' : auth.company);
  const busy = new Set();

  // ---- tokens
  function tokensOf(scope) {
    const c = st().conns[scope];
    if (!c) return null;
    const raw = decryptText(config.tokenKey, c.enc);
    if (!raw) return null;
    try { return JSON.parse(raw); } catch { return null; }
  }
  function storeTokens(scope, t) {
    const c = st().conns[scope];
    if (c) c.enc = encryptText(config.tokenKey, JSON.stringify(t));
  }
  const basic = () => `Basic ${Buffer.from(`${config.clientId}:${config.clientSecret}`).toString('base64')}`;

  async function tokenCall(params) {
    const r = await fetchImpl(config.tokenUrl, { method: 'POST', headers: { authorization: basic(), accept: 'application/json', 'content-type': 'application/x-www-form-urlencoded' },
      body: new URLSearchParams(params).toString() });
    let data = {};
    try { data = await r.json(); } catch { data = {}; }
    if (!r.ok || !data.access_token) { const e = new Error(data.error || `token ${r.status}`); e.status = r.status; e.code = data.error; throw e; }
    const t = now();
    return { access: data.access_token, accessExp: t + (Number(data.expires_in) || 3600) * 1000, refresh: data.refresh_token,
      refreshExp: t + (Number(data.x_refresh_token_expires_in) || 100 * 86_400) * 1000 };
  }

  async function accessToken(scope) {
    const t = tokensOf(scope);
    if (!t) throw Object.assign(new Error('not connected'), { reconnect: true });
    if (t.access && t.accessExp - 60_000 > now()) return t.access;
    try {
      const fresh = await tokenCall({ grant_type: 'refresh_token', refresh_token: t.refresh });
      storeTokens(scope, fresh);
      save();
      return fresh.access;
    } catch (e) {
      if (e.code === 'invalid_grant') { delete st().conns[scope]; save(); throw Object.assign(new Error('QuickBooks access ended. Connect again.'), { reconnect: true }); }
      throw e;
    }
  }

  // ---- Accounting API
  async function api(scope, method, path, body, query = {}) {
    const conn = st().conns[scope];
    const token = await accessToken(scope);
    const qs = new URLSearchParams({ minorversion: MINOR_VERSION, ...query }).toString();
    const url = `${config.apiUrl}/v3/company/${encodeURIComponent(conn.realmId)}/${path}${path.includes('?') ? '&' : '?'}${qs}`;
    const r = await fetchImpl(url, { method, headers: { authorization: `Bearer ${token}`, accept: 'application/json', ...(body ? { 'content-type': 'application/json' } : {}) },
      body: body ? JSON.stringify(body) : undefined });
    let data = {};
    try { data = await r.json(); } catch { data = {}; }
    if (!r.ok || data.Fault) {
      const err = (data.Fault?.Error || [])[0] || {};
      const e = new Error(str(err.Detail || err.Message || `QuickBooks ${r.status}`, 300));
      e.status = r.status; e.code = String(err.code || '');
      if (r.status === 401) { e.reconnect = true; }
      throw e;
    }
    return data;
  }
  const query = async (scope, sql) => (await api(scope, 'GET', 'query', null, { query: sql })).QueryResponse || {};

  /** The one product/service every invoice line uses, found or made once (it needs an income account). */
  async function itemRef(scope) {
    const conn = st().conns[scope];
    if (conn.itemId) return conn.itemId;
    const found = await query(scope, `select * from Item where Name = '${q(ITEM_NAME)}'`);
    let id = found.Item?.[0]?.Id;
    if (!id) {
      const acct = await query(scope, "select * from Account where AccountType = 'Income' maxresults 1");
      const income = acct.Account?.[0]?.Id;
      if (!income) throw new Error('QuickBooks has no income account to put the sales in.');
      const made = await api(scope, 'POST', 'item', { Name: ITEM_NAME, Type: 'Service', IncomeAccountRef: { value: income } }, { requestid: sha(`item|${scope}|${conn.realmId}`).slice(0, 36) });
      id = made.Item?.Id;
    }
    conn.itemId = String(id);
    save();
    return conn.itemId;
  }

  // ---- owner API
  function getStatus(res, auth) {
    const c = st().conns[scopeOf(auth)];
    sendJson(res, 200, { configured: configured(), connected: Boolean(configured() && c), companyName: c?.companyName || null, realmId: c?.realmId || null,
      environment: config.environment, connectedAt: c ? new Date(c.connectedAt).toISOString() : null });
  }

  function postConnect(res, auth) {
    if (!configured()) return sendJson(res, 503, { error: 'QuickBooks is not set up on this server' });
    const x = st();
    const t = now();
    for (const [k, p] of Object.entries(x.pending)) if (t - p.at > STATE_TTL_MS) delete x.pending[k];
    const state = crypto.randomBytes(24).toString('hex');
    x.pending[state] = { scope: scopeOf(auth), at: t };
    save();
    const url = `${config.authUrl}?${new URLSearchParams({ client_id: config.clientId, response_type: 'code', scope: QBO_SCOPE, redirect_uri: config.redirectUri, state })}`;
    sendJson(res, 200, { url });
  }

  async function postDisconnect(res, auth) {
    const scope = scopeOf(auth);
    const t = configured() ? tokensOf(scope) : null;
    if (t?.refresh) {
      try {
        await fetchImpl(config.revokeUrl, { method: 'POST', headers: { authorization: basic(), accept: 'application/json', 'content-type': 'application/json' }, body: JSON.stringify({ token: t.refresh }) });
      } catch { /* forgotten here either way */ }
    }
    const had = Boolean(st().conns[scope]);
    delete st().conns[scope];
    save();
    sendJson(res, 200, { disconnected: had });
  }

  async function callback(res, url) {
    const msg = (title, text) => sendHtml(res, 200, page(title, `<div class="card"><h1>${escapeHtml(title)}</h1><p>${escapeHtml(text)}</p></div>`));
    if (!configured()) return msg('Not available', 'QuickBooks is not set up on this server.');
    const x = st();
    const state = url.searchParams.get('state') || '';
    const pend = /^[0-9a-f]{48}$/.test(state) ? x.pending[state] : null;
    if (pend) delete x.pending[state];
    if (!pend || now() - pend.at > STATE_TTL_MS) { save(); return msg('Link expired', 'Open Ridgeline Ops and tap Connect QuickBooks again.'); }
    if (url.searchParams.get('error')) { save(); return msg('Not connected', 'QuickBooks was not connected. You can try again from Ridgeline Ops.'); }
    const code = url.searchParams.get('code') || '';
    const realmId = url.searchParams.get('realmId') || '';
    if (!code || !/^\d{1,30}$/.test(realmId)) { save(); return msg('Not connected', 'QuickBooks did not send back a company. Try again from Ridgeline Ops.'); }
    try {
      const tokens = await tokenCall({ grant_type: 'authorization_code', code, redirect_uri: config.redirectUri });
      const old = x.conns[pend.scope];
      // A different QuickBooks company: the ids we kept belong to the old one.
      if (!old || old.realmId !== realmId) delete x.links[pend.scope];
      x.conns[pend.scope] = { realmId, connectedAt: now(), companyName: '', country: '', enc: encryptText(config.tokenKey, JSON.stringify(tokens)), itemId: old?.realmId === realmId ? old.itemId : undefined };
      try {
        const info = await api(pend.scope, 'GET', `companyinfo/${realmId}`);
        x.conns[pend.scope].companyName = str(info.CompanyInfo?.CompanyName, 120);
        x.conns[pend.scope].country = str(info.CompanyInfo?.Country, 4);
      } catch { /* the name is only shown */ }
      save();
      log('qbo: connected');
      return msg('QuickBooks connected', 'You can close this page and go back to Ridgeline Ops. Tap Sync now to send your clients, invoices and payments.');
    } catch (e) {
      save();
      log(`qbo: connect failed (${e.status || 'network'})`);
      return msg('Not connected', 'QuickBooks could not be reached. Try again from Ridgeline Ops in a minute.');
    }
  }

  // ---- sync
  function linksOf(scope) {
    const x = st();
    if (!x.links[scope]) x.links[scope] = {};
    return x.links[scope];
  }

  async function writeEntity(scope, kind, key, body, link, force, results, extra = {}) {
    const entity = kind === 'customer' ? 'Customer' : 'Invoice';
    const links = linksOf(scope);
    const done = (status, obj, message) => {
      const o = obj?.[entity];
      if (o?.Id) links[key] = { id: String(o.Id), syncToken: String(o.SyncToken ?? '0'), hash: extra.hash, managed: managedHash(kind, o), at: now() };
      results.push({ key, status, qboId: o?.Id ? String(o.Id) : link?.id, ...(message ? { message } : {}) });
    };
    if (!link) {
      try {
        const made = await api(scope, 'POST', kind, body, { requestid: sha(`${scope}|${key}|${extra.hash}`).slice(0, 36) });
        return done('created', made);
      } catch (e) {
        if (kind === 'customer' && e.code === '6240') {
          // The name is already in QuickBooks: that is this client. Link to it rather than make a second one.
          const found = await query(scope, `select * from Customer where DisplayName = '${q(body.DisplayName)}'`);
          const c = found.Customer?.[0];
          if (c) { links[key] = { id: String(c.Id), syncToken: String(c.SyncToken), hash: extra.hash, managed: managedHash('customer', c), at: now() }; results.push({ key, status: 'linked', qboId: String(c.Id), message: 'Linked to the customer with the same name in QuickBooks' }); return; }
        }
        if (kind === 'invoice' && e.code === '6140') {
          const found = await query(scope, `select * from Invoice where DocNumber = '${q(body.DocNumber || '')}'`);
          const inv = found.Invoice?.[0];
          if (inv && force) return await writeEntity(scope, kind, key, body, { id: String(inv.Id), syncToken: String(inv.SyncToken), managed: managedHash('invoice', inv) }, true, results, extra);
          if (inv) { results.push({ key, status: 'conflict', qboId: String(inv.Id), message: `Invoice number ${body.DocNumber} is already in QuickBooks` }); return; }
        }
        throw e;
      }
    }
    const update = async (syncToken) => api(scope, 'POST', kind, { ...body, Id: link.id, SyncToken: syncToken, sparse: true });
    try {
      return done('updated', await update(link.syncToken));
    } catch (e) {
      if (e.code !== '5010') throw e;
      // Stale SyncToken: read the record and see whether anything we manage was changed in QuickBooks.
      const current = (await api(scope, 'GET', `${kind}/${encodeURIComponent(link.id)}`))[entity];
      if (!current) throw e;
      if (!force && link.managed && managedHash(kind, current) !== link.managed) {
        results.push({ key, status: 'conflict', qboId: link.id, message: `Changed in QuickBooks since the last sync` });
        return;
      }
      return done('updated', await update(String(current.SyncToken)));
    }
  }

  async function voidInvoice(scope, key, link, results) {
    const links = linksOf(scope);
    const act = async (syncToken) => api(scope, 'POST', 'invoice', { Id: link.id, SyncToken: syncToken }, { operation: 'void' });
    let r;
    try { r = await act(link.syncToken); } catch (e) {
      if (e.code !== '5010') throw e;
      const current = (await api(scope, 'GET', `invoice/${encodeURIComponent(link.id)}`)).Invoice;
      r = await act(String(current?.SyncToken ?? link.syncToken));
    }
    links[key] = { ...link, syncToken: String(r.Invoice?.SyncToken ?? link.syncToken), voided: true, at: now() };
    results.push({ key, status: 'voided', qboId: link.id });
  }

  async function putSync(req, res, auth) {
    if (!configured()) return sendJson(res, 503, { error: 'QuickBooks is not set up on this server' });
    const scope = scopeOf(auth);
    const conn = st().conns[scope];
    if (!conn) return sendJson(res, 409, { error: 'QuickBooks is not connected', reconnect: true });
    const body = await jsonBody(req, res); if (body === undefined) return;
    const list = (k) => (Array.isArray(body?.[k]) ? body[k] : null);
    const customers = list('customers'), invoices = list('invoices'), payments = list('payments');
    if (!customers || !invoices || !payments) return sendJson(res, 400, { error: 'customers, invoices and payments must be lists' });
    if (customers.length + invoices.length + payments.length > MAX_RECORDS) return sendJson(res, 400, { error: `At most ${MAX_RECORDS} records at a time` });
    if (busy.has(scope)) return sendJson(res, 409, { error: 'A sync is already running. Try again in a minute.' });
    const units = Number.isInteger(body.minorUnits) && body.minorUnits >= 0 && body.minorUnits <= 3 ? body.minorUnits : 2;
    const force = new Set(Array.isArray(body.force) ? body.force.filter((k) => typeof k === 'string').slice(0, MAX_RECORDS) : []);
    const us = !conn.country || conn.country === 'US';
    const links = linksOf(scope);
    const results = [];
    busy.add(scope);
    let stop = null;                    // a reason to give every record still waiting (QuickBooks access ended)
    try {
      const step = async (key, fn) => {
        if (stop) { results.push({ key, status: 'error', message: stop }); return; }
        try { await fn(); } catch (e) {
          if (e.reconnect) { stop = 'QuickBooks access ended. Connect again in Settings.'; results.push({ key, status: 'error', message: stop }); return; }
          results.push({ key, status: 'error', message: str(e.message, 200) || 'QuickBooks refused it' });
        }
      };
      for (const c of customers) {
        const id = String(c?.id || '').toLowerCase();
        if (!UUID_RE.test(id)) continue;
        const key = `customer/${id}`, hash = recordHash(c), link = links[key];
        await step(key, async () => {
          if (link && link.hash === hash && !force.has(key)) { results.push({ key, status: 'unchanged', qboId: link.id }); return; }
          await writeEntity(scope, 'customer', key, customerBody(c), link, force.has(key), results, { hash });
        });
      }
      for (const inv of invoices) {
        const id = String(inv?.id || '').toLowerCase();
        if (!UUID_RE.test(id)) continue;
        const key = `invoice/${id}`, hash = recordHash(inv), link = links[key];
        await step(key, async () => {
          if (inv.void === true) {
            if (!link) { results.push({ key, status: 'skipped', message: 'Never sent to QuickBooks' }); return; }
            if (link.voided) { results.push({ key, status: 'unchanged', qboId: link.id }); return; }
            await voidInvoice(scope, key, link, results);
            return;
          }
          if (link && link.hash === hash && !force.has(key)) { results.push({ key, status: 'unchanged', qboId: link.id }); return; }
          if (!DAY_RE.test(String(inv.date)) || !Array.isArray(inv.lines) || inv.lines.some((l) => !Number.isSafeInteger(l?.amountMinor))) {
            results.push({ key, status: 'error', message: 'The invoice could not be read' }); return;
          }
          const customer = links[`customer/${String(inv.customerId || '').toLowerCase()}`];
          if (!customer) { results.push({ key, status: 'error', message: 'Its client is not in QuickBooks yet' }); return; }
          const item = await itemRef(scope);
          await writeEntity(scope, 'invoice', key, invoiceBody(inv, { customerRef: customer.id, itemRef: item, minorUnits: units, us }), link, force.has(key), results, { hash });
        });
      }
      for (const p of payments) {
        const id = String(p?.id || '').toLowerCase();
        if (!UUID_RE.test(id)) continue;
        const key = `payment/${id}`, link = links[key];
        await step(key, async () => {
          if (link) { results.push({ key, status: 'unchanged', qboId: link.id }); return; }       // payments are written once
          if (!Number.isSafeInteger(p.amountMinor) || p.amountMinor <= 0 || !DAY_RE.test(String(p.date))) { results.push({ key, status: 'error', message: 'The payment could not be read' }); return; }
          const inv = links[`invoice/${String(p.invoiceId || '').toLowerCase()}`];
          const customer = links[`customer/${String(p.customerId || '').toLowerCase()}`];
          if (!inv || !customer) { results.push({ key, status: 'error', message: 'Its invoice is not in QuickBooks yet' }); return; }
          const made = await api(scope, 'POST', 'payment', paymentBody(p, { customerRef: customer.id, invoiceRef: inv.id, minorUnits: units }),
            { requestid: sha(`${scope}|${key}`).slice(0, 36) });
          links[key] = { id: String(made.Payment?.Id), at: now() };
          results.push({ key, status: 'created', qboId: String(made.Payment?.Id) });
        });
      }
    } finally {
      busy.delete(scope);
      save();
    }
    log(`qbo: sync ${results.length} records`);
    sendJson(res, 200, { results });
  }

  function removeBusiness(id) {
    const x = st();
    delete x.conns[id];
    delete x.links[id];
    for (const [k, p] of Object.entries(x.pending)) if (p.scope === id) delete x.pending[k];
  }

  function purge(t, companies) {
    const x = st();
    for (const scope of Object.keys(x.conns)) if (scope && !companies[scope]) delete x.conns[scope];
    for (const scope of Object.keys(x.links)) if (scope && !companies[scope]) delete x.links[scope];
    for (const [k, p] of Object.entries(x.pending)) if (t - p.at > STATE_TTL_MS) delete x.pending[k];
  }

  return {
    purge,
    removeBusiness,
    matchesPublic: (path) => path.startsWith('/qbo/'),
    async handlePublic(req, res, path, url) {
      if (req.method !== 'GET') return sendJson(res, 405, { error: 'Method not allowed' });
      if (!ipAllowed(req)) return sendHtml(res, 429, page('Slow down', '<div class="card"><p>Too many requests from your connection. Please try again in a minute.</p></div>'));
      if (path === '/qbo/callback') return await callback(res, url);
      if (path === '/qbo/launch') return sendHtml(res, 200, page('QuickBooks', '<div class="card"><h1>Ridgeline Ops and QuickBooks</h1><p>Open Ridgeline Ops on your phone, then Settings, QuickBooks Online, Connect QuickBooks. Clients, invoices and payments are sent from the app.</p></div>'));
      if (path === '/qbo/disconnected') return sendHtml(res, 200, page('QuickBooks', '<div class="card"><h1>QuickBooks disconnected</h1><p>Ridgeline Ops no longer sends anything to QuickBooks. Connect again any time from Settings in the app.</p></div>'));
      return sendHtml(res, 404, page('Not available', '<div class="card"><h1>This page is not available</h1></div>'));
    },
    async handleApi(req, res, path, url, auth) {
      if (path === '/v1/qbo/status' && req.method === 'GET') { getStatus(res, auth); return true; }
      if (path === '/v1/qbo/connect' && req.method === 'POST') { postConnect(res, auth); return true; }
      if (path === '/v1/qbo/sync' && req.method === 'PUT') { await putSync(req, res, auth); return true; }
      if (path === '/v1/qbo/disconnect' && req.method === 'POST') { await postDisconnect(res, auth); return true; }
      return false;
    },
  };
}
