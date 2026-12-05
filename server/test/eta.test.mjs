import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { createFullServer } from '../app.mjs';
import { loadConfig } from '../server.mjs';
import { loadPortalConfig, cleanTimeZone, clockText, etaWording, aheadText } from '../portal.mjs';

// Live arrival times from a crew phone (PUT /v1/portal/eta) and how the client page and the website tracker word them.

const TOKEN = 'AbCdEfGhIjKlMnOpQrStUv01';
const TOKEN2 = 'ZyXwVuTsRqPoNmLkJiHgFe99';
const UNKNOWN = 'QqQqQqQqQqQqQqQqQqQqQq00';
const T0 = Date.UTC(2027, 0, 15, 13, 45);            // 7:45 AM in Chicago

async function boot() {
  let t = T0;
  const clock = { now: () => t, advance: (ms) => { t += ms; } };
  const pc = { ...loadPortalConfig({}), ownerTokens: ['owner-token'] };
  const server = createFullServer({ ...loadConfig({}), tokens: ['owner-token'], googleKey: 'k' }, pc, { portal: { now: clock.now, log: () => {} } });
  await new Promise((r) => server.listen(0, r));
  const base = `http://127.0.0.1:${server.address().port}`;
  const owner = (method, p, body, auth = 'Bearer owner-token') => fetch(base + p, { method, headers: { authorization: auth, 'content-type': 'application/json' }, body: body === undefined ? undefined : JSON.stringify(body) });
  const publish = (stormId = 'route-2027-01-15') => owner('PUT', '/v1/portal/snapshot', {
    company: 'Ridge Plow', storm: { id: stormId, name: "Today's route", expected: '', kind: 'route' },
    sites: [
      { token: TOKEN, label: '14 Elm Ave', status: 'planned', canRequest: true, stopsAhead: 3, eta: 'Expected between 7:45 AM and 9:15 AM.', siteLocation: { latitude: 44.978, longitude: -93.265 } },
      { token: TOKEN2, label: '22 Pine Rd', status: 'done', canRequest: false },
    ] });
  const eta = (body, auth) => owner('PUT', '/v1/portal/eta', body, auth);
  const live = async (token = TOKEN) => (await fetch(`${base}/c/${token}/live.json`)).json();
  const close = () => { server.closeAllConnections(); server.close(); };
  return { base, clock, owner, publish, eta, live, close };
}

const min = (m) => T0 + m * 60_000;
const onTheWay = (m, ahead = 2, spread = 5) => ({ arrival: min(m), windowStart: min(m - spread), windowEnd: min(m + spread), stopsAhead: ahead });

test('helpers: time zones are checked, clock times read like the app, and the wording follows the state', () => {
  assert.equal(cleanTimeZone('America/Chicago'), 'America/Chicago');
  for (const bad of ['Mars/Olympus', '../etc', 42, '', 'x'.repeat(80)]) assert.equal(cleanTimeZone(bad), 'UTC');
  assert.equal(clockText(T0, 'America/Chicago'), '7:45 AM');
  assert.equal(clockText(T0, 'UTC'), '1:45 PM');
  const s = { status: 'planned', eta: 'Expected between 7:45 AM and 9:15 AM.' };
  assert.deepEqual(etaWording(s, null, T0), { eta: s.eta, etaLabel: 'Estimated arrival', etaNote: '', etaState: 'plan', etaLive: false });
  const tz = 'America/Chicago';
  assert.equal(etaWording(s, { ...onTheWay(25), timeZone: tz }, T0).eta, 'Arriving in about 25 min · around 8:10 AM');
  assert.equal(etaWording(s, { ...onTheWay(25), timeZone: tz }, T0).etaNote, "Live from the crew's phone. Most likely between 8:05 AM and 8:15 AM.");
  assert.equal(etaWording(s, { ...onTheWay(85), timeZone: tz }, T0).eta, 'Arriving in about 1 h 25 min · around 9:10 AM');
  assert.equal(etaWording(s, { ...onTheWay(1), timeZone: tz }, T0).eta, 'Arriving any minute · around 7:46 AM');
  assert.equal(etaWording(s, { ...onTheWay(-3), timeZone: tz }, T0).eta, 'Arriving any minute · around 7:42 AM');   // running late: never "in -3 min"
  assert.equal(etaWording(s, { onSite: true, timeZone: tz }, T0).eta, 'Crew is at your property');
  assert.equal(etaWording(s, { doneAt: min(-3), timeZone: tz }, T0).eta, 'Done at 7:42 AM');
  assert.equal(etaWording({ status: 'done', eta: '' }, { ...onTheWay(5), timeZone: tz }, T0).etaState, 'plan');      // a finished page ignores phones
  assert.equal(aheadText({ status: 'planned', stopsAhead: 0, etaState: 'onTheWay' }, true), "You're next.");
  assert.equal(aheadText({ status: 'planned', stopsAhead: 2, etaState: 'onTheWay' }, true), '2 stops before your house.');
  assert.equal(aheadText({ status: 'planned', stopsAhead: 1, etaState: 'plan' }, false), '1 stop before yours.');
  assert.equal(aheadText({ status: 'planned', stopsAhead: 0, etaState: 'onSite' }, true), '');
});

test('PUT /v1/portal/eta: same token as the trucks, only pages already published, and the input is checked', async (t) => {
  const s = await boot(); t.after(s.close);
  assert.equal((await s.eta({ sites: {} }, 'Bearer wrong')).status, 401);
  assert.equal((await fetch(`${s.base}/v1/portal/eta`, { method: 'PUT', body: '{}' })).status, 401);
  await s.publish();
  const ok = await s.eta({ source: 'Truck 1', timeZone: 'America/Chicago', sites: { [TOKEN]: onTheWay(25), [UNKNOWN]: onTheWay(30), 'bad token': onTheWay(30) } });
  assert.equal(ok.status, 200);
  assert.deepEqual(await ok.json(), { stored: 1, ignored: 2 });              // an unknown page is never created
  assert.equal((await fetch(`${s.base}/c/${UNKNOWN}/live.json`)).status, 404);
  for (const bad of [null, { sites: [] }, { sites: 'x' }, { sites: { [TOKEN]: { arrival: 'soon' } } },
    { sites: { [TOKEN]: { arrival: min(60 * 30), windowStart: min(0), windowEnd: min(1) } } },          // more than a day away
    { sites: { [TOKEN]: { doneAt: min(30) } } },                                                       // done in the future
    { sites: Object.fromEntries(Array.from({ length: 501 }, (_, i) => [String(i).padStart(24, 'a'), onTheWay(5)])) }]) {
    assert.equal((await s.eta(bad)).status, 400, JSON.stringify(bad)?.slice(0, 60));
  }
  // A bad time zone is not an error: times are then shown in UTC.
  await s.eta({ source: 'Truck 1', timeZone: 'Nowhere/Land', sites: { [TOKEN]: onTheWay(25) } });
  assert.equal((await s.live()).eta, 'Arriving in about 25 min · around 2:10 PM');
});

test('live.json and both pages say the live arrival, then go back to the planned window when the phone goes quiet', async (t) => {
  const s = await boot(); t.after(s.close);
  await s.publish();
  let l = await s.live();
  assert.equal(l.eta, 'Expected between 7:45 AM and 9:15 AM.');             // no phone yet: the plan, as before
  assert.equal(l.etaState, 'plan'); assert.equal(l.etaLive, false); assert.equal(l.stopsAhead, 3);

  await s.eta({ source: 'Truck 1', timeZone: 'America/Chicago', sites: { [TOKEN]: onTheWay(25, 2) } });
  l = await s.live();
  assert.equal(l.eta, 'Arriving in about 25 min · around 8:10 AM');
  assert.equal(l.etaLabel, 'Estimated arrival');
  assert.equal(l.etaNote, "Live from the crew's phone. Most likely between 8:05 AM and 8:15 AM.");
  assert.equal(l.etaState, 'onTheWay'); assert.equal(l.etaLive, true);
  assert.equal(l.stopsAhead, 2);                                            // from the phone, which knows two stops were finished
  assert.ok(!JSON.stringify(l).includes('Truck 1'), 'which phone sent it is not shown');

  // The minutes count down on every poll, with no new send from the phone.
  s.clock.advance(5 * 60_000);
  assert.equal((await s.live()).eta, 'Arriving in about 20 min · around 8:10 AM');

  for (const [path, ahead] of [[`/c/${TOKEN}`, '2 stops before yours.'], [`/embed/tracker?code=${TOKEN}`, '2 stops before your house.']]) {
    const html = await (await fetch(s.base + path)).text();
    assert.ok(html.includes('<p id="eta">Arriving in about 20 min · around 8:10 AM</p>'), path);
    assert.ok(html.includes('id="etanote">Live from the crew&#39;s phone. Most likely between 8:05 AM and 8:15 AM.</p>'), path);
    assert.ok(html.includes(`aria-live="polite">${ahead}</p>`), path);
    assert.ok(!/<script>/.test(html), 'no inline scripts: the CSP stays as it is');
  }

  // On site, then done: no "stops before" any more, and done turns the page green at once.
  await s.eta({ source: 'Truck 1', timeZone: 'America/Chicago', sites: { [TOKEN]: { ...onTheWay(0), onSite: true } } });
  l = await s.live();
  assert.equal(l.eta, 'Crew is at your property'); assert.equal(l.etaLabel, 'Right now'); assert.equal(l.stopsAhead, null);
  assert.equal(l.status, 'planned');
  const doneAt = s.clock.now() - 60_000;
  await s.eta({ source: 'Truck 1', timeZone: 'America/Chicago', sites: { [TOKEN]: { doneAt } } });
  l = await s.live();
  assert.equal(l.eta, 'Done at 7:49 AM'); assert.equal(l.status, 'done'); assert.equal(l.statusText, 'Done');
  assert.deepEqual(l.trucks, []);
  const html = await (await fetch(`${s.base}/embed/tracker?code=${TOKEN}`)).text();
  assert.ok(html.includes('<span class="status done" id="status">Done</span>'));
  assert.ok(html.includes('<p id="eta">Done at 7:49 AM</p>'));

  // The phone goes quiet: after 8 minutes the page shows the planned window again.
  await s.eta({ source: 'Truck 1', timeZone: 'America/Chicago', clear: true, sites: { [TOKEN]: onTheWay(30, 1) } });
  assert.equal((await s.live()).etaState, 'onTheWay');
  s.clock.advance(9 * 60_000);
  l = await s.live();
  assert.equal(l.eta, 'Expected between 7:45 AM and 9:15 AM.'); assert.equal(l.etaState, 'plan'); assert.equal(l.stopsAhead, 3);
});

test('two crews: each phone sends its own stops; the soonest wins, clear drops one phone only, and a new route day starts clean', async (t) => {
  const s = await boot(); t.after(s.close);
  await s.publish();
  const tz = 'America/Chicago';
  await s.eta({ source: 'Truck 1', timeZone: tz, sites: { [TOKEN]: onTheWay(40, 4) } });
  await s.eta({ source: 'Truck 2', timeZone: tz, sites: { [TOKEN]: onTheWay(20, 1) } });
  assert.equal((await s.live()).eta, 'Arriving in about 20 min · around 8:05 AM');
  await s.eta({ source: 'Truck 2', timeZone: tz, clear: true, sites: {} });          // Truck 2 stopped sharing
  assert.equal((await s.live()).eta, 'Arriving in about 40 min · around 8:25 AM');
  // A page that the phone says is finished wins over a phone still on the way.
  await s.eta({ source: 'Truck 2', timeZone: tz, sites: { [TOKEN]: { doneAt: T0 } } });
  assert.equal((await s.live()).etaState, 'done');
  // A new snapshot for another day or storm: times sent for the old one no longer count.
  await s.publish('route-2027-01-16');
  assert.equal((await s.live()).etaState, 'plan');
  // A page whose snapshot already says done ignores phones.
  await s.eta({ source: 'Truck 1', timeZone: tz, sites: { [TOKEN2]: onTheWay(5) } });
  const done = await s.live(TOKEN2);
  assert.equal(done.status, 'done'); assert.equal(done.etaState, 'plan');
});

test('portal.js fills the arrival lines from live.json with textContent', () => {
  const js = fs.readFileSync(new URL('../assets/portal.js', import.meta.url), 'utf8');
  assert.ok(js.includes("text('etanote', d.etaNote || '')") && js.includes('d.etaLabel'));
  assert.ok(js.includes("d.etaState === 'onSite' || d.etaState === 'done'"));
  assert.ok(!js.includes('innerHTML'));
});
