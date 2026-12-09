// Server-only admin gate for the /api/admin routes and the /admin page load
// (ticket 010 task 5 — access control must be server-side, not UI hiding).
//
// Identity model: until real auth lands, the viewer passes an explicitly
// chosen dev actor id (same pattern as the 004/007 mutation routes). This
// helper checks profiles.is_admin server-side BEFORE any admin data leaves
// or any mutation runs; the audited RPCs then re-check is_admin in-SQL
// (defence in depth — 003/009 contract). The service key never reaches the
// browser.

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

/** Map an RPC error code to an HTTP status (RPCs stay the authority). */
export function rpcErrorStatus(error: string | undefined): number {
	switch (error) {
		case 'permission_denied':
		case 'forbidden':
			return 403;
		case 'invalid_params':
		case 'invalid_window':
		case 'missing_announcement':
		case 'no_targets':
			return 422;
		case 'unknown_district':
			return 404;
		default:
			return 400;
	}
}