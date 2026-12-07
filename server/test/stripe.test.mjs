import { test } from 'node:test';
import assert from 'node:assert/strict';
import { createFullServer } from '../app.mjs';
import { loadConfig } from '../server.mjs';
import { loadPortalConfig, cleanBillPayUrl } from '../portal.mjs';
import { verifyStripeSignature, signStripePayload, allowedFeeMillipercent, cardFee, retryAt, RETRY_DAYS, formEncode, loadStripeConfig } from '../stripe.mjs';

// Stripe Connect: webhook signatures, events handled once, card-fee rules, the retry schedule and automatic charges, all against a fake Stripe.

const T0 = Date.UTC(2026, 11, 7, 12, 0, 0);
const DAY = 86_400_000;
const SECRET = 'whsec_test_secret';
const TOKEN = 'PayToken0000000000000001';
const REF = '11111111-2222-3333-4444-555555555555';

test('webhook signatures: valid, wrong secret, changed body, stale, several v1 values', () => {
  const body = '{"id":"evt_1"}';
  const t = Math.floor(T0 / 1000);
  const header = signStripePayload(body, SECRET, t);
  assert.ok(verifyStripeSignature(body, header, SECRET, T0));
  assert.ok(verifyStripeSignature(Buffer.from(body), header, SECRET, T0 + 299_000));
  assert.equal(verifyStripeSignature(body, header, 'whsec_other', T0), false);
  assert.equal(verifyStripeSignature(body + ' ', header, SECRET, T0), false);
  assert.equal(verifyStripeSignature(body, header, SECRET, T0 + 301_000), false);       // replayed too late
  assert.equal(verifyStripeSignature(body, '', SECRET, T0), false);
  assert.equal(verifyStripeSignature(body, `t=${t}`, SECRET, T0), false);
  assert.equal(verifyStripeSignature(body, header, '', T0), false);
  // During a secret roll Stripe sends two v1 values; either may match.
  const good = header.split('v1=')[1];
  assert.ok(verifyStripeSignature(body, `t=${t},v1=${'0'.repeat(64)},v1=${good}`, SECRET, T0));
});

test('card fee: 3% cap, banned and capped states, debit never, rounding', () => {
  assert.equal(allowedFeeMillipercent(2900, 'MN'), 2900);
  assert.equal(allowedFeeMillipercent(4000, 'MN'), 3000);
  assert.equal(allowedFeeMillipercent(2900, 'CT'), 0);
  assert.equal(allowedFeeMillipercent(2900, 'MA'), 0);
  assert.equal(allowedFeeMillipercent(2900, 'ME'), 0);
  assert.equal(allowedFeeMillipercent(2900, 'CO'), 2000);
  assert.equal(allowedFeeMillipercent(2900, ''), 0);                  // no state known: no fee
  assert.equal(allowedFeeMillipercent(-5, 'MN'), 0);
  assert.equal(cardFee(10000, 3000), 300);
  assert.equal(cardFee(12345, 2900), 358);                           // 357.9 rounds up
  assert.equal(cardFee(10050, 2500), 251);                           // 251.25
  assert.equal(cardFee(10000, 0), 0);
});

test('retry schedule: due day, then 3 and 7 days later, then stop', () => {
  assert.deepEqual(RETRY_DAYS, [0, 3, 7]);
  const due = Date.UTC(2027, 0, 1);
  assert.equal(retryAt('2027-01-01', 0), due);
  assert.equal(retryAt('2027-01-01', 1), due + 3 * DAY);
  assert.equal(retryAt('2027-01-01', 2), due + 7 * DAY);
  assert.equal(retryAt('2027-01-01', 3), null);
  assert.equal(retryAt('Jan 1', 0), null);
});

test('form encoding nests like Stripe expects; config never needs secrets to load', () => {
  assert.equal(decodeURIComponent(formEncode({ a: 1, b: { c: 'x y' }, l: [{ q: 1 }], t: true, n: null })), 'a=1&b[c]=x y&l[0][q]=1&t=true');
  const c = loadStripeConfig({});
  assert.equal(c.secretKey, '');
  assert.equal(c.applicationFeePercent, 0);
  assert.equal(loadStripeConfig({ STRIPE_APPLICATION_FEE_PERCENT: '1.5' }).applicationFeePercent, 1.5);
});

test('bills may point at this server\'s own pay page, nothing else relative', () => {
  assert.equal(cleanBillPayUrl(`/p/${TOKEN}`), `/p/${TOKEN}`);
  assert.equal(cleanBillPayUrl('/p/short'), '');
  assert.equal(cleanBillPayUrl('//evil.example/p/xxxxxxxxxxxxxxxxxxxxxxxx'), '');
  assert.equal(cleanBillPayUrl('https://buy.stripe.com/abc'), 'https://buy.stripe.com/abc');
});

// ---- the full server against a fake Stripe
async function boot({ funding = 'credit', declineAutocharge = false } = {}) {
  let t = T0;
  const clock = { now: () => t, set: (v) => { t = v; } };
  const calls = [];
  const emails = [];
  let n = 0;
  const reply = (status, data) => ({ ok: status < 300, status, json: async () => data });
  const fakeFetch = async (url, opts = {}) => {
    const u = new URL(url);
    if (u.host === 'api.resend.com' || url.includes('resend')) { emails.push(JSON.parse(opts.body)); return reply(200, { id: 'em' }); }
    if (u.host !== 'fake.stripe') return reply(200, {});
    const body = Object.fromEntries(new URLSearchParams(opts.body || ''));
    calls.push({ method: opts.method, path: u.pathname, body, account: opts.headers['stripe-account'] || null, key: opts.headers['idempotency-key'] || null, auth: opts.headers.authorization });
    const p = u.pathname;
    if (p === '/v1/accounts' && opts.method === 'POST') return reply(200, { id: 'acct_123' });
    if (p === '/v1/accounts/acct_123') return reply(200, { id: 'acct_123', charges_enabled: true, details_submitted: true });
    if (p === '/v1/account_links') return reply(200, { url: 'https://connect.stripe.com/setup/s/abc' });
    if (p === '/v1/checkout/sessions') return reply(200, { id: `cs_${++n}`, url: `https://checkout.stripe.com/c/pay/cs_${n}` });
    if (p === '/v1/customers' && opts.method === 'POST') return reply(200, { id: 'cus_1' });
    if (p === '/v1/customers/cus_1' && opts.method === 'GET') return reply(200, { id: 'cus_1', email: 'pat@example.com' });
    if (p === '/v1/customers/cus_1') return reply(200, { id: 'cus_1' });
    if (p.startsWith('/v1/payment_intents/') ) return reply(200, { id: p.split('/').pop(), latest_charge: { payment_method_details: { card: { funding } } } });
    if (p === '/v1/payment_intents') {
      if (declineAutocharge) return reply(402, { error: { code: 'card_declined', decline_code: 'insufficient_funds', message: 'Your card has insufficient funds.' } });
      return reply(200, { id: `pi_auto_${++n}`, status: 'succeeded' });
    }
    if (p === '/v1/refunds') return reply(200, { id: 're_1' });
    if (p.startsWith('/v1/setup_intents/')) return reply(200, { id: 'seti_1', payment_method: { id: 'pm_1', card: { brand: 'visa', last4: '4242', funding } } });
    return reply(404, { error: { message: 'unknown' } });
  };
  const pc = { ...loadPortalConfig({}), ownerTokens: ['owner-token'], appTokens: ['fake-app-token'], resendKey: 're_test', fromEmail: 'Ridge <bills@example.com>',
    publicUrl: 'https://ridge.example', stripe: { secretKey: 'sk_test_x', webhookSecret: SECRET, connectClientId: '', apiUrl: 'http://fake.stripe', applicationFeePercent: 0, autoCharge: true } };
  const server = createFullServer({ ...loadConfig({}), tokens: ['owner-token'], googleKey: 'k' }, pc, { portal: { now: clock.now, log: () => {}, fetch: fakeFetch } });
  await new Promise((r) => server.listen(0, r));
  const base = `http://127.0.0.1:${server.address().port}`;
  const call = (method, p, body, auth) => fetch(base + p, { method, redirect: 'manual',
    headers: { ...(auth ? { authorization: `Bearer ${auth}` } : {}), 'content-type': 'application/json' }, body: body === undefined ? undefined : JSON.stringify(body) });
  const hook = (evt, { secret = SECRET, at = clock.now() } = {}) => {
    const raw = JSON.stringify(evt);
    return fetch(`${base}/v1/stripe/webhook`, { method: 'POST', body: raw, headers: { 'content-type': 'application/json', 'stripe-signature': signStripePayload(raw, secret, Math.floor(at / 1000)) } });
  };
  const register = async () => (await (await call('POST', '/v1/portal/companies', {}, 'fake-app-token')).json()).key;
  const close = () => { server.portal._stripe().stop(); server.closeAllConnections(); server.close(); };
  const stripe = () => server.portal._stripe();
  return { base, clock, call, hook, register, close, calls, emails, stripe };
}

const invoice = (extra = {}) => ({ token: TOKEN, number: 'INV-0042', label: 'Storm Dec 5, 14 Elm Ave', amountMinor: 10000, currency: 'USD', due: 'Dec 21, 2026',
  dueDate: '2026-12-21', feeMillipercent: 3000, state: 'MN', customerRef: REF, autopay: false, offerSavedCard: true, ...extra });

async function connected(s) {
  const key = await s.register();
  const link = await (await s.call('POST', '/v1/stripe/connect/link', undefined, key)).json();
  assert.equal(link.url, 'https://connect.stripe.com/setup/s/abc');
  const status = await (await s.call('GET', '/v1/stripe/connect/status', undefined, key)).json();
  assert.equal(status.connected, true);
  assert.equal(status.chargesEnabled, true);
  assert.equal(status.applicationFeePercent, 0);
  return key;
}

test('without keys the server says so and the webhook is closed', async (t) => {
  let tt = T0;
  const pc = { ...loadPortalConfig({}), ownerTokens: ['owner-token'], appTokens: ['fake-app-token'] };
  const server = createFullServer({ ...loadConfig({}), tokens: ['owner-token'], googleKey: 'k' }, pc, { portal: { now: () => tt, log: () => {}, fetch: async () => ({ ok: true }) } });
  await new Promise((r) => server.listen(0, r));
  t.after(() => { server.portal._stripe().stop(); server.closeAllConnections(); server.close(); });
  const base = `http://127.0.0.1:${server.address().port}`;
  const key = (await (await fetch(`${base}/v1/portal/companies`, { method: 'POST', headers: { authorization: 'Bearer fake-app-token' } })).json()).key;
  const st = await (await fetch(`${base}/v1/stripe/connect/status`, { headers: { authorization: `Bearer ${key}` } })).json();
  assert.equal(st.configured, false);
  assert.equal((await fetch(`${base}/v1/stripe/connect/link`, { method: 'POST', headers: { authorization: `Bearer ${key}` } })).status, 503);
  assert.equal((await fetch(`${base}/v1/stripe/webhook`, { method: 'POST', body: '{}' })).status, 503);
  assert.equal((await fetch(`${base}/v1/stripe/connect/status`)).status, 401);
});

test('pay page, Checkout with the fee as its own line, webhook recorded once, debit card gets the fee back', async (t) => {
  const s = await boot({ funding: 'debit' }); t.after(s.close);
  const key = await connected(s);
  const put = await (await s.call('PUT', '/v1/stripe/invoices', { invoices: [invoice(), { token: 'bad' }, invoice({ token: 'PayToken0000000000000002', state: 'CT' })] }, key)).json();
  assert.deepEqual(put, { stored: 2, removed: 0, ignored: 1 });

  const page = await (await fetch(`${s.base}/p/${TOKEN}`)).text();
  assert.ok(page.includes('Card processing fee (3%)'));
  assert.ok(page.includes('$103.00'));
  assert.ok(page.includes('Save a card for automatic payments'));
  const ct = await (await fetch(`${s.base}/p/PayToken0000000000000002`)).text();
  assert.equal(ct.includes('Card processing fee'), false);         // Connecticut: no surcharge
  assert.equal((await fetch(`${s.base}/p/PayToken0000000000000099`)).status, 404);

  const go = await fetch(`${s.base}/p/${TOKEN}/checkout`, { method: 'POST', redirect: 'manual' });
  assert.equal(go.status, 303);
  assert.match(go.headers.get('location'), /^https:\/\/checkout\.stripe\.com\//);
  const cs = s.calls.find((c) => c.path === '/v1/checkout/sessions');
  assert.equal(cs.account, 'acct_123');                             // a direct charge on the business's own account
  assert.equal(cs.body['line_items[0][price_data][unit_amount]'], '10000');
  assert.equal(cs.body['line_items[1][price_data][unit_amount]'], '300');
  assert.equal(cs.body['line_items[1][price_data][product_data][name]'], 'Card processing fee (3%)');
  assert.equal(cs.body['payment_intent_data[application_fee_amount]'], undefined);   // none by default
  assert.equal(s.calls.every((c) => c.auth === 'Bearer sk_test_x'), true);

  const evt = { id: 'evt_pay_1', type: 'checkout.session.completed', account: 'acct_123',
    data: { object: { mode: 'payment', payment_status: 'paid', payment_intent: 'pi_1', amount_total: 10300, metadata: { ridgeline_token: TOKEN, ridgeline_amount: '10000', ridgeline_fee: '300' } } } };
  assert.equal((await s.hook(evt, { secret: 'whsec_wrong' })).status, 400);
  assert.equal((await s.hook(evt, { at: T0 - 10 * 60_000 })).status, 400);           // stale signature
  assert.equal((await s.hook(evt)).status, 200);
  const dup = await (await s.hook(evt)).json();                                      // Stripe retries
  assert.equal(dup.duplicate, true);
  // The same payment under a new event id is still recorded once.
  await s.hook({ ...evt, id: 'evt_pay_2' });
  const refunds = s.calls.filter((c) => c.path === '/v1/refunds');
  assert.equal(refunds.length, 1);
  assert.equal(refunds[0].body.amount, '300');
  assert.equal(refunds[0].key, 'feerefund-pi_1');

  const ev = await (await s.call('GET', '/v1/stripe/events', undefined, key)).json();
  assert.deepEqual(ev.events.map((e) => e.kind), ['fee_refunded', 'paid']);
  const paid = ev.events[1];
  assert.equal(paid.amountMinor, 10000);
  assert.equal(paid.feeMinor, 0);
  assert.equal(paid.paymentIntent, 'pi_1');
  assert.equal(paid.owner, undefined);
  assert.equal((await (await s.call('GET', `/v1/stripe/events?after=${ev.cursor}`, undefined, key)).json()).events.length, 0);
  assert.ok((await (await fetch(`${s.base}/p/${TOKEN}`)).text()).includes('Thank you!'));

  // Another business never sees these events, and an unknown account is ignored.
  const other = await s.register();
  assert.equal((await (await s.call('GET', '/v1/stripe/events', undefined, other)).json()).events.length, 0);
  assert.equal((await s.hook({ ...evt, id: 'evt_x', account: 'acct_unknown', data: { object: { ...evt.data.object, payment_intent: 'pi_9' } } })).status, 200);
  assert.equal((await (await s.call('GET', '/v1/stripe/events', undefined, key)).json()).events.length, 2);
});

test('a credit card keeps the fee; the app can withdraw a paid invoice', async (t) => {
  const s = await boot({ funding: 'credit' }); t.after(s.close);
  const key = await connected(s);
  await s.call('PUT', '/v1/stripe/invoices', { invoices: [invoice()] }, key);
  await s.hook({ id: 'evt_c1', type: 'checkout.session.completed', account: 'acct_123',
    data: { object: { mode: 'payment', payment_status: 'paid', payment_intent: 'pi_c', amount_total: 10300, metadata: { ridgeline_token: TOKEN, ridgeline_amount: '10000', ridgeline_fee: '300' } } } });
  assert.equal(s.calls.filter((c) => c.path === '/v1/refunds').length, 0);
  const ev = await (await s.call('GET', '/v1/stripe/events', undefined, key)).json();
  assert.equal(ev.events[0].feeMinor, 300);
  const del = await (await s.call('PUT', '/v1/stripe/invoices', { invoices: [{ token: TOKEN, status: 'paid' }] }, key)).json();
  assert.equal(del.removed, 1);
  assert.equal((await fetch(`${s.base}/p/${TOKEN}`)).status, 404);
});

test('save a card, then automatic charges on the due day; declines retry on day 3 and 7 with an email, then stop', async (t) => {
  const s = await boot({ funding: 'credit', declineAutocharge: true }); t.after(s.close);
  const key = await connected(s);
  await s.call('PUT', '/v1/stripe/invoices', { invoices: [invoice({ autopay: true })] }, key);
  const save = await fetch(`${s.base}/p/${TOKEN}/save-card`, { method: 'POST', redirect: 'manual' });
  assert.equal(save.status, 303);
  const setup = s.calls.filter((c) => c.path === '/v1/checkout/sessions').pop();
  assert.equal(setup.body.mode, 'setup');
  assert.equal(setup.body.customer, 'cus_1');
  await s.hook({ id: 'evt_s1', type: 'checkout.session.completed', account: 'acct_123',
    data: { object: { mode: 'setup', setup_intent: 'seti_1', customer: 'cus_1', metadata: { ridgeline_customer: REF } } } });
  const saved = (await (await s.call('GET', '/v1/stripe/events', undefined, key)).json()).events.find((e) => e.kind === 'card_saved');
  assert.equal(saved.card, 'Visa ending 4242');
  assert.equal(saved.customerRef, REF);

  // Not due yet: nothing tried.
  assert.equal(await s.stripe().runAutoCharge(), 0);
  const due = Date.UTC(2026, 11, 21, 9);
  s.clock.set(due);
  assert.equal(await s.stripe().runAutoCharge(), 1);
  assert.equal(await s.stripe().runAutoCharge(), 0);                 // not twice in a day
  const pi = s.calls.filter((c) => c.path === '/v1/payment_intents');
  assert.equal(pi[0].body.amount, '10300');                          // credit card on file: the fee applies
  assert.equal(pi[0].body.off_session, 'true');
  assert.equal(pi[0].key, `autocharge-${TOKEN}-10000-0`);
  s.clock.set(due + 2 * DAY); assert.equal(await s.stripe().runAutoCharge(), 0);
  s.clock.set(due + 3 * DAY); assert.equal(await s.stripe().runAutoCharge(), 1);
  s.clock.set(due + 7 * DAY); assert.equal(await s.stripe().runAutoCharge(), 1);
  s.clock.set(due + 30 * DAY); assert.equal(await s.stripe().runAutoCharge(), 0);
  const failed = (await (await s.call('GET', '/v1/stripe/events', undefined, key)).json()).events.filter((e) => e.kind === 'failed');
  assert.deepEqual(failed.map((e) => e.attempt), [1, 2, 3]);
  assert.equal(failed[0].message, 'insufficient_funds');
  assert.equal(failed[0].nextRetryAt, new Date(Date.UTC(2026, 11, 24)).toISOString());
  assert.equal(failed[2].nextRetryAt, null);
  assert.equal(s.emails.length, 3);
  assert.deepEqual(s.emails[0].to, ['pat@example.com']);
  assert.ok(s.emails[0].text.includes(`https://ridge.example/p/${TOKEN}`));
  assert.ok(s.emails[2].text.includes('will not try again'));
});

test('a successful automatic charge is recorded once, even when its webhook arrives too', async (t) => {
  const s = await boot({ funding: 'debit' }); t.after(s.close);
  const key = await connected(s);
  await s.call('PUT', '/v1/stripe/invoices', { invoices: [invoice({ autopay: true })] }, key);
  await s.hook({ id: 'evt_s1', type: 'checkout.session.completed', account: 'acct_123',
    data: { object: { mode: 'setup', setup_intent: 'seti_1', customer: 'cus_1', metadata: { ridgeline_customer: REF } } } });
  s.clock.set(Date.UTC(2026, 11, 21, 9));
  assert.equal(await s.stripe().runAutoCharge(), 1);
  const pi = s.calls.filter((c) => c.path === '/v1/payment_intents')[0];
  assert.equal(pi.body.amount, '10000');                             // debit card on file: no fee
  const piId = (await (await s.call('GET', '/v1/stripe/events', undefined, key)).json()).events.find((e) => e.kind === 'paid').paymentIntent;
  await s.hook({ id: 'evt_pi', type: 'payment_intent.succeeded', account: 'acct_123',
    data: { object: { id: piId, amount: 10000, metadata: { ridgeline_autocharge: '1', ridgeline_token: TOKEN, ridgeline_amount: '10000', ridgeline_fee: '0' } } } });
  const paid = (await (await s.call('GET', '/v1/stripe/events', undefined, key)).json()).events.filter((e) => e.kind === 'paid');
  assert.equal(paid.length, 1);
  s.clock.set(Date.UTC(2026, 11, 25, 9));
  assert.equal(await s.stripe().runAutoCharge(), 0);                 // paid: never charged again
});
