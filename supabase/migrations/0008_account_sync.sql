-- =====================================================================================================
-- Ridgeline Ops: account sync. Everything the business keeps is saved to the owner's account, not only on the phone.
-- Run after 0007: paste this whole file into the Supabase SQL Editor and press Run. Safe to run again.
-- Until it has been run the app keeps contracts, expenses, receipts, the business settings and the verified weather of
-- visits on each phone (it waits for ridgeline_schema_level() = 8), and syncs everything else as before.
-- No Edge Function redeploy is needed.
--
-- New record kinds in public.records (same table, same columns):
--   contract      a client's season contract (prices).          read: viewRevenue     write: viewRevenue
--   expense       a receipt, bill or mileage trip (money).       read: viewRevenue     write: viewRevenue
--                 (contract and expense were already in 0001's rules; the app starts sending them now.)
--   visitWeather  the verified weather stamped on a visit (id = the visit's id, site_id = its property).
--                 Append-only like the visit: the first copy stays, it cannot be deleted.
--                 read: like visits (viewAllJobs, the person who wrote it, or a job at the property)
--                 write: logVisits. Subcontractors: neither.
--   setting       the business settings with no money in them (name, yard, route settings, timesheet week, quiet
--                 hours). read: every active member (not subcontractors)   write: manageSettings (0001's rule)
--   moneySetting  the business profile (payment terms, tax, pay links), labor and salt cost, price list, late fees.
--                 read: viewRevenue   write: manageSettings and viewRevenue
--   ownerData     client page links, the website tracker salt, message logs, requests, email blasts, deleted shifts,
--                 import history, automatic email choices, card payment settings (no keys) and the QuickBooks link
--                 (no tokens). read and write: the owner only.
-- Settings rows have fixed ids, one row per section; the app merges them so no phone's values are lost.
--
-- Storage: receipt photos go in the private documents bucket at "<business>/<expense>/receipt/<file>".
--   read and upload: viewRevenue (not subcontractors). Existing document kinds are unchanged.
--
-- Team page: members.last_seen_at, set by note_seen() each time a person's phone syncs; team_last_seen() lets the
-- owner (or manageTeam / viewTeam) see when each person's phone last reached the account.
-- =====================================================================================================

create or replace function public.ridgeline_schema_level() returns integer
language sql immutable set search_path = public as $$
  select 8;
$$;

-- -----------------------------------------------------------------------------------------------------
-- Write rules (0007's can_write_kind plus the new kinds)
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

-- -----------------------------------------------------------------------------------------------------
-- records trigger (0007's, with visitWeather append-only).
-- -----------------------------------------------------------------------------------------------------
create or replace function public.records_before_write() returns trigger
language plpgsql security definer set search_path = public as $$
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
-- Row level security on records: 0007's select policy plus moneySetting and visitWeather. ownerData falls to
-- "else false" for everyone but the owner. Insert and update policies are unchanged (they use can_write_kind).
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
        when kind in ('contract', 'invoice', 'expense', 'moneySetting') then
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


-- -----------------------------------------------------------------------------------------------------
-- Storage: receipts in the documents bucket ("<business>/<expense>/receipt/<file>"), revenue access only.
-- -----------------------------------------------------------------------------------------------------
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
        when 'receipt' then public.has_perm(b, 'viewRevenue')
        else false
      end))
    from (select public.uuid_or_null((storage.foldername(path))[1]) as b) x), false);
$$;

create or replace function public.can_upload_document(path text) returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce((
    select public.uuid_or_null((storage.foldername(path))[2]) is not null
           and array_length(storage.foldername(path), 1) = 3
           and case (storage.foldername(path))[3]
             when 'receipt' then public.has_perm(b, 'viewRevenue') and not public.is_sub(b)
             when 'contract' then public.has_perm(b, 'editClients')
                                  and (public.has_perm(b, 'viewRevenue') or public.has_perm(b, 'editQuotes'))
             when 'insuranceCertificate' then public.has_perm(b, 'editClients')
             when 'preseasonPhoto' then public.has_perm(b, 'editClients')
             when 'siteMap' then public.has_perm(b, 'editClients')
             else false
           end
    from (select public.uuid_or_null((storage.foldername(path))[1]) as b) x), false);
$$;

-- -----------------------------------------------------------------------------------------------------
-- Team page: when each person's phone last synced.
-- -----------------------------------------------------------------------------------------------------
alter table public.members add column if not exists last_seen_at timestamptz null;

-- The caller's phone just synced. Only ever touches the caller's own row.
create or replace function public.note_seen(p_business uuid) returns void
language sql volatile security definer set search_path = public as $$
  update public.members set last_seen_at = now()
  where business_id = p_business and user_id = auth.uid() and not disabled;
$$;

-- When each team member's phone last synced: the owner, or someone who manages or views the team (not subcontractors).
create or replace function public.team_last_seen(p_business uuid)
returns table (member_id uuid, last_seen_at timestamptz)
language sql stable security definer set search_path = public as $$
  select m.member_id, m.last_seen_at
  from public.members m
  where m.business_id = p_business and m.member_id is not null
    and (public.is_owner(p_business)
         or (not public.is_sub(p_business)
             and (public.has_perm(p_business, 'manageTeam') or public.has_perm(p_business, 'viewTeam'))))
  order by m.member_id;
$$;

-- -----------------------------------------------------------------------------------------------------
-- Privileges
-- -----------------------------------------------------------------------------------------------------
revoke execute on function public.can_write_kind(uuid, text), public.can_read_document(text), public.can_upload_document(text),
  public.note_seen(uuid), public.team_last_seen(uuid), public.ridgeline_schema_level()
  from public, anon;
grant execute on function public.can_write_kind(uuid, text), public.can_read_document(text), public.can_upload_document(text),
  public.note_seen(uuid), public.team_last_seen(uuid), public.ridgeline_schema_level()
  to authenticated, service_role;
revoke execute on function public.records_before_write() from public, anon, authenticated;
