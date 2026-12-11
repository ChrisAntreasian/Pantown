// Vitest-only stubs for Kit 3's `$app/env/private` (aliased in
// vitest.config.ts). Route modules import lib/server/supabase.ts, which
// reads server env through that module; unit tests never hit a real backend,
// so inert placeholders are enough. These values are NOT real credentials.

export const SUPABASE_URL = 'http://127.0.0.1:1';
export const SUPABASE_ANON_KEY = 'test-anon-key';
export const SUPABASE_SERVICE_ROLE_KEY = 'test-service-key';
// Optional origin for auth email links (ticket 024); undefined exercises the
// request-origin fallback path in unit tests.
export const SITE_URL = undefined;
