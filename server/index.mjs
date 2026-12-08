import { createFullServer, loadConfig, loadPortalConfig, loadAiConfig, loadFeedbackConfig, loadCrashConfig } from './app.mjs';
import { feedbackSetupProblem } from './feedback.mjs';
import { crashEmailProblem } from './crash.mjs';

const config = loadConfig();
const portalConfig = loadPortalConfig();
const aiConfig = loadAiConfig();
const feedbackConfig = loadFeedbackConfig();
const crashConfig = loadCrashConfig();
if (config.tokens.length === 0) {
  console.error('API_TOKENS is empty: set at least one token, or nobody can call this server.');
  process.exit(1);
}
if (!config.googleKey) console.warn('GOOGLE_MAPS_API_KEY is not set: drive-time requests return 503 (the app can use Apple Maps instead).');
if (!portalConfig.resendKey || !portalConfig.fromEmail) console.warn('RESEND_API_KEY or FROM_EMAIL is not set: sending email returns 503.');
if (!portalConfig.dataFile) console.warn('PORTAL_DATA_FILE is not set: client requests are kept in memory and lost on restart.');
if (portalConfig.embedOriginsInvalid.length) console.warn(`EMBED_ORIGINS has entries that are not website origins (like https://example.com), ignored: ${portalConfig.embedOriginsInvalid.join(' ')}`);
if (process.env.PORTAL_LOOKUP) console.warn('PORTAL_LOOKUP is no longer used: website tracker visitors always sign in with their email address and house number. You can remove it.');
if (portalConfig.embedOrigins === null) console.warn('EMBED_ORIGINS is not set: any website may show the /embed widget in a frame. Set it to your own site, for example https://ridgeplow.com https://www.ridgeplow.com');
if (!portalConfig.noticeKey) console.warn('NOTICE_KEY and API_TOKENS are not set: automatic customer emails are off (no key to encrypt the stored addresses).');
if (!process.env.NOTICE_KEY) console.warn('NOTICE_KEY is not set: client email addresses for automatic emails are encrypted with a key made from API_TOKENS. Set NOTICE_KEY so a token change does not affect them.');
if (!aiConfig.apiKey) console.warn('ANTHROPIC_API_KEY is not set: the in-app assistant is off (the app shows it as not set up).');
else if (aiConfig.maxTokens < 8000) console.warn(`AI_MAX_TOKENS is ${aiConfig.maxTokens}: answers that need thinking plus a tool call are often cut off below 8000. Remove the setting or use 16000.`);
if (feedbackSetupProblem(feedbackConfig)) console.warn(`${feedbackSetupProblem(feedbackConfig)} In-app feedback returns 503 and the app keeps it to try again later.`);
if (crashEmailProblem(crashConfig)) console.warn(crashEmailProblem(crashConfig));
if (!crashConfig.dataFile) console.warn('CRASH_DATA_FILE is not set: crash reports are kept in memory only and lost on restart (they are still emailed).');
createFullServer(config, portalConfig, {}, aiConfig, feedbackConfig, crashConfig).listen(config.port, () => console.log(`Ridgeline server listening on ${config.port}`));
