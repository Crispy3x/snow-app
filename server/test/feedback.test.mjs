import { test } from 'node:test';
import assert from 'node:assert/strict';
import { createFullServer } from '../app.mjs';
import { loadConfig } from '../server.mjs';
import { loadPortalConfig } from '../portal.mjs';
import { loadAiConfig } from '../ai.mjs';
import { loadFeedbackConfig, feedbackSetupProblem, cleanFeedback, feedbackEmail } from '../feedback.mjs';

const APP = 'app-token-built-into-the-app';
const ENV = { PORTAL_APP_TOKENS: APP, AI_APP_TOKENS: 'ai-app-token', API_TOKENS: 'owner-token', SUPPORT_EMAIL: 'support@ridgelineops.app', RESEND_API_KEY: 'RESEND-SECRET', FROM_EMAIL: 'app@ridgelineops.app' };
const JPEG = Buffer.from([0xff, 0xd8, 0xff, 0xe0, 0x00, 0x10, 0x4a, 0x46, 0x49]).toString('base64');

async function boot(env = ENV, deps = {}) {
  let t = Date.UTC(2026, 11, 7, 15, 0, 0);
  const clock = { now: () => t, advance: (ms) => { t += ms; } };
  const emails = [];
  const logs = [];
  const fakeFetch = deps.fetch ?? (async (url, init) => { emails.push({ url, init, body: JSON.parse(init.body) }); return { ok: true, status: 200 }; });
  const server = createFullServer({ ...loadConfig({}), tokens: ['owner-token'] }, { ...loadPortalConfig({}), ownerTokens: ['owner-token'], appTokens: [APP] },
    { feedback: { now: clock.now, fetch: fakeFetch, log: (l) => logs.push(l) } }, loadAiConfig({}), loadFeedbackConfig(env));
  await new Promise((r) => server.listen(0, r));
  const base = `http://127.0.0.1:${server.address().port}`;
  const post = (body, token = APP, raw) => fetch(`${base}/v1/feedback`, {
    method: 'POST', headers: { 'content-type': 'application/json', ...(token ? { authorization: `Bearer ${token}` } : {}) },
    body: raw ?? JSON.stringify(body),
  });
  const close = () => { server.closeAllConnections(); server.close(); };
  return { base, post, close, clock, emails, logs, server };
}

const good = (over = {}) => ({
  deviceId: '3F2504E0-4F89-11D3-9A0C-0305E82C3301', kind: 'idea', message: 'A dark map for night plowing would be great.\nThanks!',
  context: { appVersion: '1.4 (88)', osVersion: 'iOS 18.2', deviceModel: 'iPhone16,1', plan: 'Pro', screen: 'Route planner', source: 'settings' },
  ...over,
});

test('needs one of the app tokens, an owner token or a business key', async (t) => {
  const s = await boot(); t.after(s.close);
  assert.equal((await s.post(good(), null)).status, 401);
  assert.equal((await s.post(good(), 'wrong')).status, 401);
  assert.equal((await s.post(good(), APP)).status, 202);
  assert.equal((await s.post(good(), 'ai-app-token')).status, 202);
  assert.equal((await s.post(good(), 'owner-token')).status, 202);
  const reg = await fetch(`${s.base}/v1/portal/companies`, { method: 'POST', headers: { authorization: `Bearer ${APP}` } });
  const { key } = await reg.json();
  assert.equal((await s.post(good({ deviceId: 'another-device-1' }), key)).status, 202);
  assert.equal((await fetch(`${s.base}/v1/feedback`, { headers: { authorization: `Bearer ${APP}` } })).status, 405);
});

test('emails support with the message, the context and the screenshot; replies go to the sender only when allowed', async (t) => {
  const s = await boot(); t.after(s.close);
  const r = await s.post(good({ kind: 'problem', contactEmail: 'owner@ridgeplow.com', screenshot: { filename: 'x.jpg', contentType: 'image/jpeg', content: JPEG } }));
  assert.equal(r.status, 202);
  assert.deepEqual(await r.json(), { ok: true });
  assert.equal(s.emails.length, 1);
  const { url, init, body } = s.emails[0];
  assert.equal(url, 'https://api.resend.com/emails');
  assert.equal(init.headers.authorization, 'Bearer RESEND-SECRET');
  assert.equal(body.from, 'app@ridgelineops.app');
  assert.deepEqual(body.to, ['support@ridgelineops.app']);
  assert.equal(body.subject, '[Feedback] Problem: A dark map for night plowing would be great.');
  assert.equal(body.reply_to, 'owner@ridgeplow.com');
  assert.match(body.text, /A dark map for night plowing would be great\.\nThanks!/);
  assert.match(body.text, /Contact: owner@ridgeplow\.com/);
  assert.match(body.text, /App version: 1\.4 \(88\)/);
  assert.match(body.text, /Device: iPhone16,1/);
  assert.match(body.text, /Plan: Pro/);
  assert.match(body.text, /Screen: Route planner/);
  assert.match(body.text, /Screenshot: attached/);
  assert.deepEqual(body.attachments, [{ filename: 'screenshot.jpg', content: JPEG }]);
  assert.ok(!body.text.includes('3F2504E0'), 'the device id is only for the limit, never emailed');

  await s.post(good({ deviceId: 'device-without-contact' }));
  const plain = s.emails[1].body;
  assert.equal(plain.reply_to, undefined);
  assert.equal(plain.attachments, undefined);
  assert.match(plain.text, /Contact: not included/);
  assert.ok(s.logs.every((l) => !l.includes('dark map') && !l.includes('ridgeplow')), 'logs hold counts only');
});

test('refuses bad input', async (t) => {
  const s = await boot(); t.after(s.close);
  assert.equal((await s.post(null, APP, 'not json')).status, 400);
  assert.equal((await s.post(good({ deviceId: 'x' }))).status, 400);
  assert.equal((await s.post(good({ kind: 'rating' }))).status, 400);
  assert.equal((await s.post(good({ message: '   ' }))).status, 400);
  assert.equal((await s.post(good({ message: 'x'.repeat(4001) }))).status, 400);
  assert.equal((await s.post(good({ contactEmail: 'a@b.co\nBcc: x@y.co' }))).status, 400);
  assert.equal((await s.post(good({ screenshot: { content: Buffer.from('%PDF-1.4').toString('base64') } }))).status, 400);
  assert.equal((await s.post(good({ screenshot: { content: 'not base64!' } }))).status, 400);
  assert.equal(s.emails.length, 0);
});

test('size limit: a body over FEEDBACK_MAX_BODY_BYTES gets 413', async (t) => {
  const s = await boot({ ...ENV, FEEDBACK_MAX_BODY_BYTES: '20000' }); t.after(s.close);
  const r = await s.post(good({ screenshot: { content: '/9j/' + 'A'.repeat(40_000) } }));
  assert.equal(r.status, 413);
  assert.equal(s.emails.length, 0);
});

test('rate limits: 10 a day per device, per connection and for the whole server, reset the next day', async (t) => {
  const s = await boot({ ...ENV, FEEDBACK_PER_IP_DAY: '15', FEEDBACK_DAILY_CAP: '18' }); t.after(s.close);
  for (let i = 0; i < 10; i++) assert.equal((await s.post(good())).status, 202);
  const r = await s.post(good());
  assert.equal(r.status, 429);
  assert.match((await r.json()).error, /tomorrow/);
  for (let i = 0; i < 5; i++) assert.equal((await s.post(good({ deviceId: `second-device-${i}` }))).status, 202);
  assert.equal((await s.post(good({ deviceId: 'third-device-1' }))).status, 429, 'the connection has used its 15');
  assert.equal(s.emails.length, 15);
  s.clock.advance(86_400_000);
  assert.equal((await s.post(good())).status, 202, 'a new day');
});

test('a business key is limited as one business too', async (t) => {
  const s = await boot({ ...ENV, FEEDBACK_PER_IP_DAY: '100' }); t.after(s.close);
  const { key } = await (await fetch(`${s.base}/v1/portal/companies`, { method: 'POST', headers: { authorization: `Bearer ${APP}` } })).json();
  for (let i = 0; i < 10; i++) assert.equal((await s.post(good({ deviceId: `crew-phone-${i}` }), key)).status, 202);
  assert.equal((await s.post(good({ deviceId: 'crew-phone-11' }), key)).status, 429);
});

test('missing setup is 503 with what to set; provider trouble is 502 so the app tries again', async (t) => {
  const none = await boot({ PORTAL_APP_TOKENS: APP }); t.after(none.close);
  const r = await none.post(good());
  assert.equal(r.status, 503);
  assert.equal((await r.json()).error, 'Feedback is not set up on this server: set SUPPORT_EMAIL, RESEND_API_KEY, FROM_EMAIL.');
  assert.equal(feedbackSetupProblem(loadFeedbackConfig({ ...ENV, SUPPORT_EMAIL: 'not an email' })), 'Feedback is not set up on this server: set SUPPORT_EMAIL.');
  assert.equal(feedbackSetupProblem(loadFeedbackConfig(ENV)), '');

  const down = await boot(ENV, { fetch: async () => ({ ok: false, status: 500 }) }); t.after(down.close);
  assert.equal((await down.post(good())).status, 502);
  const gone = await boot(ENV, { fetch: async () => { throw new Error('offline'); } }); t.after(gone.close);
  assert.equal((await gone.post(good())).status, 502);
});

test('cleanFeedback keeps only known fields and feedbackEmail builds the payload', () => {
  const cfg = loadFeedbackConfig(ENV);
  const { value } = cleanFeedback(good({ extra: 'dropped', context: { screen: 'Jobs\u0000\nTab', plan: 'Max', source: 'hacker' } }), cfg);
  assert.deepEqual(Object.keys(value).sort(), ['contactEmail', 'context', 'deviceId', 'kind', 'message', 'screenshot']);
  assert.equal(value.context.screen, 'Jobs Tab');
  assert.equal(value.context.source, '');
  const mail = feedbackEmail(value, cfg);
  assert.equal(mail.subject, '[Feedback] Idea: A dark map for night plowing would be great.');
  assert.equal(mail.reply_to, undefined);
});
