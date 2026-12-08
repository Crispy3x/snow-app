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
import { loadCrashConfig } from '../crash.mjs';
import { createPricingGuide, loadGuideText, PRICING_GUIDE_PATH } from '../pricingguide.mjs';

async function boot(deps = {}) {
  const server = createFullServer({ ...loadConfig({}), tokens: ['owner-token'] }, { ...loadPortalConfig({}), ownerTokens: ['owner-token'], appTokens: ['app'] },
    deps, loadAiConfig({}), loadFeedbackConfig({}), loadCrashConfig({}));
  await new Promise((r) => server.listen(0, r));
  const base = `http://127.0.0.1:${server.address().port}`;
  const close = () => { server.closeAllConnections(); server.close(); };
  return { base, close };
}

test('the shipped guide file is a valid guide', () => {
  const text = loadGuideText();
  assert.ok(text, 'server/pricing-guide.json should load');
  const g = JSON.parse(text);
  assert.equal(g.schema, 1);
  assert.ok(Number.isInteger(g.version) && g.version >= 1);
  assert.match(g.lastReviewed, /^\d{4}-\d{2}$/);
  assert.ok(g.items.length >= 30);
  assert.equal(g.regions.length, 51);
  const sources = new Set(g.sources.map((s) => s.id));
  for (const item of g.items) {
    assert.ok(item.range.low <= item.range.typical && item.range.typical <= item.range.high, item.id);
    for (const s of item.sourceIDs) assert.ok(sources.has(s), `${item.id} cites ${s}`);
  }
});

test('GET /v1/pricing-guide serves the guide to anyone, with caching', async () => {
  const { base, close } = await boot();
  try {
    const r = await fetch(`${base}${PRICING_GUIDE_PATH}`);
    assert.equal(r.status, 200);
    assert.match(r.headers.get('content-type'), /application\/json/);
    assert.match(r.headers.get('cache-control'), /max-age=3600/);
    const etag = r.headers.get('etag');
    assert.ok(etag);
    const g = await r.json();
    assert.ok(g.items.some((i) => i.id === 'snow.drive.2car'));

    const again = await fetch(`${base}${PRICING_GUIDE_PATH}?v=1`, { headers: { 'if-none-match': etag } });
    assert.equal(again.status, 304);

    const head = await fetch(`${base}${PRICING_GUIDE_PATH}`, { method: 'HEAD' });
    assert.equal(head.status, 200);

    const post = await fetch(`${base}${PRICING_GUIDE_PATH}`, { method: 'POST', body: '{}' });
    assert.equal(post.status, 405);
  } finally { close(); }
});

test('a missing or broken file answers 503, never a broken guide', async () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'pg-'));
  const bad = path.join(dir, 'bad.json');
  fs.writeFileSync(bad, '{"version":"x","items":[]}');
  assert.equal(loadGuideText(bad), null);
  assert.equal(loadGuideText(path.join(dir, 'missing.json')), null);
  fs.writeFileSync(bad, 'not json');
  assert.equal(loadGuideText(bad), null);

  const { base, close } = await boot({ pricingGuide: { file: path.join(dir, 'missing.json') } });
  try {
    const r = await fetch(`${base}${PRICING_GUIDE_PATH}`);
    assert.equal(r.status, 503);
  } finally { close(); }
});

test('only the exact path matches', () => {
  const pg = createPricingGuide({ text: '{"version":1,"items":[{}]}' });
  assert.equal(pg.matches('/v1/pricing-guide'), true);
  assert.equal(pg.matches('/v1/pricing-guide?x=1'), true);
  assert.equal(pg.matches('/v1/pricing-guide/x'), false);
  assert.equal(pg.matches('/v1/pricing'), false);
  assert.equal(pg.matches(undefined), false);
});
