-- =====================================================================================================
-- Ridgeline Ops: security hardening (security review, December 2026).
-- Run after 0008: paste this whole file into the Supabase SQL Editor and press Run. Safe to run again.
-- BEFORE running it: update the app on every phone of the business (the app that knows server level 9).
-- AFTER running it: redeploy the `team` Edge Function (it calls revoke_user_sessions and bans switched-off logins).
--
-- 1. Old sessions are cut off. When the owner sets a new password for an employee or switches them off, the `team`
--    function calls revoke_user_sessions(): every refresh token of that login is deleted, so no phone can renew its
--    session, and members.sessions_valid_after is set, so an access token issued before that moment (it would otherwise
--    stay valid until it expires, up to an hour) no longer counts as a member for row security or storage.
--
-- 2. Job prices stay with the people who may see money. A job row is readable by the crew it is assigned to, so its
--    price lines and invoiced visits move to a new kind `jobPrivate` (read and write: viewRevenue, never a
--    subcontractor), the same way property prices moved to `sitePrivate` in 0004. The server enforces it: the price
--    keys are removed from every job row written, and kept in the job's jobPrivate row when the writer may change
--    prices. Existing job rows are converted once, below.
--
-- 3. A crew member who may only log visits changes a job's status, check-ins and client texts, nothing else: other
--    fields they send are replaced by the stored ones (the push still succeeds, so a batch is never refused for it).
--
-- 4. Table privileges: no TRUNCATE, REFERENCES or TRIGGER for app logins on any table (row security does not apply to
--    TRUNCATE). crew_locations had them from Supabase's default privileges.
--
-- Not done on purpose: FORCE ROW LEVEL SECURITY. The SECURITY DEFINER helpers (is_member, has_perm, ...) read the
-- members and records tables as their owner; forcing row security on the owner would make every policy call itself.
-- No app login is the table owner, and the service role (Edge Function only) bypasses row security by design.
-- =====================================================================================================

create or replace function public.ridgeline_schema_level() returns integer
language sql immutable set search_path = public as $$
  select 9;
$$;

-- -----------------------------------------------------------------------------------------------------
-- 1. Session cut-off
-- -----------------------------------------------------------------------------------------------------
alter table public.members add column if not exists sessions_valid_after timestamptz null;

-- When the caller's access token was issued (its `iat` claim), or null.
create or replace function public.jwt_issued_at() returns timestamptz
language plpgsql stable set search_path = public as $$
declare
  raw text := nullif(current_setting('request.jwt.claims', true), '');
  iat text;
begin
  if raw is null then return null; end if;
  iat := raw::jsonb ->> 'iat';
  if iat is null or iat !~ '^[0-9]{1,12}(\.[0-9]+)?$' then return null; end if;
  return to_timestamp(iat::double precision);
exception when others then
  return null;
end;
$$;

-- Does the caller's token still count for a member whose sessions were cut off at `cutoff`?
create or replace function public.member_session_ok(cutoff timestamptz) returns boolean
language sql stable set search_path = public as $$
  select cutoff is null or coalesce(public.jwt_issued_at() >= date_trunc('second', cutoff), false);
$$;

-- 0001's helpers, each now also requiring a token issued after the member's cut-off.
create or replace function public.my_member(b uuid) returns public.members
language sql stable security definer set search_path = public as $$
  select m.* from public.members m
  where m.business_id = b and m.user_id = auth.uid() and not m.disabled
    and public.member_session_ok(m.sessions_valid_after)
  limit 1;
$$;

create or replace function public.my_member_id(b uuid) returns uuid
language sql stable security definer set search_path = public as $$
  select m.member_id from public.members m
  where m.business_id = b and m.user_id = auth.uid() and not m.disabled
    and public.member_session_ok(m.sessions_valid_after)
  limit 1;
$$;

create or replace function public.is_member(b uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select public.is_owner(b)
      or exists (select 1 from public.members m
                 where m.business_id = b and m.user_id = auth.uid() and not m.disabled
                   and public.member_session_ok(m.sessions_valid_after));
$$;

-- 0007's has_perm (subcontractor cap kept).
create or replace function public.has_perm(b uuid, p text) returns boolean
language sql stable security definer set search_path = public as $$
  select public.is_owner(b)
      or exists (select 1 from public.members m
                 where m.business_id = b and m.user_id = auth.uid() and not m.disabled
                   and public.member_session_ok(m.sessions_valid_after)
                   and p = any (m.permissions)
                   and (m.role <> 'subcontractor' or p in ('logVisits', 'useTimeClock')));
$$;

create or replace function public.is_sub(b uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.members m
                 where m.business_id = b and m.user_id = auth.uid() and not m.disabled and m.role = 'subcontractor'
                   and public.member_session_ok(m.sessions_valid_after));
$$;

-- Called by the `team` Edge Function (service role only) after a new password or switching a login off: deletes every
-- refresh token and session of that login and marks earlier access tokens as no longer valid.
create or replace function public.revoke_user_sessions(p_user uuid) returns void
language plpgsql volatile security definer set search_path = public as $$
begin
  if p_user is null then return; end if;
  update public.members set sessions_valid_after = now() where user_id = p_user;
  delete from auth.refresh_tokens where user_id = p_user::text;
  delete from auth.sessions where user_id = p_user;
end;
$$;

-- -----------------------------------------------------------------------------------------------------
-- 2 and 3. Write rules and the records trigger
-- -----------------------------------------------------------------------------------------------------
create or replace function public.can_write_kind(b uuid, k text) returns boolean
language sql stable security definer set search_path = public as $$
  select public.is_member(b) and (
    public.is_owner(b) or coalesce(case
      when k = 'job'                                 then public.has_perm(b, 'editJobs')
      when k in ('customer', 'site')                 then public.has_perm(b, 'editClients')
      when k = 'visit'                               then public.has_perm(b, 'logVisits')
      when k = 'visitWeather'                        then public.has_perm(b, 'logVisits') and not public.is_sub(b)
      when k = 'timeEntry'                           then public.has_perm(b, 'useTimeClock') or public.has_perm(b, 'manageTeam')
      when k in ('member', 'memberPay')              then public.has_perm(b, 'manageTeam')
      when k in ('contract', 'invoice', 'expense')   then public.has_perm(b, 'viewRevenue')
      when k = 'jobPrivate'                          then public.has_perm(b, 'viewRevenue') and not public.is_sub(b)
      when k = 'quote'                               then public.has_perm(b, 'editQuotes')
      when k = 'sitePrivate'                         then public.has_perm(b, 'viewRevenue') or public.has_perm(b, 'editQuotes')
      when k in ('storm', 'stormRun', 'routeRun')    then public.has_perm(b, 'editJobs')
      when k = 'setting'                             then public.has_perm(b, 'manageSettings')
      when k = 'moneySetting'                        then public.has_perm(b, 'manageSettings') and public.has_perm(b, 'viewRevenue')
      when k = 'subRoute'                            then public.has_perm(b, 'editJobs')
      when k in ('subStatement', 'subPayment')       then public.has_perm(b, 'viewRevenue') or public.has_perm(b, 'manageTeam')
      when k = 'timesheetWeek'                       then public.has_perm(b, 'manageTeam')
      else false                                     -- ownerData: the owner only; auditEntry, stopClaim: can_write_record
    end, false));
$$;

-- The job keys a crew member who may only log visits is allowed to change.
create or replace function public.job_crew_keys() returns text[]
language sql immutable set search_path = public as $$
  select array['status', 'occurrenceStatuses', 'checkIns', 'clientTexts'];
$$;

-- records trigger (0008's, plus: job prices go to jobPrivate; crew may change only the crew keys of a job).
create or replace function public.records_before_write() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  price jsonb;
begin
  if tg_op = 'UPDATE' then
    if new.business_id <> old.business_id or new.kind <> old.kind or new.id <> old.id then
      raise exception 'A record cannot be moved to another business, kind or id.';
    end if;
    -- Append-only proof, its verified weather and the edit log: the first copy stays. Skipping (not raising) keeps a
    -- batch with a repeat going.
    if old.kind in ('auditEntry', 'visit', 'visitWeather') then
      return null;
    end if;
    -- Someone who may only log visits can change a job's status, not who or what it is for.
    if new.kind = 'job' and auth.uid() is not null and not public.has_perm(new.business_id, 'editJobs') then
      if not (new.assignees @> old.assignees and new.assignees <@ old.assignees)
         or new.site_id is distinct from old.site_id
         or new.customer_id is distinct from old.customer_id
         or new.deleted is distinct from old.deleted then
        raise exception 'You can only change the status of a job assigned to you.';
      end if;
      -- Only the crew keys change; everything else stays as stored.
      new.data := (old.data - public.job_crew_keys())
                  || coalesce((select jsonb_object_agg(e.key, e.value) from jsonb_each(new.data) e
                               where e.key = any (public.job_crew_keys())), '{}'::jsonb);
    end if;
    -- A driver who is not a dispatcher cannot hand a route run to other people or delete it.
    if new.kind = 'routeRun' and auth.uid() is not null and not public.has_perm(new.business_id, 'editJobs') then
      if not (new.assignees @> old.assignees) or new.deleted is distinct from old.deleted then
        raise exception 'You can only update a route run you drive.';
      end if;
    end if;
    -- Two drivers on one stop: the claim that stands is kept (skipped, not raised, so the rest of the batch goes in).
    if new.kind = 'stopClaim' and auth.uid() is not null and not public.has_perm(new.business_id, 'editJobs') then
      if new.deleted then
        raise exception 'A stop claim cannot be deleted.';
      end if;
      if not old.deleted and not public.stop_claim_wins(new.data, old.data) then
        return null;
      end if;
    end if;
    -- The person may only submit a week that is open or was sent back; a decided week stays as the manager left it.
    if new.kind = 'timesheetWeek' and auth.uid() is not null and not public.has_perm(new.business_id, 'manageTeam') then
      if new.deleted or not (old.assignees <@ new.assignees and new.assignees <@ old.assignees) then
        raise exception 'You can only submit your own timesheet.';
      end if;
      if coalesce(old.data ->> 'status', 'open') not in ('open', 'sentBack') then
        return null;
      end if;
    end if;
  end if;
  if tg_op = 'INSERT' and new.kind in ('auditEntry', 'visitWeather') and new.deleted
     and not exists (select 1 from public.records r where r.business_id = new.business_id and r.kind = new.kind and r.id = new.id) then
    raise exception 'An edit-log line or a visit''s weather cannot be stored as deleted.';
  end if;

  -- Job prices never stay in the job row (crew phones read it). Someone who may see money keeps them in jobPrivate.
  if new.kind = 'job' and jsonb_typeof(new.data) = 'object' and (new.data ? 'priceLines' or new.data ? 'invoicedVisits') then
    price := jsonb_strip_nulls(jsonb_build_object('jobID', upper(new.id::text),
                                                  'priceLines', new.data -> 'priceLines',
                                                  'invoicedVisits', new.data -> 'invoicedVisits'));
    new.data := new.data - 'priceLines' - 'invoicedVisits';
    if auth.uid() is null
       or (public.has_perm(new.business_id, 'viewRevenue') and not public.is_sub(new.business_id)) then
      insert into public.records (business_id, kind, id, data, deleted, assignees, site_id, customer_id, seq)
      values (new.business_id, 'jobPrivate', new.id, price, false, '{}', new.site_id, new.customer_id, 0)
      on conflict (business_id, kind, id) do update
        set data = excluded.data, deleted = false, site_id = excluded.site_id, customer_id = excluded.customer_id;
    end if;
  end if;

  perform pg_advisory_xact_lock(hashtextextended('ridgeline-records:' || new.business_id::text, 0));
  new.seq        := nextval('public.records_seq');
  new.updated_at := now();
  new.updated_by := auth.uid();
  return new;
end;
$$;

drop trigger if exists records_before_write on public.records;
create trigger records_before_write
  before insert or update on public.records
  for each row execute function public.records_before_write();

-- -----------------------------------------------------------------------------------------------------
-- Row level security on records: 0008's select policy plus jobPrivate (viewRevenue, never a subcontractor).
-- Insert and update policies are unchanged (they call can_write_kind / can_write_record).
-- -----------------------------------------------------------------------------------------------------
drop policy if exists records_select on public.records;
create policy records_select on public.records for select to authenticated
  using (
    public.is_member(business_id) and (
      public.is_owner(business_id)
      or (public.is_sub(business_id) and coalesce(case
        when kind = 'member' then id = public.my_member_id(business_id)
        when kind = 'visit' then updated_by = auth.uid()
        when kind = 'timeEntry' then updated_by = auth.uid() or public.my_member_id(business_id) = any (assignees)
        when kind = 'routeRun' then public.my_member_id(business_id) = any (assignees) or updated_by = auth.uid()
        when kind = 'stopClaim' then public.my_member_id(business_id) = any (assignees) or public.sub_sees_site(business_id, site_id)
        when kind in ('subRoute', 'subStatement') then public.my_member_id(business_id) = any (assignees)
        when kind = 'timesheetWeek' then public.my_member_id(business_id) = any (assignees) or updated_by = auth.uid()
        else false
      end, false))
      or (not public.is_sub(business_id) and coalesce(case
        when kind = 'job' then
          public.has_perm(business_id, 'viewAllJobs') or public.my_member_id(business_id) = any (assignees)
        when kind = 'customer' then
          public.has_perm(business_id, 'viewClients') or public.job_links_customer(business_id, id)
        when kind = 'site' then
          public.has_perm(business_id, 'viewClients') or public.job_links_site(business_id, id)
        when kind = 'visit' then
          public.has_perm(business_id, 'viewAllJobs') or updated_by = auth.uid()
          or (site_id is not null and public.job_links_site(business_id, site_id))
        when kind = 'timeEntry' then
          public.has_perm(business_id, 'viewTeam') or updated_by = auth.uid()
          or public.my_member_id(business_id) = any (assignees)
        when kind in ('member', 'setting', 'storm', 'stormRun', 'stopClaim') then
          true
        when kind = 'memberPay' then
          public.has_perm(business_id, 'viewRevenue') or public.has_perm(business_id, 'manageTeam')
        when kind in ('contract', 'invoice', 'expense', 'moneySetting', 'jobPrivate') then
          public.has_perm(business_id, 'viewRevenue')
        when kind = 'visitWeather' then
          public.has_perm(business_id, 'viewAllJobs') or updated_by = auth.uid()
          or (site_id is not null and public.job_links_site(business_id, site_id))
        when kind in ('quote', 'sitePrivate') then
          public.has_perm(business_id, 'viewQuotes') or public.has_perm(business_id, 'editQuotes')
          or public.has_perm(business_id, 'viewRevenue')
        when kind = 'routeRun' then
          public.has_perm(business_id, 'viewAllJobs') or public.my_member_id(business_id) = any (assignees)
          or updated_by = auth.uid()
        when kind = 'auditEntry' then
          public.can_read_audit(business_id, data ->> 'entityKind')
        when kind = 'subRoute' then
          public.has_perm(business_id, 'editJobs') or public.has_perm(business_id, 'viewAllJobs')
        when kind = 'subStatement' then
          public.has_perm(business_id, 'viewRevenue') or public.has_perm(business_id, 'manageTeam')
          or public.my_member_id(business_id) = any (assignees)
        when kind = 'subPayment' then
          public.has_perm(business_id, 'viewRevenue') or public.has_perm(business_id, 'manageTeam')
        when kind = 'timesheetWeek' then
          public.has_perm(business_id, 'viewTeam') or public.has_perm(business_id, 'manageTeam')
          or public.my_member_id(business_id) = any (assignees) or updated_by = auth.uid()
        else false
      end, false))));

-- Existing job rows: their prices move to jobPrivate once (the trigger does it; run as the SQL editor, auth.uid() is
-- null, so the prices are always kept). A second run finds nothing left to move.
update public.records set data = data
 where kind = 'job' and jsonb_typeof(data) = 'object' and (data ? 'priceLines' or data ? 'invoicedVisits');

-- -----------------------------------------------------------------------------------------------------
-- 4. Privileges
-- -----------------------------------------------------------------------------------------------------
revoke truncate, references, trigger on public.businesses, public.members, public.records, public.portal_keys,
  public.saved_routes, public.crew_locations from anon, authenticated;
revoke all on public.crew_locations from anon, authenticated;
grant select, insert, update, delete on public.crew_locations to authenticated;
grant all on public.crew_locations to service_role;
-- members.sessions_valid_after is written only by revoke_user_sessions (and the service role).

revoke execute on function public.jwt_issued_at(), public.member_session_ok(timestamptz), public.my_member(uuid),
  public.my_member_id(uuid), public.is_member(uuid), public.has_perm(uuid, text), public.is_sub(uuid),
  public.can_write_kind(uuid, text), public.job_crew_keys(), public.ridgeline_schema_level()
  from public, anon;
grant execute on function public.jwt_issued_at(), public.member_session_ok(timestamptz), public.my_member(uuid),
  public.my_member_id(uuid), public.is_member(uuid), public.has_perm(uuid, text), public.is_sub(uuid),
  public.can_write_kind(uuid, text), public.job_crew_keys(), public.ridgeline_schema_level()
  to authenticated, service_role;
revoke execute on function public.revoke_user_sessions(uuid) from public, anon, authenticated;
grant execute on function public.revoke_user_sessions(uuid) to service_role;
revoke execute on function public.records_before_write() from public, anon, authenticated;
