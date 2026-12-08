-- Row level security tests for the migrations (0001 team sync, 0002 tracker keys, 0003 saved routes, 0004 Pro foundation,
-- 0007 subcontractors and timesheet approval, 0008 account sync).
-- Run with tests/run.sh (loads tests/supabase_stub.sql and the migration into a scratch database first).
-- Every check prints one line starting with PASS or FAIL; a summary is printed at the end.
\set ON_ERROR_STOP 1
\pset tuples_only on
\pset format unaligned
set client_min_messages = warning;

-- ---------------------------------------------------------------------------------------------------
-- Test helpers (schema t, created as superuser)
-- ---------------------------------------------------------------------------------------------------
create schema t;
grant usage on schema t to public;
create table t.results (n serial primary key, name text not null, ok boolean not null);

create function t.ok(name text, cond boolean) returns text
language plpgsql security definer as $$
begin
  insert into t.results (name, ok) values (name, coalesce(cond, false));
  return case when coalesce(cond, false) then 'PASS  ' else 'FAIL  ' end || name;
end $$;

-- Sign in as a user: role authenticated + JWT sub, the way PostgREST does it. Leave with "reset role".
create function t.login(uid uuid) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claim.sub', coalesce(uid::text, ''), false);
  perform set_config('role', 'authenticated', false);
end $$;

-- Must raise an error. Any effect of the statement is rolled back.
create function t.fails(name text, stmt text) returns text language plpgsql as $$
declare msg text;
begin
  begin
    execute stmt;
    raise exception using errcode = 'RLT01', message = 'no error';
  exception
    when sqlstate 'RLT01' then return t.ok(name || '  (expected an error, got none)', false);
    when others then msg := sqlerrm;
  end;
  return t.ok(name || '  [refused: ' || msg || ']', true);
end $$;

-- Must succeed (effects are kept).
create function t.succeeds(name text, stmt text) returns text language plpgsql as $$
begin
  execute stmt;
  return t.ok(name, true);
exception when others then
  return t.ok(name || '  (error: ' || sqlerrm || ')', false);
end $$;

-- The same statement PostgREST runs for: POST /rest/v1/records, Prefer: resolution=merge-duplicates,return=representation
create function t.push(b uuid, k text, rid uuid, d jsonb, del boolean default false, a uuid[] default '{}',
                       site uuid default null, cust uuid default null) returns public.records
language plpgsql as $$
declare rec public.records;
begin
  insert into public.records as r (business_id, kind, id, data, deleted, assignees, site_id, customer_id)
  values (b, k, rid, d, del, a, site, cust)
  on conflict (business_id, kind, id) do update set
    business_id = excluded.business_id, kind = excluded.kind, id = excluded.id, data = excluded.data,
    deleted = excluded.deleted, assignees = excluded.assignees, site_id = excluded.site_id,
    customer_id = excluded.customer_id
  returning r.* into rec;
  return rec;
end $$;

grant execute on all functions in schema t to public;

-- ---------------------------------------------------------------------------------------------------
-- Fixtures
-- ---------------------------------------------------------------------------------------------------
\set ownerA   'a0000000-0000-0000-0000-000000000001'
\set mgrA     'a0000000-0000-0000-0000-000000000002'
\set crewA    'a0000000-0000-0000-0000-000000000003'
\set crew2A   'a0000000-0000-0000-0000-000000000004'
\set disA     'a0000000-0000-0000-0000-000000000005'
\set viewA    'a0000000-0000-0000-0000-000000000006'
\set ownerB   'b0000000-0000-0000-0000-000000000001'
\set crewB    'b0000000-0000-0000-0000-000000000002'
\set loner    'e0000000-0000-0000-0000-000000000001'
\set M1 'c0000000-0000-0000-0000-000000000001'
\set M2 'c0000000-0000-0000-0000-000000000002'
\set M3 'c0000000-0000-0000-0000-000000000003'
\set M4 'c0000000-0000-0000-0000-000000000004'
\set M5 'c0000000-0000-0000-0000-000000000005'
\set MG 'c0000000-0000-0000-0000-000000000006'
\set C1 '10000000-0000-0000-0000-000000000001'
\set C2 '10000000-0000-0000-0000-000000000002'
\set S1 '20000000-0000-0000-0000-000000000001'
\set S2 '20000000-0000-0000-0000-000000000002'
\set J1 '30000000-0000-0000-0000-000000000001'
\set J2 '30000000-0000-0000-0000-000000000002'
\set J3 '30000000-0000-0000-0000-000000000003'
\set V1 '40000000-0000-0000-0000-000000000001'
\set V2 '40000000-0000-0000-0000-000000000002'
\set V3 '40000000-0000-0000-0000-000000000003'
\set I1 '50000000-0000-0000-0000-000000000001'
\set P1 '60000000-0000-0000-0000-000000000001'
\set MB1 '70000000-0000-0000-0000-000000000001'
\set ST1 '80000000-0000-0000-0000-000000000001'
\set T1 '90000000-0000-0000-0000-000000000001'
\set T2 '90000000-0000-0000-0000-000000000002'
\set CB1 'f0000000-0000-0000-0000-000000000001'

insert into auth.users (id, email) values
  (:'ownerA', 'owner@a.test'), (:'mgrA', 'mgr@crew.ridgelineops.app'), (:'crewA', 'crew@crew.ridgelineops.app'),
  (:'crew2A', 'crew2@crew.ridgelineops.app'), (:'disA', 'gone@crew.ridgelineops.app'),
  (:'viewA', 'viewer@crew.ridgelineops.app'), (:'ownerB', 'owner@b.test'), (:'crewB', 'bcrew@crew.ridgelineops.app'),
  (:'loner', 'loner@x.test');

\echo '--- RPCs and access for anonymous callers'
reset role; select t.login(null); set role anon;
select t.fails('anon cannot call create_business', $$select public.create_business('Nope')$$);
select t.fails('anon cannot read records', $$select count(*) from public.records$$);

\echo '--- create_business / my_membership'
reset role; select t.login(:'ownerA');
select public.create_business('  Ridgeline A  ') as ba \gset
reset role; select t.login(:'ownerB');
select public.create_business('Other Co') as bb \gset

reset role; select t.login(:'ownerA');
select t.ok('create_business trims the name and makes the caller owner',
  (select count(*) = 1 from public.businesses where id = :'ba' and name = 'Ridgeline A' and owner_id = :'ownerA'));
select t.fails('create_business twice fails', $$select public.create_business('Second')$$);
select t.fails('create_business with a blank name fails', $$select public.create_business('   ')$$);
select t.ok('my_membership (owner) returns exactly the owner row',
  (select count(*) = 1 and bool_and(business_id = :'ba' and business_name = 'Ridgeline A' and role = 'owner'
          and member_id is null and permissions = '{}' and not disabled)
   from public.my_membership()));

-- The Edge Function (service role) adds the employees:
reset role;
insert into public.members (business_id, user_id, member_id, role, permissions, username, disabled) values
  (:'ba', :'mgrA',   :'MG', 'manager',    '{manageTeam,viewAllJobs,editJobs,viewTeam,viewClients}', 'mgr', false),
  (:'ba', :'crewA',  :'M1', 'crewMember', '{logVisits,useTimeClock}', 'crew', false),
  (:'ba', :'crew2A', :'M2', 'crewMember', '{logVisits,useTimeClock}', 'crew2', false),
  (:'ba', :'disA',   :'M3', 'office',     '{viewAllJobs,viewClients,viewRevenue,logVisits,editClients}', 'gone', true),
  (:'ba', :'viewA',  :'M4', 'office',     '{viewClients}', 'viewer', false),
  (:'bb', :'crewB',  :'M5', 'crewMember', '{logVisits}', 'bcrew', false);

select t.login(:'crewA');
select t.ok('my_membership (crew) returns business, role, member_id, permissions',
  (select count(*) = 1 and bool_and(business_id = :'ba' and business_name = 'Ridgeline A' and role = 'crewMember'
          and member_id = :'M1' and permissions = '{logVisits,useTimeClock}' and not disabled)
   from public.my_membership()));
select t.fails('create_business fails for someone who already belongs to a business', $$select public.create_business('Mine')$$);
reset role; select t.login(:'disA');
select t.ok('my_membership (disabled) still returns the row with disabled = true',
  (select count(*) = 1 and bool_and(disabled) from public.my_membership()));
reset role; select t.login(:'loner');
select t.ok('my_membership (no business) returns no rows', (select count(*) = 0 from public.my_membership()));

\echo '--- owner writes everything'
reset role; select t.login(:'ownerA');
select t.succeeds('owner pushes customers, sites, jobs, visits, invoice, memberPay, member, setting', format($f$
  select t.push(%1$L, 'customer', %2$L, '{"name":"Alice"}');
  select t.push(%1$L, 'customer', %3$L, '{"name":"Bob"}');
  select t.push(%1$L, 'site', %4$L, '{"address":"1 Main"}', false, '{}', null, %2$L);
  select t.push(%1$L, 'site', %5$L, '{"address":"2 Oak"}', false, '{}', null, %3$L);
  select t.push(%1$L, 'job', %6$L, '{"status":"scheduled"}', false, array[%8$L]::uuid[], %4$L, %2$L);
  select t.push(%1$L, 'job', %7$L, '{"status":"scheduled"}', false, array[%9$L]::uuid[], %5$L, %3$L);
  select t.push(%1$L, 'visit', %10$L, '{"note":"v1"}', false, '{}', %4$L, %2$L);
  select t.push(%1$L, 'visit', %11$L, '{"note":"v2"}', false, '{}', %5$L, %3$L);
  select t.push(%1$L, 'invoice', %12$L, '{"total":100}');
  select t.push(%1$L, 'memberPay', %13$L, '{"rate":25}');
  select t.push(%1$L, 'member', %14$L, '{"name":"Crew"}');
  select t.push(%1$L, 'setting', %15$L, '{"k":"v"}');
$f$, :'ba', :'C1', :'C2', :'S1', :'S2', :'J1', :'J2', :'M1', :'M2', :'V1', :'V2', :'I1', :'P1', :'MB1', :'ST1'));
reset role; select t.login(:'crew2A');
select t.succeeds('crew2 clocks in (own timeEntry)', format($$select t.push(%L, 'timeEntry', %L, '{"in":"07:00"}')$$, :'ba', :'T1'));

reset role; select t.login(:'ownerA');
select t.ok('owner sees every record (13)', (select count(*) = 13 from public.records where business_id = :'ba'));
select t.ok('owner sees all members of A, disabled included (6)', (select count(*) = 6 from public.members where business_id = :'ba'));
update public.businesses set name = 'Ridgeline Ops' where id = :'ba';
select t.ok('rename stuck', (select name = 'Ridgeline Ops' from public.businesses where id = :'ba'));
select t.fails('owner cannot hand the business to someone else',
  format($$update public.businesses set owner_id = %L where id = %L$$, :'loner', :'ba'));

\echo '--- crew member reads'
reset role; select t.login(:'crewA');
select t.ok('crew sees only the assigned job (J1)',
  (select array_agg(id) = array[:'J1']::uuid[] from public.records where kind = 'job'));
select t.ok('crew sees only the customer of that job (C1)',
  (select array_agg(id) = array[:'C1']::uuid[] from public.records where kind = 'customer'));
select t.ok('crew sees only the site of that job (S1)',
  (select array_agg(id) = array[:'S1']::uuid[] from public.records where kind = 'site'));
select t.ok('crew sees visits on that job''s site only (V1)',
  (select array_agg(id) = array[:'V1']::uuid[] from public.records where kind = 'visit'));
select t.ok('crew sees no invoices', (select count(*) = 0 from public.records where kind = 'invoice'));
select t.ok('crew sees no memberPay', (select count(*) = 0 from public.records where kind = 'memberPay'));
select t.ok('crew does not see other people''s time entries', (select count(*) = 0 from public.records where kind = 'timeEntry'));
select t.ok('crew sees member and setting rows', (select count(*) = 2 from public.records where kind in ('member', 'setting')));
select t.ok('crew sees the members of their own business (6)', (select count(*) = 6 from public.members));
select t.ok('crew sees their own business row only', (select array_agg(id) = array[:'ba']::uuid[] from public.businesses));
select t.ok('helper can_read_job: J1 yes, J2 no', public.can_read_job(:'ba', :'J1') and not public.can_read_job(:'ba', :'J2'));

\echo '--- crew member writes'
select t.succeeds('crew logs a visit', format($$select t.push(%L, 'visit', %L, '{"note":"done"}', false, '{}', %L, %L)$$, :'ba', :'V3', :'S1', :'C1'));
select seq as j1_seq_before from public.records where business_id = :'ba' and kind = 'job' and id = :'J1' \gset
select t.succeeds('crew changes status of the assigned job', format($$select t.push(%L, 'job', %L, '{"status":"done"}', false, array[%L]::uuid[], %L, %L)$$, :'ba', :'J1', :'M1', :'S1', :'C1'));
select t.ok('status change stored, updated_by = crew',
  (select data->>'status' = 'done' and updated_by = :'crewA' from public.records where business_id = :'ba' and kind = 'job' and id = :'J1'));
select t.ok('seq increases on update',
  (select seq > :j1_seq_before from public.records where business_id = :'ba' and kind = 'job' and id = :'J1'));
select t.succeeds('crew changes status with a plain UPDATE (PATCH) too',
  format($$update public.records set data = '{"status":"en route"}' where business_id = %L and kind = 'job' and id = %L$$, :'ba', :'J1'));
select t.fails('crew cannot change a job not assigned to them',
  format($$select t.push(%L, 'job', %L, '{"status":"done"}', false, array[%L]::uuid[], %L, %L)$$, :'ba', :'J2', :'M2', :'S2', :'C2'));
select t.fails('crew cannot take over a job by adding themselves',
  format($$select t.push(%L, 'job', %L, '{"status":"done"}', false, array[%L, %L]::uuid[], %L, %L)$$, :'ba', :'J2', :'M2', :'M1', :'S2', :'C2'));
select t.fails('crew cannot create a job (even assigned to themselves)',
  format($$select t.push(%L, 'job', %L, '{"status":"new"}', false, array[%L]::uuid[])$$, :'ba', :'J3', :'M1'));
select t.fails('crew cannot reassign their job',
  format($$select t.push(%L, 'job', %L, '{"status":"done"}', false, array[%L]::uuid[], %L, %L)$$, :'ba', :'J1', :'M2', :'S1', :'C1'));
select t.fails('crew cannot delete their job (deleted = true)',
  format($$select t.push(%L, 'job', %L, '{"status":"done"}', true, array[%L]::uuid[], %L, %L)$$, :'ba', :'J1', :'M1', :'S1', :'C1'));
select t.fails('crew cannot create a customer',
  format($$select t.push(%L, 'customer', gen_random_uuid(), '{"name":"Eve"}')$$, :'ba'));
select t.fails('crew cannot edit the linked customer',
  format($$select t.push(%L, 'customer', %L, '{"name":"Hacked"}')$$, :'ba', :'C1'));
select t.fails('crew cannot write memberPay', format($$select t.push(%L, 'memberPay', gen_random_uuid(), '{"rate":99}')$$, :'ba'));
select t.fails('crew cannot write settings', format($$select t.push(%L, 'setting', %L, '{"k":"x"}')$$, :'ba', :'ST1'));
select t.fails('crew cannot hard-delete', format($$delete from public.records where business_id = %L$$, :'ba'));
select t.fails('crew cannot add a members row', format($$insert into public.members (business_id, user_id, role) values (%L, %L, 'manager')$$, :'ba', :'loner'));
select t.fails('crew cannot change their own permissions', format($$update public.members set permissions = '{viewRevenue}' where user_id = %L$$, :'crewA'));
select t.ok('...and their permissions are unchanged', (select permissions = '{logVisits,useTimeClock}' from public.members where user_id = :'crewA'));
select t.succeeds('crew clocks in', format($$select t.push(%L, 'timeEntry', %L, '{"in":"07:05"}')$$, :'ba', :'T2'));
select t.fails('crew cannot edit someone else''s time entry', format($$select t.push(%L, 'timeEntry', %L, '{"in":"03:00"}')$$, :'ba', :'T1'));
select t.ok('crew sees own time entry only', (select array_agg(id) = array[:'T2']::uuid[] from public.records where kind = 'timeEntry'));

\echo '--- server-side columns cannot be spoofed'
insert into public.records (business_id, kind, id, data, updated_by, updated_at, seq)
values (:'ba', 'visit', gen_random_uuid(), '{"note":"spoof"}', :'ownerA', '2000-01-01', 1);
select t.ok('updated_by, updated_at and seq are forced by the server',
  (select updated_by = :'crewA' and updated_at > now() - interval '1 minute' and seq > 1
   from public.records where data->>'note' = 'spoof'));
update public.records set updated_by = :'ownerA', seq = 2 where business_id = :'ba' and kind = 'visit' and id = :'V3';
select t.ok('an UPDATE that sets updated_by / seq is overwritten by the server',
  (select updated_by = :'crewA' and seq > 2 from public.records where business_id = :'ba' and kind = 'visit' and id = :'V3'));

\echo '--- manager (manageTeam, viewAllJobs, editJobs, viewTeam, viewClients)'
reset role; select t.login(:'mgrA');
select t.ok('manager sees all jobs, customers, sites, visits', (select count(*) = 2 from public.records where kind = 'job')
  and (select count(*) = 2 from public.records where kind = 'customer') and (select count(*) = 4 from public.records where kind = 'visit'));
select t.ok('manager sees all time entries (viewTeam)', (select count(*) = 2 from public.records where kind = 'timeEntry'));
select t.ok('manager sees memberPay (manageTeam) but no invoice',
  (select count(*) = 1 from public.records where kind = 'memberPay') and (select count(*) = 0 from public.records where kind = 'invoice'));
select t.succeeds('manager edits a crew time entry', format($$select t.push(%L, 'timeEntry', %L, '{"in":"07:00","fixed":true}')$$, :'ba', :'T1'));
select t.succeeds('manager reassigns J1 away from crew', format($$select t.push(%L, 'job', %L, '{"status":"scheduled"}', false, array[%L]::uuid[], %L, %L)$$, :'ba', :'J1', :'M2', :'S1', :'C1'));
select t.fails('manager cannot write invoices', format($$select t.push(%L, 'invoice', %L, '{"total":1}')$$, :'ba', :'I1'));
reset role; select t.login(:'crewA');
select t.ok('after reassignment crew no longer sees J1, C1 or S1',
  (select count(*) = 0 from public.records where kind in ('job', 'customer', 'site')));
select t.ok('crew still sees the visit they logged (updated_by = caller)',
  (select count(*) = 1 from public.records where kind = 'visit' and id = :'V3'));
reset role; select t.login(:'crew2A');
select t.ok('crew2 now sees J1 and J2 and both sites', (select count(*) = 2 from public.records where kind = 'job')
  and (select count(*) = 2 from public.records where kind = 'site'));

\echo '--- viewer with viewClients only'
reset role; select t.login(:'viewA');
select t.ok('viewClients sees all customers and sites but no jobs',
  (select count(*) = 2 from public.records where kind = 'customer') and (select count(*) = 2 from public.records where kind = 'site')
  and (select count(*) = 0 from public.records where kind = 'job'));

\echo '--- disabled member'
reset role; select t.login(:'disA');
select t.ok('disabled member sees no records', (select count(*) = 0 from public.records));
select t.ok('disabled member sees no members', (select count(*) = 0 from public.members));
select t.ok('disabled member sees no business', (select count(*) = 0 from public.businesses));
select t.fails('disabled member cannot write', format($$select t.push(%L, 'customer', gen_random_uuid(), '{"name":"x"}')$$, :'ba'));

\echo '--- business isolation'
reset role; select t.login(:'ownerB');
select t.succeeds('owner B writes in B', format($$select t.push(%L, 'customer', %L, '{"name":"B cust"}')$$, :'bb', :'CB1'));
select t.ok('owner B sees nothing of A', (select count(*) = 0 from public.records where business_id = :'ba')
  and (select count(*) = 0 from public.members where business_id = :'ba') and (select count(*) = 0 from public.businesses where id = :'ba'));
select t.fails('owner B cannot write into A', format($$select t.push(%L, 'customer', gen_random_uuid(), '{"name":"x"}')$$, :'ba'));
select t.fails('owner B cannot overwrite an A record', format($$select t.push(%L, 'customer', %L, '{"name":"x"}')$$, :'ba', :'C1'));
reset role; select t.login(:'ownerA');
select t.ok('owner A sees nothing of B', (select count(*) = 0 from public.records where business_id = :'bb')
  and (select count(*) = 0 from public.members where business_id = :'bb'));
select t.fails('owner A cannot write into B', format($$select t.push(%L, 'customer', gen_random_uuid(), '{"name":"x"}')$$, :'bb'));
select t.fails('a record cannot be moved to another business',
  format($$update public.records set business_id = %L where business_id = %L and kind = 'customer' and id = %L$$, :'bb', :'ba', :'C1'));
reset role; select t.login(:'crewA');
select t.fails('crew A cannot write into B', format($$select t.push(%L, 'visit', gen_random_uuid(), '{}')$$, :'bb'));

\echo '--- storage bucket photos'
reset role; select t.login(:'crewA');
select t.succeeds('crew (logVisits) uploads under their business folder',
  format($$insert into storage.objects (bucket_id, name) values ('photos', %L)$$, :'ba' || '/visits/p1.jpg'));
select t.fails('crew cannot upload into another business folder',
  format($$insert into storage.objects (bucket_id, name) values ('photos', %L)$$, :'bb' || '/x.jpg'));
select t.fails('a path that is not a business id is refused (not an error in the policy)',
  $$insert into storage.objects (bucket_id, name) values ('photos', 'not-a-uuid/x.jpg')$$);
reset role; select t.login(:'viewA');
select t.fails('member without logVisits cannot upload',
  format($$insert into storage.objects (bucket_id, name) values ('photos', %L)$$, :'ba' || '/v.jpg'));
select t.ok('any active member reads the business photos', (select count(*) = 1 from storage.objects where bucket_id = 'photos'));
reset role; select t.login(:'ownerB');
select t.ok('another business cannot read them', (select count(*) = 0 from storage.objects where bucket_id = 'photos'));
reset role; select t.login(:'disA');
select t.ok('a disabled member cannot read them', (select count(*) = 0 from storage.objects where bucket_id = 'photos'));

\echo '--- client tracker keys (0002_portal_keys.sql)'
\set KEYO 'oooooooooooooooooooooooooooooooooooooooooo_'
\set KEY1 '1111111111111111111111111111111111111111111'
\set KEY3 '3333333333333333333333333333333333333333333'
\set KEY4 '4444444444444444444444444444444444444444444'
\set CO   '0123456789abcdef01234567'
reset role;
-- Rows changed by an update or delete, run as the signed-in caller (row security applies).
create function t.affected(stmt text) returns bigint language plpgsql as $$
declare n bigint;
begin
  execute stmt;
  get diagnostics n = row_count;
  return n;
end $$;
grant execute on function t.affected(text) to public;
select t.login(:'ownerA');
select t.succeeds('owner stores the business key and crew keys', format($f$
  insert into public.portal_keys (business_id, slot, company_id, key) values
    (%1$L, 'owner', %2$L, %3$L), (%1$L, upper(%4$L), %2$L, %5$L), (%1$L, %6$L, %2$L, %7$L), (%1$L, %8$L, %2$L, %9$L)
$f$, :'ba', :'CO', :'KEYO', :'M1', :'KEY1', :'M3', :'KEY3', :'M4', :'KEY4'));
select t.ok('slots are kept lowercase', (select count(*) = 1 from public.portal_keys where slot = lower(:'M1')));
select t.ok('owner reads every key of the business (4)', (select count(*) = 4 from public.portal_keys where business_id = :'ba'));
select t.succeeds('owner replaces a crew key (upsert)', format($f$
  insert into public.portal_keys (business_id, slot, company_id, key) values (%1$L, %2$L, %3$L, %4$L)
  on conflict (business_id, slot) do update set company_id = excluded.company_id, key = excluded.key
$f$, :'ba', :'M1', :'CO', :'KEY1'));
select t.fails('a slot that is neither owner nor a member id is refused',
  format($$insert into public.portal_keys (business_id, slot, company_id, key) values (%L, 'boss', %L, %L)$$, :'ba', :'CO', :'KEYO'));
select t.fails('a key of the wrong shape is refused',
  format($$insert into public.portal_keys (business_id, slot, company_id, key) values (%L, %L, %L, 'short')$$, :'ba', :'M2', :'CO'));
reset role; select t.login(:'crewA');
select t.ok('crew (logVisits) reads only their own crew key',
  (select count(*) = 1 and bool_and(slot = lower(:'M1') and key = :'KEY1') from public.portal_keys));
select t.ok('crew never reads the business key', (select count(*) = 0 from public.portal_keys where slot = 'owner'));
select t.fails('crew cannot write keys',
  format($$insert into public.portal_keys (business_id, slot, company_id, key) values (%L, %L, %L, %L)$$, :'ba', :'M2', :'CO', :'KEY1'));
select t.ok('crew cannot change their key (no row updated)',
  t.affected(format($$update public.portal_keys set key = %L where slot = lower(%L)$$, :'KEYO', :'M1')) = 0);
select t.ok('crew cannot delete keys (no row deleted)',
  t.affected('delete from public.portal_keys') = 0);
reset role; select t.login(:'crew2A');
select t.ok('another crew member does not read someone else''s key', (select count(*) = 0 from public.portal_keys));
reset role; select t.login(:'viewA');
select t.ok('a member without logVisits does not read their key', (select count(*) = 0 from public.portal_keys));
reset role; select t.login(:'disA');
select t.ok('a disabled member does not read their key', (select count(*) = 0 from public.portal_keys));
reset role; select t.login(:'mgrA');
select t.ok('a manager does not read the business key or others'' keys', (select count(*) = 0 from public.portal_keys));
select t.fails('a manager cannot write keys',
  format($$insert into public.portal_keys (business_id, slot, company_id, key) values (%L, %L, %L, %L)$$, :'ba', :'MG', :'CO', :'KEY1'));
reset role; select t.login(:'ownerB');
select t.ok('another business reads none of them', (select count(*) = 0 from public.portal_keys));
select t.fails('another business cannot write into A',
  format($$insert into public.portal_keys (business_id, slot, company_id, key) values (%L, 'owner', %L, %L)$$, :'ba', :'CO', :'KEYO'));
reset role; select t.login(null); set role anon;
select t.fails('anon cannot read keys', $$select count(*) from public.portal_keys$$);
reset role; select t.login(:'ownerA');
select t.ok('owner deletes a revoked crew key',
  t.affected(format($$delete from public.portal_keys where business_id = %L and slot = lower(%L)$$, :'ba', :'M3')) = 1);

\echo '--- saved routes (0003_saved_routes.sql)'
\set R1 'd0000000-0000-0000-0000-000000000001'
\set R2 'd0000000-0000-0000-0000-000000000002'
\set R3 'd0000000-0000-0000-0000-000000000003'
reset role;
-- The statement PostgREST runs for POST /rest/v1/saved_routes?on_conflict=business_id,id (merge-duplicates).
create function t.push_route(b uuid, rid uuid, d jsonb, at timestamptz, crew uuid[] default '{}', del boolean default false)
returns void language plpgsql as $$
begin
  insert into public.saved_routes as r (business_id, id, data, deleted, crew, updated_at)
  values (b, rid, d, del, crew, at)
  on conflict (business_id, id) do update set
    data = excluded.data, deleted = excluded.deleted, crew = excluded.crew, updated_at = excluded.updated_at;
end $$;
grant execute on function t.push_route(uuid, uuid, jsonb, timestamptz, uuid[], boolean) to public;
select t.login(:'ownerA');
select t.succeeds('owner saves a route assigned to crew M1', format($f$
  select t.push_route(%L, %L, '{"name":"Crew 1"}', '2026-12-01T10:00:00Z', array[%L]::uuid[])$f$, :'ba', :'R1', :'M1'));
select t.succeeds('owner saves a route with no crew', format($f$
  select t.push_route(%L, %L, '{"name":"Commercial Snow Route"}', '2026-12-01T10:00:00Z')$f$, :'ba', :'R2'));
select t.ok('owner reads both routes', (select count(*) = 2 from public.saved_routes where business_id = :'ba'));
select t.ok('updated_by is the caller', (select bool_and(updated_by = :'ownerA') from public.saved_routes));
select t.succeeds('an older copy is ignored (last writer wins)', format($f$
  select t.push_route(%L, %L, '{"name":"Old"}', '2026-11-30T10:00:00Z', array[%L]::uuid[])$f$, :'ba', :'R1', :'M1'));
select t.ok('the newer route is kept', (select data->>'name' = 'Crew 1' from public.saved_routes where id = :'R1'));
select t.fails('a route that is not a JSON object is refused', format($f$
  select t.push_route(%L, %L, '[]', '2026-12-01T10:00:00Z')$f$, :'ba', :'R3'));
select t.fails('owner cannot hard delete a route (tombstones only)', format($f$
  do $d$ begin if (select count(*) from (delete from public.saved_routes where id = %L returning 1) x) = 0 then
    raise exception 'nothing deleted'; end if; end $d$$f$, :'R2'));
reset role; select t.login(:'mgrA');
select t.ok('a manager (editJobs) reads every route', (select count(*) = 2 from public.saved_routes));
select t.succeeds('a manager renames a route with a newer updatedAt', format($f$
  select t.push_route(%L, %L, '{"name":"Crew One"}', '2026-12-02T10:00:00Z', array[%L]::uuid[])$f$, :'ba', :'R1', :'M1'));
select t.succeeds('a manager deletes a route as a tombstone', format($f$
  select t.push_route(%L, %L, '{}', '2026-12-02T10:00:00Z', '{}', true)$f$, :'ba', :'R2'));
reset role; select t.login(:'crewA');
select t.ok('crew reads only the route assigned to them', (select count(*) = 1 and bool_and(id = :'R1') from public.saved_routes));
select t.fails('crew cannot write routes', format($f$
  select t.push_route(%L, %L, '{"name":"Mine"}', '2026-12-03T10:00:00Z', array[%L]::uuid[])$f$, :'ba', :'R3', :'M1'));
select t.ok('crew cannot change their route (no row updated)',
  t.affected(format($$update public.saved_routes set data = '{"name":"x"}', updated_at = now() where id = %L$$, :'R1')) = 0);
reset role; select t.login(:'crew2A');
select t.ok('crew not on the route reads nothing', (select count(*) = 0 from public.saved_routes));
reset role; select t.login(:'viewA');
select t.ok('a member who only sees clients reads no routes', (select count(*) = 0 from public.saved_routes));
select t.fails('a member without editJobs cannot write', format($f$
  select t.push_route(%L, %L, '{"name":"V"}', '2026-12-03T10:00:00Z')$f$, :'ba', :'R3'));
reset role; select t.login(:'disA');
select t.ok('a disabled member reads no routes', (select count(*) = 0 from public.saved_routes));
reset role; select t.login(:'ownerB');
select t.ok('another business reads none of them', (select count(*) = 0 from public.saved_routes));
select t.fails('another business cannot write into A', format($f$
  select t.push_route(%L, %L, '{"name":"B"}', '2026-12-03T10:00:00Z')$f$, :'ba', :'R3'));
reset role; select t.login(null); set role anon;
select t.fails('anon cannot read routes', $$select count(*) from public.saved_routes$$);
reset role;

\echo '--- Pro foundation (0004_pro_foundation.sql): new kinds'
\set officeA 'a0000000-0000-0000-0000-000000000007'
\set MO  'c0000000-0000-0000-0000-000000000007'
\set INV2 '50000000-0000-0000-0000-000000000002'
\set Q1  '51000000-0000-0000-0000-000000000001'
\set SP1 '52000000-0000-0000-0000-000000000001'
\set STM1 '53000000-0000-0000-0000-000000000001'
\set SR1 '54000000-0000-0000-0000-000000000001'
\set RR1 '55000000-0000-0000-0000-000000000001'
\set RR2 '55000000-0000-0000-0000-000000000002'
\set AE1 '56000000-0000-0000-0000-000000000001'
\set AE2 '56000000-0000-0000-0000-000000000002'
\set AE3 '56000000-0000-0000-0000-000000000003'
\set AE4 '56000000-0000-0000-0000-000000000004'
reset role;
insert into auth.users (id, email) values (:'officeA', 'office@crew.ridgelineops.app');
insert into public.members (business_id, user_id, member_id, role, permissions, username, disabled) values
  (:'ba', :'officeA', :'MO', 'office', '{viewAllJobs,editJobs,viewClients,editClients,viewQuotes,editQuotes,viewRevenue}', 'office', false);

select t.login(:'ownerA');
select t.ok('ridgeline_schema_level() is at least 4', public.ridgeline_schema_level() >= 4);
select t.succeeds('owner pushes invoice, quote, sitePrivate, storm, stormRun, routeRun and audit entries', format($f$
  select t.push(%1$L, 'invoice', %2$L, '{"number":"1002"}', false, '{}', %10$L, %11$L);
  select t.push(%1$L, 'quote', %3$L, '{"number":"Q-1"}', false, '{}', null, %11$L);
  select t.push(%1$L, 'sitePrivate', %4$L, '{"prices":[{"price":{"cents":8500}}]}', false, '{}', %10$L, %11$L);
  select t.push(%1$L, 'storm', %5$L, '{"name":"Jan 3"}');
  select t.push(%1$L, 'stormRun', %6$L, '{"stormName":"Jan 3"}');
  select t.push(%1$L, 'routeRun', %7$L, '{"day":"2027-01-03"}', false, array[%12$L]::uuid[]);
  select t.push(%1$L, 'auditEntry', %8$L, '{"entityKind":"invoice","field":"total"}');
  select t.push(%1$L, 'auditEntry', %9$L, '{"entityKind":"storm","field":"actualInches"}');
$f$, :'ba', :'INV2', :'Q1', :'SP1', :'STM1', :'SR1', :'RR1', :'AE1', :'AE2', :'S1', :'C1', :'M1'));

reset role; select t.login(:'crewA');
select t.ok('crew sees no invoices, quotes or property prices',
  (select count(*) = 0 from public.records where kind in ('invoice', 'quote', 'sitePrivate')));
select t.ok('crew sees storms and storm runs', (select count(*) = 2 from public.records where kind in ('storm', 'stormRun')));
select t.ok('crew sees the route run they drive', (select array_agg(id) = array[:'RR1']::uuid[] from public.records where kind = 'routeRun'));
select t.ok('crew sees the storm edit-log line but not the invoice one',
  (select array_agg(id) = array[:'AE2']::uuid[] from public.records where kind = 'auditEntry'));
select t.succeeds('crew updates the route run they drive', format($$select t.push(%L, 'routeRun', %L, '{"day":"2027-01-03","stops":1}', false, array[%L]::uuid[])$$, :'ba', :'RR1', :'M1'));
select t.succeeds('crew starts a new route run with themselves as driver', format($$select t.push(%L, 'routeRun', %L, '{"day":"2027-01-04"}', false, array[%L]::uuid[])$$, :'ba', :'RR2', :'M1'));
select t.fails('crew cannot start a route run for someone else', format($$select t.push(%L, 'routeRun', gen_random_uuid(), '{}', false, array[%L]::uuid[])$$, :'ba', :'M2'));
select t.fails('crew cannot drop themselves from a route run', format($$select t.push(%L, 'routeRun', %L, '{}', false, array[%L]::uuid[])$$, :'ba', :'RR1', :'M2'));
select t.fails('crew cannot delete a route run', format($$select t.push(%L, 'routeRun', %L, '{}', true, array[%L]::uuid[])$$, :'ba', :'RR1', :'M1'));
select t.fails('crew cannot write invoices', format($$select t.push(%L, 'invoice', gen_random_uuid(), '{}')$$, :'ba'));
select t.fails('crew cannot write quotes', format($$select t.push(%L, 'quote', gen_random_uuid(), '{}')$$, :'ba'));
select t.fails('crew cannot write property prices', format($$select t.push(%L, 'sitePrivate', %L, '{}')$$, :'ba', :'SP1'));
select t.fails('crew cannot write storms', format($$select t.push(%L, 'storm', gen_random_uuid(), '{}')$$, :'ba'));
select t.fails('crew cannot write an edit-log line about an invoice', format($$select t.push(%L, 'auditEntry', gen_random_uuid(), '{"entityKind":"invoice"}')$$, :'ba'));
select t.fails('an edit-log line without an entity kind is refused', format($$select t.push(%L, 'auditEntry', gen_random_uuid(), '{}')$$, :'ba'));

reset role; select t.login(:'mgrA');
select t.ok('manager without revenue or quote access sees no invoices, quotes or prices',
  (select count(*) = 0 from public.records where kind in ('invoice', 'quote', 'sitePrivate')));
select t.ok('manager (viewAllJobs) sees every route run', (select count(*) = 2 from public.records where kind = 'routeRun'));
select t.succeeds('manager (editJobs) writes a storm and its edit-log line', format($f$
  select t.push(%1$L, 'storm', %2$L, '{"name":"Jan 3","actualInches":6}');
  select t.push(%1$L, 'auditEntry', %3$L, '{"entityKind":"storm","field":"actualInches"}');
$f$, :'ba', :'STM1', :'AE3'));
select t.fails('manager cannot write a quote', format($$select t.push(%L, 'quote', %L, '{}')$$, :'ba', :'Q1'));

reset role; select t.login(:'officeA');
select t.ok('office sees invoices, quotes, prices and every edit-log line',
  (select count(*) = 2 from public.records where kind = 'invoice') and (select count(*) = 1 from public.records where kind = 'quote')
  and (select count(*) = 1 from public.records where kind = 'sitePrivate') and (select count(*) = 3 from public.records where kind = 'auditEntry'));
select t.succeeds('office edits an invoice, a quote and a price and logs it', format($f$
  select t.push(%1$L, 'invoice', %2$L, '{"number":"1002","notes":"x"}', false, '{}', %6$L, %7$L);
  select t.push(%1$L, 'quote', %3$L, '{"number":"Q-1","notes":"y"}', false, '{}', null, %7$L);
  select t.push(%1$L, 'sitePrivate', %4$L, '{"prices":[]}', false, '{}', %6$L, %7$L);
  select t.push(%1$L, 'auditEntry', %5$L, '{"entityKind":"sitePrivate","field":"prices"}');
$f$, :'ba', :'INV2', :'Q1', :'SP1', :'AE4', :'S1', :'C1'));

reset role; select t.login(:'viewA');
select t.ok('viewClients only: no money, no invoice or price log lines, storm lines yes',
  (select count(*) = 0 from public.records where kind in ('invoice', 'quote', 'sitePrivate'))
  and (select count(*) = 2 from public.records where kind = 'auditEntry'));

\echo '--- Pro foundation: append-only edit log and visits'
reset role; select t.login(:'ownerA');
select seq as ae1_seq from public.records where business_id = :'ba' and kind = 'auditEntry' and id = :'AE1' \gset
select t.succeeds('pushing an edit-log line again is accepted (no error)...',
  format($$select t.push(%L, 'auditEntry', %L, '{"entityKind":"invoice","field":"forged"}')$$, :'ba', :'AE1'));
select t.ok('...but the first copy stays',
  (select data->>'field' = 'total' and seq = :ae1_seq and not deleted from public.records where business_id = :'ba' and kind = 'auditEntry' and id = :'AE1'));
select t.succeeds('marking an edit-log line deleted is ignored too',
  format($$select t.push(%L, 'auditEntry', %L, '{"entityKind":"invoice","field":"total"}', true)$$, :'ba', :'AE1'));
select t.ok('...it is still there', (select not deleted from public.records where business_id = :'ba' and kind = 'auditEntry' and id = :'AE1'));
select t.succeeds('a plain UPDATE of a visit changes nothing',
  format($$update public.records set data = '{"note":"edited"}' where business_id = %L and kind = 'visit' and id = %L$$, :'ba', :'V1'));
select t.ok('...the visit is as first stored', (select data->>'note' = 'v1' from public.records where business_id = :'ba' and kind = 'visit' and id = :'V1'));
select t.fails('an edit-log line cannot be created deleted',
  format($$select t.push(%L, 'auditEntry', gen_random_uuid(), '{"entityKind":"storm"}', true)$$, :'ba'));

reset role; select t.login(:'ownerB');
select t.ok('another business sees none of the new kinds',
  (select count(*) = 0 from public.records where business_id = :'ba'));
select t.fails('another business cannot write an edit-log line into A',
  format($$select t.push(%L, 'auditEntry', gen_random_uuid(), '{"entityKind":"storm"}')$$, :'ba'));

\echo '--- Pro foundation: storage'
reset role;
select t.ok('both buckets are private with size limits',
  (select count(*) = 2 and bool_and(not public and file_size_limit > 0) from storage.buckets where id in ('photos', 'documents')));
select t.login(:'officeA');
select t.succeeds('office (editClients + revenue) uploads a contract and a site map', format($f$
  insert into storage.objects (bucket_id, name) values
    ('documents', %1$L || '/' || %2$L || '/contract/aaaa.pdf'),
    ('documents', %1$L || '/' || %2$L || '/siteMap/bbbb.jpg'),
    ('documents', %1$L || '/' || %2$L || '/insuranceCertificate/cccc.pdf')
$f$, :'ba', :'S1'));
select t.fails('an unknown document kind is refused',
  format($$insert into storage.objects (bucket_id, name) values ('documents', %L)$$, :'ba' || '/' || :'S1' || '/other/x.pdf'));
select t.fails('a document path without a property is refused',
  format($$insert into storage.objects (bucket_id, name) values ('documents', %L)$$, :'ba' || '/siteMap/x.pdf'));
select t.fails('office cannot overwrite a stored file (no update policy)',
  $f$do $d$ begin if (select count(*) from (update storage.objects set name = name || '.x' where bucket_id = 'documents' returning 1) x) = 0 then
    raise exception 'nothing updated'; end if; end $d$$f$);
reset role; select t.login(:'viewA');
select t.ok('viewClients reads the site map and insurance certificate, not the contract',
  (select count(*) = 2 from storage.objects where bucket_id = 'documents')
  and (select count(*) = 0 from storage.objects where bucket_id = 'documents' and name like '%/contract/%'));
select t.fails('viewClients without editClients cannot upload documents',
  format($$insert into storage.objects (bucket_id, name) values ('documents', %L)$$, :'ba' || '/' || :'S1' || '/siteMap/z.jpg'));
reset role; select t.login(:'crewA');
select t.ok('crew reads only the site map', (select array_agg(name like '%/siteMap/%') = array[true] from storage.objects where bucket_id = 'documents'));
select t.succeeds('crew uploads a visit photo under business/site',
  format($$insert into storage.objects (bucket_id, name) values ('photos', %L)$$, :'ba' || '/' || :'S1' || '/dddd.jpg'));
reset role; select t.login(:'ownerB');
select t.ok('another business reads no documents', (select count(*) = 0 from storage.objects where bucket_id = 'documents'));
select t.fails('another business cannot upload into A',
  format($$insert into storage.objects (bucket_id, name) values ('documents', %L)$$, :'ba' || '/' || :'S1' || '/siteMap/q.jpg'));
reset role; select t.login(:'disA');
select t.ok('a disabled member reads no documents', (select count(*) = 0 from storage.objects where bucket_id = 'documents'));
reset role;

\echo '--- subcontractors (0007_subcontractors.sql)'
\set subA   'a0000000-0000-0000-0000-000000000008'
\set sub2A  'a0000000-0000-0000-0000-000000000009'
\set MS1 'c0000000-0000-0000-0000-000000000008'
\set MS2 'c0000000-0000-0000-0000-000000000009'
\set J7  '30000000-0000-0000-0000-000000000007'
\set SC1 '57000000-0000-0000-0000-000000000001'
\set SC2 '57000000-0000-0000-0000-000000000002'
\set SP7 '58000000-0000-0000-0000-000000000001'
\set CL1 '59000000-0000-0000-0000-000000000001'
\set CL2 '59000000-0000-0000-0000-000000000002'
\set V7  '40000000-0000-0000-0000-000000000007'
\set V8  '40000000-0000-0000-0000-000000000008'
reset role;
insert into auth.users (id, email) values (:'subA', 'northside@crew.ridgelineops.app'), (:'sub2A', 'sub2@crew.ridgelineops.app');
-- The sub's row lists money and client permissions on purpose: the server must ignore them for a subcontractor.
insert into public.members (business_id, user_id, member_id, role, permissions, username, disabled) values
  (:'ba', :'subA',  :'MS1', 'subcontractor', '{logVisits,useTimeClock,viewRevenue,viewClients,viewAllJobs,editJobs,viewQuotes,manageTeam}', 'northside', false),
  (:'ba', :'sub2A', :'MS2', 'subcontractor', '{logVisits}', 'sub2', false);
select t.fails('an unknown role is still refused',
  format($$insert into public.members (business_id, user_id, role) values (%L, %L, 'boss')$$, :'ba', :'loner'));

select t.login(:'ownerA');
select t.ok('ridgeline_schema_level() is at least 7', public.ridgeline_schema_level() >= 7);
select t.succeeds('owner sends a route card to each sub, statements, a payment, the sub''s member row and a storm job', format($f$
  select t.push(%1$L, 'subRoute', %2$L, jsonb_build_object('name', 'Crew 1', 'siteIDs', jsonb_build_array(upper(%4$L)), 'stops',
         jsonb_build_array(jsonb_build_object('address', '1 Main', 'instructions', 'Gate 4411'))), false, array[%6$L]::uuid[]);
  select t.push(%1$L, 'subRoute', %3$L, jsonb_build_object('name', 'Commercial', 'siteIDs', jsonb_build_array(upper(%5$L))), false, array[%7$L]::uuid[]);
  select t.push(%1$L, 'subStatement', %6$L, '{"owed":{"cents":31500}}', false, array[%6$L]::uuid[]);
  select t.push(%1$L, 'subStatement', %7$L, '{"owed":{"cents":9000}}', false, array[%7$L]::uuid[]);
  select t.push(%1$L, 'subPayment', %8$L, '{"amount":{"cents":20000}}', false, array[%6$L]::uuid[]);
  select t.push(%1$L, 'member', %6$L, '{"name":"Northside Plowing","role":"subcontractor"}');
  select t.push(%1$L, 'job', %9$L, '{"status":"scheduled","priceLines":[{"amount":{"cents":6500}}]}', false, array[%6$L]::uuid[], %4$L, %10$L);
$f$, :'ba', :'SC1', :'SC2', :'S1', :'S2', :'MS1', :'MS2', :'SP7', :'J7', :'C1'));
select t.succeeds('the owner uploads a photo at each property', format($f$
  insert into storage.objects (bucket_id, name) values ('photos', %1$L || '/' || %2$L || '/s1.jpg'), ('photos', %1$L || '/' || %3$L || '/s2.jpg')
$f$, :'ba', :'S1', :'S2'));
reset role; select t.login(:'crewA');
select t.succeeds('a crew member claims a stop at each property', format($f$
  select t.push(%1$L, 'stopClaim', %2$L, jsonb_build_object('memberID', %4$L, 'status', 'claimed', 'claimedAt', '2027-01-03T06:00:00Z'), false, array[%4$L]::uuid[], %5$L);
  select t.push(%1$L, 'stopClaim', %3$L, jsonb_build_object('memberID', %4$L, 'status', 'claimed', 'claimedAt', '2027-01-03T06:00:00Z'), false, array[%4$L]::uuid[], %6$L);
$f$, :'ba', :'CL1', :'CL2', :'M1', :'S1', :'S2'));

reset role; select t.login(:'subA');
select t.ok('sub: the listed money and client permissions do not count', not public.has_perm(:'ba', 'viewRevenue')
  and not public.has_perm(:'ba', 'viewClients') and not public.has_perm(:'ba', 'viewAllJobs') and not public.has_perm(:'ba', 'editJobs')
  and not public.has_perm(:'ba', 'manageTeam') and public.has_perm(:'ba', 'logVisits') and public.has_perm(:'ba', 'useTimeClock'));
select t.ok('sub receives no clients, properties, jobs, prices, invoices, quotes, storms, pay rows, edit log or settings',
  (select count(*) = 0 from public.records where kind in ('customer', 'site', 'job', 'sitePrivate', 'invoice', 'quote', 'contract',
     'expense', 'memberPay', 'storm', 'stormRun', 'auditEntry', 'setting', 'subPayment')));
select t.ok('sub does not even receive the storm job assigned to them (it carries prices)', (select count(*) = 0 from public.records where id = :'J7'));
select t.ok('sub receives only their own route card', (select array_agg(id) = array[:'SC1']::uuid[] from public.records where kind = 'subRoute'));
select t.ok('sub receives only their own statement', (select array_agg(id) = array[:'MS1']::uuid[] from public.records where kind = 'subStatement'));
select t.ok('sub receives only their own member row', (select array_agg(id) = array[:'MS1']::uuid[] from public.records where kind = 'member'));
select t.ok('sub sees only their own row in members', (select array_agg(user_id) = array[:'subA']::uuid[] from public.members));
select t.ok('sub sees visits by others at none of the properties', (select count(*) = 0 from public.records where kind = 'visit'));
select t.ok('sub sees stop claims only at the property on their card', (select array_agg(id) = array[:'CL1']::uuid[] from public.records where kind = 'stopClaim'));
select t.ok('helper sub_sees_site: S1 yes (any letter case), S2 no', public.sub_sees_site(:'ba', :'S1') and not public.sub_sees_site(:'ba', :'S2'));
select t.succeeds('sub logs a visit at the property on their card', format($$select t.push(%L, 'visit', %L, '{"note":"done"}', false, '{}', %L)$$, :'ba', :'V7', :'S1'));
select t.fails('sub cannot log a visit at a property not on their card', format($$select t.push(%L, 'visit', %L, '{"note":"x"}', false, '{}', %L)$$, :'ba', :'V8', :'S2'));
select t.fails('sub cannot log a visit with no property', format($$select t.push(%L, 'visit', gen_random_uuid(), '{}')$$, :'ba'));
select t.ok('sub reads back the visit they logged', (select array_agg(id) = array[:'V7']::uuid[] from public.records where kind = 'visit'));
select t.succeeds('sub claims a stop on their card', format($$select t.push(%L, 'stopClaim', gen_random_uuid(), %L::jsonb, false, array[%L]::uuid[], %L)$$,
  :'ba', json_build_object('memberID', :'MS1', 'status', 'claimed', 'claimedAt', '2027-01-03T06:10:00Z')::text, :'MS1', :'S1'));
select t.fails('sub cannot claim a stop that is not on their card', format($$select t.push(%L, 'stopClaim', gen_random_uuid(), %L::jsonb, false, array[%L]::uuid[], %L)$$,
  :'ba', json_build_object('memberID', :'MS1', 'status', 'claimed', 'claimedAt', '2027-01-03T06:10:00Z')::text, :'MS1', :'S2'));
select t.succeeds('sub drives a route run and clocks in', format($f$
  select t.push(%1$L, 'routeRun', gen_random_uuid(), '{"day":"2027-01-03"}', false, array[%2$L]::uuid[]);
  select t.push(%1$L, 'timeEntry', gen_random_uuid(), '{"in":"05:00"}', false, array[%2$L]::uuid[]);
$f$, :'ba', :'MS1'));
select t.fails('sub cannot change the storm job assigned to them', format($$select t.push(%L, 'job', %L, '{"status":"done"}', false, array[%L]::uuid[], %L, %L)$$, :'ba', :'J7', :'MS1', :'S1', :'C1'));
select t.fails('sub cannot write a route card', format($$select t.push(%L, 'subRoute', %L, '{"siteIDs":[]}', false, array[%L]::uuid[])$$, :'ba', :'SC1', :'MS1'));
select t.fails('sub cannot write their statement', format($$select t.push(%L, 'subStatement', %L, '{"owed":{"cents":99999}}', false, array[%L]::uuid[])$$, :'ba', :'MS1', :'MS1'));
select t.fails('sub cannot record a payment', format($$select t.push(%L, 'subPayment', gen_random_uuid(), '{}', false, array[%L]::uuid[])$$, :'ba', :'MS1'));
select t.fails('sub cannot write an invoice or a client', format($f$
  select t.push(%1$L, 'invoice', gen_random_uuid(), '{}'); select t.push(%1$L, 'customer', gen_random_uuid(), '{}')$f$, :'ba'));
select t.ok('sub reads the photo at their property only', (select array_agg(name) = array[:'ba' || '/' || :'S1' || '/s1.jpg'] from storage.objects where bucket_id = 'photos' and name like '%/s_.jpg'));
select t.ok('sub reads only the site map at their property (no contract or insurance certificate)',
  (select count(*) = 1 and bool_and(name like '%/siteMap/%') from storage.objects where bucket_id = 'documents'));
select t.succeeds('sub uploads a visit photo at their property', format($$insert into storage.objects (bucket_id, name) values ('photos', %L)$$, :'ba' || '/' || :'S1' || '/sub.jpg'));
select t.fails('sub cannot upload a photo at another property', format($$insert into storage.objects (bucket_id, name) values ('photos', %L)$$, :'ba' || '/' || :'S2' || '/sub.jpg'));
select t.ok('sub cannot read the crew map', (select count(*) = 0 from public.crew_locations where user_id <> :'subA'));
reset role; select t.login(:'ownerA');
select t.succeeds('owner saves a route with the sub as its crew', format($f$
  select t.push_route(%L, 'd0000000-0000-0000-0000-000000000007', '{"name":"Sub loop"}', '2026-12-05T10:00:00Z', array[%L]::uuid[])$f$, :'ba', :'MS1'));
reset role; select t.login(:'subA');
select t.ok('sub reads only the saved route they drive', (select array_agg(id) = array['d0000000-0000-0000-0000-000000000007']::uuid[] from public.saved_routes));
select t.fails('sub cannot write saved routes', format($f$
  select t.push_route(%L, 'd0000000-0000-0000-0000-000000000008', '{"name":"Mine"}', '2026-12-05T10:00:00Z', array[%L]::uuid[])$f$, :'ba', :'MS1'));

reset role; select t.login(:'sub2A');
select t.ok('the second sub gets their own card and statement, not the first sub''s',
  (select array_agg(id order by id) = array[:'SC2', :'MS2']::uuid[] from public.records where kind in ('subRoute', 'subStatement')));
select t.ok('the second sub cannot see the first sub''s visit', (select count(*) = 0 from public.records where kind = 'visit'));

reset role; select t.login(:'crewA');
select t.ok('crew does not see sub pay or route cards', (select count(*) = 0 from public.records where kind in ('subPayment', 'subRoute', 'subStatement')));
reset role; select t.login(:'officeA');
select t.ok('office (viewRevenue) sees every statement and the payment', (select count(*) = 2 from public.records where kind = 'subStatement')
  and (select count(*) = 1 from public.records where kind = 'subPayment'));
select t.succeeds('office records a payment and its edit-log line', format($f$
  select t.push(%1$L, 'subPayment', gen_random_uuid(), '{"amount":{"cents":11500}}', false, array[%2$L]::uuid[]);
  select t.push(%1$L, 'auditEntry', gen_random_uuid(), '{"entityKind":"subPayment","field":"amount"}');
$f$, :'ba', :'MS1'));
reset role; select t.login(:'mgrA');
select t.ok('manager (editJobs, viewAllJobs) sees the route cards', (select count(*) = 2 from public.records where kind = 'subRoute'));
select t.ok('manager sees the subs and the rest of the team in members', (select count(*) >= 8 from public.members));
reset role; select t.login(:'subA');
select t.ok('sub never sees the payment edit-log lines', (select count(*) = 0 from public.records where kind = 'auditEntry'));

reset role;
update public.members set disabled = true where user_id = :'subA';
select t.login(:'subA');
select t.ok('a switched-off sub reads nothing', (select count(*) = 0 from public.records));
reset role;
update public.members set disabled = false where user_id = :'subA';

\echo '--- timesheet approval (0007)'
\set TW1 '5a000000-0000-0000-0000-000000000001'
\set TW2 '5a000000-0000-0000-0000-000000000002'
reset role; select t.login(:'crewA');
select t.succeeds('crew submits their own week', format($$select t.push(%L, 'timesheetWeek', %L, '{"status":"submitted","weekStart":"2027-01-04"}', false, array[%L]::uuid[])$$, :'ba', :'TW1', :'M1'));
select t.fails('crew cannot approve their own week', format($$select t.push(%L, 'timesheetWeek', %L, '{"status":"approved","approved":[]}', false, array[%L]::uuid[])$$, :'ba', :'TW1', :'M1'));
select t.fails('crew cannot submit someone else''s week', format($$select t.push(%L, 'timesheetWeek', gen_random_uuid(), '{"status":"submitted"}', false, array[%L]::uuid[])$$, :'ba', :'M2'));
select t.fails('crew cannot write a timesheet edit-log line', format($$select t.push(%L, 'auditEntry', gen_random_uuid(), '{"entityKind":"timesheet"}')$$, :'ba'));
reset role; select t.login(:'officeA');
select t.ok('office without team access does not see timesheet weeks', (select count(*) = 0 from public.records where kind = 'timesheetWeek'));
reset role; select t.login(:'mgrA');
select t.ok('manager sees the submitted week', (select data->>'status' = 'submitted' from public.records where kind = 'timesheetWeek' and id = :'TW1'));
select t.succeeds('manager approves it (locked copy) and logs it', format($f$
  select t.push(%1$L, 'timesheetWeek', %2$L, '{"status":"approved","approved":[{"hours":8}],"approvedHours":8}', false, array[%3$L]::uuid[]);
  select t.push(%1$L, 'auditEntry', gen_random_uuid(), '{"entityKind":"timesheet","field":"status"}');
  select t.push(%1$L, 'timesheetWeek', %4$L, '{"status":"sentBack","weekStart":"2027-01-11"}', false, array[%3$L]::uuid[]);
$f$, :'ba', :'TW1', :'M1', :'TW2'));
reset role; select t.login(:'crewA');
select seq as tw1_seq from public.records where kind = 'timesheetWeek' and id = :'TW1' \gset
select t.succeeds('crew re-sending "submitted" over an approved week gives no error...',
  format($$select t.push(%L, 'timesheetWeek', %L, '{"status":"submitted"}', false, array[%L]::uuid[])$$, :'ba', :'TW1', :'M1'));
select t.ok('...but the approved week stays as approved', (select data->>'status' = 'approved' and seq = :tw1_seq from public.records where kind = 'timesheetWeek' and id = :'TW1'));
select t.fails('crew cannot delete a week', format($$select t.push(%L, 'timesheetWeek', %L, '{"status":"submitted"}', true, array[%L]::uuid[])$$, :'ba', :'TW2', :'M1'));
select t.succeeds('crew resubmits a week that was sent back', format($$select t.push(%L, 'timesheetWeek', %L, '{"status":"submitted","weekStart":"2027-01-11"}', false, array[%L]::uuid[])$$, :'ba', :'TW2', :'M1'));
select t.ok('...it is waiting again', (select data->>'status' = 'submitted' from public.records where kind = 'timesheetWeek' and id = :'TW2'));
select t.ok('crew sees only their own weeks and no timesheet edit-log lines', (select count(*) = 2 from public.records where kind = 'timesheetWeek')
  and (select count(*) = 0 from public.records where kind = 'auditEntry' and data->>'entityKind' = 'timesheet'));
reset role; select t.login(:'subA');
select t.ok('a sub sees no one else''s timesheet weeks', (select count(*) = 0 from public.records where kind = 'timesheetWeek'));
reset role;

\echo '--- account sync (0008): contracts, expenses, settings, owner data, visit weather, receipts, last seen'
\set acctA 'a0000000-0000-0000-0000-0000000000a1'
\set setA  'a0000000-0000-0000-0000-0000000000a2'
\set MA9 'c0000000-0000-0000-0000-0000000000a1'
\set MAA 'c0000000-0000-0000-0000-0000000000a2'
\set SBIZ 'a11ce000-0000-4000-8000-000000000001'
\set SMON 'a11ce000-0000-4000-8000-000000000002'
\set SOFF 'a11ce000-0000-4000-8000-000000000003'
\set CT1 '5b000000-0000-0000-0000-000000000001'
\set EX1 '5c000000-0000-0000-0000-000000000001'
\set EX2 '5c000000-0000-0000-0000-000000000002'
reset role;
insert into auth.users (id, email) values (:'acctA', 'books@crew.ridgelineops.app'), (:'setA', 'settings@crew.ridgelineops.app');
insert into public.members (business_id, user_id, member_id, role, permissions, username, disabled) values
  (:'ba', :'acctA', :'MA9', 'office', '{manageSettings,viewRevenue}', 'books', false),
  (:'ba', :'setA',  :'MAA', 'office', '{manageSettings}', 'settings', false);
select t.login(:'ownerA');
select t.ok('ridgeline_schema_level() says 8', public.ridgeline_schema_level() = 8);
select t.succeeds('owner pushes a contract, an expense, the three kinds of settings and a visit''s weather', format($f$
  select t.push(%1$L, 'contract', %2$L, '{"season":"2026-27","terms":{"perPush":{"rate":{"cents":5500}}}}', false, '{}', %3$L, %4$L);
  select t.push(%1$L, 'expense', %5$L, '{"amount":{"cents":8000},"vendor":"Holiday","receiptPhoto":"R1.jpg"}');
  select t.push(%1$L, 'setting', %6$L, '{"companyName":"Ridgeline A"}');
  select t.push(%1$L, 'moneySetting', %7$L, '{"laborCostPerHour":{"cents":2800}}');
  select t.push(%1$L, 'ownerData', %8$L, '{"portalLookupSalt":"s","portalLinks":[]}');
  select t.push(%1$L, 'visitWeather', %9$L, '{"source":"NWS","notAvailableReason":"owner stamp"}', false, '{}', %3$L, %4$L);
$f$, :'ba', :'CT1', :'S1', :'C1', :'EX1', :'SBIZ', :'SMON', :'SOFF', :'V1'));

reset role; select t.login(:'crewA');
select t.ok('crew reads the business settings', (select count(*) = 1 from public.records where kind = 'setting' and id = :'SBIZ'));
select t.ok('crew never reads contracts, expenses, money settings or owner data',
  (select count(*) = 0 from public.records where kind in ('contract', 'expense', 'moneySetting', 'ownerData')));
select t.ok('crew does not read the weather of a visit at a property they have no job at', (select count(*) = 0 from public.records where kind = 'visitWeather'));
select t.fails('crew cannot change the business settings', format($$select t.push(%L, 'setting', %L, '{"companyName":"Mine"}')$$, :'ba', :'SBIZ'));
select t.fails('crew cannot write money settings', format($$select t.push(%L, 'moneySetting', %L, '{"laborCostPerHour":{"cents":1}}')$$, :'ba', :'SMON'));
select t.fails('crew cannot write owner data', format($$select t.push(%L, 'ownerData', %L, '{}')$$, :'ba', :'SOFF'));
select t.fails('crew cannot write an expense', format($$select t.push(%L, 'expense', gen_random_uuid(), '{"amount":{"cents":1}}')$$, :'ba'));
select t.fails('crew cannot write a contract', format($$select t.push(%L, 'contract', gen_random_uuid(), '{}', false, '{}', %L)$$, :'ba', :'S1'));
select t.succeeds('crew stamps the weather of their own visit', format($$select t.push(%L, 'visitWeather', %L, '{"source":"NWS","notAvailableReason":"crew stamp"}', false, '{}', %L, %L)$$, :'ba', :'V2', :'S1', :'C1'));
select t.ok('...and reads the weather they wrote', (select count(*) = 1 from public.records where kind = 'visitWeather' and id = :'V2'));
reset role;
select seq as vw_seq from public.records where kind = 'visitWeather' and id = :'V1' \gset
select t.login(:'crew2A');
select t.ok('crew reads the weather of a visit at a property they have a job at', (select count(*) = 1 from public.records where kind = 'visitWeather' and id = :'V1'));
select t.succeeds('crew re-sending a visit''s weather gives no error...', format($$select t.push(%L, 'visitWeather', %L, '{"notAvailableReason":"second copy"}', false, '{}', %L, %L)$$, :'ba', :'V1', :'S1', :'C1'));
select t.ok('...but the first copy stays (append-only)', (select data->>'notAvailableReason' = 'owner stamp' and seq = :vw_seq from public.records where kind = 'visitWeather' and id = :'V1'));
reset role; select t.login(:'crewA');
select t.fails('a visit''s weather cannot be stored as deleted', format($$select t.push(%L, 'visitWeather', gen_random_uuid(), '{}', true, '{}', %L, %L)$$, :'ba', :'S1', :'C1'));

reset role; select t.login(:'officeA');
select t.ok('office with revenue access reads contracts, expenses and money settings, not owner data',
  (select count(*) = 1 from public.records where kind = 'contract') and (select count(*) = 1 from public.records where kind = 'expense')
  and (select count(*) = 1 from public.records where kind = 'moneySetting') and (select count(*) = 0 from public.records where kind = 'ownerData'));
select t.succeeds('office with revenue access records an expense and edits a contract', format($f$
  select t.push(%1$L, 'expense', %2$L, '{"amount":{"cents":4000}}');
  select t.push(%1$L, 'contract', %3$L, '{"season":"2026-27","terms":{"perPush":{"rate":{"cents":6000}}}}', false, '{}', %4$L, %5$L);
$f$, :'ba', :'EX2', :'CT1', :'S1', :'C1'));
select t.fails('revenue access without manageSettings cannot change money settings', format($$select t.push(%L, 'moneySetting', %L, '{}')$$, :'ba', :'SMON'));

reset role; select t.login(:'acctA');
select t.succeeds('manageSettings with revenue access changes the business and money settings', format($f$
  select t.push(%1$L, 'setting', %2$L, '{"companyName":"Ridgeline A LLC"}');
  select t.push(%1$L, 'moneySetting', %3$L, '{"laborCostPerHour":{"cents":3000}}');
$f$, :'ba', :'SBIZ', :'SMON'));
select t.ok('...but still reads no owner data', (select count(*) = 0 from public.records where kind = 'ownerData'));
select t.fails('...and cannot write it', format($$select t.push(%L, 'ownerData', %L, '{}')$$, :'ba', :'SOFF'));

reset role; select t.login(:'setA');
select t.succeeds('manageSettings alone changes the business settings', format($$select t.push(%L, 'setting', %L, '{"companyName":"A"}')$$, :'ba', :'SBIZ'));
select t.fails('manageSettings alone cannot change money settings', format($$select t.push(%L, 'moneySetting', %L, '{}')$$, :'ba', :'SMON'));
select t.ok('manageSettings alone reads no money settings', (select count(*) = 0 from public.records where kind = 'moneySetting'));

reset role; select t.login(:'subA');
select t.ok('a sub reads none of the new kinds',
  (select count(*) = 0 from public.records where kind in ('contract', 'expense', 'setting', 'moneySetting', 'ownerData', 'visitWeather')));
select t.fails('a sub cannot stamp a visit''s weather', format($$select t.push(%L, 'visitWeather', gen_random_uuid(), '{}', false, '{}', %L)$$, :'ba', :'S1'));

reset role; select t.login(:'ownerB');
select t.ok('another business reads none of them', (select count(*) = 0 from public.records where business_id = :'ba'));
select t.fails('another business cannot write A''s settings', format($$select t.push(%L, 'setting', %L, '{}')$$, :'ba', :'SBIZ'));

reset role; select t.login(:'ownerA');
select t.ok('the owner sees every new row', (select count(*) = 8 from public.records where id <> :'ST1' and
  kind in ('contract', 'expense', 'setting', 'moneySetting', 'ownerData', 'visitWeather')));

\echo '--- account sync (0008): receipts in storage'
select t.succeeds('owner uploads a receipt under the expense', format($$insert into storage.objects (bucket_id, name) values ('documents', %L)$$, :'ba' || '/' || :'EX1' || '/receipt/r1.jpg'));
select t.fails('a receipt path without an expense folder is refused', format($$insert into storage.objects (bucket_id, name) values ('documents', %L)$$, :'ba' || '/receipt/r9.jpg'));
reset role; select t.login(:'officeA');
select t.succeeds('office with revenue access uploads a receipt', format($$insert into storage.objects (bucket_id, name) values ('documents', %L)$$, :'ba' || '/' || :'EX2' || '/receipt/r2.jpg'));
select t.ok('office with revenue access reads both receipts', (select count(*) = 2 from storage.objects where bucket_id = 'documents' and name like '%/receipt/%'));
reset role; select t.login(:'crewA');
select t.ok('crew reads no receipts', (select count(*) = 0 from storage.objects where name like '%/receipt/%'));
select t.fails('crew cannot upload a receipt', format($$insert into storage.objects (bucket_id, name) values ('documents', %L)$$, :'ba' || '/' || :'EX1' || '/receipt/r3.jpg'));
reset role; select t.login(:'subA');
select t.ok('a sub reads no receipts', (select count(*) = 0 from storage.objects where name like '%/receipt/%'));
select t.fails('a sub cannot upload a receipt (its row lists viewRevenue, which a sub never has)', format($$insert into storage.objects (bucket_id, name) values ('documents', %L)$$, :'ba' || '/' || :'EX1' || '/receipt/r4.jpg'));
reset role; select t.login(:'setA');
select t.ok('manageSettings alone reads no receipts', (select count(*) = 0 from storage.objects where name like '%/receipt/%'));

\echo '--- account sync (0008): when each phone last synced'
reset role; select t.login(:'crewA');
select t.succeeds('crew''s phone notes that it synced', format($$select public.note_seen(%L)$$, :'ba'));
select t.ok('crew cannot list when the team last synced', (select count(*) = 0 from public.team_last_seen(:'ba')));
reset role;
select t.ok('note_seen set only the caller''s own row', (select count(*) = 1 from public.members where business_id = :'ba' and last_seen_at is not null)
  and (select last_seen_at is not null from public.members where user_id = :'crewA'));
select t.login(:'disA');
select public.note_seen(:'ba');
reset role;
select t.ok('a switched-off login does not show as seen', (select last_seen_at is null from public.members where user_id = :'disA'));
select t.login(:'ownerA');
select t.ok('the owner sees when each person last synced', (select count(*) >= 5 from public.team_last_seen(:'ba'))
  and (select last_seen_at is not null from public.team_last_seen(:'ba') where member_id = :'M1')
  and (select count(*) = 0 from public.team_last_seen(:'ba') where member_id is null));
reset role; select t.login(:'mgrA');
select t.ok('a manager (manageTeam) sees it too', (select count(*) >= 5 from public.team_last_seen(:'ba')));
reset role; select t.login(:'subA');
select t.ok('a sub does not', (select count(*) = 0 from public.team_last_seen(:'ba')));
reset role; select t.login(:'ownerB');
select t.ok('another business does not', (select count(*) = 0 from public.team_last_seen(:'ba')));
select public.note_seen(:'ba');
reset role;
select t.ok('note_seen for a business you are not in changes nothing', (select count(*) = 1 from public.members where business_id = :'ba' and last_seen_at is not null));
reset role; select t.login(:'loner');
select t.fails('anon-like callers cannot call note_seen without a login', $$set role anon; select public.note_seen(gen_random_uuid())$$);
reset role;

\echo '--- removing a user'
reset role;
delete from auth.users where id = :'crew2A';
select t.ok('deleting the auth user removes the members row', (select count(*) = 0 from public.members where user_id = :'crew2A'));

reset role;
\echo ''
select format('SUMMARY: %s passed, %s failed', count(*) filter (where ok), count(*) filter (where not ok)) from t.results;
