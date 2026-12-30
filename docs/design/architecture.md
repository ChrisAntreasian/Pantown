# Architecture discussion (pre-build)

_Status: discussion document. Nothing here is decided except what's marked **agreed**._

## 0. Framing

- This is a **new application** (`Sites/inkcity`), not a retrofit of the Color Registry.
- **Not bound to any framework.** Constraints that *are* real: the game must be broadly
  accessible (more players ⇒ better city image), cheap to run at small scale, and able to
  render/edit a growing canvas without melting phones.
- The City Registry patterns carry over as *discipline* (ledger, audit, server-enforced
  rules), not as code.

## 1. Decision axes

### A. Canvas rendering  *(the defining technical problem)*

A persistent, ever-growing pixel canvas is the core artifact. Options:

| Approach | Pros | Cons |
|---|---|---|
| DOM/SVG per pixel | trivial | dies past ~10k pixels. **Rejected.** |
| **Raster tiles (recommended)** | districts = tiles; standard map-tech; caches beautifully; works on phones | needs a tiling pipeline |
| WebGL canvas | fastest, prettiest effects | more complexity; overkill for MVP |

**Recommendation:** server stores district pixel data; client renders **tile images**
(one tile = one district or a fraction of one). Tiles are immutable-ish artifacts —
regenerate on change, cache aggressively (CDN-friendly). Interaction = "act on district"
(pick color, pick cells/brush, commit), *not* freehand live drawing at MVP.

### B. Interaction model — OPEN: live editing vs act-on-cooldown

Original lean was r/place-style: act on a cooldown, watch a mostly-static image. Chris
wants to revisit — **live editing is architecturally supported** and the no-vandalism
rule doesn't actually forbid it (occupancy checks still resolve conflicts atomically).
The real differences:

| | Act-on-cooldown | Live editing |
|---|---|---|
| Commit model | batched commits, validated server-side | each cell paint commits instantly via RPC |
| Pacing lever | cooldown timer | **ink taxes/rates become the pacing lever** (painting costs ink — pacing is economic, not temporal) |
| Feel | deliberate, strategic | painterly, social, "in the moment" |
| Tech | polled tiles (ETag) | Supabase Realtime/websocket tile broadcast (feasible, more moving parts) |
| Conflict surface | small (batch granularity) | per-cell races — resolved by occupancy check + tax refund, same as §4a case 1 |
| Risk | slow growth feels dead | spam-painting cheap junk; mitigated by place tax + rate limits |

**Note:** the two aren't mutually exclusive — MVP could ship instant-commit cell painting
with websocket tile updates, and a cooldown becomes a bank parameter if pacing needs it.
Decision pairs with the ink-rate question (how fast ink flows decides how fast the image
grows either way).

**DECISION (design session):** live editing is **wanted and committed as an early feature**
("building together now" energy is what sustains a game with no graphics). MVP may ship
without it, but the architecture must not block it:

- **Per-cell commit RPCs from day one** (each paint = one validated transaction), so
  adding live mode = adding a realtime transport (Supabase Realtime/websocket tile
  broadcast), not a redesign.
- Tile versioning + ETags stay either way (polling remains the fallback/compat path).
- Pacing in live mode is **economic**: place tax + ink rates are the brake, not cooldowns.
  Cooldowns may still exist as bank parameters.

### C. Backend

- **Recommendation: Postgres, most likely Supabase** — not for framework reasons but
  because the whole design needs: strong transactional ledger, row-level security,
  server-side functions for privileged ops, scheduled jobs (encounters, rent accrual),
  and auth. Supabase gives all of that free-tier-ish.
- Keep SQL portable: no provider-specific magic beyond RLS/functions; the schema should
  survive a move to plain Postgres.
- Anti-cheat posture: every mutation is a server function that re-validates balances,
  taxes, permissions. Client is a dumb terminal. (Carried lesson from Colors.)

### D. Event engine (extensibility)

Per `encounters.md`: encounters are **tables + parameters + a scheduler**, with handlers
implementing generic primitives (`grant`, `transform`, `allow-rule`, `contest`,
`commission`). The app never switches on encounter names. Districts hold one active
encounter at MVP. This satisfies "introduce events without completely changing the app
every time."

### E. Frontend candidates

**Framework intent (agreed direction): TypeScript everywhere.** The team (human + AI
workers) writes TS; the tile renderer and RPC client types are shared with the backend
schema. Framework choice stays open but the lean is **SvelteKit as a PWA** (familiar from
the Colors repo, excellent for tile-heavy mobile UIs, installable). Because interaction is
act-on-cooldown + polled tiles, the frontend is genuinely swappable — nothing about the
backend depends on it.

| Option | Verdict |
|---|---|
| SvelteKit + PWA | Familiar (Colors repo), great for tile-heavy UIs, installable on phones. **Leaning.** |
| Plain static + canvas JS | Possible but we'd rebuild auth/state plumbing. |
| React/Next | Fine, no advantage here. |

Framework-agnostic note: tiles + REST/RPC means the backend doesn't care what the
frontend is. Decide after a spike on the tile renderer.

### E2. Data access, persistence & mutation (agreed direction)

- **All mutation flows through the database.** Deploy/reclaim/claim/bid/loan operations
  are server-side functions (Postgres `SECURITY DEFINER` functions or an RPC layer) that
  re-validate balances, taxes, permissions, and occupancy atomically. The client never
  writes directly — no row-level "optimistic" writes, no client-trusted amounts.
- **Reads** go through RLS-scoped queries: your wallet/ledger, public tile images,
  district state.
- **Realtime transport (shipped — ticket 011).** Pixel updates ride
  **district-scoped Supabase Realtime**: a `postgres_changes` subscription on
  `public.pixels` filtered per district, plus a lightweight presence count.
  Clients re-fetch server truth on events — payloads are never trusted — and all
  mutation still flows through the commit RPCs above. Polling via version/ETag
  checks (cheap, CDN-cacheable, phone-battery-friendly) remains the automatic
  fallback whenever a channel is down or unsubscribed. **No other WebSocket
  transports** (no cursors, voice, or chat). See the §3 decisions log.
- **Persistence:** one Postgres database; ledger is append-only; district pixels stored
  per-cell with version columns; tile images are derived cache, regenerable from the DB.

### F. World scaling

- World = registry of districts; MVP districts 64×64; **64 is a parameter, never a
  constant in code.**
- Growth path: add districts (recommended first), then optionally district size.
- Events can stitch district-groups later (arena boundaries, festival zones).

### G. Money model

- **Two currencies (lean):** *ink* (fungible color units, deployable) and *tokens*
  (settlement: loans, some rewards). Alternative: one currency with ink as a sub-ledger —
  simpler, revisit if two currencies feel heavy.
- Integers only. Single ledger table; `fee_kind` text column (no enum migrations —
  lesson from Colors).
- Bank parameters (issue prices, rent yield, tax rates, loan interest) live in a
  tunable table + admin RPCs. Every admin action audit-logged.

### H. Sybil / abuse posture

- Rent proportional to deployed ink value is inherently self-limiting (Syil accounts must
  buy ink at real cost first). Rate-tuning, not exploit-proofing, is the main defense.
- Backups if needed: badge-gated renting, minimum deploy deposit, per-account rate limits.
- Account model decision (anonymous/email) directly affects how far we can go here —
  see open questions.

## 2. Recommended MVP shape (to argue about)

1. Auth + users + badges (carry badge table concept).
2. Ink ledger + bank (mint/buy/tax parameters) + tokens.
3. World: districts registry + pixel storage + tile rendering + act-on-district UI.
4. Deploy / reclaim with taxes; rent accrual (scheduled job).
5. Home base with starter ink + single-player improvement objectives.
6. One encounter type wired end-to-end (recommend **commissions/objectives** — cheapest,
   proves the event engine) + admin adversary boss event as the drama showcase.
7. Real-estate claims with pending window + auction conflict resolution (see
   `concept.md` §4a) — auctions ship as *claim resolution*, not speculation.
8. Admin dashboard: bank parameters, ledger view, audit log, encounter scheduler.

Loans (later), PvP battles, and ink taps come after the loop is fun. **Ink taps are
explicitly event-only, not MVP** — the bank is the sole MVP faucet.

## 3. Decisions log & remaining open questions

**Agreed:** two currencies (ink + tokens) · mobile-first/desktop-compatible ·
pixel-by-pixel MVP tooling · TypeScript + lean-SvelteKit-PWA direction · DB-mediated
mutation · cheapest-start hosting with portable SQL · P2P trading late-with-abuse-design ·
starter-ink home bases · ink taps event-only · email magic-link accounts + economic
Sybil defense · rent from treasury, tax pool = refund/bonus fund · community consumer bank
as group objective · **working title: The Faucet** · **all tuning numbers are bank
parameters, extensible like encounters (parameter registry)** · **live editing committed
as early feature; per-cell commit RPCs from day one** · **pixel updates ride
district-scoped Supabase Realtime with polling fallback; no other WebSocket
transports (ticket 011)** · **black/white reserved for
god-mode; canvas = middle grey** · **issuance objective-driven + starter grant**.

**Still open:**

1. **Tile granularity** — one tile = one district vs sub-district tiles (perf spike item).
2. **Starter-grant & issuance defaults** — direction agreed; concrete numbers are bank
   parameters to tune in playtesting.

**Resolved in implementation:** live editing and district-scoped Realtime are shipped
locally (ticket 011). Revisit browser/PWA/mobile coverage, but not the architectural
choice, before production.