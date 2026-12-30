# Concept: Ink City

_Working name. Design document — captures decisions from the design sessions and flags what's still open._

## 1. Elevator pitch

A large canvas becomes a living city image. Players don't own specific hexes or pixels —
they own **quantities of color (ink)**. A **central bank** issues ink and tokens, sets
availability and rates, and taxes activity. Players deploy ink into **districts** of the
canvas, reclaim it when they want it back, and earn income while their deployed ink is
part of the city. Periodic **encounters** — objectives, battles, boss events — keep the
image changing and give spending meaning.

## 2. Core principles (agreed)

1. **Ink is fungible.** You own N units of color X, not pixel (x, y). Deployment places
   units into the canvas; reclamation takes them back.
2. **The bank is the only faucet.** Players cannot mint ink or tokens themselves. The bank
   issues colors, sets availability, and sets rates (buy price, rent yield, loan interest).
   All bank parameters are admin-controlled and tunable.
3. **No vandalism by default.** Nobody can remove or overwrite another player's ink.
   Only the bank, admin adversary events, and special event windows change that.
   Interference with the image is part of *designed* encounters, not ambient griefing.
4. **Taxing both sides forces care.** Placing ink costs tax; reclaiming costs tax. Players
   weigh decisions in both directions. (Balance rule: combined tax yield must stay below
   what deployed-ink rent pays over a reasonable horizon, or deploying is a guaranteed
   loss.)
5. **Deployed ink earns rent.** Ink that stays deployed as part of the city image slowly
   earns income. This makes the city self-sustaining: players want the image to keep
   improving because their investment rides on it.
6. **Districts scale with players.** MVP district size is 64×64. District count (and later
   district size) grows with the player base. Districts are the unit for home bases,
   objectives, battles, and boss events. Districts can be stitched together into larger
   areas during events.
7. **Events are data, not code.** Any encounter type must be introducible by configuration
   (parameters + schedule) where possible, without rebuilding the app. See
   [`encounters.md`](encounters.md).
8. **Badges persist as modifiers.** The badge system from the Color Registry carries over
   conceptually: badges act as economy multipliers (rent %, loan interest, tax discounts)
   and reputation, never as raw power.
9. **Home bases.** Players start with **starter ink** to seed a home base district — a
   place for identity, badge display, and perks. Single-player objectives improve the base.
   Ink can be drawn *from* the base for use elsewhere, but doing so forfeits the base's
   benefits (access vs. benefits tradeoff).
10. **Integer economy.** All amounts are integers. No fractions anywhere. Cleanup lesson
    from the Color Registry: one type for money, enforced in the schema.
11. **Reserved colors & canvas tone.** Black and white are reserved for the banker/god-mode
    adversary ink — player ink never includes them. The canvas base tone is **middle grey**,
    so empty space reads as "city waiting," not "void."
12. **Issuance is objective-driven.** The bank releases different ink at different times,
    tied to objectives/events — issuance is a schedule, not a constant. New players get a
    **starter grant** sized to begin playing without frustration, with enough challenge to
    matter (a bank parameter, tunable).
13. **Banker controls are extensible** — the same way encounters are: parameters live in a
    registry/table with categories, so new knobs are data, never code changes.

## 3. The economy loop

### Faucets (money/ink entering the economy)

| Faucet | Notes |
|---|---|
| Bank sale of ink | Primary. Players buy ink units at bank-set prices (rarity/tier-based). |
| Bank issuance of tokens | Tokens are the repayment/settlement currency; issued via bank (loans, rewards). |
| **Ink taps** | Discoverable/event sources of ink outside the bank. **Event-only concept — not MVP** (see `encounters.md` E1). |
| Rent on deployed ink | Income faucet, paid by the bank/pool for ink staying deployed. Slow trickle, not a firehose. |
| Objective/bonus rewards | Non-monetary first; monetary where tuned. |

### Sinks (money/ink leaving the economy)

| Sink | Notes |
|---|---|
| Place tax | Paid when deploying ink to the canvas. |
| Reclaim tax | Paid when taking ink back. |
| Loan interest | Repaid in tokens; excess interest is a sink. |
| Event costs | Entry fees / battle wagers (later). |

### Balance target

Sink yield ≥ faucet yield over any tuning window, with rent being the only faucet players
can *grow* passively. All rates live in a bank-parameters table, admin-tunable without
deploys.

## 4. Canvas & districts

- The world is a registry of **districts**. MVP: 64×64 pixel districts.
- Each pixel holds: color (or empty), owning player reference, placement time, event state.
- Rendering must be tiled (see `architecture.md`) — never a single giant DOM/SVG.
- **Scaling:** add districts as the player base grows; revisit district size later.
  Do **not** hard-code 64 anywhere — it's a world parameter.
- Districts have identity: name, zone type (residential/home-base, public, arena, etc.),
  active encounter state (see `encounters.md`).

## 4a. Claims & collision resolution (agreed direction)

Two distinct conflict classes, resolved differently:

1. **Pixel placement collisions** — resolved atomically by the server. Overwriting
   others' ink is forbidden (principle 3), so simultaneous deploys to the same cell simply
   resolve by transaction order: first commit wins; the second actor is told "cell
   occupied," their ink is untouched, and their placement tax is refunded. No auction,
   no dispute surface.
2. **Real-estate claims** (districts / plots / home bases) — **pending window + auction**:
   - A claim enters a *pending* state for a window (suggest hours, not minutes — contested
     assets need time to attract bids).
   - If a competing claim arrives during the window, the plot goes to **auction**:
     - bank-set reserve price, bids in tokens
     - **anti-snipe rule:** each new bid extends the timer (e.g. +10 min)
     - winner pays and takes the plot; losers' claims refund
     - auction proceeds are a bank-controlled sink / faucet knob
   - This makes auctions the *conflict-resolution mechanism*, not a speculative feature.

Adds `auction` to the generic encounter/economy primitives (see `encounters.md` §3).

## 5. Adversarial layer & admin adversary

- **Admin adversary ("boss" ink):** an admin-held special ink that transforms district
  content on a schedule. Designed to feel like a boss event: announced in advance,
  dramatic, telegraphed, and **fully audit-logged**. Never arbitrary unilateral edits —
  scheduled, named events only.
- **PvP color battles:** two player color-factions contest a district; stakes and effects
  are encounter parameters (winner bonuses, loser penalties — negative effects are legal
  and expected in encounters).
- **Purge/draw-tax event:** a time-boxed window where removing others' ink is allowed
  (the only sanctioned vandalism). Optional difficulty lever, introduced later if the
  economy or meta gets stale.

## 6. Objectives & adjacency

Adjacency matters only with **reason** — objectives are designed compositions, not
generic "touch two colors" noise. Examples from design session:

- **Recipe districts:** green + yellow + blue arranged as a circle ⇒ the district
  "builds a bank" and its owners get a benefit.
- **Rival boundaries:** a line of district between two players controlling different
  colors creates a border effect (both sides get something, or a contested-zone mechanic).
- **Shape commissions:** "make this shape in this district" with a reward on completion.

Objective detection runs at district level (cheap queries, verifiable patterns).

## 7. The long arc

Over months the districts aggregate into a **city image** that grows and changes:
players who spend ink get the image elements they create; adversarial encounters leave
scars and transformations; boss events reshape neighborhoods. The city is the persistent
artifact; the economy is what makes people invest in it.

## 8. What carries over from the Color Registry (patterns only)

- Transaction ledger as the single source of truth; every movement is a row.
- `fee_kind` text column instead of enum migrations.
- Integer amounts; `CHECK (amount > 0)` style constraints.
- Server-enforced privileged operations; client checks are UX only.
- Admin audit log for every privileged/admin action.
- Badge tables → economy multipliers.
- Bank parameters live in a tunable table, not code.

## 9. Decision log & open questions

**Decided (design sessions):**

- **Two currencies: agreed.** Ink = deployable color units; tokens = settlement currency
  (loans, rewards, auctions).
- **Mobile-first, desktop-compatible: agreed.**
- **MVP art tooling: pixel-by-pixel: agreed.** Palette picker + single-cell painting is
  enough; brushes later if ever.
- **P2P ink trading: yes, but late** — ships after the core loop, with its own abuse
  design (trade limits, audit, possibly tax on transfers).
- **Home base model: starter ink + single-player improvement objectives** (see principle 9).
- **Hosting: cheapest-start wins, no provider lock-in.** Start on a free tier (e.g.
  Supabase), keep all SQL portable so a move is cheap.
- **Account model: agreed** — email magic-link accounts (intermediate Sybil step) +
  economic self-defense (rent proportional to deployed ink value; Sybil accounts must buy
  ink at real cost first; per-account rate limits later if needed).
- **Rent payer: agreed (working proposal)** — rent paid from bank treasury at an
  admin-set yield; the tax-funded pool starts as the refund/bonus fund. Taxes can't starve
  rent; rent can't outrun taxes. Revisit volumes later; candidate future milestone: the
  community bank becomes the rent payer.
- **Community consumer bank: agreed as an early group objective** — pooled tokens,
  player-influenced interest rates within rate bands, audit-logged, admin oversight.
- **Name: settled — "Pantown"** is the product name ("pan" + plane); the repository
  directory remains `inkcity`. "The Faucet" is the original working name in early
  history and design discussions.
- **Live editing: wanted, included early.** "Building together now" energy is what keeps
  interest in a game with essentially no graphics. MVP may ship without it, but it is a
  committed near-term feature and the architecture must not block it (per-cell commit RPCs
  from day one, so adding live = adding realtime transport, not a redesign). See
  `architecture.md` §B.
- **Black & white reserved for banker/god mode; canvas base = middle grey** (principle 11).
- **Issuance schedule tied to objectives; starter grant for new players** (principle 12).
- **Banker-controls extensibility** (principle 13).
- **Banker controls:** every remaining tuning number (rates, yields, tax %, reserve
  prices, auction window length, tap yields) is a **bank parameter** — admin-adjustable,
  never hard-coded, never decided in advance in design docs.

**Still open:**

- **Ink rate / pacing defaults** — direction agreed (objective-driven issuance, starter
  grant); the concrete starting numbers are bank parameters to tune during playtesting.
- **Tile granularity** — one tile = one district vs sub-district tiles (perf spike item).
- **Live-editing phase placement** — MVP-adjacent early phase vs MVP itself (Chris: ok to
  miss MVP, but include it early).