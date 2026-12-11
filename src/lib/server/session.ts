// Session-identity helpers for API route shells (ticket 013). Identity comes
// ONLY from the Supabase session cookie resolved in src/hooks.server.ts — no
// route accepts a claimed user_id/actor anymore. Player RPCs run with the
// user's own access token so each RPC's auth.uid() binding check becomes the
// authority; the service key never touches player flows.
//
// Runtime-import-free of $app/* so unit tests can exercise guards directly.

import type { SupabaseClient, User } from '@supabase/supabase-js';

/** The session identity a route is allowed to act as. */
export interface SessionUser {
	id: string;
	email: string | null;
}

/** Minimal RPC surface a route needs — easy to mock in tests. */
export interface RpcClient {
	rpc(
		fn: string,
		args: Record<string, unknown>
	): PromiseLike<{ data: unknown; error: { message: string } | null }>;
}

/** Session locals attached by the server hooks. */
export interface SessionLocals {
	user: User | null;
	supabase: SupabaseClient | null;
}

/** Narrow a hooks-resolved user to route-safe shape; null when absent. */
export function sessionUser(user: User | null | undefined): SessionUser | null {
	if (!user || typeof user.id !== 'string') return null;
	return { id: user.id, email: user.email ?? null };
}

/** Standard 401 body for unauthenticated requests. */
export function unauthorized(): Response {
	return Response.json(
		{ success: false, error: 'unauthenticated', message: 'sign in required' },
		{ status: 401 }
	);
}

/**
 * Resolve the session for a player route. Returns the user + a cookie-bound
 * client, or a 401 Response when there is no session. Routes pass the result
 * straight through (`if ('error' in got) return got.error`).
 */
export function requireSession(
	locals: SessionLocals
): { user: SessionUser; client: RpcClient } | { error: Response } {
	const user = sessionUser(locals.user);
	if (!user || !locals.supabase) return { error: unauthorized() };
	return { user, client: locals.supabase };
}

/** Standard 403 body for gated routes (matches the RPCs' error shape). */
export function adminDenied(): Response {
	return Response.json(
		{
			success: false,
			error: 'permission_denied',
			message: 'caller is not an admin'
		},
		{ status: 403 }
	);
}

/**
 * Admin gate for /api/admin routes: session first (401), then an is_admin
 * check on the SESSION user's id (403) — never a claimed actor. The isAdmin
 * probe is injected so this stays testable; routes pass the service-role
 * profiles read from lib/server/admin.ts. Admin RPC calls then run with the
 * user's token, so the in-SQL auth.uid()/is_admin re-checks bind to a real
 * session (defence in depth, kept).
 */
export async function requireAdminSession(
	locals: SessionLocals,
	isAdmin: (id: string) => Promise<boolean>
): Promise<{ user: SessionUser; client: RpcClient } | { error: Response }> {
	const session = requireSession(locals);
	if ('error' in session) return session;
	if (!(await isAdmin(session.user.id))) return { error: adminDenied() };
	return session;
}

/**
 * Classify a Supabase client (transport-level) error: auth-class failures
 * (expired/invalid session or token — GoTrue wording) are 401; everything
 * else (network, PostgREST/Postgres faults) stays 502 (ticket 024 item 12).
 * The pattern is deliberately narrow (CR PR #10 f9): a bare "token" in any
 * 502-class message must not be misread as an expired session.
 *
 * Round-2 R14 (recorded decision): NOT anchored to GoTrue's error-code
 * prefixes on purpose. GoTrue's free-text messages vary by failure mode and
 * a prefix allowlist would silently misclassify genuine expired-session
 * failures as 502 — a stuck client that never re-auths. The residual risk (a
 * 502-class message whose wording happens to match gets a 401) is accepted:
 * the client treats 401 as "refresh your session", which is recoverable.
 */
const AUTH_CLASS_RE =
	/\bjwt\b|jwtserror|auth session|refresh[ _-]?token|otp_expired|(token|credentials|session)\b.{0,20}\b(expired|invalid|not valid)\b|\b(expired|invalid)\b.{0,20}\b(token|jwt|credentials)\b/i;

export function rpcTransportStatus(message: string): number {
	return AUTH_CLASS_RE.test(message) ? 401 : 502;
}

/**
 * Call an RPC through the user's client (their access token — so auth.uid()
 * is non-NULL and the RPC's binding check is live). Supabase client errors
 * map to 401 for auth-class failures (expired session) and 502 otherwise;
 * RPC jsonb results pass through as-is.
 */
export async function userRpc<T>(
	client: RpcClient,
	fn: string,
	args: Record<string, unknown>
): Promise<{ result: T } | { error: Response }> {
	const { data, error } = await client.rpc(fn, args);
	if (error) {
		const status = rpcTransportStatus(error.message);
		console.error(`[userRpc] ${fn} failed (${status}): ${error.message}`);
		return {
			error: Response.json(
				{ success: false, error: 'rpc_failed', message: 'RPC call failed' },
				{ status }
			)
		};
	}
	return { result: data as T };
}
