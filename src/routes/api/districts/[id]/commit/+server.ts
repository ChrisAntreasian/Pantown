// POST /api/districts/[id]/commit { ops[] } -> batch place/reclaim commit
//
// One request commits a buffered section in order, stopping at first failure.
// The RPCs remain authoritative; this route is only orchestration.

import { json } from '@sveltejs/kit';
import type { RequestHandler } from './$types';
import { rpcErrorStatus } from '#lib/server/errors';
import { requireSession, userRpc } from '#lib/server/session';
import { UUID_RE } from '#lib/uuid';
import type { CanvasRpcResult } from '#lib/canvas';
import { MAX_OPS_PER_COMMIT, type EditOp } from '#lib/editBuffer';

interface CommitRequest {
	ops?: unknown;
}

interface CommitFailure {
	index: number;
	error?: string;
	message?: string;
	status: number;
}

interface CommitResponse {
	success: boolean;
	succeeded: number;
	total: number;
	failure: CommitFailure | null;
}

function isValidOp(value: unknown): value is EditOp {
	if (!value || typeof value !== 'object') return false;
	const op = value as Partial<EditOp>;
	if (!Number.isInteger(op.x) || !Number.isInteger(op.y)) return false;
	if (op.kind !== 'place' && op.kind !== 'reclaim') return false;
	if (op.kind === 'place') {
		return typeof op.color === 'string' && /^[0-9A-Fa-f]{6}$/.test(op.color);
	}
	return true;
}

export const POST: RequestHandler = async ({ params, request, locals }) => {
	if (!UUID_RE.test(params.id)) {
		return json({ success: false, error: 'invalid_id', message: 'invalid district id' }, { status: 400 });
	}
	const session = requireSession(locals);
	if ('error' in session) return session.error;

	const body = (await request.json().catch(() => null)) as CommitRequest | null;
	if (!body || !Array.isArray(body.ops)) {
		return json(
			{ success: false, error: 'invalid_request', message: 'ops array is required' },
			{ status: 400 }
		);
	}
	if (body.ops.length > MAX_OPS_PER_COMMIT) {
		return json(
			{
				success: false,
				error: 'too_many_ops',
				message: `commit at most ${MAX_OPS_PER_COMMIT} changes at a time`
			},
			{ status: 400 }
		);
	}
	const ops: EditOp[] = [];
	for (const op of body.ops) {
		if (!isValidOp(op)) {
			return json(
				{ success: false, error: 'invalid_request', message: 'ops must be valid place/reclaim edits' },
				{ status: 400 }
			);
		}
		ops.push(op);
	}

	let succeeded = 0;
	for (let i = 0; i < ops.length; i += 1) {
		const op = ops[i];
		const called =
			op.kind === 'place'
				? await userRpc<CanvasRpcResult>(session.client, 'place_pixel', {
						p_user_id: session.user.id,
						p_district_id: params.id,
						p_x: op.x,
						p_y: op.y,
						p_color_hex: op.color
					})
				: await userRpc<CanvasRpcResult>(session.client, 'reclaim_pixel', {
						p_user_id: session.user.id,
						p_district_id: params.id,
						p_x: op.x,
						p_y: op.y
					});
		if ('error' in called) {
			const status = called.error.status || 502;
			return json(
				{
					success: false,
					succeeded,
					total: ops.length,
					failure: { index: i, error: 'rpc_failed', message: 'RPC call failed', status }
				},
				{ status }
			);
		}
		const result = called.result;
		if (!result.success) {
			const status = rpcErrorStatus(result.error);
			return json(
				{
					success: false,
					succeeded,
					total: ops.length,
					failure: { index: i, error: result.error, message: result.message, status }
				},
				{ status }
			);
		}
		succeeded += 1;
	}

	return json({
		success: true,
		succeeded,
		total: ops.length,
		failure: null
	});
};
