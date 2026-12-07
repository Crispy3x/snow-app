// The words for the three public pages the App Store listing links to: /privacy, /support and /terms.
// No token is needed to read them. They are served by portal.mjs in the same card style as the client page.
//
// KEEP IN STEP: PRIVACY is the same text as LegalText.privacy in the app (Sources/RidgelineCore/LegalText.swift).
// test/pages.test.mjs compares the two word for word, so change both together. No backslashes or backticks in it.

export const PRIVACY = `Privacy Policy for Ridgeline Ops

What stays on your device
Your clients, sites, jobs, quotes, invoices, expenses and receipt photos, team, timesheets, proof-of-service photos and settings are saved on your own phone, iPad or Mac. If you don't use team logins, we do not keep a copy of your business records; only what your client pages show is stored on a server (see below). If you add team logins so employees can use their own phones, your business name, the owner's sign-in email, each employee's username, role and permissions, and the records your team works with (clients and their properties, jobs, visits, time clock entries, team members, their pay rates and time clock PINs (stored only as salted one-way hashes), saved routes with their stops and assigned crew, storm routes with which driver took each stop, and route runs with the trail the truck drove) are also kept in our team sync database, hosted by Supabase, so every phone on your team sees the same jobs. Passwords are stored only as one-way hashes. Each person can read only what their role and permissions allow. Deleting the owner's account deletes the business and all its synced records. If you sign in with Apple, the name and email address Apple gives the app are saved on your device only. Contacts you pick from your address book are copied into the app and stay on your device; the app never reads the rest of your address book. Reminders and other notifications made on your device (client activity, weather alerts and the morning outlook) come from the app itself, which checks for them; no push notification service is used.

What leaves your device, and why
- Addresses you enter are sent to Apple to find their place on the map and to work out drive times (Apple Maps).
- While Drive mode is open, your position and the next stop are sent to Apple Maps for turn-by-turn directions.
- While Drive mode is open, the app also keeps the trail the truck drove (a point about every 25 metres, or every 2 minutes when parked), the position where the crew checked in at each stop, and when they left. These are saved on your device with the route run and with each visit as proof of service, and with team logins they go to your team sync database, where the drivers of that route and people who may see all jobs can read them.
- Crew map (team logins only): while an employee is clocked in or driving a route and has the app open on the screen, their phone sends its position, and the trail since the shift or route began, to your team sync database about every 45 seconds. The owner and people who plan jobs or manage the team see it on the crew map. Only the latest position and that trail are kept: they are hidden after 30 minutes without an update, deleted at clock-out, and removed after 12 hours at most. The owner's own position is never sent this way.
- Apart from these, your location is not recorded, and the app never uses location in the background or when it is closed.
- If you choose Google Maps or Waze for navigation, the stop's location is handed to that app (or its website) when you tap Navigate, and that company's privacy policy applies to it there.
- Your yard location is sent to the US National Weather Service to get the forecast. This works for places in the United States.
- When you use the assistant, your question and the business details it looks up to answer (such as job titles and times, client names and addresses, invoice numbers and amounts, and team member names) are sent to Anthropic, the company that makes the AI model. Client phone numbers and email addresses are not sent. It goes through your own server if you set one up, and otherwise through the Ridgeline Ops assistant server. The assistant server passes your question on and does not store it. It keeps only a running total of how much your business has used this month, under your business's random id on that server (or, on a device that has no business key yet, under a random number made by the app), not tied to your name or your Apple ID. To apply your plan's AI allowance, the app sends the assistant server your business's key (or a team member's key) and your App Store subscription receipt, which is signed by Apple. The server checks Apple's signature and keeps only which plan it is, when it ends and the purchase's number, never your Apple ID or payment details. When the assistant is on, the Weather screen also sends it the forecast numbers and how many of your sites are over their snow trigger, to write a short outlook. No client names or addresses are included. You agree to this on the assistant's first screen and can turn the assistant off at any time.
- If you tap to talk to the assistant, your speech is turned into text on your device when it can do that. On devices that cannot, Apple's speech service does it.
- Client pages and the client tracker (each client's private page and the Track your service box for your website) run on the Ridgeline Ops server at ridgelineops.app. If you set up your own server in Settings, they go through yours instead, and so do Google drive times if you added a Google key there. To show your clients their tracker, the server stores your business name and, for each client property, a label (its address), its status, the arrival time, its map position rounded to about 100 metres and the bills you chose to show. Client names, phone numbers and email addresses are not stored there. If you let clients sign in on your website with their email address and house number, only a salted one-way code made from them is stored there, never the email address itself. Each property is also stored there under a random id the app made for it, so your crew's phones can update its arrival time. Your business gets its own private key from the Ridgeline Ops server, kept in the Keychain on your device, so no other business can see, change or delete your client pages. If you use team sync, that key is also kept with your team's synced data so your other devices can use it, where only your owner login can read it, and each team member who logs visits gets a separate key there that only they can read. A team member's key can only show their truck and arrival times, and stops working when you switch them off or remove them. Requests and thank-you notes your clients send from their page are stored there for up to 30 days, so the app can collect them and your client can see your answer. The server also records which buttons a client taps on their page (Tip the crew, Send a coffee, Leave a review) and when they send a note or a request, with the note's text, for up to 30 days, so your business can be notified. It records only that a button was tapped, never whether a tip was paid or how much, and never the client's name.
- If you turn on "Show this truck to clients", your position is sent to that server up to three times a minute while the app is open, and is shown only to your clients who are waiting for service. While it is on, the phone also works out the arrival time at each client stop still on its route from that position, your past visit times at each property and the drive between them (asking Apple Maps for the drive to the next stop, at most every few minutes, when Apple Maps is your drive-time choice), and sends those times there, at most once a minute. They hold no names or addresses. Truck positions and live arrival times are kept in memory only, never saved to disk, and are gone within minutes after sharing stops.
- When you email an invoice, a payment reminder or a season link, the client's email address and the message go through the Ridgeline Ops server (or your own server) to the email provider. They are passed on, not stored and not logged. Email blasts you send to a list of clients (Pro and Max) go the same way, one email per client: the addresses and the message are passed on to the email provider, not stored. Each blast email ends with an unsubscribe link holding a random code made by the app, never the client's name or email address. The server keeps that code, when it was last used and whether the client unsubscribed, for up to 400 days unused (or until your business is deleted), so the app can stop emailing anyone who unsubscribed.
- If you choose to send feedback (Suggest a feature or Report a problem), what you write, its type, a screenshot only if you pick one, your email address only if you tick OK to contact me, and the app version, system version, device model, plan and screen name are sent through the Ridgeline Ops server and emailed to our support team. You see all of it before you send. It is used only to read and answer your feedback, not for anything else, and the server does not keep it; it keeps only a daily count under a random number made by the app, to limit how much can be sent. How long you have used the app and signs that something is not working (such as the same error again and again), which decide when the app offers to take feedback, stay on your device and are never sent.
- Crash reports: Send crash reports to the developer in Settings is on unless you turn it off. When the app crashes, freezes or overworks the phone, Apple's MetricKit gives the app a report about it, usually the next time it opens, and the app also notices when it closed while it was open. The app sends that report through the Ridgeline Ops server, which emails a short summary to our support team. It holds only what the app's code was doing when it failed (the call stack), the kind of failure, the app version, system version and device model, the name of the screen that was open when the app closed while open, and a random number made by the app to limit how many can be sent a day; never your clients, addresses, notes, photos or locations, and never anything you typed. The server keeps the most recent reports for up to 30 days, only to find and fix the problem. Apple may also share crash reports with us through the App Store if Share With App Developers is on in your iPhone's settings.
- Text messages to clients are written in the app and sent by you from your own Messages app.
- Purchases are handled by Apple. We never see your card.

What we do not do
We do not sell your data, show ads, track you across other apps or websites, or build a profile of you.

Your choices and deleting your data
You can delete your account and all data on the device in Menu, Settings, Profile and sign-in, Delete my account and data. That also removes your saved server token and your business's key from the device, and asks the Ridgeline Ops server to delete your business's key and all your client pages, requests and truck positions there at once. Otherwise a client page is deleted from the server once it has not been updated for 240 days, client requests and the record of what clients tapped after 30 days, and a business with no pages left after the same 240 days. Client pages on your own server follow its own time limits; ask its owner (you, if you set it up) to delete them sooner. Anthropic keeps what the assistant is sent for a limited time under its own privacy policy.

Children
Ridgeline Ops is business software and is not for children.

Changes
If this policy changes, the new version will be in the app and on the privacy page linked from the App Store.`;

/** Apple's standard licence agreement, which covers the app (no custom terms). */
export const TERMS_URL = 'https://www.apple.com/legal/internet-services/itunes/dev/stdeula/';

/** A support address is only an address: one line, no spaces, something@something.tld. Anything else is left out. */
export function cleanSupportEmail(v) {
  const t = typeof v === 'string' ? v.trim() : '';
  return t.length <= 254 && /^[^\s@<>"'&]+@[^\s@<>"'&]+\.[^\s@<>"'&]+$/.test(t) ? t : '';
}

/** The support page as [heading, lines] sections. Mirrors LegalText.support in the app, with the contact line added when set. */
export function supportSections(email) {
  const contact = cleanSupportEmail(email);
  return [
    ['Get help', contact
      ? [`Email ${contact} and say what you were doing and what you saw. We read every message.`]
      : ['Use the App Support link on the Ridgeline Ops page in the App Store.']],
    ['Cancel or change a plan', ['Plans are bought with your Apple ID, so Apple handles them. On your iPhone open Settings, tap your name, then Subscriptions, and choose Ridgeline Ops.',
      'A plan stays active until the end of the period you paid for. Deleting the app does not cancel it.']],
    ['Restore a plan you already bought', ['In the app open Menu, Subscription, then tap Restore purchases. Use the same Apple ID you bought the plan with.']],
    ['Delete your account and data', ['In the app open Menu, Settings, Profile and sign-in, then tap Delete my account and data. This removes everything the app saved on that device, including your saved server token and your business key.',
      'Deleting does not cancel a plan: cancel it first in Settings on your iPhone.',
      'Client pages kept on a server you set up are removed after their time limit, or sooner if you delete them there.']],
    ['The assistant is not answering', ['Open the assistant and read the message under your question: it says what went wrong and what to do. Starting a new chat (the pencil button) fixes most problems.']],
  ];
}

/** Splits the policy into a title and [heading, paragraphs, bullets] sections, the way the app's text is laid out. */
export function privacySections(text = PRIVACY) {
  const [title, ...blocks] = text.split(/\n\s*\n/).map((b) => b.trim()).filter(Boolean);
  return { title, sections: blocks.map((b) => {
    const [heading, ...rest] = b.split('\n');
    return { heading, paragraphs: rest.filter((l) => !l.startsWith('- ')), bullets: rest.filter((l) => l.startsWith('- ')).map((l) => l.slice(2)) };
  }) };
}
