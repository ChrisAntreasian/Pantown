# CR — PR #5 / ticket 023: per-colour ink balances + banker-set colour names

**Diff:** `main...ticket/023-per-colour-ink` — 8 files, +921/−17.
**Gates (re-verified by manager):** `npm run check` 0 errors; `npm test` 126/126; worker demonstrated the Sunset/Ember rename flow against the live local stack (SQL script `docs/tickets/verification/023.sql`, 7 checks).

## Summary
Foundation for decision (b): `wallet_ink` per-colour balances (RLS own-read,
`amount >= 0` + hex-regex CHECKs), identity-bound `wallet_ink_balances` read
helper, global `colour_names` registry (public read, writes only via admin
RPC), `admin_issue_ink` extended with optional `p_color_name` (validated
before any mutation; colours stored lowercase so `FF0000`/`ff0000` can't split
rows), `GET /api/colour-names` public read, and a Colour-name input in the
bank panel's issuance form that shows the current registry name for the
picked colour. Fungible `wallets.ink` behaviour deliberately unchanged
(scope decision: placement still spends fungible ink; the per-colour *spend*
switch is a phase-2 follow-up).

## Comment-artifact pre-pass
7 flagged: 4–8-line file headers citing "tickets 021, 023" (`IssueInk.svelte`,
`issue-ink` route, `colour-names` route) plus one-line ticket refs. Cleanup
candidate — not run.

## Findings

| Severity | Where | Issue | Suggested fix |
|---|---|---|---|
| nit | `colour_names` RLS | Public read granted to `anon` + `authenticated` — intended (jar labels/tooltips are world info, same class as district names), just noting the surface | none needed |
| nit | `/api/colour-names` | Service-key read of a public table; no limit param (registry is small and banker-curated) | add a limit if the registry ever grows unbounded |
| nit | pre-pass artifacts | 7 flagged header blocks | cleanup pass (same batch as 018's) |

**Checked and clean:** `wallet_ink_balances` follows the 003 identity-binding
pattern (signed-in callers read only their own; service contexts exempt) with
fixed `search_path`; execute revoked from `public`/`anon` (worker verified
anon gets 42501); `admin_issue_ink` keeps every PR #2 guard verbatim and
validates the name (trim, 1–64) **before** any mutation — no partial-write
path; new route tests cover 401-when-signed-out, absent-name null, trimmed
name passthrough, and empty/oversized/non-string → 400 with no RPC call; the
shared `stubIsAdmin` mock fix (fresh `Response` per call) is a legitimate
test-harness correction, noted in the report. No secrets, no new write
routes, no client-trusted values.

## Verdict
**Ready to merge.** Cleanest of the batch — no minors, only nits.