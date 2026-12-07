// The website tracker sign-in: email address and house number instead of a property code (lookup.mjs, embed.mjs).
import { test } from 'node:test';
import assert from 'node:assert/strict';
import crypto from 'node:crypto';
import { createFullServer } from '../app.mjs';
import { loadConfig } from '../server.mjs';
import { loadPortalConfig } from '../portal.mjs';
import { normalizeEmail, houseNumberOf, lookupHash, cleanReviewUrl, LOOKUP_FAIL } from '../lookup.mjs';

const SALT = '0123456789abcdef0123456789abcdef';
// The same vector as PortalLookupTests.swift: sha256("0123456789abcdef0123456789abcdef|pat.miller@example.com|14").
const VECTOR = 'ab508baedc83fe128f13848a6210cf0da0fc9ee4a8ffa58aad168f5ac2765649';
const T = { pat: 'AbCdEfGhIjKlMnOpQrStUv01', garcia: 'ZyXwVuTsRqPoNmLkJiHgFe99', smith1: 'Third3Third3Third3Third3', smith2: 'Fourth4Fourth4Fourth4Fo' };
const sha = (s) => crypto.createHash('sha256').update(s).digest('hex');
const ids = (email, number) => ({ lookup: sha(`${SALT}|${email}|${number}`) });

const SITES = [
  { token: T.pat, label: '14B Elm Ave', status: 'planned', canRequest: true, stopsAhead: 2, ...ids('pat.miller@example.com', '14') },
  { token: T.garcia, label: '9 Oak St', status: 'planned', canRequest: true, ...ids('jose+snow@example.com', '9') },
  // One client with two properties: the same email, told apart by the house number.
  { token: T.smith1, label: '22 Pine Rd', status: 'notExpected', canRequest: true, ...ids('smith@example.com', '22') },
  { token: T.smith2, label: '5 Birch Ln', status: 'done', canRequest: false, ...ids('smith@example.com', '5') },
];

async function boot(env = {}, over = {}) {
  let t = 1_800_000_000_000;
  const clock = { now: () => t, advance: (ms) => { t += ms; } };
  const logs = [];
  const pc = { ...loadPortalConfig(env), ownerTokens: ['owner-token'], lookupMinMs: 0, ...over };
  const server = createFullServer({ ...loadConfig({}), tokens: ['owner-token'], googleKey: 'k' }, pc, { portal: { now: clock.now, log: (l) => logs.push(l) } });
  await new Promise((r) => server.listen(0, r));
  const base = `http://127.0.0.1:${server.address().port}`;
  const publish = (sites = SITES, extra = {}) => fetch(`${base}/v1/portal/snapshot`, {
    method: 'PUT', headers: { authorization: 'Bearer owner-token', 'content-type': 'application/json' },
    body: JSON.stringify({ company: 'Ridge Plow', storm: { id: 'storm-1', name: 'Nov 18 storm' }, sites, lookupSalt: SALT, ...extra }),
  });
  const lookup = (email, houseNumber) => {
    const form = new URLSearchParams({ email });
    if (houseNumber !== undefined) form.set('houseNumber', houseNumber);
    return fetch(`${base}/embed/tracker`, { method: 'POST', body: form, redirect: 'manual', headers: { 'content-type': 'application/x-www-form-urlencoded' } });
  };
  const close = () => { server.closeAllConnections(); server.close(); };
  return { base, publish, lookup, close, clock, logs, server };
}

test('normalizing and hashing match the app: the known vector, case, spaces, dots and plus tags kept, house numbers', () => {
  assert.equal(lookupHash(SALT, 'pat.miller@example.com', '14').toString('hex'), VECTOR);
  assert.equal(normalizeEmail('  Pat.Miller@Example.COM '), 'pat.miller@example.com');
  assert.equal(normalizeEmail('jose+snow@example.com'), 'jose+snow@example.com');           // plus tags are not stripped
  assert.equal(normalizeEmail('patmiller@example.com'), 'patmiller@example.com');           // dots are not stripped either
  assert.notEqual(normalizeEmail('pat.miller@example.com'), normalizeEmail('patmiller@example.com'));
  for (const bad of ['', '   ', 'pat', '@example.com', 'pat@', 'pat miller@example.com', 'a@' + 'b'.repeat(260), 42, null]) assert.equal(normalizeEmail(bad), '', String(bad));
  assert.equal(houseNumberOf('14B'), '14');
  assert.equal(houseNumberOf(' 14 Elm Ave'), '14');
  assert.equal(houseNumberOf('Elm'), '');
});

test('email and house number find the property, ignoring case and spaces, and redirect to ?code=', async (t) => {
  const s = await boot(); t.after(s.close);
  await s.publish();
  for (const [email, num, token] of [['pat.miller@example.com', '14', T.pat], ['  Pat.Miller@EXAMPLE.com ', '14B', T.pat], ['PAT.MILLER@example.com', ' 14', T.pat],
    ['jose+snow@example.com', '9', T.garcia], ['smith@example.com', '22', T.smith1], ['Smith@Example.com', '5', T.smith2]]) {
    const res = await s.lookup(email, num);
    assert.equal(res.status, 303, `${email} ${num}`);
    assert.equal(res.headers.get('location'), `/embed/tracker?code=${token}`);
    const where = res.headers.get('location').toLowerCase();
    assert.ok(!where.includes('example') && !where.includes('%40') && !where.includes('@'));        // the email never goes into a URL
    assert.match(res.headers.get('content-security-policy'), /frame-ancestors \*/);
  }
  const html = await (await fetch(`${s.base}/embed/tracker?code=${T.pat}`)).text();
  for (const x of ['Ridgeline Ops', 'Service by Ridge Plow', '<h1>14B Elm Ave</h1>', '2 stops before your house.', 'Leave a note for the driver']) assert.ok(html.includes(x), x);
  assert.ok(html.includes(`href="/c/${T.pat}#ask" target="_blank" rel="noopener">Request service`));
  assert.ok(!html.includes('9 Oak St'));
});

test('every failure gets the same page and status: wrong number, wrong or altered email, missing fields, garbage', async (t) => {
  const s = await boot({}, { lookupPerIp: 50 }); t.after(s.close);
  await s.publish();
  const answers = [];
  for (const [email, num] of [['pat.miller@example.com', '15'], ['patmiller@example.com', '14'], ['pat.miller+x@example.com', '14'], ['nobody@example.com', '1'],
    ['', '14'], ['pat.miller@example.com', ''], ['pat.miller@example.com', undefined], ['pat.miller', '14'],
    ['<script>alert(1)</script>', '14'], ['x'.repeat(5000), '9'.repeat(50)], ['smith@example.com', '59']]) {
    const res = await s.lookup(email, num);
    answers.push([res.status, await res.text()]);
  }
  for (const [status, html] of answers) {
    assert.equal(status, 404);
    assert.equal(html, answers[0][1]);
  }
  const page = answers[0][1];
  assert.ok(page.includes('We couldn&#39;t find your service. Check your email and house number.'));
  assert.equal(LOOKUP_FAIL, "We couldn't find your service. Check your email and house number.");
  for (const x of ['14B Elm Ave', T.pat, 'pat.miller', 'miller@', 'nobody@', '<script>alert']) assert.ok(!page.includes(x), x);
  // A body that is too large fails the same way.
  const big = await fetch(`${s.base}/embed/tracker`, { method: 'POST', body: 'email=' + 'a'.repeat(10_000) });
  assert.equal(big.status, 404);
  // The old last-name form no longer signs anyone in, and there is no last-name-only mode.
  assert.equal((await fetch(`${s.base}/embed/tracker`, { method: 'POST', redirect: 'manual', body: new URLSearchParams({ lastName: 'Miller', houseNumber: '14' }) })).status, 404);
  const old = await boot({ PORTAL_LOOKUP: 'lastname' }); t.after(old.close);
  await old.publish();
  const form = await (await fetch(`${old.base}/embed/tracker`)).text();
  assert.ok(form.includes('name="email"') && form.includes('name="houseNumber"') && !form.includes('name="lastName"'));
  assert.equal((await old.lookup('pat.miller@example.com')).status, 404);
});

test('the sign-in form asks for email and house number with the right keyboards and autofill', async (t) => {
  const s = await boot(); t.after(s.close);
  await s.publish();
  const html = await (await fetch(`${s.base}/embed/tracker`)).text();
  assert.ok(html.includes('<form method="post" action="/embed/tracker">'));
  assert.ok(/<input type="email" name="email" required[^>]*autocomplete="email"/.test(html));
  assert.ok(/<input name="houseNumber" required[^>]*inputmode="numeric"/.test(html));
  assert.ok(html.includes('<label>Email') && html.includes('<label>House number'));
  assert.ok(html.includes('Use the email address your service has for you and your house number.'));
  assert.ok(!/last name/i.test(html));
});

test('lookups are rate limited per connection and for the whole server, and the limit lifts after the window', async (t) => {
  const s = await boot({}, { lookupPerIp: 3 }); t.after(s.close);
  await s.publish();
  for (let i = 0; i < 3; i++) assert.equal((await s.lookup('nobody@example.com', String(i))).status, 404);
  const limited = await s.lookup('pat.miller@example.com', '14');                  // even the right answer is refused once over the limit
  assert.equal(limited.status, 429);
  assert.ok((await limited.text()).includes('Too many tries'));
  s.clock.advance(11 * 60_000);
  assert.equal((await s.lookup('pat.miller@example.com', '14')).status, 303);

  const g = await boot({ PORTAL_LOOKUP_GLOBAL: '2', PORTAL_LOOKUP_PER_IP: '50' }); t.after(g.close);
  await g.publish();
  await g.lookup('a@example.com', '1'); await g.lookup('b@example.com', '2');
  assert.equal((await g.lookup('pat.miller@example.com', '14')).status, 429);
});

test('emails and house numbers typed are never stored or logged; only hashes are kept', async (t) => {
  const s = await boot(); t.after(s.close);
  await s.publish();
  await s.lookup('pat.miller@example.com', '14'); await s.lookup('zebrowski@example.com', '77'); await s.lookup('smith@example.com', '5');
  const state = JSON.stringify(s.server.portal._state());
  for (const x of ['pat.miller', 'zebrowski', 'smith@', 'jose+snow', 'example.com', 'lookupName']) assert.ok(!state.toLowerCase().includes(x.toLowerCase()), x);
  assert.ok(state.includes(SITES[0].lookup) && state.includes(SALT));
  for (const l of s.logs) assert.ok(!/pat\.miller|zebrowski|smith|example\.com/i.test(l), l);
});

test('hashes are kept only with a valid salt and in the right shape; a stale page from an earlier publish is not found', async (t) => {
  const s = await boot(); t.after(s.close);
  await s.publish(SITES, { lookupSalt: 'not-a-salt' });
  assert.equal((await s.lookup('pat.miller@example.com', '14')).status, 404);
  await s.publish([{ ...SITES[0], lookup: 'ABC' }, SITES[1]]);
  assert.equal((await s.lookup('pat.miller@example.com', '14')).status, 404);
  assert.equal((await s.lookup('jose+snow@example.com', '9')).status, 303);
  // The next publish leaves Garcia out (client deleted or asked to stop): the old page is no longer found by name.
  await s.publish([SITES[0]]);
  assert.equal((await s.lookup('jose+snow@example.com', '9')).status, 404);
  assert.equal((await s.lookup('pat.miller@example.com', '14')).status, 303);
  assert.equal((await fetch(`${s.base}/embed/tracker?code=${T.garcia}`)).status, 200);            // a season link still works
});

test('the review button shows only with a valid review link, and opens in a new tab', async (t) => {
  const s = await boot(); t.after(s.close);
  const view = async () => (await fetch(`${s.base}/embed/tracker?code=${T.pat}`)).text();
  await s.publish(SITES, { reviewURL: 'https://g.page/r/ridgeplow/review' });
  const html = await view();
  // Through /c/<token>/review, which tells the business the button was tapped and then sends the client on to the review site.
  assert.ok(html.includes(`href="/c/${T.pat}/review" target="_blank" rel="noopener noreferrer">Leave us a review`));
  const hop = await fetch(`${s.base}/c/${T.pat}/review`, { redirect: 'manual' });
  assert.equal(hop.status, 303);
  assert.equal(hop.headers.get('location'), 'https://g.page/r/ridgeplow/review');
  for (const bad of ['http://g.page/r/x', 'https://evil.example.com/g.page', 'javascript:alert(1)', 'https://user:pw@yelp.com/x', 'https://yelp.com/x#y', 'https://g.page.evil.com/x', 42]) {
    await s.publish(SITES, { reviewURL: bad });
    assert.ok(!(await view()).includes('Leave us a review'), String(bad));
  }
  await s.publish(SITES);
  assert.ok(!(await view()).includes('Leave us a review'));
  assert.equal((await fetch(`${s.base}/c/${T.pat}/review`, { redirect: 'manual' })).status, 404);    // no review link: nowhere to go
  assert.equal(cleanReviewUrl('https://www.yelp.com/biz/ridge-plow'), 'https://www.yelp.com/biz/ridge-plow');
  assert.equal(cleanReviewUrl('https://maps.app.goo.gl/abc'), 'https://maps.app.goo.gl/abc');
});

test('the note for the driver works from inside the frame and comes back to the tracker', async (t) => {
  const s = await boot(); t.after(s.close);
  await s.publish();
  const html = await (await fetch(`${s.base}/embed/tracker?code=${T.pat}`)).text();
  assert.ok(html.includes(`<form method="post" action="/c/${T.pat}/thanks"><input type="hidden" name="back" value="embed">`));
  const note = (message) => fetch(`${s.base}/c/${T.pat}/thanks`, { method: 'POST', redirect: 'manual', body: new URLSearchParams({ message, from: 'Ann', back: 'embed' }) });
  let res = await note('Thanks for the early start!');
  assert.equal(res.status, 303);
  assert.equal(res.headers.get('location'), `/embed/tracker?code=${T.pat}&sent=thanks`);
  assert.ok((await (await fetch(s.base + res.headers.get('location'))).text()).includes('Note sent. Thank you! Your driver will see it.'));
  const reqs = await (await fetch(`${s.base}/v1/portal/requests`, { headers: { authorization: 'Bearer owner-token' } })).json();
  assert.equal(reqs.requests[0].kind, 'thanks');
  assert.equal(reqs.requests[0].note, 'From Ann: Thanks for the early start!');
  assert.equal((await note('   ')).headers.get('location'), `/embed/tracker?code=${T.pat}&sent=empty`);
  await note('two'); await note('three');
  assert.equal((await note('four')).headers.get('location'), `/embed/tracker?code=${T.pat}&sent=limit`);
  assert.ok((await (await fetch(`${s.base}/embed/tracker?code=${T.pat}&sent=limit`)).text()).includes('You have sent a few notes already'));
  // The client page's own form still goes back to the client page.
  const own = await fetch(`${s.base}/c/${T.garcia}/thanks`, { method: 'POST', redirect: 'manual', body: new URLSearchParams({ message: 'hi' }) });
  assert.equal(own.headers.get('location'), `/c/${T.garcia}?sent=thanks`);
});
