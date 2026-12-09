// GET /api/admin/profiles — the player list for the admin ledger filter.
// Replaces the old public /api/profiles (removed in ticket 013: it leaked
// every profile id — including admins' — to anyone). Session gate: 401/403
// from the SESSION identity.

import { json } from '@sveltejs/kit';
import type { RequestHandler } from './$types';
import { sbFetch } from '#lib/server/supabase';
import { isAdmin } from '#lib/server/admin';
import { requireAdminSession } from '#lib/server/session';
import type { ProfileInfo } from '#lib/canvas';

export const GET: RequestHandler = async ({ locals }) => {
	const session = await requireAdminSession(locals, isAdmin);
	if ('error' in session) return session.error;

	const rows = await sbFetch('profiles?select=id,display_name&order=created_at&limit=200').then(
		(r) => r.json() as Promise<ProfileInfo[]>
	);
	return json(rows);
};
