// The staff side of Manage businesses (src/admin.ts) that needs the logins' emails, which only
// Supabase Auth's admin API can read. The browser calls it with functions.invoke('staff-admin'),
// sending a JSON body:
//
//   { action: 'list' }                      -> { logins: [{ business_id, user_id, email, linked_at }] }
//   { action: 'link', businessId, email }   -> {}   give an existing login access to a business
//
// A refusal answers { error: "<message for users>" } with a 4xx status.
//
// Two clients:
//   userDb     publishable key + the caller's token. Every table read and write goes through it,
//              so RLS decides as it does in the app.
//   authAdmin  only the Auth admin API of a secret-key client (listing logins). It has no .from(),
//              so it can't touch a table. It's created only after the caller has been checked as staff.
//
// Locally: `pnpm supabase functions serve`. Hosted: `pnpm supabase functions deploy staff-admin`.
// verify_jwt stays on (the default): the platform rejects calls without a valid user token first.

import { createClient, type SupabaseClient } from 'npm:@supabase/supabase-js@2.119.2';
import { corsHeaders } from 'npm:@supabase/supabase-js@2.119.2/cors';

/** The Auth admin API alone: the only part of the secret-key client the function keeps. */
type AuthAdmin = SupabaseClient['auth']['admin'];

/** A refusal with a message written for users, sent with this HTTP status. */
class Refusal extends Error {
  constructor(readonly status: number, message: string) {
    super(message);
  }
}

const BUSINESS_GONE = 'This business no longer exists.';

/**
 * The project's publishable or secret API key. Hosted functions get JSON dictionaries of the
 * new-style keys, keyed by name; the local CLI may give one key or only the legacy ones.
 */
function apiKey(kind: 'publishable' | 'secret'): string {
  const names = kind === 'publishable'
    ? ['SUPABASE_PUBLISHABLE_KEYS', 'SUPABASE_PUBLISHABLE_KEY', 'SUPABASE_ANON_KEY']
    : ['SUPABASE_SECRET_KEYS', 'SUPABASE_SECRET_KEY', 'SUPABASE_SERVICE_ROLE_KEY'];
  const dictionary = Deno.env.get(names[0]);
  if (dictionary) {
    const keys = JSON.parse(dictionary) as Record<string, string>;
    const key = keys.default ?? Object.values(keys)[0];
    if (key) return key;
  }
  for (const name of names.slice(1)) {
    const key = Deno.env.get(name);
    if (key) return key;
  }
  throw new Error(`The function has no ${kind} API key in its environment.`);
}

function client(key: string, authorization?: string): SupabaseClient {
  return createClient(Deno.env.get('SUPABASE_URL')!, key, {
    global: authorization ? { headers: { Authorization: authorization } } : undefined,
    auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false },
  });
}

/**
 * The role and user id (`sub`) inside the caller's access token, for the log line only. This checks
 * nothing: the platform has verified the token (verify_jwt), and is_staff() decides access.
 */
function tokenClaims(authorization: string): { role: string | null; caller: string | null } {
  try {
    const payload = authorization.replace(/^Bearer\s+/i, '').split('.')[1] ?? '';
    const base64 = payload.replace(/-/g, '+').replace(/_/g, '/').padEnd(Math.ceil(payload.length / 4) * 4, '=');
    const claims = JSON.parse(atob(base64)) as { role?: unknown; sub?: unknown };
    return {
      role: typeof claims.role === 'string' ? claims.role : null,
      caller: typeof claims.sub === 'string' ? claims.sub : null,
    };
  } catch {
    return { role: null, caller: null }; // not a JWT
  }
}

/** The first two characters of a typed email, e.g. "jo…": enough to tell requests apart in the logs. */
function emailHint(email: unknown): string | undefined {
  return typeof email === 'string' && email.trim() ? `${email.trim().toLowerCase().slice(0, 2)}…` : undefined;
}

function reply(status: number, body: unknown): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders, 'Content-Type': 'application/json' },
  });
}

/** is_staff() runs as the caller (security invoker), so it answers for the token's login. */
async function requireStaff(userDb: SupabaseClient, refusal: string): Promise<void> {
  const { data, error } = await userDb.rpc('is_staff');
  if (error?.code === '42501') throw new Refusal(403, refusal); // no token: anon may not call it
  if (error?.code?.startsWith('PGRST3')) throw new Refusal(401, 'Your sign-in has expired. Sign in again.');
  if (error) throw new Error(`Checking staff access: ${error.message}`);
  if (data !== true) throw new Refusal(403, refusal);
}

/** Every login's email, by user id. */
async function loginEmails(authAdmin: AuthAdmin): Promise<Map<string, string>> {
  const emails = new Map<string, string>();
  for (let page: number | null = 1; page; ) {
    const { data, error } = await authAdmin.listUsers({ page, perPage: 1000 });
    if (error) throw new Error(`Reading the logins: ${error.message}`);
    for (const user of data.users) emails.set(user.id, user.email ?? '');
    page = data.users.length ? data.nextPage : null;
  }
  return emails;
}

async function listLogins(userDb: SupabaseClient, authAdmin: AuthAdmin) {
  // RLS shows staff every link.
  const { data, error } = await userDb.from('clients').select('business_id, user_id, created_at');
  if (error) throw new Error(`Reading the client links: ${error.message}`);
  const emails = await loginEmails(authAdmin);
  const logins = (data as { business_id: string; user_id: string; created_at: string }[]).map((c) => ({
    business_id: c.business_id,
    user_id: c.user_id,
    email: emails.get(c.user_id) ?? '',
    linked_at: c.created_at,
  }));
  return logins.sort((a, b) =>
    a.business_id.localeCompare(b.business_id) || a.email.toLowerCase().localeCompare(b.email.toLowerCase()));
}

async function linkClient(userDb: SupabaseClient, authAdmin: AuthAdmin, businessId: unknown, email: unknown) {
  if (typeof businessId !== 'string' || !businessId || typeof email !== 'string' || !email.trim()) {
    throw new Refusal(400, 'Type the email of the login to link.');
  }
  const typed = email.trim();

  const business = await userDb.from('businesses').select('id').eq('id', businessId).maybeSingle();
  if (business.error?.code === '22P02') throw new Refusal(404, BUSINESS_GONE); // not a uuid
  if (business.error) throw new Error(`Finding the business: ${business.error.message}`);
  if (!business.data) throw new Refusal(404, BUSINESS_GONE);

  // Match the email ignoring letter case and surrounding spaces.
  const wanted = typed.toLowerCase();
  const userId = [...(await loginEmails(authAdmin))].find(([, e]) => e.toLowerCase() === wanted)?.[0];
  if (!userId) {
    throw new Refusal(404, `There is no login with the email ${typed}. Create it in Supabase first (Authentication → Users → Add user), then link it here.`);
  }

  // Linking twice does nothing. RLS ("Staff can manage clients") allows the insert.
  const { error } = await userDb
    .from('clients')
    .upsert({ business_id: businessId, user_id: userId }, { onConflict: 'business_id,user_id', ignoreDuplicates: true });
  if (error?.code === '23503') throw new Refusal(404, BUSINESS_GONE); // deleted meanwhile
  if (error) throw new Error(`Linking the login: ${error.message}`);
}

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: corsHeaders });

  // One line per request in the function's Logs, e.g.
  //   {"action":"link","role":"authenticated","caller":"<user id>","email":"jo…","status":404}
  // Never the token, the whole email or the refusal text (which can contain the email).
  const logged: { action: 'list' | 'link' | null; role: string | null; caller: string | null; email?: string } =
    { action: null, role: null, caller: null };
  const answer = (status: number, body: unknown): Response => {
    console.log(JSON.stringify({ ...logged, status }));
    return reply(status, body);
  };

  try {
    if (req.method !== 'POST') throw new Refusal(405, 'Use POST.');
    const authorization = req.headers.get('Authorization');
    if (!authorization) throw new Refusal(401, 'Sign in first.');
    Object.assign(logged, tokenClaims(authorization));
    const body = (await req.json().catch(() => null)) as Record<string, unknown> | null;
    const action = body?.action;
    if (action !== 'list' && action !== 'link') throw new Refusal(400, 'Unknown action.');
    logged.action = action;
    if (action === 'link') logged.email = emailHint(body?.email);

    const userDb = client(apiKey('publishable'), authorization);
    await requireStaff(userDb, action === 'list'
      ? 'Only Planfarm staff can see client logins.'
      : 'Only Planfarm staff can link client logins.');
    const authAdmin = client(apiKey('secret')).auth.admin;

    if (action === 'list') return answer(200, { logins: await listLogins(userDb, authAdmin) });
    await linkClient(userDb, authAdmin, body?.businessId, body?.email);
    return answer(200, {});
  } catch (e) {
    if (e instanceof Refusal) return answer(e.status, { error: e.message });
    console.error(e);
    return answer(500, { error: e instanceof Error ? e.message : String(e) });
  }
});
