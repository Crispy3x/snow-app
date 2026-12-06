import { test } from 'node:test';
import assert from 'node:assert/strict';
import crypto from 'node:crypto';
import { createFullServer } from '../app.mjs';
import { loadConfig } from '../server.mjs';
import { loadPortalConfig } from '../portal.mjs';

// Crew keys: the owner's business key mints one key per team member's phone. A crew key may only send that business's
// truck positions and live arrival times, and stops working the moment it is revoked (an employee switched off).
// Live times can name a property by the app's own site id (`ref`), because crew phones have page tokens of their own.

const A1 = 'AaAaAaAaAaAaAaAaAaAaAa01';
const A2 = 'AaAaAaAaAaAaAaAaAaAaAa02';
const B1 = 'BbBbBbBbBbBbBbBbBbBbBb01';
const O1 = 'OoOoOoOoOoOoOoOoOoOoOo01';
const SITE1 = '20000000-0000-4000-8000-000000000001';
const SITE2 = '20000000-0000-4000-8000-000000000002';
const MEMBER = 'c0000000-0000-4000-8000-000000000001';
const T0 = Date.UTC(2027, 0, 15, 13, 45);

async function boot() {
  let t = T0;
  const clock = { now: () => t, advance: (ms) => { t += ms; } };
  const pc = { ...loadPortalConfig({}), ownerTokens: ['owner-token'], appTokens: ['fake-app-token'], resendKey: 'fake-resend', fromEmail: 'crew@example.com' };
  const server = createFullServer({ ...loadConfig({}), tokens: ['owner-token'], googleKey: 'k' }, pc, { portal: { now: clock.now, log: () => {}, fetch: async () => ({ ok: true }) } });
  await new Promise((r) => server.listen(0, r));
  const base = `http://127.0.0.1:${server.address().port}`;
  const call = async (method, p, body, auth) => {
    const r = await fetch(base + p, { method, headers: { ...(auth ? { authorization: `Bearer ${auth}` } : {}), 'content-type': 'application/json' }, body: body === undefined ? undefined : JSON.stringify(body) });
    const text = await r.text();
    let json = null; try { json = JSON.parse(text); } catch { /* not json */ }
    return { status: r.status, body: json };
  };
  const register = async () => (await call('POST', '/v1/portal/companies', {}, 'fake-app-token')).body;
  const snapshot = (key, sites) => call('PUT', '/v1/portal/snapshot', {
    company: 'Plow Co', storm: { id: 'route-2027-01-15', name: "Today's route", expected: '', kind: 'route' },
    sites: sites.map(([token, ref]) => ({ token, ref, label: 'Elm Ave', status: 'planned', canRequest: true, siteLocation: { latitude: 44.978, longitude: -93.265 } })) }, key);
  const live = async (token) => (await fetch(`${base}/c/${token}/live.json`)).json();
  const close = () => { server.closeAllConnections(); server.close(); };
  return { base, clock, call, register, snapshot, live, close, server };
}

const min = (m) => T0 + m * 60_000;
const entry = (m = 25) => ({ arrival: min(m), windowStart: min(m - 5), windowEnd: min(m + 5), stopsAhead: 1 });

test('the business key mints, lists and revokes crew keys; only the hash is stored', async (t) => {
  const s = await boot(); t.after(s.close);
  const a = await s.register();
  const minted = await s.call('POST', '/v1/portal/crew-keys', { label: MEMBER }, a.key);
  assert.equal(minted.status, 200);
  assert.equal(minted.body.companyId, a.companyId);
  assert.equal(minted.body.label, MEMBER);
  assert.match(minted.body.key, /^[A-Za-z0-9_-]{43}$/);
  assert.notEqual(minted.body.key, a.key);
  const stored = s.server.portal._state().companies[a.companyId].crew[MEMBER];
  assert.equal(stored.keyHash, crypto.createHash('sha256').update(minted.body.key).digest('hex'));
  assert.ok(!JSON.stringify(s.server.portal._state()).includes(minted.body.key));
  assert.deepEqual((await s.call('GET', '/v1/portal/crew-keys', undefined, a.key)).body, { labels: [MEMBER] });
  // Minting again for the same label replaces the key.
  const again = (await s.call('POST', '/v1/portal/crew-keys', { label: MEMBER }, a.key)).body;
  assert.notEqual(again.key, minted.body.key);
  assert.equal((await s.call('PUT', '/v1/portal/trucks', { trucks: [] }, minted.body.key)).status, 401);
  assert.equal((await s.call('PUT', '/v1/portal/trucks', { trucks: [] }, again.key)).status, 200);
  // Bad labels, owner tokens and crew keys cannot mint.
  for (const label of ['', 'x'.repeat(65), 'a b', '../x', 7]) assert.equal((await s.call('POST', '/v1/portal/crew-keys', { label }, a.key)).status, 400);
  assert.equal((await s.call('POST', '/v1/portal/crew-keys', { label: 'x' }, 'owner-token')).status, 400);
  assert.equal((await s.call('POST', '/v1/portal/crew-keys', { label: 'x' }, again.key)).status, 403);
  assert.equal((await s.call('POST', '/v1/portal/crew-keys', { label: 'x' }, 'fake-app-token')).status, 401);
  // Revoking: the key stops at once; revoking again is harmless.
  assert.deepEqual((await s.call('DELETE', `/v1/portal/crew-keys/${MEMBER}`, undefined, a.key)).body, { removed: 1 });
  assert.equal((await s.call('PUT', '/v1/portal/trucks', { trucks: [] }, again.key)).status, 401);
  assert.deepEqual((await s.call('DELETE', `/v1/portal/crew-keys/${MEMBER}`, undefined, a.key)).body, { removed: 0 });
  assert.deepEqual((await s.call('GET', '/v1/portal/crew-keys', undefined, a.key)).body, { labels: [] });
});

test('a crew key may only send trucks and live times, for its own business', async (t) => {
  const s = await boot(); t.after(s.close);
  const a = await s.register(); const b = await s.register();
  await s.snapshot(a.key, [[A1, SITE1]]); await s.snapshot(b.key, [[B1, SITE1]]);
  const crew = (await s.call('POST', '/v1/portal/crew-keys', { label: MEMBER }, a.key)).body.key;
  // Everything but trucks and live times is refused.
  assert.equal((await s.snapshot(crew, [[A2, SITE2]])).status, 403);
  assert.equal((await s.call('GET', '/v1/portal/requests', undefined, crew)).status, 403);
  assert.equal((await s.call('POST', '/v1/portal/decisions', { id: 'x', status: 'accepted' }, crew)).status, 403);
  assert.equal((await s.call('POST', '/v1/send/email', { messages: [] }, crew)).status, 403);
  assert.equal((await s.call('DELETE', '/v1/portal/snapshot', { tokens: [A1] }, crew)).status, 403);
  assert.equal((await s.call('GET', '/v1/portal/pages', undefined, crew)).status, 403);
  assert.equal((await s.call('POST', '/v1/portal/companies/rotate', {}, crew)).status, 403);
  assert.equal((await s.call('DELETE', '/v1/portal/companies/me', undefined, crew)).status, 403);
  assert.equal((await s.call('GET', '/v1/portal/crew-keys', undefined, crew)).status, 403);
  assert.equal(s.server.portal._state().snapshots[A2], undefined);
  // Trucks show on its business's pages only.
  assert.equal((await s.call('PUT', '/v1/portal/trucks', { trucks: [{ label: 'Truck 2', latitude: 44.95, longitude: -93.2 }] }, crew)).status, 200);
  assert.deepEqual((await s.live(A1)).trucks.map((x) => x.label), ['Truck 2']);
  assert.deepEqual((await s.live(B1)).trucks, []);
  // Live times by site ref reach business A's page, never B's page with the same ref.
  const r = await s.call('PUT', '/v1/portal/eta', { source: 'Truck 2', timeZone: 'America/Chicago', clear: true, refs: { [SITE1]: entry(25) } }, crew);
  assert.deepEqual(r.body, { stored: 1, ignored: 0 });
  assert.equal((await s.live(A1)).etaState, 'onTheWay');
  assert.equal((await s.live(B1)).etaState, 'plan');
  // The crew phone's own page tokens are unknown on the server: ignored, never created.
  const own = await s.call('PUT', '/v1/portal/eta', { source: 'Truck 2', sites: { QqQqQqQqQqQqQqQqQqQqQq00: entry(25) } }, crew);
  assert.deepEqual(own.body, { stored: 0, ignored: 1 });
  // Revoked: nothing more gets through.
  await s.call('DELETE', `/v1/portal/crew-keys/${MEMBER}`, undefined, a.key);
  assert.equal((await s.call('PUT', '/v1/portal/eta', { refs: { [SITE1]: entry(20) } }, crew)).status, 401);
  assert.equal((await s.call('PUT', '/v1/portal/trucks', { trucks: [] }, crew)).status, 401);
});

test('live times by ref: same page sent by token and ref counts once, unknown refs are ignored, input is checked', async (t) => {
  const s = await boot(); t.after(s.close);
  const a = await s.register();
  await s.snapshot(a.key, [[A1, SITE1.toUpperCase()], [A2, undefined]]);
  assert.equal(s.server.portal._state().snapshots[A1].ref, SITE1);                // kept lowercase
  assert.equal(s.server.portal._state().snapshots[A2].ref, '');
  const both = await s.call('PUT', '/v1/portal/eta', { source: 'Truck 1', sites: { [A1]: entry(25) }, refs: { [SITE1]: entry(30), [SITE2]: entry(10) } }, a.key);
  assert.deepEqual(both.body, { stored: 1, ignored: 1 });
  assert.match((await s.live(A1)).eta, /25 min/);                                 // the token entry wins over the ref
  for (const bad of [{ refs: [] }, { refs: 'x' }, { refs: { [SITE1]: { arrival: 'soon' } } },
    { refs: Object.fromEntries(Array.from({ length: 501 }, (_, i) => [`ref-${String(i).padStart(8, '0')}`, entry(5)])) }]) {
    assert.equal((await s.call('PUT', '/v1/portal/eta', bad, a.key)).status, 400, JSON.stringify(bad).slice(0, 60));
  }
  // Owner tokens reach pages with no business by ref.
  await s.snapshot('owner-token', [[O1, SITE2]]);
  assert.deepEqual((await s.call('PUT', '/v1/portal/eta', { refs: { [SITE2]: entry(15) } }, 'owner-token')).body, { stored: 1, ignored: 0 });
  assert.equal((await s.live(O1)).etaState, 'onTheWay');
});

test('GET /v1/portal/pages lists the business pages with their refs, for the owner\'s other devices', async (t) => {
  const s = await boot(); t.after(s.close);
  const a = await s.register(); const b = await s.register();
  await s.snapshot(a.key, [[A1, SITE1], [A2, undefined]]);
  await s.snapshot(b.key, [[B1, SITE2]]);
  const pages = (await s.call('GET', '/v1/portal/pages', undefined, a.key)).body.pages;
  assert.deepEqual(pages.map((p) => [p.token, p.ref]), [[A1, SITE1]]);
  assert.ok(Number.isFinite(pages[0].publishedAt));
  assert.deepEqual((await s.call('GET', '/v1/portal/pages', undefined, b.key)).body.pages.map((p) => p.token), [B1]);
  assert.equal((await s.call('GET', '/v1/portal/pages', undefined, 'wrong')).status, 401);
});

test('crew keys survive a rotation of the business key and go with the business', async (t) => {
  const s = await boot(); t.after(s.close);
  const a = await s.register();
  const crew = (await s.call('POST', '/v1/portal/crew-keys', { label: MEMBER }, a.key)).body.key;
  const rotated = (await s.call('POST', '/v1/portal/companies/rotate', {}, a.key)).body.key;
  assert.equal((await s.call('PUT', '/v1/portal/trucks', { trucks: [] }, crew)).status, 200);
  assert.deepEqual((await s.call('GET', '/v1/portal/crew-keys', undefined, rotated)).body, { labels: [MEMBER] });
  assert.equal((await s.call('DELETE', '/v1/portal/companies/me', undefined, rotated)).status, 200);
  assert.equal((await s.call('PUT', '/v1/portal/trucks', { trucks: [] }, crew)).status, 401);
});
