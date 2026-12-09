// GET /api/admin/audit — admin_audit_log timeline, newest first. No client
// read policy exists on the audit log; the dashboard reads it via the service
// role behind the server-side admin gate.

import { json } from '@sveltejs/kit';
import type { RequestHandler } from './$types';
import { sbFetch } from '#lib/server/supabase';
import { adminDenied, isAdmin, UUID_RE } from '#lib/server/admin';
import type { AuditRow } from '#lib/admin';

export const GET: RequestHandler = async ({ url }) => {
	const actor = url.searchParams.get('actor');
	if (!actor || !UUID_RE.test(actor)) {
		return json({ success: false, error: 'bad_request', message: 'actor required' }, { status: 400 });
	}
	if (!(await isAdmin(actor))) return json(adminDenied(), { status: 403 });

	const limitRaw = Number(url.searchParams.get('limit') ?? '50');
	const limit = Number.isSafeInteger(limitRaw) ? Math.min(Math.max(limitRaw, 1), 200) : 50;

	const rows = await sbFetch(
		`admin_audit_log?select=id,admin_id,action_type,target_type,target_id,description,created_at,profiles(display_name)` +
			`&order=created_at.desc&limit=${limit}`
	).then((r) => r.json() as Promise<AuditRow[]>);
	return json({ success: true, audit: rows });
};
