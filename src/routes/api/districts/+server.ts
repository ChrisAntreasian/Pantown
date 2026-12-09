// GET /api/districts — world registry listing for the landing page.

import { json } from '@sveltejs/kit';
import type { RequestHandler } from './$types';
import { sbFetch } from '#lib/server/supabase';

/** Landing-page listing: district basics + claims status (ticket 007). */
export interface DistrictListItem {
	id: string;
	name: string;
	size: number;
	base_color: string;
	pixel_version: number;
	claim_state: 'unclaimed' | 'pending' | 'auction' | 'resolved' | 'failed';
	owner_profile_id: string | null;
}

export const GET: RequestHandler = async () => {
	const rows = await sbFetch(
		'districts?select=id,name,size,base_color,pixel_version,claim_state,owner_profile_id&order=created_at&limit=100'
	).then((r) => r.json() as Promise<DistrictListItem[]>);
	return json(rows);
};