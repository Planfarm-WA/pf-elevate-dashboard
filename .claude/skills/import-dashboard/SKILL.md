---
name: import-dashboard
description: How `pnpm import-dashboard` loads a client's export file into one business, and the export → rows mapping rules. Use before running an import, or before changing scripts/import-dashboard.ts, src/adapters.ts (parseExportFile, exportToRows) or src/importer.ts.
---

# Importing export files (`pnpm import-dashboard`)

`scripts/import-dashboard.ts` loads one export file into one business. The README has the commands for users.

- **Sign-in and access.** It signs in with a staff login (`PF_STAFF_EMAIL` / `PF_STAFF_PASSWORD`) through supabase-js (`VITE_SUPABASE_URL` / `VITE_SUPABASE_PUBLISHABLE_KEY`, the same names the app will use). RLS applies: staff can import into any business, a client only into their own.
- **Finding the business.** By exact name (it must match exactly one) or by id.
- **Order of work.** `parseExportFile()` checks the whole file first, so a bad file changes nothing. `importDashboard()` then writes table by table.
- **No transaction.** supabase-js sends each insert and delete as its own request, so a failure midway leaves a partial import. The script then says which table it stopped at. Re-running fixes it, because an import replaces data.
- **What's replaced** matches the app's `importData()`: the blueprint and its lists always; `periods120`, `rounds` and `sessions` only if the file has them (otherwise kept); both queues always.
- **Mapping rules** (`exportToRows()` in `src/adapters.ts`):
  - The 3-year text is split on blank lines, trimmed, and empty items dropped *before* `threeyearDone` is indexed, matching `renderThreeYearTargets()`.
  - The `OPPORTUNITY:` prefix becomes `issues.kind` and is removed from the text.
  - `is_current` goes only on the *last* period or round marked current, because the unique index allows one per business.
  - The queues get `created_at` 1 ms apart to keep their order.
  - The JSON's numeric ids are dropped, and array position becomes `sort_order`.
