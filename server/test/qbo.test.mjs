import { test } from 'node:test';
import assert from 'node:assert/strict';
import { createFullServer } from '../app.mjs';
import { loadConfig } from '../server.mjs';
import { loadPortalConfig } from '../portal.mjs';
import { loadQboConfig, customerBody, invoiceBody, paymentBody, managedHash, recordHash, qboName, ITEM_NAME } from '../qbo.mjs';

// QuickBooks Online sync: mapping, OAuth connect, idempotent pushes, conflicts and reconnects, all against a fake Intuit.

const T0 = Date.UTC(2027, 0, 15, 12, 0, 0);
const CUST = '11111111-2222-3333-4444-555555555555';
const INV = 'aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee';
const PAY = '99999999-8888-7777-6666-555555555555';

const customer = (extra = {}) => ({ id: CUST, name: 'Pat Miller', email: 'pat@example.com', phone: '555-111-2222', address: '14 Elm Ave, Minneapolis, MN', taxExempt: false, notes: '', ...extra });
const invoice = (extra = {}) => ({ id: INV, customerId: CUST, number: '1001', date: '2027-01-15', dueDate: '2027-01-29',
  lines: [{ description: 'Plow', amountMinor: 6500, taxable: true }, { description: 'Salt', amountMinor: 2000, taxable: false }],
  discountMinor: 0, taxMinor: 455, totalMinor: 8955, void: false, memo: '', ...extra });
const payment = (extra = {}) => ({ id: PAY, invoiceId: INV, customerId: CUST, date: '2027-01-16', amountMinor: 3000, method: 'Check', reference: '204', ...extra });

test('config is off without keys and never needs them to load', () => {
  const c = loadQboConfig({});
  assert.equal(c.clientId, '');
  assert.equal(c.environment, 'sandbox');
  assert.equal(c.tokenKey, null);
  assert.match(c.apiUrl, /sandbox-quickbooks/);
  const p = loadQboConfig({ QBO_CLIENT_ID: 'a', QBO_CLIENT_SECRET: 'b', QBO_REDIRECT_URI: 'https://x/qbo/callback', QBO_ENVIRONMENT: 'production', NOTICE_KEY: 'k' });
  assert.equal(p.environment, 'production');
  assert.equal(p.apiUrl, 'https://quickbooks.api.intuit.com');
  assert.ok(Buffer.isBuffer(p.tokenKey));
});

test('mapping: customers, invoice lines with US tax codes, discounts, payments linked to the invoice', () => {
  assert.equal(qboName('Smith: Main St\tLot'), 'Smith- Main St Lot');
  const c = customerBody(customer({ taxExempt: true }));
  assert.deepEqual(c, { DisplayName: 'Pat Miller', Taxable: false, PrimaryEmailAddr: { Address: 'pat@example.com' }, PrimaryPhone: { FreeFormNumber: '555-111-2222' },
    BillAddr: { Line1: '14 Elm Ave, Minneapolis, MN' } });
  const b = invoiceBody(invoice({ discountMinor: 500 }), { customerRef: '58', itemRef: '7' });
  assert.equal(b.CustomerRef.value, '58');
  assert.equal(b.DocNumber, '1001');
  assert.equal(b.Line[0].Amount, 65);
  assert.equal(b.Line[0].SalesItemLineDetail.TaxCodeRef.value, 'TAX');
  assert.equal(b.Line[1].SalesItemLineDetail.TaxCodeRef.value, 'NON');
  assert.equal(b.Line[2].DetailType, 'DiscountLineDetail');
  assert.equal(b.Line[2].Amount, 5);
  // No tax on the invoice: every line is NON, so QuickBooks adds none. Outside the US no tax code at all.
  assert.equal(invoiceBody(invoice({ taxMinor: 0 }), { customerRef: '58', itemRef: '7' }).Line[0].SalesItemLineDetail.TaxCodeRef.value, 'NON');
  assert.equal(invoiceBody(invoice(), { customerRef: '58', itemRef: '7', us: false }).Line[0].SalesItemLineDetail.TaxCodeRef, undefined);
  assert.equal(invoiceBody(invoice({ lines: [{ description: '', amountMinor: 1000, taxable: true }] }), { customerRef: '1', itemRef: '7', minorUnits: 0 }).Line[0].Amount, 1000);
  const p = paymentBody(payment(), { customerRef: '58', invoiceRef: '130' });
  assert.deepEqual(p.Line, [{ Amount: 30, LinkedTxn: [{ TxnId: '130', TxnType: 'Invoice' }] }]);
  assert.equal(p.PaymentRefNum, '204');
  // The managed fields: what we send and what QuickBooks answers hash the same; a balance change does not count.
  assert.equal(managedHash('invoice', b), managedHash('invoice', { ...b, Id: '130', SyncToken: '3', Balance: 10, Line: b.Line.map((l) => ({ ...l, Id: '1' })) }));
  assert.notEqual(managedHash('invoice', b), managedHash('invoice', { ...b, TxnDate: '2027-01-16' }));
  assert.equal(managedHash('customer', c), managedHash('customer', { ...c, Balance: 89.55, SyncToken: '9' }));
  assert.equal(recordHash({ b: 1, a: 2 }), recordHash({ a: 2, b: 1 }));
});

// ---- the full server against a fake Intuit
async function boot() {
  let t = T0;
  const clock = { now: () => t, set: (v) => { t = v; } };
  const calls = [];
  const db = { Customer: {}, Invoice: {}, Payment: {}, Item: {}, seq: 100, requestIds: new Map() };
  const flags = { refreshFails: false, accessExpiresIn: 3600 };
  let tokenN = 0;
  const reply = (status, data) => ({ ok: status < 300, status, json: async () => data });
  const fault = (status, code, detail) => reply(status, { Fault: { Error: [{ code, Detail: detail, Message: detail }] } });
  const fakeFetch = async (url, opts = {}) => {
    const u = new URL(url);
    calls.push({ method: opts.method, host: u.host, path: u.pathname, query: Object.fromEntries(u.searchParams), body: opts.body, auth: opts.headers?.authorization });
    if (u.host === 'oauth.fake') {
      const p = new URLSearchParams(opts.body);
      if (!opts.headers.authorization.startsWith('Basic ')) return reply(401, { error: 'invalid_client' });
      if (p.get('grant_type') === 'authorization_code' && p.get('code') !== 'good-code') return reply(400, { error: 'invalid_grant' });
      if (p.get('grant_type') === 'refresh_token' && flags.refreshFails) return reply(400, { error: 'invalid_grant' });
      tokenN += 1;
      return reply(200, { access_token: `at-${tokenN}`, refresh_token: `rt-${tokenN}`, expires_in: flags.accessExpiresIn, x_refresh_token_expires_in: 8_640_000 });
    }
    if (u.host === 'revoke.fake') return reply(200, {});
    if (u.host !== 'qbo.fake') return reply(200, {});
    const m = u.pathname.match(/^\/v3\/company\/(\d+)\/(\w+)(?:\/(\w+))?$/);
    if (!m) return reply(404, {});
    const [, , entity, id] = m;
    const rid = u.searchParams.get('requestid');
    if (rid && db.requestIds.has(rid)) return reply(200, db.requestIds.get(rid));
    const remember = (data) => { if (rid) db.requestIds.set(rid, data); return reply(200, data); };
    if (entity === 'companyinfo') return reply(200, { CompanyInfo: { CompanyName: 'Demo Plowing LLC', Country: 'US' } });
    if (entity === 'query') {
      const sql = u.searchParams.get('query');
      if (sql.includes('from Item')) return reply(200, { QueryResponse: {} });
      if (sql.includes('from Account')) return reply(200, { QueryResponse: { Account: [{ Id: '79', AccountType: 'Income' }] } });
      if (sql.includes('from Customer')) {
        const name = sql.match(/DisplayName = '(.*)'/)[1];
        return reply(200, { QueryResponse: { Customer: Object.values(db.Customer).filter((c) => c.DisplayName === name) } });
      }
      if (sql.includes('from Invoice')) {
        const doc = sql.match(/DocNumber = '(.*)'/)[1];
        return reply(200, { QueryResponse: { Invoice: Object.values(db.Invoice).filter((c) => c.DocNumber === doc) } });
      }
      return reply(200, { QueryResponse: {} });
    }
    const Entity = { customer: 'Customer', invoice: 'Invoice', payment: 'Payment', item: 'Item' }[entity];
    if (!Entity) return reply(404, {});
    if (opts.method === 'GET' && id) return db[Entity][id] ? reply(200, { [Entity]: db[Entity][id] }) : fault(400, '610', 'Object Not Found');
    const body = JSON.parse(opts.body);
    if (u.searchParams.get('operation') === 'void') {
      const cur = db.Invoice[body.Id];
      if (cur.SyncToken !== body.SyncToken) return fault(400, '5010', 'Stale Object Error');
      cur.SyncToken = String(Number(cur.SyncToken) + 1); cur.voided = true; cur.Line = cur.Line.map((l) => ({ ...l, Amount: 0 }));
      return reply(200, { Invoice: cur });
    }
    if (body.Id) {
      const cur = db[Entity][body.Id];
      if (cur.SyncToken !== body.SyncToken) return fault(400, '5010', 'Stale Object Error, You and someone else edited the same object');
      const { sparse, ...rest } = body;
      Object.assign(cur, rest, { SyncToken: String(Number(cur.SyncToken) + 1) });
      return reply(200, { [Entity]: cur });
    }
    if (Entity === 'Customer' && Object.values(db.Customer).some((c) => c.DisplayName === body.DisplayName)) return fault(400, '6240', 'Duplicate Name Exists Error');
    if (Entity === 'Invoice' && body.DocNumber && Object.values(db.Invoice).some((c) => c.DocNumber === body.DocNumber)) return fault(400, '6140', 'Duplicate Document Number Error');
    const obj = { ...body, Id: String(++db.seq), SyncToken: '0' };
    db[Entity][obj.Id] = obj;
    if (Entity === 'Payment') {
      const inv = db.Invoice[body.Line[0].LinkedTxn[0].TxnId];
      inv.SyncToken = String(Number(inv.SyncToken) + 1);          // a payment touches its invoice, like the real thing
      inv.Balance = (inv.Balance ?? 89.55) - body.TotalAmt;
    }
    return remember({ [Entity]: obj });
  };
  const pc = { ...loadPortalConfig({}), ownerTokens: ['owner-token'], appTokens: ['fake-app-token'], publicUrl: 'https://ridge.example',
    qbo: { ...loadQboConfig({ QBO_CLIENT_ID: 'cid', QBO_CLIENT_SECRET: 'csecret', QBO_REDIRECT_URI: 'https://ridge.example/qbo/callback', NOTICE_KEY: 'notice-key' }),
      apiUrl: 'http://qbo.fake', authUrl: 'https://appcenter.fake/connect/oauth2', tokenUrl: 'http://oauth.fake/token', revokeUrl: 'http://revoke.fake/revoke' } };
  const server = createFullServer({ ...loadConfig({}), tokens: ['owner-token'], googleKey: 'k' }, pc, { portal: { now: clock.now, log: () => {}, fetch: fakeFetch, timers: false } });
  await new Promise((r) => server.listen(0, r));
  const base = `http://127.0.0.1:${server.address().port}`;
  const call = async (method, p, body, auth) => {
    const r = await fetch(base + p, { method, redirect: 'manual', headers: { ...(auth ? { authorization: `Bearer ${auth}` } : {}), 'content-type': 'application/json' },
      body: body === undefined ? undefined : JSON.stringify(body) });
    return { status: r.status, json: await r.json().catch(() => null) };
  };
  const register = async () => (await call('POST', '/v1/portal/companies', {}, 'fake-app-token')).json.key;
  const close = () => { server.portal._stripe().stop(); server.closeAllConnections(); server.close(); };
  async function connect(key, code = 'good-code') {
    const { json } = await call('POST', '/v1/qbo/connect', {}, key);
    const authUrl = new URL(json.url);
    assert.equal(authUrl.host, 'appcenter.fake');
    assert.equal(authUrl.searchParams.get('scope'), 'com.intuit.quickbooks.accounting');
    assert.equal(authUrl.searchParams.get('redirect_uri'), 'https://ridge.example/qbo/callback');
    const state = authUrl.searchParams.get('state');
    const page = await (await fetch(`${base}/qbo/callback?code=${code}&state=${state}&realmId=4620816365`)).text();
    return { page, state };
  }
  const push = (key, body) => call('PUT', '/v1/qbo/sync', { currency: 'USD', minorUnits: 2, customers: [], invoices: [], payments: [], force: [], ...body }, key);
  const byKey = (results) => Object.fromEntries(results.map((r) => [r.key, r]));
  return { base, clock, call, register, close, calls, db, flags, connect, push, byKey, server };
}

test('without keys the server says so', async (t) => {
  const pc = { ...loadPortalConfig({}), ownerTokens: ['owner-token'], appTokens: ['fake-app-token'] };
  const server = createFullServer({ ...loadConfig({}), tokens: ['owner-token'], googleKey: 'k' }, pc, { portal: { now: () => T0, log: () => {}, fetch: async () => ({ ok: true }), timers: false } });
  await new Promise((r) => server.listen(0, r));
  t.after(() => { server.portal._stripe().stop(); server.closeAllConnections(); server.close(); });
  const base = `http://127.0.0.1:${server.address().port}`;
  const key = (await (await fetch(`${base}/v1/portal/companies`, { method: 'POST', headers: { authorization: 'Bearer fake-app-token' } })).json()).key;
  const st = await (await fetch(`${base}/v1/qbo/status`, { headers: { authorization: `Bearer ${key}` } })).json();
  assert.equal(st.configured, false);
  assert.equal(st.connected, false);
  assert.equal((await fetch(`${base}/v1/qbo/connect`, { method: 'POST', headers: { authorization: `Bearer ${key}` } })).status, 503);
  assert.equal((await fetch(`${base}/v1/qbo/sync`, { method: 'PUT', headers: { authorization: `Bearer ${key}` }, body: '{}' })).status, 503);
  assert.equal((await fetch(`${base}/v1/qbo/status`)).status, 401);
  assert.equal((await fetch(`${base}/qbo/launch`)).status, 200);
});

test('connect: state checked once, tokens stored encrypted, company name shown; bad and old links refused', async (t) => {
  const s = await boot(); t.after(s.close);
  const key = await s.register();
  const { page, state } = await s.connect(key);
  assert.ok(page.includes('QuickBooks connected'));
  const st = (await s.call('GET', '/v1/qbo/status', undefined, key)).json;
  assert.deepEqual([st.configured, st.connected, st.companyName, st.realmId, st.environment], [true, true, 'Demo Plowing LLC', '4620816365', 'sandbox']);
  const saved = JSON.stringify(s.server.portal._state().qbo);
  assert.equal(saved.includes('rt-1'), false, 'refresh tokens are never stored in the clear');
  assert.equal(saved.includes('at-1'), false);
  const exchange = s.calls.find((c) => c.host === 'oauth.fake');
  assert.equal(exchange.auth, `Basic ${Buffer.from('cid:csecret').toString('base64')}`);
  // The same state again is refused (used once), as is a forged one, and one older than 15 minutes.
  assert.ok((await (await fetch(`${s.base}/qbo/callback?code=good-code&state=${state}&realmId=1`)).text()).includes('Link expired'));
  const other = await s.register();
  const late = new URL((await s.call('POST', '/v1/qbo/connect', {}, other)).json.url).searchParams.get('state');
  s.clock.set(T0 + 16 * 60_000);
  assert.ok((await (await fetch(`${s.base}/qbo/callback?code=good-code&state=${late}&realmId=1`)).text()).includes('Link expired'));
  assert.equal((await s.call('GET', '/v1/qbo/status', undefined, other)).json.connected, false, 'one business never gets another one\'s connection');
  // A crew key may not touch QuickBooks.
  const crew = (await s.call('POST', '/v1/portal/crew-keys', { label: 'crew1' }, key)).json.key;
  assert.equal((await s.call('GET', '/v1/qbo/status', undefined, crew)).status, 403);
});

test('sync: creates once, unchanged records skip QuickBooks, retries never duplicate, payments link to the invoice', async (t) => {
  const s = await boot(); t.after(s.close);
  const key = await s.register();
  await s.connect(key);
  assert.equal((await s.push(key, { customers: [customer()], invoices: [invoice()], payments: [payment()] })).status, 200);
  assert.deepEqual((await s.push(key, {})).json.results, [], 'an empty push does nothing');
  assert.equal(Object.keys(s.db.Customer).length, 1);
  assert.equal(Object.keys(s.db.Invoice).length, 1);
  assert.equal(Object.keys(s.db.Payment).length, 1);
  const item = Object.values(s.db.Item)[0];
  assert.deepEqual([item.Name, item.Type, item.IncomeAccountRef.value], [ITEM_NAME, 'Service', '79']);
  const inv = Object.values(s.db.Invoice)[0];
  assert.equal(inv.DocNumber, '1001');
  assert.equal(inv.Line[0].SalesItemLineDetail.ItemRef.value, item.Id);
  const pay = Object.values(s.db.Payment)[0];
  assert.equal(pay.Line[0].LinkedTxn[0].TxnId, inv.Id);
  const creates = s.calls.filter((c) => c.method === 'POST' && c.host === 'qbo.fake');
  assert.ok(creates.filter((c) => /customer|invoice|payment$/.test(c.path)).every((c) => c.query.requestid), 'every create carries a request id');

  // The same records again: nothing is written.
  const before = s.calls.length;
  const again = s.byKey((await s.push(key, { customers: [customer()], invoices: [invoice()], payments: [payment()] })).json.results);
  assert.deepEqual(Object.values(again).map((r) => r.status), ['unchanged', 'unchanged', 'unchanged']);
  assert.equal(s.calls.length, before, 'unchanged records never reach QuickBooks');

  // A changed invoice is updated in place, even though the payment changed its SyncToken (not a conflict).
  const upd = s.byKey((await s.push(key, { invoices: [invoice({ lines: [{ description: 'Plow', amountMinor: 7000, taxable: true }], totalMinor: 7490 })] })).json.results);
  assert.equal(upd[`invoice/${INV}`].status, 'updated');
  assert.equal(Object.keys(s.db.Invoice).length, 1);
  assert.equal(inv.Line[0].Amount, 70);

  // Void: once in QuickBooks, then unchanged.
  assert.equal(s.byKey((await s.push(key, { invoices: [invoice({ void: true })] })).json.results)[`invoice/${INV}`].status, 'voided');
  assert.equal(inv.voided, true);
  assert.equal(s.byKey((await s.push(key, { invoices: [invoice({ void: true })] })).json.results)[`invoice/${INV}`].status, 'unchanged');
  const other = '12345678-1234-1234-1234-123456789012';
  assert.equal(s.byKey((await s.push(key, { invoices: [invoice({ id: other, void: true })] })).json.results)[`invoice/${other}`].status, 'skipped');
});

test('sync: a client already in QuickBooks is linked, an edit made in QuickBooks is a conflict until forced', async (t) => {
  const s = await boot(); t.after(s.close);
  const key = await s.register();
  await s.connect(key);
  s.db.Customer['7'] = { Id: '7', SyncToken: '4', DisplayName: 'Pat Miller', PrimaryEmailAddr: { Address: 'old@example.com' } };
  const r1 = s.byKey((await s.push(key, { customers: [customer()], invoices: [invoice()] })).json.results);
  assert.equal(r1[`customer/${CUST}`].status, 'linked');
  assert.equal(r1[`customer/${CUST}`].qboId, '7');
  assert.equal(Object.keys(s.db.Customer).length, 1, 'no second Pat Miller');
  assert.equal(r1[`invoice/${INV}`].status, 'created');
  assert.equal(Object.values(s.db.Invoice)[0].CustomerRef.value, '7');

  // The bookkeeper changes the invoice date in QuickBooks; the app changes a line.
  const inv = Object.values(s.db.Invoice)[0];
  inv.TxnDate = '2027-01-20'; inv.SyncToken = String(Number(inv.SyncToken) + 1);
  const changed = invoice({ memo: 'Thanks!' });
  const r2 = s.byKey((await s.push(key, { invoices: [changed] })).json.results);
  assert.equal(r2[`invoice/${INV}`].status, 'conflict');
  assert.equal(inv.TxnDate, '2027-01-20', 'QuickBooks\' change is not overwritten');
  const r3 = s.byKey((await s.push(key, { invoices: [changed], force: [`invoice/${INV}`] })).json.results);
  assert.equal(r3[`invoice/${INV}`].status, 'updated');
  assert.equal(inv.TxnDate, '2027-01-15');

  // An invoice number already in QuickBooks: conflict, force links it.
  s.db.Invoice['900'] = { Id: '900', SyncToken: '2', DocNumber: '2002', CustomerRef: { value: '7' }, TxnDate: '2027-01-01', Line: [] };
  const id2 = 'bbbbbbbb-bbbb-cccc-dddd-eeeeeeeeeeee';
  const r4 = s.byKey((await s.push(key, { invoices: [invoice({ id: id2, number: '2002' })] })).json.results);
  assert.equal(r4[`invoice/${id2}`].status, 'conflict');
  assert.equal(r4[`invoice/${id2}`].qboId, '900');
  const r5 = s.byKey((await s.push(key, { invoices: [invoice({ id: id2, number: '2002' })], force: [`invoice/${id2}`] })).json.results);
  assert.equal(r5[`invoice/${id2}`].status, 'updated');
  assert.equal(s.db.Invoice['900'].Line.length, 2);

  // Errors are per record: a payment whose invoice never went is refused, the rest goes on.
  const lost = '77777777-8888-7777-6666-555555555555';
  const r6 = s.byKey((await s.push(key, { payments: [payment({ id: lost, invoiceId: '00000000-0000-0000-0000-000000000000' }), payment()] })).json.results);
  assert.equal(r6[`payment/${lost}`].status, 'error');
  assert.equal(r6[`payment/${lost}`].message, 'Its invoice is not in QuickBooks yet');
  assert.equal(r6[`payment/${PAY}`].status, 'created');
});

test('tokens refresh when old; an ended grant asks to connect again; disconnect revokes', async (t) => {
  const s = await boot(); t.after(s.close);
  const key = await s.register();
  s.flags.accessExpiresIn = 600;
  await s.connect(key);
  s.clock.set(T0 + 20 * 60_000);
  assert.equal((await s.push(key, { customers: [customer()] })).status, 200);
  assert.ok(s.calls.some((c) => c.host === 'oauth.fake' && new URLSearchParams(c.body).get('grant_type') === 'refresh_token' && new URLSearchParams(c.body).get('refresh_token') === 'rt-1'));
  assert.ok(s.calls.filter((c) => c.host === 'qbo.fake').at(-1).auth === 'Bearer at-2');
  s.clock.set(T0 + 60 * 60_000);
  s.flags.refreshFails = true;
  const r = (await s.push(key, { customers: [customer({ name: 'Pat M.' })], invoices: [invoice()] })).json.results;
  assert.ok(r.every((x) => x.status === 'error' && /Connect again/.test(x.message)));
  assert.equal((await s.call('GET', '/v1/qbo/status', undefined, key)).json.connected, false);
  assert.equal((await s.push(key, {})).status, 409);
  s.flags.refreshFails = false;
  await s.connect(key);
  const d = await s.call('POST', '/v1/qbo/disconnect', {}, key);
  assert.equal(d.json.disconnected, true);
  assert.ok(s.calls.some((c) => c.host === 'revoke.fake'));
  assert.equal((await s.call('GET', '/v1/qbo/status', undefined, key)).json.connected, false);
  // Bad input is refused whole.
  await s.connect(key);
  assert.equal((await s.call('PUT', '/v1/qbo/sync', { customers: 'x' }, key)).status, 400);
  assert.equal((await s.push(key, { customers: Array.from({ length: 101 }, () => customer()) })).status, 400);
  // Deleting the business forgets the connection.
  await s.call('DELETE', '/v1/portal/companies/me', undefined, key);
  assert.equal(s.server.portal._state().qbo.conns[Object.keys(s.server.portal._state().companies)[0]], undefined);
});
