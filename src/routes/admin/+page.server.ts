// Server-side admin gate for the dashboard page (ticket 013): identity comes
// from the session cookie — 401 signed-out, 403 non-admin. profiles.is_admin
// is checked via the service role BEFORE any admin surface renders — UI hiding
// is never the gate. The API routes gate independently (defence in depth).

import { error } from '@sveltejs/kit';
import type { PageServerLoad } from './$types';
import { isAdmin } from '#lib/server/admin';
import { sessionUser } from '#lib/server/session';

export const load: PageServerLoad = async ({ locals }) => {
	const user = sessionUser(locals.user);
	if (!user) {
		throw error(401, 'Sign in first — the admin dashboard is session-gated.');
	}
	if (!(await isAdmin(user.id))) {
		throw error(403, 'Not an admin — this dashboard is gated server-side.');
	}
	// Ticket 024 item 22: this load is a GATE ONLY — it returned data the page
	// never read (the dashboard fetches its own data client-side).
};
