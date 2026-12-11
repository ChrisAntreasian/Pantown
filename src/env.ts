// Kit 3 environment variables (replaces $env/static|dynamic/private).
// Server keys stay server-side; PUBLIC_* is public by design (ticket 011).
// Values from .env — keep PUBLIC_* in sync; hooks.server.ts warns on drift.
import { defineEnvVars } from '@sveltejs/kit/env';

export const variables = defineEnvVars({
	SUPABASE_URL: { public: false },
	SUPABASE_ANON_KEY: { public: false },
	SUPABASE_SERVICE_ROLE_KEY: { public: false },
	PUBLIC_SUPABASE_URL: { public: true },
	PUBLIC_SUPABASE_ANON_KEY: { public: true },
	// Origin used to build auth email redirect links (ticket 024). When set,
	// signin stops echoing the request's Host header into Supabase magic links.
	// The schema makes it OPTIONAL (absent -> undefined; only the DEV route
	// fallback may use the request origin) but URL-validated — a malformed
	// value fails at startup instead of throwing mid-request (CR PR #10 f4).
	SITE_URL: {
		public: false,
		schema: (value) => {
			const trimmed = value?.trim();
			if (!trimmed) return undefined;
			let url: URL;
			try {
				url = new URL(trimmed);
			} catch {
				throw new Error('SITE_URL is not a valid absolute URL');
			}
			if (url.protocol !== 'http:' && url.protocol !== 'https:') {
				throw new Error('SITE_URL must be an http(s) origin');
			}
			return url.origin;
		},
		description: 'Origin for auth email links; keep in sync with supabase auth.site_url'
	}
});
