// Ticket 020: guard paths for the new drawer routes (/api/favorites,
// /api/ink-jars). Mirrors routes.test.ts: mocked user-scoped RPC client,
// session-only identity, no client-supplied actor reaches the RPC.

import { afterEach, describe, expect, it, vi, type Mock } from 'vitest';
import type { SupabaseClient, User } from '@supabase/supabase-js';

import { GET as jarsGET } from '../../routes/api/ink-jars/+server';
import { GET as favGET, POST as favPOST, DELETE as favDELETE } from '../../routes/api/favorites/+server';
import type { RpcClient, SessionLocals } from './session';

const SESSION_ID = 'aaaaaaaa-0000-4000-8000-00000000000a';
const DISTRICT_ID = 'dddddddd-0000-4000-8000-00000000000d';

function fakeLocals(rpcImpl: RpcClient['rpc']): { locals: SessionLocals; spy: Mock } {
	const spy = vi.fn(rpcImpl);
	const client: RpcClient = { rpc: spy as unknown as RpcClient['rpc'] };
	return {
		locals: {
			user: { id: SESSION_ID, email: 'a@example.test' } as User,
			supabase: client as unknown as SupabaseClient
		},
		spy
	};
}

function signedOutLocals(): SessionLocals {
	return { user: null, supabase: null };
}

function event<T>(over: {
	body?: unknown;
	locals: SessionLocals;
	method?: string;
}): T {
	const request = new Request('http://test.local/', {
		method: over.method ?? 'POST',
		body: over.body === undefined ? undefined : JSON.stringify(over.body)
	});
	return { params: {}, request, locals: over.locals } as unknown as T;
}

function rpcResult(data: unknown) {
	return vi.fn().mockResolvedValue({ data, error: null }) as Mock;
}

afterEach(() => {
	vi.unstubAllGlobals();
	vi.restoreAllMocks();
});

describe('unauthenticated callers are 401', () => {
	it('ink-jars GET -> 401', async () => {
		const res = await jarsGET(event({ locals: signedOutLocals(), method: 'GET' }));
		expect(res.status).toBe(401);
	});

	it('favorites POST -> 401', async () => {
		const res = await favPOST(event({ locals: signedOutLocals(), body: { district_id: DISTRICT_ID } }));
		expect(res.status).toBe(401);
	});

	it('favorites DELETE -> 401', async () => {
		const res = await favDELETE(
			event({ locals: signedOutLocals(), method: 'DELETE', body: { district_id: DISTRICT_ID } })
		);
		expect(res.status).toBe(401);
	});
});

describe('golden paths (mocked user client)', () => {
	it('ink-jars GET -> 200, session id bound into the RPC args', async () => {
		const { locals, spy } = fakeLocals(
			rpcResult({ success: true, jars: { ff0000: { total: 10, deployed: 4 } } })
		);
		const res = await jarsGET(event({ locals, method: 'GET' }));
		expect(res.status).toBe(200);
		expect(spy).toHaveBeenCalledWith('get_ink_jars', { p_user_id: SESSION_ID });
		const body = (await res.json()) as { jars?: Record<string, { total: number }> };
		expect(body.jars?.ff0000?.total).toBe(10);
	});

	it('favorites POST -> 200, no client-supplied actor in the RPC args', async () => {
		const { locals, spy } = fakeLocals(rpcResult({ success: true, favorited: true }));
		const res = await favPOST(
			event({ locals, body: { district_id: DISTRICT_ID, profile_id: 'evil-id' } })
		);
		expect(res.status).toBe(200);
		expect(spy).toHaveBeenCalledWith('set_district_favorite', {
			p_district_id: DISTRICT_ID,
			p_favorited: true
		});
	});

	it('favorites DELETE -> 200', async () => {
		const { locals, spy } = fakeLocals(rpcResult({ success: true, favorited: false }));
		const res = await favDELETE(
			event({ locals, method: 'DELETE', body: { district_id: DISTRICT_ID } })
		);
		expect(res.status).toBe(200);
		expect(spy).toHaveBeenCalledWith('set_district_favorite', {
			p_district_id: DISTRICT_ID,
			p_favorited: false
		});
	});

	it('favorites POST with a bad district_id -> 400, RPC never called', async () => {
		const { locals, spy } = fakeLocals(rpcResult({ success: true }));
		const res = await favPOST(event({ locals, body: { district_id: 'not-a-uuid' } }));
		expect(res.status).toBe(400);
		expect(spy).not.toHaveBeenCalled();
	});
});