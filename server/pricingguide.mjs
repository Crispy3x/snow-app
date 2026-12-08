// GET /v1/pricing-guide: the pricing guide's market price ranges, so prices can be refreshed without an app update.
// No token is needed: the guide is public. The app ships its own copy (Sources/RidgelineCore/PricingGuideData.swift)
// and only uses this one when it is valid and has a higher `version`.
//
// KEEP IN STEP: pricing-guide.json is written from the app's copy (PG_WRITE_JSON=1 swift test --filter PricingGuideTests)
// and the Swift tests check the two match. To change prices: edit the Swift data, raise its version, rewrite this file.
import fs from 'node:fs';
import crypto from 'node:crypto';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

export const PRICING_GUIDE_PATH = '/v1/pricing-guide';
const DEFAULT_FILE = path.join(path.dirname(fileURLToPath(import.meta.url)), 'pricing-guide.json');

/** The guide as text, or null when the file is missing or is not a guide (an object with a numeric version and items). */
export function loadGuideText(file = DEFAULT_FILE) {
  let text;
  try { text = fs.readFileSync(file, 'utf8'); } catch { return null; }
  try {
    const g = JSON.parse(text);
    if (!g || typeof g !== 'object' || !Number.isInteger(g.version) || !Array.isArray(g.items) || g.items.length === 0) return null;
    return JSON.stringify(g);
  } catch { return null; }
}

export function createPricingGuide({ file = DEFAULT_FILE, text } = {}) {
  const body = text === undefined ? loadGuideText(file) : text;
  const etag = body ? `"${crypto.createHash('sha256').update(body).digest('hex').slice(0, 32)}"` : null;
  return {
    matches(url) {
      const p = (url || '').split('?')[0];
      return p === PRICING_GUIDE_PATH;
    },
    handle(req, res) {
      if (req.method !== 'GET' && req.method !== 'HEAD') {
        res.writeHead(405, { allow: 'GET, HEAD', 'content-type': 'application/json' });
        res.end(JSON.stringify({ error: 'method not allowed' }));
        return;
      }
      if (!body) {
        res.writeHead(503, { 'content-type': 'application/json', 'cache-control': 'no-store' });
        res.end(JSON.stringify({ error: 'pricing guide unavailable' }));
        return;
      }
      const headers = { etag, 'cache-control': 'public, max-age=3600', 'access-control-allow-origin': '*' };
      if (req.headers['if-none-match'] === etag) {
        res.writeHead(304, headers);
        res.end();
        return;
      }
      res.writeHead(200, { ...headers, 'content-type': 'application/json; charset=utf-8', 'content-length': Buffer.byteLength(body) });
      res.end(req.method === 'HEAD' ? undefined : body);
    },
  };
}
