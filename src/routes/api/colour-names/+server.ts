// GET /api/colour-names (ticket 023) — the global banker-set colour-name
// registry for jar labels / pixel tooltips. Public read (harmless game data,
// like district names); writes happen ONLY inside admin_issue_ink, so there
// is no write route here by design.

import { json } from '@sveltejs/kit';
import type { RequestHandler } from './$types';
import { sbFetch } from '#lib/server/supabase';

export interface ColourNameRow {
	color_hex: string;
	name: string;
	updated_at: string;
}

export const GET: RequestHandler = async () => {
	const rows = await sbFetch(
		'colour_names?select=color_hex,name,updated_at&order=color_hex&limit=1000'
	).then((r) => r.json() as Promise<ColourNameRow[]>);
	return json(rows);
};