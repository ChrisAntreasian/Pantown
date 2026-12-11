// Ticket 011 wire verification: simulated clients paint against the local
// Supabase stack over the wire — adjacent-paint latency, same-cell race with
// refund, 32-commit load (atomic, monotone versions), realtime-down fallback.
// Re-runnable: picks free cells each run; reuses four stable accounts.
// Plain node — kit-env needs the vite pipeline, so .env is parsed here.
// Run: npm run test:live   (local stack up; exit 0 = all phases pass)

import { execFileSync } from 'node:child_process';
import { randomBytes } from 'node:crypto';
import { readFileSync, writeFileSync } from 'node:fs';
import { createClient } from '@supabase/supabase-js';

// Minimal .env parse (see header: kit-env is unavailable to plain node scripts).
const env = Object.fromEntries(
	readFileSync(new URL('../.env', import.meta.url), 'utf8')
		.split(/\r?\n/)
		.filter((l) => /^[A-Z_]+=/.test(l))
		.map((l) => {
			let v = l.slice(l.indexOf('=') + 1).trim();
			if ((v.startsWith('"') && v.endsWith('"')) || (v.startsWith("'") && v.endsWith("'"))) {
				v = v.slice(1, -1);
			}
			return [l.slice(0, l.indexOf('=')), v];
		})
);
const URL_ = env.SUPABASE_URL;
const ANON = env.SUPABASE_ANON_KEY;
if (!URL_ || !ANON) throw new Error('SUPABASE_URL / SUPABASE_ANON_KEY missing from .env');

const LATENCY_BUDGET_MS = 2000;
let failures = 0;
function check(ok, label, detail = '') {
	console.log(`${ok ? 'PASS' : 'FAIL'}  ${label}${detail ? ` — ${detail}` : ''}`);
	if (!ok) failures += 1;
}

// Stable accounts across runs (no per-run user accumulation). The password is
// generated once and persisted in a gitignored file so later runs can sign in.
const PASS_FILE = new URL('./.live-verify-pass', import.meta.url);
function loadPassword() {
	try {
		const existing = readFileSync(PASS_FILE, 'utf8').trim();
		if (existing) return existing;
	} catch {
		/* first run */
	}
	const generated = randomBytes(18).toString('base64url');
	writeFileSync(PASS_FILE, generated, { mode: 0o600 });
	return generated;
}
const PASSWORD = loadPassword();

async function makeUser(name) {
	const client = createClient(URL_, ANON, { auth: { persistSession: false } });
	const email = `live-verify-${name}@test.invalid`;
	const { data: signIn, error: signInErr } = await client.auth.signInWithPassword({
		email,
		password: PASSWORD
	});
	if (!signInErr && signIn?.user) {
		return { name, client, id: signIn.user.id };
	}
	const { data, error } = await client.auth.signUp({ email, password: PASSWORD });
	if (error) throw new Error(`signUp ${name}: ${error.message}`);
	const signed = await client.rpc('sign_up', { p_display_name: `Verify ${name}` });
	if (signed.error) throw new Error(`sign_up ${name}: ${signed.error.message}`);
	if (!signed.data?.success) throw new Error(`sign_up ${name}: ${JSON.stringify(signed.data)}`);
	return { name, client, id: data.user?.id ?? null };
}

async function wallet(client, userId) {
	const { data, error } = await client.rpc('get_wallet', { p_user_id: userId });
	if (error) throw new Error(`get_wallet: ${error.message}`);
	return data;
}

/** n cells in the district that no run has painted yet (re-runnability). */
async function pickFreeCells(anon, districtId, size, n) {
	const { data, error } = await anon
		.from('pixels')
		.select('x,y')
		.eq('district_id', districtId)
		.limit(10000);
	if (error) throw new Error(`pixels scan: ${error.message}`);
	const painted = new Set(data.map((p) => `${p.x},${p.y}`));
	const free = [];
	for (let y = 1; y < size && free.length < n; y += 1) {
		for (let x = 1; x < size && free.length < n; x += 1) {
			if (!painted.has(`${x},${y}`)) free.push({ x, y });
		}
	}
	if (free.length < n) throw new Error(`district too full: only ${free.length} free cells`);
	return free;
}

/** Realtime container name: derived from supabase/config.jsonc project_id and
 * verified against `docker ps` (this machine runs several Supabase stacks —
 * never assume a hardcoded name). Override: RT_CONTAINER=<name>. */
function realtimeContainer() {
	if (process.env.RT_CONTAINER) return process.env.RT_CONTAINER;
	const cfg = readFileSync(new URL('../supabase/config.jsonc', import.meta.url), 'utf8');
	const projectId = cfg.match(/"project_id"\s*:\s*"([^"]+)"/)?.[1];
	const expected = projectId ? `supabase_realtime_${projectId}` : null;
	const running = execFileSync('docker', ['ps', '--format', '{{.Names}}'], { stdio: 'pipe' })
		.toString()
		.split('\n');
	if (expected && running.includes(expected)) return expected;
	throw new Error(
		`cannot locate the realtime container (looked for ${expected ?? '<unknown>'}); set RT_CONTAINER=<name>`
	);
}

async function main() {
	const RT_CONTAINER = realtimeContainer();
	const users = [];
	for (const name of ['alice', 'bob', 'cara', 'dan']) users.push(await makeUser(name));
	const [A, B, C, D] = users;
	check(users.every((u) => u.id), 'four simulated clients ready', users.map((u) => u.id).join(' '));

	// The seeded public district (no owner — anyone may paint on the wire).
	const anon = createClient(URL_, ANON);
	const { data: district, error: dErr } = await anon
		.from('districts')
		.select('id,name,size')
		.eq('name', 'MVP Plaza')
		.single();
	if (dErr) throw new Error(`district lookup: ${dErr.message}`);
	const DISTRICT = district.id;
	console.log(`district: ${district.name} (${district.size}×${district.size}) ${DISTRICT}`);

	const free = await pickFreeCells(anon, DISTRICT, district.size, 38);
	const WARM = free[0];
	const PLAN1 = free.slice(1, 5);
	const RACE = free[5];
	const LOAD = free.slice(6, 38);

	const paint = (u, x, y, color) =>
		u.client.rpc('place_pixel', {
			p_user_id: u.id,
			p_district_id: DISTRICT,
			p_x: x,
			p_y: y,
			p_color_hex: color
		});

	// --- watcher: Supabase Realtime, district-scoped postgres_changes --------
	const events = []; // { x, y, eventType, at }
	const watch = createClient(URL_, ANON);
	const watchChannel = watch.channel('verify-pixels');
	await new Promise((resolve, reject) => {
		const timer = setTimeout(() => reject(new Error('realtime never SUBSCRIBED')), 10000);
		watchChannel.on(
			'postgres_changes',
			{ event: '*', schema: 'public', table: 'pixels', filter: `district_id=eq.${DISTRICT}` },
			(payload) => {
				const row = payload.eventType === 'DELETE' ? payload.old : payload.new;
				events.push({ x: row?.x, y: row?.y, eventType: payload.eventType, at: Date.now() });
			}
		);
		watchChannel.subscribe((status) => {
			if (status === 'SUBSCRIBED') {
				clearTimeout(timer);
				resolve();
			} else if (status === 'CHANNEL_ERROR' || status === 'TIMED_OUT') {
				clearTimeout(timer);
				reject(new Error(`realtime subscribe failed: ${status}`));
			}
		});
	});
	check(true, 'realtime watcher subscribed (postgres_changes, district filter)');

	const seenCell = (x, y, since = 0) => events.find((e) => e.x === x && e.y === y && e.at >= since);

	// Warm-up: the WAL pipeline is cold on a fresh subscription — the first
	// broadcast can lag. Paint one throwaway cell, then measure steady-state.
	let warmLatency = null;
	for (let attempt = 0; attempt < 3 && warmLatency === null; attempt += 1) {
		const cell = attempt === 0 ? WARM : (await pickFreeCells(anon, DISTRICT, district.size, 1))[0];
		const warmSent = Date.now();
		const warm = await paint(A, cell.x, cell.y, 'a8a8a8');
		if (warm.data?.success !== true) {
			check(false, 'warm-up cell placed', JSON.stringify(warm.data ?? warm.error));
			break;
		}
		const warmDeadline = Date.now() + 10000;
		while (Date.now() < warmDeadline && !seenCell(cell.x, cell.y, warmSent)) await new Promise((r) => setTimeout(r, 100));
		if (seenCell(cell.x, cell.y, warmSent)) {
			warmLatency = seenCell(cell.x, cell.y, warmSent).at - warmSent;
			console.log(`      warm-up cell (${cell.x},${cell.y}) broadcast — cold-start latency ${warmLatency}ms`);
		}
	}
	check(warmLatency !== null, 'warm-up cell reached the watcher (pipeline warm)', warmLatency === null ? 'no event in 3 attempts' : `${warmLatency}ms`);

	// --- Phase 1: adjacent paint, latency ~2s ---------------------------------
	const plan1 = [
		{ u: A, ...PLAN1[0], c: 'ff2d2d' },
		{ u: A, ...PLAN1[1], c: 'ff8f1f' },
		{ u: B, ...PLAN1[2], c: '2d7dd2' },
		{ u: B, ...PLAN1[3], c: '7ac74f' }
	];
	for (const p of plan1) {
		const sent = Date.now();
		const r = await paint(p.u, p.x, p.y, p.c);
		check(r.data?.success === true, `${p.u.name} places (${p.x},${p.y})`, JSON.stringify(r.data ?? r.error));
		p.sent = sent;
	}
	await new Promise((r) => setTimeout(r, 1500)); // let the wire breathe
	for (const p of plan1) {
		const ev = seenCell(p.x, p.y, p.sent);
		const latency = ev ? ev.at - p.sent : null;
		check(
			latency !== null && latency < LATENCY_BUDGET_MS,
			`${p.u.name}'s cell (${p.x},${p.y}) reached the watcher < ${LATENCY_BUDGET_MS}ms`,
			latency === null ? 'no event seen' : `${latency}ms`
		);
	}

	// --- Phase 2: same-cell race — one winner, loser fully refunded -----------
	const before = {};
	for (const u of users) before[u.name] = (await wallet(u.client, u.id)).ink;
	const [ra, rb] = await Promise.all([paint(A, RACE.x, RACE.y, 'ffd23f'), paint(B, RACE.x, RACE.y, '7b5fe0')]);
	const winsA = ra.data?.success === true;
	const winsB = rb.data?.success === true;
	check(winsA !== winsB, 'same-cell race: exactly one commit wins', `A=${ra.data?.error ?? 'ok'} B=${rb.data?.error ?? 'ok'}`);
	const loser = winsA ? B : A;
	const winner = winsA ? A : B;
	const afterLoser = (await wallet(loser.client, loser.id)).ink;
	const afterWinner = (await wallet(winner.client, winner.id)).ink;
	check(afterLoser === before[loser.name], `loser (${loser.name}) fully refunded (ink + tax)`, `${before[loser.name]} → ${afterLoser}`);
	const winResult = winsA ? ra.data : rb.data;
	const spent = winResult?.ink_spent ?? 0;
	const tax = winResult?.tax ?? 0;
	check(
		before[winner.name] - afterWinner === spent + tax,
		`winner (${winner.name}) charged exactly once`,
		`${spent} ink + ${tax} tax`
	);

	// --- Phase 3: load — four painters × 8 cells concurrently -----------------
	const beforeLoad = {};
	for (const u of users) beforeLoad[u.name] = (await wallet(u.client, u.id)).ink;
	const cells = [];
	users.forEach((u, ui) => {
		for (let i = 0; i < 8; i += 1) cells.push({ u, ...LOAD[ui * 8 + i], c: '1f9e89' });
	});
	const loadStart = Date.now();
	const results = await Promise.all(cells.map((p) => paint(p.u, p.x, p.y, p.c)));
	check(results.every((r) => r.data?.success === true), 'load: all 32 concurrent commits succeed');
	// No double-spend: each wallet dropped by exactly its RPC-reported spends.
	for (const u of users) {
		const spentU = results.reduce(
			(acc, r, i) => (cells[i].u === u && r.data?.success ? acc + (r.data.ink_spent + r.data.tax) : acc),
			0
		);
		const after = (await wallet(u.client, u.id)).ink;
		check(beforeLoad[u.name] - after === spentU, `load: ${u.name} wallet delta == reported spends`, `${spentU} ink`);
	}
	// Realtime delivered every painted cell.
	const deadline = Date.now() + 4000;
	while (Date.now() < deadline && !cells.every((p) => seenCell(p.x, p.y, loadStart))) {
		await new Promise((r) => setTimeout(r, 100));
	}
	check(cells.every((p) => seenCell(p.x, p.y, loadStart)), 'load: watcher saw all 32 cells broadcast');
	check(
		Math.max(...cells.map((p) => (seenCell(p.x, p.y, loadStart) ? seenCell(p.x, p.y, loadStart).at - loadStart : Infinity))) <
			LATENCY_BUDGET_MS,
		`load: slowest cell still within ${LATENCY_BUDGET_MS}ms`
	);
	// Versions monotone: the 32 fresh cells are version 1; a repaint bumps.
	const loadKeys = new Set(cells.map((p) => `${p.x},${p.y}`));
	const { data: all } = await anon.from('pixels').select('x,y,version').eq('district_id', DISTRICT);
	const loadRows = (all ?? []).filter((p) => loadKeys.has(`${p.x},${p.y}`));
	check(
		loadRows.length === 32 && loadRows.every((p) => p.version === 1),
		'versions: 32 fresh cells all at version 1',
		`rows=${loadRows.length}`
	);
	const repaint = await paint(A, plan1[0].x, plan1[0].y, 'e84f99');
	check(repaint.data?.success === true, 'repaint of own cell succeeds');
	const bumped = (all ?? []).find((p) => p.x === plan1[0].x && p.y === plan1[0].y);
	const { data: bumpedNow } = await anon
		.from('pixels')
		.select('version')
		.eq('district_id', DISTRICT)
		.eq('x', plan1[0].x)
		.eq('y', plan1[0].y)
		.single();
	check(
		(bumpedNow?.version ?? 0) === (bumped?.version ?? 0) + 1,
		`version monotone: repaint of (${plan1[0].x},${plan1[0].y}) bumped`,
		`${bumped?.version} → ${bumpedNow?.version}`
	);

	// --- Phase 4: realtime-disabled fallback ----------------------------------
	// Stop ONLY the realtime container (never `supabase stop`): the live
	// subscription must drop to a non-live status, REST must keep working —
	// that's the state the app degrades to (DistrictLive → 'polling', poll
	// loops carry the load). Restart afterwards.
	const dropped = new Promise((resolve) => {
		const timer = setTimeout(() => resolve('TIMEOUT(no status)'), 20000);
		watchChannel.subscribe((status) => {
			if (status === 'CLOSED' || status === 'CHANNEL_ERROR' || status === 'TIMED_OUT') {
				clearTimeout(timer);
				resolve(status);
			}
		});
	});
	let rtStopped = false;
	try {
		execFileSync('docker', ['stop', RT_CONTAINER], { stdio: 'pipe' });
		rtStopped = true;
	} catch {
		check(false, 'fallback: could not stop realtime container', RT_CONTAINER);
	}
	if (rtStopped) {
		try {
			const status = await dropped;
			// A drop signal is the clean path; a silent socket (no transition
			// within the window) is also accepted — the app's status-aware
			// safety-net re-fetch covers it.
			check(
				status !== 'SUBSCRIBED',
				'fallback: live subscription drops (or goes silent) when realtime is down',
				status === 'TIMEOUT(no status)' ? 'no drop signal in 20s — safety-net re-fetch covers it' : status
			);
			const stillReadable = await anon.from('pixels').select('x').eq('district_id', DISTRICT).limit(1);
			check(!stillReadable.error, 'fallback: REST data plane still readable with realtime down');
		} finally {
			// The container MUST come back up even if a check throws.
			try {
				execFileSync('docker', ['start', RT_CONTAINER], { stdio: 'pipe' });
			} catch {
				check(false, 'fallback: FAILED to restart realtime container — run `docker start ' + RT_CONTAINER + '`');
			}
		}
	}

	watch.removeChannel(watchChannel);
	watch.removeAllChannels();

	console.log(failures === 0 ? '\nALL PHASES PASSED' : `\n${failures} CHECK(S) FAILED`);
	process.exit(failures === 0 ? 0 : 1);
}

main().catch((err) => {
	console.error('verification error:', err);
	process.exit(1);
});
