-- =====================================================================================================
-- Ridgeline Ops Pro, phase 2: crewmate clock-in.
-- A crew lead can clock in the crewmates riding in the truck. That shift row is written by the lead's login, so under
-- 0004 only the lead (or someone who may see or manage the team) could read or close it, and the crewmate's own phone
-- never saw that they were on the clock. The app now lists the crewmate and the lead in the row's `assignees` column;
-- this lets either of them read and update the shift. Nothing else changes.
-- Run after 0004: paste this whole file into the Supabase SQL Editor and press Run. Safe to run again.
-- Until it is run, everything works as before; a crewmate clocked in by a lead just does not see that shift on
-- their own phone (the lead and the owner do), and the lead clocks them out.
-- =====================================================================================================

create or replace function public.ridgeline_schema_level() returns integer
language sql immutable set search_path = public as $$
  select 5;
$$;

-- Row level security on records: the same policies as 0004, with the timeEntry rule widened to `assignees`.
-- USING checks the stored row, WITH CHECK the new row. timeEntry: own rows (or rows naming you) only, unless manageTeam.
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

drop policy if exists records_update on public.records;
create policy records_update on public.records for update to authenticated
  using (
    (public.can_write_record(business_id, kind, assignees, data)
       and (kind <> 'timeEntry' or updated_by = auth.uid() or public.has_perm(business_id, 'manageTeam')
            or public.my_member_id(business_id) = any (assignees)))
    or (kind = 'job'
        and public.has_perm(business_id, 'logVisits')
        and public.my_member_id(business_id) = any (assignees)))
  with check (
    public.can_write_record(business_id, kind, assignees, data)
    or (kind = 'job'
        and public.has_perm(business_id, 'logVisits')
        and public.my_member_id(business_id) = any (assignees)));
