// Drawer route guards + golden paths (/api/favorites, /api/ink-jars) with a
// mocked user-scoped client: rpc for RPC routes, chainable from() for the
// RLS-scoped favourites read. No client-supplied actor reaches the RPC.

import { afterEach, describe, expect, it, vi, type Mock } from 'vitest';
import type { SupabaseClient, User } from '@supabase/supabase-js';

import { GET as jarsGET } from '../../routes/api/ink-jars/+server';
import { GET as favGET, POST as favPOST, DELETE as favDELETE } from '../../routes/api/favorites/+server';
import type { RpcClient, SessionLocals } from './session';

const SESSION_ID = 'aaaaaaaa-0000-4000-8000-00000000000a';
const DISTRICT_ID = 'dddddddd-0000-4000-8000-00000000000d';

interface Page {
	data: unknown;
	error: { message: string } | null;
}

/** Chainable from() mock: every select/eq/order is a passthrough, range()
 * resolves the next stubbed page. eqArgs records the filter values used. */
function fromMock(pages: Page[]): { from: Mock; eqArgs: unknown[][] } {
	const eqArgs: unknown[][] = [];
	let pageIndex = 0;
	const from = vi.fn(() => {
		const chain: Record<string, unknown> = {};
		chain.select = () => chain;
		chain.eq = (...args: unknown[]) => {
			eqArgs.push(args);
			return chain;
		};
		chain.order = () => chain;
		chain.range = () => {
			const page = pages[Math.min(pageIndex, pages.length - 1)];
			pageIndex += 1;
			return Promise.resolve(page);
		};
		return chain;
	});
	return { from, eqArgs };
}

function fakeLocals(
	rpcImpl: RpcClient['rpc'],
	fromImpl?: Mock
): { locals: SessionLocals; spy: Mock } {
	const spy = vi.fn(rpcImpl);
	const client = { rpc: spy, from: fromImpl };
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

	it('favorites GET -> 401', async () => {
		const res = await favGET(event({ locals: signedOutLocals(), method: 'GET' }));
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

	it('favorites GET -> 200, read scoped to the session user via their own client', async () => {
		const rows = [
			{ district_id: DISTRICT_ID, created_at: '2026-12-12T00:00:00Z' },
			{ district_id: 'dddddddd-0000-4000-8000-00000000000e', created_at: '2026-12-11T00:00:00Z' }
		];
		const { from, eqArgs } = fromMock([{ data: rows, error: null }]);
		const { locals } = fakeLocals(rpcResult({ success: true }), from);
		const res = await favGET(event({ locals, method: 'GET' }));
		expect(res.status).toBe(200);
		expect(from).toHaveBeenCalledWith('district_favorites');
		// The own-row scope is the session id, never a claimed actor.
		expect(eqArgs).toEqual([['profile_id', SESSION_ID]]);
		const body = (await res.json()) as { success: boolean; favorites: typeof rows };
		expect(body.success).toBe(true);
		expect(body.favorites).toEqual(rows);
	});

	it('favorites GET pages until a short page arrives (no silent truncation)', async () => {
		const full = Array.from({ length: 500 }, (_, i) => ({
			district_id: `dddddddd-0000-4000-8000-0000000000${String(i).padStart(2, '0')}`,
			created_at: '2026-12-12T00:00:00Z'
		}));
		const tail = [{ district_id: DISTRICT_ID, created_at: '2026-12-01T00:00:00Z' }];
		const { from } = fromMock([
			{ data: full, error: null },
			{ data: tail, error: null }
		]);
		const { locals } = fakeLocals(rpcResult({ success: true }), from);
		const res = await favGET(event({ locals, method: 'GET' }));
		expect(res.status).toBe(200);
		expect(from).toHaveBeenCalledTimes(2);
		const body = (await res.json()) as { favorites: unknown[] };
		expect(body.favorites).toHaveLength(501);
	});

	it('favorites GET read failure -> structured 502', async () => {
		const { from } = fromMock([{ data: null, error: { message: 'permission denied' } }]);
		const { locals } = fakeLocals(rpcResult({ success: true }), from);
		const res = await favGET(event({ locals, method: 'GET' }));
		expect(res.status).toBe(502);
		const body = (await res.json()) as { success: boolean; error: string };
		expect(body).toEqual({ success: false, error: 'read_failed', message: 'could not load favourites' });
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

describe('error mappings', () => {
	it('favorites POST district_not_found -> 404', async () => {
		const { locals } = fakeLocals(
			rpcResult({ success: false, error: 'district_not_found', message: 'no such district' })
		);
		const res = await favPOST(event({ locals, body: { district_id: DISTRICT_ID } }));
		expect(res.status).toBe(404);
	});

	it('favorites POST unexpected RPC failure -> 500 (matches ink-jars mapping)', async () => {
		const { locals } = fakeLocals(rpcResult({ success: false, error: 'boom', message: 'boom' }));
		const res = await favPOST(event({ locals, body: { district_id: DISTRICT_ID } }));
		expect(res.status).toBe(500);
	});

	it('ink-jars GET forbidden -> 403', async () => {
		const { locals } = fakeLocals(
			rpcResult({ success: false, error: 'forbidden', message: 'may only view your own ink jars' })
		);
		const res = await jarsGET(event({ locals, method: 'GET' }));
		expect(res.status).toBe(403);
	});

	it('RPC transport error -> 502 on both routes', async () => {
		const failing: RpcClient['rpc'] = vi
			.fn()
			.mockResolvedValue({ data: null, error: { message: 'network down' } });
		const favLocals = fakeLocals(failing);
		expect((await favPOST(event({ locals: favLocals.locals, body: { district_id: DISTRICT_ID } }))).status).toBe(502);
		const jarsLocals = fakeLocals(failing);
		expect((await jarsGET(event({ locals: jarsLocals.locals, method: 'GET' }))).status).toBe(502);
	});
});
