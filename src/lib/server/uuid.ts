// Shared server-side UUID validation (ticket 022). Server-only: route
// handlers use it to reject non-UUID params BEFORE building any PostgREST
// filter string or RPC argument — raw interpolation of unvalidated ids into
// `?col=eq.<id>` filters is a filter-injection surface, not just a 400.

export const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;