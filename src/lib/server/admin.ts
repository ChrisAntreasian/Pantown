// Server-only admin probe for the /api/admin routes and the /admin page load.
// profiles.is_admin is checked server-side BEFORE any admin data leaves, and
// the audited RPCs re-check in-SQL (defence in depth). The gate itself lives
// in lib/server/session.ts (requireAdminSession — session-derived identity);
// this is just the profiles read. Service key: server only.

import { sbFetch } from './supabase';
import { UUID_RE } from './uuid';

// Re-exported for the admin API routes; the canonical copy lives in ./uuid
// (ticket 022: shared server-side UUID validation).
export { UUID_RE };

/** True iff the profile exists AND is_admin is true (server-side check). */
export async function isAdmin(actorId: string | null | undefined): Promise<boolean> {
	if (!actorId || !UUID_RE.test(actorId)) return false;
	const res = await sbFetch(`profiles?select=is_admin&id=eq.${actorId}&limit=1`);
	const rows = (await res.json()) as { is_admin: boolean }[];
	return rows.length === 1 && rows[0].is_admin === true;
}
