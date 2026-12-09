# Team sync contract (round 1)

The single source of truth for how the app and the Supabase backend talk. Both sides must match this file exactly.
If either side needs a change, change this file in the same commit.

## Configuration
- App reads `RidgelineSupabaseURL` and `RidgelineSupabaseAnonKey` from Info.plist (build settings `RIDGELINE_SUPABASE_URL`,
  `RIDGELINE_SUPABASE_ANON_KEY`, filled from GitHub secrets of the same names). Both empty = team sync is off and the app
  works exactly as today (single device).
- The anon key is public by design. The service-role key is only ever set inside the Edge Function's environment.

## Auth (Supabase GoTrue REST, no SDK)
- Owner sign up: `POST {url}/auth/v1/signup` `{email, password}`. Email confirmation must be OFF in the project
  (Authentication > Providers > Email > "Confirm email" off) so the owner can continue at once.
- Owner / employee sign in: `POST {url}/auth/v1/token?grant_type=password` `{email, password}`.
- Refresh: `POST {url}/auth/v1/token?grant_type=refresh_token` `{refresh_token}`.
- Every request sends headers `apikey: <anon key>` and, when signed in, `Authorization: Bearer <access_token>`.
- Employee usernames: 3 to 32 chars `[a-z0-9._-]`, lowercased, globally unique. The employee's auth email is
  `<username>@crew.ridgelineops.app` (never shown to anyone; nobody can receive mail there). The employee types only the
  username and password.

## Tables (schema public)
```
businesses(id uuid pk default gen_random_uuid(), name text not null, owner_id uuid not null references auth.users,
           created_at timestamptz default now())
members(business_id uuid references businesses on delete cascade, user_id uuid references auth.users on delete cascade,
        member_id uuid null,            -- the app's TeamMember.id; null for the owner
        role text not null,             -- 'owner' or a TeamRole raw value: manager dispatcher crewLead crewMember office
        permissions text[] not null default '{}',   -- Permission raw values (see below); ignored for the owner
        username text unique null,      -- lowercased; null for the owner
        disabled boolean not null default false,
        created_at timestamptz default now(),
        primary key (business_id, user_id))
records(business_id uuid references businesses on delete cascade,
        kind text not null,             -- see kinds
        id uuid not null,               -- the app's own id for that item
        data jsonb not null,            -- the item encoded exactly as the app's Codable type (JSONEncoder, dates ISO-8601)
        deleted boolean not null default false,
        assignees uuid[] not null default '{}',   -- jobs: TeamMember ids assigned
        site_id uuid null, customer_id uuid null, -- denormalised links used by row security
        updated_by uuid default auth.uid(),
        updated_at timestamptz not null default now(),
        seq bigint not null,            -- set by trigger from a sequence on every insert and update; the sync cursor
        primary key (business_id, kind, id))
```
Index on (business_id, seq).

## Kinds and who may see / write them (enforced by row level security)
Permission raw values: viewAllJobs editJobs logVisits useTimeClock viewClients editClients viewRequests answerRequests
viewQuotes editQuotes viewRevenue viewTeam manageTeam manageSettings. The business owner may do everything.
Disabled members may do nothing.

| kind | read | insert / update |
|---|---|---|
| `job` | viewAllJobs, or caller's member_id = any(assignees) | editJobs; or logVisits for a job assigned to caller (status changes) |
| `customer` | viewClients, or linked (records.id = customer_id) from a job the caller can read | editClients |
| `site` | viewClients, or linked (records.id = site_id) from a job the caller can read | editClients |
| `visit` | viewAllJobs, or updated_by = caller, or its site_id is on a job the caller can read | logVisits |
| `timeEntry` | viewTeam, or updated_by = caller | useTimeClock (own rows; manageTeam may edit any) |
| `member` | any active member of the business (name, role only: the app must not put pay in it) | manageTeam |
| `memberPay` | viewRevenue or manageTeam | manageTeam |
| `contract`, `invoice`, `quote`, `expense` | viewRevenue | viewRevenue |
| `setting` | any active member | manageSettings |

Rows are never hard-deleted by the app: delete = update with `deleted = true` (so other devices learn about it).

## REST used by the app (PostgREST)
- Pull: `GET {url}/rest/v1/records?business_id=eq.{b}&seq=gt.{cursor}&order=seq.asc&limit=500`
  (repeat until fewer than 500 rows). Cursor = highest seq seen, stored per business on the device.
- Push: `POST {url}/rest/v1/records` with header `Prefer: resolution=merge-duplicates,return=representation`,
  body = array of rows `{business_id, kind, id, data, deleted, assignees, site_id, customer_id}` (max 200 per call).
  The server sets updated_by, updated_at and seq. Last write wins per record.
- RPC `POST {url}/rest/v1/rpc/create_business` `{p_name}` -> `uuid` (the caller becomes owner; fails if the caller already
  owns or belongs to a business).
- RPC `POST {url}/rest/v1/rpc/my_membership` `{}` -> `[{business_id, business_name, role, member_id, permissions, disabled}]`
  (empty array when the caller belongs to no business).

## Edge Function `team` (POST {url}/functions/v1/team, caller's Bearer token)
Body `{action, business_id, ...}`; caller must be the owner or have manageTeam in that business.
- `create`: `{member_id, username, password, role, permissions}` -> creates the auth user
  (`<username>@crew.ridgelineops.app`, email_confirm true) and the members row. 409 `{error:"username taken"}`.
- `reset_password`: `{username, password}`.
- `set_access`: `{username, role, permissions, disabled}`.
- `remove`: `{username}` -> deletes the auth user (cascade removes the members row).
- `delete_me`: `{}` (no business_id) -> deletes the caller's own login; for an owner also their business, all its records,
  photos and every employee login. Used by Delete account (App Store rule 5.1.1(v)).
Responses: `200 {ok:true}` or `4xx/5xx {error:"plain sentence"}`. Passwords: at least 8 characters.

## Client tracker keys (migration 0002)
```
portal_keys(business_id uuid references businesses on delete cascade,
            slot text not null,          -- 'owner', or a member_id (uuid, stored lowercase)
            company_id text not null,    -- the business id on the tracker server (24 lowercase hex)
            key text not null,           -- the tracker server key (43 base64url characters)
            updated_at timestamptz not null default now(),
            primary key (business_id, slot))
```
- Read: the owner reads every row; an active member with `logVisits` reads only the row whose slot is their member_id.
  Nobody else (managers included) reads anything. Write / delete: the owner only.
- `owner` holds the business key itself (full access on the tracker server for that business). A member row holds a crew
  key minted by the owner's device with `POST /v1/portal/crew-keys {label: <member id>}` on the tracker server: it may
  only `PUT /v1/portal/trucks` and `PUT /v1/portal/eta`.
- REST: `GET {url}/rest/v1/portal_keys?business_id=eq.{b}&select=business_id,slot,company_id,key`;
  upsert `POST {url}/rest/v1/portal_keys?on_conflict=business_id,slot` with `Prefer: resolution=merge-duplicates` and `[{business_id, slot, company_id, key}]`;
  `DELETE {url}/rest/v1/portal_keys?business_id=eq.{b}&slot=eq.{slot}`.
- The owner's device, after each sync round: puts its business key in the `owner` row when there is none (a row already
  there wins: another owner device, with no key or a different one, takes it from there instead of registering a second business,
  and adopts the page links from `GET /v1/portal/pages`); when the tracker server rejects the key (401) the device deletes that row; mints a crew key for each active member
  with `logVisits` (switched-on or invited) that has none; revokes (`DELETE /v1/portal/crew-keys/<member id>`) and deletes
  the rows of everyone else. An employee's device reads its own row after each round and keeps the key in its Keychain.

## Saved routes (migration 0003)
```
saved_routes(business_id uuid references businesses on delete cascade,
             id uuid not null,                    -- the SavedRoute id
             data jsonb not null default '{}',    -- the SavedRoute as the app saves it ({} for a deleted route)
             deleted boolean not null default false,
             crew uuid[] not null default '{}',   -- the route's crewMemberIDs ({} for a deleted route)
             updated_at timestamptz not null,     -- the route's updatedAt (or when it was deleted), whole seconds
             updated_by uuid default auth.uid(),  -- set by the trigger
             server_updated_at timestamptz not null default now(),
             primary key (business_id, id))
```
- Read: active members of the business who have `editJobs` or `viewAllJobs` (and the owner) read every row; any other
  active member reads only the rows whose `crew` holds their member_id. Write (insert / update): the owner and members
  with `editJobs`. Delete: nobody; a deleted route is an update with `deleted = true` (a tombstone).
- Last writer wins: the trigger drops an update whose `updated_at` is older than the row's.
- REST: `GET {url}/rest/v1/saved_routes?business_id=eq.{b}&select=business_id,id,data,deleted,crew,updated_at` (all
  readable rows every round; there are few); upsert `POST {url}/rest/v1/saved_routes?on_conflict=business_id,id` with
  `Prefer: resolution=merge-duplicates,return=minimal` and `[{business_id, id, data, deleted, crew, updated_at}]`.
- The app, after each records round (RouteSync.swift): pulls, takes rows newer than its copy, then (owner / editJobs only)
  pushes routes changed here since they were last synced, routes the cloud lacks, and tombstones for routes deleted here.
  A device that cannot write drops a route that stops coming back (unassigned). When the table is missing (404,
  `PGRST205` or `42P01`) the app skips route sync quietly and keeps routes on each device.

## Pro foundation (migration 0004)
- `rpc/ridgeline_schema_level()` returns 4. The app calls it (POST, `{}`) and pushes the kinds below only once it answers
  4; a 404 (function missing) means the migration has not been run and those records stay on each device.
- New kinds in `records`: `invoice`, `quote`, `sitePrivate` (a site's service prices and contract documents, id = the
  site id; the `site` row never carries them), `storm`, `stormRun`, `routeRun` (`assignees` = driver member ids) and
  `auditEntry` (the edit log; `data.entityKind` is invoice / quote / customer / site / sitePrivate / storm).
- Read / write: see the header of `migrations/0004_pro_foundation.sql`. Crew roles never read invoices, quotes,
  `sitePrivate` or edit-log lines about them.
- Append-only: an update to a stored `auditEntry` or `visit` row is skipped by the trigger (the first copy stays, no
  error). The app never deletes either.
- Pulled rows: the app reads `updated_at` to fill an audit entry's server time.
- Storage: private buckets `photos` (`<business>/<site>/<sha256>.<ext>`, 10 MB, images) and `documents`
  (`<business>/<site>/<kind>/<sha256>.<ext>`, kind = contract / insuranceCertificate / preseasonPhoto / siteMap, 25 MB,
  PDF or images). Upload: `POST {url}/storage/v1/object/{bucket}/{path}` with `x-upsert: false`; a duplicate answer
  (409, or 400 "Duplicate") means the same file is already there. No update or delete policies: files are never
  overwritten. `delete_me` removes both buckets' folders of the business.

## Security hardening (migration 0009)
- `rpc/ridgeline_schema_level()` returns 9.
- New kind `jobPrivate` (id = the job id; `data` = `{jobID, priceLines?, invoicedVisits?}`): read and written by the
  owner and by members with `viewRevenue` who are not subcontractors. The trigger removes `priceLines` and
  `invoicedVisits` from every `job` row and, when the writer may change prices (the owner, the service role or a
  `viewRevenue` non-sub), keeps them in the job's `jobPrivate` row instead. At level 9 the app sends job rows without
  them and the prices in `jobPrivate`.
- A job update by a member without `editJobs` changes only `status`, `occurrenceStatuses`, `checkIns` and
  `clientTexts`; any other key in the new data is replaced with the stored value.
- `members.sessions_valid_after`: an access token issued before it no longer counts as a member (every helper checks
  the token's `iat`). `rpc/revoke_user_sessions(p_user)` (service role only) sets it to now and deletes that user's
  refresh tokens and sessions; the `team` function calls it after a password reset and when a login is disabled, and
  bans a disabled login in Auth.
- TRUNCATE, REFERENCES and TRIGGER are revoked from `anon` and `authenticated` on every table.

## Scope in the app
Synced kinds: customer, site, job, visit, timeEntry, member, memberPay, plus saved routes in their own table; after
migration 0004 also invoice, quote, sitePrivate, storm, stormRun, routeRun and auditEntry, and photo/document uploads.
