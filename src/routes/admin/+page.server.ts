// Server-side admin gate for the dashboard page (ticket 010 task 5).
// Identity model: dev actor via ?actor=<uuid> (same until-real-auth pattern
// as the rest of the app). The load runs on the server, checks profiles.is_admin
// via the service role, and 403s before any admin surface renders — UI hiding
// is never the gate. The API routes gate independently (defence in depth).

import { error } from '@sveltejs/kit';
import type { PageServerLoad } from './$types';
import { isAdmin } from '#lib/server/admin';

export const load: PageServerLoad = async ({ url }) => {
	const actor = url.searchParams.get('actor');
	if (!actor) {
		throw error(400, 'Admin dashboard requires ?actor=<profile uuid> (dev-actor model until auth lands).');
	}
	if (!(await isAdmin(actor))) {
		throw error(403, 'Not an admin — this dashboard is gated server-side.');
	}
	return { actor };
};
