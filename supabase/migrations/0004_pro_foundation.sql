-- =====================================================================================================
-- Ridgeline Ops Pro, phase 1: invoices, quotes, storms, route runs, the edit log and property pricing in team sync,
-- plus private file storage for photos and property documents.
-- Run after 0001, 0002 and 0003: paste this whole file into the Supabase SQL Editor and press Run. Safe to run again.
-- Until it has been run the app keeps these records on each phone and syncs everything else as before
-- (the app asks the server for ridgeline_schema_level() and waits for 4).
--
-- New record kinds in public.records (same table, same columns):
--   invoice      read: viewRevenue                              write: viewRevenue
--   quote        read: viewQuotes, editQuotes or viewRevenue    write: editQuotes
--   sitePrivate  a property's service prices and contract documents, split out of the crew-readable `site` row.
--                read: viewRevenue, viewQuotes or editQuotes    write: viewRevenue or editQuotes
--   storm        read: every active member                     write: editJobs
--   stormRun     read: every active member                     write: editJobs
--   routeRun     a route run with its stops and breadcrumb trail. `assignees` = the drivers.
--                read: viewAllJobs, a driver, or whoever wrote it
--                write: editJobs, or logVisits when the caller is one of the drivers
--   auditEntry   one line of the append-only edit log. data->>'entityKind' says what it is about, and decides access:
--                invoice -> viewRevenue; quote / sitePrivate -> quote or revenue access; customer / site -> viewClients
--                (write: editClients); storm -> every member (write: editJobs).
-- Crew members (logVisits, useTimeClock) therefore never receive prices: no invoices, quotes, property prices,
-- contracts, or edit-log lines about them.
--
-- Append-only: once stored, an auditEntry or a visit is never changed or marked deleted. A later write of the same
-- row is skipped (the first copy stays), so a phone that sends it again does no harm.
--
-- Storage (private buckets, one folder per business: "<business id>/..."):
--   photos     "<business>/<site>/<sha256>.jpg"; read: every active member; upload: logVisits. At most 10 MB, images only.
--   documents  "<business>/<site>/<kind>/<sha256>.<ext>", kind = contract | insuranceCertificate | preseasonPhoto | siteMap.
--              read: contract -> viewRevenue, viewQuotes or editQuotes; insuranceCertificate -> viewClients or editClients
--              or viewRevenue; preseasonPhoto and siteMap -> every active member.
--              upload: editClients (a contract also needs viewRevenue or editQuotes). At most 25 MB, PDF or images.
-- Files are never overwritten or deleted by the app (no update or delete policies); the `team` function's delete_me
-- removes a business's files when the owner deletes the account.
-- =====================================================================================================

-- -----------------------------------------------------------------------------------------------------
-- Which migrations this database has. The app reads it to know when it may sync the new kinds and upload files.
-- -----------------------------------------------------------------------------------------------------
create or replace function public.ridgeline_schema_level() returns integer
language sql immutable set search_path = public as $$
  select 4;
$$;

-- -----------------------------------------------------------------------------------------------------
-- Write and read rules for the kinds (0001's can_write_kind, extended).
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
      else false                                     -- auditEntry: see can_write_record
    end, false));
$$;

-- Who may write an edit-log line about a record of kind `entity`.
create or replace function public.can_write_audit(b uuid, entity text) returns boolean
language sql stable security definer set search_path = public as $$
  select public.is_member(b) and (
    public.is_owner(b) or coalesce(case
      when entity = 'invoice'                then public.has_perm(b, 'viewRevenue')
      when entity = 'quote'                  then public.has_perm(b, 'editQuotes') or public.has_perm(b, 'viewRevenue')
      when entity in ('customer', 'site')    then public.has_perm(b, 'editClients')
      when entity = 'sitePrivate'            then public.has_perm(b, 'viewRevenue') or public.has_perm(b, 'editQuotes')
      when entity = 'storm'                  then public.has_perm(b, 'editJobs')
      else false
    end, false));
$$;

-- Who may read an edit-log line about a record of kind `entity`.
create or replace function public.can_read_audit(b uuid, entity text) returns boolean
language sql stable security definer set search_path = public as $$
  select public.is_member(b) and (
    public.is_owner(b) or coalesce(case
      when entity = 'invoice'                then public.has_perm(b, 'viewRevenue')
      when entity in ('quote', 'sitePrivate') then public.has_perm(b, 'viewQuotes') or public.has_perm(b, 'editQuotes')
                                                  or public.has_perm(b, 'viewRevenue')
      when entity in ('customer', 'site')    then public.has_perm(b, 'viewClients') or public.has_perm(b, 'editClients')
      when entity = 'storm'                  then true
      else false
    end, false));
$$;

-- The full write rule for one row: the kind's permission, plus the two rules that look at the row itself.
create or replace function public.can_write_record(b uuid, k text, a uuid[], d jsonb) returns boolean
language sql stable security definer set search_path = public as $$
  select case
    when k = 'auditEntry' then public.can_write_audit(b, d ->> 'entityKind')
    when k = 'routeRun'   then public.can_write_kind(b, k)
                               or (public.is_member(b) and public.has_perm(b, 'logVisits') and public.my_member_id(b) = any (a))
    else public.can_write_kind(b, k)
  end;
$$;

-- -----------------------------------------------------------------------------------------------------
-- records trigger (0001's, plus: auditEntry and visit rows are never changed once stored).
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

-- Edit-log lookups by record.
create index if not exists records_audit_entity_idx on public.records (business_id, (data ->> 'entityID')) where kind = 'auditEntry';

-- -----------------------------------------------------------------------------------------------------
-- Row level security on records (replaces 0001's three policies).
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
        when kind in ('member', 'setting', 'storm', 'stormRun') then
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

-- logVisits may only "insert" a job that already exists and is assigned to the caller (the upsert of a status change);
-- it can never create a new job.
drop policy if exists records_insert on public.records;
create policy records_insert on public.records for insert to authenticated
  with check (
    public.can_write_record(business_id, kind, assignees, data)
    or (kind = 'job'
        and public.has_perm(business_id, 'logVisits')
        and public.my_member_id(business_id) = any (assignees)
        and public.job_assigned_to_me(business_id, id)));

-- USING checks the stored row, WITH CHECK the new row. timeEntry: own rows only, unless manageTeam.
drop policy if exists records_update on public.records;
create policy records_update on public.records for update to authenticated
  using (
    (public.can_write_record(business_id, kind, assignees, data)
       and (kind <> 'timeEntry' or updated_by = auth.uid() or public.has_perm(business_id, 'manageTeam')))
    or (kind = 'job'
        and public.has_perm(business_id, 'logVisits')
        and public.my_member_id(business_id) = any (assignees)))
  with check (
    public.can_write_record(business_id, kind, assignees, data)
    or (kind = 'job'
        and public.has_perm(business_id, 'logVisits')
        and public.my_member_id(business_id) = any (assignees)));

-- -----------------------------------------------------------------------------------------------------
-- Storage: the photos bucket (from 0001) gets a size and type limit; a new private documents bucket.
-- -----------------------------------------------------------------------------------------------------
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('photos', 'photos', false, 10485760, array['image/jpeg', 'image/png', 'image/heic']),
       ('documents', 'documents', false, 26214400, array['application/pdf', 'image/jpeg', 'image/png', 'image/heic', 'application/octet-stream'])
on conflict (id) do update set
  public = false,
  file_size_limit = excluded.file_size_limit,
  allowed_mime_types = excluded.allowed_mime_types;

-- Who may read a property document at this path ("<business>/<site>/<kind>/<file>").
create or replace function public.can_read_document(path text) returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce((
    select public.is_member(b) and (
      public.is_owner(b) or case (storage.foldername(path))[3]
        when 'contract' then public.has_perm(b, 'viewRevenue') or public.has_perm(b, 'viewQuotes') or public.has_perm(b, 'editQuotes')
        when 'insuranceCertificate' then public.has_perm(b, 'viewClients') or public.has_perm(b, 'editClients')
                                         or public.has_perm(b, 'viewRevenue')
        when 'preseasonPhoto' then true
        when 'siteMap' then true
        else false
      end)
    from (select public.uuid_or_null((storage.foldername(path))[1]) as b) x), false);
$$;

-- Who may upload a property document at this path.
create or replace function public.can_upload_document(path text) returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce((
    select public.has_perm(b, 'editClients')
           and public.uuid_or_null((storage.foldername(path))[2]) is not null
           and (storage.foldername(path))[3] in ('contract', 'insuranceCertificate', 'preseasonPhoto', 'siteMap')
           and array_length(storage.foldername(path), 1) = 3
           and ((storage.foldername(path))[3] <> 'contract'
                or public.has_perm(b, 'viewRevenue') or public.has_perm(b, 'editQuotes'))
    from (select public.uuid_or_null((storage.foldername(path))[1]) as b) x), false);
$$;

drop policy if exists "ridgeline documents read" on storage.objects;
create policy "ridgeline documents read" on storage.objects for select to authenticated
  using (bucket_id = 'documents' and public.can_read_document(name));

drop policy if exists "ridgeline documents upload" on storage.objects;
create policy "ridgeline documents upload" on storage.objects for insert to authenticated
  with check (bucket_id = 'documents' and public.can_upload_document(name));

-- -----------------------------------------------------------------------------------------------------
-- Privileges
-- -----------------------------------------------------------------------------------------------------
revoke execute on function public.can_write_audit(uuid, text), public.can_read_audit(uuid, text),
  public.can_write_record(uuid, text, uuid[], jsonb), public.can_read_document(text), public.can_upload_document(text),
  public.ridgeline_schema_level()
  from public, anon;
grant execute on function public.can_write_audit(uuid, text), public.can_read_audit(uuid, text),
  public.can_write_record(uuid, text, uuid[], jsonb), public.can_read_document(text), public.can_upload_document(text),
  public.ridgeline_schema_level()
  to authenticated, service_role;
revoke execute on function public.records_before_write() from public, anon, authenticated;
