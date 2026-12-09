import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import crypto from 'node:crypto';
import { createFullServer } from '../app.mjs';
import { loadConfig } from '../server.mjs';
import { loadPortalConfig } from '../portal.mjs';
import { lookupHash } from '../lookup.mjs';

// One hosted server for many businesses: each registers with the app token built into the app and gets its own private
// publish key. A key reaches only that business's pages. Owner tokens (API_TOKENS) keep full access for self-hosters.

const A1 = 'AaAaAaAaAaAaAaAaAaAaAa01';
const A2 = 'AaAaAaAaAaAaAaAaAaAaAa02';
const B1 = 'BbBbBbBbBbBbBbBbBbBbBb01';
const O1 = 'OoOoOoOoOoOoOoOoOoOoOo01';
const T0 = Date.UTC(2027, 0, 15, 13, 45);

async function boot(extra = {}, env = {}) {
  let t = T0;
  const clock = { now: () => t, advance: (ms) => { t += ms; } };
  const sent = [];
  const fakeFetch = async (url, init) => { sent.push(JSON.parse(init.body)); return { ok: true }; };
  const pc = { ...loadPortalConfig(env), ownerTokens: ['owner-token'], appTokens: ['fake-app-token'], resendKey: 'fake-resend', fromEmail: 'crew@example.com', ...extra };
  const server = createFullServer({ ...loadConfig({}), tokens: ['owner-token'], googleKey: 'k' }, pc, { portal: { now: clock.now, log: () => {}, fetch: fakeFetch } });
  await new Promise((r) => server.listen(0, r));
  const base = `http://127.0.0.1:${server.address().port}`;
  const call = (method, p, body, auth) => fetch(base + p, {
    method, headers: { ...(auth ? { authorization: `Bearer ${auth}` } : {}), 'content-type': 'application/json' }, body: body === undefined ? undefined : JSON.stringify(body) });
  const register = async (auth = 'fake-app-token') => { const r = await call('POST', '/v1/portal/companies', {}, auth); return { status: r.status, body: await r.json() }; };
  const snapshot = (key, sites, company = 'Plow Co', extraBody = {}) => call('PUT', '/v1/portal/snapshot', {
    company, storm: { id: 'route-2027-01-15', name: "Today's route", expected: '', kind: 'route' },
    sites: sites.map((token) => ({ token, label: `${token.slice(0, 2)} Elm Ave`, status: 'planned', canRequest: true, siteLocation: { latitude: 44.978, longitude: -93.265 } })),
    ...extraBody }, key);
  const live = async (token) => (await fetch(`${base}/c/${token}/live.json`)).json();
  const close = () => { server.closeAllConnections(); server.close(); };
  return { base, clock, call, register, snapshot, live, close, server, sent };
}

test('registration: only the app token (or an owner token) may register, the key is returned once and only its hash is kept', async (t) => {
  const s = await boot(); t.after(s.close);
  assert.equal((await s.register('wrong')).status, 401);
  assert.equal((await s.call('POST', '/v1/portal/companies', {})).status, 401);
  const a = await s.register();
  assert.equal(a.status, 201);
  assert.match(a.body.companyId, /^[0-9a-f]{24}$/);
  assert.match(a.body.key, /^[A-Za-z0-9_-]{43}$/);                           // 32 random bytes, base64url
  assert.equal(Buffer.from(a.body.key, 'base64url').length, 32);
  const stored = s.server.portal._state().companies[a.body.companyId];
  assert.equal(stored.keyHash, crypto.createHash('sha256').update(a.body.key).digest('hex'));
  assert.ok(!JSON.stringify(s.server.portal._state()).includes(a.body.key));   // never the key itself
  const b = await s.register('owner-token');
  assert.equal(b.status, 201);
  assert.notEqual(b.body.companyId, a.body.companyId);
  assert.notEqual(b.body.key, a.body.key);
  // The app token itself reaches nothing else.
  assert.equal((await s.snapshot('fake-app-token', [A1])).status, 401);
  assert.equal((await s.call('GET', '/v1/portal/requests', undefined, 'fake-app-token')).status, 401);
  assert.equal((await s.call('POST', '/v1/send/email', { messages: [] }, 'fake-app-token')).status, 401);
});

test('registration is rate limited per connection and for the whole server, and capped', async (t) => {
  const s = await boot({ registerPerIpPerHour: 2, registerPerHour: 100 }); t.after(s.close);
  assert.equal((await s.register()).status, 201);
  assert.equal((await s.register()).status, 201);
  assert.equal((await s.register()).status, 429);
  s.clock.advance(61 * 60_000);
  assert.equal((await s.register()).status, 201);                            // an hour later it works again
  const g = await boot({ registerPerIpPerHour: 100, registerPerHour: 1 }); t.after(g.close);
  assert.equal((await g.register()).status, 201);
  assert.equal((await g.register()).status, 429);
  const c = await boot({ maxCompanies: 1 }); t.after(c.close);
  assert.equal((await c.register()).status, 201);
  assert.equal((await c.register()).status, 503);
});

test('a business key claims new pages, replaces only its own, and gets 403 for pages another business or an owner token published', async (t) => {
  const s = await boot(); t.after(s.close);
  const a = (await s.register()).body; const b = (await s.register()).body;
  assert.equal((await s.snapshot(a.key, [A1, A2], 'Alpha Plow')).status, 200);
  assert.equal((await s.snapshot('owner-token', [O1], 'Owner Plow')).status, 200);
  assert.equal(s.server.portal._state().snapshots[A1].owner, a.companyId);
  assert.equal(s.server.portal._state().snapshots[O1].owner, undefined);       // owner-token pages have no business
  // B tries to overwrite A's page, alone or hidden among new ones: refused, and nothing at all is stored.
  const hijack = await s.snapshot(b.key, [B1, A1], 'Bad Plow');
  assert.equal(hijack.status, 403);
  assert.deepEqual(await hijack.json(), { error: 'Forbidden' });
  assert.equal(s.server.portal._state().snapshots[B1], undefined);
  assert.equal(s.server.portal._state().snapshots[A1].company, 'Alpha Plow');
  assert.equal((await s.snapshot(b.key, [O1])).status, 403);                   // owner-token pages stay owner-token-only
  assert.equal((await s.snapshot(b.key, [B1], 'Beta Plow')).status, 200);
  // A may republish its own pages; owner tokens may write any page and keep its business.
  assert.equal((await s.snapshot(a.key, [A1], 'Alpha Plow 2')).status, 200);
  assert.equal((await s.snapshot('owner-token', [A2], 'Fixed by owner')).status, 200);
  assert.equal(s.server.portal._state().snapshots[A2].owner, a.companyId);
  assert.equal((await s.snapshot(a.key, [A2])).status, 200);
  // A wrong or made-up key is a plain 401.
  assert.equal((await s.snapshot(crypto.randomBytes(32).toString('base64url'), [A1])).status, 401);
});

test('a business has a page limit of its own', async (t) => {
  const s = await boot({ maxSitesPerCompany: 2 }); t.after(s.close);
  const a = (await s.register()).body;
  assert.equal((await s.snapshot(a.key, [A1, A2])).status, 200);
  assert.equal((await s.snapshot(a.key, [A1, A2])).status, 200);                // republishing the same pages is fine
  assert.equal((await s.snapshot(a.key, [B1])).status, 400);
  assert.equal((await s.snapshot('owner-token', [B1])).status, 200);           // owner tokens are not limited by it
});

test('requests and decisions: a business sees and answers only requests on its own pages', async (t) => {
  const s = await boot(); t.after(s.close);
  const a = (await s.register()).body; const b = (await s.register()).body;
  await s.snapshot(a.key, [A1]); await s.snapshot(b.key, [B1]); await s.snapshot('owner-token', [O1]);
  for (const tk of [A1, B1, O1]) {
    const r = await fetch(`${s.base}/c/${tk}/request`, { method: 'POST', redirect: 'manual', headers: { 'content-type': 'application/x-www-form-urlencoded' }, body: 'kind=service&note=hi' });
    assert.equal(r.status, 303);
  }
  const list = async (key) => (await (await s.call('GET', '/v1/portal/requests', undefined, key)).json()).requests;
  assert.deepEqual((await list(a.key)).map((r) => r.token), [A1]);
  assert.deepEqual((await list(b.key)).map((r) => r.token), [B1]);
  assert.deepEqual((await list('owner-token')).map((r) => r.token).sort(), [A1, B1, O1].sort());
  const bReq = (await list(b.key))[0];
  // A cannot answer B's request: the same 404 as for a request that does not exist.
  assert.equal((await s.call('POST', '/v1/portal/decisions', { id: bReq.id, status: 'accepted' }, a.key)).status, 404);
  assert.equal((await s.call('POST', '/v1/portal/decisions', { id: 'nope', status: 'accepted' }, a.key)).status, 404);
  assert.equal((await s.call('POST', '/v1/portal/decisions', { id: bReq.id, status: 'accepted', message: 'On our way' }, b.key)).status, 200);
  assert.equal((await list('owner-token')).find((r) => r.id === bReq.id).status, 'accepted');
});

test('trucks and live times stay with their business: same truck name, different businesses, no mixing', async (t) => {
  const s = await boot(); t.after(s.close);
  const a = (await s.register()).body; const b = (await s.register()).body;
  await s.snapshot(a.key, [A1]); await s.snapshot(b.key, [B1]); await s.snapshot('owner-token', [O1]);
  const truck = (key, lat, label = 'Truck 1') => s.call('PUT', '/v1/portal/trucks', { trucks: [{ label, latitude: lat, longitude: -93.27 }] }, key);
  assert.equal((await truck(a.key, 44.91)).status, 200);
  assert.equal((await truck(b.key, 44.92)).status, 200);
  assert.equal((await truck('owner-token', 44.93)).status, 200);
  assert.deepEqual((await s.live(A1)).trucks.map((x) => x.latitude), [44.91]);
  assert.deepEqual((await s.live(B1)).trucks.map((x) => x.latitude), [44.92]);
  assert.deepEqual((await s.live(O1)).trucks.map((x) => x.latitude), [44.93]);
  // B removing "Truck 1" takes only its own truck off.
  await s.call('PUT', '/v1/portal/trucks', { trucks: [], remove: ['Truck 1'] }, b.key);
  assert.deepEqual((await s.live(B1)).trucks, []);
  assert.equal((await s.live(A1)).trucks.length, 1);
  // Ten trucks of one business never push another business's truck off the map.
  for (let i = 0; i < 12; i++) await truck(b.key, 44.9, `B${i}`);
  assert.equal((await s.live(A1)).trucks.length, 1);
  assert.equal((await s.live(B1)).trucks.length, 10);

  const near = (m) => T0 + m * 60_000;
  const eta = (key, sites, extra = {}) => s.call('PUT', '/v1/portal/eta', { source: 'Truck 1', timeZone: 'America/Chicago', sites, ...extra }, key);
  const entry = { arrival: near(25), windowStart: near(20), windowEnd: near(30), stopsAhead: 1 };
  // B sending times for A's page: ignored, exactly like a page that does not exist.
  const r = await eta(b.key, { [A1]: entry, [B1]: entry, [O1]: entry });
  assert.deepEqual(await r.json(), { stored: 1, ignored: 2 });
  assert.equal((await s.live(A1)).etaState, 'plan');
  assert.equal((await s.live(B1)).etaState, 'onTheWay');
  assert.deepEqual(await (await eta(a.key, { [A1]: entry })).json(), { stored: 1, ignored: 0 });
  // A clearing its "Truck 1" leaves B's "Truck 1" alone.
  await eta(a.key, {}, { clear: true });
  assert.equal((await s.live(A1)).etaState, 'plan');
  assert.equal((await s.live(B1)).etaState, 'onTheWay');
  assert.deepEqual(await (await eta('owner-token', { [A1]: entry, [O1]: entry })).json(), { stored: 2, ignored: 0 });   // owner tokens reach every page
});

test('DELETE /v1/portal/snapshot takes down only pages the caller owns; other pages count as ignored', async (t) => {
  const s = await boot(); t.after(s.close);
  const a = (await s.register()).body; const b = (await s.register()).body;
  await s.snapshot(a.key, [A1, A2]); await s.snapshot(b.key, [B1]); await s.snapshot('owner-token', [O1]);
  await fetch(`${s.base}/c/${A1}/thanks`, { method: 'POST', redirect: 'manual', headers: { 'content-type': 'application/x-www-form-urlencoded' }, body: 'message=thanks' });
  const del = async (key, tokens) => { const r = await s.call('DELETE', '/v1/portal/snapshot', { tokens }, key); return { status: r.status, body: await r.json() }; };
  assert.deepEqual(await del(b.key, [A1, O1, 'QqQqQqQqQqQqQqQqQqQqQq00', B1]), { status: 200, body: { removed: 1, ignored: 3 } });
  assert.equal((await fetch(`${s.base}/c/${A1}`)).status, 200);                 // still there
  assert.equal((await fetch(`${s.base}/c/${B1}`)).status, 404);
  assert.deepEqual(await del(a.key, [A1]), { status: 200, body: { removed: 1, ignored: 0 } });
  assert.equal((await fetch(`${s.base}/c/${A1}`)).status, 404);
  assert.equal(s.server.portal._state().requests.filter((r) => r.token === A1).length, 0);   // its requests go too
  assert.equal((await del(a.key, 'x')).status, 400);
  assert.deepEqual(await del('owner-token', [O1, A2]), { status: 200, body: { removed: 2, ignored: 0 } });
  assert.equal((await s.call('DELETE', '/v1/portal/snapshot', { tokens: [A2] })).status, 401);
});

test('rotating a key stops the old one at once; deleting the business removes all its pages', async (t) => {
  const s = await boot(); t.after(s.close);
  const a = (await s.register()).body; const b = (await s.register()).body;
  await s.snapshot(a.key, [A1, A2]); await s.snapshot(b.key, [B1]);
  const r = await s.call('POST', '/v1/portal/companies/rotate', {}, a.key);
  assert.equal(r.status, 200);
  const rotated = await r.json();
  assert.equal(rotated.companyId, a.companyId);
  assert.notEqual(rotated.key, a.key);
  assert.equal((await s.snapshot(a.key, [A1])).status, 401);
  assert.equal((await s.snapshot(rotated.key, [A1])).status, 200);               // same business, same pages
  assert.equal((await s.call('POST', '/v1/portal/companies/rotate', {}, 'owner-token')).status, 400);
  assert.equal((await s.call('POST', '/v1/portal/companies/rotate', {}, 'fake-app-token')).status, 401);
  const gone = await s.call('DELETE', '/v1/portal/companies/me', undefined, rotated.key);
  assert.equal(gone.status, 200);
  assert.deepEqual(await gone.json(), { removed: 2 });
  assert.equal((await fetch(`${s.base}/c/${A1}`)).status, 404);
  assert.equal((await fetch(`${s.base}/c/${B1}`)).status, 200);
  assert.equal((await s.snapshot(rotated.key, [A1])).status, 401);
  // The pages are free again; a new registration may claim them.
  const c = (await s.register()).body;
  assert.equal((await s.snapshot(c.key, [A1])).status, 200);
});

test('companies and page owners are saved, a file from before companies still loads, and old pages stay owner-token-only', async (t) => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'ridgeline-co-'));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  const file = path.join(dir, 'portal.json');
  // A file written before businesses had keys: no companies, no owners.
  fs.writeFileSync(file, JSON.stringify({ snapshots: { [O1]: { company: 'Old Plow', stormId: 's', label: '1 Old Rd', status: 'planned', updatedAt: T0, bills: [], payApps: [] } }, requests: [] }));
  const s = await boot({ dataFile: file }); t.after(s.close);
  assert.equal((await fetch(`${s.base}/c/${O1}`)).status, 200);
  const a = (await s.register()).body;
  assert.equal((await s.snapshot(a.key, [O1])).status, 403);
  assert.equal((await s.snapshot(a.key, [A1])).status, 200);
  const saved = JSON.parse(fs.readFileSync(file, 'utf8'));
  assert.equal(saved.snapshots[A1].owner, a.companyId);
  assert.ok(saved.companies[a.companyId].keyHash);
  assert.ok(!fs.readFileSync(file, 'utf8').includes(a.key));
  s.close();
  // After a restart the same key still works and the same pages are still its own.
  const again = await boot({ dataFile: file }); t.after(again.close);
  assert.equal((await again.snapshot(a.key, [A1])).status, 200);
  const b = (await again.register()).body;
  assert.equal((await again.snapshot(b.key, [A1])).status, 403);
});

test('website widgets: each business shows only its own name, tips and clients with data-company; no company shows the owner-token business', async (t) => {
  const s = await boot(); t.after(s.close);
  const a = (await s.register()).body; const b = (await s.register()).body;
  const tips = { venmoURL: 'https://venmo.com/u/alpha' };
  await s.snapshot(a.key, [A1], 'Alpha Plow', { tips });
  await s.snapshot(b.key, [B1], 'Beta Plow', { tips: { venmoURL: 'https://venmo.com/u/beta' } });
  const page = async (p) => (await fetch(s.base + p)).text();
  assert.match(await page('/embed/tips'), /not set up yet/);                    // no owner-token publish on this server
  const aTips = await page(`/embed/tips?company=${a.companyId}`);
  assert.match(aTips, /Alpha Plow/);
  assert.doesNotMatch(aTips, /Beta Plow/);
  assert.match(aTips, new RegExp(`/embed/tips/pay\\?for=tip&amp;company=${a.companyId}|/embed/tips/pay\\?for=tip&company=${a.companyId}`));
  const aPay = await page(`/embed/tips/pay?for=tip&company=${a.companyId}`);
  assert.match(aPay, /venmo\.com\/u\/alpha/);
  assert.doesNotMatch(aPay, /venmo\.com\/u\/beta/);
  assert.match(await page(`/embed/tracker?company=${b.companyId}`), /Service by Beta Plow/);
  assert.match(await page('/embed/tracker?company=ffffffffffffffffffffffff'), /Track your service/);   // unknown business: the plain sign-in page
  // The owner-token business (a self-hosted server) still fills the plain widget.
  await s.snapshot('owner-token', [O1], 'Own Server Plow', { tips: { venmoURL: 'https://venmo.com/u/own' } });
  assert.match(await page('/embed/tips'), /Own Server Plow/);
  assert.doesNotMatch(await page(`/embed/tips?company=${a.companyId}`), /Own Server Plow/);
  // embed.js passes data-company on.
  const js = await page('/embed.js');
  assert.match(js, /data-company/);
  assert.match(js, /COMPANY_RE = \/\^\[0-9a-f\]\{24\}\$\//);

  // Email and house number on a business's website find only that business's clients.
  const salt = 'a'.repeat(32);
  const hash = (email, n) => lookupHash(salt, email, n).toString('hex');
  const site = (token, label) => ({ token, label, status: 'planned', canRequest: true, lookup: hash('pat@example.com', '14') });
  await s.call('PUT', '/v1/portal/snapshot', { company: 'Alpha Plow', storm: { id: 'x', name: 'x', expected: '' }, lookupSalt: salt, sites: [site(A1, '14 Elm')] }, a.key);
  const find = (company) => fetch(`${s.base}/embed/tracker${company ? `?company=${company}` : ''}`, { method: 'POST', redirect: 'manual', headers: { 'content-type': 'application/x-www-form-urlencoded' }, body: 'email=pat%40example.com&houseNumber=14' });
  const hit = await find(a.companyId);
  assert.equal(hit.status, 303);
  assert.equal(hit.headers.get('location'), `/embed/tracker?code=${A1}`);
  assert.equal((await find(b.companyId)).status, 404);
  assert.equal((await find('')).status, 303);                                   // the plain widget searches every page, as before
});

test('email: a business key may send, within its own daily share', async (t) => {
  const s = await boot({ companyEmailDailyCap: 2, emailDailyCap: 10 }); t.after(s.close);
  const a = (await s.register()).body; const b = (await s.register()).body;
  const msg = { to: 'client@example.com', subject: 'Invoice', text: 'Hello' };
  const send = (key, n) => s.call('POST', '/v1/send/email', { messages: Array.from({ length: n }, () => msg) }, key);
  assert.equal((await send(a.key, 2)).status, 200);
  assert.equal((await send(a.key, 1)).status, 429);
  assert.equal((await send(b.key, 2)).status, 200);                              // another business has its own share
  assert.equal((await send('owner-token', 5)).status, 200);                      // owner tokens only have the server limit
  assert.equal(s.sent.length, 9);
  s.clock.advance(86_400_000);
  assert.equal((await send(a.key, 2)).status, 200);                              // a new day
});

test('a business that published nothing for a whole season, and has no pages left, is forgotten', async (t) => {
  const s = await boot({ snapshotTtlDays: 10 }); t.after(s.close);
  const a = (await s.register()).body; const b = (await s.register()).body;
  await s.snapshot(a.key, [A1]);
  s.clock.advance(11 * 86_400_000);
  await s.snapshot('owner-token', [O1]);                                         // any save purges
  assert.equal(s.server.portal._state().companies[a.companyId], undefined);
  assert.equal(s.server.portal._state().companies[b.companyId], undefined);
  assert.equal((await s.snapshot(a.key, [A1])).status, 401);                     // the app then registers again
});

test('email: a business registered less than a day ago gets a smaller daily share (security review)', async (t) => {
  const s = await boot({ companyEmailDailyCap: 200, newCompanyEmailDailyCap: 3, emailDailyCap: 1000 }); t.after(s.close);
  const a = (await s.register()).body;
  const msg = { to: 'client@example.com', subject: 'Invoice', text: 'Hello' };
  const send = (key, n) => s.call('POST', '/v1/send/email', { messages: Array.from({ length: n }, () => msg) }, key);
  assert.equal((await send(a.key, 3)).status, 200);
  assert.equal((await send(a.key, 1)).status, 429);
  assert.equal((await send('owner-token', 10)).status, 200);                     // owner tokens are not a business
  s.clock.advance(86_400_000 + 1000);
  assert.equal((await send(a.key, 50)).status, 200);                             // after its first day, the full share
  assert.equal(loadPortalConfig({}).newCompanyEmailDailyCap, 40);
  assert.equal(loadPortalConfig({ PORTAL_NEW_COMPANY_EMAIL_DAILY_CAP: '5' }).newCompanyEmailDailyCap, 5);
});
