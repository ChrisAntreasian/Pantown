// Server hooks (ticket 013): build a cookie-bound Supabase client per request
// and resolve event.locals.user via getUser(). Player routes derive identity
// from locals ONLY; RPC calls carry the user's access token so auth.uid() is
// non-NULL and the RPCs' binding checks bind. Service key: lib/server only.

import { createServerClient } from '@supabase/ssr';
import type { Handle } from '@sveltejs/kit/hooks';
import { SUPABASE_ANON_KEY, SUPABASE_URL } from '$app/env/private';
import { PUBLIC_SUPABASE_ANON_KEY, PUBLIC_SUPABASE_URL } from '$app/env/public';

// Drift guard (ticket 011 CR): PUBLIC_SUPABASE_* duplicates the server pair in
// .env — warn in dev when they diverge (no test harness sees real .env values).
if (import.meta.env.DEV) {
	if (PUBLIC_SUPABASE_URL !== SUPABASE_URL || PUBLIC_SUPABASE_ANON_KEY !== SUPABASE_ANON_KEY) {
		console.warn(
			'[env] PUBLIC_SUPABASE_URL / PUBLIC_SUPABASE_ANON_KEY drift from SUPABASE_* in .env — browser realtime would target the wrong stack'
		);
	}
}

export const handle: Handle = async ({ event, resolve }) => {
	const supabase = createServerClient(SUPABASE_URL, SUPABASE_ANON_KEY, {
		auth: {
			// Explicit key: 127.0.0.1 URLs carry no project ref to derive one from.
			storageKey: 'faucet-auth-token'
		},
		cookies: {
			getAll: () => event.cookies.getAll(),
			setAll: (cookiesToSet) => {
				for (const { name, value, options } of cookiesToSet) {
					event.cookies.set(name, value, { ...options, path: '/' });
				}
			}
		}
	});

	event.locals.supabase = supabase;
	event.locals.user = null;

	const {
		data: { user }
	} = await supabase.auth.getUser();
	event.locals.user = user ?? null;

	return resolve(event);
};
