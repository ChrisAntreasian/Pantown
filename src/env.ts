// Kit 3 environment variables (replaces $env/static|dynamic/private).
// Server keys stay server-side; PUBLIC_* is public by design (ticket 011).
// Values from .env — keep PUBLIC_* in sync; hooks.server.ts warns on drift.
import { defineEnvVars } from '@sveltejs/kit/env';

export const variables = defineEnvVars({
	SUPABASE_URL: { public: false },
	SUPABASE_ANON_KEY: { public: false },
	SUPABASE_SERVICE_ROLE_KEY: { public: false },
	PUBLIC_SUPABASE_URL: { public: true },
	PUBLIC_SUPABASE_ANON_KEY: { public: true }
});
