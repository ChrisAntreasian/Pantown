# The Faucet — MVP definition

_Defined 2026-12-09 from the design decisions in `concept.md`, `encounters.md`,
`architecture.md`. Everything agreed in design sessions is folded in here._

## 1. MVP goal

A playable loop: **a player signs up, gets starter ink, buys more ink from the bank,
paints pixels into a district of a shared city canvas (paying taxes both ways), earns
rent while that ink stays deployed, completes an objective commission, and can contest
real estate via pending-claim auctions — all from a phone, with an admin able to run a
dramatic black-&-white boss event and tune every rate from a dashboard.**

Success = the loop is fun enough that a handful of real players keep painting for weeks,
and the city image visibly grows.

## 2. In scope

### Platform
- PWA, mobile-first, desktop-compatible. TypeScript everywhere.
- SvelteKit (leaning) + Supabase (Postgres, auth, functions, scheduled jobs).
- All mutation through server-side functions; client never writes directly.

### Accounts & wallets
- Email magic-link auth (agreed Sybil floor).
- Two currencies: **ink** (deployable color units) and **tokens** (settlement).
- Integers only. Append-only ledger; `fee_kind` text column (no enum churn).

### Bank
- Parameter registry: every rate/yield/tax/reserve/window is a tunable row, extensible
  like encounters (principle 13). Admin RPCs + audit log for changes.
- Issuance: starter grant on signup + issuance schedule (objective-driven direction;
  MVP ships schedule table + starter grant; complex schedules are tuning).
- Buy ink at bank prices; mint/burn recorded in ledger.

### World & canvas
- Districts registry; MVP size 64×64 **as a parameter**.
- Pixel storage per cell (color, owner, placement time, version).
- **Per-cell commit RPCs from day one** (live-edit-ready; realtime transport is
  post-MVP phase 1, not MVP).
- Tile-image rendering + district viewer; polled updates (version/ETag).
- Middle-grey base canvas; **black & white reserved for god-mode only** (principle 11).

### Core loop
- Place ink (taxed) · reclaim ink (taxed) · occupancy rules (no overwriting others).
- Rent accrual: scheduled job, treasury-funded, admin-set yield, proportional to
  deployed ink value.

### Home base & onboarding
- Starter ink grant seeds a home-base district at signup.
- Single-player improvement objectives v1 (a small authored set of commissions tied
  to the base).
- Drawing ink from the base forfeits base benefits (logged as a rule; enforcement
  minimal in MVP).

### Claims & real estate
- District/plot claims with pending window; competing claims → auction (bank reserve,
  token bids, anti-snipe timer extension, losers refunded).

### Encounters (one type, end-to-end)
- **Commissions/objectives**: definition table + scheduler + district-level pattern
  detection + `grant` payout. At least one authored commission in MVP.
- **Boss event showcase**: scheduled admin adversary using reserved black/white ink to
  transform a district; announced, audit-logged.

### Admin
- Dashboard: bank parameters, ledger view, audit log, encounter scheduler, boss-event
  trigger. Every admin action audit-logged.

## 3. Explicitly OUT of MVP (queued post-MVP)

| Deferred | Where it lives |
|---|---|
| **Live editing (realtime)** | First post-MVP phase — ticket 011; architecture already supports it |
| Loans w/ interest + collateral | `concept.md` — after core loop is fun |
| PvP color battles | `encounters.md` E3 |
| Ink taps (second faucet) | `encounters.md` E1 — event-only concept |
| Purge/draw-tax events | `encounters.md` E4 |
| P2P ink trading | late, with abuse design |
| Community consumer bank | `encounters.md` E6 |
| Brushes / richer art tools | pixel-by-pixel only in MVP |
| District stitching, decay/weathering | reserve ideas |
| Badge economy multipliers beyond display | badges table exists; multiplier wiring is post-MVP tuning |

## 4. Build order (ticket queue)

| # | Ticket | Phase |
|---|--------|-------|
| 001 | project-scaffold | 0 — foundation |
| 002 | core-db-schema | 1 — foundation (first feature ticket, as requested) |
| 003 | bank-and-wallet-rpcs | 2 — economy |
| 004 | canvas-core | 2 — economy + world |
| 005 | rent-accrual | 2 — economy |
| 006 | home-base-and-onboarding | 3 — player experience |
| 007 | claims-and-auctions | 3 — player experience |
| 008 | encounter-engine-commissions | 4 — encounters |
| 009 | boss-event | 4 — encounters |
| 010 | admin-dashboard | 5 — admin |
| 011 | live-editing-realtime | **post-MVP phase 1** |

005–008 parallelize once their dependencies land.

## 5. What MVP must NOT compromise (locked)

- Server-authoritative everything (no client-trusted amounts or ownership).
- Integer math; ledger as single source of truth.
- Banker controls: no hard-coded rates — parameters or it doesn't ship.
- No vandalism surface beyond the designed boss-event window.
- Mobile-first UI; the canvas must be usable on a phone.