import http from 'node:http';
import { createHandler, loadConfig } from './server.mjs';
import { createPortal, loadPortalConfig } from './portal.mjs';
import { createAi, loadAiConfig } from './ai.mjs';
import { createSite, loadSiteConfig } from './site.mjs';

/** One server: the website (site.mjs), client pages and owner portal API from portal.mjs, drive times from server.mjs. */
export function createFullServer(routingConfig, portalConfig, deps = {}, aiConfig = loadAiConfig()) {
  const routing = createHandler(routingConfig, deps.routing || {});
  const portal = createPortal(portalConfig, deps.portal || {});
  // The assistant's allowance is per business: it asks the tracker which business a business key or crew key belongs to.
  const ai = createAi(aiConfig, { companyForKey: (key) => portal.companyForKey(key), ...(deps.ai || {}) });
  const site = createSite(deps.site || loadSiteConfig());
  const server = http.createServer((req, res) => {
    if (site.matches(req.url)) { site.handle(req, res); return; }
    if (portal.matches(req.url)) { portal.handle(req, res); return; }
    if (ai.matches(req.url)) { ai.handle(req, res); return; }
    routing(req, res);
  });
  server.portal = portal;
  server.ai = ai;
  return server;
}

export { loadConfig, loadPortalConfig, loadAiConfig };
