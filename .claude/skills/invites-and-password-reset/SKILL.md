---
name: invites-and-password-reset
description: The plan for To-do 1, invites and forgot password (planned 2026-12-10, not started; waiting on the client). Use before any work or discussion on client invites, password reset, Supabase Auth email/SMTP, Azure Communication Services, email templates, or an invite action in the staff-admin Edge Function.
---

# Invites and forgot password (planned, not started)

Planned on 2026-12-10; this is To-do 1. **Waiting on a discussion with the client: don't start the code until they've agreed.**

**Decided:**
- **Email goes through Azure Communication Services Email (ACS)**, set up as Supabase Auth's custom SMTP. Supabase's built-in sender only reaches the Supabase team's own addresses, about 2 an hour. A Microsoft 365 mailbox (`smtp.office365.com`) is ruled out: Exchange Online is retiring password (Basic) sign-in for SMTP AUTH (off by default for existing tenants from the end of December 2026), and Supabase's SMTP settings only take a username and password.
- **Who does what in Azure:** Planfarm's Azure subscription (the ACS resources) is run in-house; an external IT service runs the Microsoft tenant (app registrations, client secrets) and DNS.

**Still open: invite by email (proposed) or a shareable link per business.**
- *Invite by email:* staff type the client's email on Manage businesses. An Edge Function creates the login with Supabase's invite and links it to the business by its new id. The client clicks the emailed link and chooses a password. Public sign-up stays off, so the risk of the `staff-admin` function's `link` under "Safe only while public sign-up is off" never applies, and no new table is needed.
- *Shareable link:* staff copy a link for a business and send it any way they like, e.g. by text. The client signs up with their own email. Better when staff don't know the email, or a farm has several people. But it needs:
  - public sign-up on for the whole project, so anyone can make a login (it sees nothing, through RLS);
  - the fix to `staff-admin`'s `link` first (skip logins without `email_confirmed_at`), email confirmation on, and probably a CAPTCHA;
  - an `invites` table with functions to create and redeem links, and a join page.

  Anyone holding the link joins the business until it expires or is used up.

The stages below assume invite by email. Stages 1–2 and stage 3 can run in parallel, because the local stack catches its own email.

**Stage 1: Azure (in-house and the IT service)**

1. Create an Email Communication Services resource and add a subdomain, e.g. `notify.<domain>`. A subdomain leaves the main domain's SPF and DMARC records (used by Microsoft 365) untouched.
2. The IT service adds the DNS records Azure lists (domain verification, SPF, two DKIM), then click Verify in Azure. If they'd rather use the main domain, the Azure entry goes into its existing SPF record: a second SPF record breaks SPF for all its mail.
3. Create a Communication Services resource with the same data location (e.g. Australia), or the domain can't be connected. Connect the domain.
4. Add the sender, e.g. `no-reply@notify.<domain>`, display name "Planfarm Elevate".
5. The IT service creates an app registration used only for sending (no API permissions) and a client secret for it. Agree when the secret expires and who renews it.
6. Give that app the sending role from Microsoft's ACS SMTP quickstart, on the Communication Services resource only. Optionally create a short SMTP username on that resource.

**Stage 2: Supabase Auth on the hosted project (dashboard)**

7. SMTP settings: host `smtp.azurecomm.net`, port 587, the username from step 6, the client secret as the password, the sender from step 4. The secret lives only there and in a password manager, never in the repo or `.env`.
8. Test delivery before any code: Authentication → Users → send a password recovery to your own login. Check it reaches Outlook and Gmail inboxes, not spam.
9. URL configuration: Site URL = the production address. Redirect URLs: production, `https://*-<team>.vercel.app/**` (previews) and `http://localhost:5173`.
10. Email settings: link expiry 86400 s (24 h; the default 1 h is short for people who check email once a day), minimum password length 8. "Allow new users to sign up" stays off.

**Stage 3: Forgot password and "Choose a password" (code; can ship on its own)**

11. Local stack (`supabase/config.toml`): `site_url = "http://localhost:5173"` and `enable_signup = false`, to match the hosted project. The Invite and Reset password templates go in `supabase/templates/`, wired in with `[auth.email.template.invite]` and `[auth.email.template.recovery]`. The local stack shows sent mail at `http://127.0.0.1:54324`.
12. The templates link to the app, `{{ .RedirectTo }}?token_hash={{ .TokenHash }}&type=invite` (or `recovery`), instead of Supabase's default link. The default link is a one-use GET that mail scanners (e.g. Outlook's) open first, so the client sees "link invalid or expired".
13. Login screen: "Forgot password?" asks for the email and calls `resetPasswordForEmail(email, { redirectTo })` with the app's own address. It always says "If there's a login for that email, a link is on its way", so it doesn't reveal which emails have logins.
14. A "Choose a password" screen, shown when `startSupabaseSession()` finds `token_hash` and `type` in the URL (checked before `currentUser()`).
    - On submit: `verifyOtp({ token_hash, type })`, then `updateUser({ password })`, then remove the token from the URL and `showBusinesses()`.
    - Verifying on submit, not on page load, means a scanner that runs JavaScript still can't use the link up.
    - An expired or used link points to Forgot password.
15. New `Backend` methods, also in `tests/fake-backend.ts`; the new actions in `sessionActions`; tests in `tests/supabase-mode.test.ts` (asking for a link, setting a password, an expired link, passwords that don't match); the README.
16. On the branch's Vercel preview: paste the two templates into the hosted project (Authentication → Emails → Templates; not `config push`, see "Safe only while public sign-up is off"), then test a real reset.

**Stage 4: Invite from Manage businesses (code)**

17. Check on the local stack first: `inviteUserByEmail` works with sign-up off, and sends again to a login that was invited but never accepted.
18. An `invite` action in the existing `staff-admin` Edge Function (`supabase/functions/staff-admin/`, Deno), which already checks the caller and reads logins for `list` and `link`:
    - check the caller is staff (`is_staff()` with the caller's token);
    - with the secret key (Supabase provides it to Edge Functions; never in the browser), invite the email, or if a login already has it, just link that one;
    - insert the `clients` row, doing nothing if it's already there, so running it twice is safe.

    `supabase/functions/` is already outside `tsc` and ESLint. Follow the Edge Function checklist in `supabase/CLAUDE.md`.
19. `admin.ts`: "Link login" becomes "Invite / link" and says which one happened; tests; the README's "Adding a client (staff)" loses the step that creates the user in Supabase.
20. `pnpm supabase functions deploy staff-admin`. Test by inviting a second address of your own from the preview, in a private window: the invite's login replaces the staff session in the browser that opens it.

**Ongoing:**
- The client secret expires (the Azure portal allows two years at most). Then invites and resets stop without warning, and Supabase logs "5.7.57 Client not authenticated". Renew it beforehand and paste the new one into Supabase's SMTP settings.
- New ACS resources start with low sending limits, plenty for this. Microsoft support raises them.

**Maybe later:** "Invited, not accepted yet" with a Resend button on Manage businesses (`staff-admin`'s `list` also returns `email_confirmed_at` and `last_sign_in_at` from the Auth admin API; no migration); "Change password" in the header; deleting a login from the dashboard (`auth.admin.deleteUser` in the same function).
