-- =============================================================================
-- No security definer functions
--
-- The functions in 000 and 001 were security definer. They ran as their owner,
-- postgres, which bypasses RLS. After this migration every function runs as the
-- caller, so RLS applies to everything it reads and writes:
--
--   is_staff(), can_access_business()  now security invoker. They read staff and
--                                      clients under those tables' own policies.
--   client_logins(), link_client()     dropped. They read auth.users, which a
--                                      signed-in user can't. The staff-admin Edge
--                                      Function (supabase/functions/staff-admin/)
--                                      does their work instead.
--
-- Deploy the Edge Function and the app that calls it before pushing this, so
-- Manage businesses keeps working throughout.
--
-- Check it on the local stack with supabase/checks/access.sql.
-- =============================================================================

begin;

drop function public.client_logins();
drop function public.link_client(uuid, text);

-- is_staff() now reads staff under RLS. A policy on staff that called is_staff()
-- would call itself forever, so each login sees only its own staff row: that's
-- all is_staff() needs. Staff rows are still changed only from the SQL Editor.
drop policy "Staff can view staff" on public.staff;
create policy "Users can view own staff row" on public.staff
  for select to authenticated using (user_id = (select auth.uid()));

-- set search_path = '' and the grants (anon revoked, authenticated granted) stay.
alter function public.is_staff()                security invoker;
alter function public.can_access_business(uuid) security invoker;

commit;
