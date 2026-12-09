-- Minimal stand-in for the parts of a Supabase database the migration relies on, so it can be tested on plain
-- PostgreSQL. NOT for use on Supabase itself (Supabase already has all of this).

do $$ begin
  if not exists (select 1 from pg_roles where rolname = 'anon')          then create role anon nologin; end if;
  if not exists (select 1 from pg_roles where rolname = 'authenticated') then create role authenticated nologin; end if;
  if not exists (select 1 from pg_roles where rolname = 'service_role')  then create role service_role nologin bypassrls; end if;
end $$;

create schema if not exists auth;
create table if not exists auth.users (
  id    uuid primary key default gen_random_uuid(),
  email text unique
);

-- The two GoTrue tables revoke_user_sessions (0009) clears. Supabase's have more columns; these are the ones it uses.
create table if not exists auth.sessions (
  id      uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users on delete cascade
);
create table if not exists auth.refresh_tokens (
  id         bigserial primary key,
  token      text,
  user_id    varchar(255),
  session_id uuid references auth.sessions on delete cascade
);

-- Same definition Supabase uses.
create or replace function auth.uid() returns uuid language sql stable as $$
  select coalesce(
    nullif(current_setting('request.jwt.claim.sub', true), ''),
    (nullif(current_setting('request.jwt.claims', true), '')::jsonb ->> 'sub')
  )::uuid
$$;

create schema if not exists storage;
create table if not exists storage.buckets (
  id     text primary key,
  name   text not null unique,
  public boolean default false,
  file_size_limit    bigint null,
  allowed_mime_types text[] null
);
create table if not exists storage.objects (
  id        uuid primary key default gen_random_uuid(),
  bucket_id text references storage.buckets (id),
  name      text not null,
  owner     uuid default auth.uid(),
  unique (bucket_id, name)
);
alter table storage.objects enable row level security;

create or replace function storage.foldername(name text) returns text[] language plpgsql immutable as $$
declare _parts text[];
begin
  select string_to_array(name, '/') into _parts;
  return _parts[1:array_length(_parts, 1) - 1];
end
$$;

grant usage on schema public, auth, storage to anon, authenticated, service_role;
grant execute on function auth.uid() to anon, authenticated, service_role;
grant select, insert, update, delete on storage.objects to anon, authenticated, service_role;
grant select on storage.buckets to anon, authenticated, service_role;

-- Supabase's default privileges: everything new in public is granted to these roles (RLS does the narrowing).
alter default privileges in schema public grant all on tables    to anon, authenticated, service_role;
alter default privileges in schema public grant all on sequences to anon, authenticated, service_role;
alter default privileges in schema public grant all on functions to anon, authenticated, service_role;
