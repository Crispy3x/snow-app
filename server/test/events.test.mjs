import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { createFullServer } from '../app.mjs';
import { loadConfig } from '../server.mjs';
import { loadPortalConfig } from '../portal.mjs';

// Client activity for the owner's notifications: a client taps Tip, Send a coffee or Leave a review, leaves a note or asks for
// service, and the server records { token, kind, at, text? } for the business that owns the page. Never a name: the app maps
// the page token to its own client. GET /v1/portal/events?after=<cursor> collects them.

const A1 = 'AaAaAaAaAaAaAaAaAaAaAa01';
const A2 = 'AaAaAaAaAaAaAaAaAaAaAa02';
const B1 = 'BbBbBbBbBbBbBbBbBbBbBb01';
const T0 = Date.UTC(2027, 0, 15, 13, 45);
const TIPS = { venmoURL: 'https://venmo.com/ridgeplow' };

async function boot(extra = {}, deps = {}) {
  let t = T0;
  const clock = { now: () => t, advance: (ms) => { t += ms; } };
  const pc = { ...loadPortalConfig({}), ownerTokens: ['owner-token'], appTokens: ['fake-app-token'], ...extra };
  const server = createFullServer({ ...loadConfig({}), tokens: ['owner-token'], googleKey: 'k' }, pc, { portal: { now: clock.now, log: () => {}, ...deps } });
  await new Promise((r) => server.listen(0, r));
  const base = `http://127.0.0.1:${server.address().port}`;
  const call = async (method, p, body, auth) => {
    const r = await fetch(base + p, { method, headers: { ...(auth ? { authorization: `Bearer ${auth}` } : {}), 'content-type': 'application/json' }, body: body === undefined ? undefined : JSON.stringify(body) });
    const text = await r.text();
    let json = null; try { json = JSON.parse(text); } catch { /* html */ }
    return { status: r.status, body: json };
  };
  const register = async () => (await call('POST', '/v1/portal/companies', {}, 'fake-app-token')).body;
  const snapshot = (key, tokens, extraBody = {}) => call('PUT', '/v1/portal/snapshot', {
    company: 'Plow Co', storm: { id: 'route-1', name: "Today's route", kind: 'route' },
    sites: tokens.map((token) => ({ token, label: '14 Elm Ave', status: 'planned', canRequest: true })), tips: TIPS,
    reviewURL: 'https://g.page/r/plowco/review', ...extraBody }, key);
  const tap = (token, kind) => fetch(`${base}/c/${token}/pay?for=${kind}`).then((r) => r.status);
  const review = (token) => fetch(`${base}/c/${token}/review`, { redirect: 'manual' });
  const note = (token, message, from = '') => fetch(`${base}/c/${token}/thanks`, { method: 'POST', redirect: 'manual', headers: { 'content-type': 'application/x-www-form-urlencoded' }, body: new URLSearchParams({ message, from }).toString() });
  const ask = (token, kind = 'service', noteText = '') => fetch(`${base}/c/${token}/request`, { method: 'POST', redirect: 'manual', headers: { 'content-type': 'application/x-www-form-urlencoded' }, body: new URLSearchParams({ kind, note: noteText }).toString() });
  const events = async (key, after) => (await call('GET', `/v1/portal/events${after === undefined ? '' : `?after=${after}`}`, undefined, key)).body;
  const close = () => { server.closeAllConnections(); server.close(); };
  return { base, clock, call, register, snapshot, tap, review, note, ask, events, close, server };
}

test('taps, notes and requests become events with only the page token, kind, time and the note text', async (t) => {
  const s = await boot(); t.after(s.close);
  const a = await s.register();
  await s.snapshot(a.key, [A1]);
  assert.equal(await s.tap(A1, 'tip'), 200);
  s.clock.advance(60_000);
  assert.equal(await s.tap(A1, 'coffee'), 200);
  const hop = await s.review(A1);
  assert.equal(hop.status, 303);
  assert.equal(hop.headers.get('location'), 'https://g.page/r/plowco/review');
  assert.equal((await s.note(A1, 'Thanks for the early push!', 'Pat')).status, 303);
  assert.equal((await s.ask(A1, 'urgent', 'Leaving at 7')).status, 400);          // urgent needs a reason: nothing recorded
  assert.equal((await s.ask(A1, 'service', 'Drive is drifted again')).status, 303);
  const got = await s.events(a.key, 0);
  assert.deepEqual(got.events.map((e) => e.kind), ['tip', 'coffee', 'review', 'note', 'request']);
  assert.ok(got.events.every((e) => e.token === A1 && typeof e.id === 'string' && Number.isInteger(e.seq) && !Number.isNaN(Date.parse(e.at))));
  const n = got.events.find((e) => e.kind === 'note');
  assert.equal(n.text, 'Thanks for the early push!');                              // the first name is never in the event
  assert.ok(!JSON.stringify(got).includes('Pat'));
  const r = got.events.find((e) => e.kind === 'request');
  assert.equal(r.request, 'service');
  assert.equal(r.text, 'Drive is drifted again');
  assert.equal(got.events.find((e) => e.kind === 'tip').text, null);
  assert.ok(!('owner' in got.events[0]));                                           // which business owns it stays on the server
  assert.equal(got.cursor, got.events[got.events.length - 1].seq);
  assert.equal(got.more, false);
  // The cursor is the acknowledgement: nothing new after it.
  assert.deepEqual((await s.events(a.key, got.cursor)).events, []);
  // Another device of the same business (no cursor yet) still sees them: nothing is deleted on read.
  assert.equal((await s.events(a.key)).events.length, 5);
});

test('only the owning business may read its events; crew keys, other businesses and no key cannot', async (t) => {
  const s = await boot(); t.after(s.close);
  const a = await s.register(); const b = await s.register();
  await s.snapshot(a.key, [A1]); await s.snapshot(b.key, [B1]);
  await s.tap(A1, 'tip'); await s.tap(B1, 'coffee');
  assert.deepEqual((await s.events(a.key, 0)).events.map((e) => [e.token, e.kind]), [[A1, 'tip']]);
  assert.deepEqual((await s.events(b.key, 0)).events.map((e) => [e.token, e.kind]), [[B1, 'coffee']]);
  assert.equal((await s.events('owner-token', 0)).events.length, 2);               // self-hosters' owner tokens see everything, as with requests
  const crew = (await s.call('POST', '/v1/portal/crew-keys', { label: 'member-1' }, a.key)).body.key;
  assert.equal((await s.call('GET', '/v1/portal/events', undefined, crew)).status, 403);
  assert.equal((await s.call('GET', '/v1/portal/events')).status, 401);
  assert.equal((await s.call('GET', '/v1/portal/events', undefined, 'fake-app-token')).status, 401);
  assert.equal((await s.call('GET', '/v1/portal/events?after=abc', undefined, a.key)).status, 400);
  assert.equal((await s.call('GET', '/v1/portal/events?after=-1', undefined, a.key)).status, 400);
});

test('one client cannot spam: repeat taps count once, and each page has an hourly limit', async (t) => {
  const s = await boot({ eventsPerTokenPerHour: 4 }); t.after(s.close);
  const a = await s.register();
  await s.snapshot(a.key, [A1, A2]);
  for (let i = 0; i < 5; i++) await s.tap(A1, 'tip');                              // reloading the pay page: one event
  assert.equal((await s.events(a.key, 0)).events.length, 1);
  s.clock.advance(11 * 60_000);
  await s.tap(A1, 'tip');                                                           // later, a new tap
  await s.tap(A1, 'coffee'); await s.review(A1);
  assert.equal((await s.events(a.key, 0)).events.length, 4);
  s.clock.advance(11 * 60_000);
  await s.tap(A1, 'tip'); await s.tap(A1, 'coffee');                                // over the hourly limit for this page
  assert.equal((await s.events(a.key, 0)).events.filter((e) => e.token === A1).length, 4);
  await s.tap(A2, 'tip');                                                           // another client is not held back
  assert.equal((await s.events(a.key, 0)).events.filter((e) => e.token === A2).length, 1);
  s.clock.advance(61 * 60_000);
  await s.tap(A1, 'tip');
  assert.equal((await s.events(a.key, 0)).events.filter((e) => e.token === A1).length, 5);
});

test('no event without the button: no pay links, no review link, unknown pages', async (t) => {
  const s = await boot(); t.after(s.close);
  const a = await s.register();
  await s.snapshot(a.key, [A1], { tips: {}, reviewURL: '' });
  assert.equal(await s.tap(A1, 'tip'), 200);
  assert.equal((await s.review(A1)).status, 404);
  assert.equal(await s.tap(B1, 'tip'), 404);
  assert.deepEqual((await s.events(a.key, 0)).events, []);
});

test('events last 30 days, go with their page, and a cursor from a replaced server starts again', async (t) => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'events-'));
  const file = path.join(dir, 'portal.json');
  const s = await boot({ dataFile: file }); t.after(s.close);
  const a = await s.register();
  await s.snapshot(a.key, [A1, A2]);
  await s.tap(A1, 'tip'); await s.tap(A2, 'coffee');
  const saved = JSON.parse(fs.readFileSync(file, 'utf8'));
  assert.equal(saved.events.length, 2);
  assert.ok(saved.events.every((e) => !('label' in e) && !('name' in e)));
  // A cursor far ahead (the data file was replaced, so numbering started again) returns everything there is.
  assert.equal((await s.events(a.key, 999_999)).events.length, 2);
  // Taking a page down removes its events.
  await s.call('DELETE', '/v1/portal/snapshot', { tokens: [A2] }, a.key);
  assert.deepEqual((await s.events(a.key, 0)).events.map((e) => e.token), [A1]);
  s.clock.advance(31 * 86_400_000);
  await s.snapshot(a.key, [A1]);                                                    // any save purges
  assert.deepEqual((await s.events(a.key, 0)).events, []);
  // Deleting the business removes everything.
  await s.tap(A1, 'coffee');
  await s.call('DELETE', '/v1/portal/companies/me', undefined, a.key);
  assert.equal(s.server.portal._state().events.length, 0);
});

test('a data file from before events still loads', async (t) => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'events-old-'));
  const file = path.join(dir, 'portal.json');
  fs.writeFileSync(file, JSON.stringify({ snapshots: {}, requests: [], companies: {} }));
  const s = await boot({ dataFile: file }); t.after(s.close);
  const a = await s.register();
  await s.snapshot(a.key, [A1]);
  await s.tap(A1, 'tip');
  const got = await s.events(a.key);
  assert.equal(got.events.length, 1);
  assert.equal(got.events[0].seq, 1);
});

test('the pay page says honestly what the business learns', async (t) => {
  const s = await boot(); t.after(s.close);
  const a = await s.register();
  await s.snapshot(a.key, [A1]);
  const html = await (await fetch(`${s.base}/c/${A1}/pay?for=tip`)).text();
  assert.ok(html.includes('is told that this page was opened, never whether you paid or how much'));
  assert.ok(!html.includes('is not told who tips'));
  const pageHtml = await (await fetch(`${s.base}/c/${A1}`)).text();
  assert.ok(pageHtml.includes(`href="/c/${A1}/review"`) && pageHtml.includes('Leave us a review'));
});
