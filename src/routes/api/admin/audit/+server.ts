// GET /api/admin/audit — admin_audit_log timeline, newest first. Session gate
// (ticket 013): 401 without a session, 403 without is_admin on the SESSION
// user — no claimed actor. No client read policy exists on the audit log; the
// dashboard reads it via the service role behind the gate.

import { json } from '@sveltejs/kit';
import type { RequestHandler } from './$types';
import { sbFetch } from '#lib/server/supabase';
import { isAdmin } from '#lib/server/admin';
import { requireAdminSession } from '#lib/server/session';
import type { AuditRow } from '#lib/admin';

export const GET: RequestHandler = async ({ url, locals }) => {
	const session = await requireAdminSession(locals, isAdmin);
	if ('error' in session) return session.error;

	const limitRaw = Number(url.searchParams.get('limit') ?? '50');
	const limit = Number.isSafeInteger(limitRaw) ? Math.min(Math.max(limitRaw, 1), 200) : 50;

	const rows = await sbFetch(
		`admin_audit_log?select=id,admin_id,action_type,target_type,target_id,description,created_at,profiles(display_name)` +
			`&order=created_at.desc&limit=${limit}`
	).then((r) => r.json() as Promise<AuditRow[]>);
	return json({ success: true, audit: rows });
};
