# Writing migrations and checks

The root `CLAUDE.md` has the schema's design, access rules and how migrations are applied. This file has the checklists for writing one.

- **Adding a function:**
  - `security definer set search_path = ''`, and qualify every name (`public.…`, `auth.…`);
  - check `public.is_staff()` (or `can_access_business`) first;
  - in `returns table`, qualify the columns, because the output names are variables too, and cast `varchar` columns such as `auth.users.email` to `text`;
  - `revoke execute … from public, anon` (Supabase's default privileges let anon run new functions in `public`) and `grant execute … to authenticated`;
  - then `pnpm gen:types`.
- **Adding a table:** enable RLS, add a `can_access_business` policy, add it to the `revoke all ... from anon, authenticated` list (Supabase's defaults grant both roles everything, including `TRUNCATE`, which bypasses RLS) and to the `grant select, insert, update, delete ... to authenticated` list, and add the `set_updated_at` trigger if the table has `updated_at`.

To check schema changes without a Supabase project, run the script against a throwaway local Postgres. First create a stub of what Supabase provides:

```sql
create role anon nologin;
create role authenticated nologin;
create schema auth;
create table auth.users (id uuid primary key, email text);
create function auth.uid() returns uuid language sql stable as $$
  select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid $$;
grant usage on schema auth, public to anon, authenticated;
grant execute on function auth.uid() to anon, authenticated;
```

Then run each migration in order, e.g. `psql -v ON_ERROR_STOP=1 -f supabase/migrations/000_initial_schema.sql`. To test RLS as a user, use `set role authenticated; set request.jwt.claim.sub = '<user uuid>';`.

With the local Supabase stack (`pnpm supabase start`), apply new migrations with `pnpm supabase migration up` (no reset, so local data stays). Then run the checks in `supabase/checks/`; each is one rolled-back transaction:

```sh
psql "postgresql://postgres:postgres@127.0.0.1:54322/postgres" -v ON_ERROR_STOP=1 -f supabase/checks/staff_admin.sql
```
