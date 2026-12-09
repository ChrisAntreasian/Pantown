// GET /api/profiles — public player list for the viewer's dev actor picker
// (profiles are public game identity by 002's RLS policy). Session auth in
// ticket 013 replaces this picker with signed-in identity.

import { json } from '@sveltejs/kit';
import type { RequestHandler } from './$types';
import { sbFetch } from '#lib/server/supabase';
import type { ProfileInfo } from '#lib/canvas';

export const GET: RequestHandler = async () => {
	const rows = await sbFetch('profiles?select=id,display_name&order=created_at&limit=50').then(
		(r) => r.json() as Promise<ProfileInfo[]>
	);
	return json(rows);
};