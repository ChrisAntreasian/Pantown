# Pantown Current Status

This file is a short orientation for current contributors and agents. It supplements,
but does not replace, the design documents.

**Last verified:** 2026-12-29 against `main` at merge commit `b98bd09`.

## State

Pantown is a pre-alpha conceptual implementation of the MVP loop. It is usable locally,
but has not had recorded playtest outcomes or a production deployment.

The core loop is implemented:

- Magic-link sign-in and session-bound player/admin identity
- Starter ink, wallet and ledger, bank purchases, per-district economics
- District pixels, place/reclaim taxes, rent accrual, and per-colour balances
- Home bases, starter objectives, claims, auctions, and commission encounters
- Admin-scheduled boss encounters and a banker/admin dashboard
- Hex-plane navigation, district/edit modes, soft-edit commits, favorites, and jars
- District-scoped Supabase Realtime with polling fallback

The main implementation evidence is the ticket reports in
[`docs/tickets/`](tickets/) and the merge reviews in
[`docs/reviews/`](reviews/). `main` and GitHub `origin/main` are the source of truth
for delivered behavior; ticket/frontmatter state is historical but normally accurate.

## Feature maturity

| Area | State | Important boundary |
|---|---|---|
| Economy core | Implemented | Integer ledger and server RPCs are authoritative |
| Canvas / hex map | Implemented locally | Browser/mobile smoke remains worth repeating |
| Live editing | Implemented | Verified in clients plus unit/realtime protocol tests; not yet verified across real browsers/PWA/mobile |
| Per-colour ink | Balance infrastructure implemented | Placement/reclaim still spend fungible wallet ink, not colour-specific amounts |
| Loans | Design brief only | No implementation ticket |
| PvP battles | Design concept only | No implementation ticket |
| Community bank | Design concept only | No implementation ticket |
| Ink taps | Design concept only | Event-only; excluded from MVP |
| Brush tools / district stitching / decay | Design concept only | Not implemented |

## Current workflow

- Start: [`README.md`](../README.md)
- Working rules: [`AGENTS.md`](../AGENTS.md)
- MVP scope: [`docs/design/mvp.md`](design/mvp.md)
- Core principles: [`docs/design/concept.md`](design/concept.md)
- Architecture: [`docs/design/architecture.md`](design/architecture.md)
- UI direction: [`docs/design/ui-and-map-direction.md`](design/ui-and-map-direction.md)
- Local playtest protocol: [`docs/design/playtest-runbook.md`](design/playtest-runbook.md)

Validation commands:

```sh
npm run check
npm test
```

For database work, use `npx supabase db reset` locally and run the relevant
verification SQL under [`docs/tickets/verification/`](tickets/verification/).

## Known gaps before trust or production use

- No recorded playtest findings or economy tuning decisions yet
- No real two-browser/PWA/mobile live-editing smoke in the browser
- No production deployment, monitoring, backup, or rollback runbook
- No GitHub Actions deployment workflow
- No evidence of real player demand or sustained economy balance

Do not represent the app as production-ready or as a completed economy. It is an
implementation and playtest toy until these gaps are closed.
