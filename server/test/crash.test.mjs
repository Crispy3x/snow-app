import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { createFullServer } from '../app.mjs';
import { loadConfig } from '../server.mjs';
import { loadPortalConfig } from '../portal.mjs';
import { loadAiConfig } from '../ai.mjs';
import { loadFeedbackConfig } from '../feedback.mjs';
import { loadCrashConfig, cleanCrash, crashSignature, crashEmail, crashEmailProblem, createCrash } from '../crash.mjs';

const APP = 'app-token-built-into-the-app';
const ENV = { PORTAL_APP_TOKENS: APP, API_TOKENS: 'owner-token', SUPPORT_EMAIL: 'support@ridgelineops.app', RESEND_API_KEY: 'RESEND-SECRET', FROM_EMAIL: 'app@ridgelineops.app' };

async function boot(env = ENV, deps = {}) {
  let t = Date.UTC(2026, 11, 7, 15, 0, 0);
  const clock = { now: () => t, advance: (ms) => { t += ms; } };
  const emails = [];
  const logs = [];
  const fakeFetch = deps.fetch ?? (async (url, init) => { emails.push({ url, init, body: JSON.parse(init.body) }); return { ok: true, status: 200 }; });
  const server = createFullServer({ ...loadConfig({}), tokens: ['owner-token'] }, { ...loadPortalConfig({}), ownerTokens: ['owner-token'], appTokens: [APP] },
    { crash: { now: clock.now, fetch: fakeFetch, log: (l) => logs.push(l) } }, loadAiConfig({}), loadFeedbackConfig({}), loadCrashConfig(env));
  await new Promise((r) => server.listen(0, r));
  const base = `http://127.0.0.1:${server.address().port}`;
  const post = (body, token = APP, raw) => fetch(`${base}/v1/crash`, {
    method: 'POST', headers: { 'content-type': 'application/json', ...(token ? { authorization: `Bearer ${token}` } : {}) },
    body: raw ?? JSON.stringify(body),
  });
  const close = () => { server.closeAllConnections(); server.close(); };
  return { base, post, close, clock, emails, logs, server };
}

const DIAG = { callStackTree: { callStacks: [{ threadAttributed: true, callStackRootFrames: [{ binaryName: 'RidgelineOps', address: 4295033412, offsetIntoBinaryTextSegment: 4294967296 }] }] }, diagnosticMetaData: { appVersion: '1.5' } };
const good = (over = {}) => ({
  deviceId: '3F2504E0-4F89-11D3-9A0C-0305E82C3301', kind: 'crash', summary: 'EXC_BAD_ACCESS (SIGSEGV), Namespace SIGNAL, Code 11',
  appVersion: '1.5 (110)', osVersion: 'iPhone OS 17.4 (21E219)', deviceModel: 'iPhone15,2', occurredAt: '2026-12-07T14:59:00Z',
  topFrames: ['RidgelineOps +0x10244', 'SwiftUI +0x100', 'RidgelineOps +0x1000'], diagnostic: DIAG,
  ...over,
});

test('needs an app token, an owner token or a business key', async (t) => {
  const s = await boot(); t.after(s.close);
  assert.equal((await s.post(good(), null)).status, 401);
  assert.equal((await s.post(good(), 'wrong')).status, 401);
  assert.equal((await s.post(good(), APP)).status, 202);
  assert.equal((await s.post(good(), 'owner-token')).status, 202);
  const reg = await fetch(`${s.base}/v1/portal/companies`, { method: 'POST', headers: { authorization: `Bearer ${APP}` } });
  const { key } = await reg.json();
  assert.equal((await s.post(good(), key)).status, 202);
  assert.equal((await fetch(`${s.base}/v1/crash`, { headers: { authorization: `Bearer ${APP}` } })).status, 405);
});

test('emails support a short summary with the top frames and the cleaned JSON attached; never the device id', async (t) => {
  const s = await boot(); t.after(s.close);
  const r = await s.post(good());
  assert.equal(r.status, 202);
  const reply = await r.json();
  assert.equal(reply.ok, true);
  assert.match(reply.signature, /^[0-9a-f]{12}$/);
  assert.equal(s.emails.length, 1);
  const { url, init, body } = s.emails[0];
  assert.equal(url, 'https://api.resend.com/emails');
  assert.equal(init.headers.authorization, 'Bearer RESEND-SECRET');
  assert.deepEqual(body.to, ['support@ridgelineops.app']);
  assert.equal(body.subject, '[Crash] Crash in 1.5 (110): EXC_BAD_ACCESS (SIGSEGV), Namespace SIGNAL, Code 11');
  assert.match(body.text, /App version: 1\.5 \(110\)/);
  assert.match(body.text, /System: iPhone OS 17\.4/);
  assert.match(body.text, /Device: iPhone15,2/);
  assert.match(body.text, / 0 {2}RidgelineOps \+0x10244\n 1 {2}SwiftUI \+0x100/);
  assert.match(body.text, /App Store Connect/);
  assert.equal(body.attachments.length, 1);
  assert.deepEqual(JSON.parse(Buffer.from(body.attachments[0].content, 'base64').toString()), DIAG);
  assert.ok(!JSON.stringify(body).includes('3F2504E0'), 'the device id is only for the limit');
  assert.ok(s.logs.every((l) => !l.includes('3F2504E0')));
  assert.match(s.logs.at(-1), /^crash: kind=crash sig=[0-9a-f]{12} emailed=1$/);
  const kept = s.server.crash.reports();
  assert.equal(kept.length, 1);
  assert.equal(kept[0].deviceId, undefined);
  assert.equal(kept[0].signature, reply.signature);
});

test('the same crash is emailed once a day; repeats are counted in the next email; a new version emails again', async (t) => {
  const s = await boot(); t.after(s.close);
  for (let i = 0; i < 5; i++) assert.equal((await s.post(good())).status, 202);
  assert.equal(s.emails.length, 1);
  assert.equal(s.server.crash.reports().length, 5, 'every report is kept');
  await s.post(good({ appVersion: '1.6 (120)' }));
  assert.equal(s.emails.length, 2, 'the same stack in a new version is news');
  await s.post(good({ kind: 'hang', summary: 'Hang of 3 sec' }));
  assert.equal(s.emails.length, 3);
  s.clock.advance(25 * 3_600_000);
  await s.post(good());
  assert.equal(s.emails.length, 4);
  assert.match(s.emails[3].body.text, /Also seen 4 more times since the last email about it\./);
});

test('CRASH_EMAIL_DAILY_CAP caps emails a day; reports are still accepted and kept', async (t) => {
  const s = await boot({ ...ENV, CRASH_EMAIL_DAILY_CAP: '2' }); t.after(s.close);
  for (let i = 0; i < 4; i++) assert.equal((await s.post(good({ topFrames: [`RidgelineOps +0x${i}`] }))).status, 202);
  assert.equal(s.emails.length, 2);
  assert.equal(s.server.crash.reports().length, 4);
  s.clock.advance(24 * 3_600_000);
  await s.post(good({ topFrames: ['RidgelineOps +0x3'] }));
  assert.equal(s.emails.length, 3, 'a new day');
  assert.match(s.emails[2].body.text, /Also seen 1 more time since/);
});

test('refuses bad input and bodies over CRASH_MAX_BODY_BYTES', async (t) => {
  const s = await boot({ ...ENV, CRASH_MAX_BODY_BYTES: '20000' }); t.after(s.close);
  assert.equal((await s.post(null, APP, 'not json')).status, 400);
  assert.equal((await s.post([])).status, 400);
  assert.equal((await s.post(good({ deviceId: 'x' }))).status, 400);
  assert.equal((await s.post(good({ kind: 'explosion' }))).status, 400);
  assert.equal((await s.post(good({ topFrames: 'RidgelineOps' }))).status, 400);
  assert.equal((await s.post(good({ diagnostic: [1, 2] }))).status, 400);
  const big = await s.post(good({ diagnostic: { pad: 'x'.repeat(30_000) } }));
  assert.equal(big.status, 413);
  assert.equal(s.emails.length, 0);
});

test('rate limits per device and for the whole server, reset the next day', async (t) => {
  const s = await boot({ ...ENV, CRASH_PER_DEVICE_DAY: '3', CRASH_DAILY_CAP: '5' }); t.after(s.close);
  for (let i = 0; i < 3; i++) assert.equal((await s.post(good())).status, 202);
  assert.equal((await s.post(good())).status, 429);
  assert.equal((await s.post(good({ deviceId: 'other-device-1' }))).status, 202);
  assert.equal((await s.post(good({ deviceId: 'other-device-2' }))).status, 202);
  assert.equal((await s.post(good({ deviceId: 'other-device-3' }))).status, 429, 'the whole server');
  s.clock.advance(24 * 3_600_000);
  assert.equal((await s.post(good())).status, 202);
});

test('without email settings reports are kept, not emailed, and the app is told it worked', async (t) => {
  const s = await boot({ PORTAL_APP_TOKENS: APP }); t.after(s.close);
  assert.equal((await s.post(good())).status, 202);
  assert.equal(s.emails.length, 0);
  assert.equal(s.server.crash.reports().length, 1);
  assert.match(crashEmailProblem(loadCrashConfig({})), /SUPPORT_EMAIL, RESEND_API_KEY, FROM_EMAIL/);
  assert.equal(crashEmailProblem(loadCrashConfig(ENV)), '');
});

test('a provider failure still keeps the report, and the next one of that crash tries the email again', async (t) => {
  let fail = true;
  const emails = [];
  const s = await boot(ENV, { fetch: async (url, init) => { if (fail) return { ok: false, status: 500 }; emails.push(JSON.parse(init.body)); return { ok: true, status: 200 }; } });
  t.after(s.close);
  assert.equal((await s.post(good())).status, 202);
  assert.match(s.logs.join('\n'), /crash: provider rejected \(500\)/);
  fail = false;
  await s.post(good());
  assert.equal(emails.length, 1);
});

test('keeps the latest CRASH_KEEP reports for 30 days in CRASH_DATA_FILE, and reads them back after a restart', () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'crash-'));
  const file = path.join(dir, 'sub', 'crashes.json');
  let t = Date.UTC(2026, 11, 7);
  const config = loadCrashConfig({ ...ENV, CRASH_DATA_FILE: file, CRASH_KEEP: '3' });
  const fakeRes = () => ({ writeHead() {}, end() {}, on() {} });
  const c = createCrash(config, { now: () => t, log: () => {} });
  assert.equal(c.reports().length, 0);
  const reqOf = (body) => {
    const listeners = {};
    const req = { method: 'POST', headers: { authorization: `Bearer ${APP}` }, socket: { remoteAddress: '1.2.3.4' }, on(ev, fn) { listeners[ev] = fn; return req; } };
    setImmediate(() => { listeners.data?.(Buffer.from(JSON.stringify(body))); listeners.end?.(); });
    return req;
  };
  return (async () => {
    for (let i = 0; i < 5; i++) { c.handle(reqOf(good({ topFrames: [`F${i}`] })), fakeRes()); await new Promise((r) => setTimeout(r, 20)); }
    assert.equal(c.reports().length, 3);
    assert.deepEqual(c.reports().map((r) => r.topFrames[0]), ['F2', 'F3', 'F4']);
    const again = createCrash(config, { now: () => t, log: () => {} });
    assert.equal(again.reports().length, 3);
    t += 31 * 86_400_000;
    again.handle(reqOf(good()), fakeRes()); await new Promise((r) => setTimeout(r, 20));
    assert.equal(again.reports().length, 1, 'older than 30 days are dropped');
    assert.ok(!fs.readFileSync(file, 'utf8').includes('3F2504E0'));
    fs.rmSync(dir, { recursive: true, force: true });
  })();
});

test('cleanCrash keeps known fields; the signature ignores the device and the time', () => {
  const now = Date.UTC(2026, 11, 7);
  const { value } = cleanCrash(good({ extra: 'dropped', topFrames: [...Array(20).keys()].map((i) => `F${i}\u0007`), occurredAt: 'nonsense', screen: 'Route planner' }), now);
  assert.equal(value.extra, undefined);
  assert.equal(value.topFrames.length, 12);
  assert.equal(value.topFrames[0], 'F0');
  assert.equal(value.occurredAt, new Date(now).toISOString());
  assert.equal(value.screen, 'Route planner');
  const a = cleanCrash(good(), now).value;
  const b = cleanCrash(good({ deviceId: 'another-device', occurredAt: '2026-12-01T00:00:00Z' }), now).value;
  assert.equal(crashSignature(a), crashSignature(b));
  assert.notEqual(crashSignature(a), crashSignature(cleanCrash(good({ topFrames: ['Other +0x1'] }), now).value));
  const { value: exit } = cleanCrash({ deviceId: 'device-1234', kind: 'uncleanExit' }, now);
  assert.equal(exit.summary, 'Unexpected exit');
  assert.equal(exit.appVersion, 'unknown');
  const email = crashEmail(exit, { signature: 'abc', suppressed: 0 }, loadCrashConfig(ENV));
  assert.equal(email.attachments, undefined);
  assert.match(email.text, /\(none in this report\)/);
});

test('the diagnostic JSON is scrubbed on the server too: no emails, phones, tokens, links or odd keys (security review)', async (t) => {
  const { scrubDiagnostic } = await import('../crash.mjs');
  const dirty = {
    callStackTree: DIAG.callStackTree,
    diagnosticMetaData: { appVersion: '1.5', binaryUUID: '2C4E1A9B-1F2D-4F3B-9C3E-0A1B2C3D4E5F', note: 'owner bob@example.com 612-555-0142' },
    leaked: ['https://example.com/c/AbCdEfGhIjKlMnOpQrStUv?x=1', 'sk-ant-api03-abcdefghijklmnop', 'eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.c2lnbmF0dXJlMTIz', 'Z'.repeat(40)],
    'bad\nkey': 1,
    long: 'x'.repeat(5000),
  };
  const clean = scrubDiagnostic(dirty);
  const text = JSON.stringify(clean);
  for (const bad of ['bob@example.com', '612-555-0142', 'https://', 'sk-ant', 'eyJhbGci', 'Z'.repeat(40), 'bad\nkey']) assert.ok(!text.includes(bad), bad);
  assert.deepEqual(clean.callStackTree, DIAG.callStackTree);                      // call stacks are untouched
  assert.equal(clean.diagnosticMetaData.binaryUUID, '2C4E1A9B-1F2D-4F3B-9C3E-0A1B2C3D4E5F');   // needed to symbolicate
  assert.ok(clean.long.length <= 500);
  // Deep nesting and prototype keys never break the server or pollute objects.
  let deep = {}; const root = deep; for (let i = 0; i < 100; i++) { deep.n = {}; deep = deep.n; }
  assert.doesNotThrow(() => scrubDiagnostic(root));
  scrubDiagnostic(JSON.parse('{"__proto__":{"polluted":true}}'));
  assert.equal(({}).polluted, undefined);

  // And end to end: what is emailed is the scrubbed copy.
  const s = await boot(); t.after(s.close);
  assert.equal((await s.post(good({ diagnostic: dirty }))).status, 202);
  const attached = Buffer.from(s.emails[0].body.attachments[0].content, 'base64').toString();
  assert.ok(!attached.includes('bob@example.com'));
  assert.ok(!attached.includes('sk-ant'));
});
