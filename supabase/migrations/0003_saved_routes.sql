-- =====================================================================================================
-- Ridgeline Ops: saved routes for the team (supabase/CONTRACT.md, "Saved routes").
-- Run after 0001_team_sync.sql: paste this whole file into the Supabase SQL Editor and press Run. Safe to run again.
-- Until it has been run, the app skips route sync quietly and keeps saved routes on each phone.
--
-- One row per saved route ("Crew 1", "Commercial Snow Route"): the route as the app saves it in `data`, its assigned
-- crew (TeamMember ids) in `crew`, and the route's own updatedAt in `updated_at` for last-writer-wins.
--   read:   members of the same business who can plan routes (owner, editJobs) or see all jobs (viewAllJobs),
--           and every active member assigned to the route (their id is in `crew`). Deleted rows likewise.
--   write:  the owner and members with editJobs (whoever can edit routes in the app). Nobody else.
--   delete: nobody. A deleted route stays as a tombstone (deleted = true) so every phone learns it is gone.
-- A write with an older updated_at than the row already has is dropped (the newer route wins), the way records are.
-- =====================================================================================================

create table if not exists public.saved_routes (
  business_id       uuid not null references public.businesses on delete cascade,
  id                uuid not null,
  data              jsonb not null default '{}'::jsonb,
  deleted           boolean not null default false,
  crew              uuid[] not null default '{}',
  updated_at        timestamptz not null,
  updated_by        uuid default auth.uid(),
  server_updated_at timestamptz not null default now(),
  primary key (business_id, id),
  constraint saved_routes_data_check check (jsonb_typeof(data) = 'object'),
  constraint saved_routes_crew_check check (cardinality(crew) <= 50)
);

create or replace function public.saved_routes_before_write() returns trigger
language plpgsql set search_path = public as $$
begin
  if tg_op = 'UPDATE' then
    if new.business_id <> old.business_id or new.id <> old.id then
      raise exception 'A saved route cannot move to another business.' using errcode = '42501';
    end if;
    -- Last writer wins by the route's own updatedAt: an older copy never overwrites a newer one.
    if new.updated_at < old.updated_at then
      return null;
    end if;
  end if;
  new.updated_by := auth.uid();
  new.server_updated_at := now();
  return new;
end;
$$;

drop trigger if exists saved_routes_before_write on public.saved_routes;
create trigger saved_routes_before_write
  before insert or update on public.saved_routes
  for each row execute function public.saved_routes_before_write();

alter table public.saved_routes enable row level security;

drop policy if exists saved_routes_select on public.saved_routes;
create policy saved_routes_select on public.saved_routes for select to authenticated
  using (
    public.is_member(business_id)
    and (public.has_perm(business_id, 'editJobs')
         or public.has_perm(business_id, 'viewAllJobs')
         or public.my_member_id(business_id) = any (crew)));

drop policy if exists saved_routes_insert on public.saved_routes;
create policy saved_routes_insert on public.saved_routes for insert to authenticated
  with check (public.has_perm(business_id, 'editJobs'));

drop policy if exists saved_routes_update on public.saved_routes;
create policy saved_routes_update on public.saved_routes for update to authenticated
  using (public.has_perm(business_id, 'editJobs'))
  with check (public.has_perm(business_id, 'editJobs'));

-- No delete policy: deletes are tombstones (deleted = true), sent as updates.
drop policy if exists saved_routes_delete on public.saved_routes;

revoke all on public.saved_routes from anon, authenticated;
grant select, insert, update on public.saved_routes to authenticated;
grant all on public.saved_routes to service_role;
revoke execute on function public.saved_routes_before_write() from public, anon, authenticated;
