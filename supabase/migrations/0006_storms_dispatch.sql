-- =====================================================================================================
-- Ridgeline Ops Pro, phase 3: storm dispatch, stop claims on shared routes, and the owner's crew map.
-- Run after 0004 and 0005: paste this whole file into the Supabase SQL Editor and press Run. Safe to run again.
-- Until it has been run: storms made from routes, dispatch, the live board and route reordering still work (they ride
-- on the storm records 0004 added); stop claims stay on each phone (so two drivers on one route are not warned about
-- each other), and the crew map stays empty. The app asks ridgeline_schema_level() and waits for 6.
--
-- 1. New record kind in public.records (same table, same columns):
--   stopClaim   "this driver has this stop of this storm". id = a hash of the storm run and the property, so every
--               phone's claim on one stop is the same row. `assignees` = [the driver's member id] (empty for the owner).
--               read: every active member        write: editJobs, or logVisits when the row names the caller
--               Two drivers: the earlier claim stays (done beats checked in; a claim that holds the stop beats a
--               skipped or released one; the same driver may always update their own). The app runs the same rule
--               (StormStopClaims.winner), so every phone agrees. Someone with editJobs may release or change any claim.
--               A crew member can never delete a claim.
--
-- 2. New table public.crew_locations: the latest position of each crew member who is clocked in or driving a route,
--    with the app open. One row per login, overwritten about every 45 seconds, deleted at clock-out.
--    write: only your own row (user_id = you), while you are an active member of the business
--    read:  the owner, and members with editJobs or manageTeam; rows older than 30 minutes are not returned
--    Rows older than 12 hours are removed whenever anyone in the business writes.
-- =====================================================================================================

create or replace function public.ridgeline_schema_level() returns integer
language sql immutable set search_path = public as $$
  select 6;
$$;

-- -----------------------------------------------------------------------------------------------------
-- Write rule for one row (0004's, plus stopClaim).
-- -----------------------------------------------------------------------------------------------------
create or replace function public.can_write_record(b uuid, k text, a uuid[], d jsonb) returns boolean
language sql stable security definer set search_path = public as $$
  select case
    when k = 'auditEntry' then public.can_write_audit(b, d ->> 'entityKind')
    when k = 'routeRun'   then public.can_write_kind(b, k)
                               or (public.is_member(b) and public.has_perm(b, 'logVisits') and public.my_member_id(b) = any (a))
    when k = 'stopClaim'  then public.is_member(b) and (
                                 public.has_perm(b, 'editJobs')
                                 or (public.has_perm(b, 'logVisits') and public.my_member_id(b) is not null
                                     and a = array[public.my_member_id(b)]
                                     and (d ->> 'memberID') is not null
                                     and lower(d ->> 'memberID') = public.my_member_id(b)::text))
    else public.can_write_kind(b, k)
  end;
$$;

-- Which of two claims on one stop stands (the app's StormStopClaims.winner). True when `n` replaces `o`.
create or replace function public.stop_claim_wins(n jsonb, o jsonb) returns boolean
language plpgsql immutable set search_path = public as $$
declare
  n_key text := coalesce(lower(n ->> 'memberID'), 'name:' || lower(coalesce(n ->> 'name', '')));
  o_key text := coalesce(lower(o ->> 'memberID'), 'name:' || lower(coalesce(o ->> 'name', '')));
  n_holds boolean := coalesce(n ->> 'status', '') in ('claimed', 'done');
  o_holds boolean := coalesce(o ->> 'status', '') in ('claimed', 'done');
  n_rank int := case n ->> 'status' when 'done' then 2 when 'claimed' then 1 else 0 end;
  o_rank int := case o ->> 'status' when 'done' then 2 when 'claimed' then 1 else 0 end;
  n_at text := left(coalesce(n ->> 'claimedAt', ''), 19);
  o_at text := left(coalesce(o ->> 'claimedAt', ''), 19);
begin
  if n_key = o_key then return true; end if;          -- the same driver updates their own claim
  if n_holds <> o_holds then return n_holds; end if;   -- holding the stop beats skipped or released
  if not n_holds then return true; end if;             -- neither holds it: the newer word stands
  if n_rank <> o_rank then return n_rank > o_rank; end if;
  if n_at <> o_at then return n_at < o_at; end if;     -- the earlier check-in
  return n_key < o_key;
end;
$$;

-- -----------------------------------------------------------------------------------------------------
-- records trigger (0004's, plus the stopClaim rules).
-- -----------------------------------------------------------------------------------------------------
create or replace function public.records_before_write() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'UPDATE' then
    if new.business_id <> old.business_id or new.kind <> old.kind or new.id <> old.id then
      raise exception 'A record cannot be moved to another business, kind or id.';
    end if;
    -- Append-only proof and edit log: the first copy stays. Skipping (not raising) keeps a batch with a repeat going.
    if old.kind in ('auditEntry', 'visit') then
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
  end if;
  if tg_op = 'INSERT' and new.kind = 'auditEntry' and new.deleted
     and not exists (select 1 from public.records r where r.business_id = new.business_id and r.kind = new.kind and r.id = new.id) then
    raise exception 'An edit-log line cannot be stored as deleted.';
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
-- Row level security on records: 0005's policies, with stopClaim readable by every member.
-- -----------------------------------------------------------------------------------------------------
drop policy if exists records_select on public.records;
create policy records_select on public.records for select to authenticated
  using (
    public.is_member(business_id) and (
      public.is_owner(business_id) or coalesce(case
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
        when kind in ('contract', 'invoice', 'expense') then
          public.has_perm(business_id, 'viewRevenue')
        when kind in ('quote', 'sitePrivate') then
          public.has_perm(business_id, 'viewQuotes') or public.has_perm(business_id, 'editQuotes')
          or public.has_perm(business_id, 'viewRevenue')
        when kind = 'routeRun' then
          public.has_perm(business_id, 'viewAllJobs') or public.my_member_id(business_id) = any (assignees)
          or updated_by = auth.uid()
        when kind = 'auditEntry' then
          public.can_read_audit(business_id, data ->> 'entityKind')
        else false
      end, false)));

-- records_insert and records_update (0004 / 0005) call can_write_record, so they pick up the stopClaim rule as is.

-- -----------------------------------------------------------------------------------------------------
-- Crew map: latest position per login.
-- -----------------------------------------------------------------------------------------------------
create table if not exists public.crew_locations (
  business_id uuid not null references public.businesses on delete cascade,
  user_id     uuid not null default auth.uid() references auth.users on delete cascade,
  member_id   uuid null,
  name        text not null default '',
  latitude    double precision not null,
  longitude   double precision not null,
  accuracy_m  double precision null,
  clocked_in  boolean not null default false,
  route_name  text null,
  trail       jsonb not null default '[]'::jsonb,
  fix_at      timestamptz null,
  updated_at  timestamptz not null default now(),
  primary key (business_id, user_id),
  constraint crew_locations_lat_check check (latitude between -90 and 90),
  constraint crew_locations_lon_check check (longitude between -180 and 180),
  constraint crew_locations_name_check check (char_length(name) <= 80),
  constraint crew_locations_route_check check (route_name is null or char_length(route_name) <= 120),
  constraint crew_locations_trail_check check (jsonb_typeof(trail) = 'array' and jsonb_array_length(trail) <= 400)
);

create index if not exists crew_locations_updated_idx on public.crew_locations (business_id, updated_at);

alter table public.crew_locations enable row level security;

-- Every write: the row is the caller's own, the time is the server's, the member id is the caller's, and stale rows of
-- the business (12 hours) are cleared.
create or replace function public.crew_locations_before_write() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  new.user_id    := auth.uid();
  new.member_id  := public.my_member_id(new.business_id);
  new.updated_at := now();
  delete from public.crew_locations
   where business_id = new.business_id and updated_at < now() - interval '12 hours' and user_id <> new.user_id;
  return new;
end;
$$;

drop trigger if exists crew_locations_before_write on public.crew_locations;
create trigger crew_locations_before_write
  before insert or update on public.crew_locations
  for each row execute function public.crew_locations_before_write();

drop policy if exists crew_locations_select on public.crew_locations;
create policy crew_locations_select on public.crew_locations for select to authenticated
  using (
    (user_id = auth.uid())
    or (public.is_member(business_id)
        and (public.is_owner(business_id) or public.has_perm(business_id, 'editJobs') or public.has_perm(business_id, 'manageTeam'))
        and updated_at > now() - interval '30 minutes'));

drop policy if exists crew_locations_insert on public.crew_locations;
create policy crew_locations_insert on public.crew_locations for insert to authenticated
  with check (user_id = auth.uid() and public.is_member(business_id));

drop policy if exists crew_locations_update on public.crew_locations;
create policy crew_locations_update on public.crew_locations for update to authenticated
  using (user_id = auth.uid())
  with check (user_id = auth.uid() and public.is_member(business_id));

drop policy if exists crew_locations_delete on public.crew_locations;
create policy crew_locations_delete on public.crew_locations for delete to authenticated
  using (user_id = auth.uid() or public.is_owner(business_id));

-- -----------------------------------------------------------------------------------------------------
-- Privileges
-- -----------------------------------------------------------------------------------------------------
revoke all on public.crew_locations from anon;
grant select, insert, update, delete on public.crew_locations to authenticated;
revoke execute on function public.stop_claim_wins(jsonb, jsonb), public.ridgeline_schema_level(),
  public.can_write_record(uuid, text, uuid[], jsonb)
  from public, anon;
grant execute on function public.stop_claim_wins(jsonb, jsonb), public.ridgeline_schema_level(),
  public.can_write_record(uuid, text, uuid[], jsonb)
  to authenticated, service_role;
revoke execute on function public.records_before_write(), public.crew_locations_before_write() from public, anon, authenticated;
