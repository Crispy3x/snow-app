// The Ridgeline Ops website: home (/), features (/features), the client tracker for businesses (/tracker) and the
// page clients use (/track), plus its images (/site/*.jpg). /track shows the same widget companies paste into their
// own sites (/embed.js): clients sign in with their email and house number, or open a private link /track?code=<code>.
// No cookies, no third-party requests, no inline scripts.
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const DIR = path.join(path.dirname(fileURLToPath(import.meta.url)), 'site');
const IMAGES = ['home', 'route', 'storm', 'invoice', 'assistant', 'tracker'];
const PAGES = new Set(['/', '/features', '/tracker', '/pricing', '/track']);

const esc = (s) => String(s).replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));

const HEADERS = {
  'Content-Security-Policy': "default-src 'none'; img-src 'self'; style-src 'unsafe-inline'; script-src 'self'; frame-src 'self'; base-uri 'none'; form-action 'self'; frame-ancestors 'none'",
  'Referrer-Policy': 'strict-origin-when-cross-origin',
  'X-Content-Type-Options': 'nosniff',
};

const SNOW = '<svg viewBox="0 0 24 24" width="20" height="20" aria-hidden="true"><g stroke="currentColor" stroke-width="2" stroke-linecap="round" fill="none"><path d="M12 2v20M3.3 7l17.4 10M3.3 17L20.7 7"/><path d="M9.5 3.5L12 6l2.5-2.5M9.5 20.5L12 18l2.5 2.5M3.6 10.4l3.4-.9-.9-3.4M20.4 13.6l-3.4.9.9 3.4M3.6 13.6l3.4.9-.9 3.4M20.4 10.4l-3.4-.9.9-3.4"/></g></svg>';
const LOGO = `<span class="logo" aria-hidden="true">${SNOW}</span>`;
const APPLE = '<svg viewBox="0 0 384 512" width="22" height="26" aria-hidden="true"><path fill="currentColor" d="M318.7 268.7c-.2-36.7 16.4-64.4 50-84.8-18.8-26.9-47.2-41.7-84.7-44.6-35.5-2.8-74.3 20.7-88.5 20.7-15 0-49.4-19.7-76.4-19.7C63.3 141.2 4 184.8 4 273.5q0 39.3 14.4 81.2c12.8 36.7 59 126.7 107.2 125.2 25.2-.6 43-17.9 75.8-17.9 31.8 0 48.3 17.9 76.4 17.9 48.6-.7 90.4-82.5 102.6-119.3-65.2-30.7-61.7-90-61.7-91.9zm-56.6-164.2c27.3-32.4 24.8-61.9 24-72.5-24.1 1.4-52 16.4-67.9 34.9-17.5 19.8-27.8 44.3-25.6 71.9 26.1 2 49.9-11.4 69.5-34.3z"/></svg>';
const ARROW = '<svg viewBox="0 0 20 20" width="18" height="18" aria-hidden="true"><path d="M4 10h11M11 5l5 5-5 5" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/></svg>';

const ICON = {
  route: '<path d="M6 19a2 2 0 1 0 0-4 2 2 0 0 0 0 4zM18 9a2 2 0 1 0 0-4 2 2 0 0 0 0 4z"/><path d="M8 17h7a3 3 0 0 0 0-6H9a3 3 0 0 1 0-6h7"/>',
  snow: '<path d="M12 2v20M3.3 7l17.4 10M3.3 17L20.7 7"/>',
  invoice: '<path d="M7 3h10v18l-2.5-1.5L12 21l-2.5-1.5L7 21z"/><path d="M10 8h4M10 12h4"/>',
  pin: '<path d="M12 21s-7-6.2-7-11a7 7 0 0 1 14 0c0 4.8-7 11-7 11z"/><circle cx="12" cy="10" r="2.5"/>',
  spark: '<path d="M12 3l1.8 5.4L19 10l-5.2 1.6L12 17l-1.8-5.4L5 10l5.2-1.6z"/>',
  team: '<circle cx="9" cy="8" r="3"/><path d="M3 20c0-3.3 2.7-6 6-6s6 2.7 6 6"/><path d="M16 5.5a3 3 0 0 1 0 5.5M18 14.5c1.8.8 3 2.7 3 5"/>',
  camera: '<path d="M4 8h3l2-3h6l2 3h3v11H4z"/><circle cx="12" cy="13" r="3.5"/>',
  chart: '<path d="M4 20V10M10 20V4M16 20v-7M22 20H2"/>',
  link: '<path d="M10 14a4 4 0 0 0 5.7 0l3-3a4 4 0 0 0-5.7-5.7l-1 1"/><path d="M14 10a4 4 0 0 0-5.7 0l-3 3a4 4 0 0 0 5.7 5.7l1-1"/>',
  key: '<circle cx="8" cy="15" r="4"/><path d="M11 12l9-9M17 6l3 3"/>',
  code: '<path d="M8 8l-5 4 5 4M16 8l5 4-5 4M14 4l-4 16"/>',
  users: '<circle cx="12" cy="8" r="4"/><path d="M4 21c0-4.4 3.6-8 8-8s8 3.6 8 8"/>',
  calendar: '<rect x="3" y="5" width="18" height="16" rx="2"/><path d="M3 10h18M8 3v4M16 3v4"/>',
  clock: '<circle cx="12" cy="12" r="9"/><path d="M12 7v5l3 2"/>',
  quote: '<path d="M5 4h14v16H5z"/><path d="M8 9h8M8 13h8M8 17h5"/>',
  receipt: '<path d="M6 3h12v18l-3-2-3 2-3-2-3 2z"/><path d="M9 8h6M9 12h6"/>',
  shield: '<path d="M12 3l8 3v6c0 5-3.5 8-8 9-4.5-1-8-4-8-9V6z"/><path d="M9 12l2 2 4-4"/>',
  bell: '<path d="M6 17V11a6 6 0 0 1 12 0v6l2 2H4z"/><path d="M10 21h4"/>',
  heart: '<path d="M12 20s-7-4.4-7-10a4 4 0 0 1 7-2.6A4 4 0 0 1 19 10c0 5.6-7 10-7 10z"/>',
  phone: '<rect x="7" y="2" width="10" height="20" rx="2.5"/><path d="M11 18h2"/>',
  check: '<path d="M5 12l5 5 9-10"/>',
};
const icon = (n) => `<svg class="ico" viewBox="0 0 24 24" width="22" height="22" aria-hidden="true"><g fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round">${ICON[n]}</g></svg>`;

const CSS = `
:root{--bg:#f7f8fa;--white:#fff;--ink:#0b1220;--ink2:#1f2937;--muted:#5b6474;--line:#e6e8ee;--blue:#3b82f6;--blue2:#2563eb;--sky:#5b9cf6;--soft:#eef4ff;--navy:#0b1220;--shadow:0 1px 2px rgba(16,24,40,.04),0 8px 24px rgba(16,24,40,.06)}
*{box-sizing:border-box}html{-webkit-text-size-adjust:100%;scroll-behavior:smooth}
body{margin:0;background:var(--bg);color:var(--ink);font:17px/1.6 -apple-system,BlinkMacSystemFont,"SF Pro Text","SF Pro Display","Inter","Segoe UI",Roboto,Helvetica,Arial,sans-serif;-webkit-font-smoothing:antialiased;text-rendering:optimizeLegibility}
a{color:var(--blue2)}img{max-width:100%;display:block}
.wrap{max-width:1180px;margin:0 auto;padding:0 24px}
.vh{position:absolute;width:1px;height:1px;overflow:hidden;clip:rect(0 0 0 0);white-space:nowrap}.skip{position:absolute;left:-999px}.skip:focus{left:12px;top:12px;background:var(--ink);color:#fff;padding:8px 12px;border-radius:8px;z-index:20}
:focus-visible{outline:3px solid var(--blue);outline-offset:3px;border-radius:10px}
/* nav */
header.nav{position:sticky;top:0;z-index:10;background:rgba(247,248,250,.85);backdrop-filter:saturate(180%) blur(16px);-webkit-backdrop-filter:saturate(180%) blur(16px);border-bottom:1px solid var(--line)}
.nav .wrap{display:flex;align-items:center;height:76px;gap:24px}
.brand{display:flex;align-items:center;gap:12px;color:var(--ink);text-decoration:none;font-weight:700;font-size:20px;letter-spacing:-.02em}
.logo{width:40px;height:40px;border-radius:50%;background:#e9eef7;color:var(--ink);display:grid;place-items:center}
.links{display:flex;gap:34px;margin:0 auto}.links a{color:var(--muted);text-decoration:none;font-size:16px;font-weight:500}.links a:hover,.links a[aria-current]{color:var(--ink)}
.right{display:flex;align-items:center;gap:22px;margin-left:auto}.right .txt{color:var(--ink);text-decoration:none;font-weight:600;font-size:16px}
.btn{display:inline-flex;align-items:center;justify-content:center;gap:10px;min-height:48px;padding:0 24px;border-radius:999px;font-weight:600;font-size:16px;text-decoration:none;border:0;cursor:pointer;white-space:nowrap}
.btn.dark{background:var(--ink);color:#fff}.btn.dark:hover{background:#1c2638}
.btn.grad{min-height:64px;padding:0 34px;border-radius:16px;font-size:19px;color:#fff;background:linear-gradient(90deg,#0b1220 0%,#1d3b7a 45%,#5b9cf6 100%);box-shadow:0 10px 30px rgba(37,99,235,.25)}
.btn.grad:hover{filter:brightness(1.08)}
.btn.line{background:#fff;color:var(--ink);border:1px solid var(--line);box-shadow:var(--shadow)}
.menu{display:none;position:relative}.menu summary{list-style:none;cursor:pointer;width:44px;height:44px;border-radius:12px;display:grid;place-items:center;border:1px solid var(--line);background:#fff}
.menu summary::-webkit-details-marker{display:none}
.menu .panel{position:absolute;right:0;top:54px;width:230px;background:#fff;border:1px solid var(--line);border-radius:16px;box-shadow:var(--shadow);padding:8px}
.menu .panel a{display:block;padding:12px 14px;border-radius:10px;color:var(--ink);text-decoration:none;font-weight:500}.menu .panel a:hover{background:var(--bg)}
/* hero */
.hero{position:relative;overflow:hidden;padding:84px 0 72px;background:radial-gradient(900px 520px at 30% 0%,#e3edfb 0%,rgba(227,237,251,0) 70%),radial-gradient(700px 500px at 100% 30%,#eef1f6 0%,rgba(238,241,246,0) 70%)}
.hero .wrap{display:grid;grid-template-columns:1.15fr .85fr;gap:48px;align-items:center}
h1{font-size:clamp(42px,6.2vw,76px);line-height:1.02;letter-spacing:-.045em;margin:0 0 28px;font-weight:800;color:var(--ink)}
.accent{background:linear-gradient(90deg,#3b82f6,#60a5fa);-webkit-background-clip:text;background-clip:text;color:transparent}
.lead{font-size:clamp(18px,2vw,22px);line-height:1.55;color:var(--muted);max-width:32em;margin:0 0 34px}
.ctas{display:flex;flex-wrap:wrap;gap:14px;align-items:center}
.stores{display:flex;flex-wrap:wrap;gap:14px;margin-top:18px;align-items:center}
.badge{display:inline-flex;align-items:center;gap:10px;height:56px;padding:0 18px 0 14px;border-radius:12px;background:#000;color:#fff;text-decoration:none;border:1px solid #2a2a2a}
.badge small{display:block;font-size:11px;line-height:1;letter-spacing:.01em}.badge b{display:block;font-size:22px;line-height:1.1;font-weight:600;letter-spacing:-.02em}
.badge[aria-disabled]{opacity:.9;cursor:default}
.hint{color:var(--muted);font-size:15px}
.phone{position:relative;width:340px;max-width:100%;margin:0 auto;border-radius:56px;padding:12px;background:#1c1c1f;box-shadow:inset 0 0 0 2px #3a3b40,0 40px 80px rgba(16,24,40,.25)}
.phone img{width:100%;height:auto;aspect-ratio:345/750;border-radius:44px}
.phone.sm{width:290px}
/* sections */
section{padding:104px 0}
.eyebrow{display:inline-block;color:var(--blue2);font-weight:700;font-size:14px;letter-spacing:.06em;text-transform:uppercase;margin-bottom:12px}
h2{font-size:clamp(32px,4.4vw,52px);line-height:1.06;letter-spacing:-.04em;margin:0 0 18px;font-weight:800}
h3{font-size:20px;letter-spacing:-.02em;margin:16px 0 8px}
.sub{font-size:19px;color:var(--muted);max-width:40em;margin:0}
.center{text-align:center}.center .sub{margin:0 auto}
.chips{display:flex;flex-wrap:wrap;justify-content:center;gap:12px;padding:28px 0;margin:0;list-style:none}
.chips li{background:#fff;border:1px solid var(--line);border-radius:999px;padding:10px 18px;color:var(--ink2);font-weight:500;font-size:15px;box-shadow:var(--shadow)}
.grid{display:grid;gap:20px;margin-top:56px}.g3{grid-template-columns:repeat(3,1fr)}.g4{grid-template-columns:repeat(4,1fr)}
.card{background:#fff;border:1px solid var(--line);border-radius:22px;padding:28px;box-shadow:var(--shadow);text-align:left}
.card p{margin:0;color:var(--muted);font-size:16px}
.ib{width:48px;height:48px;border-radius:14px;display:grid;place-items:center;background:var(--soft);color:var(--blue2)}
.row{display:grid;grid-template-columns:1fr 1fr;gap:72px;align-items:center;padding:48px 0}
.row.flip>.media{order:2}
.media{display:flex;justify-content:center;padding:36px 0;border-radius:32px;background:radial-gradient(420px 320px at 50% 40%,#e3edfb,rgba(227,237,251,0) 75%)}
.ticks{list-style:none;padding:0;margin:26px 0 0}.ticks li{display:flex;gap:12px;align-items:flex-start;margin:12px 0;color:var(--ink2)}
.ticks li::before{content:"";flex:none;width:22px;height:22px;margin-top:2px;border-radius:50%;background:var(--soft);box-shadow:inset 0 0 0 6px var(--blue)}
.sp{height:96px}.band{background:#fff;border-top:1px solid var(--line);border-bottom:1px solid var(--line)}
.steps{counter-reset:s}.steps .card{position:relative;padding-top:64px}
.steps .card::before{counter-increment:s;content:counter(s);position:absolute;top:24px;left:28px;width:30px;height:30px;border-radius:50%;background:var(--ink);color:#fff;font-weight:700;font-size:15px;display:grid;place-items:center}
pre{margin:16px 0 0;background:#0b1220;color:#cfe0ff;border-radius:14px;padding:14px 16px;overflow-x:auto;font:13px/1.55 ui-monospace,SFMono-Regular,Menlo,monospace;white-space:pre-wrap;word-break:break-all}
.faq{max-width:780px;margin:48px auto 0}
.faq details{background:#fff;border:1px solid var(--line);border-radius:18px;padding:0 24px;margin:12px 0;box-shadow:var(--shadow)}
.faq summary{cursor:pointer;list-style:none;padding:22px 0;font-weight:600;font-size:18px;display:flex;justify-content:space-between;gap:16px}
.faq summary::-webkit-details-marker{display:none}.faq summary::after{content:"+";font-size:24px;line-height:1;color:var(--muted)}
.faq details[open] summary::after{content:"–"}.faq details p{margin:0 0 22px;color:var(--muted)}
.cta{border-radius:32px;padding:72px 32px;text-align:center;color:#fff;background:radial-gradient(600px 300px at 15% 0%,rgba(91,156,246,.55),transparent 70%),linear-gradient(120deg,#0b1220,#13254f 60%,#1e3a8a)}
.cta h2{color:#fff}.cta .sub{color:#c7d4ee;margin:0 auto 32px}
.cta .btn.grad{background:#fff;color:var(--ink);box-shadow:none}
footer{padding:64px 0 40px;border-top:1px solid var(--line);background:#fff;color:var(--muted);font-size:15px}
.fgrid{display:grid;grid-template-columns:2fr 1fr 1fr;gap:32px}
footer h4{margin:0 0 12px;color:var(--ink);font-size:15px}footer ul{list-style:none;padding:0;margin:0}footer li{margin:8px 0}
footer a{color:var(--muted);text-decoration:none}footer a:hover{color:var(--ink)}
.legal{margin-top:40px;padding-top:24px;border-top:1px solid var(--line);font-size:14px}
/* page heads */
.pagehead{padding:88px 0 40px;text-align:center;background:radial-gradient(800px 420px at 50% 0%,#e3edfb,rgba(227,237,251,0) 70%)}
.pagehead h1{font-size:clamp(40px,5.6vw,64px);margin-bottom:18px}.pagehead .lead{margin:0 auto 30px}
.plans{display:grid;grid-template-columns:repeat(4,minmax(0,1fr));gap:20px;margin-top:48px;align-items:stretch}
.plan{display:flex;flex-direction:column;background:#fff;border:1px solid var(--line);border-radius:24px;padding:30px 26px;box-shadow:var(--shadow);text-align:left;position:relative}
.plan.pop{border:2px solid var(--blue2);box-shadow:0 20px 50px rgba(37,99,235,.18)}
.plan .tag{position:absolute;top:-14px;left:26px;background:var(--blue2);color:#fff;font-size:13px;font-weight:700;letter-spacing:.04em;text-transform:uppercase;padding:6px 12px;border-radius:999px}
.plan h3{margin:0 0 6px;font-size:22px}.plan .for{color:var(--muted);margin:0;font-size:15px;min-height:44px}
.price{display:flex;align-items:baseline;gap:6px;margin:22px 0 4px;white-space:nowrap}.price b{font-size:42px;letter-spacing:-.04em;line-height:1}.price span{color:var(--muted);font-weight:500}
.yearly{color:var(--muted);font-size:14px;margin:0 0 22px;min-height:42px}.yearly strong{color:#15803d;font-weight:600}
.plan .ticks{margin:0 0 26px;flex:1}.plan .ticks li{font-size:15px;margin:10px 0}
.plan .btn{width:100%}
.fine{color:var(--muted);font-size:14px;margin:28px auto 0;max-width:46em}
.track{padding:56px 0 88px;background:radial-gradient(700px 380px at 50% 0%,#e3edfb,rgba(227,237,251,0) 70%)}
.track .wrap{max-width:560px}.track .frame{border-radius:28px;background:#fff;border:1px solid var(--line);box-shadow:0 20px 60px rgba(16,24,40,.12);padding:6px;overflow:hidden}
.track h1{font-size:clamp(34px,6vw,48px);text-align:center;margin:0 0 10px}.track .lead{text-align:center;margin:0 auto 30px;font-size:18px}
.track .help{margin-top:24px;text-align:center;color:var(--muted);font-size:15px}
@media (max-width:1100px){.plans{grid-template-columns:repeat(2,minmax(0,1fr))}}
@media (max-width:980px){.links,.right .txt{display:none}.menu{display:block}.hero .wrap,.row{grid-template-columns:1fr;gap:40px}.row.flip>.media{order:0}.g4{grid-template-columns:1fr 1fr}.g3{grid-template-columns:1fr}.fgrid{grid-template-columns:1fr 1fr}}
@media (max-width:600px){.wrap{padding:0 18px}.nav .wrap{height:66px}.right .btn.dark{display:none}section{padding:72px 0}.hero{padding:48px 0 56px}.g4{grid-template-columns:1fr}.btn.grad{width:100%}.phone{width:290px}.fgrid{grid-template-columns:1fr}.plans{grid-template-columns:1fr}}
`;

function nav(active) {
  const l = (href, label) => `<a href="${href}"${active === href ? ' aria-current="page"' : ''}>${label}</a>`;
  return `<header class="nav"><div class="wrap"><a class="brand" href="/">${LOGO}Ridgeline Ops</a>
<nav class="links" aria-label="Main">${l('/features', 'Features')}${l('/tracker', 'Client tracker')}${l('/pricing', 'Pricing')}${l('/support', 'Support')}</nav>
<div class="right"><a class="txt" href="/track">Track my service</a><a class="btn dark" href="/#download">Start 14 day free trial</a>
<details class="menu"><summary aria-label="Menu"><svg viewBox="0 0 24 24" width="22" height="22" aria-hidden="true"><path d="M4 7h16M4 12h16M4 17h16" stroke="currentColor" stroke-width="2" stroke-linecap="round"/></svg></summary>
<div class="panel">${l('/features', 'Features')}${l('/tracker', 'Client tracker')}${l('/pricing', 'Pricing')}<a href="/track">Track my service</a><a href="/support">Support</a><a href="/#download">Start free trial</a></div></details></div></div></header>`;
}

function footer() {
  return `<footer><div class="wrap"><div class="fgrid">
<div><a class="brand" href="/">${LOGO}Ridgeline Ops</a><p style="max-width:28em;margin-top:14px">The business app for snow removal and lawn care companies. Routes, storms, invoices, crews and a live tracker for your clients.</p></div>
<div><h4>Product</h4><ul><li><a href="/features">Features</a></li><li><a href="/tracker">Client tracker</a></li><li><a href="/pricing">Pricing</a></li><li><a href="/track">Track my service</a></li></ul></div>
<div><h4>Company</h4><ul><li><a href="/support">Support</a></li><li><a href="/privacy">Privacy</a></li><li><a href="/terms">Terms</a></li></ul></div>
</div><div class="legal">© ${new Date().getFullYear()} Ridgeline Ops. Apple, the Apple logo and iPhone are trademarks of Apple Inc.</div></div></footer>`;
}

function layout({ title, description, body, active, canonical }) {
  return `<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
<title>${esc(title)}</title><meta name="description" content="${esc(description)}"><meta name="theme-color" content="#f7f8fa"><meta name="color-scheme" content="light">
<meta property="og:title" content="${esc(title)}"><meta property="og:description" content="${esc(description)}"><meta property="og:type" content="website">
${canonical ? `<link rel="canonical" href="${esc(canonical)}">` : ''}<style>${CSS}</style></head><body>
<a class="skip" href="#main">Skip to content</a>${nav(active)}<main id="main">${body}</main>${footer()}</body></html>`;
}

const phone = (img, alt, cls = '') => `<div class="phone ${cls}"><img src="/site/${img}.jpg" alt="${esc(alt)}" width="345" height="750" decoding="async"></div>`;
const card = ([i, t, d]) => `<div class="card"><div class="ib">${icon(i)}</div><h3>${esc(t)}</h3><p>${esc(d)}</p></div>`;
const ticks = (items) => `<ul class="ticks">${items.map((x) => `<li>${esc(x)}</li>`).join('')}</ul>`;
const row = ({ img, alt, eyebrow, title, text, items, flip }) => `<div class="row${flip ? ' flip' : ''}"><div class="media">${phone(img, alt, 'sm')}</div>
<div><span class="eyebrow">${esc(eyebrow)}</span><h2>${esc(title)}</h2><p class="sub">${esc(text)}</p>${items ? ticks(items) : ''}</div></div>`;

function stores(config) {
  return config.appStoreUrl
    ? `<a class="badge" href="${esc(config.appStoreUrl)}">${APPLE}<span><small>Download on the</small><b>App Store</b></span></a>`
    : `<span class="badge" aria-disabled="true">${APPLE}<span><small>Coming soon on the</small><b>App Store</b></span></span>`;
}
const trial = (config, label = 'Start 14 day free trial') => `<a class="btn grad" href="${esc(config.appStoreUrl || '#download')}">${label} ${ARROW}</a>`;

function cta(config) {
  return `<section id="download" style="padding-top:0"><div class="wrap"><div class="cta"><h2>Ready for the next storm?</h2>
<p class="sub">Set up your business in minutes. Free for 14 days, and your crew never pays.</p>
<div class="ctas" style="justify-content:center">${trial(config)}</div><div class="stores" style="justify-content:center">${stores(config)}</div></div></div></section>`;
}

function home(config) {
  const body = `
<section class="hero" aria-labelledby="h"><div class="wrap">
  <div><h1 id="h">Business app for <span class="accent">snow &amp; lawn pros.</span></h1>
    <p class="lead">Manage clients, routes, storms, quotes, invoices and payments in one app. Your clients watch the plow arrive with a live tracker.</p>
    <div class="ctas">${trial(config)}</div><div class="stores">${stores(config)}<span class="hint">Built for iPhone</span></div></div>
  <div>${phone('home', 'Ridgeline Ops home screen with today’s jobs, next stop and money owed')}</div>
</div></section>
<div class="band"><ul class="chips wrap" aria-label="Built for"><li>Snow plowing</li><li>Salting</li><li>Sidewalks</li><li>Lawn mowing</li><li>Spring &amp; fall cleanups</li><li>Seasonal contracts</li></ul></div>
<section class="center" aria-labelledby="w"><div class="wrap"><span class="eyebrow">Why Ridgeline</span>
  <h2 id="w">Less driving. Less paperwork.<br>More paid pushes.</h2><p class="sub">Replace the spreadsheet, the group text and the invoice book with one app your whole crew can use.</p>
  <div class="grid g3">${[
    ['route', 'Routes in one tap', 'Optimize every stop with real drive times, then start turn-by-turn directions.'],
    ['pin', 'A tracker clients love', 'Clients see the truck, their arrival time and how many stops are before them.'],
    ['invoice', 'Get paid faster', 'Invoice by email or text in seconds and get paid with your own pay links.'],
  ].map(card).join('')}</div></div></section>
<section style="padding-top:0" aria-label="Highlights"><div class="wrap">
  ${row({ img: 'route', alt: 'Route planner with 17 numbered stops', eyebrow: 'Smart routes', title: '17 stops. One tap. Best order.', text: 'Every driveway numbered on the map, with the fastest loop drawn for you.', items: ['Start, finish and a lunch break built in', 'Arrival time at every stop', 'Drag to reorder, or optimize again'] })}
  ${row({ img: 'storm', alt: 'Start a storm screen', eyebrow: 'Storm mode', title: 'Snowing? Start a storm.', text: 'Enter the snowfall and Ridgeline picks every site over its trigger, in priority order.', items: ['Forecasts from the National Weather Service', 'Biggest accounts first', 'Every push counted for billing'], flip: true })}
  ${row({ img: 'tracker', alt: 'Client tracker with arrival time', eyebrow: 'Client tracker', title: 'Your clients watch the plow arrive.', text: 'Every client on today’s route gets a live page, with no app to download.', items: ['Arrival time from your crew’s phone', 'Tip the driver with Venmo, PayPal or Cash App', 'Notes and reviews for your business'] })}
  <div class="center"><a class="btn line" href="/features">See every feature ${ARROW}</a></div>
</div></section>
<section class="band" aria-labelledby="q"><div class="wrap center"><span class="eyebrow">Questions</span><h2 id="q">Good to know</h2>
<div class="faq" style="text-align:left">
<details><summary>Do my employees have to pay?</summary><p>No. You pay for your business. Employees sign in on their own phones with the login you make for them, and you choose what each one can see.</p></details>
<details><summary>Do my clients need an app?</summary><p>No. Clients open the tracker on this website or on yours, and sign in with their email and house number. You can also send each client a private link.</p></details>
<details><summary>Where is my data kept?</summary><p>Your business records are saved on your own iPhone, iPad or Mac. Only what the client tracker needs is sent to the server. Read the <a href="/privacy">privacy policy</a>.</p></details>
<details><summary>How long is the free trial?</summary><p>14 days with every feature unlocked. Nothing is charged until you choose a plan, and if you don't, you stay on the Free plan with your records kept. Paid plans start at $14.99 a month: <a href="/pricing">see pricing</a>.</p></details>
</div></div></section>
<div class="sp"></div>${cta(config)}`;
  return layout({ title: 'Ridgeline Ops · Business app for snow removal & lawn care', description: 'Routes, storms, invoices, crews and a live client tracker for snow removal and lawn care businesses.', body, active: '/', canonical: config.publicUrl ? `${config.publicUrl}/` : '' });
}

function features(config) {
  const groups = [
    ['In the field', 'Everything your crew needs from the yard to the last driveway.', [
      ['route', 'Smart routes', 'Optimized stop order with real drive times, start and finish points and a break.'],
      ['snow', 'Storm mode', 'Snowfall triggers, priority order and per-push billing for every storm.'],
      ['camera', 'Proof of service', 'Photos stamped with time, GPS and weather, with a log that can’t be changed later.'],
      ['clock', 'Time clock', 'Crew hours by job, ready for payroll and timesheets.'],
    ]],
    ['In the office', 'Run the business side without a laptop.', [
      ['users', 'Clients & properties', 'Gate codes, notes, photos, balances and history. Import from Contacts.'],
      ['quote', 'Quotes', 'Send a price and turn it into a job when they say yes.'],
      ['invoice', 'Invoices', 'Seasonal, per-push and per-inch pricing. Part payments and reminders.'],
      ['chart', 'Profit & expenses', 'Revenue, expenses, crew pay and margin. Export for your accountant.'],
    ]],
    ['Your team', 'Bring your crew along at no extra cost.', [
      ['team', 'Crew logins', 'Employees sign in on their own phones. Always free for them.'],
      ['shield', 'Permissions', 'Choose what each person sees: jobs, clients, pay or money.'],
      ['calendar', 'Calendar', 'Snow and lawn work on one calendar, with repeating jobs.'],
      ['bell', 'Reminders', 'Tomorrow’s first job, overdue invoices and storm alerts.'],
    ]],
  ];
  const body = `
<section class="pagehead" aria-labelledby="h"><div class="wrap"><span class="eyebrow">Features</span>
<h1 id="h">Everything you need to <span class="accent">run the route.</span></h1>
<p class="lead">One app for the truck and the office, built for snow removal and lawn care companies.</p><div class="ctas" style="justify-content:center">${trial(config)}</div></div></section>
<section style="padding-top:40px"><div class="wrap">
${row({ img: 'home', alt: 'Home screen', eyebrow: 'Your day at a glance', title: 'Open the app and know your day.', text: 'Jobs today, the next stop, money owed and the forecast, the moment you open Ridgeline Ops.', items: ['Today’s jobs in order', 'Overdue invoices flagged', 'Weather for your area'] })}
${row({ img: 'invoice', alt: 'Invoice screen', eyebrow: 'Get paid', title: 'Invoice in seconds.', text: 'Bill a storm, a season or a single push and send it by email or text.', items: ['PDF invoices with your business name', 'Your own pay links: keep every dollar', 'Record checks, cash and part payments'], flip: true })}
${row({ img: 'assistant', alt: 'AI assistant chat', eyebrow: 'AI assistant', title: 'Just ask. It handles the rest.', text: 'Ask what’s on today, create invoices or add jobs in plain English, right inside the app.', items: ['“What’s on for today?”', '“Invoice Pat Miller for a driveway push”', 'You review everything before it’s sent'] })}
</div></section>
${groups.map(([t, s, items], i) => `<section class="${i % 2 === 0 ? 'band' : ''} center" aria-label="${esc(t)}"><div class="wrap"><span class="eyebrow">${esc(t)}</span><h2>${esc(s)}</h2><div class="grid g4">${items.map(card).join('')}</div></div></section>`).join('')}
<div class="sp"></div>${cta(config)}`;
  return layout({ title: 'Features · Ridgeline Ops', description: 'Routes, storm mode, invoices, quotes, crews, proof of service and an AI assistant for snow and lawn businesses.', body, active: '/features', canonical: config.publicUrl ? `${config.publicUrl}/features` : '' });
}

function tracker(config, origin) {
  const host = origin.replace(/^https?:\/\//, '');
  const embed = `<div data-ridgeline></div>\n<script src="${origin}/embed.js" async></script>`;
  const body = `
<section class="hero" aria-labelledby="h"><div class="wrap">
  <div><span class="eyebrow">Client tracker</span><h1 id="h">A live tracker your <span class="accent">clients will love.</span></h1>
    <p class="lead">Every client on today’s route gets a live page with the truck on the map, their arrival time and how many stops are before them. No app for them to download.</p>
    <div class="ctas">${trial(config)}<a class="btn line" href="/track">See the client view</a></div></div>
  <div>${phone('tracker', 'Client tracker showing the arrival window and 3 stops before the house')}</div>
</div></section>
<section class="band center" aria-labelledby="how"><div class="wrap"><span class="eyebrow">How it works</span><h2 id="how">Set up once. It runs itself.</h2>
<div class="grid g3 steps">${[
    ['route', 'Plan your route', 'Every client address on today’s route is added to the tracker automatically.'],
    ['phone', 'Your crew drives', 'Arrival times come from your crew’s phone, using each property’s average time and the drive between stops.'],
    ['heart', 'Clients follow along', 'They watch the truck, then tip the driver, leave a note or a review.'],
  ].map(card).join('')}</div></div></section>
<section aria-label="What clients see"><div class="wrap">
${row({ img: 'tracker', alt: 'Client tracker', eyebrow: 'What clients see', title: 'Fewer “when are you coming?” calls.', text: 'Your business name, a live map and an arrival time that updates as your crew finishes each stop.', items: ['“Arriving in about 25 min” from the crew’s live location', '“3 stops before your house”', 'Tip the driver, send a coffee, leave a review', 'Leave a note for the driver'], flip: true })}
</div></section>
<section class="band center" aria-labelledby="share"><div class="wrap"><span class="eyebrow">Share it your way</span><h2 id="share">On our site, your site, or a private link.</h2>
<div class="grid g3">
  <div class="card"><div class="ib">${icon('link')}</div><h3>Send them here</h3><p>Clients go to <strong>${esc(host)}/track</strong> and sign in with their email and house number.</p></div>
  <div class="card"><div class="ib">${icon('key')}</div><h3>Private link</h3><p>Each client gets a link that opens straight to their tracker with no sign-in. Text it or print it as a QR code.</p></div>
  <div class="card"><div class="ib">${icon('code')}</div><h3>Embed on your website</h3><p>Paste two lines on any page of your site:</p><pre>${esc(embed)}</pre></div>
</div></div></section>
<div class="sp"></div>${cta(config)}`;
  return layout({ title: 'Client tracker · Ridgeline Ops', description: 'A live tracker for snow removal clients: truck on the map, arrival time, stops before their house, tips and reviews.', body, active: '/tracker', canonical: config.publicUrl ? `${config.publicUrl}/tracker` : '' });
}

/**
 * List prices: the placeholders in the app's Sources/RidgelineCore/PlanConfig.swift (the one plan config). Update both, and
 * App Store Connect, together. Plans are only sold in the app through the App Store.
 */
export const PLANS = [
  { id: 'free', name: 'Free', for: 'For a small route run by the owner.', monthly: '0', yearly: '', phones: 'Just the owner',
    items: ['Up to 15 clients and 20 properties', 'Route planner, proof of service and verified weather', 'Quotes, invoices and time clock', 'One saved route'] },
  { id: 'solo', name: 'Solo', for: 'For the owner-operator running their own route.', monthly: '14.99', yearly: '149.99', phones: '1 team member',
    items: ['No caps on clients, properties or routes', 'Client pages and website tracker', 'Card payments, QuickBooks Online sync', 'Claim packets, storm and property reports'] },
  { id: 'crew', name: 'Crew', for: 'For a crew with trucks and subs.', monthly: '39.00', yearly: '390.00', phones: 'No limit on team members', popular: true,
    items: ['Everything in Solo', 'Storm dispatch, live board and crew map', 'Subcontractors, their pay and timesheet approval', 'Automatic client emails and email blasts to your client lists', 'Custom permissions for each person'] },
];

/** The Winter pass: Crew for one winter, paid once in the app (does not renew). Matches PlanConfig.seasonPass. */
export const WINTER_PASS = { name: 'Winter pass', price: '129.99', until: 'April 30' };

function pricing(config) {
  const plan = (p) => `<div class="plan${p.popular ? ' pop' : ''}">${p.popular ? '<span class="tag">Most popular</span>' : ''}
<h3>${esc(p.name)}</h3><p class="for">${esc(p.for)}</p>
<div class="price"><b>$${esc(p.monthly)}</b><span>/month</span></div>
<p class="yearly">${p.yearly ? `or $${esc(p.yearly)} a year, <strong>2 months free</strong>` : 'Free for as long as you like'}</p>
${ticks([p.phones, ...p.items])}
<a class="btn ${p.popular ? 'dark' : 'line'}" href="${esc(config.appStoreUrl || '#download')}">Start free trial</a></div>`;
  const body = `
<section class="pagehead" aria-labelledby="h"><div class="wrap"><span class="eyebrow">Pricing</span>
<h1 id="h">One price for your business. <span class="accent" style="white-space:nowrap">No add&#8209;ons.</span></h1>
<p class="lead">Pay for the business, not for each person. No per-user fees, and your crew never pays. Every new account gets 14 days of Crew free, then stays on Free unless you pick a plan.</p></div></section>
<section style="padding-top:8px" aria-label="Plans"><div class="wrap center">
<div class="plans">${PLANS.map(plan).join('')}
<div class="plan"><h3>${esc(WINTER_PASS.name)}</h3><p class="for">Only plow in winter? Pay once for the season.</p>
<div class="price"><b>$${esc(WINTER_PASS.price)}</b><span>/winter</span></div><p class="yearly">Crew until ${esc(WINTER_PASS.until)}, does not renew</p>
${ticks(['Everything in Crew', 'One payment in the app', 'Nothing to cancel in spring', 'Your records stay on Free after it ends'])}
<a class="btn line" href="${esc(config.appStoreUrl || '#download')}">Get the app</a></div>
</div>
<p class="fine">Prices in US dollars and may differ in the App Store. Plans are bought in the app with your Apple ID. Monthly and yearly plans renew until you cancel in your iPhone settings; the Winter pass does not renew. Taxes may apply.</p>
</div></section>
<section class="band center" aria-labelledby="inc"><div class="wrap"><span class="eyebrow">In every plan</span><h2 id="inc">Everything included. Nothing extra to buy.</h2>
<p class="sub">Many field service apps charge for each user and sell extras as add-ons. Every Ridgeline Ops plan includes all of this.</p>
<div class="grid g4">${[
    ['route', 'Smart routes', 'Optimized stop order with Apple Maps drive times.'],
    ['pin', 'Live client tracker', 'Truck on the map and arrival times for every client.'],
    ['snow', 'Storm mode', 'Snowfall triggers, priority order and per-push billing.'],
    ['invoice', 'Quotes & invoices', 'PDF invoices with your own pay links.'],
    ['clock', 'Time clock', 'Crew hours by job, ready for payroll.'],
    ['camera', 'Proof of service', 'Photos stamped with time, GPS and weather.'],
    ['chart', 'Profit & expenses', 'Revenue, costs and margin by job.'],
    ['spark', 'AI assistant', 'Ask in plain English to add jobs or create invoices.'],
  ].map(card).join('')}</div></div></section>
<section aria-labelledby="q"><div class="wrap center"><span class="eyebrow">Questions</span><h2 id="q">Pricing questions</h2>
<div class="faq" style="text-align:left">
<details><summary>Who counts as a team member?</summary><p>Each employee, office person or subcontractor with their own login. You, the owner, never count. Crew has no limit.</p></details>
<details><summary>Can I change plans later?</summary><p>Yes. Move up or down at any time in the app. Apple adjusts the price for the rest of your billing period.</p></details>
<details><summary>I only plow in winter. Do I have to pay all year?</summary><p>No. Buy the Winter pass once, or choose monthly and cancel when the season ends. Afterwards you are on Free: your records stay on your phone, ready for next season.</p></details>
<details><summary>Are there setup fees or contracts?</summary><p>No setup fees and no contracts. Monthly plans can be cancelled at any time.</p></details>
</div></div></section>
${cta(config)}`;
  return layout({ title: 'Pricing · Ridgeline Ops', description: 'Simple pricing for snow removal and lawn care businesses. Free, Solo $14.99 and Crew $39 a month, or a Winter pass. No per-user fees, no add-ons.', body, active: '/pricing', canonical: config.publicUrl ? `${config.publicUrl}/pricing` : '' });
}

function track(config) {
  const body = `<section class="track" aria-labelledby="h"><div class="wrap">
  <h1 id="h" class="vh">Track your service</h1>
  <div class="frame"><div data-ridgeline data-mode="tracker"></div></div>
  <noscript><p class="help"><a href="/embed/tracker">Open the tracker</a></p></noscript>
  <p class="help">Is this your business? <a href="/tracker">Give your clients a tracker</a></p>
</div></section><script src="/embed.js" async></script>`;
  return layout({ title: 'Track your service · Ridgeline Ops', description: 'See when your snow removal crew will arrive.', body, active: '/track', canonical: config.publicUrl ? `${config.publicUrl}/track` : '' });
}

export function createSite(config = {}) {
  const images = new Map();
  for (const n of IMAGES) {
    try { images.set(n, fs.readFileSync(path.join(DIR, `${n}.jpg`))); } catch { /* a missing image is just not served */ }
  }
  const originOf = (req) => {
    if (config.publicUrl) return config.publicUrl;
    const host = String(req.headers.host || '');
    if (!/^[A-Za-z0-9.-]{1,253}(:\d{1,5})?$/.test(host)) return 'https://ridgelineops.app';
    const local = /^(localhost|127\.0\.0\.1)(:\d+)?$/.test(host);
    return `${local ? 'http' : 'https'}://${host}`;
  };
  const clean = (rawUrl) => {
    const p = (rawUrl || '').split('?')[0];
    return p.length > 1 ? p.replace(/\/+$/, '') : p;
  };
  return {
    matches(rawUrl) {
      const p = clean(rawUrl);
      return PAGES.has(p) || p.startsWith('/site/');
    },
    handle(req, res) {
      const p = clean(req.url);
      if (req.method !== 'GET' && req.method !== 'HEAD') {
        res.writeHead(405, { allow: 'GET, HEAD', 'content-type': 'text/plain; charset=utf-8' });
        return res.end('Method not allowed');
      }
      if (p.startsWith('/site/')) {
        const m = p.match(/^\/site\/([a-z]+)\.jpg$/);
        const body = m && images.get(m[1]);
        if (!body) { res.writeHead(404, { 'content-type': 'text/plain; charset=utf-8' }); return res.end('Not found'); }
        res.writeHead(200, { 'content-type': 'image/jpeg', 'content-length': body.length, 'cache-control': 'public, max-age=604800', 'x-content-type-options': 'nosniff' });
        return res.end(req.method === 'HEAD' ? undefined : body);
      }
      const html = p === '/features' ? features(config)
        : p === '/tracker' ? tracker(config, originOf(req))
        : p === '/pricing' ? pricing(config)
        : p === '/track' ? track(config)
        : home(config);
      const buf = Buffer.from(html);
      res.writeHead(200, { ...HEADERS, 'content-type': 'text/html; charset=utf-8', 'content-length': buf.length, 'cache-control': 'public, max-age=300' });
      return res.end(req.method === 'HEAD' ? undefined : buf);
    },
  };
}

/** PUBLIC_URL: the site's address (for links and the embed code). APP_STORE_URL: the App Store page, once the app is live.
 *  SUPPORT_EMAIL: read for compatibility; the pricing page no longer has a Fleet quote (plans are only sold in the app). */
export function loadSiteConfig(env = process.env) {
  let publicUrl = '';
  try { if (env.PUBLIC_URL) publicUrl = new URL(env.PUBLIC_URL).origin; } catch { /* ignored, like the portal does */ }
  let appStoreUrl = '';
  try { if (env.APP_STORE_URL && new URL(env.APP_STORE_URL).protocol === 'https:') appStoreUrl = env.APP_STORE_URL; } catch { /* not a link */ }
  const supportEmail = /^[^\s@<>"']{1,64}@[A-Za-z0-9.-]{1,190}\.[A-Za-z]{2,}$/.test(env.SUPPORT_EMAIL || '') ? env.SUPPORT_EMAIL : '';
  return { publicUrl, appStoreUrl, supportEmail };
}
