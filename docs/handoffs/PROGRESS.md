# Progress log — The Faucet

- **2026-12-09 — ticket 001 (scaffold): done.** SvelteKit + TS (strict, Svelte 5 runes)
  PWA skeleton at repo root; placeholder page at `/`; vitest smoke test; CI workflow
  written (cannot run — no remote yet); `supabase init` (CLI v3, `config.jsonc`, ports
  shifted to 554xx to coexist with Colors/hazards stacks); `supabase start` verified;
  AGENTS.md + README updated. Commit `7e56e39` on `main`. Next: ticket 002 (core DB schema).
- **2026-12-09 — ticket 002 (core DB schema): done.** Two migrations: core schema
  (profiles, wallets, append-only ledger w/ positive amounts + debit/credit direction,
  bank_parameters, issuance_schedule, districts, pixels, claims, auctions, encounters,
  admin_audit_log) + seeds (10 placeholder bank params, MVP Plaza 64×64 middle-grey
  district). RLS is SELECT-only everywhere; no client writes (verified live + via
  catalog). `docs/tickets/verification/002.sql`: 23 checks, clean after `db reset`.
  Commits `dc1d117`, `151b1fe` on `main`. Next: ticket 003 (bank-and-wallet RPCs).
- **2026-12-09 — ticket 003 (bank & wallet RPCs): done.** `20261209120200_bank_wallet_functions.sql`:
  onboard trigger on profiles (idempotent starter grant), atomic `buy_ink` (ledger-backed,
  bank-price parameter), RLS-scoped invoker reads (`get_wallet`/`get_ledger`), audited
  `admin_set_parameter` (in-SQL is_admin check), `compute_tax` helper — all integer math, all
  rates from `bank_parameters`. Fixed from interrupted partial work: CASE/raise syntax error,
  bad format() specifier, and a real grants leak (Supabase default privileges gave anon EXECUTE;
  now revoked per role) plus auth.uid() identity binding on buy_ink/admin_set_parameter.
  `docs/tickets/verification/003.sql` passes clean after `db reset`; `npm run check` 0 errors.
  Commits on `main` (see git log). Next: ticket 004 (tile renderer / placement).
