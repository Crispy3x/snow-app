import http from 'node:http';
import { createHandler, loadConfig } from './server.mjs';
import { createPortal, loadPortalConfig } from './portal.mjs';
import { createAi, loadAiConfig } from './ai.mjs';
import { createSite, loadSiteConfig } from './site.mjs';
import { createFeedback, loadFeedbackConfig } from './feedback.mjs';
import { createCrash, loadCrashConfig } from './crash.mjs';
import { createPricingGuide } from './pricingguide.mjs';

/** One server: the website (site.mjs), client pages and owner portal API from portal.mjs, drive times from server.mjs. */
export function createFullServer(routingConfig, portalConfig, deps = {}, aiConfig = loadAiConfig(), feedbackConfig = loadFeedbackConfig(), crashConfig = loadCrashConfig()) {
  const routing = createHandler(routingConfig, deps.routing || {});
  const portal = createPortal(portalConfig, deps.portal || {});
  // The assistant's allowance is per business: it asks the tracker which business a business key or crew key belongs to.
  const ai = createAi(aiConfig, { companyForKey: (key) => portal.companyForKey(key), ...(deps.ai || {}) });
  const site = createSite(deps.site || loadSiteConfig());
  // In-app feedback is emailed to SUPPORT_EMAIL (feedback.mjs); a business key also counts as a caller.
  const feedback = createFeedback(feedbackConfig, { companyForKey: (key) => portal.companyForKey(key), ...(deps.feedback || {}) });
  // Crash and freeze reports from the app (crash.mjs): kept, and emailed in short to SUPPORT_EMAIL.
  const crash = createCrash(crashConfig, { companyForKey: (key) => portal.companyForKey(key), ...(deps.crash || {}) });
  // The pricing guide's market prices (pricingguide.mjs): public, so installed apps get new prices without an update.
  const pricingGuide = createPricingGuide(deps.pricingGuide || {});
  const server = http.createServer((req, res) => {
    if (pricingGuide.matches(req.url)) { pricingGuide.handle(req, res); return; }
    if (site.matches(req.url)) { site.handle(req, res); return; }
    if (feedback.matches(req.url)) { feedback.handle(req, res); return; }
    if (crash.matches(req.url)) { crash.handle(req, res); return; }
    if (portal.matches(req.url)) { portal.handle(req, res); return; }
    if (ai.matches(req.url)) { ai.handle(req, res); return; }
    routing(req, res);
  });
  server.portal = portal;
  server.ai = ai;
  server.crash = crash;
  return server;
}

export { loadConfig, loadPortalConfig, loadAiConfig, loadFeedbackConfig, loadCrashConfig };
