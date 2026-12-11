---
id: 023
title: Per-colour ink balances + banker-set colour names — schema/RPC/UI foundation for the jars
status: done
created: 2026-12-11
depends-on: [021]
user-gated: false
---

# Per-colour ink balances + banker-set colour names

## Brief
Decision locked 2026-12-11 (user, option b): players own ink **per colour**;
and (user, same day) **when the banker mints a colour they can also set its
name**. Today `wallets` is a single fungible `ink` integer, so
`admin_issue_ink`'s colour picker is ledger metadata only (CR major, PR #2).
This ticket adds per-colour balances, a banker-editable colour-name registry,
and the bank-panel UI for both, so ticket 020's jars and the pixel tooltips
sit on real data. "Finished" = balances exist, issuance credits them, names
are settable from the bank panel and readable by the app, gates green.

**Scope decision (manager, 2026-12-11):** this ticket is the FOUNDATION only.
Placement keeps spending fungible `wallets.ink` exactly as ticket 021 built it.
Switching placement to spend per-colour ink is a phase-2 economy change
(flagged in Out of scope) — do not destabilise the live economy in this ticket.

## Context (measured)
- `supabase/migrations/20261209120000_core_schema.sql:41-46` — `wallets`
  holds `ink integer` + `tokens integer`, both `check >= 0`.
- `admin_issue_ink` (PR #2 branch, migration
  `20261210120000_district_economics.sql:903+`) credits fungible `ink`;
  colour goes into the ledger note + `admin_audit_log` description only.
- Jars design (`docs/design/ui-and-map-direction.md` §on jars): jar fill % =
  deployed / total per colour; total = 0 must render empty (no div-by-zero).
- Concept principle: ink is the scarce asset; colours are the medium.

## Task
1. **Migration** (append-only, new file, e.g.
   `supabase/migrations/20261211130000_per_colour_ink.sql`):
   a. `public.wallet_ink (profile_id uuid fk profiles, color_hex text
      check matches ^[0-9A-Fa-f]{6}$, amount integer check >= 0,
      primary key (profile_id, color_hex))`.
   b. Read helper `public.wallet_ink_balances(p_profile_id uuid)` →
      jsonb map `{color: amount}`; `security definer`, fixed `search_path`,
      identity-bound like 003/021 RPCs (caller may only read their own;
      service_role exempt). Revoke from `public`; grant `authenticated`,
      `service_role` only.
   c. `admin_issue_ink` (create or replace, keeping PR #2's signature and
      guards): additionally upsert-credit `wallet_ink` for the issued colour;
      keep the fungible `ink` credit + ledger + audit rows unchanged (the
      fungible column stays the spendable balance — see Scope decision).
      Ledger row note must state the colour grant explicitly.
   c2. **Colour-name registry** (user requirement 2026-12-11): new table
      `public.colour_names (color_hex text pk check matches the same hex
      regex, name text not null check char_length(name) between 1 and 64,
      set_by uuid fk profiles, updated_at timestamptz default now())`.
      Global (not per-profile) — names serve tooltips and jar labels for
      everyone. Public read (harmless game data, like district names);
      writes ONLY via admin RPC.
   c3. `admin_issue_ink` gains an optional `p_color_name text` parameter:
      when present, validate non-empty and ≤64 chars, and upsert
      `colour_names` (last banker write wins; audit row records the name).
      When absent, an existing registry entry is untouched.
   d. Ledger/audit: no schema change needed; keep amounts positive-integer.
2. **Server:** extend the admin issue-ink route to accept optional
   `color_name` in the body (validate presence/length server-side too);
   add a small public read path for the registry (e.g. include names in the
   existing district-state or me response, or a `/api/colour-names` GET —
   worker's choice, keep minimal, document in report). No new write routes.
3. **Bank-panel UI** (the Bank tab shipped by ticket 021): the ink-issuance
   form gains an optional **Colour name** text input next to the colour
   picker (placeholder e.g. "Sunset Yellow"); submit sends `color_name`.
   Show the current registry name for the picked colour when one exists.
4. **Jars-ready read:** ensure `wallet_ink_balances` is callable from the
   session path 020 will use (document the call shape in the report).
5. **Tests:** vitest or SQL-level check that issuance credits the right
   colour row and never a negative; unknown-colour read returns `{}`;
   name upsert replaces, empty/oversized names rejected.

## Acceptance criteria
- `supabase db reset` clean with the new migration.
- `npm run check` 0 errors; `npm test` all pass.
- Demonstration in the report: issue 100 red named "Sunset" to a test
  profile → `wallet_ink_balances` shows the credit AND `colour_names` has
  `ffff00-ish → Sunset`; re-issue same colour without a name → registry
  entry untouched; re-issue with "Ember" → replaced. Fungible ink unchanged
  by the new table (both credits visible in ledger/audit).
- push → CI green.

## Constraints
- Server-authoritative; integer money; ledger append-only and source of truth.
- Do NOT change `place_pixel`/`reclaim_pixel`/`accrue_rent` spend logic.
- Do NOT touch PR #2/#4 files beyond the `admin_issue_ink` create-or-replace
  (this ticket branches AFTER 021 merges, so its migration is present).
- Grants hygiene per ticket 014: no anon EXECUTE anywhere new.
- If PR #2 has not merged when you start, STOP and report blocked — this
  ticket's migration replaces a function defined on that branch.

## Out of scope
- Placement/reclaim spending per-colour ink (phase-2 economy switch; write a
  follow-up ticket after playtest data).
- The jars UI itself (ticket 020) — this ticket only provides the data.
- Colour-property tooltips, hex map work (018/019).

## Report — 2026-12-11

**status: done** — per-colour balances (`wallet_ink`), banker-set colour-name
registry (`colour_names`), extended `admin_issue_ink` (+`p_color_name`),
`wallet_ink_balances` read helper, `/api/colour-names` public read, and the
bank-panel Colour-name input all landed; gates green; demo criteria proven
against the live local stack.

### What shipped

- **Migration `20261211130000_per_colour_ink.sql`** (append-only):
  - `public.wallet_ink (profile_id, color_hex, amount)` PK `(profile_id,
    color_hex)`, hex-regex CHECK, `amount >= 0` CHECK; RLS own-row read
    (mirrors `wallets_own_read`), no write policies.
  - `public.wallet_ink_balances(p_profile_id)` → jsonb `{color: amount}`;
    `security definer`, `set search_path = public, pg_temp`, identity-bound
    (003 pattern: signed-in callers read only their own; `auth.uid() NULL`
    service contexts exempt). Grants: authenticated + service_role only;
    revoked from public/anon (014 hygiene — verified anon gets 42501).
  - `public.colour_names (color_hex pk, name 1–64, set_by, updated_at)`;
    global, RLS public-read for anon+authenticated (like district names);
    writes only via the RPC (no write policies). `set_by` made NOT NULL —
    every write path is an admin RPC, so the banker is always recorded.
  - `admin_issue_ink` create-or-replace: PR #2 guards kept verbatim; ADDS
    upsert-credit to `wallet_ink` (stored LOWERCASE so `FF0000`/`ff0000` can
    never split rows), optional `p_color_name` validated (trim, 1–64) BEFORE
    any mutation, registry upsert (last banker write wins; absent name leaves
    the entry untouched), ledger note now `banker issued N ink of colour
    <hex> named "<name>"`, audit description records the name. Fungible
    `wallets.ink` credit + ledger + audit behaviour unchanged (scope
decision: placement still spends fungible ink).
- **Server:** `POST /api/admin/issue-ink` accepts optional `color_name`
  (server-side mirror of the RPC guard: string, non-empty after trim, ≤64).
  New `GET /api/colour-names` — the minimal public read path (worker's
  choice: dedicated route; returns `[{color_hex, name, updated_at}]` via the
  service-key `sbFetch`, same idiom as `/api/districts`). No new write routes.
- **Bank panel:** `IssueInk.svelte` gains an optional **Colour name** input
  (placeholder "Sunset Yellow", maxlength 64) next to the colour fields, and
  shows the current registry name for the picked colour ("current name for
  #ff2d2d: Ember") loaded from `/api/colour-names`. Submit sends `color_name`.
- **Tests:** 5 new vitest cases in `src/lib/server/routes.test.ts` (issue-ink
  401 when signed out; `p_color_name: null` when absent; trimmed name reaches
  the RPC; empty/oversized/non-string names → 400 with no RPC call) plus a
  full SQL-level verification script **`docs/tickets/verification/023.sql`**
  (7 checks: grants incl. old-signature-dropped; the Sunset demo; nameless
  re-issue + case normalisation; rename replace; invalid-name rejection with
  no partial mutation; negative amounts impossible at guard AND table CHECK;
  `{}` for unknown profile, identity binding, RLS scoping). Also fixed the
  shared `stubIsAdmin` mock to return a fresh `Response` per call (a Response
  body can only be read once).

### Demonstration (acceptance criterion — live stack, after `db reset`)

`docs/tickets/verification/023.sql` runs the exact scenario end-to-end and
prints OK for each step:

1. issue **100 red `ff0000` named "Sunset"** → `wallet_ink_balances` =
   `{"ff0000": 100}`, `colour_names` = `ff0000 → Sunset` (set_by = the
   banker), fungible `wallets.ink` +100, ledger note `banker issued 100 ink
   of colour ff0000 named "Sunset"`, audit row records the name.
2. re-issue **50 `FF0000` without a name** → balances `{"ff0000": 150}` (one
   row — uppercase normalised), registry entry untouched (same name AND same
   `updated_at`).
3. re-issue 1 with **"Ember"** → registry replaced (`ff0000 → Ember`,
   set_by updated); RPC response carries `color_name: "Ember"`.
4. Fungible column unchanged by the new table: both credits visible in
   ledger/audit; negative amounts refused (guard + CHECK).

### Jars-ready read (task 4) — call shape for ticket 020

`rpc('wallet_ink_balances', { p_profile_id: <session user id> })` with the
**user's access token** (the 013 session path, e.g. `userRpc` in
`src/lib/server/session.ts`): `auth.uid()` is the caller, so own-profile reads
pass and return a plain `{color_hex: amount}` map — `{}` when the profile has
no per-colour rows (jar fill % = deployed/total; total = 0 ⇒ no row ⇒ render
empty, no div-by-zero). Reading another profile returns
`{success:false, error:'forbidden'}`; anon has no EXECUTE at all.

### Gates run

- `npm run check` — **0 errors, 0 warnings**.
- `npm test` — **126/126 passed** (10 files; 5 new).
- `supabase db reset` — clean, all 17 migrations applied including the new one.
- `docs/tickets/verification/023.sql` — **ALL CHECKS PASSED** (7/7).
- PostgREST smoke: anon REST read of `colour_names` → 200 `[]`; anon RPC call
  of `wallet_ink_balances` → 42501 permission denied (no anon EXECUTE).

### Divergences / notes

- Adding `p_color_name` required `drop function` of the 5-arg signature
  (`create or replace` cannot add parameters); the new 6-arg signature keeps
  both `p_note` and `p_color_name` defaulted, so existing named-arg callers
  are unaffected. The verification script asserts the old signature is gone.
- Storage convention: all writers lowercase the hex before storing/checking
  (input validation still accepts mixed case, matching PR #2).
- Verification-script gotcha found while testing (worth knowing for future
  scripts): `request.jwt.claims` set via `set_config` survives `reset role`,
  so superuser reads after a session-path block must clear the claims first;
  023.sql does this explicitly.
- CI could not be observed from here (no remote push watched); acceptance's
  "CI green" follows the push — branch pushed, CI to be watched on the PR.

### Commits

- `f374fbf` — implementation + tests + verification script (this branch).