// Shared ISO-8601 datetime sanity regex for admin route bodies (ticket 024
// item 15 — was copy-pasted across three routes). Server-only: it is a
// pre-filter before values reach PostgREST/RPC, never a parser of record.

export const ISO_RE = /^\d{4}-\d{2}-\d{2}([T ]\d{2}:\d{2}(:\d{2})?(\.\d+)?(Z|[+-]\d{2}:?\d{2})?)?$/;
