-- =====================================================================================================
-- Ridgeline Ops: client tracker keys for the team (supabase/CONTRACT.md, "Client tracker keys").
-- Run after 0001_team_sync.sql: paste this whole file into the Supabase SQL Editor and press Run. Safe to run again.
--
-- The owner's phone gets a private key for the business from the Ridgeline Ops tracker server (ridgelineops.app).
-- It puts two kinds of rows here, so the rest of the team needs no setup:
--   slot 'owner'        the business key itself. Only the owner's login can read it (the owner's other phones and iPads).
--   slot <member id>    a crew key for that team member: it can only send truck positions and live arrival times.
--                       Only that member can read it, and only while active with the logVisits permission.
-- Only the owner writes or deletes rows. When an employee is switched off, removed or loses logVisits, the owner's phone
-- revokes the crew key on the tracker server and deletes the row; until then row security already hides it from them.
-- =====================================================================================================

create table if not exists public.portal_keys (
  business_id uuid not null references public.businesses on delete cascade,
  slot        text not null,
  company_id  text not null,
  key         text not null,
  updated_at  timestamptz not null default now(),
  primary key (business_id, slot),
  constraint portal_keys_slot_check check (slot = 'owner' or public.uuid_or_null(slot) is not null),
  constraint portal_keys_company_check check (company_id ~ '^[0-9a-f]{24}$'),
  constraint portal_keys_key_check check (key ~ '^[A-Za-z0-9_-]{43}$')
);

create or replace function public.portal_keys_before_write() returns trigger
language plpgsql set search_path = public as $$
begin
  new.slot := lower(new.slot);
  new.updated_at := now();
  return new;
end;
$$;

drop trigger if exists portal_keys_before_write on public.portal_keys;
create trigger portal_keys_before_write
  before insert or update on public.portal_keys
  for each row execute function public.portal_keys_before_write();

alter table public.portal_keys enable row level security;

drop policy if exists portal_keys_select on public.portal_keys;
create policy portal_keys_select on public.portal_keys for select to authenticated
  using (
    public.is_owner(business_id)
    or (slot <> 'owner'
        and public.uuid_or_null(slot) = public.my_member_id(business_id)
        and public.has_perm(business_id, 'logVisits')));

drop policy if exists portal_keys_insert on public.portal_keys;
create policy portal_keys_insert on public.portal_keys for insert to authenticated
  with check (public.is_owner(business_id));

drop policy if exists portal_keys_update on public.portal_keys;
create policy portal_keys_update on public.portal_keys for update to authenticated
  using (public.is_owner(business_id))
  with check (public.is_owner(business_id));

drop policy if exists portal_keys_delete on public.portal_keys;
create policy portal_keys_delete on public.portal_keys for delete to authenticated
  using (public.is_owner(business_id));

revoke all on public.portal_keys from anon, authenticated;
grant select, insert, update, delete on public.portal_keys to authenticated;
grant all on public.portal_keys to service_role;
revoke execute on function public.portal_keys_before_write() from public, anon, authenticated;
