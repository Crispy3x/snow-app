import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { createFullServer } from '../app.mjs';
import { loadConfig } from '../server.mjs';
import { loadPortalConfig } from '../portal.mjs';
import { UNSUB_TTL_DAYS } from '../blast.mjs';

// Email blasts: one email per client with its own unsubscribe link, the daily caps, and the unsubscribe page the app reads back.

const T0 = Date.UTC(2027, 0, 15, 13, 45);
const tok = (n) => `Unsub${String(n).padStart(19, '0')}`;          // 24 letters and digits, like the app's tokens

async function boot(extra = {}, deps = {}) {
  let t = T0;
  const clock = { now: () => t, advance: (ms) => { t += ms; } };
  const sent = [];
  const fakeFetch = deps.fetch ?? (async (url, init) => { sent.push(JSON.parse(init.body)); return { ok: true }; });
  const pc = { ...loadPortalConfig({}), ownerTokens: ['owner-token'], appTokens: ['fake-app-token'], resendKey: 'fake-resend', fromEmail: 'crew@example.com', publicUrl: 'https://ridgelineops.app', ...extra };
  const logs = [];
  const server = createFullServer({ ...loadConfig({}), tokens: ['owner-token'], googleKey: 'k' }, pc, { portal: { now: clock.now, log: (l) => logs.push(l), fetch: fakeFetch } });
  await new Promise((r) => server.listen(0, r));
  const base = `http://127.0.0.1:${server.address().port}`;
  const call = (method, p, body, auth) => fetch(base + p, {
    method, headers: { ...(auth ? { authorization: `Bearer ${auth}` } : {}), 'content-type': 'application/json' }, body: body === undefined ? undefined : JSON.stringify(body) });
  const register = async () => (await (await call('POST', '/v1/portal/companies', {}, 'fake-app-token')).json()).key;
  const blast = (key, messages, company = 'Ridge Plow') => call('POST', '/v1/send/blast', { company, messages }, key);
  const close = () => { server.closeAllConnections(); server.close(); };
  return { base, clock, call, register, blast, close, server, sent, logs };
}

const msg = (n, extra = {}) => ({ to: `client${n}@example.com`, subject: 'Spring cleanup openings', text: `Hi client ${n}`, unsubscribe: tok(n), ...extra });

test('a blast sends one email per client, each with its own unsubscribe link and headers, and stores no addresses', async (t) => {
  const s = await boot(); t.after(s.close);
  const key = await s.register();
  assert.equal((await s.blast(undefined, [msg(1)])).status, 401);
  const res = await s.blast(key, [msg(1), msg(2), msg(3, { to: 'a@b.com, c@d.com' }), msg(4, { unsubscribe: 'short' }), msg(5, { subject: 'Hi\r\nBcc: x@evil.com' })]);
  assert.equal(res.status, 200);
  const body = await res.json();
  assert.deepEqual(body.results.map((r) => r.ok), [true, true, false, false, true]);
  assert.equal(body.sent, 3);
  assert.equal(body.limited, 0);
  assert.equal(s.sent.length, 3);
  for (const [i, n] of [[0, 1], [1, 2], [2, 5]]) {
    const e = s.sent[i];
    assert.deepEqual(e.to, [`client${n}@example.com`]);                      // one client per email
    assert.equal(e.cc, undefined); assert.equal(e.bcc, undefined);
    const url = `https://ridgelineops.app/u/${tok(n)}`;
    assert.equal(e.headers['List-Unsubscribe'], `<${url}>`);
    assert.equal(e.headers['List-Unsubscribe-Post'], 'List-Unsubscribe=One-Click');
    assert.ok(e.text.includes(url));
    assert.ok(e.text.includes('Ridge Plow'));
  }
  assert.ok(!s.sent[2].subject.includes('\n'));                               // no header injection
  const state = JSON.stringify(s.server.portal._state());
  assert.ok(!state.includes('example.com'));                                   // addresses pass through, never kept
  assert.ok(!state.includes('Hi client'));                                     // nor the message
  assert.ok(state.includes(tok(1)));                                           // the token is kept
  assert.ok(!s.logs.join('\n').includes('example.com'));
});

test('a blast counts against the business\'s daily share and sends only what fits, saying how many were held back', async (t) => {
  const s = await boot({ companyEmailDailyCap: 3, emailDailyCap: 100 }); t.after(s.close);
  const key = await s.register();
  const other = await s.register();
  // Invoice emails use the same share.
  assert.equal((await s.call('POST', '/v1/send/email', { messages: [{ to: 'x@example.com', subject: 's', text: 't' }] }, key)).status, 200);
  const r = await (await s.blast(key, [msg(1), msg(2), msg(3), msg(4)])).json();
  assert.deepEqual(r.results.map((x) => x.error ?? 'ok'), ['ok', 'ok', 'daily_limit', 'daily_limit']);
  assert.equal(r.sent, 2); assert.equal(r.limited, 2); assert.equal(r.remainingToday, 0);
  const full = await s.blast(key, [msg(5)]);
  assert.equal(full.status, 429);
  assert.equal((await full.json()).remainingToday, 0);
  assert.equal((await s.blast(other, [msg(6)])).status, 200);                  // another business has its own share
  s.clock.advance(86_400_000);
  assert.equal((await s.blast(key, [msg(5)])).status, 200);                    // a new day
  // The server's own limit applies too.
  const g = await boot({ companyEmailDailyCap: 100, emailDailyCap: 1 }); t.after(g.close);
  const gr = await (await g.blast(await g.register(), [msg(1), msg(2)])).json();
  assert.equal(gr.sent, 1); assert.equal(gr.limited, 1);
});

test('validation: email configured, 1 to 100 messages, crew keys refused', async (t) => {
  const none = await boot({ resendKey: '' }); t.after(none.close);
  assert.equal((await none.blast(await none.register(), [msg(1)])).status, 503);
  const s = await boot(); t.after(s.close);
  const key = await s.register();
  assert.equal((await s.blast(key, [])).status, 400);
  assert.equal((await s.blast(key, Array.from({ length: 101 }, (_, i) => msg(i)))).status, 400);
  const crew = await (await s.call('POST', '/v1/portal/crew-keys', { label: 'sam' }, key)).json();
  assert.equal((await s.blast(crew.key, [msg(1)])).status, 403);
  assert.equal((await s.call('GET', '/v1/portal/unsubscribes', undefined, crew.key)).status, 403);
});

test('the unsubscribe link: GET shows a button, POST records it, the app reads it back and the client is never emailed again', async (t) => {
  const s = await boot(); t.after(s.close);
  const key = await s.register();
  const other = await s.register();
  await s.blast(key, [msg(1), msg(2)]);
  const page = await fetch(`${s.base}/u/${tok(1)}`);
  assert.equal(page.status, 200);
  const html = await page.text();
  assert.ok(html.includes('Stop emails from Ridge Plow?'));
  assert.ok(html.includes(`action="/u/${tok(1)}"`));
  assert.ok(html.includes('noindex'));
  // Opening the link alone changes nothing (mail scanners open links).
  assert.deepEqual((await (await s.call('GET', '/v1/portal/unsubscribes', undefined, key)).json()).unsubscribes, []);
  const done = await fetch(`${s.base}/u/${tok(1)}`, { method: 'POST', headers: { 'content-type': 'application/x-www-form-urlencoded' }, body: '' });
  assert.equal(done.status, 200);
  const doneHtml = await done.text();
  assert.ok(doneHtml.includes("You won't get these emails anymore"));
  assert.ok(doneHtml.includes('name="action" value="resubscribe"'));
  // A mail app's one-click unsubscribe (RFC 8058).
  const oneClick = await fetch(`${s.base}/u/${tok(2)}`, { method: 'POST', headers: { 'content-type': 'application/x-www-form-urlencoded' }, body: 'List-Unsubscribe=One-Click' });
  assert.equal(oneClick.status, 200);
  const list = (await (await s.call('GET', '/v1/portal/unsubscribes', undefined, key)).json()).unsubscribes;
  assert.deepEqual(list.map((u) => u.token).sort(), [tok(1), tok(2)]);
  assert.equal(list[0].at, new Date(T0).toISOString());
  assert.deepEqual((await (await s.call('GET', '/v1/portal/unsubscribes', undefined, other)).json()).unsubscribes, []);   // only its own
  // Sending again before the app has caught up: refused for that client.
  s.sent.length = 0;
  const again = await (await s.blast(key, [msg(1), msg(3)])).json();
  assert.deepEqual(again.results.map((r) => r.error ?? 'ok'), ['unsubscribed', 'ok']);
  assert.equal(s.sent.length, 1);
  // Another business cannot reuse a token it does not own.
  assert.equal((await (await s.blast(other, [msg(3)])).json()).results[0].error, 'invalid_message');
  // Unknown and malformed tokens get the same plain page.
  assert.equal((await fetch(`${s.base}/u/${tok(99)}`)).status, 404);
  assert.equal((await fetch(`${s.base}/u/..%2Fetc`)).status, 404);
  assert.equal((await fetch(`${s.base}/u/${tok(99)}`, { method: 'POST', body: '' })).status, 404);
});

test('resubscribe: the page after unsubscribing undoes it, the app reads it back, and the next unsubscribe wins again', async (t) => {
  const s = await boot(); t.after(s.close);
  const key = await s.register();
  await s.blast(key, [msg(1)]);
  const form = (body) => fetch(`${s.base}/u/${tok(1)}`, { method: 'POST', headers: { 'content-type': 'application/x-www-form-urlencoded' }, body });
  await form('');
  // Opening the link again shows the stopped page with its Resubscribe button; opening alone changes nothing.
  const again = await (await fetch(`${s.base}/u/${tok(1)}`)).text();
  assert.ok(again.includes("You won't get these emails anymore") && again.includes('Resubscribe'));
  assert.ok(again.includes('stays open'));
  s.clock.advance(60_000);
  const back = await form('action=resubscribe');
  assert.equal(back.status, 200);
  const backHtml = await back.text();
  assert.ok(backHtml.includes("You're subscribed again") && backHtml.includes('>Unsubscribe</button>'));
  let list = await (await s.call('GET', '/v1/portal/unsubscribes', undefined, key)).json();
  assert.deepEqual(list.unsubscribes, []);
  assert.deepEqual(list.resubscribes, [{ token: tok(1), at: new Date(T0 + 60_000).toISOString() }]);
  // Blasts reach them again.
  s.sent.length = 0;
  assert.equal((await (await s.blast(key, [msg(1)])).json()).results[0].ok, true);
  assert.equal(s.sent.length, 1);
  // A one-click POST never resubscribes, even with the action field.
  s.clock.advance(60_000);
  await form('List-Unsubscribe=One-Click&action=resubscribe');
  list = await (await s.call('GET', '/v1/portal/unsubscribes', undefined, key)).json();
  assert.deepEqual(list.unsubscribes.map((u) => u.token), [tok(1)]);
  assert.deepEqual(list.resubscribes, []);
});

test('tokens are saved with the data file, forgotten after a long time unused, and deleted with the business', async (t) => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'blast-'));
  const dataFile = path.join(dir, 'portal.json');
  const s = await boot({ dataFile }); t.after(s.close);
  const key = await s.register();
  await s.blast(key, [msg(1)]);
  await fetch(`${s.base}/u/${tok(1)}`, { method: 'POST', body: '' });
  assert.ok(JSON.parse(fs.readFileSync(dataFile, 'utf8')).unsubs[tok(1)].out);
  await s.blast(key, [msg(2)]);
  assert.equal((await s.call('DELETE', '/v1/portal/companies/me', undefined, key)).status, 200);
  assert.deepEqual(Object.keys(s.server.portal._state().unsubs), []);
  // A self-hosted owner token: tokens unused for UNSUB_TTL_DAYS are forgotten at the next save.
  await s.blast('owner-token', [msg(4)]);
  s.clock.advance((UNSUB_TTL_DAYS + 1) * 86_400_000);
  await s.blast('owner-token', [msg(5)]);
  assert.deepEqual(Object.keys(s.server.portal._state().unsubs), [tok(5)]);
});
