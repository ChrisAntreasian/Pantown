# Encounters: types & extensibility model

_An encounter is a time-boxed rule overlay on the city: something happens in (or across)
one or more districts for a period, changing what the canvas looks like, what the economy
does, or what players can do._

## 1. Extensibility requirements (the point of this doc)

1. **Adding an encounter must not require rebuilding the app.** Where possible, an
   encounter is: a type + parameters + schedule + target districts. Handlers execute
   generic mechanics (grant, transform, allow-rule, contest) driven by parameters.
2. **Every encounter has:** an id/type, target scope (district / group of districts /
   global), start & end (or trigger), parameters (JSONB), rewards & penalties, visibility
   (public announcement text), and state (scheduled → active → resolved).
3. **Server-side resolution.** Outcomes are computed by the server, never the client.
4. **Auditability.** Admin-initiated encounters (boss events) are fully logged, like all
   privileged actions.
5. **Composability.** Districts can hold one active encounter at a time (MVP); stitched
   district-groups allow multi-district encounters later.

Generic mechanic primitives (so new encounter types reuse these):
`grant` (ink/tokens/perk), `transform` (change district pixels per rules), `allow-rule`
(temporarily relax a default prohibition, e.g. purge), `contest` (two sides accrue
score), `commission` (detect a pattern, pay out), `auction` (pending claim + bid window
with anti-snipe timer extension — also used for real-estate claim conflicts, see
`concept.md` §4a).

## 2. Encounter catalog

### E1. Ink tap  *(faucet encounter — **event-only, NOT in MVP**)*

- **What:** a discoverable tap point (in a district, on a timer, or revealed by an
  objective) that grants ink directly — a way to get colors **without the bank**.
- **Why it matters:** second faucet = players who won't/can't pay bank prices still play;
  creates geography ("where's the tap this week?"); bank rates stay meaningful because tap
  supply is small and scheduled.
- **Open design:** tap yield & frequency; is tapping first-come-first-served (race) or
  per-player quota; can taps be guarded/contested (ties into battles)?
- **MVP status:** concept only — catalogued here so the faucet idea is preserved, but it
  is not built in MVP. The bank remains the sole MVP faucet.

### E2. Boss / god-mode city event  *(admin adversary)*

- **What:** an admin-held adversary ink transforms districts on a schedule — announced in
  advance ("The Bleach Storm hits the East Ward this Friday"), dramatic, telegraphed,
  scheduled, fully audit-logged.
- **Mechanics:** `transform` + `allow-rule` (boss ink may remove player ink during the
  event window only) + `contest` (players can mitigate/counter via objectives?).
- **Design rule:** never arbitrary unilateral edits. Boss events are named, scheduled,
  and have stated stakes.
- **Ink colors:** god-mode/boss ink uses the **reserved black & white** (principle 11 in
  `concept.md`) — player ink can never include them, so the adversary is visually
  unmistakable against the middle-grey canvas.

### E3. PvP color battle  *(player adversary)*

- **What:** two player color-factions contest a district. Score accrues from participation
  (deploying, completing micro-objectives), winner takes district bonuses, loser suffers
  negotiated negative effects.
- **Parameters:** sides (colors), district(s), duration, stakes, penalty severity.
- **Note:** negative effects are a feature — adversarial encounters "could have negative
  effects as well" (design session). Cap severity so losing doesn't feel punitive-to-quit.

### E4. Purge / draw-tax event  *(sanctioned vandalism)*

- **What:** a time-boxed window where removing others' ink is allowed (the only default
  prohibition that lifts). Difficulty lever for later if the meta gets stale.
- **Mechanics:** `allow-rule` scoped to the event window + district(s); optionally taxed
  removal to moderate the pace.

### E5. Objectives & commissions  *(cooperative/puzzle)*

- **What:** designed compositions with reasons, detected at district level:
  - **Recipe districts:** e.g. green + yellow + blue as a circle ⇒ district "builds a
    bank," owners get a benefit.
  - **Rival boundaries:** a line between two players' color zones creates a border effect.
  - **Shape commissions:** "build this shape here" with payout on verification.
- **Mechanics:** `commission` + `grant`. Detection = pattern queries over district pixels.

### E6. (Reserve — ideas to develop later)

- **Home-base arc:** starter ink seeds a new player's home base; single-player objectives
  improve it; drawing ink *from* the base for use elsewhere forfeits its benefits
  (access-vs-benefits tradeoff). Single-player content = onboarding + retention layer.
- **Community consumer bank:** an early *group* objective — players pool tokens into a
  community bank that influences loan interest rates. Governance as a goal; needs rate
  bands + audit + admin oversight against self-dealing.
- Seasonal festivals (multi-district stitched themes; ties to "Golden October"-style
  bank repricing from the old plan).
- Decay/weathering: ink fades if never maintained, creating reclaim/redeploy decisions.
- Ink tap migration: taps move around the city over time, driving exploration.
- District charter/governance: home-base districts vote on local tax or event preferences.

## 3. What "extensible" means concretely (engineering note)

- Encounter definitions live in tables (or config) with a `type` discriminator and JSONB
  parameters — adding a *new instance* of an existing type is pure data.
- Adding a *new type* means: a handler implementing one or more of the generic primitives
  above + a docs entry here. The city app itself never branches on specific encounter
  names.
- Scheduler: encounters transition state on a schedule or trigger; resolution is idempotent
  and replayable (audit + tests).

## 4. Commission pattern spec v1 (shipped in ticket 008)

A `commission` encounter is fully defined by rows in `encounters`; its JSONB `params`
follows a small declarative format (implemented by `commission_progress` /
`resolve_commission` in migration `20261209120700_encounters_commissions.sql`):

```jsonc
{
  "kind": "composition",
  "zones": [                                  // one entry per required region
    { "zone": "nw",                           // nw | ne | sw | se | anywhere
      "min_cells": { "7ac74f": 10 } },       // hex -> count needed in that zone
    { "zone": "anywhere",
      "min_cells": { "ffd23f": 6 } }
  ],
  "reward": { "ink": 300, "tokens": 150 },   // positive integers; never floats
  "payout": "contributors"                   // contributors | owner
}
```

Rules (verified by `docs/tickets/verification/008.sql`):

- **Quadrants** are relative to the target district's size: `x*2 < size` and
  `y*2 < size` define north/west; `anywhere` ignores position. Cells are counted
  from `pixels` only — no client-trusted completion.
- **Matching** is exact minimums: a zone is satisfied when every listed color has
  at least its count in that zone; the commission matches when all zones are
  satisfied. Overbuilding is allowed.
- **Payout** is integer-only and idempotent (`resolved_at` guard): `contributors`
  splits the reward equally among the profiles owning matched-zone pixels (floor
  split, deterministic remainder to lowest ids); `owner` pays the district owner
  (or stays `awaiting_owner` until one exists).
- **Rewards** flow through wallets + `ledger` (`fee_kind = 'commission_reward'`),
  never hard-coded amounts in code.
- **Adding a commission = pure data:** insert a row (type + target districts +
  schedule + params). No code change; the feed, detection, and payout are generic.