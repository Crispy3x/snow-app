// Shared by the phase 6 tests (history.test.mjs, notices.test.mjs): a server with a fake clock and a fake email provider,
// and sample pages, visits and photos. No tests in this file.
import assert from 'node:assert/strict';
import { createFullServer } from '../app.mjs';
import { loadConfig } from '../server.mjs';
import { loadPortalConfig } from '../portal.mjs';
import { noticeKeyFrom } from '../notices.mjs';

export const T0 = Date.UTC(2026, 11, 8, 15, 0, 0);
export const DAY = 86_400_000;
export const TOKEN_A = 'PageTokenA0000000000000001';
export const TOKEN_B = 'PageTokenB0000000000000002';
export const TOKEN_X = 'PageTokenX0000000000000003';        // another business
export const REF_A = 'aaaaaaaa-1111-2222-3333-444444444444';
export const REF_B = 'bbbbbbbb-1111-2222-3333-444444444444';
export const VISIT = (n) => `${String(n).padStart(8, '0')}-0000-4000-8000-000000000000`;
export const PHOTO = (n) => n.toString(16).padStart(32, '0');

/** A small JPEG-shaped file: SOI, JFIF, an EXIF block with a GPS marker, a frame header with the size, image data, EOI. */
export function fakeJpeg(width = 1280, height = 960, { exif = true, fill = 200 } = {}) {
  const seg = (marker, payload) => Buffer.concat([Buffer.from([0xff, marker]), Buffer.from([(payload.length + 2) >> 8, (payload.length + 2) & 255]), payload]);
  const sof = Buffer.from([8, height >> 8, height & 255, width >> 8, width & 255, 3, 1, 0x11, 0, 2, 0x11, 1, 3, 0x11, 1]);
  return Buffer.concat([
    Buffer.from([0xff, 0xd8]),
    seg(0xe0, Buffer.from('JFIF\0\x01\x01\0\0\x01\0\x01\0\0', 'latin1')),
    ...(exif ? [seg(0xe1, Buffer.from('Exif\0\0GPSLatitude 44.9778 GPSLongitude -93.2650', 'latin1'))] : []),
    seg(0xc0, sof),
    seg(0xda, Buffer.from([3, 1, 0, 2, 0x11, 3, 0x11, 0, 0x3f, 0])),
    Buffer.alloc(fill, 0x55),
    Buffer.from([0xff, 0xd9]),
  ]);
}

export async function boot(extra = {}, { fail = () => false } = {}) {
  let t = T0;
  const clock = { now: () => t, set: (v) => { t = v; }, advance: (ms) => { t += ms; } };
  const emails = [];
  const fakeFetch = async (url, init) => { const m = JSON.parse(init.body); if (fail(m)) return { ok: false, json: async () => ({}) }; emails.push(m); return { ok: true, json: async () => ({}) }; };
  const pc = { ...loadPortalConfig({}), ownerTokens: ['owner-token'], appTokens: ['fake-app-token'], resendKey: 're_test', fromEmail: 'Ridge <crew@example.com>',
    publicUrl: 'https://ridge.example', noticeKey: noticeKeyFrom({ NOTICE_KEY: 'test-notice-key' }), ...extra };
  const server = createFullServer({ ...loadConfig({}), tokens: ['owner-token'], googleKey: 'k' }, pc, { portal: { now: clock.now, log: () => {}, fetch: fakeFetch, timers: false } });
  await new Promise((r) => server.listen(0, r));
  const base = `http://127.0.0.1:${server.address().port}`;
  const call = (method, p, body, auth, headers = {}) => fetch(base + p, { method, redirect: 'manual',
    headers: { ...(auth ? { authorization: `Bearer ${auth}` } : {}), 'content-type': 'application/json', ...headers },
    body: body === undefined ? undefined : Buffer.isBuffer(body) ? body : JSON.stringify(body) });
  const register = async () => (await (await call('POST', '/v1/portal/companies', {}, 'fake-app-token')).json()).key;
  const publish = (key, sites) => call('PUT', '/v1/portal/snapshot', { company: 'Ridge Plow', storm: { id: 'storm-1', name: 'Dec 8 storm', expected: '4 in' }, sites }, key);
  const close = () => { server.closeAllConnections(); server.close(); };
  return { base, clock, call, register, publish, close, server, emails, state: () => server.portal._state() };
}

export const site = (token, ref, extra = {}) => ({ token, ref, label: token === TOKEN_A ? '14 Elm Ave' : '9 Oak St', status: 'notExpected', detail: '', canRequest: true, ...extra });
export const visit = (n, ref, extra = {}) => ({ id: VISIT(n), ref, at: T0 - n * 3_600_000, doneAt: T0 - n * 3_600_000 + 1_800_000, status: 'done',
  services: ['Plow driveway', 'Shovel walks'], depthInches: 4.5, materials: 'Rock salt 150 lb', weather: '28°F, Light Snow, KMSP 6.2 mi · NWS grid estimate 2.3 in',
  crew: ['Sam Ortiz', 'Jo Lee'], photos: [{ id: PHOTO(n * 10 + 1), kind: 'before' }, { id: PHOTO(n * 10 + 2), kind: 'after' }], ...extra });


export const unsub = (n) => `Unsub${String(n).padStart(19, '0')}`;
void assert;
