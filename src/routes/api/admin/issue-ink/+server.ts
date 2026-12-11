// POST /api/admin/issue-ink (tickets 021, 023). Session gate: 401/403 from
// the SESSION identity. Body { profile_id, amount, color_hex, note?,
// color_name? } — the colour is ARBITRARY 6-hex (not just palette entries;
// the banker may even issue black/white, which players cannot). color_name
// is optional (ticket 023): a 1-64 char banker-set name upserted into the
// colour_names registry. Calls admin_issue_ink with the user's access token
// and p_admin_id = session user (in-SQL admin + identity binding = the
// authority; the RPC re-validates everything).

import { json } from '@sveltejs/kit';
import type { RequestHandler } from './$types';
import { isAdmin } from '#lib/server/admin';
import { requireAdminSession, userRpc } from '#lib/server/session';
import { rpcErrorStatus } from '#lib/server/errors';
import { parseIssueColor } from '#lib/district-econ';
import type { AdminRpcResult } from '#lib/admin';

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

export const POST: RequestHandler = async ({ request, locals }) => {
	const session = await requireAdminSession(locals, isAdmin);
	if ('error' in session) return session.error;

	const body = (await request.json().catch(() => null)) as {
		profile_id?: unknown;
		amount?: unknown;
		color_hex?: unknown;
		note?: unknown;
		color_name?: unknown;
	} | null;

	if (!body || typeof body.profile_id !== 'string' || !UUID_RE.test(body.profile_id)) {
		return json(
			{ success: false, error: 'bad_request', message: 'profile_id (uuid) required' },
			{ status: 400 }
		);
	}
	if (typeof body.amount !== 'number' || !Number.isSafeInteger(body.amount) || body.amount <= 0) {
		return json(
			{ success: false, error: 'bad_request', message: 'amount must be a positive integer' },
			{ status: 400 }
		);
	}
	if (typeof body.color_hex !== 'string' || parseIssueColor(body.color_hex) === null) {
		return json(
			{ success: false, error: 'bad_request', message: 'color_hex must be 6 hex characters' },
			{ status: 400 }
		);
	}
	if (body.note !== undefined && body.note !== null && typeof body.note !== 'string') {
		return json(
			{ success: false, error: 'bad_request', message: 'note must be a string' },
			{ status: 400 }
		);
	}

	// Colour name (ticket 023): optional; when present must be a non-empty
	// string of at most 64 characters (server-side mirror of the RPC guard).
	let colorName: string | null = null;
	if (body.color_name !== undefined && body.color_name !== null) {
		if (typeof body.color_name !== 'string') {
			return json(
				{ success: false, error: 'bad_request', message: 'color_name must be a string' },
				{ status: 400 }
			);
		}
		const trimmed = body.color_name.trim();
		if (trimmed === '' || trimmed.length > 64) {
			return json(
				{ success: false, error: 'bad_request', message: 'colour name must be 1-64 characters' },
				{ status: 400 }
			);
		}
		colorName = trimmed;
	}

	const called = await userRpc<AdminRpcResult>(session.client, 'admin_issue_ink', {
		p_admin_id: session.user.id,
		p_profile_id: body.profile_id,
		p_amount: body.amount,
		p_color_hex: parseIssueColor(body.color_hex),
		p_note: typeof body.note === 'string' ? body.note : null,
		p_color_name: colorName
	});
	if ('error' in called) return called.error;

	const result = called.result;
	return json(result, { status: result.success ? 200 : rpcErrorStatus(result.error) });
};
