---
id: 016
title: Pantown rename + design tokens + header shell
status: done
created: 2026-12-10
depends-on: []
user-gated: false
---

# Pantown rename + design tokens + header shell

## Brief
The app renames from "The Faucet" to **Pantown**, and the landing page gets a new
app-shell layout: full-width header bar with the wordmark left and the signed-in
user (or sign-in button) right, and the old welcome block removed. Also establish
the design-token foundation (rem spacing, typography) that all later UI tickets
use. Design source: `docs/design/ui-and-map-direction.md` §0–§1 (authoritative).

## Context (measured)
- `src/routes/+layout.svelte` is 23 lines; `src/routes/+page.svelte` is 168 lines
  (wordmark "The Faucet" in `<svelte:head>` + `<h1>`, derived `authError` banner,
  AuthPanel mount).
- `static/manifest.webmanifest` may carry the old name — check and update.
- No global stylesheet exists yet beyond component-scoped styles; tokens must be
  introduced deliberately (e.g. `src/app.css` imported from `+layout.svelte`).
- Signed-in state is already available: landing fetches `/api/me`
  (`src/routes/+page.svelte` loadMe).
- Design tokens decided: 8px base spacing scale in rem (`--space-1: 0.5rem` …),
  body 16px / 1rem, letter-spacing ~0.01em, mobile-first (AGENTS.md discipline).
- Integration branch: `main`. **No git remote exists** — commit the branch
  locally; do not attempt push/PR.

## Task
1. Rename user-facing strings "The Faucet" → "Pantown" (page title, h1/headings,
   manifest, any docs strings in `src/`). Do not rename the repo/directory.
2. Add global CSS with design tokens: rem spacing scale (8px base), body
   font-size 1rem with slight letter-spacing, and import it from `+layout.svelte`.
3. Build the header shell component: full-bleed bar, inner wrapper max-width
   1600px, left wordmark "Pantown", right side shows signed-in user name or a
   Sign in button (wire to existing `/api/me` + AuthPanel sign-in flow).
4. Remove the welcome block from the landing page; keep the auth/sign-in surface
   (AuthPanel) reachable — e.g. via the header's sign-in button.
5. Keep the existing `authError` banner working in the new layout.

## Acceptance criteria
- `npm run check` → 0 errors; `npm test` → all pass, 0 failed.
- No user-facing "The Faucet" strings remain in `src/` or `static/`
  (`rg -i "faucet" src static` → only unrelated matches, if any).
- `npm run dev`: header renders full width, 1600px inner wrapper, wordmark left,
  user/sign-in right; welcome block gone; sign-in still reachable and works.

## Constraints
- Server-authoritative mutation, integer money, TypeScript strict, Svelte 5 runes
  (AGENTS.md) — unchanged by this ticket.
- Do not build the drawer, map, or tooltips — those are tickets 018/020/017.
- Mobile-first: base styles are the phone layout.

## Out of scope
- Right slide-in drawer (ticket 020). Hex plane/map (ticket 018).

## Report — 2026-12-12

**status: done** — Pantown rename, design tokens (`src/app.css`), and header shell
(`HeaderShell.svelte`) landed on `ticket/016-pantown-header`.

### Gates
- `npm run check` → 0 errors, 0 warnings.
- `npm test` → 8 files, 95/95 tests passed, 0 failed.
- `rg -i "faucet" src static` → 1 match: `src/hooks.server.ts` `storageKey:
  'faucet-auth-token'` — internal Supabase cookie key, not user-facing; renaming it
  would log out every existing session, so left as-is (acceptance criteria allow
  unrelated matches). Follow-up if desired: rename in a migration ticket when a
  session break is acceptable.
- Dev smoke test (`npm run dev -- --port 5199`): `GET /` → 200; SSR HTML contains
  "Pantown" wordmark, "Pantown — city of ink" title, and the "Sign in" button.
  Signed-out SSR state renders the header correctly; welcome block gone.

### What changed
- `src/app.css` (new): `--space-1: 0.5rem` … `--space-4: 2rem` (8px base), body
  `font-size: 1rem`, `letter-spacing: 0.01em`, system font stack. Kept neutral —
  no background/color, since canvas (`#2b2b2b`) and admin (`#808080`) pages own
  their backgrounds. Imported from `+layout.svelte`.
- `src/routes/_components/HeaderShell.svelte` (new): full-bleed bar, inner wrapper
  `max-width: 1600px`, wordmark left; right shows display name (email fallback) +
  sign-out when authenticated, else a Sign in button. Page passes in the `/api/me`
  session (same ownership pattern as AuthPanel); sign-out calls `/api/auth/signout`.
- `src/routes/+page.svelte`: title → "Pantown — city of ink"; welcome block
  (`<h1>The Faucet</h1>` + tagline) removed; AuthPanel now gated behind `showAuth`
  (header Sign in button sets it; auto-opens for signed-in users without a profile
  so the claim flow stays reachable); `authError` banner moved from AuthPanel to the
  page so a failed magic link still shows even when the panel is hidden.
- `AuthPanel.svelte`: `authError` prop removed (page owns the banner now).
- Titles renamed in `admin/+page.svelte` and `canvas/[id]/+page.svelte`;
  `manifest.webmanifest` name/short_name → "Pantown".

### Unexpected / follow-ups
- Nothing blocked. The map plane / drawer / tooltips remain untouched per scope
  (tickets 018/020/017). Later UI tickets should build on the `--space-*` tokens
  rather than hard-coded rem values.

### Commits
- `2c33983` (branch `ticket/016-pantown-header`, worktree `.worktrees/ticket-016`).
  **Push/PR skipped** — repo has no git remote; branch is local only.
- AGENTS.md title update can ride along but is not required.