// GET /api/players/[id] — public profile info for the plane's pixel tooltip
// (ticket 018, design §7): who drew a pixel + where their home base is, so
// the pinned tooltip can show the home-base thumbnail and a link that pans
// to the home district. Display names are public world info (002); the home
// district id is needed to build the thumbnail/pan targets. Service-role read
// via the route shell (no direct anon table access).

import { json } from '@sveltejs/kit';
import type { RequestHandler } from './$types';
import { sbSelectAll } from '#lib/server/supabase';
import { UUID_RE } from '#lib/server/uuid';

export interface PlayerPublicInfo {
	id: string;
	display_name: string;
	home_district_id: string | null;
}

export const GET: RequestHandler = async ({ params }) => {
	// Validate before ANY filter string is built (ticket 022 rule).
	if (!UUID_RE.test(params.id)) {
		return json({ error: 'invalid_id' }, { status: 400 });
	}
	const rows = await sbSelectAll<PlayerPublicInfo>(
		'profiles',
		`id=eq.${params.id}&select=id,display_name,home_district_id`
	);
	if (rows.length === 0) {
		return json({ error: 'player_not_found' }, { status: 404 });
	}
	return json(rows[0]);
};