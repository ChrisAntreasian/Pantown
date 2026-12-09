// GET /api/districts — world registry listing for the landing page.

import { json } from '@sveltejs/kit';
import type { RequestHandler } from './$types';
import { sbFetch } from '#lib/server/supabase';
import type { DistrictInfo } from '#lib/canvas';

export const GET: RequestHandler = async () => {
	const rows = await sbFetch(
		'districts?select=id,name,size,base_color,pixel_version&order=created_at&limit=100'
	).then((r) => r.json() as Promise<DistrictInfo[]>);
	return json(rows);
};