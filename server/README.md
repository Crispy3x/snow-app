# Ridgeline routing proxy

A small server between the app and Google's Routes API. It exists so that:
- the **Google key never ships inside the app** (anything in an app can be extracted),
- **cost is capped** per customer per day,
- repeat requests are **cached**,
- the app gets one simple answer: a drive-time matrix.

Zero dependencies. Node 20 or newer.

## Run it
```
cd server
export GOOGLE_MAPS_API_KEY=...        # the Google key; keep it only here
export API_TOKENS=token-one,token-two # one secret per app/customer; the app sends it as a Bearer token
node index.mjs                        # listens on PORT (default 8080)
```
Put it behind HTTPS (any host that terminates TLS for you). Never send tokens over plain HTTP outside local testing.

## Settings (environment variables)
| Variable | Default | What it does |
|---|---|---|
| `GOOGLE_MAPS_API_KEY` | none | Required for real answers. Without it requests get 503. |
| `API_TOKENS` | none | Comma-separated accepted tokens. The server refuses to start with none. |
| `PORT` | 8080 | Port to listen on. |
| `MAX_POINTS` | 30 | Most points (depot plus stops) per request. A 30-point matrix is 900 elements, about $9 at the list price I found earlier (check current pricing). |
| `MAX_ELEMENTS_PER_REQUEST` | 100 | Size of each upstream request. Raise to 625 only after confirming the current Google limit for traffic-aware requests. |
| `CACHE_TTL_SECONDS` | 300 | How long an identical request is served from memory. Confirm Google's terms on caching before raising it. |
| `RATE_LIMIT_PER_MIN` | 30 | Requests per token per minute. |
| `DAILY_ELEMENT_CAP` | 3000 | Matrix elements per token per UTC day. At about $10 per 1,000 elements that is at most about $30 a day per token before any free allowance. Set it from your own budget. |
| `MAX_BODY_BYTES` | 1000000 | Largest request body. |
| `UPSTREAM_URL` | Google | Only for tests. |

## API
`POST /v1/matrix` with `Authorization: Bearer <token>` and body
`{"points":[{"latitude":45.0,"longitude":-93.0}, ...], "departureTime":"2030-01-01T00:00:00Z"}`
(`departureTime` optional, must be in the future).
Returns `{"seconds":[[0,100,...],...], "cached":false, "elements":9}`. `null` means no route was found; the app fills those from its offline estimate.
Errors: 400 bad input, 401 bad token, 413 too large, 429 rate or daily limit, 502 Google failed, 503 not configured.
`GET /health` returns `{"ok":true}`.

## Client portal, requests and email (`portal.mjs`)
Run by the same server. Owner endpoints use the same `API_TOKENS` bearer token.
- `PUT /v1/portal/snapshot`: the app publishes what each client page shows (address label, status, one sentence).
- `GET /v1/portal/requests?since=<ISO date>`: new client requests.
- `GET /v1/portal/events?after=<cursor>`: client activity for the owner's notifications (see Client activity below).
- `POST /v1/portal/decisions`: accept or decline a request, with a message the client sees.
- `POST /v1/send/email`: up to 100 messages per call, sent through the email provider.
- `POST /v1/send/blast`: an email blast to clients (`blast.mjs`), up to 100 per call, one email per client with its own one-click unsubscribe link and `List-Unsubscribe` headers. Counts against the daily email limits; what does not fit comes back as `daily_limit`.
- `GET /v1/portal/unsubscribes`: the unsubscribe tokens this business's clients used (`unsubscribes`) and those undone (`resubscribes`), so the app stops or restarts emails to them. `GET|POST /u/<token>` is the client's unsubscribe page (public), for blasts and the automatic notices. It stops emails only: the client page (`/c/`) stays open, and the page after it has a Resubscribe button (`POST action=resubscribe`; a one-click `List-Unsubscribe=One-Click` POST never resubscribes).
- `GET /c/<token>` and `POST /c/<token>/request`: the client's page and request form (public, no login).
- `GET /privacy`, `GET /support`, `GET /terms`: the public pages for the App Store listing (see below).

### One hosted server for many businesses (`PORTAL_APP_TOKENS`)
The app works with no setup against the Ridgeline Ops server (`https://ridgelineops.app`): it is built with that address and an app token
(GitHub secrets `RIDGELINE_PORTAL_URL` and `RIDGELINE_PORTAL_APP_TOKEN`, Info.plist keys `RidgelinePortalURL` and `RidgelinePortalAppToken`).
- `POST /v1/portal/companies` with `Authorization: Bearer <app token>` registers a business and answers `201 {"companyId": "<24 hex>", "key": "<43 characters>"}`.
  The key (32 random bytes, base64url) is shown this once; the server keeps only its SHA-256. The app keeps it in the Keychain. Limited to
  `PORTAL_REGISTER_PER_IP_HOUR` per connection and `PORTAL_REGISTER_PER_HOUR` for the whole server. The app token reaches nothing else.
- That key works on every owner endpoint above, but only for that business: the first `PUT /v1/portal/snapshot` of a new page token claims it;
  a page another business (or an owner token) published answers `403 {"error":"Forbidden"}` and nothing is stored. Requests, decisions,
  live arrival times (other pages are counted as `ignored`, like unknown ones), truck positions (each business sees only its own trucks) and
  the website widgets (`data-company="<companyId>"`, the tips box and sign-in) stay per business. Email has a per-business daily share.
- `DELETE /v1/portal/snapshot` with `{"tokens": [...]}` takes pages down at once, with their requests and live times (pages the caller does not own count as `ignored`).
- `POST /v1/portal/companies/rotate` with the business key returns a new key; the old one stops working at once.
- `DELETE /v1/portal/companies/me` with the business key deletes the business with all its pages, requests and trucks (the app does this when the owner erases all data).
- Crew keys, for the rest of the team (shared through team sync, `supabase/CONTRACT.md`): `POST /v1/portal/crew-keys {"label": "<member id>"}` with the
  business key answers `{"companyId", "label", "key"}` (minting again for a label replaces its key; at most 200 per business);
  `GET /v1/portal/crew-keys` answers `{"labels": [...]}`; `DELETE /v1/portal/crew-keys/<label>` revokes one at once. Only hashes are stored. A crew key
  may only `PUT /v1/portal/trucks` and `PUT /v1/portal/eta` for its business; everything else answers 403. Crew keys survive a key rotation and go with the business.
- Each snapshot site may carry `ref` (the app's random site id), and `PUT /v1/portal/eta` takes `"refs": {"<site ref>": {...}}` next to `sites`, resolved to
  the caller's own pages (a token entry wins over a ref for the same page), so a crew phone whose page tokens are its own still reaches the owner's pages.
- `GET /v1/portal/pages` with the business key answers `{"pages": [{"token", "ref", "publishedAt"}]}`, so the owner's other devices reuse the same client links.
- `API_TOKENS` owner tokens keep full access to every page (self-hosting). Pages saved before this existed have no business and stay owner-token-only.
- A business that has no page left and has not published for `PORTAL_SNAPSHOT_TTL_DAYS` is forgotten; the app registers again when it next publishes.

| Variable | Default | What it does |
|---|---|---|
| `PORTAL_APP_TOKENS` | (empty) | Comma-separated tokens built into the app (GitHub secret `RIDGELINE_PORTAL_APP_TOKEN`). They may only register a business. Empty: registration is off (a self-hosted server). |
| `PORTAL_REGISTER_PER_IP_HOUR` | 10 | Registrations per connection per hour. |
| `PORTAL_REGISTER_PER_HOUR` | 300 | Registrations per hour for the whole server. |
| `PORTAL_MAX_COMPANIES` | 20000 | Most businesses on the server (503 after that). |
| `PORTAL_MAX_SITES_PER_COMPANY` | 2000 | Most client pages one business may hold. |
| `PORTAL_COMPANY_EMAIL_DAILY_CAP` | 200 | Emails per day for one business (`EMAIL_DAILY_CAP` stays the limit for the whole server). |
| `PORTAL_NEW_COMPANY_EMAIL_DAILY_CAP` | 40 | Emails per day for a business in its first 24 hours after registering (limits throwaway registrations). |

| Variable | Default | What it does |
|---|---|---|
| `PORTAL_DATA_FILE` | none | Where pages and requests are saved. Without it they are lost on restart. Use a persistent disk. |
| `RESEND_API_KEY` | none | Your email provider key (Resend). Without it sending returns 503. |
| `FROM_EMAIL` | none | The sender address. The provider needs to verify your domain first. |
| `REPLY_TO_EMAIL` | none | Where client replies go: your support address. |
| `EMAIL_DAILY_CAP` | 300 | Emails per day for the whole server. |
| `PORTAL_REQUESTS_PER_HOUR` | 3 | Requests one client page may send per hour. |
| `PORTAL_MAX_PENDING` | 5 | Unanswered requests one page may hold. |
| `PORTAL_IP_LIMIT_PER_MIN` | 120 | Client page loads per connection per minute. Set `TRUST_PROXY=1` only behind a proxy that sets `X-Forwarded-For` honestly. |
| `SUPPORT_EMAIL` | none | The address shown on `/support` (and as the contact on `/privacy`). Left out of both pages when unset or not a plain email address. |

Privacy: the server never stores phone numbers, email addresses or customer names (the website tracker sign-in keeps only salted hashes, see "Signing in with email and house number"). Email addresses and message text pass through to the provider and are not logged (only counts). Unreadable data files are set aside, never overwritten.

## Tests
```
cd server && npm test
```
`node --test test/*.test.mjs` runs the test files against stand-ins for Google, the email provider and Claude (no real key, no real calls): routing (`server.test.mjs`), client pages and email (`portal.test.mjs`), the assistant (`ai.test.mjs`) and its per-business allowance with App Store receipts checked against a throwaway certificate chain (`ai-plans.test.mjs`), the public pages plus the pre-launch fixes (`pages.test.mjs`) the website widget (`embed.test.mjs`), its email sign-in (`lookup.test.mjs`), the live arrival times from crew phones (`eta.test.mjs`) and one hosted server for many businesses (`companies.test.mjs`). Two of them also read the app's Swift sources when the whole repository is there, to check that the privacy policy and the assistant's house rules are word for word the same in the app and on the server.

## Before you rely on it
- **Not run against real Google yet.** The request and response shapes follow Google's documented Routes API, but they have only been exercised against a stand-in. Test with a real key and a small matrix first.
- **Check Google's terms.** Google Maps Platform terms limit how long results may be stored and restrict using results with a non-Google map. Read the current terms (and ask a lawyer if unsure). Valhalla with VROOM is an alternative that avoids both the terms question and per-request cost, and would sit behind this same `/v1/matrix` API.
- **Cost.** Google bills per matrix element. A 25-stop route is 625 elements. The daily cap, cache and small `MAX_POINTS` are there to keep this predictable. Watch real usage and billing alerts in the Google console.
- **Hosting, monitoring and backups are not set up.** Pick a host, store the key as a secret there, and set a budget alert.
- **In-memory limits and cache** reset on restart and are per server instance. If you run several instances, move them to a shared store.
- **Token handling.** Tokens are compared in constant time and never logged. Issue one per customer so you can revoke individually (restart with the token removed).

## Client pages, email and the assistant

The same server also serves each client's private page (`/c/<token>`), sends email for the app, and runs the in-app assistant.

### Client pages
- A client's link lasts the whole winter (`PORTAL_SNAPSHOT_TTL_DAYS`, default 240). Send it once at the start of the season from the app (Clients, Send winter page links).
- The page shows the status, the arrival window, stops ahead, a live map with the trucks, the weather, bills with a Pay now link, a request form, and a way to say thanks: a kind message for the driver plus Tip the crew and Send a coffee buttons. Both open a page with the crew's own Venmo, PayPal and Cash App links.
- Trucks appear only for a property waiting for service, only while their position is under 4 minutes old, and positions are rounded to about 10 metres. The app sends a position about once a minute while it is sharing (also when the truck stands still), and the page says "last seen about N min ago" when a position has not been refreshed for a while. Sharing only runs while the app is open on the phone.
- **Live arrival times.** While a crew phone has "Show this truck to clients" on, the app also works out the arrival time at every client stop still on that crew's route: from the phone's position, each property's average time on site (the crew's own past visits there: automatic check-in arrive and leave times, or visit-log start and end; the last 10, without drive-bys under 2 minutes or forgotten check-outs over 4 times the median; else the job's planned length) and the drive between stops (the times measured at the last Optimize, Apple Maps for the drive to the next stop at most every 3 minutes when Apple Maps is the chosen source, else the offline estimate). It sends them with `PUT /v1/portal/eta` only when an arrival moved by 2 minutes or more, a stop was arrived at or finished, or 5 minutes passed, and never more than once a minute. The page then says "Arriving in about 25 min · around 8:10 AM" with "Live from the crew's phone. Most likely between 8:05 AM and 8:15 AM." and "N stops before yours", "Crew is at your property" while the crew is there, and "Done at 8:42 AM" once they leave. The minutes count down on every poll of `live.json` (every 20 seconds, no reload). Without a fresh time (no phone sharing, or nothing heard for 8 minutes) the page keeps the planned window from the snapshot ("Expected between ..."), as before.
- `PUT /v1/portal/eta` takes the same owner token as `/v1/portal/trucks` (a crew phone that can show its truck can send these): `{ "source": "Truck 1", "timeZone": "America/Chicago", "clear": true, "sites": { "<page token>": { "arrival": 1800001500000, "windowStart": ..., "windowEnd": ..., "stopsAhead": 2, "onSite": false } } }`, times in milliseconds since 1970, or `{ "doneAt": ... }` for a finished stop. Only page tokens already in a published snapshot are taken (others are counted in `ignored` and never create a page). Each phone's times are kept under its truck label, `clear` drops what that phone sent before, and when two phones send a time for the same page the page shows done first, then on site, then the soonest arrival. Times from before a snapshot for a different storm or day are ignored. Kept in memory only, like truck positions; no names or addresses.
- A thank-you message never counts against the request limit, and a mistyped page address (or one with a trailing slash) gets the plain "not available" page.
- `GET /v1/portal/requests` returns the newest 200 requests, oldest first, each with its `status`; with `?since=` it returns the first 200 after that moment.
- **Client activity.** When a client taps Tip the crew or Send a coffee (opening `/c/<token>/pay`), taps Leave a review (`/c/<token>/review`, which then redirects to the business's review link), leaves a note for the driver or sends a request, the server records `{ seq, id, token, kind: note|tip|coffee|review|request, at, text?, request? }` for the business that owns the page. `text` is the note (at most 140 characters, never the first name); `request` is service, urgent or skip. Tip, coffee and review are links out, so the server only knows the button was tapped. No names are stored: the app maps the page token to its own client and writes "Pat Miller · 14 Elm Ave tapped Tip the driver on your tracker" on the phone. Per page at most `PORTAL_EVENTS_PER_HOUR` (default 10) an hour, and the same button again within `PORTAL_EVENT_REPEAT_MIN` (default 10) minutes is one event. Kept as long as requests (`PORTAL_REQUEST_TTL_DAYS`, 30 days), at most 500 per business, and deleted with their page or business.
- `GET /v1/portal/events?after=<cursor>` returns this caller's events after the cursor, oldest first, at most 200, with `cursor` (send it next time) and `more`. The cursor is the acknowledgement, kept per device, so nothing is deleted on read. Without `after`: the newest 100. Only the owning business's key (or an owner token) may read them; crew keys get 403.
- **How the phone hears about it.** There is no push yet: the app fetches events and checks the forecast when it opens, every few minutes while open, and in the background with iOS background app refresh (when iOS allows it, about every 30 minutes at best), then shows each new item as a notification made on the phone. To replace polling with push later: the server needs an Apple Push Notification service key (a .p8 auth key, its key id and team id, kept as secrets) and a table of device tokens per business that the app registers, and `recordEvent` would then send an APNs request for the business's devices; the app needs the Push Notifications capability and `registerForRemoteNotifications`. The events route stays as the catch-up for anything a push missed.
- Map tiles come from OpenStreetMap (the customer's browser asks them directly). The map script itself is served from this server.
- `PORTAL_DATA_FILE` keeps requests and pages across restarts. Without it everything is lost on a restart.

### Email
- `RESEND_API_KEY` and `FROM_EMAIL` switch email on. An invoice is sent as a PDF attachment (one PDF per message, at most about 1 MB).
- `PORTAL_MAX_EMAIL_BODY_BYTES` (default 3000000) is the largest email request. Public pages keep the smaller `PORTAL_MAX_BODY_BYTES`.
- Blasts: set `PUBLIC_URL` (for example `https://ridgelineops.app`) so unsubscribe links point at the public address; without it the request's host is used. Each business may send `PORTAL_COMPANY_EMAIL_DAILY_CAP` emails a day (default 200, invoices and blasts together) within the server's `EMAIL_DAILY_CAP`. Addresses are never stored; only the random token from each unsubscribe link is kept, for up to 400 days unused.
- Text message blasts are not offered: a hosted SMS provider (for example Twilio) would need carrier 10DLC registration and per-message fees.

### Quotes signed online (`quotes.mjs`)
The app puts a quote online with `PUT /v1/portal/quotes` (`{ quotes: [{ token, document, validUntil }] }`, the business key). `document` is the exact JSON text of the quote the customer will see; the server stores it as is and shows it at `/q/<token>`: the lines with their prices, optional items to tick, the payment schedule, the rules and the consent text. The customer types their name, draws a signature (a canvas in `assets/sign.js`, no third-party script), ticks the consent box and signs. The server records the name, the time, the IP address (`TRUST_PROXY` applies), the browser, the chosen optional items, the PNG of the signature and its strokes, the SHA-256 of the document text (`documentHash`) and a `recordHash` over all of it, and the app pulls it from `GET /v1/portal/quote-events?after=<cursor>`. The app checks both hashes against the document it published before it turns the quote into a contract, then makes the signed PDF and emails it. `/q/<token>/copy` shows the customer a copy to keep (`?download=1` saves it). `DELETE /v1/portal/quotes` withdraws unsigned quotes. Quotes are kept 400 days after their last change; answers wait 120 days for the app.

### Card payments (`stripe.mjs`)
Off until `STRIPE_SECRET_KEY` and `STRIPE_WEBHOOK_SECRET` are set. Zero dependencies: the Stripe REST API is called with `fetch`, and webhook signatures are checked with `node:crypto` (HMAC-SHA256 over `t.body`, constant-time compare, 5 minute tolerance). Each event is handled once (by its id), and each payment is recorded once (by its PaymentIntent).
- **Connect Standard:** `POST /v1/stripe/connect/link` makes the business's Stripe account (once) and returns an onboarding link the app opens in Safari; `/stripe/connect/return` and `/stripe/connect/refresh` are the pages Stripe sends the owner back to. `GET /v1/stripe/connect/status` says whether the account can take charges. Charges are direct charges on the business's own account (`Stripe-Account` header), so Stripe's fees and disputes are theirs.
- **Pay page:** the app publishes open invoices with `PUT /v1/stripe/invoices` and links customers to `/p/<token>` from the invoice email, the PDF and the client page. The page opens Stripe Checkout. A card fee, when the business turned it on, is a separate line: at most 3%, never in states that ban surcharges (CT, MA, ME, PR), at most 2% in Colorado, none when the state is unknown, and credit cards only: if the card turns out to be debit or prepaid the fee is refunded at once. The owner's own pasted pay links stay as the fallback.
- **Saved cards and automatic charges:** the pay page offers "Save a card" (Checkout in setup mode on a Stripe Customer). Invoices published with `autopay: true` are charged on their due day, then 3 and 7 days later if a charge fails, with an email to the customer (address read from Stripe) after each failure. Runs hourly; `STRIPE_AUTOCHARGE=0` turns it off.
- **Events for the app:** `GET /v1/stripe/events?after=<cursor>`: `paid` (amount and fee), `fee_refunded`, `failed` (attempt and next try) and `card_saved`. The app records payments on the invoice, with the fee as its own line.
- **Webhook:** in the Stripe Dashboard add the endpoint `https://<your server>/v1/stripe/webhook`, choose "Events on connected accounts" and select `checkout.session.completed` and `payment_intent.succeeded`. Copy its signing secret into `STRIPE_WEBHOOK_SECRET`.

| Variable | Default | What it does |
|---|---|---|
| `STRIPE_SECRET_KEY` | none | The platform's secret key. Never printed or logged. |
| `STRIPE_WEBHOOK_SECRET` | none | The webhook endpoint's signing secret. |
| `STRIPE_CONNECT_CLIENT_ID` | none | Optional; not used by account links. |
| `STRIPE_APPLICATION_FEE_PERCENT` | 0 | The platform's share of each card payment, in percent. 0 means none. |
| `STRIPE_AUTOCHARGE` | on | `0` turns automatic charges off. |
| `STRIPE_API_URL` | https://api.stripe.com | For tests only. |

### Service history, invoices and quotes on the client page (`history.mjs`)
The client page (`/c/<token>`) also shows the property's last visits, the client's invoices (Pay and a PDF download) and their open or signed quotes, and the history of their requests (sent, accepted or declined, with times).
- `PUT /v1/portal/history` (business key or a crew key): `{ timeZone, sharePhotos, visits: [{ id, ref, at, doneAt, status, reason, services, depthInches, materials, weather, crew, hidden, photos: [{ id, kind }] }] }`. `ref` is the app's site id: only properties with a page of the same business are taken. The last 12 visits per property are kept, 10 are shown. Only the business key sets `hidden` and `sharePhotos`; a crew phone cannot unhide a visit. The answer lists `needPhotos`.
- `PUT /v1/portal/photos/<id>?ref=&visit=&kind=before|after` (raw JPEG): at most 1600 px a side and 600 KB, only for a photo the visit lists. EXIF, GPS, XMP and comment segments are removed before the file is stored. `GET /c/<token>/photo/<id>.jpg` serves it only on that property's own page, of the same business, while the visit is not hidden and photos are shared.
- `PUT /v1/portal/invoice-pdf?number=` (raw PDF, 400 KB): served at `/c/<token>/invoice/<number>.pdf` on the pages that list that invoice.
- `PUT /v1/portal/client-data` (business key): `{ company, timeZone, settings, pages: [{ token, ref, label, email, unsub, name, bills, quotes }] }`. Updates each page's invoices and quotes (and makes a quiet page for a client who has none yet), and hands the contacts to `notices.mjs`.
- Files live in `PORTAL_FILES_DIR` (default: `portal-files` next to `PORTAL_DATA_FILE`, in memory without one). `PORTAL_PHOTO_MAX_MB` (default 700) caps them all; `PORTAL_PHOTO_BUSINESS_MB` (default 150) caps one business, whose oldest photos go first. Over the server's cap an upload gets 507 and the page simply shows the visit without it. On Render's 1 GB disk that is roughly 4,000 photos at about 150 KB; grow the disk (and the caps) when needed.

### Automatic customer emails (`notices.mjs`)
On my way, the service report after each visit, and payment reminders (3 days before the due date, on it, and 7, 14 and 30 days after). Each business turns each kind on in the app; each notice is sent once (a key per notice), within `EMAIL_DAILY_CAP` and `PORTAL_COMPANY_EMAIL_DAILY_CAP`, with a one-click unsubscribe link that uses the client's blast unsubscribe token. Text messages are not sent by the server.
- **Addresses:** sent by the app with `PUT /v1/portal/client-data`, only for clients who agreed to email, did not ask to stop and were not switched off. Stored encrypted with AES-256-GCM under a key from `NOTICE_KEY` (Render makes one), or from `API_TOKENS` when it is not set. Without either, contacts are not stored and automatic emails are off. Changing the key only means the app sends them again.
- **On my way:** when a crew phone's live arrival times make a property the next stop (at most 90 minutes away), when Drive mode reaches it, or when the crew taps the button (`POST /v1/portal/notices/on-my-way`, crew keys allowed). Once per page per storm or route day.
- **Service report:** after a visit is stored as done, once its verified weather is in (plus 2 minutes for photos) or `NOTICE_REPORT_DELAY_MIN` (default 20) passed. With office review on it waits in `GET /v1/portal/notices/reports` until `POST .../reports/send` (`{ ids }` or `{ all: true }`) or `.../reports/skip`; pending reports expire after 7 days.
- **Reminders:** between 9 AM and 6 PM in the business's time zone; never for paid invoices, never while the app's data is over 3 days old, never within 5 days of a reminder sent from the app, and for invoices paid automatically by saved card only after the charge was tried.
- `GET /v1/portal/notices/log?after=<cursor>`: what went out (kind, page, status, invoice or visit, time; never the text or address), kept 120 days, for the client's record in the app. `GET /v1/portal/notices/status` for the settings screen.

### In-app feedback (`feedback.mjs`)
`POST /v1/feedback` takes "Suggest a feature" and "Report a problem" from the app and emails it to `SUPPORT_EMAIL` through the same Resend account (`RESEND_API_KEY`, `FROM_EMAIL`). Nothing is stored: the message is passed on and forgotten, and the log says only `feedback: sent kind=idea screenshot=0`. Daily counts for the limits are kept in memory.
- **Who may call:** the app tokens already built into the app (`PORTAL_APP_TOKENS`, `AI_APP_TOKENS`), an owner token (`API_TOKENS`), or a business's own key. Anything else gets 401.
- **Body:** `{ deviceId, kind: "idea" | "problem" | "confusing", message (up to 4000 characters), contactEmail?, context: { appVersion, osVersion, deviceModel, plan, screen, source }, screenshot?: { content: base64 JPEG or PNG, up to 1.5 MB } }`. The device id is a random number the app made, used only for the per-device limit and never emailed. `contactEmail` is sent only when the person ticked "OK to contact me"; it becomes the email's reply-to.
- **Answers:** 202 sent; 400 bad input; 413 too large; 429 a limit is reached; 502 the email provider failed; 503 when `SUPPORT_EMAIL`, `RESEND_API_KEY` or `FROM_EMAIL` is missing (the error names which). The app keeps the message on the phone and tries again later after 429, 5xx or no connection.

| Variable | Default | What it does |
|---|---|---|
| `SUPPORT_EMAIL` | none | Where feedback is emailed (also shown on `/support`). Required for feedback. |
| `RESEND_API_KEY`, `FROM_EMAIL` | none | The same email settings as invoices. Required for feedback. |
| `FEEDBACK_PER_DEVICE_DAY` | 10 | Messages a day from one phone, and from one business key. |
| `FEEDBACK_PER_IP_DAY` | 30 | Messages a day from one connection (set `TRUST_PROXY=1` behind a proxy). |
| `FEEDBACK_DAILY_CAP` | 300 | Messages a day for the whole server. |
| `FEEDBACK_MAX_BODY_BYTES` | 3000000 | The largest request (a screenshot included). |

### Crash and freeze reports (`crash.mjs`)
`POST /v1/crash` takes crash, hang, CPU and disk-write reports from the app (Apple's MetricKit, collected by `RidgelineUI/CrashReporter.swift`) plus "closed while open" notices, and emails a short summary to `SUPPORT_EMAIL` through the same Resend account. The person can turn it off in Settings, "Send crash reports to the developer" (on by default; the privacy policy says so).
- **No business data:** the phone cleans MetricKit's JSON to a list of allowed keys first (call stacks, the kind of failure, versions, device model; `CrashReportRedactor` in `Sources/RidgelineCore/CrashReports.swift`). Exception messages that could quote app values, the region setting and memory maps are dropped there. The server checks again before keeping or emailing it (`scrubDiagnostic` in `crash.mjs`): email addresses, phone numbers, web addresses and long tokens are replaced, odd keys are dropped, and depth and size are capped.
- **Who may call:** the same as feedback (app tokens, owner token, business key). Anything else gets 401.
- **Body:** `{ deviceId, kind: "crash" | "hang" | "cpuException" | "diskWriteException" | "uncleanExit", summary, appVersion, osVersion, deviceModel, occurredAt, topFrames: [up to 12 strings], screen?, diagnostic?: { cleaned MetricKit JSON } }`. The device id is only for the per-device limit; it is never stored, logged or emailed.
- **Email:** subject `[Crash] Crash in 1.5 (110): EXC_BAD_ACCESS (SIGSEGV)`, the top frames, and the cleaned JSON attached. One email per signature (kind, failure, top five frames and app version) per `CRASH_DEDUPE_HOURS`; repeats are counted and the next email says "Also seen N more times". At most `CRASH_EMAIL_DAILY_CAP` emails a day for the whole server.
- **Kept:** the latest `CRASH_KEEP` reports for up to 30 days, in `CRASH_DATA_FILE` (put it on the persistent disk) or in memory when unset. Without email settings reports are still accepted and kept.
- **Answers:** 202 `{ ok, signature }` (also when the email failed: the report is kept); 400 bad input; 413 too large; 429 a limit is reached. The app keeps reports on the phone and retries after 429, 5xx or no connection.
- TestFlight and App Store builds also send crash logs to App Store Connect (TestFlight, Crashes) and the Xcode Organizer, symbolicated, but a day or so later; this endpoint adds an immediate email.

| Variable | Default | What it does |
|---|---|---|
| `CRASH_EMAIL_DAILY_CAP` | 50 | Crash emails a day for the whole server. |
| `CRASH_DEDUPE_HOURS` | 24 | How long the same crash signature stays quiet after an email. |
| `CRASH_DATA_FILE` | none | Where the latest reports are kept (JSON). In memory when unset. |
| `CRASH_KEEP` | 200 | How many reports are kept. |
| `CRASH_PER_DEVICE_DAY` | 20 | Reports a day from one phone, and from one business key. |
| `CRASH_PER_IP_DAY` | 60 | Reports a day from one connection (set `TRUST_PROXY=1` behind a proxy). |
| `CRASH_DAILY_CAP` | 2000 | Reports accepted a day for the whole server. |
| `CRASH_MAX_BODY_BYTES` | 262144 | The largest report (256 KB). |

### Public pages for the App Store listing
Three pages need no token and hold no client data. They use the same dark card style as the client page, and search engines may index them (client pages stay `noindex`).

| Page | What it is | Where it goes in App Store Connect |
|---|---|---|
| `GET /privacy` | The privacy policy: the same text as `LegalText.privacy` in the app. | Privacy Policy URL |
| `GET /support` | How to get help, cancel or change a plan, restore a purchase, and delete the account and data. Shows `SUPPORT_EMAIL` when it is set. | Support URL |
| `GET /terms` | Says the app is licensed under Apple's standard EULA and links to `https://www.apple.com/legal/internet-services/itunes/dev/stdeula/`. | Only if you want your own Terms link; the app itself links straight to Apple's EULA. |

The policy text lives in `legal.mjs` (`PRIVACY`) and in the app (`Sources/RidgelineCore/LegalText.swift`). Change both together: `test/pages.test.mjs` fails if they differ by a single character. A trailing slash and a query string are accepted; anything but GET or HEAD gets 405.

### The assistant
Set `ANTHROPIC_API_KEY` to switch it on. Without it the app uses the assistant built into the app if there is one, and otherwise shows that the assistant is not set up.

**What it may cost: an allowance per business.** The server's Anthropic key pays for everyone's assistant, so each business may use
at most `AI_BUDGET_PERCENT` (15%) of what its plan costs per month, shared by all of its phones (the owner's devices and every crew
phone), starting again on the 1st of each month (UTC):

| Plan | Monthly price | Allowance | Yearly price | Allowance (a twelfth of the price) |
|---|---|---|---|---|
| Solo | $14.99 | $2.25 | $149.99 | $1.87 |
| Crew (sold under the `pro` product ids) | $39 | $5.85 | $390 | $4.88 |
| Max (old product, kept for its subscribers) | $149.99 | $22.50 | $1,499.99 | $18.75 |
| Winter pass (`com.supperwise.app.crew.winter`, Crew for one winter) | $129.99 once | $3.25 (a sixth) | | |
| No plan (free trial or Free) | | `AI_TRIAL_BUDGET_USD` ($1) | | |

The prices are the placeholders in the app's `Sources/RidgelineCore/PlanConfig.swift`; set `AI_PLAN_PRICES` when App Store
Connect prices are final. A Winter pass has no end date from Apple: the server ends it on the first May 1 (UTC) at least 60 days
after the purchase, the same rule as the app (a second pass stacked after the first is only known to the app).

- *Which business:* with the built-in token (`AI_APP_TOKENS`) the app also sends `X-Ridgeline-Business`: the business key (owner
  devices) or the crew key (employees' phones) it already has for the client tracker. The server looks it up in the tracker's key
  hashes (`portal.companyForKey`, wired in `app.mjs`) and keeps spend under the business id, never the key. A phone with no tracker
  key yet (or a revoked crew key) falls back to its own `AI_APP_DEVICE_BUDGET_USD`, by the device id. The daily request cap stays per phone.
- *Which plan:* the owner's phone sends `X-Ridgeline-Plan`: the StoreKit 2 signed transaction of its current plan
  (`jwsRepresentation`). The server checks it the way Apple describes: the `x5c` chain leaf -> intermediate verifies up to the
  Apple Root CA - G3 built into `ai.mjs` (with Apple's marker extensions, every certificate in date), the leaf's key signs the JWS
  (ES256), and the transaction is for `com.supperwise.app`, for one of its plans (`com.supperwise.app.<solo|pro|max>.<monthly|annual>`),
  not expired and not revoked. Each receipt is checked at most once an hour. The plan is kept for the business (in `AI_USAGE_FILE`)
  until the transaction expires, and at most 31 days after the last check, so crew phones, which have no purchase of their own, get
  it too. One subscription pays for one business: the same purchase sent for another business moves the plan there.
- When the allowance is used up the app shows "Your plan's AI allowance for this month is used up. It resets on <date>."
  `GET /v1/ai/status` answers `usedPercent`, and for a business also `plan` (`solo`, `pro`, `max` or `trial`) and `resetsOn`.
- `AI_APP_MONTHLY_CAP_USD` stays a ceiling for everything together, whatever the plans add up to.

How a chat stays working (read this before changing `ai.mjs` or the app's `AssistantRunner`):
- Claude ties its thinking to the conversation so far. If the system prompt, the tool list or any earlier message is different from when it last answered, it answers 400. So the house rules and tool list are the same for a whole chat, the current time travels in front of each question (never in the system prompt), and neither the app nor this server edits earlier messages. If Claude still refuses a chat for that reason, the app sends it once more without the old thinking blocks; for any other refusal it starts a fresh chat by itself.
- One answer has room for thinking, the words and a tool call (`AI_MAX_TOKENS`, default 16000). 4096 was too little: answers were cut off and dropped.
- Every failure has its own plain message. The app never shows a bare "could not answer right now".

| Variable | Default | What it does |
|---|---|---|
| `ANTHROPIC_API_KEY` | none | Your key. It stays on the server. |
| `AI_MODEL` | `claude-haiku-5-5` | The cheapest current model. Raise it to `claude-sonnet-5-5` or `claude-opus-5-5` if answers are not good enough. No app update needed. |
| `AI_EFFORT` | `medium` | `low`, `medium` or `high`. |
| `AI_MAX_TOKENS` | 16000 | Room for one answer (thinking, words and a tool call together), at most 20000. Leave it unset. Below about 8000, answers get cut off; the server warns at start. |
| `AI_MAX_MESSAGES` | 120 | Most messages in one chat. The app starts a fresh chat by itself well before this. |
| `AI_MAX_BODY_BYTES` | 400000 | Largest request. A chat that reaches it gets "too long" and the app starts a fresh one. |
| `AI_BUDGET_PERCENT` | 15 | The most a business's assistant use may cost per month, as a percent of what its App Store plan costs per month (a yearly plan counts as a twelfth of its price). For `AI_PLANS` tokens it is a percent of what is left after Apple's cut. |
| `AI_PLAN_PRICES` | built in | JSON to override the plan prices the allowance is worked out from, if App Store prices change: `{"pro": {"monthly": 39, "annual": 390}, "winter": {"season": 129.99}}`. Built in: Solo 14.99 / 149.99, Pro (Crew) 39 / 390, Max 149.99 / 1499.99, Winter 129.99 (the app's `PlanConfig.swift`). |
| `AI_REQUIRE_PRODUCTION` | off | `1` accepts only real App Store purchases. Off, Sandbox purchases (TestFlight) count too. |
| `AI_PLANS` | none | For self-hosters: JSON that says what each owner token's customer pays: `{"<owner token>": {"plan": "pro", "crews": 2, "billing": "monthly"}}`. The app cannot change it. |
| `APPLE_FEE_PERCENT` | 30 | Apple's cut. Use 15 if you are in the App Store Small Business Program. |
| `AI_APP_TOKENS` | (empty) | Tokens built into the app (GitHub secret `RIDGELINE_AI_APP_TOKEN`) so the assistant works with no setup. They reach only the assistant, never client pages or email. The app must send a device id. |
| `AI_APP_DEVICE_BUDGET_USD` | 1 | Monthly allowance per phone using a built-in token that sends no business key (the client tracker is not set up on it), in dollars. |
| `AI_APP_MONTHLY_CAP_USD` | 25 | Hard monthly ceiling for all built-in-token use together (every business and phone), in dollars. 0 means none. |
| `AI_TRIAL_BUDGET_USD` | 1 | Monthly allowance for a business with no proven plan (free trial, or a receipt that did not check out), and for an owner token with no plan in `AI_PLANS`. Set 0 to switch the assistant off for them. |
| `AI_USAGE_FILE` | none | Keeps each business's spend, and the plan its receipt proved, across restarts. Set it, or a restart resets the limit. |
| `AI_DAILY_MESSAGE_CAP` | 400 | Requests per phone (or owner token) per day. One question is one request per tool step, up to 8. |
| `AI_RATE_LIMIT_PER_MIN` | 60 | Requests per minute per connection (one question is up to 8, plus a status check). |
| `AI_PRICE_IN_PER_MTOK`, `AI_PRICE_OUT_PER_MTOK` | built in | Override Claude's prices (dollars per million tokens) if they change. The built-in table is from 2026-11-03. |

Each request holds back the most it could cost before it runs, so requests arriving together cannot go over the limit. The hold is the input (estimated high, and at the long-prompt price when it is anywhere near 100,000 tokens) plus `max_tokens` at the output price. When less than a full answer's worth of allowance is left, the answer is given less room (`max_tokens` is lowered to what the allowance still covers) instead of being refused; below 2,048 tokens it is refused, because a shorter answer is nearly always cut off. A dearer model therefore gets shorter answers near the end of the month, never a bigger bill. The app is told only a percent used, never dollars.

## Embed on your website

A "Track your plow" box for a page on your own website (Wix, Squarespace, WordPress, GoDaddy, Shopify). The app shows the exact text to copy in Settings, under "Put it on your website".

Paste this where the box should appear (use your server's address):
```html
<div data-ridgeline></div>
<script src="https://YOUR-SERVER/embed.js" async></script>
```
- `data-mode="tracker"` (the default) is branded Ridgeline Ops: a blue tile with a white snowflake (drawn inline, no image files) and the Ridgeline Ops name at the top, with "Service by <your business name>" underneath, in the same dark card style as the app. It asks the client for their **email address and house number** (see "Signing in" below). It then shows their status, the arrival window (big), "N stops before your house" or "You're next", the live map with the truck, the weather, Tip the driver and Send a coffee (the crew's Venmo, PayPal and Cash App page, in a new tab), Leave us a review (only when the app sent a valid review link), "Leave a note for the driver" (the client page's thanks form, answered inside the box), and a small Request service link that opens the client's own page in a new tab.
- **Every address on the route is added automatically.** Whenever the app publishes, every client site on today's route (the planner's stops in their saved order, optimized or dragged; one-off stops such as the dump are left out) is on the pages with its arrival window and the number of client stops before it, storm or not. A site gets its private page link automatically. The app publishes again a few seconds after the route changes: Optimize, a dragged stop, a job added, finished, cancelled or moved, a one-off stop added. On a day with no storm the app sends `storm.kind: "route"`, and the pages say "On today's route" instead of "Planned for this storm". Arrival windows use the app's offline drive-time estimate and start from the planned start time, or from the moment of publishing once the day is under way.
- `<div data-ridgeline data-mode="tips"></div>` is a box for everyone, with no client data: your business name, Tip the crew and Send a coffee with the crew's pay apps and, while a storm is on, "Crews are out: 12 of 30 stops done" (counts only, never addresses). It uses the most recent snapshot the app published.
- The script only adds an iframe from this server and sets its height when the page inside says how tall it is (it checks the message comes from this server and from its own frame). It loads nothing from anyone else. The map inside the frame loads tiles from OpenStreetMap, like the client page.

If your site builder removes scripts, paste a plain iframe instead (no automatic height, and no `?code=` pass-through):
```html
<iframe src="https://YOUR-SERVER/embed/tracker" title="Track your service" loading="lazy" referrerpolicy="no-referrer" style="width:100%;height:640px;border:0"></iframe>
```
For the tips box use `/embed/tips` and `height:320px`.

**Linking clients to your own page.** A client's code is the part after `/c/` in their season link. If your tracking page is `https://yourwebsite.com/track`, a client's link can be `https://yourwebsite.com/track?code=THEIRCODE`: the script passes the code to the box, so it opens straight on their property. In the app, save that page in Settings ("Your website's tracking page") and the season emails and the Share page link on a client's profile use it instead of the server page. The code then sits in your website's address bar, so your website's own analytics can see it; it is still only that client's page. Some builders (Wix "Embed HTML", for example) run pasted code inside their own frame, where the script cannot read your page's address: there clients type or paste their code (a whole season link works too).

### Signing in with email and house number
Clients type the email address you have for them and their house number, then press "Find my service". The form is a POST, and a match redirects to `/embed/tracker?code=<their code>`, so a refresh keeps the view and the email never appears in an address. `/embed/tracker?code=` keeps working for season-email links, and the box still has a "Have a private link?" field.

**The server never sees email addresses here.** For every property the app sends one hash, `lookup` = SHA-256 of `"<salt>|<email>|<house number>"`, plus `lookupSalt` (a random 32-character value made once per business and kept in the app's data). The email is trimmed and lowercased; dots and plus tags are kept as typed (`Pat.Miller+snow@Example.com` becomes `pat.miller+snow@example.com`, which is not the same as `patmiller@example.com`). The house number is the leading digits of the site address ("14B Elm Ave" gives `14`). A client with no email on their profile gets no hash and uses their private link instead. A client with two properties uses the same email for both; the house number tells them apart. The server hashes what the visitor typed the same way and compares in constant time. It never stores or logs what was typed. Only the most recent publish counts, so a client who was removed or asked to stop is not found. Two properties with the same email and house number cannot be told apart and get the failure message.

Someone with access to the server's data file could still try email addresses they already know, with house numbers, against the hashes (the salt is stored next to them). The hashes keep email addresses out of the file and the logs; they do not make a stolen data file harmless. An email address and a house number together are much harder to guess than a last name, which is why there is no single-field mode. `PORTAL_LOOKUP` (the old last-name setting) is no longer used; the server says so at start if it is still set.

**Guessing is slowed down.** Every try counts, found or not: at most `PORTAL_LOOKUP_PER_IP` per connection and `PORTAL_LOOKUP_GLOBAL` for the whole server per `PORTAL_LOOKUP_WINDOW_MIN` minutes (on top of `PORTAL_IP_LIMIT_PER_MIN`). Every failure (wrong number, unknown email, empty or malformed form) gets the same page and status: "We couldn't find your service. Check your email and house number." Each answer takes at least `PORTAL_LOOKUP_MIN_MS`, and the same hashing work is done whether or not anything matches.

**Who may frame it.** Only `/embed/*` pages may be shown inside another site; every other page keeps `frame-ancestors 'none'`. No cookies are used, and every page sends `X-Content-Type-Options: nosniff` and `Referrer-Policy: no-referrer`.

| Variable | Default | What it does |
|---|---|---|
| `EMBED_ORIGINS` | none (any site) | Space-separated websites allowed to show the widget, for example `https://ridgeplow.com https://www.ridgeplow.com`. Unset means any site may frame it: easy to set up, and the widget shows nothing private without a valid code, but anyone could put your tips box or code form on their own page. Set it once your site works. Wix, Squarespace and Shopify may show the box from their own domains (for example `https://yoursite.wixsite.com` or a `filesusr.com` frame on Wix), so add those too if the box goes blank. Entries that are not plain origins are ignored with a warning at start. |
| `PUBLIC_URL` | none | This server's public address, for example `https://plow.example.com`. Optional: `embed.js` otherwise uses the address it was loaded from. |
| `PORTAL_LOOKUP_PER_IP` | 10 | Sign-in tries per connection per window. |
| `PORTAL_LOOKUP_GLOBAL` | 300 | Sign-in tries for the whole server per window. |
| `PORTAL_LOOKUP_WINDOW_MIN` | 10 | The window, in minutes. |
| `PORTAL_LOOKUP_MIN_MS` | 250 | Every sign-in answer takes at least this long, found or not. |

Wrong, old and malformed codes all get the same "We could not find that code" with the same status, and the box counts against `PORTAL_IP_LIMIT_PER_MIN` like client pages. The review button links to the app's review link only when it is https on a known review site (Google, Yelp, Facebook, Nextdoor), the same list the app uses.
