// Server-only admin gate for the /api/admin routes and the /admin page load.
// profiles.is_admin is checked server-side BEFORE any admin data leaves, and
// the audited RPCs re-check in-SQL (defence in depth). Service key: server only.

import { sbFetch } from './supabase';

export const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

/** True iff the profile exists AND is_admin is true (server-side check). */
export async function isAdmin(actorId: string | null | undefined): Promise<boolean> {
	if (!actorId || !UUID_RE.test(actorId)) return false;
	const res = await sbFetch(`profiles?select=is_admin&id=eq.${actorId}&limit=1`);
	const rows = (await res.json()) as { is_admin: boolean }[];
	return rows.length === 1 && rows[0].is_admin === true;
}

/** Standard 403 body for gated routes (matches the RPCs' error shape). */
export function adminDenied(body: { error?: string; message?: string } = {}) {
	return {
		success: false,
		error: 'permission_denied',
		message: 'caller is not an admin',
		...body
	};
}