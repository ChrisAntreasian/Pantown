// Ticket 013 (F4): route-guard golden paths. Each mutation route is exercised
// through its exported handler with a mocked user-scoped RPC client:
//   * unauthenticated -> 401 (no session, no bypass),
//   * signed-in golden path -> 200 with the SESSION user bound into the RPC
//     args (a body-claimed user_id must never reach the call),
//   * acting as another user -> the RPC's forbidden result maps to 403.
// The real auth.uid() binding lives in SQL — docs/tickets/verification/013.sql
// covers it against the live stack.

import { afterEach, describe, expect, it, vi, type Mock } from 'vitest';
import type { SupabaseClient, User } from '@supabase/supabase-js';

import { POST as pixelsPOST, DELETE as pixelsDELETE } from '../../routes/api/districts/[id]/pixels/+server';
import { POST as claimsPOST } from '../../routes/api/districts/[id]/claims/+server';
import { POST as bidsPOST } from '../../routes/api/auctions/[id]/bids/+server';
import { POST as objectiveCheckPOST } from '../../routes/api/onboarding/check/+server';
import { POST as encounterCheckPOST } from '../../routes/api/encounters/[id]/check/+server';
import { POST as adminParamsPOST } from '../../routes/api/admin/parameters/+server';
import { POST as issueInkPOST } from '../../routes/api/admin/issue-ink/+server';
import { POST as signupPOST } from '../../routes/api/signup/+server';
import type { RpcClient, SessionLocals } from './session';

const SESSION_ID = 'aaaaaaaa-0000-4000-8000-00000000000a';
const DISTRICT_ID = 'dddddddd-0000-4000-8000-00000000000d';
const AUCTION_ID = 'bbbbbbbb-0000-4000-8000-00000000000b';
const ENCOUNTER_ID = 'cccccccc-0000-4000-8000-00000000000c';

function fakeLocals(
	rpcImpl: RpcClient['rpc']
): { locals: SessionLocals; client: RpcClient; spy: Mock } {
	const spy = vi.fn(rpcImpl);
	const client: RpcClient = { rpc: spy as unknown as RpcClient['rpc'] };
	return {
		locals: {
			user: { id: SESSION_ID, email: 'a@example.test' } as User,
			supabase: client as unknown as SupabaseClient
		},
		client,
		spy
	};
}

function signedOutLocals(): SessionLocals {
	return { user: null, supabase: null };
}

/** Build a minimal fake event, cast to whatever the handler under test wants. */
function event<T>(over: {
	params?: Record<string, string>;
	body?: unknown;
	locals: SessionLocals;
	method?: string;
}): T {
	const request = new Request('http://test.local/', {
		method: over.method ?? 'POST',
		body: over.body === undefined ? undefined : JSON.stringify(over.body)
	});
	return {
		params: over.params ?? {},
		request,
		locals: over.locals
	} as unknown as T;
}

function rpcResult(data: unknown) {
	return vi.fn().mockResolvedValue({ data, error: null }) as Mock;
}

afterEach(() => {
	vi.unstubAllGlobals();
	vi.restoreAllMocks();
});

describe('unauthenticated callers are 401 on every player mutation route', () => {
	const routes: Array<[string, () => Promise<Response>]> = [
		['pixels POST', async () => pixelsPOST(event({ locals: signedOutLocals() }))],
		[
			'pixels DELETE',
			async () => pixelsDELETE(event({ locals: signedOutLocals(), method: 'DELETE' }))
		],
		['claims POST', async () => claimsPOST(event({ locals: signedOutLocals() }))],
		['bids POST', async () => bidsPOST(event({ locals: signedOutLocals() }))],
		['onboarding check POST', async () => objectiveCheckPOST(event({ locals: signedOutLocals() }))],
		['encounter check POST', async () => encounterCheckPOST(event({ locals: signedOutLocals() }))],
		['admin parameters POST', async () => adminParamsPOST(event({ locals: signedOutLocals() }))],
		['admin issue-ink POST', async () => issueInkPOST(event({ locals: signedOutLocals() }))],
		['signup POST', async () => signupPOST(event({ locals: signedOutLocals() }))]
	];

	for (const [name, run] of routes) {
		it(`${name} -> 401`, async () => {
			const res = await run();
			expect(res.status).toBe(401);
		});
	}
});

describe('golden paths (mocked user client)', () => {
	it('place pixel -> 200, session id bound into the RPC args', async () => {
		const { locals, spy } = fakeLocals(rpcResult({ success: true, ink_spent: 10, tax: 1 }));
		const res = await pixelsPOST(
			event({
				params: { id: DISTRICT_ID },
				body: { x: 3, y: 4, color_hex: 'ff2d2d' },
				locals
			})
		);
		expect(res.status).toBe(200);
		expect(spy).toHaveBeenCalledWith('place_pixel', {
			p_user_id: SESSION_ID,
			p_district_id: DISTRICT_ID,
			p_x: 3,
			p_y: 4,
			p_color_hex: 'ff2d2d'
		});
	});

	it('reclaim pixel -> 200', async () => {
		const { locals } = fakeLocals(rpcResult({ success: true, ink_received: 9, tax: 1 }));
		const res = await pixelsDELETE(
			event({ params: { id: DISTRICT_ID }, body: { x: 1, y: 1 }, locals, method: 'DELETE' })
		);
		expect(res.status).toBe(200);
	});

	it('claim district -> 200', async () => {
		const { locals, spy } = fakeLocals(
			rpcResult({ success: true, outcome: 'pending', window_hours: 24 })
		);
		const res = await claimsPOST(
			event({ params: { id: DISTRICT_ID }, body: {}, locals })
		);
		expect(res.status).toBe(200);
		expect(spy).toHaveBeenCalledWith('claim_district', {
			p_user_id: SESSION_ID,
			p_district_id: DISTRICT_ID
		});
	});

	it('bid -> 200 with integer amount only', async () => {
		const { locals, spy } = fakeLocals(rpcResult({ success: true, amount: 50 }));
		const ok = await bidsPOST(
			event({ params: { id: AUCTION_ID }, body: { amount: 50 }, locals })
		);
		expect(ok.status).toBe(200);
		expect(spy).toHaveBeenCalledWith('place_bid', {
			p_user_id: SESSION_ID,
			p_auction_id: AUCTION_ID,
			p_amount: 50
		});
		const bad = await bidsPOST(
			event({ params: { id: AUCTION_ID }, body: { amount: 1.5 }, locals })
		);
		expect(bad.status).toBe(400);
	});

	it('objective check -> 200', async () => {
		const { locals } = fakeLocals(rpcResult({ success: true, rewarded: [] }));
		const res = await objectiveCheckPOST(event({ locals }));
		expect(res.status).toBe(200);
	});

	it('encounter check -> 200', async () => {
		const { locals } = fakeLocals(rpcResult({ success: true, detected: false }));
		const res = await encounterCheckPOST(
			event({ params: { id: ENCOUNTER_ID }, locals })
		);
		expect(res.status).toBe(200);
	});

	it('signup -> 201 for a session user without a profile', async () => {
		const { locals, spy } = fakeLocals(
			rpcResult({ success: true, profile_id: SESSION_ID, home_district_id: DISTRICT_ID })
		);
		const res = await signupPOST(event({ body: { display_name: 'Newcomer' }, locals }));
		expect(res.status).toBe(201);
		expect(spy).toHaveBeenCalledWith('sign_up', { p_display_name: 'Newcomer' });
	});
});

describe('acting as another user', () => {
	it('a body-claimed user_id never reaches the RPC; the session wins', async () => {
		const { locals, spy } = fakeLocals(rpcResult({ success: true }));
		await pixelsPOST(
			event({
				params: { id: DISTRICT_ID },
				body: { user_id: 'eeeeeeee-0000-4000-8000-00000000000e', x: 0, y: 0, color_hex: 'ff2d2d' },
				locals
			})
		);
		const args = spy.mock.calls[0][1] as Record<string, unknown>;
		expect(args.p_user_id).toBe(SESSION_ID);
		expect(JSON.stringify(spy.mock.calls[0])).not.toContain('eeeeeeee');
	});

	it('RPC forbidden result maps to 403 (binding refusal)', async () => {
		const { locals } = fakeLocals(
			rpcResult({ success: false, error: 'forbidden', message: 'not your pixel' })
		);
		const res = await pixelsPOST(
			event({
				params: { id: DISTRICT_ID },
				body: { x: 0, y: 0, color_hex: 'ff2d2d' },
				locals
			})
		);
		expect(res.status).toBe(403);
	});

	it('signup for an account that already has a profile -> 409', async () => {
		const { locals } = fakeLocals(
			rpcResult({ success: false, error: 'profile_exists', message: 'already has a profile' })
		);
		const res = await signupPOST(event({ body: { display_name: 'Twice' }, locals }));
		expect(res.status).toBe(409);
	});
});

describe('editing another player’s district (RPC backstop)', () => {
	// The UI gates Edit mode to public/own districts (canEditDistrict); these
	// exercise the server path that rejects writes into another player's
	// district cells when a crafted request slips through.
	it('placing on another player’s occupied cell -> cell_occupied maps to 409', async () => {
		const { locals, spy } = fakeLocals(
			rpcResult({ success: false, error: 'cell_occupied', message: 'that cell belongs to another player' })
		);
		const res = await pixelsPOST(
			event({
				params: { id: DISTRICT_ID },
				body: { x: 0, y: 0, color_hex: 'ff2d2d' },
				locals
			})
		);
		expect(res.status).toBe(409);
		expect(spy).toHaveBeenCalledWith('place_pixel', expect.objectContaining({ p_user_id: SESSION_ID }));
	});

	it('reclaiming another player’s pixel -> not_your_pixel maps to 409', async () => {
		const { locals } = fakeLocals(
			rpcResult({ success: false, error: 'not_your_pixel', message: 'that pixel belongs to another player' })
		);
		const res = await pixelsDELETE(
			event({ params: { id: DISTRICT_ID }, body: { x: 1, y: 1 }, locals, method: 'DELETE' })
		);
		expect(res.status).toBe(409);
	});
});

describe('admin routes (session gate, mocked isAdmin probe)', () => {
	// The admin parameters route probes profiles.is_admin via the service key
	// (lib/server/admin.ts -> sbFetch); stub fetch for the probe only.
	function stubIsAdmin(isAdmin: boolean) {
		// Fresh Response per call: a Response body can only be read once, and
		// tests here may hit the probe multiple times.
		vi.stubGlobal('fetch', vi.fn().mockImplementation(async () =>
			new Response(JSON.stringify([{ is_admin: isAdmin }]), { status: 200 })
		));
	}

	it('non-admin session -> 403, no RPC call', async () => {
		stubIsAdmin(false);
		const { locals, spy } = fakeLocals(rpcResult({ success: true }));
		const res = await adminParamsPOST(
			event({ body: { key: 'pixel_ink_cost', value: 5 }, locals })
		);
		expect(res.status).toBe(403);
		expect(spy).not.toHaveBeenCalled();
	});

	it('admin session -> RPC runs with p_admin_id = session user', async () => {
		stubIsAdmin(true);
		const { locals, spy } = fakeLocals(rpcResult({ success: true }));
		const res = await adminParamsPOST(
			event({ body: { key: 'pixel_ink_cost', value: 5 }, locals })
		);
		expect(res.status).toBe(200);
		expect(spy).toHaveBeenCalledWith('admin_set_parameter', {
			p_admin_id: SESSION_ID,
			p_key: 'pixel_ink_cost',
			p_value: 5
		});
	});

	// Ticket 023: issue-ink gains an optional colour name (registry upsert).
	const issueBody = {
		profile_id: 'ffffffff-0000-4000-8000-00000000000f',
		amount: 100,
		color_hex: 'ff2d2d'
	};

	it('issue-ink without color_name -> p_color_name null (registry untouched)', async () => {
		stubIsAdmin(true);
		const { locals, spy } = fakeLocals(rpcResult({ success: true }));
		const res = await issueInkPOST(event({ body: issueBody, locals }));
		expect(res.status).toBe(200);
		expect(spy).toHaveBeenCalledWith('admin_issue_ink', {
			p_admin_id: SESSION_ID,
			p_profile_id: issueBody.profile_id,
			p_amount: 100,
			p_color_hex: 'ff2d2d',
			p_note: null,
			p_color_name: null
		});
	});

	it('issue-ink with color_name -> trimmed name reaches the RPC', async () => {
		stubIsAdmin(true);
		const { locals, spy } = fakeLocals(rpcResult({ success: true }));
		const res = await issueInkPOST(
			event({ body: { ...issueBody, color_name: '  Sunset  ' }, locals })
		);
		expect(res.status).toBe(200);
		const args = spy.mock.calls[0][1] as Record<string, unknown>;
		expect(args.p_color_name).toBe('Sunset');
	});

	it('issue-ink rejects empty / oversized / non-string colour names', async () => {
		stubIsAdmin(true);
		const { locals, spy } = fakeLocals(rpcResult({ success: true }));
		const empty = await issueInkPOST(
			event({ body: { ...issueBody, color_name: '   ' }, locals })
		);
		expect(empty.status).toBe(400);
		const long = await issueInkPOST(
			event({ body: { ...issueBody, color_name: 'x'.repeat(65) }, locals })
		);
		expect(long.status).toBe(400);
		const wrongType = await issueInkPOST(
			event({ body: { ...issueBody, color_name: 42 }, locals })
		);
		expect(wrongType.status).toBe(400);
		expect(spy).not.toHaveBeenCalled();
	});
});
