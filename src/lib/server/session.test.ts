// Ticket 013 (F4): session-identity helpers + route guards. The helpers are
// runtime-free of $app/*, so route-level golden paths can be tested with a
// mocked user client (no SvelteKit plugin, no network).

import { describe, expect, it, vi } from 'vitest';
import type { SupabaseClient, User } from '@supabase/supabase-js';
import {
	adminDenied,
	requireAdminSession,
	requireSession,
	rpcTransportStatus,
	sessionUser,
	unauthorized,
	userRpc,
	type RpcClient,
	type SessionLocals
} from './session';

// ---------------------------------------------------------------- helpers

function fakeUser(id: string): User {
	return { id, email: `${id.slice(0, 4)}@example.test` } as User;
}

/** A locals object with a mocked user-scoped client. */
function fakeLocals(rpcImpl?: RpcClient['rpc']): SessionLocals {
	const client: RpcClient = { rpc: rpcImpl ?? (vi.fn() as unknown as RpcClient['rpc']) };
	return {
		user: fakeUser('11111111-1111-4111-8111-111111111111'),
		supabase: client as unknown as SupabaseClient
	};
}

describe('sessionUser', () => {
	it('narrows a resolved user', () => {
		expect(sessionUser(fakeUser('abc'))).toEqual({ id: 'abc', email: 'abc@example.test' });
	});

	it('returns null for signed-out callers', () => {
		expect(sessionUser(null)).toBeNull();
		expect(sessionUser(undefined)).toBeNull();
	});
});

describe('requireSession (route guard)', () => {
	it('401s unauthenticated callers with the standard body', () => {
		const got = requireSession({ user: null, supabase: null });
		expect('error' in got).toBe(true);
		if (!('error' in got)) return;
		expect(got.error.status).toBe(401);
	});

	it('passes the session user + client through when signed in', () => {
		const locals = fakeLocals();
		const got = requireSession(locals);
		expect('error' in got).toBe(false);
		if ('error' in got) return;
		expect(got.user.id).toBe('11111111-1111-4111-8111-111111111111');
		expect(got.client).toBe(locals.supabase);
	});

	it('401s when the client is missing even with a user', () => {
		const got = requireSession({ user: fakeUser('abc'), supabase: null });
		expect('error' in got).toBe(true);
	});
});

describe('userRpc', () => {
	it('returns the RPC jsonb result untouched', async () => {
		const client: RpcClient = {
			rpc: vi.fn().mockResolvedValue({ data: { success: true }, error: null })
		};
		const got = await userRpc(client, 'place_pixel', { p_x: 1 });
		expect('result' in got).toBe(true);
		if ('result' in got) expect(got.result).toEqual({ success: true });
		expect(client.rpc).toHaveBeenCalledWith('place_pixel', { p_x: 1 });
	});

	it('maps client-level failures to a 502', async () => {
		const client: RpcClient = {
			rpc: vi.fn().mockResolvedValue({ data: null, error: { message: 'boom' } })
		};
		const got = await userRpc(client, 'place_pixel', {});
		expect('error' in got).toBe(true);
		if ('error' in got) expect(got.error.status).toBe(502);
	});
});

describe('rpcTransportStatus (narrowed per CR PR #10 f9)', () => {
	it('maps GoTrue auth-class messages to 401', () => {
		expect(rpcTransportStatus('Auth session missing!')).toBe(401);
		expect(rpcTransportStatus('JWT expired')).toBe(401);
		expect(rpcTransportStatus('Invalid Refresh Token: refresh_token_not_found')).toBe(401);
		expect(rpcTransportStatus('otp_expired')).toBe(401);
		expect(rpcTransportStatus('Token is not valid')).toBe(401);
		expect(rpcTransportStatus('session expired, please sign in again')).toBe(401);
	});

	it('keeps 502-class messages at 502 — a bare "token" must not misclassify', () => {
		expect(rpcTransportStatus('Failed to fetch')).toBe(502);
		expect(rpcTransportStatus('connection timeout')).toBe(502);
		expect(rpcTransportStatus('token bucket is full')).toBe(502);
		expect(rpcTransportStatus('PostgREST 500: statement timeout')).toBe(502);
	});
});

describe('requireAdminSession (admin gate)', () => {
	const adminId = '11111111-1111-4111-8111-111111111111';

	it('401 before it even probes is_admin', async () => {
		const isAdmin = vi.fn().mockResolvedValue(true);
		const got = await requireAdminSession({ user: null, supabase: null }, isAdmin);
		expect('error' in got).toBe(true);
		if ('error' in got) expect(got.error.status).toBe(401);
		expect(isAdmin).not.toHaveBeenCalled();
	});

	it('403s non-admin sessions with the adminDenied body', async () => {
		const got = await requireAdminSession(fakeLocals(), async () => false);
		expect('error' in got).toBe(true);
		if ('error' in got) {
			expect(got.error.status).toBe(403);
			expect(await got.error.json()).toMatchObject({ error: 'permission_denied' });
		}
	});

	it('probes is_admin with the SESSION id, never a claimed one', async () => {
		const isAdmin = vi.fn().mockResolvedValue(true);
		const got = await requireAdminSession(fakeLocals(), isAdmin);
		expect('error' in got).toBe(false);
		expect(isAdmin).toHaveBeenCalledWith(adminId);
	});
});

it('unauthorized/adminDenied share the RPC error shapes', async () => {
	expect(unauthorized().status).toBe(401);
	expect(adminDenied().status).toBe(403);
	await expect(unauthorized().json()).resolves.toMatchObject({ error: 'unauthenticated' });
	await expect(adminDenied().json()).resolves.toMatchObject({ error: 'permission_denied' });
});
