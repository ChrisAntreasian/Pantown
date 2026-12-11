// Shared UUID validation (ticket 022, CR PR #10 f6): a pure constant, safe
// for BOTH server routes and client modules (no server imports here). Route
// handlers and live feeds use it to reject non-UUID ids BEFORE building any
// filter string — raw interpolation of unvalidated ids into `?col=eq.<id>`
// filters or channel filters is an injection surface, not just a 400.

export const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
