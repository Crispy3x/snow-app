import test from 'node:test';
import assert from 'node:assert/strict';
import crypto from 'node:crypto';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { createFullServer } from '../app.mjs';
import { loadConfig } from '../server.mjs';
import { loadPortalConfig } from '../portal.mjs';
import { loadAiConfig, verifyAppleJws, planBudgetMicros, productPlan, parsePlanPrices, seasonPassEnd, APPLE_ROOT_CA_G3_PEM, PLAN_PRICES } from '../ai.mjs';

// The assistant's allowance is per business: AI_BUDGET_PERCENT (15) of what its App Store plan costs per month, proved by the
// transaction Apple signed (StoreKit 2 JWS), shared by the owner's phones and every crew phone. Here a throwaway certificate
// chain made in the test stands in for Apple's, and is trusted through `deps.ai.appleRoots` (tests only).

// ---- a tiny DER writer, enough to make X.509 certificates signed with ECDSA P-256

const len = (n) => (n < 128 ? Buffer.from([n]) : (() => { const b = []; while (n > 0) { b.unshift(n & 0xff); n >>= 8; } return Buffer.from([0x80 | b.length, ...b]); })());
const tlv = (tag, body) => Buffer.concat([Buffer.from([tag]), len(body.length), body]);
const seq = (...items) => tlv(0x30, Buffer.concat(items));
const set = (...items) => tlv(0x31, Buffer.concat(items));
const int = (n) => { let hex = n.toString(16); if (hex.length % 2) hex = `0${hex}`; let b = Buffer.from(hex, 'hex'); if (b[0] & 0x80) b = Buffer.concat([Buffer.from([0]), b]); return tlv(0x02, b); };
const oid = (text) => {
  const p = text.split('.').map(Number); const out = [40 * p[0] + p[1]];
  for (const v of p.slice(2)) { const b = [v & 0x7f]; let x = v >> 7; while (x > 0) { b.unshift((x & 0x7f) | 0x80); x >>= 7; } out.push(...b); }
  return tlv(0x06, Buffer.from(out));
};
const utf8 = (s) => tlv(0x0c, Buffer.from(s, 'utf8'));
const octets = (b) => tlv(0x04, b);
const time = (d) => tlv(0x17, Buffer.from(d.toISOString().replace(/[-:T]/g, '').slice(2, 14) + 'Z'));
const name = (cn) => seq(set(seq(oid('2.5.4.3'), utf8(cn))));
const ECDSA_SHA256 = seq(oid('1.2.840.10045.4.3.2'));

let serial = 1000;
function makeCert({ subject, issuer, publicKey, signKey, ca = false, marker, from = '2025-01-01', to = '2030-01-01' }) {
  const exts = [seq(oid('2.5.29.19'), tlv(0x01, Buffer.from([0xff])), octets(ca ? seq(tlv(0x01, Buffer.from([0xff]))) : seq()))];
  if (ca) exts.push(seq(oid('2.5.29.15'), tlv(0x01, Buffer.from([0xff])), octets(tlv(0x03, Buffer.from([0x01, 0x06])))));
  if (marker) exts.push(seq(oid(marker), octets(Buffer.from([0x05, 0x00]))));
  const tbs = seq(tlv(0xa0, int(2)), int(serial++), ECDSA_SHA256, name(issuer), seq(time(new Date(from)), time(new Date(to))), name(subject),
    publicKey.export({ type: 'spki', format: 'der' }), tlv(0xa3, seq(...exts)));
  const sig = crypto.sign('sha256', tbs, signKey);
  return seq(tbs, ECDSA_SHA256, tlv(0x03, Buffer.concat([Buffer.from([0]), sig])));
}
const ec = () => crypto.generateKeyPairSync('ec', { namedCurve: 'prime256v1' });
const LEAF_OID = '1.2.840.113635.100.6.11.1';
const INTER_OID = '1.2.840.113635.100.6.2.1';

/** A root, an intermediate and a leaf, shaped like Apple's (with its marker extensions unless told otherwise). */
function makeChain({ leafFrom, leafTo, leafMarker = LEAF_OID, interMarker = INTER_OID } = {}) {
  const root = ec(); const inter = ec(); const leaf = ec();
  const rootDer = makeCert({ subject: 'Test Root CA', issuer: 'Test Root CA', publicKey: root.publicKey, signKey: root.privateKey, ca: true });
  const interDer = makeCert({ subject: 'Test Intermediate', issuer: 'Test Root CA', publicKey: inter.publicKey, signKey: root.privateKey, ca: true, marker: interMarker });
  const leafDer = makeCert({ subject: 'Test Signer', issuer: 'Test Intermediate', publicKey: leaf.publicKey, signKey: inter.privateKey, marker: leafMarker, from: leafFrom, to: leafTo });
  return { root: new crypto.X509Certificate(rootDer), x5c: [leafDer, interDer, rootDer].map((d) => d.toString('base64')), leafKey: leaf.privateKey };
}

const NOW = Date.UTC(2026, 11, 7, 12);                     // December 7, 2026
const DAY = 86_400_000;
const enc = (o) => Buffer.from(JSON.stringify(o)).toString('base64url');
function makeJws(chain, payload = {}, { key = chain.leafKey, x5c = chain.x5c } = {}) {
  const body = { bundleId: 'com.supperwise.app', productId: 'com.supperwise.app.pro.monthly', environment: 'Production', expiresDate: NOW + 20 * DAY,
    originalTransactionId: '2000000000000001', transactionId: '2000000000000009', type: 'Auto-Renewable Subscription', ...payload };
  for (const k of Object.keys(body)) if (body[k] === undefined) delete body[k];
  const signing = `${enc({ alg: 'ES256', x5c })}.${enc(body)}`;
  return `${signing}.${crypto.sign('sha256', Buffer.from(signing), { key, dsaEncoding: 'ieee-p1363' }).toString('base64url')}`;
}

const CHAIN = makeChain();
const opts = { roots: [CHAIN.root], now: NOW };

test('the embedded Apple Root CA - G3 is the real one', () => {
  const root = new crypto.X509Certificate(APPLE_ROOT_CA_G3_PEM);
  assert.equal(root.fingerprint256, '63:34:3A:BF:B8:9A:6A:03:EB:B5:7E:9B:3F:5F:A7:BE:7C:4F:5C:75:6F:30:17:B3:A8:C4:88:C3:65:3E:91:79');
  assert.match(root.subject, /CN=Apple Root CA - G3/);
  assert.equal(root.ca, true);
  assert.equal(verifyAppleJws(makeJws(CHAIN), { now: NOW, roots: [root] }).ok, false);        // a test chain is never trusted by the real root
});

test('a transaction signed through the chain is accepted, with its plan, billing and expiry', () => {
  const r = verifyAppleJws(makeJws(CHAIN), opts);
  assert.equal(r.ok, true, r.reason);
  assert.deepEqual([r.plan, r.billing, r.environment, r.expires, r.originalTransactionId], ['pro', 'monthly', 'Production', NOW + 20 * DAY, '2000000000000001']);
  const annual = verifyAppleJws(makeJws(CHAIN, { productId: 'com.supperwise.app.max.annual', environment: 'Sandbox' }), opts);
  assert.deepEqual([annual.ok, annual.plan, annual.billing, annual.environment], [true, 'max', 'annual', 'Sandbox']);  // TestFlight counts
});

test('anything off about the transaction or its signature is refused', () => {
  const reason = (jws, o = opts) => { const r = verifyAppleJws(jws, o); assert.equal(r.ok, false); return r.reason; };
  assert.equal(reason(makeJws(CHAIN, { bundleId: 'com.example.other' })), 'another app');
  assert.equal(reason(makeJws(CHAIN, { productId: 'com.supperwise.app.pro.weekly' })), 'not a plan');
  assert.equal(reason(makeJws(CHAIN, { productId: 'com.example.other.pro.monthly' })), 'not a plan');
  assert.equal(reason(makeJws(CHAIN, { expiresDate: NOW - 1 })), 'expired');
  assert.equal(reason(makeJws(CHAIN, { expiresDate: undefined })), 'expired');
  assert.equal(reason(makeJws(CHAIN, { revocationDate: NOW - DAY })), 'refunded or revoked');
  assert.equal(reason(makeJws(CHAIN, { environment: 'Xcode' })), 'test purchase not accepted');
  assert.equal(reason(makeJws(CHAIN, { environment: 'Sandbox' }), { ...opts, allowSandbox: false }), 'test purchase not accepted');
  // A changed payload no longer matches the signature.
  const [h, , s] = makeJws(CHAIN).split('.');
  assert.equal(reason(`${h}.${enc({ bundleId: 'com.supperwise.app', productId: 'com.supperwise.app.max.monthly', environment: 'Production', expiresDate: NOW + DAY })}.${s}`), 'bad signature');
  // Signed by a key that is not the leaf's.
  assert.equal(reason(makeJws(CHAIN, {}, { key: ec().privateKey })), 'bad signature');
  // A whole chain made by someone else, even one that carries the trusted root's certificate as its last entry.
  const other = makeChain();
  assert.equal(reason(makeJws(other)), 'not signed under the Apple root');
  assert.equal(reason(makeJws(other, {}, { x5c: [other.x5c[0], other.x5c[1], CHAIN.x5c[2]] })), 'not signed under the Apple root');
  // A leaf from another intermediate placed under the trusted intermediate.
  assert.equal(reason(makeJws(other, {}, { x5c: [other.x5c[0], CHAIN.x5c[1]] })), 'broken certificate chain');
  // Certificates out of date, or without Apple's App Store markers.
  const old = makeChain({ leafFrom: '2020-01-01', leafTo: '2021-01-01' });
  assert.equal(reason(makeJws(old), { ...opts, roots: [old.root] }), 'certificate expired or not yet valid');
  const plain = makeChain({ leafMarker: null });
  assert.equal(reason(makeJws(plain), { ...opts, roots: [plain.root] }), 'not an App Store signing certificate');
  const plainInter = makeChain({ interMarker: null });
  assert.equal(reason(makeJws(plainInter), { ...opts, roots: [plainInter.root] }), 'not an App Store signing certificate');
  // Not a JWS at all.
  for (const junk of ['', 'a.b', 'a.b.c', 'x'.repeat(20_000), null, 42]) assert.equal(verifyAppleJws(junk, opts).ok, false);
  const noX5c = `${enc({ alg: 'ES256' })}.${enc({})}.${Buffer.from('x').toString('base64url')}`;
  assert.equal(reason(noX5c), 'unexpected header');
  const hs = `${enc({ alg: 'HS256', x5c: CHAIN.x5c })}.${enc({})}.${Buffer.from('x').toString('base64url')}`;
  assert.equal(reason(hs), 'unexpected header');
});

test('each plan\'s allowance is 15% of its monthly price, and a yearly plan counts as a twelfth of its price', () => {
  const cfg = loadAiConfig({});
  assert.equal(cfg.budgetPercent, 15);
  assert.equal(cfg.trialBudgetUsd, 1);
  const table = Object.fromEntries(['solo', 'pro', 'max'].flatMap((p) => ['monthly', 'annual'].map((b) => [`${p}.${b}`, planBudgetMicros(cfg, p, b)])));
  assert.deepEqual(table, {
    'solo.monthly': 2_248_500, 'solo.annual': 1_874_875,   // Solo $14.99 -> $2.25;  $149.99 / 12 -> $1.87
    'pro.monthly': 5_850_000, 'pro.annual': 4_875_000,     // Crew (sold under the pro ids) $39 -> $5.85;  $390 / 12 -> $4.88
    'max.monthly': 22_498_500, 'max.annual': 18_749_875,   // old Max, kept for its subscribers: $149.99 -> $22.50
  });
  assert.equal(planBudgetMicros(cfg, 'winter', 'season'), 3_249_750);   // Winter pass $129.99 over six months -> $3.25
  assert.equal(planBudgetMicros(cfg, 'winter', 'monthly'), 0);
  assert.equal(planBudgetMicros({ ...cfg, budgetPercent: 10 }, 'pro', 'monthly'), 3_900_000);
  assert.equal(planBudgetMicros(cfg, 'fleet', 'monthly'), 0);
  const prices = parsePlanPrices('{"pro":{"monthly":70},"max":{"annual":"nope"}}');
  assert.equal(prices.pro.monthly, 70);
  assert.equal(prices.pro.annual, PLAN_PRICES.pro.annual);
  assert.equal(prices.max.annual, PLAN_PRICES.max.annual);
  assert.deepEqual(parsePlanPrices('not json'), PLAN_PRICES);
  assert.equal(planBudgetMicros(loadAiConfig({ AI_PLAN_PRICES: '{"pro":{"monthly":70}}' }), 'pro', 'monthly'), 10_500_000);
  assert.deepEqual(productPlan('com.supperwise.app.solo.annual'), { plan: 'solo', billing: 'annual' });
  assert.equal(productPlan('com.supperwise.app.solo'), null);
  assert.deepEqual(productPlan('com.supperwise.app.crew.winter'), { plan: 'winter', billing: 'season' });
  assert.equal(productPlan('com.supperwise.app.crew.monthly'), null);
  assert.equal(parsePlanPrices('{"winter":{"season":99}}').winter.season, 99);
  assert.equal(productPlan('com.supperwise.appx.solo.monthly'), null);
});

// ---- through the whole server: the tracker's business keys and crew keys name the business

const APP = 'fake-ai-app-token-0123456789';
const PORTAL_APP = 'fake-portal-app-token';
const MEMBER = 'c0000000-0000-4000-8000-000000000001';
const DEV = (n) => `aaaaaaaa-bbbb-cccc-dddd-00000000000${n}`;
const ok = { messages: [{ role: 'user', content: 'What jobs do I have today?' }] };

async function boot(env = {}, { usage = { input_tokens: 10_000, output_tokens: 2000 }, clock } = {}) {
  const time = clock ?? { t: NOW };
  const calls = [];
  const client = { beta: { messages: { create: async (p) => { calls.push(p); return { content: [{ type: 'text', text: 'ok' }], stop_reason: 'end_turn', model: p.model, usage }; } } } };
  const aiConfig = loadAiConfig({ AI_APP_TOKENS: APP, AI_DAILY_MESSAGE_CAP: '99', AI_RATE_LIMIT_PER_MIN: '999', AI_MAX_TOKENS: '2048', ...env });
  const pc = { ...loadPortalConfig({}), ownerTokens: ['owner-token'], appTokens: [PORTAL_APP] };
  const server = createFullServer({ ...loadConfig({}), tokens: ['owner-token'] }, pc,
    { portal: { now: () => time.t, log: () => {} }, ai: { client, now: () => time.t, log: () => {}, appleRoots: [CHAIN.root] } }, aiConfig);
  await new Promise((r) => server.listen(0, '127.0.0.1', r));
  const base = `http://127.0.0.1:${server.address().port}`;
  const headers = ({ device = DEV(1), business, jws } = {}) => ({ authorization: `Bearer ${APP}`, 'content-type': 'application/json', 'x-ridgeline-device': device,
    ...(business ? { 'x-ridgeline-business': business } : {}), ...(jws ? { 'x-ridgeline-plan': jws } : {}) });
  const ask = async (who = {}) => { const r = await fetch(`${base}/v1/ai/chat`, { method: 'POST', headers: headers(who), body: JSON.stringify(ok) }); return { status: r.status, body: await r.json() }; };
  const status = async (who = {}) => (await fetch(`${base}/v1/ai/status`, { headers: headers(who) })).json();
  const portal = async (method, p, body, auth) => (await fetch(base + p, { method, headers: { authorization: `Bearer ${auth}`, 'content-type': 'application/json' }, body: body === undefined ? undefined : JSON.stringify(body) })).json();
  const register = () => portal('POST', '/v1/portal/companies', {}, PORTAL_APP);
  const crewKey = async (businessKey, label = MEMBER) => (await portal('POST', '/v1/portal/crew-keys', { label }, businessKey)).key;
  return { base, calls, ask, status, register, crewKey, portal, time, close: () => { server.closeAllConnections?.(); server.close(); } };
}

test('every phone of a business shares one allowance: the owner\'s devices and the crew\'s keys', async (t) => {
  // Each answer costs 2,000 micro-dollars; a trial of 2,500 has room for exactly one.
  const s = await boot({ AI_TRIAL_BUDGET_USD: '0.0025' }); t.after(s.close);
  const a = await s.register();
  const crew = await s.crewKey(a.key);
  assert.ok(crew);
  assert.equal((await s.ask({ device: DEV(1), business: a.key })).status, 200);               // the owner's phone
  const st = await s.status({ device: DEV(3), business: crew });
  assert.deepEqual([st.plan, st.usedPercent, st.resetsOn], ['trial', 80, '2027-01-01']);       // the crew phone sees the same pool
  const ipad = await s.ask({ device: DEV(2), business: a.key });                             // the owner's iPad
  assert.equal(ipad.status, 429);
  assert.equal(ipad.body.error, 'The free trial\'s AI allowance for this month is used up. Choose a plan in Menu, Subscription to keep using the assistant, or wait until it resets on January 1.');
  assert.equal((await s.ask({ device: DEV(3), business: crew })).status, 429);                // and the crew phone
  // Another business has its own pool, and a phone with no tracker key falls back to its own per-device allowance.
  const b = await s.register();
  assert.equal((await s.ask({ device: DEV(4), business: b.key })).status, 200);
  assert.equal((await s.ask({ device: DEV(5) })).status, 200);
  // A revoked crew key no longer names the business: that phone is back on its own per-device allowance.
  await s.portal('DELETE', `/v1/portal/crew-keys/${MEMBER}`, undefined, a.key);
  const revoked = await s.ask({ device: DEV(3), business: crew });
  assert.equal(revoked.status, 200);
  assert.equal((await s.status({ device: DEV(3), business: crew })).plan, undefined);
});

test('the owner\'s App Store plan raises the whole business\'s allowance, crew phones included', async (t) => {
  // Pro monthly priced at 3 cents here, so 15% is 4,500 micro-dollars: two answers.
  const s = await boot({ AI_TRIAL_BUDGET_USD: '0.0025', AI_PLAN_PRICES: '{"pro":{"monthly":0.03}}' }); t.after(s.close);
  const a = await s.register();
  const crew = await s.crewKey(a.key);
  const jws = makeJws(CHAIN);
  assert.equal((await s.ask({ business: a.key, jws })).status, 200);
  assert.equal((await s.status({ device: DEV(3), business: crew })).plan, 'pro');            // learned from the owner's phone
  assert.equal((await s.ask({ device: DEV(3), business: crew })).status, 200);              // the crew phone sends no receipt
  const over = await s.ask({ device: DEV(3), business: crew });
  assert.equal(over.status, 429);
  assert.equal(over.body.error, 'Your plan\'s AI allowance for this month is used up. It resets on January 1.');
  assert.equal(over.body.usedPercent, 89);
  // Next month it starts again.
  s.time.t = Date.UTC(2027, 0, 2, 12);
  assert.equal((await s.ask({ device: DEV(3), business: crew })).status, 200);
});

test('a real-price plan gives the business its full allowance, monthly and annual alike', async (t) => {
  const s = await boot({ AI_TRIAL_BUDGET_USD: '0.0025' }); t.after(s.close);
  const a = await s.register(); const b = await s.register();
  for (let i = 0; i < 5; i++) assert.equal((await s.ask({ business: a.key, jws: makeJws(CHAIN) })).status, 200);
  assert.equal((await s.status({ business: a.key })).usedPercent, 0);                        // 10,000 of $9.75
  const yearly = makeJws(CHAIN, { productId: 'com.supperwise.app.solo.annual', originalTransactionId: '3000000000000001', expiresDate: NOW + 300 * DAY });
  assert.equal((await s.ask({ business: b.key, jws: yearly })).status, 200);
  assert.equal((await s.status({ business: b.key })).plan, 'solo');
});

test('a receipt that does not check out leaves the business on the trial allowance', async (t) => {
  const s = await boot({ AI_TRIAL_BUDGET_USD: '0.0025' }); t.after(s.close);
  const bad = [makeJws(CHAIN, { bundleId: 'com.example.other' }), makeJws(CHAIN, { expiresDate: NOW - 1 }), makeJws(makeChain()), 'garbage', makeJws(CHAIN, { revocationDate: NOW })];
  for (const jws of bad) {
    const a = await s.register();
    assert.equal((await s.ask({ business: a.key, jws })).status, 200);
    assert.equal((await s.status({ business: a.key })).plan, 'trial');
    assert.equal((await s.ask({ business: a.key, jws })).status, 429);
  }
  // Sandbox purchases (TestFlight) count, unless the server requires production.
  const sandbox = makeJws(CHAIN, { environment: 'Sandbox', originalTransactionId: '4000000000000001' });
  const c = await s.register();
  await s.ask({ business: c.key, jws: sandbox });
  assert.equal((await s.status({ business: c.key })).plan, 'pro');
  const strict = await boot({ AI_TRIAL_BUDGET_USD: '0.0025', AI_REQUIRE_PRODUCTION: '1' }); t.after(strict.close);
  const d = await strict.register();
  await strict.ask({ business: d.key, jws: sandbox });
  assert.equal((await strict.status({ business: d.key })).plan, 'trial');
});

test('a plan ends when its transaction expires, and one subscription pays for one business', async (t) => {
  const s = await boot({ AI_TRIAL_BUDGET_USD: '0.01' }); t.after(s.close);
  const a = await s.register(); const b = await s.register();
  const jws = makeJws(CHAIN, { expiresDate: NOW + 2 * DAY, originalTransactionId: '5000000000000001' });
  await s.ask({ business: a.key, jws });
  assert.equal((await s.status({ business: a.key })).plan, 'pro');
  // The same purchase sent for another business moves the plan there.
  await s.ask({ business: b.key, jws });
  assert.equal((await s.status({ business: b.key })).plan, 'pro');
  assert.equal((await s.status({ business: a.key })).plan, 'trial');
  s.time.t = NOW + 3 * DAY;
  assert.equal((await s.status({ business: b.key })).plan, 'trial');                        // expired: back to the trial
  assert.equal((await s.ask({ business: b.key, jws })).status, 200);                        // the stale receipt is not accepted again
  assert.equal((await s.status({ business: b.key })).plan, 'trial');
});

test('the monthly ceiling for all built-in use still stops a business that has allowance left', async (t) => {
  const s = await boot({ AI_APP_MONTHLY_CAP_USD: '0.003' }); t.after(s.close);
  const a = await s.register();
  assert.equal((await s.ask({ business: a.key, jws: makeJws(CHAIN) })).status, 200);       // 2,000 of the 3,000 ceiling
  const r = await s.ask({ device: DEV(9) });                                                // another phone, its own allowance
  assert.equal(r.status, 429);
  assert.match(r.body.error, /this month's limit/);
  assert.equal(s.calls.length, 1);
});

test('the business\'s spend and plan are saved by business id, never by key', async (t) => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'ai-plans-')); const file = path.join(dir, 'usage.json');
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  const env = { AI_TRIAL_BUDGET_USD: '0.0025', AI_USAGE_FILE: file };
  const one = await boot(env);
  const a = await one.register();
  await one.ask({ business: a.key, jws: makeJws(CHAIN) });
  one.close();
  const saved = JSON.parse(fs.readFileSync(file, 'utf8'));
  assert.equal(saved[`biz:${a.companyId}`].spent, 2000);
  assert.equal(saved._plans[a.companyId].plan, 'pro');
  assert.ok(!JSON.stringify(saved).includes(a.key));                                        // keys are never written down
});

test('a Winter pass ends on May 1 after the winter, the same way the app works it out', () => {
  assert.equal(seasonPassEnd(Date.UTC(2026, 9, 1, 12)), Date.UTC(2027, 4, 1));
  assert.equal(seasonPassEnd(Date.UTC(2027, 0, 15, 12)), Date.UTC(2027, 4, 1));
  assert.equal(seasonPassEnd(Date.UTC(2027, 2, 1)), Date.UTC(2027, 4, 1));       // 61 days left: this winter
  assert.equal(seasonPassEnd(Date.UTC(2027, 2, 15, 12)), Date.UTC(2028, 4, 1));  // too late in the winter: through the next one
  assert.equal(seasonPassEnd(Date.UTC(2027, 5, 10, 12)), Date.UTC(2028, 4, 1));  // bought in summer: next winter
  const bought = NOW - 10 * DAY;
  const pass = verifyAppleJws(makeJws(CHAIN, { productId: 'com.supperwise.app.crew.winter', type: 'Non-Renewing Subscription', expiresDate: undefined, purchaseDate: bought }), opts);
  assert.equal(pass.ok, true);
  assert.equal(pass.plan, 'winter');
  assert.equal(pass.billing, 'season');
  assert.equal(pass.expires, seasonPassEnd(bought));
  const noDate = verifyAppleJws(makeJws(CHAIN, { productId: 'com.supperwise.app.crew.winter', expiresDate: undefined }), opts);
  assert.equal(noDate.ok, false);
});
