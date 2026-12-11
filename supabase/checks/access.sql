-- Checks the access rules (RLS in 000_initial_schema.sql, as changed by 002_security_invoker.sql)
-- on the LOCAL Supabase stack, as staff, as a client and as anon (not logged in). Apply the
-- migrations first (`pnpm supabase migration up`), then:
--
--   psql "postgresql://postgres:postgres@127.0.0.1:54322/postgres" -v ON_ERROR_STOP=1 -f supabase/checks/access.sql
--
-- Everything runs in one transaction that is rolled back, so it leaves nothing behind. A failing
-- check stops with "ERROR: FAIL: ..."; a clean run ends with "access checks passed".
--
-- The staff-admin Edge Function (listing and linking logins by email) isn't covered here: it reads
-- the clients table and inserts links with the caller's token, which the staff and client parts
-- below do the same way.

begin;

-- ---- The functions (002) ----
do $$
declare
  definers text;
begin
  select string_agg(p.proname, ', ') into definers
  from pg_proc p where p.pronamespace = 'public'::regnamespace and p.prosecdef;
  if definers is not null then
    raise exception 'FAIL: these functions still run as their owner (security definer): %', definers;
  end if;
  if to_regprocedure('public.client_logins()') is not null
     or to_regprocedure('public.link_client(uuid,text)') is not null then
    raise exception 'FAIL: client_logins() and link_client() should be gone (the staff-admin Edge Function replaced them)';
  end if;
end $$;

-- Throwaway logins, businesses and dashboard rows (as postgres). The client's email has capitals on
-- purpose. a1 and a4 are staff; a3 is Other Farm's client; a2 isn't linked to anything yet.
insert into auth.users (id, email) values
  ('00000000-0000-4000-8000-0000000000a1', 'check-staff@example.test'),
  ('00000000-0000-4000-8000-0000000000a2', 'Check-Client@Example.test'),
  ('00000000-0000-4000-8000-0000000000a3', 'check-other@example.test'),
  ('00000000-0000-4000-8000-0000000000a4', 'check-staff-2@example.test');
insert into public.staff (user_id) values
  ('00000000-0000-4000-8000-0000000000a1'),
  ('00000000-0000-4000-8000-0000000000a4');
insert into public.businesses (id, name) values
  ('00000000-0000-4000-8000-0000000000b1', 'Check Farm'),
  ('00000000-0000-4000-8000-0000000000b2', 'Other Farm');
insert into public.clients (business_id, user_id) values
  ('00000000-0000-4000-8000-0000000000b2', '00000000-0000-4000-8000-0000000000a3');
insert into public.periods_120 (id, business_id, label) values
  ('00000000-0000-4000-8000-0000000000c1', '00000000-0000-4000-8000-0000000000b1', 'Check Period'),
  ('00000000-0000-4000-8000-0000000000c2', '00000000-0000-4000-8000-0000000000b2', 'Other Period');
insert into public.priorities_120 (id, period_id, what) values
  ('00000000-0000-4000-8000-0000000000d1', '00000000-0000-4000-8000-0000000000c1', 'Check priority'),
  ('00000000-0000-4000-8000-0000000000d2', '00000000-0000-4000-8000-0000000000c2', 'Other priority');

-- ---- Staff ----
set local role authenticated;
set local request.jwt.claim.sub = '00000000-0000-4000-8000-0000000000a1';

do $$
declare
  farm_id   constant uuid := '00000000-0000-4000-8000-0000000000b1';
  other_id  constant uuid := '00000000-0000-4000-8000-0000000000b2';
  client_id constant uuid := '00000000-0000-4000-8000-0000000000a2';
  new_id uuid;
  n int;
begin
  if public.is_staff() is not true then raise exception 'FAIL: is_staff() should be true for staff'; end if;
  -- is_staff() reads staff under RLS: each login sees its own row only.
  select count(*) into n from public.staff;
  if n <> 1 then raise exception 'FAIL: staff should see 1 staff row (their own), not %', n; end if;
  if not (public.can_access_business(farm_id) and public.can_access_business(other_id)) then
    raise exception 'FAIL: can_access_business() should be true for staff on every business';
  end if;
  select count(*) into n from public.businesses where id in (farm_id, other_id);
  if n <> 2 then raise exception 'FAIL: staff should see both businesses, not %', n; end if;
  select count(*) into n from public.priorities_120
  where id in ('00000000-0000-4000-8000-0000000000d1', '00000000-0000-4000-8000-0000000000d2');
  if n <> 2 then raise exception 'FAIL: staff should see both businesses'' priorities, not %', n; end if;

  -- What the staff-admin function does with the caller's token: read every link, and link a login
  -- (twice, which changes nothing).
  insert into public.clients (business_id, user_id) values (farm_id, client_id) on conflict do nothing;
  insert into public.clients (business_id, user_id) values (farm_id, client_id) on conflict do nothing;
  select count(*) into n from public.clients where business_id in (farm_id, other_id);
  if n <> 2 then raise exception 'FAIL: staff should see 2 client links, not %', n; end if;

  -- What the app does through the tables: create (gets a blueprint), rename, unlink, delete.
  insert into public.businesses (name) values ('Check New') returning id into new_id;
  if not exists (select 1 from public.blueprints b where b.business_id = new_id) then
    raise exception 'FAIL: a new business should get a blueprint';
  end if;
  update public.businesses set name = 'Check Renamed' where id = new_id;
  get diagnostics n = row_count;
  if n <> 1 then raise exception 'FAIL: staff should be able to rename a business'; end if;
  delete from public.clients where business_id = farm_id and user_id = client_id;
  get diagnostics n = row_count;
  if n <> 1 then raise exception 'FAIL: staff should be able to remove a link'; end if;
  insert into public.clients (business_id, user_id) values (new_id, client_id);
  delete from public.businesses where id = new_id;
  get diagnostics n = row_count;
  if n <> 1 then raise exception 'FAIL: staff should be able to delete a business'; end if;
  if exists (select 1 from public.clients c where c.business_id = new_id) then
    raise exception 'FAIL: deleting a business should delete its client links';
  end if;
end $$;

-- The other staff login sees its own staff row, not the first one's.
set local request.jwt.claim.sub = '00000000-0000-4000-8000-0000000000a4';
do $$
begin
  if (select array_agg(user_id) from public.staff) is distinct from array['00000000-0000-4000-8000-0000000000a4'::uuid] then
    raise exception 'FAIL: a staff login should see only its own staff row';
  end if;
end $$;

-- ---- A client (linked to Other Farm only) ----
set local request.jwt.claim.sub = '00000000-0000-4000-8000-0000000000a3';

do $$
declare
  farm_id  constant uuid := '00000000-0000-4000-8000-0000000000b1';
  other_id constant uuid := '00000000-0000-4000-8000-0000000000b2';
  n int;
begin
  if public.is_staff() is not false then raise exception 'FAIL: is_staff() should be false for a client'; end if;
  select count(*) into n from public.staff;
  if n <> 0 then raise exception 'FAIL: a client should see no staff rows, not %', n; end if;
  if public.can_access_business(other_id) is not true then
    raise exception 'FAIL: can_access_business() should be true for the client''s own business';
  end if;
  if public.can_access_business(farm_id) is not false then
    raise exception 'FAIL: can_access_business() should be false for another business';
  end if;

  -- Reads: only their own business, its period and (through the period) its priority.
  if (select array_agg(id) from public.businesses) is distinct from array[other_id] then
    raise exception 'FAIL: a client should see only their own business';
  end if;
  if (select array_agg(id) from public.periods_120) is distinct from array['00000000-0000-4000-8000-0000000000c2'::uuid] then
    raise exception 'FAIL: a client should see only their own business''s periods';
  end if;
  if (select array_agg(id) from public.priorities_120) is distinct from array['00000000-0000-4000-8000-0000000000d2'::uuid] then
    raise exception 'FAIL: a client should see only their own business''s priorities';
  end if;
  if (select array_agg(business_id) from public.clients) is distinct from array[other_id] then
    raise exception 'FAIL: a client should see only their own client link';
  end if;

  -- Writes: their own business's dashboard yes, anything else no.
  update public.priorities_120 set what = 'Edited by the client' where id = '00000000-0000-4000-8000-0000000000d2';
  get diagnostics n = row_count;
  if n <> 1 then raise exception 'FAIL: a client should be able to edit their own priority'; end if;
  update public.priorities_120 set what = 'Edited by the client' where id = '00000000-0000-4000-8000-0000000000d1';
  get diagnostics n = row_count;
  if n <> 0 then raise exception 'FAIL: a client could edit another business''s priority'; end if;
  begin
    insert into public.priorities_120 (period_id, what) values ('00000000-0000-4000-8000-0000000000c1', 'Added by a client');
    raise exception 'FAIL: a client could add a priority to another business''s period';
  exception when insufficient_privilege then null;   -- RLS: new row violates policy
  end;
  begin
    insert into public.businesses (name) values ('Made by a client');
    raise exception 'FAIL: a client could create a business';
  exception when insufficient_privilege then null;
  end;
  begin
    insert into public.clients (business_id, user_id) values (other_id, '00000000-0000-4000-8000-0000000000a2');
    raise exception 'FAIL: a client could link a login through the table';
  exception when insufficient_privilege then null;
  end;
  begin
    insert into public.staff (user_id) values ('00000000-0000-4000-8000-0000000000a3');
    raise exception 'FAIL: a client could make themselves staff';
  exception when insufficient_privilege then null;   -- no insert privilege on staff
  end;
  -- RLS hides the rows from a client's writes: no error, nothing changed.
  update public.businesses set name = 'Renamed by a client' where id = other_id;
  get diagnostics n = row_count;
  if n <> 0 then raise exception 'FAIL: a client could rename a business'; end if;
  delete from public.clients where business_id = other_id;
  get diagnostics n = row_count;
  if n <> 0 then raise exception 'FAIL: a client could remove a link'; end if;
  delete from public.businesses where id = other_id;
  get diagnostics n = row_count;
  if n <> 0 then raise exception 'FAIL: a client could delete a business'; end if;
end $$;

-- ---- Not logged in (anon) ----
set local role anon;
set local request.jwt.claim.sub = '';

do $$
begin
  begin
    perform public.is_staff();
    raise exception 'FAIL: anon could call is_staff()';
  exception when insufficient_privilege then
    if sqlerrm not like 'permission denied for function%' then raise; end if;
  end;
  begin
    perform 1 from public.clients;
    raise exception 'FAIL: anon could read clients';
  exception when insufficient_privilege then null;
  end;
  begin
    perform 1 from public.businesses;
    raise exception 'FAIL: anon could read businesses';
  exception when insufficient_privilege then null;
  end;
end $$;

-- ---- Back as postgres: unlinking and deleting businesses never delete logins ----
reset role;
do $$
begin
  if not exists (select 1 from auth.users where id = '00000000-0000-4000-8000-0000000000a2') then
    raise exception 'FAIL: a login was deleted';
  end if;
end $$;

select 'access checks passed' as result;
rollback;
