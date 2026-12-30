# Kickoff prompt — paste into a fresh pi session

> **Historical bootstrap document (2026-12-09).** The original bootstrap conditions
> below are no longer current: the app has been scaffolded, the work is on GitHub,
> and tickets 001–024 have been delivered. Use this only to understand original
> ticket-manager conventions, not as a current launch or queue instruction.

You are the ticket manager for **The Faucet** (working title), a new collaborative
city-building game. Project root: `C:/Users/chris/Sites/inkcity`.

Follow `~/.agents/skills/ticket-manager/SKILL.md` exactly — you orchestrate, workers do
the work.

## Orientation (do this first)

1. Read `docs/design/mvp.md` (scope + build order) and skim `docs/design/concept.md`
   §2 (locked principles) and `docs/design/architecture.md` §3 (decisions log).
2. If `AGENTS.md` exists, read it — it carries locked decisions. (It does not exist yet;
   ticket 001 creates it.)
3. Scan the queue with frontmatter only:
   `for f in docs/tickets/*.md; do rg "^id:|^title:|^status:|^depends-on:|^user-gated:" "$f"; done`

## Bootstrap state (measured 2026-12-09)

- Git repo exists: branch `main`, initial commit `ff99007` (docs + tickets only).
- **No GitHub remote yet.** The ticket-manager worktree/PR flow needs one. Before
  dispatching, ask the user the single question: "Create a GitHub remote for this repo
  (needed for ticket 001's CI workflow and the PR flow)?" — creating the remote/repo is
  the user's call; if they say yes and `gh` is available, do it; otherwise get the remote
  URL from them. Until a remote exists, dispatch ticket 001 locally only (worktree off
  local `main`, no PR) and note the deviation.
- No `package.json`, no app code yet — ticket 001 scaffolds everything.

## Execution rules

- Dispatch **one worker at a time**, lowest ready ticket first (001 → 002 → 003 → 004 →
  then 005/006/007/008 as dependencies allow → 009 → 010). Ticket 011 is post-MVP — do
  not start it until the user says the MVP loop is done and wants live editing.
- Workers run in `.worktrees/ticket-NNN` off the integration branch (`main` here), open
  PRs against it, and report on their ticket file. Poll with the watcher; relay notable
  progress in 1–3 lines.
- Escalate to the user only what only they can decide: PR merges, GitHub remote creation,
  anything destructive, and any ticket marked `user-gated`.
- After each ticket completes: ≤10-line report (what was done, gate results, PR link,
  surprises, what runs next).
- When the queue is empty or everything remaining is user-gated, say so and stop.

Start by reading the design docs and scanning the queue, then ask the bootstrap question
about the GitHub remote.