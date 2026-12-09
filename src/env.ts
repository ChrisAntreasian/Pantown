// Kit 3 environment variables (replaces $env/static|dynamic/private).
// Server-only: nothing here is public, so no value ever reaches the browser
// bundle. Values come from .env (gitignored) — see .env.example.
import { defineEnvVars } from '@sveltejs/kit/env';

export const variables = defineEnvVars({
	SUPABASE_URL: { public: false },
	SUPABASE_ANON_KEY: { public: false },
	SUPABASE_SERVICE_ROLE_KEY: { public: false }
});