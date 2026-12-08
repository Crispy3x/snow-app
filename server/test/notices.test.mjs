import { test } from 'node:test';
import assert from 'node:assert/strict';
import { T0, DAY, TOKEN_A, TOKEN_B, REF_A, REF_B, VISIT, PHOTO, fakeJpeg, boot, site, visit, unsub } from './phase6-helpers.mjs';
import { reminderStage, localDay, encryptText, decryptText, noticeKeyFrom, emailHtml, REPORT_DELAY_MINUTES } from '../notices.mjs';

// Automatic customer emails: on my way, the service report (sent at once or after office review) and payment reminders.
// Each is sent once, within the daily caps, never to someone who unsubscribed, and logged for the app.

const MIN = 60_000;
const settings = (extra = {}) => ({ onMyWay: true, report: true, reportReview: false, reminders: true, sharePhotos: true, ...extra });
const contact = (token, n, extra = {}) => ({ token, ref: token === TOKEN_A ? REF_A : REF_B, label: token === TOKEN_A ? '14 Elm Ave' : '9 Oak St',
  email: `client${n}@example.com`, unsub: unsub(n), name: n === 1 ? 'Pat Miller' : 'Dana', bills: [], ...extra });

async function setup(s, { settings: set = settings(), pages = [contact(TOKEN_A, 1), contact(TOKEN_B, 2)], key = null } = {}) {
  const k = key || await s.register();
  if (!key) assert.equal((await s.publish(k, [site(TOKEN_A, REF_A), site(TOKEN_B, REF_B)])).status, 200);
  const res = await (await s.call('PUT', '/v1/portal/client-data', { company: 'Ridge Plow', timeZone: 'America/Chicago', settings: set, pages }, k)).json();
  return { key: k, res };
}
const tick = (s) => s.server.portal._notices().tick();
const eta = (s, key, sites, source = 'Truck 1') => s.call('PUT', '/v1/portal/eta', { source, timeZone: 'America/Chicago', sites }, key);
const next = (arrivalMin, extra = {}) => ({ arrival: T0 + arrivalMin * MIN, windowStart: T0 + (arrivalMin - 10) * MIN, windowEnd: T0 + (arrivalMin + 10) * MIN, stopsAhead: 0, onSite: false, ...extra });

test('reminder stages: 3 days before, the due day, 7, 14 and 30 days after, each in its own window', () => {
  const due = '2026-12-21';
  const at = (d) => reminderStage(due, new Date(Date.UTC(2026, 11, 21) + d * DAY).toISOString().slice(0, 10));
  assert.equal(at(-4), null);
  assert.equal(at(-3), 'dueSoon'); assert.equal(at(-1), 'dueSoon');
  assert.equal(at(0), 'dueToday');
  for (const d of [1, 3, 6]) assert.equal(at(d), null);
  assert.equal(at(7), 'overdue7'); assert.equal(at(13), 'overdue7');
  assert.equal(at(14), 'overdue14'); assert.equal(at(29), 'overdue14');
  assert.equal(at(30), 'overdue30'); assert.equal(at(44), 'overdue30');
  assert.equal(at(45), null);                                                    // never nagging forever
  assert.equal(reminderStage('Dec 21', '2026-12-21'), null);
  assert.deepEqual(localDay(Date.UTC(2026, 11, 8, 5, 30), 'America/Chicago'), { day: '2026-12-07', hour: 23 });
});

test('addresses are kept encrypted and never in the saved data as text; no key, no contacts', async (t) => {
  const key = noticeKeyFrom({ NOTICE_KEY: 'x' });
  const blob = encryptText(key, 'pat@example.com');
  assert.notEqual(blob, encryptText(key, 'pat@example.com'));                     // a fresh IV each time
  assert.equal(decryptText(key, blob), 'pat@example.com');
  assert.equal(decryptText(noticeKeyFrom({ NOTICE_KEY: 'y' }), blob), null);       // another key cannot read it
  assert.equal(decryptText(key, blob.slice(0, -2) + 'AA'), null);                  // tampered
  assert.equal(noticeKeyFrom({}), null);
  assert.ok(noticeKeyFrom({ API_TOKENS: 'a,b' }));

  const s = await boot(); t.after(s.close);
  const { res } = await setup(s, { pages: [contact(TOKEN_A, 1), contact(TOKEN_B, 2, { email: 'not an email' })] });
  assert.equal(res.contacts, 1);
  assert.equal(res.emailReady, true);
  const saved = JSON.stringify(s.state());
  assert.ok(!saved.includes('example.com'));
  assert.ok(!saved.includes('Miller'));                                           // first name only

  const bare = await boot({ noticeKey: null }); t.after(bare.close);
  const r2 = (await setup(bare)).res;
  assert.equal(r2.contacts, 0);
  assert.equal(r2.emailReady, false);
});

test('on my way: once per property per storm when it becomes the next stop, with the live link and unsubscribe', async (t) => {
  const s = await boot(); t.after(s.close);
  const { key } = await setup(s);
  assert.equal((await eta(s, key, { [TOKEN_A]: next(25), [TOKEN_B]: next(50, { stopsAhead: 1 }) })).status, 200);
  await new Promise((r) => setTimeout(r, 30));
  assert.equal(s.emails.length, 1);
  const e = s.emails[0];
  assert.deepEqual(e.to, ['client1@example.com']);
  assert.equal(e.subject, 'On the way to 14 Elm Ave');
  assert.ok(e.text.includes('Hi Pat,'));
  assert.ok(e.text.includes('around 9:25 AM (about 25 min)'));
  assert.ok(e.html.includes(`https://ridge.example/c/${TOKEN_A}`) && e.html.includes('Watch the truck live'));
  assert.equal(e.headers['List-Unsubscribe'], `<https://ridge.example/u/${unsub(1)}>`);
  assert.ok(e.text.includes(`https://ridge.example/u/${unsub(1)}`));
  // The same stop stays next with each update: still one email. Two phones at once: still one.
  await Promise.all([eta(s, key, { [TOKEN_A]: next(20) }), eta(s, key, { [TOKEN_A]: next(19) }, 'Truck 2')]);
  await new Promise((r) => setTimeout(r, 30));
  assert.equal(s.emails.length, 1);
  // The crew's button says the same: already sent.
  const crewKey = (await (await s.call('POST', '/v1/portal/crew-keys', { label: 'sam' }, key)).json()).key;
  const b = await (await s.call('POST', '/v1/portal/notices/on-my-way', { refs: [REF_A], arrival: T0 + 10 * MIN }, crewKey)).json();
  assert.deepEqual([b.sent, b.already], [0, 1]);
  // Too far away to call it "on the way": nothing.
  await eta(s, key, { [TOKEN_B]: next(120) });
  await new Promise((r) => setTimeout(r, 30));
  assert.equal(s.emails.length, 1);
  // The button for the second property from Drive mode, without an arrival time.
  const b2 = await (await s.call('POST', '/v1/portal/notices/on-my-way', { refs: [REF_B] }, crewKey)).json();
  assert.equal(b2.sent, 1);
  assert.ok(!s.emails[1].text.includes('Arriving'));
  // A new storm is a new trip.
  await s.publish(key, [{ ...site(TOKEN_A, REF_A), status: 'planned' }].map((x) => x));
  const st = s.state().snapshots[TOKEN_A];
  st.stormId = 'storm-2';
  await eta(s, key, { [TOKEN_A]: next(15) });
  await new Promise((r) => setTimeout(r, 30));
  assert.equal(s.emails.length, 3);
  // With the switch off, nothing.
  await setup(s, { key, settings: settings({ onMyWay: false }) });
  st.stormId = 'storm-3';
  await eta(s, key, { [TOKEN_A]: next(15) });
  await new Promise((r) => setTimeout(r, 30));
  assert.equal(s.emails.length, 3);
});

test('service report: sent once after the delay, with photos linking to the history; sooner once the weather is in', async (t) => {
  const s = await boot(); t.after(s.close);
  const { key } = await setup(s);
  const v1 = visit(1, REF_A, { at: T0 - 40 * MIN, doneAt: T0 - 5 * MIN, weather: '' });
  await s.call('PUT', '/v1/portal/history', { timeZone: 'America/Chicago', visits: [v1] }, key);
  await s.call('PUT', `/v1/portal/photos/${PHOTO(12)}?ref=${REF_A}&visit=${VISIT(1)}&kind=after`, fakeJpeg(), key, { 'content-type': 'image/jpeg' });
  await tick(s);
  assert.equal(s.emails.length, 0);                                               // waiting for the weather or the delay
  s.clock.advance((REPORT_DELAY_MINUTES - 5) * MIN + 1000);
  await tick(s);
  assert.equal(s.emails.length, 1);
  const e = s.emails[0];
  assert.equal(e.subject, 'Service report: 14 Elm Ave, Tue, Dec 8');
  for (const want of ['8:20 AM to 8:55 AM', 'Plow driveway, Shovel walks', '4.5 in (measured by the crew)', 'Rock salt 150 lb', 'Sam, Jo']) assert.ok(e.text.includes(want), want);
  assert.ok(e.html.includes(`https://ridge.example/c/${TOKEN_A}/photo/${PHOTO(12)}.jpg`));
  assert.ok(e.html.includes(`https://ridge.example/c/${TOKEN_A}#history`));
  assert.ok(!e.html.includes(PHOTO(11)));                                         // listed but never uploaded
  await tick(s);
  await s.call('PUT', '/v1/portal/history', { visits: [v1] }, key);                // sent again by another phone
  s.clock.advance(60 * MIN);
  await tick(s);
  assert.equal(s.emails.length, 1);

  // Visit 2: the weather arrives 3 minutes after Done, so the report goes two minutes later, not after the full delay.
  const v2 = visit(2, REF_B, { at: s.clock.now() - 30 * MIN, doneAt: s.clock.now(), weather: '' });
  await s.call('PUT', '/v1/portal/history', { visits: [v2] }, key);
  s.clock.advance(3 * MIN);
  await s.call('PUT', '/v1/portal/history', { visits: [{ ...v2, weather: '27°F, Snow, KMSP 4.1 mi' }] }, key);
  s.clock.advance(2 * MIN + 1000);
  await tick(s);
  assert.equal(s.emails.length, 2);
  assert.ok(s.emails[1].text.includes('27°F, Snow, KMSP 4.1 mi'));
  assert.ok(s.emails[1].text.includes('not a measurement at your property'));
  // Skipped visits and old visits synced late get no report.
  await s.call('PUT', '/v1/portal/history', { visits: [visit(3, REF_A, { status: 'skipped', reason: 'Blocked', at: s.clock.now(), doneAt: s.clock.now() }),
    visit(4, REF_A, { at: s.clock.now() - 3 * DAY, doneAt: s.clock.now() - 3 * DAY })] }, key);
  s.clock.advance(60 * MIN);
  await tick(s);
  assert.equal(s.emails.length, 2);
  const log = await (await s.call('GET', '/v1/portal/notices/log', undefined, key)).json();
  assert.deepEqual(log.entries.map((x) => [x.kind, x.status, x.token]), [['report', 'sent', TOKEN_A], ['report', 'sent', TOKEN_B]]);
  assert.equal(log.entries[0].visit, VISIT(1));
  const after = await (await s.call('GET', `/v1/portal/notices/log?after=${log.cursor}`, undefined, key)).json();
  assert.equal(after.entries.length, 0);
});

test('office review: reports wait in the queue; Send, Skip and Send all; never twice', async (t) => {
  const s = await boot(); t.after(s.close);
  const { key } = await setup(s, { settings: settings({ reportReview: true }) });
  const now = s.clock.now();
  await s.call('PUT', '/v1/portal/history', { timeZone: 'America/Chicago', visits: [visit(1, REF_A, { at: now - 30 * MIN, doneAt: now }), visit(2, REF_B, { at: now - 20 * MIN, doneAt: now })] }, key);
  s.clock.advance(REPORT_DELAY_MINUTES * MIN + 1000);
  await tick(s);
  assert.equal(s.emails.length, 0);
  const status = await (await s.call('GET', '/v1/portal/notices/status', undefined, key)).json();
  assert.equal(status.pendingReports, 2);
  assert.equal(status.emailReady, true);
  const list = (await (await s.call('GET', '/v1/portal/notices/reports', undefined, key)).json()).reports;
  assert.deepEqual(list.map((r) => r.label).sort(), ['14 Elm Ave', '9 Oak St']);
  assert.ok(list[0].when.startsWith('Tue, Dec 8'));
  const elm = list.find((r) => r.token === TOKEN_A), oak = list.find((r) => r.token === TOKEN_B);
  assert.deepEqual(await (await s.call('POST', '/v1/portal/notices/reports/skip', { ids: [oak.id] }, key)).json(), { skipped: 1 });
  const sent = await (await s.call('POST', '/v1/portal/notices/reports/send', { all: true }, key)).json();
  assert.equal(sent.sent, 1);
  assert.equal(s.emails.length, 1);
  assert.deepEqual(s.emails[0].to, ['client1@example.com']);
  // Sending the same one again, or the skipped one: nothing goes out.
  const again = await (await s.call('POST', '/v1/portal/notices/reports/send', { ids: [elm.id, oak.id] }, key)).json();
  assert.equal(again.sent, 0);
  assert.equal(s.emails.length, 1);
  assert.equal((await (await s.call('GET', '/v1/portal/notices/reports', undefined, key)).json()).reports.length, 0);
  // A hidden visit's waiting report is dropped; the queue only ever shows this business's reports.
  const other = await s.register();
  assert.equal((await (await s.call('GET', '/v1/portal/notices/reports', undefined, other)).json()).reports.length, 0);
  await s.call('PUT', '/v1/portal/history', { visits: [visit(5, REF_A, { at: s.clock.now(), doneAt: s.clock.now() })] }, key);
  await s.call('PUT', '/v1/portal/history', { visits: [visit(5, REF_A, { at: s.clock.now(), doneAt: s.clock.now(), hidden: true })] }, key);
  s.clock.advance(REPORT_DELAY_MINUTES * MIN + 1000);
  await tick(s);
  assert.equal((await (await s.call('GET', '/v1/portal/notices/reports', undefined, key)).json()).reports.length, 0);
});

test('unsubscribe: the link works for notice emails and stops every later notice', async (t) => {
  const s = await boot(); t.after(s.close);
  const { key } = await setup(s);
  await s.call('POST', '/v1/portal/notices/on-my-way', { refs: [REF_A] }, key);
  assert.equal(s.emails.length, 1);
  const page = await fetch(`${s.base}/u/${unsub(1)}`);
  assert.ok((await page.text()).includes('Stop emails from Ridge Plow?'));
  // One-click from the mail app.
  const one = await fetch(`${s.base}/u/${unsub(1)}`, { method: 'POST', body: 'List-Unsubscribe=One-Click', headers: { 'content-type': 'application/x-www-form-urlencoded' } });
  assert.equal(one.status, 200);
  const now = s.clock.now();
  await s.call('PUT', '/v1/portal/history', { visits: [visit(1, REF_A, { at: now - 30 * MIN, doneAt: now, weather: 'x' })] }, key);
  s.clock.advance(5 * MIN);
  await tick(s);
  assert.equal(s.emails.length, 1);                                                 // no report
  const log = (await (await s.call('GET', '/v1/portal/notices/log', undefined, key)).json()).entries;
  assert.deepEqual(log.map((e) => e.status), ['sent', 'unsubscribed']);
  // The app collects it like a blast unsubscribe.
  const u = await (await s.call('GET', '/v1/portal/unsubscribes', undefined, key)).json();
  assert.deepEqual(u.unsubscribes.map((x) => x.token), [unsub(1)]);
  // Emails only: the client's page stays open, and the unsubscribe page links to it with a Resubscribe button.
  assert.equal((await fetch(`${s.base}/c/${TOKEN_A}`)).status, 200);
  const stopped = await (await fetch(`${s.base}/u/${unsub(1)}`)).text();
  assert.ok(stopped.includes("You won't get these emails anymore"));
  assert.ok(stopped.includes(`href="/c/${TOKEN_A}"`));
  // Resubscribing starts notices again (the next visit's report goes out).
  await fetch(`${s.base}/u/${unsub(1)}`, { method: 'POST', body: 'action=resubscribe', headers: { 'content-type': 'application/x-www-form-urlencoded' } });
  const later = s.clock.now();
  await s.call('PUT', '/v1/portal/history', { visits: [visit(1, REF_A, { at: now - 30 * MIN, doneAt: now, weather: 'x' }), visit(2, REF_A, { at: later - 30 * MIN, doneAt: later, weather: 'x' })] }, key);
  s.clock.advance(5 * MIN);
  await tick(s);
  assert.equal(s.emails.length, 2);
  assert.ok(s.emails[1].subject.length > 0);
  s.emails.pop();
  // Another business can never use this client's token.
  const other = await s.register();
  await s.publish(other, [site('PageTokenQ0000000000000009', 'eeeeeeee-1111-2222-3333-444444444444')]);
  const r = await (await s.call('PUT', '/v1/portal/client-data', { company: 'Other', settings: settings(), pages: [{ token: 'PageTokenQ0000000000000009', email: 'x@example.com', unsub: unsub(2), bills: [] }] }, other)).json();
  assert.equal(r.contacts, 1);
  await s.call('POST', '/v1/portal/notices/on-my-way', { tokens: ['PageTokenQ0000000000000009'] }, other);
  assert.equal(s.emails.length, 2);
  await s.call('POST', '/v1/portal/notices/on-my-way', { refs: [REF_B] }, key);       // client 2's token now belongs to Other
  assert.equal(s.emails.length, 2);
});

test('payment reminders: on time, during the day, once per stage; never for paid, autopay before the charge, stale data or a recent manual reminder', async (t) => {
  const s = await boot(); t.after(s.close);
  const bill = (n, extra = {}) => ({ number: `INV-${n}`, label: 'Storm Dec 5', status: 'Due', due: 'Due Dec 11, 2026', dueDate: '2026-12-11', amountMinor: 12500, currency: 'USD', ...extra });
  const pages = [contact(TOKEN_A, 1, { bills: [bill(1), bill(2, { status: 'Paid' }), bill(3, { autopay: true }), bill(4, { lastReminderAt: T0 - 2 * DAY }),
    bill(5, { dueDate: '2026-12-08', due: 'Due Dec 8, 2026', payURL: 'https://buy.stripe.com/abc' })] })];
  const { key } = await setup(s, { pages });
  // T0 is Tuesday Dec 8, 9:00 AM in Chicago: INV-1 (due Dec 11) gets "due soon", INV-5 "due today".
  s.clock.set(T0 - 2 * 3_600_000);                                                // 7 AM: too early
  await tick(s);
  assert.equal(s.emails.length, 0);
  s.clock.set(T0 + 10 * MIN);
  await setup(s, { key, pages });                                                   // the app's data is fresh
  await tick(s);
  assert.deepEqual(s.emails.map((e) => e.subject).sort(), ['Invoice INV-1 is due soon', 'Invoice INV-5 is due today']);
  const due = s.emails.find((e) => e.subject.includes('INV-5'));
  assert.ok(due.html.includes('https://buy.stripe.com/abc') && due.html.includes('Pay now'));
  assert.ok(due.text.includes('Amount: $125.00'));
  const soon = s.emails.find((e) => e.subject.includes('INV-1'));
  assert.ok(soon.html.includes(`https://ridge.example/c/${TOKEN_A}#invoices`));      // no pay link: the invoices list
  // Later the same day, and the day after: no repeats.
  s.clock.advance(3 * 3_600_000);
  await tick(s);
  s.clock.advance(DAY);
  await setup(s, { key, pages });
  await tick(s);
  assert.equal(s.emails.length, 2);
  // Dec 18: INV-1 7 days late, INV-3 (autopay, no charge record here) too, INV-4's manual reminder was long ago.
  s.clock.set(T0 + 10 * DAY + 10 * MIN);
  await setup(s, { key, pages });
  await tick(s);
  assert.deepEqual(s.emails.slice(2).map((e) => e.subject).sort(), ['Invoice INV-1 is 7 days past due', 'Invoice INV-3 is 7 days past due', 'Invoice INV-4 is 7 days past due', 'Invoice INV-5 is 7 days past due']);
  // Data the app has not refreshed for over three days: no reminders (a payment may not have reached us).
  s.clock.set(T0 + 17 * DAY + 10 * MIN);
  await tick(s);
  assert.equal(s.emails.length, 6);
  const log = (await (await s.call('GET', '/v1/portal/notices/log', undefined, key)).json()).entries;
  assert.ok(log.every((e) => e.kind === 'reminder' && e.status === 'sent' && e.invoice && e.stage));
});

test('autopay invoices wait for the card charge; caps hold reports for later and drop nothing silently', async (t) => {
  const s = await boot({ companyEmailDailyCap: 1 }); t.after(s.close);
  const PAY = 'PayToken0000000000000001';
  const pages = [contact(TOKEN_A, 1, { bills: [{ number: 'INV-9', label: 'Installment', status: 'Overdue', due: 'Due Dec 1, 2026', dueDate: '2026-12-01', autopay: true, payURL: `/p/${PAY}` }] })];
  const { key } = await setup(s, { pages });
  const company = Object.keys(s.state().companies)[0];
  s.state().stripe = { invoices: { [PAY]: { owner: company, autopay: true, paid: false } }, charges: {} };
  await tick(s);
  assert.equal(s.emails.length, 0);                                                // the saved card was not tried yet
  s.state().stripe.charges[PAY] = { attempts: 1 };
  s.clock.advance(31 * MIN);
  await tick(s);
  assert.equal(s.emails.length, 1);
  assert.equal(s.emails[0].subject, 'Invoice INV-9 is 7 days past due');
  assert.ok(s.emails[0].html.includes(`https://ridge.example/p/${PAY}`));            // the card page, made absolute
  // The business's one email for today is used: a report waits and goes the next day.
  const now = s.clock.now();
  await s.call('PUT', '/v1/portal/history', { visits: [visit(1, REF_A, { at: now - 30 * MIN, doneAt: now, weather: 'x' })] }, key);
  s.clock.advance(5 * MIN);
  await tick(s);
  assert.equal(s.emails.length, 1);
  s.clock.advance(DAY);
  await setup(s, { key, pages: [contact(TOKEN_A, 1)] });
  await tick(s);
  assert.equal(s.emails.length, 2);
  assert.ok(s.emails[1].subject.startsWith('Service report'));
});

test('a failed send is retried and counted only when it goes; the email HTML escapes what clients typed', async (t) => {
  let failing = true;
  const s = await boot({}, { fail: () => failing }); t.after(s.close);
  const { key } = await setup(s, { pages: [contact(TOKEN_A, 1, { label: '14 Elm <b>Ave</b>' })] });
  const r1 = await (await s.call('POST', '/v1/portal/notices/on-my-way', { refs: [REF_A] }, key)).json();
  assert.equal(r1.sent, 0);
  failing = false;
  const r2 = await (await s.call('POST', '/v1/portal/notices/on-my-way', { refs: [REF_A] }, key)).json();
  assert.equal(r2.sent, 1);
  assert.equal(s.emails.length, 1);
  const html = emailHtml({ company: 'A & B', heading: '<script>', lines: ['"x"'], facts: [['k', '<v>']], photos: [], footer: [{ text: 'u', href: 'https://x/u/1?a=1&b=2' }] },
    (v) => String(v).replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c])));
  assert.ok(!html.includes('<script>') && html.includes('&lt;script&gt;') && html.includes('A &amp; B') && html.includes('a=1&amp;b=2'));
  const status = await (await s.call('GET', '/v1/portal/notices/status', undefined, key)).json();
  assert.equal(status.sentToday, 1);
});
