// See https://svelte.dev/docs/kit/types#app.d.ts
// for information about these interfaces
declare global {
	namespace App {
		// interface Error {}
		interface Locals {
			/** Session user resolved per request in hooks.server.ts; null when signed out. */
			user: import('@supabase/supabase-js').User | null;
			/** Cookie-bound Supabase client for this request (user-token RPC calls). */
			supabase: import('@supabase/supabase-js').SupabaseClient | null;
		}
		// interface PageData {}
		// interface PageState {}
		// interface Platform {}
	}
}

export {};
