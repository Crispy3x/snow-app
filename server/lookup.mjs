// Signing in to the website tracker with an email address and a house number instead of a property code.
// The phone never sends email addresses. Per site it sends one hash (see Sources/RidgelineCore/PortalLookup.swift):
//   lookup = sha256("<salt>|<normalized email>|<house number>")   lowercase hex
// plus the business's random salt (lookupSalt). This file hashes what a visitor typed the same way and compares in
// constant time. What was typed is never stored or logged.
import crypto from 'node:crypto';

export const SALT_RE = /^[0-9a-f]{32}$/;
export const HASH_RE = /^[0-9a-f]{64}$/;
export const LOOKUP_FAIL = "We couldn't find your service. Check your email and house number.";
const ZERO = Buffer.alloc(32);

/** Trimmed and lowercased; dots and plus tags are kept ("Pat.Miller+snow@Example.com " -> "pat.miller+snow@example.com").
 *  Empty when it is not email-shaped (no @, spaces inside, over 254 characters).
 *  Must stay the same as PortalLookup.normalizeEmail in the app. */
export function normalizeEmail(raw) {
  if (typeof raw !== 'string') return '';
  const e = raw.trim().toLowerCase();
  if (!e || e.length > 254 || /\s/.test(e)) return '';
  const at = e.indexOf('@');
  return at > 0 && at < e.length - 1 ? e : '';
}

/** Leading digits only: "14B" -> "14". The app takes the same from the start of the site address. */
export function houseNumberOf(raw) {
  const m = (typeof raw === 'string' ? raw.trim() : '').match(/^[0-9]{1,10}/);
  return m ? m[0] : '';
}

export const lookupHash = (salt, email, number) => crypto.createHash('sha256').update(`${salt}|${email}|${number}`).digest();

/** Same list as the app's ReviewLink.allowedHosts: https only, no login, port or fragment, known review sites only. */
const REVIEW_HOSTS = ['g.page', 'google.com', 'maps.app.goo.gl', 'search.google.com', 'yelp.com', 'facebook.com', 'nextdoor.com'];
export function cleanReviewUrl(v) {
  if (typeof v !== 'string' || v.length > 500 || /\s/.test(v)) return '';
  let u; try { u = new URL(v); } catch { return ''; }
  if (u.protocol !== 'https:' || u.username || u.password || u.port || u.hash) return '';
  const host = u.hostname.toLowerCase();
  return REVIEW_HOSTS.some((h) => host === h || host.endsWith('.' + h)) ? u.href : '';
}

/** Compares a stored hex hash with the candidate in constant time. A missing or malformed hash compares against zeros. */
function matches(storedHex, candidate) {
  const ok = HASH_RE.test(storedHex || '');
  const hit = crypto.timingSafeEqual(ok ? Buffer.from(storedHex, 'hex') : ZERO, candidate);
  return ok && hit;
}

/** @param o { config, getState, clientIp, now } */
export function createLookup({ config, getState, clientIp, now = () => Date.now() }) {
  const windowMs = Math.max(1, config.lookupWindowMinutes ?? 10) * 60_000;
  const perIp = config.lookupPerIp ?? 10;
  const globalCap = config.lookupGlobal ?? 300;
  const hits = new Map();
  let all = [];

  /** Every try counts, found or not: 10 per connection and a cap for the whole server per window. */
  function allowed(req) {
    const t = now(); const ip = clientIp(req);
    all = all.filter((x) => t - x < windowMs);
    const mine = (hits.get(ip) ?? []).filter((x) => t - x < windowMs);
    if (mine.length >= perIp || all.length >= globalCap) { hits.set(ip, mine); return false; }
    mine.push(t); all.push(t); hits.set(ip, mine);
    if (hits.size > 5000) for (const [k, v] of hits) if (!v.length || t - v[v.length - 1] >= windowMs) hits.delete(k);
    return true;
  }

  /** { token } on exactly one match (among `owner`'s pages when given), otherwise { fail: true }. The same work is done whether or not anything matches. */
  function find(email, houseNumber, owner = '') {
    const e = normalizeEmail(email);
    const num = houseNumberOf(houseNumber);
    // `owner`: only that business's pages (its website widget says which business it is for).
    const snaps = owner ? Object.fromEntries(Object.entries(getState().snapshots).filter(([, s]) => s.owner === owner)) : getState().snapshots;
    // Only the most recent publish of each business counts: a deleted client's old page is not found by email.
    const latest = new Map();
    for (const s of Object.values(snaps)) if (s.lookupSalt && s.publishedAt) latest.set(s.lookupSalt, Math.max(latest.get(s.lookupSalt) ?? 0, s.publishedAt));
    const cache = new Map();
    const hashFor = (salt) => {
      if (!cache.has(salt)) cache.set(salt, lookupHash(salt, e || '-', num || '-'));
      return cache.get(salt);
    };
    const found = [];
    for (const [token, s] of Object.entries(snaps)) {
      if (!s.lookupSalt || s.publishedAt !== latest.get(s.lookupSalt)) continue;
      if (matches(s.lookup, hashFor(s.lookupSalt)) && e && num) found.push(token);
    }
    return found.length === 1 ? { token: found[0] } : { fail: true };
  }

  return { allowed, find };
}
