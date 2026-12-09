// Ridgeline Ops: Edge Function `team` (see supabase/CONTRACT.md).
// Lets the owner (or a member with manageTeam) create employee logins, reset their passwords, change their access
// and remove them. Runs with the service role key, which Supabase provides to Edge Functions automatically; the key
// never leaves the server.
//
// POST /functions/v1/team   Authorization: Bearer <caller's access token>
// Body {action, business_id, ...}. Replies 200 {ok:true} or 4xx/5xx {error:"plain sentence"}.

import { createClient } from "npm:@supabase/supabase-js@2";

const ROLES = ["manager", "dispatcher", "crewLead", "crewMember", "office", "subcontractor"] as const;
// A subcontractor (an outside company) can only ever log visits and use the time clock (0007_subcontractors.sql caps
// them the same way); anything else asked for them is dropped.
const SUBCONTRACTOR_PERMISSIONS = ["logVisits", "useTimeClock"];
const PERMISSIONS = [
  "viewAllJobs", "editJobs", "logVisits", "useTimeClock", "viewClients", "editClients", "viewRequests",
  "answerRequests", "viewQuotes", "editQuotes", "viewRevenue", "viewTeam", "manageTeam", "manageSettings",
] as const;
const EMAIL_DOMAIN = "crew.ridgelineops.app";
// The same list the app refuses (RidgelineCore/Logins.swift, LoginRules.commonPasswords).
const COMMON_PASSWORDS = new Set([
  "password", "password1", "12345678", "123456789", "1234567890", "qwerty123", "qwertyuiop", "iloveyou", "11111111",
  "00000000", "letmein1", "welcome1", "abc12345", "snowplow", "ridgeline",
]);
// Logins one business may have (owner included). Stops a runaway or hostile manager from filling the project with users.
const MAX_MEMBERS_PER_BUSINESS = 200;
// Team changes one login may make per minute, and password resets of one login per hour (best effort: kept in this
// function instance's memory).
const limitFromEnv = (name: string, fallback: number) => {
  const v = Number(Deno.env.get(name) ?? "");
  return Number.isFinite(v) && v > 0 ? v : fallback;
};
const actionsPerMinute = () => limitFromEnv("TEAM_ACTIONS_PER_MINUTE", 30);
const resetsPerTargetPerHour = () => limitFromEnv("TEAM_RESETS_PER_HOUR", 10);
const MAX_BODY_BYTES = 16_384;
// Switching a login off also bans it at Supabase Auth, so it cannot sign in or renew a session (about 100 years).
const BAN_FOREVER = "876000h";
const USERNAME_RE = /^[a-z0-9._-]{3,32}$/;
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

// The app is a native iPhone app, which does not use CORS. No website is allowed to call this function from a browser
// unless TEAM_ALLOWED_ORIGIN names it (one exact origin, for example https://ridgelineops.app).
const ALLOWED_ORIGIN = (Deno.env.get("TEAM_ALLOWED_ORIGIN") ?? "").trim();
const CORS: Record<string, string> = ALLOWED_ORIGIN
  ? {
    "Access-Control-Allow-Origin": ALLOWED_ORIGIN,
    "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
    "Access-Control-Allow-Methods": "POST, OPTIONS",
    "Vary": "Origin",
  }
  : {};
const SECURITY_HEADERS = { "Cache-Control": "no-store", "X-Content-Type-Options": "nosniff" };

class HttpError extends Error {
  constructor(public status: number, message: string) {
    super(message);
  }
}

function reply(status: number, body: unknown): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...CORS, ...SECURITY_HEADERS, "Content-Type": "application/json" },
  });
}

const admin = createClient(
  Deno.env.get("SUPABASE_URL") ?? "",
  Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "",
  { auth: { persistSession: false, autoRefreshToken: false } },
);

type MemberRow = {
  business_id: string;
  user_id: string;
  member_id: string | null;
  role: string;
  permissions: string[];
  username: string | null;
  disabled: boolean;
  sessions_valid_after?: string | null;
};

// ---------- input validation ----------

function str(body: Record<string, unknown>, key: string): string {
  const v = body[key];
  if (typeof v !== "string" || v.trim() === "") throw new HttpError(400, `Please provide ${key.replace("_", " ")}.`);
  return v;
}

function uuid(body: Record<string, unknown>, key: string): string {
  const v = str(body, key).trim().toLowerCase();
  if (!UUID_RE.test(v)) throw new HttpError(400, `The ${key.replace("_", " ")} is not valid.`);
  return v;
}

function username(body: Record<string, unknown>): string {
  const v = str(body, "username").trim().toLowerCase();
  if (!USERNAME_RE.test(v)) {
    throw new HttpError(
      400,
      "Usernames must be 3 to 32 characters using only lowercase letters, numbers, dots, dashes and underscores.",
    );
  }
  return v;
}

function password(body: Record<string, unknown>, user: string): string {
  const v = body.password;
  if (typeof v !== "string" || [...v].length < 8) throw new HttpError(400, "The password must be at least 8 characters.");
  if (new TextEncoder().encode(v).length > 72) throw new HttpError(400, "The password must be at most 72 characters.");
  const lower = v.toLowerCase();
  if (lower === user || COMMON_PASSWORDS.has(lower) || new Set(v).size <= 2) {
    throw new HttpError(400, "That password is too easy to guess. Please choose another one.");
  }
  return v;
}

function role(body: Record<string, unknown>): string {
  const v = body.role;
  if (typeof v !== "string" || !(ROLES as readonly string[]).includes(v)) {
    throw new HttpError(400, `The role must be one of: ${ROLES.join(", ")}.`);
  }
  return v;
}

function permissions(body: Record<string, unknown>): string[] {
  const v = body.permissions;
  if (!Array.isArray(v) || v.some((p) => typeof p !== "string")) {
    throw new HttpError(400, "Permissions must be a list of permission names.");
  }
  const unknown = v.filter((p) => !(PERMISSIONS as readonly string[]).includes(p));
  if (unknown.length > 0) throw new HttpError(400, `Unknown permission: ${unknown.join(", ")}.`);
  return PERMISSIONS.filter((p) => v.includes(p)); // de-duplicated, canonical order
}

function capForRole(r: string, perms: string[]): string[] {
  return r === "subcontractor" ? perms.filter((p) => SUBCONTRACTOR_PERMISSIONS.includes(p)) : perms;
}

function bool(body: Record<string, unknown>, key: string): boolean {
  const v = body[key];
  if (typeof v !== "boolean") throw new HttpError(400, `Please say whether the login is ${key} (true or false).`);
  return v;
}

// ---------- caller and target ----------

type Caller = { id: string; issuedAt: number | null };

// When the access token was issued (its iat, in seconds), read only after Supabase Auth has checked the token.
function issuedAt(token: string): number | null {
  try {
    const part = token.split(".")[1] ?? "";
    const text = atob(part.replace(/-/g, "+").replace(/_/g, "/").padEnd(Math.ceil(part.length / 4) * 4, "="));
    const iat = JSON.parse(text)?.iat;
    return typeof iat === "number" && Number.isFinite(iat) ? iat : null;
  } catch {
    return null;
  }
}

async function authenticate(req: Request): Promise<Caller> {
  const header = req.headers.get("Authorization") ?? "";
  const token = header.replace(/^Bearer\s+/i, "").trim();
  if (!token || token.length > 8192) throw new HttpError(401, "Please sign in first.");
  const { data, error } = await admin.auth.getUser(token);
  if (error || !data?.user) throw new HttpError(401, "Your sign-in has expired. Please sign in again.");
  return { id: data.user.id, issuedAt: issuedAt(token) };
}

// A token issued before the login's sessions were cut off (new password, switched off) no longer counts.
function sessionCutOff(row: MemberRow, who: Caller): boolean {
  if (!row.sessions_valid_after) return false;
  const cutoff = Math.floor(Date.parse(row.sessions_valid_after) / 1000);
  return who.issuedAt === null || who.issuedAt < cutoff;
}

// ---------- rate limits (best effort, per function instance) ----------

const hits = new Map<string, number[]>();
function limited(key: string, max: number, windowMs: number): boolean {
  const t = Date.now();
  const recent = (hits.get(key) ?? []).filter((x) => t - x < windowMs);
  if (recent.length >= max) {
    hits.set(key, recent);
    return true;
  }
  recent.push(t);
  hits.set(key, recent);
  if (hits.size > 10_000) for (const [k, v] of hits) if (!v.length || t - v[v.length - 1] >= 3_600_000) hits.delete(k);
  return false;
}

// Cuts off every session of a login: refresh tokens deleted, older access tokens no longer count (0009_security_hardening.sql).
async function revokeSessions(userId: string): Promise<void> {
  const { error } = await admin.rpc("revoke_user_sessions", { p_user: userId });
  if (!error) return;
  if ((error as { code?: string }).code === "PGRST202") {
    // Migration 0009 has not been run yet: nothing to call. Switched-off logins are still refused by row security.
    console.warn("revoke_user_sessions is missing: run supabase/migrations/0009_security_hardening.sql");
    return;
  }
  console.error("revoke_user_sessions failed", (error as { code?: string }).code ?? "");
  throw new HttpError(500, "The change was saved, but phones that were signed in could not be signed out. Please try again.");
}

// Returns the caller's permission set in the business (all permissions for the owner), or throws 403.
async function callerPermissions(businessId: string, who: Caller): Promise<{ isOwner: boolean; perms: Set<string> }> {
  const userId = who.id;
  const notAllowed = new HttpError(403, "You are not allowed to manage this team.");
  const { data: biz, error: bizErr } = await admin.from("businesses").select("owner_id").eq("id", businessId)
    .maybeSingle();
  if (bizErr) throw new HttpError(500, "Could not check your access. Please try again.");
  if (!biz) throw notAllowed;
  if (biz.owner_id === userId) return { isOwner: true, perms: new Set(PERMISSIONS) };

  const { data: me, error: meErr } = await admin.from("members").select("*").eq("business_id", businessId)
    .eq("user_id", userId).maybeSingle<MemberRow>();
  if (meErr) throw new HttpError(500, "Could not check your access. Please try again.");
  if (!me || me.disabled || me.role === "subcontractor" || !me.permissions.includes("manageTeam")) throw notAllowed;
  if (sessionCutOff(me, who)) throw new HttpError(401, "Your sign-in has expired. Please sign in again.");
  return { isOwner: false, perms: new Set(me.permissions) };
}

async function findTarget(businessId: string, name: string): Promise<MemberRow> {
  const { data, error } = await admin.from("members").select("*").eq("business_id", businessId)
    .eq("username", name).maybeSingle<MemberRow>();
  if (error) throw new HttpError(500, "Could not look up that team member. Please try again.");
  if (!data) throw new HttpError(404, "There is no team member with that username in this business.");
  if (data.role === "owner") throw new HttpError(403, "The owner's login cannot be changed here.");
  return data;
}

function requireSubset(wanted: string[], caller: { isOwner: boolean; perms: Set<string> }) {
  if (caller.isOwner) return;
  const missing = wanted.filter((p) => !caller.perms.has(p));
  if (missing.length > 0) {
    throw new HttpError(403, `You can't give a permission you don't have yourself (${missing.join(", ")}).`);
  }
}

// A manager may only touch logins whose current access is within their own (otherwise resetting a password would
// let them sign in as someone with more access).
function requireCanManage(target: MemberRow, caller: { isOwner: boolean; perms: Set<string> }, callerId: string) {
  if (caller.isOwner) return;
  if (target.user_id === callerId) throw new HttpError(403, "Ask the owner to change your own login.");
  if (target.permissions.some((p) => !caller.perms.has(p))) {
    throw new HttpError(403, "You can't change a team member who has permissions you don't have.");
  }
}

// ---------- actions ----------

async function create(body: Record<string, unknown>, businessId: string, caller: { isOwner: boolean; perms: Set<string> }) {
  const memberId = uuid(body, "member_id");
  const name = username(body);
  const pw = password(body, name);
  const r = role(body);
  const perms = capForRole(r, permissions(body));
  requireSubset(perms, caller);

  const { count, error: countErr } = await admin.from("members").select("user_id", { count: "exact", head: true })
    .eq("business_id", businessId);
  if (countErr) throw new HttpError(500, "Could not check your team. Please try again.");
  if ((count ?? 0) >= MAX_MEMBERS_PER_BUSINESS) {
    throw new HttpError(400, `A business can have at most ${MAX_MEMBERS_PER_BUSINESS} logins. Remove someone first.`);
  }

  const { data: taken } = await admin.from("members").select("user_id").eq("username", name).maybeSingle();
  if (taken) throw new HttpError(409, "username taken");
  const { data: hasLogin } = await admin.from("members").select("user_id").eq("business_id", businessId)
    .eq("member_id", memberId).maybeSingle();
  if (hasLogin) throw new HttpError(409, "This team member already has a login.");

  const { data: created, error: createErr } = await admin.auth.admin.createUser({
    email: `${name}@${EMAIL_DOMAIN}`,
    password: pw,
    email_confirm: true,
    user_metadata: { username: name },
  });
  if (createErr || !created?.user) {
    const msg = `${createErr?.message ?? ""} ${(createErr as { code?: string } | null)?.code ?? ""}`.toLowerCase();
    if (msg.includes("already") || msg.includes("exists") || createErr?.status === 422) {
      throw new HttpError(409, "username taken");
    }
    if (msg.includes("password")) throw new HttpError(400, "That password is too weak. Please choose a longer one.");
    throw new HttpError(500, "Could not create the login. Please try again.");
  }

  const { error: insErr } = await admin.from("members").insert({
    business_id: businessId,
    user_id: created.user.id,
    member_id: memberId,
    role: r,
    permissions: perms,
    username: name,
    disabled: false,
  });
  if (insErr) {
    await admin.auth.admin.deleteUser(created.user.id); // roll back so the username is free again
    if (insErr.code === "23505") throw new HttpError(409, "username taken");
    throw new HttpError(500, "Could not save the team member. Please try again.");
  }
}

async function resetPassword(
  body: Record<string, unknown>, businessId: string, caller: { isOwner: boolean; perms: Set<string> }, callerId: string,
) {
  const name = username(body);
  const pw = password(body, name);
  const target = await findTarget(businessId, name);
  requireCanManage(target, caller, callerId);
  if (limited(`reset:${target.user_id}`, resetsPerTargetPerHour(), 3_600_000)) {
    throw new HttpError(429, "Too many password changes for this person. Please wait an hour.");
  }
  const { error } = await admin.auth.admin.updateUserById(target.user_id, { password: pw });
  if (error) throw new HttpError(500, "Could not change the password. Please try again.");
  // The old password's phones are signed out: no renewing, and their current tokens stop counting.
  await revokeSessions(target.user_id);
}

async function setAccess(
  body: Record<string, unknown>, businessId: string, caller: { isOwner: boolean; perms: Set<string> }, callerId: string,
) {
  const name = username(body);
  const r = role(body);
  const perms = capForRole(r, permissions(body));
  const disabled = bool(body, "disabled");
  const target = await findTarget(businessId, name);
  requireCanManage(target, caller, callerId);
  requireSubset(perms, caller);
  const { error } = await admin.from("members").update({ role: r, permissions: perms, disabled })
    .eq("business_id", businessId).eq("user_id", target.user_id);
  if (error) throw new HttpError(500, "Could not save the new access. Please try again.");
  if (disabled !== target.disabled) {
    // Switched off: banned at Supabase Auth (no sign-in, no renewing) and every session cut off. Back on: unbanned.
    const { error: banErr } = await admin.auth.admin.updateUserById(target.user_id, { ban_duration: disabled ? BAN_FOREVER : "none" });
    if (banErr) console.error("ban change failed", banErr.status ?? "");
  }
  if (disabled) await revokeSessions(target.user_id);
}

async function remove(
  body: Record<string, unknown>, businessId: string, caller: { isOwner: boolean; perms: Set<string> }, callerId: string,
) {
  const name = username(body);
  const target = await findTarget(businessId, name);
  requireCanManage(target, caller, callerId);
  const { error } = await admin.auth.admin.deleteUser(target.user_id);
  if (error && error.status !== 404) {
    console.error("deleteUser failed", error);
    throw new HttpError(500, "Could not remove the login. Please try again.");
  }
  // The members row goes with the auth user (on delete cascade); make sure even if the user was already gone.
  await admin.from("members").delete().eq("business_id", businessId).eq("user_id", target.user_id);
}

// Removes every file under "<prefix>/" in a bucket, sub-folders included ("<business>/<site>/<kind>/<file>").
// Best effort: a missing bucket (migration 0004 not run) or a failed listing just stops.
async function removeFolder(bucket: string, prefix: string, depth = 0): Promise<void> {
  if (depth > 4) return;
  for (let round = 0; round < 50; round++) {
    const { data: entries, error } = await admin.storage.from(bucket).list(prefix, { limit: 1000 });
    if (error || !entries || entries.length === 0) return;
    const files = entries.filter((e) => e.id).map((e) => `${prefix}/${e.name}`);
    const folders = entries.filter((e) => !e.id).map((e) => `${prefix}/${e.name}`);
    if (files.length > 0) await admin.storage.from(bucket).remove(files);
    for (const folder of folders) await removeFolder(bucket, folder, depth + 1);
    if (entries.length < 1000) return;
  }
}

async function deleteMe(callerId: string) {
  const { data: owned, error } = await admin.from("businesses").select("id").eq("owner_id", callerId);
  if (error) throw new HttpError(500, "Could not delete the account. Please try again.");
  for (const b of owned ?? []) {
    const { data: crew } = await admin.from("members").select("user_id").eq("business_id", b.id).neq("user_id", callerId);
    for (const m of crew ?? []) await admin.auth.admin.deleteUser(m.user_id);        // employee logins of this business
    await removeFolder("photos", b.id);                                               // photos and property documents
    await removeFolder("documents", b.id);
    await admin.from("businesses").delete().eq("id", b.id);                           // records and members cascade
  }
  const { error: delErr } = await admin.auth.admin.deleteUser(callerId);
  if (delErr && delErr.status !== 404) {
    console.error("deleteUser failed", delErr);
    throw new HttpError(500, "Could not delete the account. Please try again.");
  }
}

// ---------- entry point ----------

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response(null, { status: ALLOWED_ORIGIN ? 204 : 403, headers: CORS });
  if (req.method !== "POST") return reply(405, { error: "Please use POST." });

  try {
    const declared = Number(req.headers.get("Content-Length") ?? "0");
    if (Number.isFinite(declared) && declared > MAX_BODY_BYTES) throw new HttpError(413, "The request is too large.");
    let body: Record<string, unknown>;
    try {
      const raw = await req.text();
      if (new TextEncoder().encode(raw).length > MAX_BODY_BYTES) throw new HttpError(413, "The request is too large.");
      const parsed = JSON.parse(raw);
      if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) throw new Error();
      body = parsed as Record<string, unknown>;
    } catch (e) {
      if (e instanceof HttpError) throw e;
      throw new HttpError(400, "The request body must be a JSON object.");
    }

    const who = await authenticate(req);
    const callerId = who.id;
    if (limited(`caller:${callerId}`, actionsPerMinute(), 60_000)) {
      throw new HttpError(429, "Too many changes at once. Please wait a minute and try again.");
    }
    const action = typeof body.action === "string" ? body.action : "";
    // Delete my account (App Store rule 5.1.1(v)): any signed-in person may delete their own login. An owner's
    // business, with every record and every employee login in it, goes too. Needs no business_id.
    if (action === "delete_me") {
      await deleteMe(callerId);
      return reply(200, { ok: true });
    }
    if (!["create", "reset_password", "set_access", "remove"].includes(action)) {
      throw new HttpError(400, "Unknown action. Use create, reset_password, set_access or remove.");
    }
    const businessId = uuid(body, "business_id");
    const caller = await callerPermissions(businessId, who);

    switch (action) {
      case "create":
        await create(body, businessId, caller);
        break;
      case "reset_password":
        await resetPassword(body, businessId, caller, callerId);
        break;
      case "set_access":
        await setAccess(body, businessId, caller, callerId);
        break;
      case "remove":
        await remove(body, businessId, caller, callerId);
        break;
    }
    return reply(200, { ok: true });
  } catch (e) {
    if (e instanceof HttpError) return reply(e.status, { error: e.message });
    console.error(e);
    return reply(500, { error: "Something went wrong on the server. Please try again." });
  }
});
