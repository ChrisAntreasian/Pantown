---
id: 023
title: Per-colour ink balances — schema + RPC foundation for the jars (decision: option b)
status: open
created: 2026-12-11
depends-on: [021]
user-gated: false
---

# Per-colour ink balances — schema + RPC foundation for the jars

## Brief
Decision locked 2026-12-11 (user, option b): players own ink **per colour**.
Today `wallets` is a single fungible `ink` integer, so `admin_issue_ink`'s
colour picker is ledger metadata only (CR major, PR #2). This ticket adds a
per-colour balance table + RPCs so ticket 020's jars (deployed/total per
colour) sit on real data. "Finished" = balances exist, issuance credits them,
jars-ready read RPC returns per-colour totals, gates green.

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
   d. Ledger/audit: no schema change needed; keep amounts positive-integer.
2. **Server:** extend the admin issue-ink route only if the response should
   echo the new balance (optional, keep minimal). No new write routes.
3. **Jars-ready read:** ensure `wallet_ink_balances` is callable from the
   session path 020 will use (document the call shape in the report).
4. **Tests:** vitest or SQL-level check that issuance credits the right
   colour row and never a negative; unknown-colour read returns `{}`.

## Acceptance criteria
- `supabase db reset` clean with the new migration.
- `npm run check` 0 errors; `npm test` all pass.
- Demonstration in the report: issue 100 red to a test profile →
  `wallet_ink_balances` shows `{ff0000-ish: 100}`; fungible ink unchanged by
  the new table (both credits visible in ledger/audit).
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