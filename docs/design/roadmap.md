# Roadmap — directions beyond MVP

_Drafted 2026-12-09. **Direction, not contract.** Phase order and contents will be
revisited after MVP playtest feedback; nothing here is committed work. Tickets are only
written when a phase is actually picked up._

## Phase map (current thinking)

### MVP (tickets 001–010)
See `mvp.md`. The playable loop: ink economy, canvas, rent, home base, claims/auctions,
commissions, boss event, admin dashboard.

### Phase 1 — Live editing (ticket 011, already queued)
Realtime tile broadcast over the per-cell commit RPCs. The "building together now" energy.
Committed early regardless of MVP feedback — it's the game's soul.

### Phase 2 — Debt & leverage: loans
Borrow tokens against ink collateral; interest is a sink; default reclaims deployed ink.
Gentle rates, bank-controlled (design note in `concept.md` §9). Likely the first
*economy-deepening* phase — but only if MVP shows players want more stakes than rent.

### Phase 3 — Adversarial play: PvP color battles
Two color-factions contest a district (`encounters.md` E3). Needs the encounter engine
(proven in MVP) + enough players to field factions. Negative effects are a feature, capped.

### Phase 4 — Governance: community consumer bank
Players pool tokens; influence interest rates within bands (`encounters.md` E6). Likely
pairs with Phase 2 (loans need rates worth governing) — order may flip depending on MVP.

### Phase 5 — New faucets & challenges
Ink taps (E1, event-only faucet), purge/draw-tax events (E4), seasonal festivals,
district stitching. These are the *difficulty and variety* knobs — introduced when the
base loop is stable and the city needs new drama.

### Phase 6 — Depth & polish
Badge economy multipliers, P2P ink trading (with abuse design), decay/weathering,
home-base benefit mechanics, richer art tools (brushes), analytics/public city stats.

## Rules for this roadmap

1. **Re-rank after every MVP milestone review.** Feedback beats planning.
2. **No tickets beyond 011 until MVP is playable.** This doc is the only artifact.
3. **Each phase must justify itself against the MVP loop** — if a phase doesn't make the
   core loop more fun, it waits.
4. Banker controls stay extensible throughout: new phases add parameter rows, not code
   forks (principle 13).