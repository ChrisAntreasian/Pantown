// Server-side admin gate for the dashboard page: profiles.is_admin is checked
// via the service role BEFORE any admin surface renders — UI hiding is never
// the gate. The API routes gate independently (defence in depth).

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
