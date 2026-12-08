// The website (site.mjs): pages, images, methods and headers.
import test from 'node:test';
import assert from 'node:assert/strict';
import { createFullServer, loadConfig, loadPortalConfig } from '../app.mjs';

async function boot(site = {}) {
  const server = createFullServer({ ...loadConfig({}), tokens: ['t'] }, { ...loadPortalConfig({}), ownerTokens: ['t'] }, { site });
  await new Promise((r) => server.listen(0, r));
  return { base: `http://127.0.0.1:${server.address().port}`, close: () => { server.closeAllConnections(); server.close(); } };
}

test('every page is served with the brand, the nav and a strict CSP', async (t) => {
  const s = await boot(); t.after(s.close);
  for (const [path, text] of [['/', 'snow &amp; lawn pros.'], ['/features', 'run the route.'], ['/tracker', 'clients will love.'], ['/track', 'data-ridgeline'], ['/track/', 'data-ridgeline']]) {
    const res = await fetch(s.base + path);
    assert.equal(res.status, 200, path);
    assert.match(res.headers.get('content-type'), /text\/html/);
    const csp = res.headers.get('content-security-policy');
    assert.match(csp, /script-src 'self'/); assert.match(csp, /frame-ancestors 'none'/); assert.ok(!csp.includes('unsafe-eval'));
    const html = await res.text();
    assert.ok(html.includes(text), `${path}: ${text}`);
    assert.ok(html.includes('Ridgeline Ops') && html.includes('href="/track"') && html.includes('href="/privacy"'), path);
    assert.ok(!/<script>/.test(html), `${path}: no inline scripts`);
  }
});

test('/track uses the embed widget, so private links (?code=) keep working', async (t) => {
  const s = await boot(); t.after(s.close);
  const html = await (await fetch(`${s.base}/track?code=AbCdEfGhIjKlMnOpQrStUv01`)).text();
  assert.ok(html.includes('<script src="/embed.js" async></script>'));
});

test('the embed code on /tracker uses PUBLIC_URL, and the App Store link appears only when set', async (t) => {
  const s = await boot({ publicUrl: 'https://ridgelineops.app', appStoreUrl: 'https://apps.apple.com/app/id123' }); t.after(s.close);
  const html = await (await fetch(`${s.base}/tracker`)).text();
  assert.ok(html.includes('https://ridgelineops.app/embed.js'));
  assert.ok(html.includes('ridgelineops.app/track'));
  assert.ok(html.includes('href="https://apps.apple.com/app/id123"'));
  const plain = await boot(); t.after(plain.close);
  assert.ok((await (await fetch(`${plain.base}/`)).text()).includes('Coming soon on the'));
});

test('only the listed images are served; other methods and paths are refused', async (t) => {
  const s = await boot(); t.after(s.close);
  const img = await fetch(`${s.base}/site/home.jpg`);
  assert.equal(img.status, 200); assert.equal(img.headers.get('content-type'), 'image/jpeg'); assert.ok((await img.arrayBuffer()).byteLength > 1000);
  for (const p of ['/site/nope.jpg', '/site/../app.mjs', '/site/home.png', '/site/HOME.jpg']) assert.equal((await fetch(s.base + p)).status, 404, p);
  assert.equal((await fetch(`${s.base}/`, { method: 'POST' })).status, 405);
  assert.equal((await fetch(`${s.base}/health`)).status, 200);           // the routing server still answers
  assert.equal((await fetch(`${s.base}/privacy`)).status, 200);          // legal pages still come from portal.mjs
});

test('the pricing page lists Free, Solo, Crew and the Winter pass, and no quote or web billing', async (t) => {
  const { createSite: make } = await import('../site.mjs');
  const http = await import('node:http');
  const site = make({ supportEmail: 'help@ridgelineops.app' });
  const server = http.createServer((req, res) => site.handle(req, res));
  await new Promise((r) => server.listen(0, r));
  t.after(() => server.close());
  const res = await fetch(`http://127.0.0.1:${server.address().port}/pricing`);
  assert.equal(res.status, 200);
  const html = await res.text();
  for (const s of ['$14.99', '$39.00', '$149.99', '$390.00', '$129.99', 'Winter pass', 'does not renew', 'aria-current="page"']) {
    assert.ok(html.includes(s), s);
  }
  for (const s of ['Fleet', 'Request a quote', 'mailto:help@ridgelineops.app', 'billed on the web']) assert.ok(!html.includes(s), s);
  assert.ok(!/<script(?![^>]*src=)/.test(html), 'no inline scripts');
  assert.ok(site.matches('/pricing/'));
  // Email blasts are Crew (Feature.clientBroadcasts in the app's PlanConfig), so they are on Crew's list and not Solo's.
  const { PLANS } = await import('../site.mjs');
  assert.deepEqual(PLANS.map((p) => p.id), ['free', 'solo', 'crew']);
  assert.ok(PLANS.find((p) => p.id === 'crew').items.some((i) => /email blasts to your client lists/i.test(i)));
  assert.ok(!PLANS.find((p) => p.id === 'solo').items.some((i) => /blast/i.test(i)));
  assert.ok(html.includes('email blasts to your client lists'));
});
