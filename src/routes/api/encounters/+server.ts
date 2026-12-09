// GET /api/encounters — the encounter feed. get_active_encounters computes
// scheduled/active encounters (plus recently settled) with commission progress
// derived server-side from pixels; nothing here trusts the client.

import { json } from '@sveltejs/kit';
import type { RequestHandler } from './$types';
import { sbRpc } from '#lib/server/supabase';
import type { EncounterFeed } from '#lib/encounters';

export const GET: RequestHandler = async () => {
	const feed = await sbRpc<EncounterFeed>('get_active_encounters', {});
	if (!feed.success) {
		return json(feed, { status: 500 });
	}
	return json(feed);
};