// Server hooks (ticket 013): build a cookie-bound Supabase client per request
// and resolve event.locals.user via getUser(). Player routes derive identity
// from locals ONLY; RPC calls made through locals.supabase carry the user's
// access token so auth.uid() is non-NULL and the RPCs' binding checks bind.
// The anon key is public-by-design but we only ever use it server-side here —
// the service key stays in lib/server/supabase.ts for admin/cron reads.

import { createServerClient } from '@supabase/ssr';
import type { Handle } from '@sveltejs/kit/hooks';
import { SUPABASE_ANON_KEY, SUPABASE_URL } from '$app/env/private';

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
