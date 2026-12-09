# MVP playtest & assessment runbook

_Ready for Chris's first hands-on session once ticket 010 lands. Written 2026-12-09
while MVP builds; commands reflect the stack as built (SvelteKit + Supabase local)._

## 0. Prereqs (once)

- Docker Desktop running (Supabase local needs it).
- `npm install` in repo root (already done by scaffold).
- GitHub remote decision still open — optional for playtesting, needed for backup/PRs.

## 1. Boot

```sh
cd C:/Users/chris/Sites/inkcity
npx supabase start          # DB + auth + functions local
npx supabase db reset       # applies all migrations + seeds (001–010)
npm run dev                 # SvelteKit dev server
```

Open the dev URL on your phone (same Wi-Fi) **and** desktop — mobile-first is the target.

## 1.5 Sign in (ticket 013 — replaces the old dev-actor picker)

There is no player picker anymore; identity comes from a real session.

1. **Open the app at `http://127.0.0.1:5173` — use `127.0.0.1`, not `localhost`.**
   Local GoTrue's redirect allowlist (generated from `supabase/config.jsonc`) does not
   match `localhost` links, so a magic link requested from a `localhost` page silently
   falls back to the site URL. `http://127.0.0.1:5173` is allowlisted and works.
2. Enter your email in the landing-page sign-in box → a magic-link email is sent.
3. **Read the link locally:** the local stack captures all mail in Mailpit — open
   `http://127.0.0.1:55424` in a browser (or `GET /api/v1/messages` on that port for
   scripting). Open the "Your sign-in link" message; clicking it signs you in.
4. **First time?** After sign-in you get a display-name step (`/api/signup`) — pick one;
   you land in a generated home-base district with starter ink.
5. **Admin:** no session is admin by default. Promote yourself once per fresh DB:
   `docker exec -it supabase_db_inkcity psql -U postgres -d postgres -c
   "update public.profiles set is_admin = true where display_name = 'You';"`
   then sign out and back in; `/admin` gates on the session, not a claimed actor.

## 2. The loop tour (~15 min, do in order)

1. **Sign in** (magic link, §1.5; first time adds the display-name step) → you land in a
   generated home-base district with starter ink.
2. **Paint** — tap cells in your base; watch place-tax deductions and the tile update.
3. **Complete a base objective** (e.g. "paint N cells") → reward lands in ledger.
4. **Buy ink** from the bank panel; check wallet + ledger rows.
5. **Reclaim** a cell → reclaim tax; note the home-base forfeit counter if you pull
   base ink out.
6. **Watch rent** — wait/accrue; check the "Ink at work" income panel.
7. **Claim a district** → it goes pending; (second email = second account via the same
   magic-link flow, or SQL) contest it → auction
   with countdown + bid extension; let cron resolve it.
8. **Complete Founders' Fountain** commission (pattern spec in ticket 008 /
   `docs/design/encounters.md`) → grant lands.
9. **Admin: schedule Grey Tide** boss event → banner appears; when the window opens,
   watch black/white transform the target district; check the audit log.
10. **Admin dashboard**: tweak a bank parameter (e.g. place tax %) and see it take
    effect live.

## 3. Assessment questions (the point of the session)

Economy:
- Did taxes feel like *deliberation* or *punishment*? (Target: careful, not discouraging.)
- Did rent feel worth pursuing? Is the yield visible enough?
- Did the starter grant feel like "enough to start, enough challenge"?

Canvas & feel:
- Is pixel-by-pixel painting satisfying or tedious? (This is the biggest feel question —
  it decides whether live editing/brushes jump the queue.)
- Does the city image read as "a city forming" or "random pixels"?

Encounters:
- Did Founders' Fountain make you *want* to paint toward a goal?
- Did the boss event feel dramatic? Too scary? Not scary enough?

Meta:
- Would you come back tomorrow? Why/why not?
- What's the ONE thing missing that would make this stick?

## 4. After the session

- Record answers in `docs/handoffs/PROGRESS.md` (or a new `docs/design/playtest-1.md`).
- Outcomes to decide: tune bank parameters (data, no code) vs. open follow-up tickets
  (e.g. 003 compute_tax defect, forfeit mechanics, brush tooling, 011 live editing).
- Re-rank `docs/design/roadmap.md` phases against what actually felt good.