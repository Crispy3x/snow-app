// Card payments through Stripe Connect (Ridgeline Ops Pro, phase 4). Zero dependencies: the Stripe REST API is called
// with fetch, and webhooks are checked with node:crypto. Off until STRIPE_SECRET_KEY and STRIPE_WEBHOOK_SECRET are set.
//
// Each business connects its own Stripe account (Connect Standard, direct charges): the customer pays the business,
// Stripe's fees come out of the business's account, disputes are the business's, and this server only starts the
// payment. An application fee is taken only if STRIPE_APPLICATION_FEE_PERCENT is set (default 0: none).
//
// Owner API (business key or owner token):
//   GET  /v1/stripe/connect/status   what the server and Stripe say: configured, connected, charges enabled.
//   POST /v1/stripe/connect/link     a Stripe onboarding link for the business's account (made the first time). The app opens it in Safari.
//   PUT  /v1/stripe/invoices         the invoices customers may pay: { invoices: [{ token, number, label, amountMinor, currency, due,
//                                    dueDate, feeMillipercent, state, customerRef, autopay, offerSavedCard, status }] }.
//   GET  /v1/stripe/events?after=    payments, failed automatic charges, saved cards and refunded card fees, for the app.
// Customer pages (no key, the random code is the access):
//   GET  /p/<token>                  the pay page; POST /p/<token>/checkout starts Stripe Checkout; POST /p/<token>/save-card
//                                    starts Checkout in setup mode to save a card for automatic payments.
// Stripe:
//   POST /v1/stripe/webhook          signed by Stripe (Stripe-Signature, HMAC-SHA256 with STRIPE_WEBHOOK_SECRET). Each event is
//                                    handled once.
//
// Automatic charges: an invoice marked autopay is charged on the customer's saved card on its due day, then 3 and 7 days
// later if that fails (RETRY_DAYS). After each failure the customer is emailed a pay link (their email is read from Stripe at
// that moment, never stored here). Card fees are only charged on credit cards: for debit and prepaid cards the fee is left
// off (saved cards) or refunded at once (Checkout), as card network rules require.
import crypto from 'node:crypto';

const TOKEN_RE = /^[A-Za-z0-9]{22,64}$/;
const REF_RE = /^[0-9a-f-]{36}$/;
const DAY = 86_400_000;
export const RETRY_DAYS = [0, 3, 7];
export const MAX_FEE_MILLIPERCENT = 3000;               // 3%: Visa's surcharge limit, and the owner's cap
export const BANNED_FEE_STATES = new Set(['CT', 'MA', 'ME', 'PR']);
export const FEE_CAP_BY_STATE = { CO: 2000 };
const MAX_INVOICES_PER_BUSINESS = 5000;
const EVENT_KEEP_DAYS = 120;
const INVOICE_KEEP_DAYS = 400;
const MAX_PROCESSED = 5000;

export function loadStripeConfig(env = process.env) {
  const pct = Number(env.STRIPE_APPLICATION_FEE_PERCENT);
  return {
    secretKey: env.STRIPE_SECRET_KEY || '',
    webhookSecret: env.STRIPE_WEBHOOK_SECRET || '',
    connectClientId: env.STRIPE_CONNECT_CLIENT_ID || '',          // not needed for Standard account links; kept for OAuth if ever used
    apiUrl: (env.STRIPE_API_URL || 'https://api.stripe.com').replace(/\/+$/, ''),
    applicationFeePercent: Number.isFinite(pct) && pct > 0 ? Math.min(pct, 10) : 0,
    autoCharge: env.STRIPE_AUTOCHARGE !== '0',
  };
}

/** Checks a Stripe-Signature header ("t=<unix seconds>,v1=<hex>,...") against the raw body: HMAC-SHA256 of "<t>.<body>"
 *  with the endpoint secret, compared in constant time, and the time within `toleranceSec` of now. */
export function verifyStripeSignature(rawBody, header, secret, nowMs, toleranceSec = 300) {
  if (!secret || typeof header !== 'string' || header.length > 2000) return false;
  let t = null;
  const sigs = [];
  for (const part of header.split(',')) {
    const i = part.indexOf('=');
    if (i < 0) continue;
    const k = part.slice(0, i).trim(), v = part.slice(i + 1).trim();
    if (k === 't' && /^\d{1,12}$/.test(v)) t = Number(v);
    if (k === 'v1' && /^[0-9a-f]{64}$/.test(v)) sigs.push(v);
  }
  if (t === null || sigs.length === 0) return false;
  if (Math.abs(nowMs / 1000 - t) > toleranceSec) return false;
  const body = Buffer.isBuffer(rawBody) ? rawBody : Buffer.from(String(rawBody), 'utf8');
  const expected = crypto.createHmac('sha256', secret).update(`${t}.`).update(body).digest();
  return sigs.some((s) => crypto.timingSafeEqual(Buffer.from(s, 'hex'), expected));
}

/** Makes a Stripe-Signature header for a body (for tests and local checks). */
export function signStripePayload(rawBody, secret, tSec) {
  const sig = crypto.createHmac('sha256', secret).update(`${tSec}.${rawBody}`).digest('hex');
  return `t=${tSec},v1=${sig}`;
}

/** The fee rate allowed for an invoice: the app's rate, at most 3%, none in states that ban surcharges or when the state is unknown, 2% in Colorado. */
export function allowedFeeMillipercent(rate, state) {
  if (!Number.isInteger(rate) || rate <= 0) return 0;
  const s = typeof state === 'string' ? state.toUpperCase() : '';
  if (!/^[A-Z]{2}$/.test(s) || BANNED_FEE_STATES.has(s)) return 0;     // no state known: no fee
  return Math.min(rate, MAX_FEE_MILLIPERCENT, FEE_CAP_BY_STATE[s] ?? MAX_FEE_MILLIPERCENT);
}

/** The card fee on an amount in minor units, halves rounded up (same as the app's CardFeeRules.fee). */
export function cardFee(amountMinor, millipercent) {
  if (!Number.isSafeInteger(amountMinor) || amountMinor <= 0 || millipercent <= 0) return 0;
  return Math.floor((amountMinor * Math.min(millipercent, MAX_FEE_MILLIPERCENT) + 50_000) / 100_000);
}

/** When try number `attempt` (0, 1, 2) of an automatic charge is due, for an invoice due on `dueDate` (yyyy-MM-dd, UTC
 *  midnight), or null after the last try. */
export function retryAt(dueDate, attempt) {
  if (!/^\d{4}-\d{2}-\d{2}$/.test(String(dueDate)) || !Number.isInteger(attempt) || attempt < 0 || attempt >= RETRY_DAYS.length) return null;
  const base = Date.parse(`${dueDate}T00:00:00Z`);
  return Number.isFinite(base) ? base + RETRY_DAYS[attempt] * DAY : null;
}

/** Form-encodes nested params the way Stripe reads them: a[b][0][c]=v. */
export function formEncode(obj, prefix = '') {
  const out = [];
  for (const [k, v] of Object.entries(obj)) {
    if (v === undefined || v === null) continue;
    const key = prefix ? `${prefix}[${k}]` : k;
    if (Array.isArray(v)) v.forEach((item, i) => (typeof item === 'object' ? out.push(formEncode(item, `${key}[${i}]`)) : out.push(`${encodeURIComponent(`${key}[${i}]`)}=${encodeURIComponent(item)}`)));
    else if (typeof v === 'object') out.push(formEncode(v, key));
    else out.push(`${encodeURIComponent(key)}=${encodeURIComponent(String(v))}`);
  }
  return out.filter(Boolean).join('&');
}

export function createStripe({ config, portalConfig, getState, save, now, fetchImpl, log, sendJson, sendHtml, page, jsonBody, ipAllowed, escapeHtml, cleanText, formatMoney, emailDaily }) {
  const configured = () => Boolean(config.secretKey && config.webhookSecret);
  const st = () => {
    const s = getState();
    if (!s.stripe || typeof s.stripe !== 'object') s.stripe = {};
    const x = s.stripe;
    for (const k of ['accounts', 'invoices', 'customers', 'charges']) if (!x[k] || typeof x[k] !== 'object' || Array.isArray(x[k])) x[k] = {};
    if (!Array.isArray(x.events)) x.events = [];
    if (!Array.isArray(x.processed)) x.processed = [];
    if (!Number.isInteger(x.seq)) x.seq = x.events.reduce((m, e) => Math.max(m, e.seq || 0), 0);
    return x;
  };
  const scopeOf = (auth) => (auth.owner ? '' : auth.company);
  const base = () => (portalConfig.publicUrl || '').replace(/\/+$/, '');

  // ---- Stripe REST
  async function stripe(method, path, params, { account, idempotencyKey } = {}) {
    const headers = { authorization: `Bearer ${config.secretKey}`, 'stripe-version': '2024-06-20' };
    if (account) headers['stripe-account'] = account;
    if (idempotencyKey) headers['idempotency-key'] = idempotencyKey;
    let url = `${config.apiUrl}/v1/${path}`;
    let body;
    if (method === 'GET') { const q = params ? formEncode(params) : ''; if (q) url += `?${q}`; }
    else { headers['content-type'] = 'application/x-www-form-urlencoded'; body = formEncode(params || {}); }
    const r = await fetchImpl(url, { method, headers, body });
    let data = {};
    try { data = await r.json(); } catch { data = {}; }
    if (!r.ok) {
      const err = new Error(data?.error?.message || `Stripe ${r.status}`);
      err.status = r.status; err.stripe = data?.error || {};
      throw err;
    }
    return data;
  }

  function addEvent(scope, e) {
    const x = st();
    x.seq += 1;
    x.events.push({ seq: x.seq, owner: scope, at: new Date(now()).toISOString(), ...e });
  }

  function purge(t, companies) {
    const x = st();
    x.events = x.events.filter((e) => t - Date.parse(e.at) <= EVENT_KEEP_DAYS * DAY && (!e.owner || companies[e.owner]));
    for (const [token, inv] of Object.entries(x.invoices)) {
      if (t - (inv.updatedAt || 0) > INVOICE_KEEP_DAYS * DAY || (inv.owner && !companies[inv.owner])) { delete x.invoices[token]; delete x.charges[token]; }
    }
    for (const [scope] of Object.entries(x.accounts)) if (scope && !companies[scope]) delete x.accounts[scope];
    for (const [key, c] of Object.entries(x.customers)) if (c.owner && !companies[c.owner]) delete x.customers[key];
  }

  function removeBusiness(id) {
    const x = st();
    delete x.accounts[id];
    for (const [token, inv] of Object.entries(x.invoices)) if (inv.owner === id) { delete x.invoices[token]; delete x.charges[token]; }
    for (const [key, c] of Object.entries(x.customers)) if (c.owner === id) delete x.customers[key];
    x.events = x.events.filter((e) => e.owner !== id);
  }

  // ---- owner API
  async function getStatus(res, auth) {
    const scope = scopeOf(auth);
    const acct = st().accounts[scope];
    if (!configured()) return sendJson(res, 200, { configured: false, connected: false, accountId: null, chargesEnabled: false, detailsSubmitted: false });
    if (acct && (!acct.checkedAt || now() - acct.checkedAt > 60_000)) {
      try {
        const a = await stripe('GET', `accounts/${encodeURIComponent(acct.accountId)}`);
        acct.chargesEnabled = a.charges_enabled === true; acct.detailsSubmitted = a.details_submitted === true; acct.checkedAt = now();
        save();
      } catch { /* keep the last answer */ }
    }
    sendJson(res, 200, { configured: true, connected: Boolean(acct), accountId: acct?.accountId || null, chargesEnabled: Boolean(acct?.chargesEnabled),
      detailsSubmitted: Boolean(acct?.detailsSubmitted), applicationFeePercent: config.applicationFeePercent });
  }

  async function postLink(res, auth) {
    if (!configured()) return sendJson(res, 503, { error: 'Card payments are not set up on this server' });
    if (!base()) return sendJson(res, 503, { error: 'PUBLIC_URL is not set' });
    const scope = scopeOf(auth);
    const x = st();
    try {
      if (!x.accounts[scope]) {
        const a = await stripe('POST', 'accounts', { type: 'standard', metadata: { ridgeline_business: scope || 'owner' } },
          { idempotencyKey: `acct-${scope || 'owner'}-${Math.floor(now() / DAY)}` });
        x.accounts[scope] = { accountId: a.id, chargesEnabled: false, detailsSubmitted: false, createdAt: now() };
        save();
      }
      const link = await stripe('POST', 'account_links', { account: x.accounts[scope].accountId, type: 'account_onboarding',
        refresh_url: `${base()}/stripe/connect/refresh`, return_url: `${base()}/stripe/connect/return` });
      log('stripe: onboarding link made');
      sendJson(res, 200, { url: link.url });
    } catch (e) {
      log(`stripe: onboarding link failed (${e.status || 'network'})`);
      sendJson(res, 502, { error: 'Stripe could not be reached. Try again.' });
    }
  }

  async function putInvoices(req, res, auth) {
    const body = await jsonBody(req, res); if (body === undefined) return;
    if (!body || !Array.isArray(body.invoices) || body.invoices.length > 500) return sendJson(res, 400, { error: 'invoices must be a list of at most 500' });
    const scope = scopeOf(auth);
    const x = st();
    let stored = 0, removed = 0, ignored = 0;
    for (const v of body.invoices) {
      const token = v && String(v.token);
      if (!v || !TOKEN_RE.test(token)) { ignored++; continue; }
      const old = x.invoices[token];
      if (old && old.owner !== scope) { ignored++; continue; }
      if (v.status === 'paid' || v.status === 'void') { if (old) { delete x.invoices[token]; delete x.charges[token]; removed++; } continue; }
      if (!Number.isSafeInteger(v.amountMinor) || v.amountMinor <= 0 || v.amountMinor > 100_000_000 || !/^[A-Z]{3}$/.test(String(v.currency))) { ignored++; continue; }
      if (!old && Object.values(x.invoices).filter((i) => i.owner === scope).length >= MAX_INVOICES_PER_BUSINESS) { ignored++; continue; }
      const state = /^[A-Za-z]{2}$/.test(String(v.state || '')) ? String(v.state).toUpperCase() : '';
      x.invoices[token] = { owner: scope, number: cleanText(v.number, 24), label: cleanText(v.label, 120), amountMinor: v.amountMinor, currency: v.currency,
        due: cleanText(v.due, 40), dueDate: /^\d{4}-\d{2}-\d{2}$/.test(String(v.dueDate)) ? v.dueDate : '',
        feeMillipercent: allowedFeeMillipercent(v.feeMillipercent, state), state,
        customerRef: REF_RE.test(String(v.customerRef)) ? String(v.customerRef).toLowerCase() : '',
        autopay: v.autopay === true, offerSavedCard: v.offerSavedCard === true, paid: old?.paid || false, updatedAt: now() };
      // A changed amount starts the automatic charge tries again.
      if (old && old.amountMinor !== v.amountMinor) delete x.charges[token];
      stored++;
    }
    save();
    sendJson(res, 200, { stored, removed, ignored });
  }

  function getEvents(res, url, auth) {
    const x = st();
    const raw = url.searchParams.get('after');
    let after = 0;
    if (raw !== null) {
      if (!/^\d{1,15}$/.test(raw)) return sendJson(res, 400, { error: 'after must be a cursor from an earlier answer' });
      after = Number(raw);
      if (after > x.seq) after = 0;
    }
    const scope = scopeOf(auth);
    const newer = x.events.filter((e) => e.owner === scope && e.seq > after).sort((a, b) => a.seq - b.seq);
    const list = newer.slice(0, 200);
    const more = newer.length > 200;
    sendJson(res, 200, { events: list.map(({ owner, ...e }) => e), cursor: more ? list[list.length - 1].seq : x.seq, more });
  }

  // ---- the pay page
  const appFee = (total) => (config.applicationFeePercent > 0 ? Math.round(total * config.applicationFeePercent / 100) : 0);
  const feeLabel = (rate) => `Card processing fee (${(rate / 1000).toString()}%)`;

  function payPage(token, flag) {
    const inv = st().invoices[token];
    const acct = st().accounts[inv.owner];
    const money = (m) => formatMoney(m, inv.currency, inv.currency === 'JPY' ? 0 : 2) || `${(m / 100).toFixed(2)} ${inv.currency}`;
    const fee = cardFee(inv.amountMinor, inv.feeMillipercent);
    let h = `<div class="card"><p class="small">Invoice ${escapeHtml(inv.number)}</p><h1>${escapeHtml(money(inv.amountMinor))}</h1><p>${escapeHtml(inv.label)}${inv.due ? `<br><span class="small">Due ${escapeHtml(inv.due)}</span>` : ''}</p></div>`;
    if (flag === 'paid' || inv.paid) return page(`Invoice ${inv.number}`, `<div class="card"><h1>Thank you!</h1><p>Your payment for invoice ${escapeHtml(inv.number)} went through. Stripe emails your receipt if you gave an email address.</p></div>`);
    if (flag === 'saved') h += '<div class="card"><p><strong>Card saved.</strong> Future invoices and installments will be charged to it on their due date. You can ask the business to stop this at any time.</p></div>';
    if (!configured() || !acct || !acct.chargesEnabled) {
      h += '<div class="card"><p>Paying online is not available right now. Please use the other ways to pay on your invoice, or contact the business.</p></div>';
      return page(`Invoice ${inv.number}`, h);
    }
    h += '<div class="card"><table>';
    h += `<tr><td>Invoice ${escapeHtml(inv.number)}</td><td class="r">${escapeHtml(money(inv.amountMinor))}</td></tr>`;
    if (fee > 0) h += `<tr><td>${escapeHtml(feeLabel(inv.feeMillipercent))}<br><span class="small">Credit cards only. Refunded automatically if you pay with a debit or prepaid card.</span></td><td class="r">${escapeHtml(money(fee))}</td></tr>`;
    h += `<tr><td><strong>Total by card</strong></td><td class="r"><strong>${escapeHtml(money(inv.amountMinor + fee))}</strong></td></tr></table>`;
    h += `<form method="post" action="/p/${escapeHtml(token)}/checkout"><button type="submit">Pay ${escapeHtml(money(inv.amountMinor + fee))} by card</button></form>`;
    h += '<p class="small">You pay on a secure Stripe page. This site never sees your card number.</p></div>';
    if (inv.offerSavedCard && inv.customerRef) {
      h += `<div class="card"><h2>Pay automatically</h2><p class="small">Save a card with Stripe and your future invoices and seasonal installments are charged on their due date. If a charge fails you get an email with a pay link. You can ask the business to stop at any time.</p>
<form method="post" action="/p/${escapeHtml(token)}/save-card"><button type="submit" class="btn alt">Save a card for automatic payments</button></form></div>`;
    }
    return page(`Invoice ${inv.number}`, h);
  }

  async function startCheckout(res, token, mode) {
    const x = st();
    const inv = x.invoices[token];
    const acct = x.accounts[inv.owner];
    if (!configured() || !acct || !acct.chargesEnabled || !base()) return sendHtml(res, 503, page('Not available', '<div class="card"><p>Paying online is not available right now.</p></div>'));
    try {
      let session;
      if (mode === 'setup') {
        if (!inv.offerSavedCard || !inv.customerRef) return sendHtml(res, 403, page('Not available', '<div class="card"><p>Saving a card is not offered for this invoice.</p></div>'));
        const customer = await ensureCustomer(inv.owner, inv.customerRef, acct.accountId);
        session = await stripe('POST', 'checkout/sessions', { mode: 'setup', customer, payment_method_types: ['card'],
          success_url: `${base()}/p/${token}?saved=1`, cancel_url: `${base()}/p/${token}`,
          metadata: { ridgeline_token: token, ridgeline_customer: inv.customerRef } }, { account: acct.accountId });
      } else {
        const fee = cardFee(inv.amountMinor, inv.feeMillipercent);
        const items = [{ quantity: 1, price_data: { currency: inv.currency.toLowerCase(), unit_amount: inv.amountMinor, product_data: { name: `Invoice ${inv.number}` } } }];
        if (fee > 0) items.push({ quantity: 1, price_data: { currency: inv.currency.toLowerCase(), unit_amount: fee, product_data: { name: feeLabel(inv.feeMillipercent) } } });
        const meta = { ridgeline_token: token, ridgeline_invoice: inv.number, ridgeline_amount: String(inv.amountMinor), ridgeline_fee: String(fee) };
        const pid = { metadata: meta };
        const app = appFee(inv.amountMinor + fee);
        if (app > 0) pid.application_fee_amount = app;
        const saved = inv.customerRef ? x.customers[`${inv.owner}|${inv.customerRef}`] : null;
        session = await stripe('POST', 'checkout/sessions', { mode: 'payment', line_items: items, payment_method_types: ['card'], payment_intent_data: pid, metadata: meta,
          ...(saved ? { customer: saved.customerId } : {}),
          success_url: `${base()}/p/${token}?paid=1`, cancel_url: `${base()}/p/${token}` }, { account: acct.accountId });
      }
      if (typeof session.url !== 'string' || !session.url.startsWith('https://')) throw new Error('no url');
      res.writeHead(303, { location: session.url, 'cache-control': 'no-store', 'referrer-policy': 'no-referrer' });
      res.end();
    } catch (e) {
      log(`stripe: checkout failed (${e.status || 'network'})`);
      sendHtml(res, 502, page('Try again', '<div class="card"><p>The payment page could not be opened. Please try again in a minute.</p></div>'));
    }
  }

  async function ensureCustomer(owner, ref, account) {
    const x = st();
    const key = `${owner}|${ref}`;
    if (x.customers[key]?.customerId) return x.customers[key].customerId;
    const c = await stripe('POST', 'customers', { metadata: { ridgeline_customer: ref } }, { account, idempotencyKey: `cust-${owner || 'owner'}-${ref}` });
    x.customers[key] = { owner, customerId: c.id, createdAt: now() };
    save();
    return c.id;
  }

  // ---- webhooks
  const scopeForAccount = (accountId) => {
    for (const [scope, a] of Object.entries(st().accounts)) if (a.accountId === accountId) return scope;
    return null;
  };

  function recordPaid(scope, token, { amountMinor, feeMinor, paymentIntent }) {
    const x = st();
    if (x.events.some((e) => e.kind === 'paid' && e.paymentIntent === paymentIntent)) return false;     // once per payment
    const inv = x.invoices[token];
    if (inv && inv.owner === scope) { inv.paid = true; inv.updatedAt = now(); }
    addEvent(scope, { kind: 'paid', token, number: inv?.number || null, amountMinor, feeMinor, paymentIntent });
    return true;
  }

  async function handleEvent(evt) {
    const x = st();
    const obj = evt?.data?.object || {};
    const scope = evt.account ? scopeForAccount(evt.account) : null;
    if (scope === null) return;                                     // not one of our connected accounts
    const account = evt.account;
    if (evt.type === 'checkout.session.completed' && obj.mode === 'payment' && obj.payment_status === 'paid') {
      const token = obj.metadata?.ridgeline_token;
      if (!TOKEN_RE.test(String(token)) || typeof obj.payment_intent !== 'string') return;
      if (x.events.some((e) => e.kind === 'paid' && e.paymentIntent === obj.payment_intent)) return;     // already recorded
      const amount = Number(obj.metadata?.ridgeline_amount) || 0;
      let fee = Number(obj.metadata?.ridgeline_fee) || 0;
      if (fee > 0) {
        // Card fees only on credit cards: a debit or prepaid card gets the fee back at once.
        const pi = await stripe('GET', `payment_intents/${encodeURIComponent(obj.payment_intent)}`, { expand: ['latest_charge'] }, { account });
        const funding = pi?.latest_charge?.payment_method_details?.card?.funding;
        if (funding !== 'credit') {
          await stripe('POST', 'refunds', { payment_intent: obj.payment_intent, amount: fee, metadata: { ridgeline_reason: 'card_fee_not_allowed' } },
            { account, idempotencyKey: `feerefund-${obj.payment_intent}` });
          addEvent(scope, { kind: 'fee_refunded', token, number: x.invoices[token]?.number || null, feeMinor: fee, paymentIntent: obj.payment_intent });
          fee = 0;
        }
      }
      recordPaid(scope, token, { amountMinor: amount || (obj.amount_total || 0) - fee, feeMinor: fee, paymentIntent: obj.payment_intent });
      return;
    }
    if (evt.type === 'checkout.session.completed' && obj.mode === 'setup' && typeof obj.setup_intent === 'string') {
      const ref = String(obj.metadata?.ridgeline_customer || '');
      if (!REF_RE.test(ref)) return;
      const si = await stripe('GET', `setup_intents/${encodeURIComponent(obj.setup_intent)}`, { expand: ['payment_method'] }, { account });
      const pm = si?.payment_method;
      if (!pm || typeof pm.id !== 'string') return;
      const card = pm.card || {};
      const key = `${scope}|${ref}`;
      x.customers[key] = { ...(x.customers[key] || {}), owner: scope, customerId: obj.customer || x.customers[key]?.customerId, paymentMethod: pm.id,
        funding: card.funding || 'unknown', card: `${String(card.brand || 'Card').replace(/^./, (c) => c.toUpperCase())} ending ${String(card.last4 || '').slice(0, 4)}`, savedAt: now() };
      if (x.customers[key].customerId) {
        await stripe('POST', `customers/${encodeURIComponent(x.customers[key].customerId)}`, { invoice_settings: { default_payment_method: pm.id } }, { account });
      }
      addEvent(scope, { kind: 'card_saved', customerRef: ref, card: x.customers[key].card });
      return;
    }
    if (evt.type === 'payment_intent.succeeded' && obj.metadata?.ridgeline_autocharge === '1') {
      recordPaid(scope, obj.metadata.ridgeline_token, { amountMinor: Number(obj.metadata.ridgeline_amount) || obj.amount, feeMinor: Number(obj.metadata.ridgeline_fee) || 0, paymentIntent: obj.id });
    }
  }

  async function webhook(req, res) {
    if (!configured()) return sendJson(res, 503, { error: 'Card payments are not set up on this server' });
    const chunks = [];
    let size = 0;
    for await (const c of req) { size += c.length; if (size > 1_000_000) return sendJson(res, 413, { error: 'Request too large' }); chunks.push(c); }
    const raw = Buffer.concat(chunks);
    if (!verifyStripeSignature(raw, req.headers['stripe-signature'], config.webhookSecret, now())) return sendJson(res, 400, { error: 'Bad signature' });
    let evt;
    try { evt = JSON.parse(raw.toString('utf8')); } catch { return sendJson(res, 400, { error: 'Bad body' }); }
    if (!evt || typeof evt.id !== 'string') return sendJson(res, 400, { error: 'Bad body' });
    const x = st();
    if (x.processed.includes(evt.id)) return sendJson(res, 200, { received: true, duplicate: true });     // Stripe retries: handled once
    try { await handleEvent(evt); }
    catch (e) { log(`stripe: webhook handling failed (${e.status || 'error'})`); return sendJson(res, 500, { error: 'Try again' }); }   // Stripe sends it again later
    x.processed.push(evt.id);
    if (x.processed.length > MAX_PROCESSED) x.processed.splice(0, x.processed.length - MAX_PROCESSED);
    save();
    sendJson(res, 200, { received: true });
  }

  // ---- automatic charges
  async function emailFailure(scope, inv, token, account, customerId, finalTry) {
    if (!portalConfig.resendKey || !portalConfig.fromEmail || !base()) return;
    const day = new Date(now()).toISOString().slice(0, 10);
    const used = emailDaily.get(day) ?? 0;
    if (used >= portalConfig.emailDailyCap) return;
    let email = '';
    try { email = (await stripe('GET', `customers/${encodeURIComponent(customerId)}`, null, { account }))?.email || ''; } catch { return; }
    if (!email || email.length > 254 || /[\s,;<>]/.test(email) || !email.includes('@')) return;
    const text = [`Hello,`, '', `We could not charge your saved card for invoice ${inv.number} (${inv.label}).`,
      finalTry ? 'We will not try again automatically.' : 'We will try again in a few days.',
      `You can pay now here: ${base()}/p/${token}`, '', 'If your card changed, you can save the new one on that page.'].join('\n');
    try {
      const r = await fetchImpl(portalConfig.emailUrl, { method: 'POST', headers: { 'content-type': 'application/json', authorization: `Bearer ${portalConfig.resendKey}` },
        body: JSON.stringify({ from: portalConfig.fromEmail, to: [email], subject: cleanText(`Payment for invoice ${inv.number} did not go through`, 150), text }) });
      if (r.ok) emailDaily.set(day, used + 1);
    } catch { /* the app is told about the failure anyway */ }
  }

  /** One pass: charges every autopay invoice whose next try is due. Returns how many were tried. */
  async function runAutoCharge() {
    if (!configured() || !config.autoCharge) return 0;
    const x = st();
    const t = now();
    let tried = 0;
    for (const [token, inv] of Object.entries(x.invoices)) {
      if (!inv.autopay || inv.paid || !inv.customerRef || !inv.dueDate) continue;
      const acct = x.accounts[inv.owner];
      const saved = x.customers[`${inv.owner}|${inv.customerRef}`];
      if (!acct?.chargesEnabled || !saved?.paymentMethod || !saved.customerId) continue;
      const ch = x.charges[token] || { attempts: 0 };
      const when = retryAt(inv.dueDate, ch.attempts);
      if (when === null || t < when || (ch.lastAt && t - ch.lastAt < 12 * 3_600_000)) continue;
      const fee = saved.funding === 'credit' ? cardFee(inv.amountMinor, inv.feeMillipercent) : 0;
      const meta = { ridgeline_token: token, ridgeline_invoice: inv.number, ridgeline_amount: String(inv.amountMinor), ridgeline_fee: String(fee), ridgeline_autocharge: '1' };
      const params = { amount: inv.amountMinor + fee, currency: inv.currency.toLowerCase(), customer: saved.customerId, payment_method: saved.paymentMethod,
        off_session: true, confirm: true, metadata: meta, description: `Invoice ${inv.number}` };
      const app = appFee(inv.amountMinor + fee);
      if (app > 0) params.application_fee_amount = app;
      tried++;
      ch.lastAt = t;
      try {
        const pi = await stripe('POST', 'payment_intents', params, { account: acct.accountId, idempotencyKey: `autocharge-${token}-${inv.amountMinor}-${ch.attempts}` });
        if (pi.status === 'succeeded') {
          recordPaid(inv.owner, token, { amountMinor: inv.amountMinor, feeMinor: fee, paymentIntent: pi.id });
          ch.attempts = RETRY_DAYS.length;
        } else {
          throw Object.assign(new Error('not completed'), { status: 402 });
        }
      } catch (e) {
        ch.attempts += 1;
        const next = retryAt(inv.dueDate, ch.attempts);
        addEvent(inv.owner, { kind: 'failed', token, number: inv.number, attempt: ch.attempts, nextRetryAt: next ? new Date(next).toISOString() : null,
          message: cleanText(e.stripe?.decline_code || e.stripe?.code || 'card_declined', 60) });
        await emailFailure(inv.owner, inv, token, acct.accountId, saved.customerId, next === null);
      }
      x.charges[token] = ch;
    }
    if (tried) save();
    return tried;
  }

  let timer = null;
  function startTimer() {
    if (timer || !configured() || !config.autoCharge) return;
    timer = setInterval(() => { runAutoCharge().catch(() => {}); }, 3_600_000);
    timer.unref?.();
  }
  startTimer();

  return {
    purge,
    removeBusiness,
    runAutoCharge,
    matchesPublic: (path) => path.startsWith('/p/') || path.startsWith('/stripe/') || path === '/v1/stripe/webhook',
    async handlePublic(req, res, path, url) {
      if (path === '/v1/stripe/webhook') {
        if (req.method !== 'POST') return sendJson(res, 405, { error: 'Method not allowed' });
        return await webhook(req, res);
      }
      if (!ipAllowed(req)) return sendHtml(res, 429, page('Slow down', '<div class="card"><p>Too many requests from your connection. Please try again in a minute.</p></div>'));
      if (path === '/stripe/connect/return' || path === '/stripe/connect/refresh') {
        const done = path.endsWith('return');
        return sendHtml(res, 200, page('Stripe', `<div class="card"><h1>${done ? 'Back to the app' : 'Link expired'}</h1><p>${done ? 'You can close this page and go back to Ridgeline Ops. It shows whether your Stripe account is ready.' : 'Open Ridgeline Ops and tap Connect Stripe again for a fresh link.'}</p></div>`));
      }
      const m = path.match(/^\/p\/([^/]+)(\/checkout|\/save-card)?$/);
      if (!m) return sendHtml(res, 404, page('Not available', '<div class="card"><h1>This page is not available</h1></div>'));
      const token = m[1];
      if (!TOKEN_RE.test(token) || !st().invoices[token]) {
        return sendHtml(res, 404, page('Invoice not available', '<div class="card"><h1>This invoice is not available to pay online</h1><p>It may be paid already, or the link is old. Please contact the business.</p></div>'));
      }
      if (!m[2] && req.method === 'GET') return sendHtml(res, 200, payPage(token, url.searchParams.get('paid') === '1' ? 'paid' : url.searchParams.get('saved') === '1' ? 'saved' : ''));
      if (m[2] === '/checkout' && req.method === 'POST') return await startCheckout(res, token, 'payment');
      if (m[2] === '/save-card' && req.method === 'POST') return await startCheckout(res, token, 'setup');
      return sendJson(res, 405, { error: 'Method not allowed' });
    },
    async handleApi(req, res, path, url, auth) {
      if (path === '/v1/stripe/connect/status' && req.method === 'GET') { await getStatus(res, auth); return true; }
      if (path === '/v1/stripe/connect/link' && req.method === 'POST') { await postLink(res, auth); return true; }
      if (path === '/v1/stripe/invoices' && req.method === 'PUT') { await putInvoices(req, res, auth); return true; }
      if (path === '/v1/stripe/events' && req.method === 'GET') { getEvents(res, url, auth); return true; }
      return false;
    },
    stop() { if (timer) clearInterval(timer); timer = null; },
  };
}
