---
id: 023
title: Per-colour ink balances + banker-set colour names — schema/RPC/UI foundation for the jars
status: open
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