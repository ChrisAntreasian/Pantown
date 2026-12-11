// Kit 3 environment variables (replaces $env/static|dynamic/private).
// Server keys never reach the browser bundle; the PUBLIC_* pair is public
// by design — the anon key + project URL are what every browser Supabase
// client (incl. realtime subscriptions, ticket 011) ships anyway. Values
// come from .env (gitignored) — see .env.example.
import { defineEnvVars } from '@sveltejs/kit/env';

export const variables = defineEnvVars({
	SUPABASE_URL: { public: false },
	SUPABASE_ANON_KEY: { public: false },
	SUPABASE_SERVICE_ROLE_KEY: { public: false },
	PUBLIC_SUPABASE_URL: { public: true },
	PUBLIC_SUPABASE_ANON_KEY: { public: true }
});