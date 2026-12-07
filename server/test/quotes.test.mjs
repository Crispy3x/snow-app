import { test } from 'node:test';
import assert from 'node:assert/strict';
import { createFullServer } from '../app.mjs';
import { loadConfig } from '../server.mjs';
import { loadPortalConfig } from '../portal.mjs';
import { recordHash, sha256Hex, parseSignature } from '../quotes.mjs';

// Quotes signed from a link: publishing, the customer's page, signing with a drawn signature, the hashes, and the app's pull.

const T0 = Date.UTC(2026, 11, 7, 15, 4, 5, 123);
const TOKEN = 'QuoteToken000000000000000000ab';            // 30 letters and digits, like the app's tokens
const PNG_B64 = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP4//8/AAX+Av6n1qSzAAAAAElFTkSuQmCC';
const OPT = 'aaaaaaaa-0000-0000-0000-000000000001';
const REQ = 'cccccccc-0000-0000-0000-000000000003';
const doc = {
  version: 1, company: 'Ridge Plow', number: 'Q-0007', customer: 'Pat Miller', address: '14 Elm Ave, Minneapolis, MN', season: '2026-27',
  issued: 'Dec 7, 2026', validUntil: 'Jan 6, 2027', currency: 'USD', minorUnits: 2, committedMinor: 120000, depositMinor: 30000, depositPercent: 25,
  lines: [
    { id: REQ, title: 'Seasonal plowing', price: '$1,200.00 for the season', notes: '', optional: false, selected: true, committedMinor: 120000 },
    { id: OPT, title: 'Roof rake <b>', price: '$150.00 once', notes: 'After storms over 8 in', optional: true, selected: false, committedMinor: 15000 },
  ],
  rules: ['Storm service is billed when at least 2 in of snow is recorded at the property.'],
  schedule: ['Deposit: $300.00 due at signing', 'Installment 1 of 3: $300.00 due Jan 1, 2027'],
  totals: ['Season total: $1,200.00'], notes: '', consent: 'I agree to sign this agreement electronically.',
};
const DOC_TEXT = JSON.stringify(doc);
const strokes = JSON.stringify([[[10, 10], [200, 300], [400, 200]], [[500, 500], [600, 520], [700, 400]]]);

async function boot() {
  let t = T0;
  const clock = { now: () => t, advance: (ms) => { t += ms; } };
  const pc = { ...loadPortalConfig({}), ownerTokens: ['owner-token'], appTokens: ['fake-app-token'], trustProxy: true };
  const server = createFullServer({ ...loadConfig({}), tokens: ['owner-token'], googleKey: 'k' }, pc, { portal: { now: clock.now, log: () => {}, fetch: async () => ({ ok: true }) } });
  await new Promise((r) => server.listen(0, r));
  const base = `http://127.0.0.1:${server.address().port}`;
  const call = (method, p, body, auth) => fetch(base + p, { method, redirect: 'manual',
    headers: { ...(auth ? { authorization: `Bearer ${auth}` } : {}), 'content-type': 'application/json' }, body: body === undefined ? undefined : JSON.stringify(body) });
  const post = (p, fields) => fetch(base + p, { method: 'POST', redirect: 'manual', body: new URLSearchParams(fields),
    headers: { 'content-type': 'application/x-www-form-urlencoded', 'user-agent': 'TestBrowser/1.0', 'x-forwarded-for': '203.0.113.9' } });
  const register = async () => (await (await call('POST', '/v1/portal/companies', {}, 'fake-app-token')).json()).key;
  const close = () => { server.closeAllConnections(); server.close(); };
  return { base, clock, call, post, register, close, server };
}

test('the record hash matches the app (shared fixture)', () => {
  const png = Buffer.from(PNG_B64, 'base64');
  const dh = sha256Hex('{"lines":[],"number":"Q-0001"}');
  assert.equal(dh, 'a43e962011c947d1c96668fba4dd70c84ea21bbe085a5f31af6acdbe2b5cad38');
  // Order and case of the ids do not matter; the app's QuoteESignTests checks the same value.
  const h = recordHash({ documentHash: dh, selected: ['BBBBBBBB-0000-0000-0000-000000000002', 'aaaaaaaa-0000-0000-0000-000000000001'],
    signerName: 'Pat Miller', signedAt: '2026-12-07T15:04:05.123Z', png });
  assert.equal(h, '840748b40d630cc3b06627eaa0f4bff61cf72805838451780f8b098d980978ec');
});

test('a drawn signature must be a real PNG with strokes, not a dot', () => {
  assert.ok(parseSignature(`data:image/png;base64,${PNG_B64}`, strokes));
  assert.equal(parseSignature(`data:image/jpeg;base64,${PNG_B64}`, strokes), null);
  assert.equal(parseSignature(`data:image/png;base64,${Buffer.from('not a png at all, just some text here that is long enough to pass the size check').toString('base64')}`, strokes), null);
  assert.equal(parseSignature(`data:image/png;base64,${PNG_B64}`, '[[[1,1]]]'), null);               // a dot
  assert.equal(parseSignature(`data:image/png;base64,${PNG_B64}`, '[[[1,1],[2000,3]]]'), null);      // out of the box
  assert.equal(parseSignature(`data:image/png;base64,${PNG_B64}`, 'nonsense'), null);
});

test('publish, show, sign: the server records name, time, IP, browser and both hashes, and the app pulls it once', async (t) => {
  const s = await boot(); t.after(s.close);
  const key = await s.register();
  const other = await s.register();
  assert.equal((await s.call('PUT', '/v1/portal/quotes', { quotes: [{ token: TOKEN, document: DOC_TEXT, validUntil: T0 + 30 * 86_400_000 }] })).status, 401);
  const put = await (await s.call('PUT', '/v1/portal/quotes', { quotes: [{ token: TOKEN, document: DOC_TEXT, validUntil: T0 + 30 * 86_400_000 }, { token: 'short', document: DOC_TEXT }] }, key)).json();
  assert.deepEqual(put.results.map((r) => r.ok), [true, false]);
  assert.equal(put.results[0].documentHash, sha256Hex(DOC_TEXT));
  // Another business cannot overwrite it.
  const steal = await (await s.call('PUT', '/v1/portal/quotes', { quotes: [{ token: TOKEN, document: DOC_TEXT }] }, other)).json();
  assert.equal(steal.results[0].error, 'forbidden');

  const page = await (await fetch(`${s.base}/q/${TOKEN}`)).text();
  assert.ok(page.includes('Quote Q-0007'));
  assert.ok(page.includes('Roof rake &lt;b&gt;'));                      // escaped
  assert.ok(page.includes(`value="${OPT}"`));                           // optional item to tick
  assert.ok(page.includes('Deposit: $300.00 due at signing'));
  assert.ok(page.includes('/assets/sign.js'));
  assert.ok(page.includes(sha256Hex(DOC_TEXT)));
  assert.ok((await (await fetch(`${s.base}/assets/sign.js`)).text()).includes('toDataURL'));
  assert.equal((await fetch(`${s.base}/q/QuoteToken000000000000000000zz`)).status, 404);

  // Missing consent or signature: back to the page with an error, nothing recorded.
  const bad = await s.post(`/q/${TOKEN}/sign`, { name: 'Pat Miller', signature: `data:image/png;base64,${PNG_B64}`, strokes, doc: sha256Hex(DOC_TEXT) });
  assert.equal(bad.status, 303);
  assert.ok(bad.headers.get('location').endsWith('?e=error'));
  // A changed document (the business republished while the customer read it): asked to look again.
  const stale = await s.post(`/q/${TOKEN}/sign`, { name: 'Pat Miller', consent: 'yes', signature: `data:image/png;base64,${PNG_B64}`, strokes, doc: 'f'.repeat(64) });
  assert.ok(stale.headers.get('location').endsWith('?e=changed'));

  const form = new URLSearchParams({ name: 'Pat Miller', consent: 'yes', signature: `data:image/png;base64,${PNG_B64}`, strokes, doc: sha256Hex(DOC_TEXT) });
  form.append('opt', OPT.toUpperCase());
  form.append('opt', 'dddddddd-0000-0000-0000-000000000009');            // not on the quote: ignored
  form.append('opt', REQ);                                               // required, not optional: ignored
  const ok = await fetch(`${s.base}/q/${TOKEN}/sign`, { method: 'POST', redirect: 'manual', body: form,
    headers: { 'content-type': 'application/x-www-form-urlencoded', 'user-agent': 'TestBrowser/1.0', 'x-forwarded-for': '203.0.113.9' } });
  assert.equal(ok.status, 303);
  const signedPage = await (await fetch(`${s.base}/q/${TOKEN}`)).text();
  assert.ok(signedPage.includes('Signed. Thank you!'));
  assert.ok(signedPage.includes('Optional, chosen'));
  assert.ok(signedPage.includes('Season total with the chosen items: $1,350.00'));   // 1,200 plus the roof rake
  // Signing twice changes nothing.
  await s.post(`/q/${TOKEN}/sign`, { name: 'Someone Else', consent: 'yes', signature: `data:image/png;base64,${PNG_B64}`, strokes, doc: sha256Hex(DOC_TEXT) });

  const pulled = await (await s.call('GET', '/v1/portal/quote-events', undefined, key)).json();
  assert.equal(pulled.events.length, 1);
  const e = pulled.events[0];
  assert.equal(e.decision, 'accepted');
  assert.equal(e.signerName, 'Pat Miller');
  assert.equal(e.at, new Date(T0).toISOString());
  assert.equal(e.ip, '203.0.113.9');
  assert.equal(e.userAgent, 'TestBrowser/1.0');
  assert.deepEqual(e.selected, [OPT]);
  assert.equal(e.documentHash, sha256Hex(DOC_TEXT));
  assert.equal(e.recordHash, recordHash({ documentHash: e.documentHash, selected: e.selected, signerName: e.signerName, signedAt: e.at, png: Buffer.from(e.signaturePNG, 'base64') }));
  assert.equal(e.strokes.length, 2);
  assert.equal(e.owner, undefined);
  // The cursor moves on; the other business sees nothing.
  assert.equal((await (await s.call('GET', `/v1/portal/quote-events?after=${pulled.cursor}`, undefined, key)).json()).events.length, 0);
  assert.equal((await (await s.call('GET', '/v1/portal/quote-events', undefined, other)).json()).events.length, 0);
  // A signed quote cannot be replaced or withdrawn.
  const again = await (await s.call('PUT', '/v1/portal/quotes', { quotes: [{ token: TOKEN, document: DOC_TEXT }] }, key)).json();
  assert.equal(again.results[0].error, 'already_answered');
  assert.equal((await (await s.call('DELETE', '/v1/portal/quotes', { tokens: [TOKEN] }, key)).json()).removed, 0);

  // The copy to keep shows the signature and both hashes; the download is an attachment.
  const copy = await fetch(`${s.base}/q/${TOKEN}/copy`);
  const copyText = await copy.text();
  assert.ok(copyText.includes('Signed electronically'));
  assert.ok(copyText.includes(e.recordHash));
  assert.ok(copyText.includes('data:image/png;base64,'));
  const dl = await fetch(`${s.base}/q/${TOKEN}/copy?download=1`);
  assert.match(dl.headers.get('content-disposition'), /attachment; filename="agreement-Q-0007.html"/);
});

test('an expired quote cannot be signed, and a decline is pulled with its reason', async (t) => {
  const s = await boot(); t.after(s.close);
  const key = await s.register();
  const other = 'QuoteToken000000000000000000cd';
  await s.call('PUT', '/v1/portal/quotes', { quotes: [{ token: TOKEN, document: DOC_TEXT, validUntil: T0 + 1000 }, { token: other, document: DOC_TEXT, validUntil: T0 + 86_400_000 }] }, key);
  s.clock.advance(5000);
  assert.ok((await (await fetch(`${s.base}/q/${TOKEN}`)).text()).includes('This quote has expired'));
  await s.post(`/q/${TOKEN}/sign`, { name: 'Pat Miller', consent: 'yes', signature: `data:image/png;base64,${PNG_B64}`, strokes, doc: sha256Hex(DOC_TEXT) });
  await s.post(`/q/${other}/decline`, { reason: 'Found someone closer' });
  const pulled = await (await s.call('GET', '/v1/portal/quote-events', undefined, key)).json();
  assert.equal(pulled.events.length, 1);
  assert.equal(pulled.events[0].decision, 'declined');
  assert.equal(pulled.events[0].reason, 'Found someone closer');
  assert.ok((await (await fetch(`${s.base}/q/${other}`)).text()).includes('Quote declined'));
});
