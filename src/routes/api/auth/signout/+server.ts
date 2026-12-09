// POST /api/auth/signout — clear the session (server-side revocation of the
// refresh token + cookie removal via the hooks' cookie adapter).

import { json } from '@sveltejs/kit';
import type { RequestHandler } from './$types';

export const POST: RequestHandler = async ({ locals }) => {
	if (locals.supabase) await locals.supabase.auth.signOut();
	return json({ success: true });
};
