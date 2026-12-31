// GET /api/me — session state for the UI: who is signed in and whether they
// have a profile yet (drives the landing page's display-name step). Not a
// player route: signed-out callers get 200 with authenticated:false.

import { json } from '@sveltejs/kit';
import type { RequestHandler } from './$types';
import { sbFetch } from '#lib/server/supabase';
import { sessionUser } from '#lib/server/session';

export interface MeResponse {
	authenticated: boolean;
	user: { id: string; email: string | null } | null;
	profile: { id: string; display_name: string; is_admin: boolean } | null;
}

export const GET: RequestHandler = async ({ locals }) => {
	const user = sessionUser(locals.user);
	if (!user) {
		return json({ authenticated: false, user: null, profile: null } satisfies MeResponse);
	}

	let profile: MeResponse['profile'] = null;
	const res = await sbFetch(`profiles?select=id,display_name,is_admin&id=eq.${user.id}&limit=1`);
	const rows = (await res.json()) as MeResponse['profile'][];
	if (rows.length === 1) profile = rows[0];

	return json({ authenticated: true, user, profile } satisfies MeResponse);
};
