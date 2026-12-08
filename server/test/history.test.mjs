import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { jpegSize, stripJpegMetadata, MAX_VISITS, SHOWN_VISITS, createFileStore } from '../history.mjs';

// Phase 6 client page: service history with photos, invoices with PDFs, quotes and request history. Photos are only
// ever shown on their own property's page, of their own business, and never while hidden or while sharing is off.

import { T0, TOKEN_A, TOKEN_B, TOKEN_X, REF_A, REF_B, VISIT, PHOTO, fakeJpeg, boot, site, visit } from './phase6-helpers.mjs';

async function twoPages(s) {
  const key = await s.register();
  assert.equal((await s.publish(key, [site(TOKEN_A, REF_A), site(TOKEN_B, REF_B)])).status, 200);
  return key;
}
const putPhoto = (s, key, id, ref, v, kind, body = fakeJpeg()) => s.call('PUT', `/v1/portal/photos/${id}?ref=${ref}&visit=${v}&kind=${kind}`, body, key, { 'content-type': 'image/jpeg' });

test('jpeg size and metadata stripping: GPS and EXIF never reach a client', () => {
  const j = fakeJpeg(1280, 960);
  assert.deepEqual(jpegSize(j), { width: 1280, height: 960 });
  assert.ok(j.toString('latin1').includes('GPSLatitude'));
  const clean = stripJpegMetadata(j);
  assert.ok(!clean.toString('latin1').includes('GPSLatitude'));
  assert.ok(!clean.toString('latin1').includes('Exif'));
  assert.deepEqual(jpegSize(clean), { width: 1280, height: 960 });          // the picture itself is untouched
  assert.ok(clean.toString('latin1').includes('JFIF'));
  assert.equal(jpegSize(Buffer.from('%PDF-1.4 not a jpeg')), null);
  assert.equal(jpegSize(Buffer.from([0xff, 0xd8, 0xff, 0xe0, 0, 2, 0xff, 0xda])), null);
  assert.equal(stripJpegMetadata(Buffer.from('hello')), null);
});

test('history goes on the property page with photos; uploads need the visit, a real JPEG and a sane size', async (t) => {
  const s = await boot(); t.after(s.close);
  const key = await twoPages(s);
  const put = await (await s.call('PUT', '/v1/portal/history', { timeZone: 'America/Chicago', sharePhotos: true, visits: [visit(1, REF_A), visit(2, REF_A, { status: 'skipped', reason: 'Gate locked' }),
    visit(3, 'cccccccc-1111-2222-3333-444444444444')] }, key)).json();
  assert.equal(put.stored, 2);
  assert.equal(put.ignored, 1);                                               // a property with no page of this business
  assert.deepEqual(put.needPhotos.sort(), [PHOTO(11), PHOTO(12), PHOTO(21), PHOTO(22)].sort());

  assert.equal((await putPhoto(s, key, PHOTO(11), REF_A, VISIT(1), 'before')).status, 200);
  assert.equal((await putPhoto(s, key, PHOTO(12), REF_A, VISIT(1), 'after')).status, 200);
  assert.equal((await putPhoto(s, key, PHOTO(99), REF_A, VISIT(1), 'after')).status, 404);           // not listed on the visit
  assert.equal((await putPhoto(s, key, PHOTO(21), REF_B, VISIT(2), 'before')).status, 404);          // wrong property
  assert.equal((await putPhoto(s, key, PHOTO(21), REF_A, VISIT(2), 'before', Buffer.from('%PDF-1.4'))).status, 415);
  assert.equal((await putPhoto(s, key, PHOTO(21), REF_A, VISIT(2), 'before', fakeJpeg(4032, 3024))).status, 400);  // not downscaled
  assert.equal((await putPhoto(s, key, PHOTO(21), REF_A, VISIT(2), 'damage')).status, 400);         // only before and after
  assert.equal((await putPhoto(s, key, PHOTO(21), REF_A, VISIT(2), 'before', fakeJpeg(1280, 960, { fill: 700_000 }))).status, 413);
  assert.equal((await putPhoto(s, undefined, PHOTO(21), REF_A, VISIT(2), 'before')).status, 401);

  const html = await (await fetch(`${s.base}/c/${TOKEN_A}`)).text();
  assert.ok(html.includes('id="history"'));
  assert.ok(html.includes('Plow driveway, Shovel walks'));
  assert.ok(html.includes('4.5 in'));
  assert.ok(html.includes('Rock salt 150 lb'));
  assert.ok(html.includes('NWS grid estimate 2.3 in'));
  assert.ok(html.includes('Sam, Jo'));                                         // first names only
  assert.ok(!html.includes('Ortiz'));
  assert.ok(html.includes('Not serviced') && html.includes('Gate locked'));
  assert.ok(html.includes('Tue, Dec 8 · 8:00 AM–8:30 AM'));                    // business time zone, from the app
  assert.ok(html.includes(`/c/${TOKEN_A}/photo/${PHOTO(11)}.jpg`) && html.includes('alt="Before photo, Tue, Dec 8"'));
  assert.ok(html.includes('loading="lazy"'));
  assert.ok(!html.includes(PHOTO(21)));                                        // never uploaded: no broken image
  const other = await (await fetch(`${s.base}/c/${TOKEN_B}`)).text();
  assert.ok(!other.includes('id="history"'));                                  // the other property has no history

  const img = await fetch(`${s.base}/c/${TOKEN_A}/photo/${PHOTO(11)}.jpg`);
  assert.equal(img.status, 200);
  assert.equal(img.headers.get('content-type'), 'image/jpeg');
  assert.equal(img.headers.get('referrer-policy'), 'no-referrer');
  const bytes = Buffer.from(await img.arrayBuffer());
  assert.ok(!bytes.toString('latin1').includes('GPS'));                        // stored without its metadata
  assert.deepEqual(jpegSize(bytes), { width: 1280, height: 960 });
});

test('photo access is isolated: other properties, other businesses, wrong and old tokens all get 404', async (t) => {
  const s = await boot(); t.after(s.close);
  const key = await twoPages(s);
  const keyX = await s.register();
  assert.equal((await s.publish(keyX, [site(TOKEN_X, REF_A)])).status, 200);   // the same site id in another business
  await s.call('PUT', '/v1/portal/history', { visits: [visit(1, REF_A)] }, key);
  assert.equal((await putPhoto(s, key, PHOTO(12), REF_A, VISIT(1), 'after')).status, 200);
  const url = (token) => `${s.base}/c/${token}/photo/${PHOTO(12)}.jpg`;
  assert.equal((await fetch(url(TOKEN_A))).status, 200);
  assert.equal((await fetch(url(TOKEN_B))).status, 404);                       // another property of the same business
  assert.equal((await fetch(url(TOKEN_X))).status, 404);                       // another business, same site id
  assert.equal((await fetch(url('PageTokenZ0000000000000009'))).status, 404);
  assert.equal((await fetch(url('short'))).status, 404);
  assert.equal((await fetch(`${s.base}/c/${TOKEN_A}/photo/..%2F..%2Fportal.json.jpg`)).status, 404);
  assert.equal((await fetch(`${s.base}/c/${TOKEN_A}/photo/${PHOTO(12)}.jpg`, { method: 'POST' })).status, 405);
  // The other business cannot overwrite or attach to this business's photo, nor see its history.
  await s.call('PUT', '/v1/portal/history', { visits: [visit(1, REF_A)] }, keyX);
  assert.equal((await putPhoto(s, keyX, PHOTO(12), REF_A, VISIT(1), 'after')).status, 403);
  assert.ok(!(await (await fetch(`${s.base}/c/${TOKEN_X}`)).text()).includes(PHOTO(12)));
  // Deleting the page takes its access away at once.
  await s.call('DELETE', '/v1/portal/snapshot', { tokens: [TOKEN_A] }, key);
  assert.equal((await fetch(url(TOKEN_A))).status, 404);
});

test('hidden visits, photo sharing off, crew phones and the visit limit', async (t) => {
  const s = await boot(); t.after(s.close);
  const key = await twoPages(s);
  await s.call('PUT', '/v1/portal/history', { visits: [visit(1, REF_A), visit(2, REF_A)] }, key);
  await putPhoto(s, key, PHOTO(12), REF_A, VISIT(1), 'after');
  await putPhoto(s, key, PHOTO(22), REF_A, VISIT(2), 'after');
  // The office hides visit 2: off the page, and its photo is no longer served.
  await s.call('PUT', '/v1/portal/history', { visits: [visit(2, REF_A, { hidden: true })] }, key);
  let html = await (await fetch(`${s.base}/c/${TOKEN_A}`)).text();
  assert.ok(!html.includes(PHOTO(22)));
  assert.equal((await fetch(`${s.base}/c/${TOKEN_A}/photo/${PHOTO(22)}.jpg`)).status, 404);
  // A crew phone sending the same visit again cannot unhide it.
  const crewKey = (await (await s.call('POST', '/v1/portal/crew-keys', { label: 'sam' }, key)).json()).key;
  assert.equal((await s.call('PUT', '/v1/portal/history', { visits: [visit(2, REF_A, { hidden: false })], sharePhotos: true }, crewKey)).status, 200);
  assert.equal((await fetch(`${s.base}/c/${TOKEN_A}/photo/${PHOTO(22)}.jpg`)).status, 404);
  // Crew keys may send history and photos, not invoices, client data or the queue.
  assert.equal((await s.call('PUT', '/v1/portal/client-data', { pages: [] }, crewKey)).status, 403);
  assert.equal((await s.call('GET', '/v1/portal/notices/reports', undefined, crewKey)).status, 403);
  assert.equal((await s.call('PUT', '/v1/portal/invoice-pdf?number=INV-1', Buffer.from('%PDF-1.4 x'), crewKey, { 'content-type': 'application/pdf' })).status, 403);
  // Sharing photos off: no photos on the page and none served, history still shown.
  await s.call('PUT', '/v1/portal/history', { sharePhotos: false, visits: [] }, key);
  html = await (await fetch(`${s.base}/c/${TOKEN_A}`)).text();
  assert.ok(html.includes('id="history"'));
  assert.ok(!html.includes('/photo/'));
  assert.equal((await fetch(`${s.base}/c/${TOKEN_A}/photo/${PHOTO(12)}.jpg`)).status, 404);
  // Only the last visits of a property are kept; a visit that drops off takes its photos.
  await s.call('PUT', '/v1/portal/history', { sharePhotos: true, visits: Array.from({ length: MAX_VISITS + 3 }, (_, i) => visit(i + 1, REF_A, { photos: [], hidden: i === 1 })) }, key);
  const kept = s.state().history[await keyCompany(s, key)][REF_A];
  assert.equal(kept.length, MAX_VISITS);
  assert.equal(kept[0].id, VISIT(1));
  html = await (await fetch(`${s.base}/c/${TOKEN_A}`)).text();
  assert.equal(html.split('class="visit"').length - 1, SHOWN_VISITS);         // the newest ten shown, visit 2 still hidden
  assert.ok(!html.includes('Tue, Dec 8 · 1:00 PM'));
  assert.equal(Object.values(s.state().files).filter((f) => f.kind === 'photo').length, 0);
});

async function keyCompany(s, key) {
  const st = s.state();
  return Object.keys(st.companies).find((id) => Object.values(st.snapshots).some((p) => p.owner === id && p.ref === REF_A && p.label === '14 Elm Ave'));
}

test('photo storage caps: a business over its share loses its oldest photos, the server never fills up', async (t) => {
  const one = fakeJpeg().length;
  const s = await boot({ photoBusinessBytes: one * 2 + 10, photoTotalBytes: one * 3 + 10 }); t.after(s.close);
  const key = await twoPages(s);
  await s.call('PUT', '/v1/portal/history', { visits: [visit(1, REF_A), visit(2, REF_A)] }, key);
  for (const [id, v] of [[PHOTO(11), 1], [PHOTO(12), 1], [PHOTO(21), 2]]) {
    s.clock.advance(1000);
    assert.equal((await putPhoto(s, key, id, REF_A, VISIT(v), id === PHOTO(11) || id === PHOTO(21) ? 'before' : 'after')).status, 200);
  }
  const ids = Object.values(s.state().files).map((f) => f.id).sort();
  assert.deepEqual(ids, [PHOTO(12), PHOTO(21)].sort());                       // the oldest went
  const keyX = await s.register();
  await s.publish(keyX, [site(TOKEN_X, REF_A)]);
  await s.call('PUT', '/v1/portal/history', { visits: [visit(5, REF_A), visit(6, REF_A)] }, keyX);
  assert.equal((await putPhoto(s, keyX, PHOTO(51), REF_A, VISIT(5), 'before')).status, 200);
  assert.equal((await putPhoto(s, keyX, PHOTO(61), REF_A, VISIT(6), 'before')).status, 507);   // the server is full: refused, nothing evicted elsewhere
  assert.equal(Object.values(s.state().files).length, 3);
});

test('files on disk: one folder per business, removed with the business', async (t) => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'ridge-files-'));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  const store = createFileStore(dir);
  store.put('abc', 'x.jpg', Buffer.from('hi'));
  assert.equal(store.get('abc', 'x.jpg').toString(), 'hi');
  store.put('', 'y.jpg', Buffer.from('owner'));
  assert.ok(fs.existsSync(path.join(dir, '_owner', 'y.jpg')));
  store.delOwner('abc');
  assert.equal(store.get('abc', 'x.jpg'), null);
  const s = await boot({ filesDir: dir }); t.after(s.close);
  const key = await twoPages(s);
  await s.call('PUT', '/v1/portal/history', { visits: [visit(1, REF_A)] }, key);
  assert.equal((await putPhoto(s, key, PHOTO(11), REF_A, VISIT(1), 'before')).status, 200);
  const company = Object.keys(s.state().companies)[0];
  assert.ok(fs.existsSync(path.join(dir, company, `${PHOTO(11)}.jpg`)));
  await s.call('DELETE', '/v1/portal/companies/me', undefined, key);
  assert.ok(!fs.existsSync(path.join(dir, company)));
});

test('client data: invoices with Pay and PDF, quotes with their links, pages made for clients without one', async (t) => {
  const s = await boot(); t.after(s.close);
  const key = await twoPages(s);
  const NEW = 'PageTokenN0000000000000004';
  const body = { company: 'Ridge Plow', timeZone: 'America/Chicago', settings: { sharePhotos: true }, pages: [
    { token: TOKEN_A, ref: REF_A, label: '14 Elm Ave', bills: [
      { number: 'INV-0042', label: 'Storm Dec 5', status: 'Due', due: 'Due Dec 21, 2026', dueDate: '2026-12-21', amountMinor: 12500, currency: 'USD', payURL: '/p/PayToken0000000000000001' },
      { number: 'INV-0040', label: 'Storm Nov 20', status: 'Paid', due: '', amountMinor: 9000, currency: 'USD' }],
      quotes: [{ token: 'QuoteToken00000000000001', number: 'Q-0012', label: 'Seasonal plowing and salting', total: '$1,400.00', status: 'open', validUntil: 'Jan 5, 2027' },
        { token: 'QuoteToken00000000000002', number: 'Q-0009', label: 'Last winter', total: '$1,200.00', status: 'accepted' },
        { token: 'QuoteToken00000000000003', number: 'Q-0008', label: 'Declined one', total: '$900.00', status: 'declined' }] },
    { token: NEW, ref: 'dddddddd-1111-2222-3333-444444444444', label: '3 Pine Ct', bills: [] },
    { token: TOKEN_X, ref: REF_A, label: 'x', bills: [{ number: 'bad', status: 'Maybe' }] },
  ] };
  const res = await (await s.call('PUT', '/v1/portal/client-data', body, key)).json();
  assert.deepEqual([res.stored, res.made, res.ignored], [2, 1, 1]);
  assert.equal((await s.call('PUT', '/v1/portal/invoice-pdf?number=INV-0042', Buffer.from('%PDF-1.4 invoice'), key, { 'content-type': 'application/pdf' })).status, 200);
  assert.equal((await s.call('PUT', '/v1/portal/invoice-pdf?number=INV-0041', Buffer.from('<html>'), key, { 'content-type': 'application/pdf' })).status, 415);
  const html = await (await fetch(`${s.base}/c/${TOKEN_A}`)).text();
  assert.ok(html.includes('$125.00') && html.includes('Pay now') && html.includes('/p/PayToken0000000000000001'));
  assert.ok(html.includes(`/c/${TOKEN_A}/invoice/INV-0042.pdf`));
  assert.ok(!html.includes('INV-0040.pdf'));                                    // no PDF stored for it
  assert.ok(html.includes('Q-0012') && html.includes('/q/QuoteToken00000000000001') && html.includes('Review and sign'));
  assert.ok(html.includes('/q/QuoteToken00000000000002/copy') && html.includes('Signed copy'));
  assert.ok(!html.includes('Q-0008'));                                          // declined quotes are not listed
  assert.ok(html.includes('<nav class="chips"'));
  const pdf = await fetch(`${s.base}/c/${TOKEN_A}/invoice/INV-0042.pdf`);
  assert.equal(pdf.status, 200);
  assert.equal(pdf.headers.get('content-type'), 'application/pdf');
  assert.match(pdf.headers.get('content-disposition'), /attachment; filename="invoice-INV-0042.pdf"/);
  assert.equal((await fetch(`${s.base}/c/${TOKEN_B}/invoice/INV-0042.pdf`)).status, 404);      // not on that page
  assert.equal((await fetch(`${s.base}/c/${NEW}`)).status, 200);                              // a quiet page for the new client
  // A storm snapshot later keeps the quotes.
  await s.publish(key, [site(TOKEN_A, REF_A, { status: 'planned' })]);
  assert.ok((await (await fetch(`${s.base}/c/${TOKEN_A}`)).text()).includes('Q-0012'));
  // A quote signed on its page shows as signed here at once.
  s.state().quotes = { QuoteToken00000000000001: { owner: Object.keys(s.state().companies)[0], decision: { decision: 'accepted' } } };
  const after = await (await fetch(`${s.base}/c/${TOKEN_A}`)).text();
  assert.ok(!after.includes('Review and sign'));
  // Another business's quote with the same token does not change anything.
  s.state().quotes = { QuoteToken00000000000001: { owner: 'f'.repeat(24), decision: { decision: 'accepted' } } };
  assert.ok((await (await fetch(`${s.base}/c/${TOKEN_A}`)).text()).includes('Review and sign'));
});

test('service requests show their history: sent, then accepted or declined with the answer and time', async (t) => {
  const s = await boot(); t.after(s.close);
  const key = await twoPages(s);
  await s.call('PUT', '/v1/portal/client-data', { company: 'Ridge Plow', timeZone: 'America/Chicago', pages: [] }, key);
  const form = (p, f) => fetch(`${s.base}/c/${TOKEN_A}/${p}`, { method: 'POST', body: new URLSearchParams(f), redirect: 'manual' });
  assert.equal((await form('request', { kind: 'urgent', reason: 'medical', note: 'Nurse at 9' })).status, 303);
  s.clock.advance(60_000);
  assert.equal((await form('request', { kind: 'skip' })).status, 303);
  const list = await (await s.call('GET', '/v1/portal/requests', undefined, key)).json();
  const urgent = list.requests.find((r) => r.kind === 'urgent');
  s.clock.advance(20 * 60_000);
  await s.call('POST', '/v1/portal/decisions', { id: urgent.id, status: 'accepted', message: 'Sam is on the way' }, key);
  const html = await (await fetch(`${s.base}/c/${TOKEN_A}`)).text();
  assert.ok(html.includes('id="requests"'));
  assert.ok(html.includes('Sent <time') && html.includes('Dec 8, 9:00 AM'));
  assert.ok(html.includes('Accepted <time') && html.includes('Dec 8, 9:21 AM'));
  assert.ok(html.includes('Sam is on the way'));
  assert.ok(html.includes('Your note: Nurse at 9'));
  assert.ok(html.includes('Waiting for an answer'));                             // the skip request
  assert.ok(html.indexOf('Skip my property') < html.indexOf('I need to get out soon'));   // newest first
});
