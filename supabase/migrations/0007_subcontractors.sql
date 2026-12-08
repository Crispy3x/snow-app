-- =====================================================================================================
-- Ridgeline Ops Pro, phase 7: subcontractors, what they are owed, and weekly timesheet approval.
-- Run after 0006: paste this whole file into the Supabase SQL Editor and press Run. Safe to run again.
-- After running it, redeploy the `team` Edge Function (it now accepts the subcontractor role).
-- Until it has been run the app keeps sub routes, sub pay and timesheet approvals on each phone (it waits for level 7),
-- and the owner cannot give anyone the subcontractor role.
--
-- 1. New role 'subcontractor': an outside company or operator. The server caps what they can ever do, whatever
--    permissions their row lists: only logVisits and useTimeClock count (has_perm). They read ONLY:
--      member       their own row (not the rest of the team)
--      visit        the visits they logged
--      timeEntry    their own shifts
--      routeRun     route runs they drive
--      stopClaim    claims on stops sent to them
--      subRoute     the route cards sent to them (the stops: address, map point, gate code and instructions, services
--                   without prices, site notes, site maps; the client's phone only when the owner allows it)
--      subStatement their own pay statement (what is owed to them, never what clients are billed)
--      timesheetWeek their own weeks
--    and never: customers, sites, jobs (which carry prices), invoices, quotes, property prices, contracts, expenses,
--    member pay, storms and storm runs of the whole business, the edit log, settings. The members table shows them their
--    own row only. Photos and site documents: only for properties on their route cards, and only site maps and
--    preseason photos. A sub may log visits and stop claims only at properties on their route cards.
--
-- 2. New record kinds:
--      subRoute      one per subcontractor and route. id = a hash; `assignees` = [the sub]. data->'siteIDs' lists the
--                    properties. read: the sub, editJobs, viewAllJobs. write: editJobs.
--      subStatement  one per subcontractor (id = their member id), `assignees` = [the sub].
--                    read: the sub, viewRevenue, manageTeam. write: viewRevenue or manageTeam.
--      subPayment    a payment to a sub. read and write: viewRevenue or manageTeam.
--      timesheetWeek one person's week. `assignees` = [the person]. read: viewTeam, manageTeam, the person.
--                    write: manageTeam; the person may only submit (status 'submitted') a week that is open or was sent
--                    back. An approved week cannot be changed by the person (the write is skipped).
--    Edit-log lines about 'timesheet' (read viewTeam/manageTeam, write manageTeam) and 'subPayment' (viewRevenue or
--    manageTeam).
-- =====================================================================================================

create or replace function public.ridgeline_schema_level() returns integer
language sql immutable set search_path = public as $$
  select 7;
$$;

-- -----------------------------------------------------------------------------------------------------
-- The role
-- -----------------------------------------------------------------------------------------------------
alter table public.members drop constraint if exists members_role_check;
alter table public.members add constraint members_role_check
  check (role in ('owner', 'manager', 'dispatcher', 'crewLead', 'crewMember', 'office', 'subcontractor'));

-- Is the caller an active subcontractor of business b?
create or replace function public.is_sub(b uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.members m
                 where m.business_id = b and m.user_id = auth.uid() and not m.disabled and m.role = 'subcontractor');
$$;

-- 0001's has_perm, with the subcontractor cap: only logVisits and useTimeClock ever count for them.
create or replace function public.has_perm(b uuid, p text) returns boolean
language sql stable security definer set search_path = public as $$
  select public.is_owner(b)
      or exists (select 1 from public.members m
                 where m.business_id = b and m.user_id = auth.uid() and not m.disabled
                   and p = any (m.permissions)
                   and (m.role <> 'subcontractor' or p in ('logVisits', 'useTimeClock')));
$$;

-- Is property sid on one of the caller's (a subcontractor's) route cards?
create or replace function public.sub_sees_site(b uuid, sid uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select sid is not null and public.my_member_id(b) is not null and exists (
    select 1 from public.records r
    where r.business_id = b and r.kind = 'subRoute' and not r.deleted
      and public.my_member_id(b) = any (r.assignees)
      and exists (select 1 from jsonb_array_elements_text(coalesce(r.data -> 'siteIDs', '[]'::jsonb)) s
                  where lower(s) = lower(sid::text)));
$$;

-- -----------------------------------------------------------------------------------------------------
-- Write rules (0004's can_write_kind / can_write_audit / 0006's can_write_record, plus the new kinds)
-- -----------------------------------------------------------------------------------------------------
create or replace function public.can_write_kind(b uuid, k text) returns boolean
language sql stable security definer set search_path = public as $$
  select public.is_member(b) and (
    public.is_owner(b) or coalesce(case
      when k = 'job'                                 then public.has_perm(b, 'editJobs')
      when k in ('customer', 'site')                 then public.has_perm(b, 'editClients')
      when k = 'visit'                               then public.has_perm(b, 'logVisits')
      when k = 'timeEntry'                           then public.has_perm(b, 'useTimeClock') or public.has_perm(b, 'manageTeam')
      when k in ('member', 'memberPay')              then public.has_perm(b, 'manageTeam')
      when k in ('contract', 'invoice', 'expense')   then public.has_perm(b, 'viewRevenue')
      when k = 'quote'                               then public.has_perm(b, 'editQuotes')
      when k = 'sitePrivate'                         then public.has_perm(b, 'viewRevenue') or public.has_perm(b, 'editQuotes')
      when k in ('storm', 'stormRun', 'routeRun')    then public.has_perm(b, 'editJobs')
      when k = 'setting'                             then public.has_perm(b, 'manageSettings')
      when k = 'subRoute'                            then public.has_perm(b, 'editJobs')
      when k in ('subStatement', 'subPayment')       then public.has_perm(b, 'viewRevenue') or public.has_perm(b, 'manageTeam')
      when k = 'timesheetWeek'                       then public.has_perm(b, 'manageTeam')
      else false                                     -- auditEntry, stopClaim: see can_write_record
    end, false));
$$;

create or replace function public.can_write_audit(b uuid, entity text) returns boolean
language sql stable security definer set search_path = public as $$
  select public.is_member(b) and (
    public.is_owner(b) or coalesce(case
      when entity = 'invoice'                then public.has_perm(b, 'viewRevenue')
      when entity = 'quote'                  then public.has_perm(b, 'editQuotes') or public.has_perm(b, 'viewRevenue')
      when entity in ('customer', 'site')    then public.has_perm(b, 'editClients')
      when entity = 'sitePrivate'            then public.has_perm(b, 'viewRevenue') or public.has_perm(b, 'editQuotes')
      when entity = 'storm'                  then public.has_perm(b, 'editJobs')
      when entity = 'timesheet'              then public.has_perm(b, 'manageTeam')
      when entity = 'subPayment'             then public.has_perm(b, 'viewRevenue') or public.has_perm(b, 'manageTeam')
      else false
    end, false));
$$;

create or replace function public.can_read_audit(b uuid, entity text) returns boolean
language sql stable security definer set search_path = public as $$
  select public.is_member(b) and not public.is_sub(b) and (
    public.is_owner(b) or coalesce(case
      when entity = 'invoice'                then public.has_perm(b, 'viewRevenue')
      when entity in ('quote', 'sitePrivate') then public.has_perm(b, 'viewQuotes') or public.has_perm(b, 'editQuotes')
                                                  or public.has_perm(b, 'viewRevenue')
      when entity in ('customer', 'site')    then public.has_perm(b, 'viewClients') or public.has_perm(b, 'editClients')
      when entity = 'storm'                  then true
      when entity = 'timesheet'              then public.has_perm(b, 'viewTeam') or public.has_perm(b, 'manageTeam')
      when entity = 'subPayment'             then public.has_perm(b, 'viewRevenue') or public.has_perm(b, 'manageTeam')
      else false
    end, false));
$$;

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
    -- The person submits their own week; nothing else.
    when k = 'timesheetWeek' then public.can_write_kind(b, k)
                               or (public.is_member(b) and public.has_perm(b, 'useTimeClock') and public.my_member_id(b) is not null
                                   and public.my_member_id(b) = any (a) and d ->> 'status' = 'submitted'
                                   and (d -> 'approved') is null)
    else public.can_write_kind(b, k)
  end;
$$;

-- A subcontractor writes only visits and stop claims at properties on their route cards, their own shifts, their
-- route runs and their own timesheet weeks.
create or replace function public.sub_write_ok(b uuid, k text, sid uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select not public.is_sub(b)
      or (k in ('visit', 'stopClaim') and public.sub_sees_site(b, sid))
      or k in ('timeEntry', 'routeRun', 'timesheetWeek');
$$;

-- -----------------------------------------------------------------------------------------------------
-- records trigger (0006's, plus the timesheetWeek rule).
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
-- Row level security on records (replaces 0006's select, 0004/0005's insert and update).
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

drop policy if exists records_insert on public.records;
create policy records_insert on public.records for insert to authenticated
  with check (
    public.sub_write_ok(business_id, kind, site_id) and (
      public.can_write_record(business_id, kind, assignees, data)
      or (kind = 'job'
          and not public.is_sub(business_id)
          and public.has_perm(business_id, 'logVisits')
          and public.my_member_id(business_id) = any (assignees)
          and public.job_assigned_to_me(business_id, id))));

drop policy if exists records_update on public.records;
create policy records_update on public.records for update to authenticated
  using (
    public.sub_write_ok(business_id, kind, site_id) and (
      (public.can_write_record(business_id, kind, assignees, data)
         and (kind not in ('timeEntry', 'timesheetWeek') or updated_by = auth.uid() or public.has_perm(business_id, 'manageTeam')
              or public.my_member_id(business_id) = any (assignees)))
      or (kind = 'job'
          and not public.is_sub(business_id)
          and public.has_perm(business_id, 'logVisits')
          and public.my_member_id(business_id) = any (assignees))
      -- the person submits their stored week even when its status is not 'submitted' yet
      or (kind = 'timesheetWeek' and public.has_perm(business_id, 'useTimeClock')
          and public.my_member_id(business_id) = any (assignees))))
  with check (
    public.sub_write_ok(business_id, kind, site_id) and (
      public.can_write_record(business_id, kind, assignees, data)
      or (kind = 'job'
          and not public.is_sub(business_id)
          and public.has_perm(business_id, 'logVisits')
          and public.my_member_id(business_id) = any (assignees))));

-- -----------------------------------------------------------------------------------------------------
-- members: a subcontractor sees only their own row.
-- -----------------------------------------------------------------------------------------------------
drop policy if exists members_select on public.members;
create policy members_select on public.members for select to authenticated
  using (public.is_member(business_id) and (not public.is_sub(business_id) or user_id = auth.uid()));

-- -----------------------------------------------------------------------------------------------------
-- Storage: photos and documents only for the properties on a subcontractor's route cards.
-- -----------------------------------------------------------------------------------------------------
drop policy if exists "ridgeline photos read" on storage.objects;
create policy "ridgeline photos read" on storage.objects for select to authenticated
  using (bucket_id = 'photos'
         and public.is_member(public.uuid_or_null((storage.foldername(name))[1]))
         and (not public.is_sub(public.uuid_or_null((storage.foldername(name))[1]))
              or public.sub_sees_site(public.uuid_or_null((storage.foldername(name))[1]), public.uuid_or_null((storage.foldername(name))[2]))));

drop policy if exists "ridgeline photos upload" on storage.objects;
create policy "ridgeline photos upload" on storage.objects for insert to authenticated
  with check (bucket_id = 'photos'
              and public.has_perm(public.uuid_or_null((storage.foldername(name))[1]), 'logVisits')
              and (not public.is_sub(public.uuid_or_null((storage.foldername(name))[1]))
                   or public.sub_sees_site(public.uuid_or_null((storage.foldername(name))[1]), public.uuid_or_null((storage.foldername(name))[2]))));

create or replace function public.can_read_document(path text) returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce((
    select public.is_member(b) and (
      public.is_owner(b)
      or (public.is_sub(b) and (storage.foldername(path))[3] in ('preseasonPhoto', 'siteMap')
          and public.sub_sees_site(b, public.uuid_or_null((storage.foldername(path))[2])))
      or (not public.is_sub(b) and case (storage.foldername(path))[3]
        when 'contract' then public.has_perm(b, 'viewRevenue') or public.has_perm(b, 'viewQuotes') or public.has_perm(b, 'editQuotes')
        when 'insuranceCertificate' then public.has_perm(b, 'viewClients') or public.has_perm(b, 'editClients')
                                         or public.has_perm(b, 'viewRevenue')
        when 'preseasonPhoto' then true
        when 'siteMap' then true
        else false
      end))
    from (select public.uuid_or_null((storage.foldername(path))[1]) as b) x), false);
$$;

-- -----------------------------------------------------------------------------------------------------
-- Privileges
-- -----------------------------------------------------------------------------------------------------
revoke execute on function public.is_sub(uuid), public.sub_sees_site(uuid, uuid), public.sub_write_ok(uuid, text, uuid),
  public.has_perm(uuid, text), public.can_write_kind(uuid, text), public.can_write_audit(uuid, text),
  public.can_read_audit(uuid, text), public.can_write_record(uuid, text, uuid[], jsonb), public.can_read_document(text),
  public.ridgeline_schema_level()
  from public, anon;
grant execute on function public.is_sub(uuid), public.sub_sees_site(uuid, uuid), public.sub_write_ok(uuid, text, uuid),
  public.has_perm(uuid, text), public.can_write_kind(uuid, text), public.can_write_audit(uuid, text),
  public.can_read_audit(uuid, text), public.can_write_record(uuid, text, uuid[], jsonb), public.can_read_document(text),
  public.ridgeline_schema_level()
  to authenticated, service_role;
revoke execute on function public.records_before_write() from public, anon, authenticated;
