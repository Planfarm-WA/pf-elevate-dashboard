# Writing migrations, checks and Edge Functions

The root `CLAUDE.md` has the schema's design, access rules and how migrations are applied. This file has the checklists for writing them.

- **Adding a function:**
  - `security invoker` (the default) with `set search_path = ''`, and qualify every name (`public.…`, `auth.…`).
    - Never `security definer`: it runs as the owner, `postgres`, which bypasses RLS (see `002_security_invoker.sql`).
    - If it needs what the caller can't read, such as `auth.users`, it belongs in an Edge Function.
  - It reads tables under the caller's RLS, so check the policies let the caller see what it needs. A policy must never call a function that reads the same table: that recurses forever.
  - For a staff-only function, check `public.is_staff()` first and raise `insufficient_privilege`;
  - in `returns table`, qualify the columns, because the output names are variables too, and cast `varchar` columns to `text`;
  - `revoke execute … from public, anon` (Supabase's default privileges let anon run new functions in `public`) and `grant execute … to authenticated`;
  - then `pnpm gen:types`.
- **Adding an Edge Function** (`supabase/functions/<name>/index.ts`, Deno; follow `staff-admin`):
  - Leave `verify_jwt` on (the default) for functions the app calls with `functions.invoke`.
  - Build a client with the publishable key and the caller's `Authorization` header (`userDb`). Check `is_staff()` with it before anything else, and do every table read and write with it, so RLS applies.
  - Use the secret key only for what has no RLS route, such as the Auth admin API, and only after that check. Never send it to the browser.
    - Keep only the part you need, e.g. `client(secretKey).auth.admin` (`authAdmin`, typed `SupabaseClient['auth']['admin']`). Then it has no `.from()`, and a table query with the secret key doesn't compile.
  - Read the keys from `SUPABASE_PUBLISHABLE_KEYS` / `SUPABASE_SECRET_KEYS` (JSON, keyed by name) on the hosted project, falling back to the single or legacy variables locally.
  - CORS: answer `OPTIONS`, and put `corsHeaders` from `npm:@supabase/supabase-js@<version>/cors` on every answer.
  - Log one JSON line per request (the action, the role and user id from the token, the status). Never log the token, a whole email or the refusal text.
  - Refuse with `{ error }` and a 4xx status. The app's `staffAdmin()` (`src/backend.ts`) turns that into the message it shows.
  - Deploy with `pnpm supabase functions deploy <name>`.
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
psql "postgresql://postgres:postgres@127.0.0.1:54322/postgres" -v ON_ERROR_STOP=1 -f supabase/checks/access.sql
```
