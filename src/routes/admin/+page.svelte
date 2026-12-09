<script lang="ts">
	// Admin dashboard (ticket 010): banker controls in one place — parameters
	// (rendered GENERICAALLY from the bank_parameters registry), a read-only
	// ledger explorer, the admin audit timeline, and the encounter scheduler
	// (commissions + boss events with announcement preview).
	//
	// Server-side gating: +page.server.ts 403s non-admins before this renders,
	// and every /api/admin route re-checks server-side. All mutations go
	// through the audited admin RPCs (admin_set_parameter,
	// admin_schedule_commission, schedule_boss_event) — nothing privileged is
	// written from here directly.
	import { onMount } from 'svelte';
	import type { PageProps } from './$types';
	import type { ProfileInfo } from '#lib/canvas';
	import { encounterStateLabel } from '#lib/encounters';
	import {
		auditActionLabel,
		bossPreviewLines,
		bossSpecFromForm,
		commissionSpecFromForm,
		feeKindLabel,
		formatParameterValue,
		ledgerAmountLabel,
		parseIntegerParam,
		parameterEditable,
		type AdminEncounter,
		type AdminRpcResult,
		type AuditRow,
		type BankParameter,
		type BossForm,
		type CommissionForm,
		type LedgerRow
	} from '#lib/admin';

	let { data }: PageProps = $props();
	let actor = $derived(data.actor as string);

	type Tab = 'params' | 'ledger' | 'audit' | 'encounters';
	let tab = $state<Tab>('params');

	// ---------------------------------------------------------------- parameters
	let parameters = $state<BankParameter[]>([]);
	let paramsLoaded = $state(false);
	let paramDraft = $state<Record<string, string>>({});
	let paramBusy = $state<string | null>(null);
	let paramFeedback = $state<Record<string, { ok: boolean; text: string } | null>>({});

	async function loadParameters() {
		const res = await fetch(`/api/admin/parameters?actor=${actor}`);
		const body = (await res.json()) as { parameters?: BankParameter[] };
		parameters = body.parameters ?? [];
		paramsLoaded = true;
	}

	async function saveParameter(key: string) {
		const value = parseIntegerParam(paramDraft[key] ?? '');
		paramFeedback[key] = null;
		if (value === null) {
			paramFeedback[key] = { ok: false, text: 'integer values only (admin RPC is integer-only)' };
			return;
		}
		paramBusy = key;
		try {
			const res = await fetch('/api/admin/parameters', {
				method: 'POST',
				headers: { 'content-type': 'application/json' },
				body: JSON.stringify({ actor, key, value })
			});
			const result = (await res.json()) as AdminRpcResult;
			if (result.success) {
				paramFeedback[key] = { ok: true, text: 'saved — audited' };
				await loadParameters();
			} else {
				paramFeedback[key] = { ok: false, text: result.message ?? 'save failed' };
			}
		} catch {
			paramFeedback[key] = { ok: false, text: 'network error' };
		} finally {
			paramBusy = null;
		}
	}

	// -------------------------------------------------------------------- ledger
	let ledger = $state<LedgerRow[]>([]);
	let ledgerLoaded = $state(false);
	let ledgerProfile = $state('');
	let ledgerFeeKind = $state('');
	let ledgerFrom = $state('');
	let ledgerTo = $state('');
	let profiles = $state<ProfileInfo[]>([]);

	async function loadLedger() {
		const q = new URLSearchParams({ actor, limit: '50' });
		if (ledgerProfile) q.set('profile', ledgerProfile);
		if (ledgerFeeKind.trim()) q.set('fee_kind', ledgerFeeKind.trim());
		if (ledgerFrom) q.set('from', ledgerFrom);
		if (ledgerTo) q.set('to', ledgerTo);
		const res = await fetch(`/api/admin/ledger?${q}`);
		const body = (await res.json()) as { ledger?: LedgerRow[] };
		ledger = body.ledger ?? [];
		ledgerLoaded = true;
	}

	// -------------------------------------------------------------------- audit
	let audit = $state<AuditRow[]>([]);
	let auditLoaded = $state(false);

	async function loadAudit() {
		const res = await fetch(`/api/admin/audit?actor=${actor}&limit=50`);
		const body = (await res.json()) as { audit?: AuditRow[] };
		audit = body.audit ?? [];
		auditLoaded = true;
	}

	// --------------------------------------------------------------- encounters
	let encounters = $state<AdminEncounter[]>([]);
	let encountersLoaded = $state(false);
	let districts = $state<{ id: string; name: string }[]>([]);

	async function loadEncounters() {
		const res = await fetch(`/api/admin/encounters?actor=${actor}`);
		const body = (await res.json()) as { encounters?: AdminEncounter[] };
		encounters = body.encounters ?? [];
		encountersLoaded = true;
	}

	function openTab(next: Tab) {
		tab = next;
		if (next === 'params' && !paramsLoaded) void loadParameters();
		if (next === 'ledger' && !ledgerLoaded) void loadLedger();
		if (next === 'audit' && !auditLoaded) void loadAudit();
		if (next === 'encounters' && !encountersLoaded) void loadEncounters();
	}

	onMount(() => {
		fetch('/api/profiles')
			.then((r) => (r.ok ? r.json() : []))
			.then((rows: ProfileInfo[]) => (profiles = rows))
			.catch(() => {});
		fetch('/api/districts')
			.then((r) => (r.ok ? r.json() : []))
			.then((rows) => (districts = rows))
			.catch(() => {});
	});

	// ------------------------------------------------------- commission scheduler
	let cfDistrict = $state('');
	let cfStart = $state('');
	let cfEnd = $state('');
	let cf = $state<CommissionForm>({
		zones: [{ zone: 'nw', color: '7ac74f', minCells: 10 }],
		rewardInk: 100,
		rewardTokens: 0,
		payout: 'contributors',
		announcement: ''
	});
	let cfErrors = $state<string[]>([]);
	let cfBusy = $state(false);
	let cfResult = $state<{ ok: boolean; text: string } | null>(null);

	function addZone() {
		cf.zones.push({ zone: 'anywhere', color: 'ffd23f', minCells: 5 });
		cf.zones = cf.zones;
	}

	async function scheduleCommission() {
		if (cfBusy) return;
		cfErrors = [];
		cfResult = null;
		const spec = commissionSpecFromForm(cf);
		if (!spec.ok) {
			cfErrors = spec.errors;
			return;
		}
		if (!cfDistrict) {
			cfErrors = ['pick a target district'];
			return;
		}
		if (!cfStart || !cfEnd) {
			cfErrors = ['set a start and end'];
			return;
		}
		cfBusy = true;
		try {
			const res = await fetch('/api/admin/encounters', {
				method: 'POST',
				headers: { 'content-type': 'application/json' },
				body: JSON.stringify({
					actor,
					target_district_id: cfDistrict,
					starts_at: new Date(cfStart).toISOString(),
					ends_at: new Date(cfEnd).toISOString(),
					params: spec.params,
					announcement: cf.announcement.trim() || null
				})
			});
			const result = (await res.json()) as AdminRpcResult;
			if (result.success) {
				cfResult = { ok: true, text: `commission scheduled (${result.encounter_id}) — audited` };
				encountersLoaded = false;
				await loadEncounters();
			} else {
				cfResult = { ok: false, text: result.message ?? 'scheduling failed' };
			}
		} catch {
			cfResult = { ok: false, text: 'network error' };
		} finally {
			cfBusy = false;
		}
	}

	// ----------------------------------------------------------- boss scheduler
	let bfDistricts = $state<string[]>([]);
	let bfStart = $state('');
	let bfEnd = $state('');
	let bf = $state<BossForm>({ announcement: '', ink: '000000', mode: 'clear', stakes: '' });
	let bfBusy = $state(false);
	let bfResult = $state<{ ok: boolean; text: string } | null>(null);

	const bfPreview = $derived.by(() => {
		let label = '';
		if (bfStart && bfEnd) {
			const fmt = (s: string) => new Date(s).toLocaleDateString(undefined, { month: 'short', day: 'numeric' });
			label = `${fmt(bfStart)} – ${fmt(bfEnd)}`;
		}
		return bossPreviewLines(bf, label);
	});

	function toggleBfDistrict(id: string) {
		bfDistricts = bfDistricts.includes(id)
			? bfDistricts.filter((d) => d !== id)
			: [...bfDistricts, id];
	}

	async function scheduleBoss() {
		if (bfBusy) return;
		bfResult = null;
		if (bfDistricts.length === 0 || !bfStart || !bfEnd) {
			bfResult = { ok: false, text: 'pick target districts and a future window' };
			return;
		}
		bfBusy = true;
		try {
			const res = await fetch('/api/admin/encounters/boss', {
				method: 'POST',
				headers: { 'content-type': 'application/json' },
				body: JSON.stringify({
					actor,
					target_district_ids: bfDistricts,
					starts_at: new Date(bfStart).toISOString(),
					ends_at: new Date(bfEnd).toISOString(),
					ink: bf.ink,
					mode: bf.mode,
					stakes: bf.stakes,
					announcement: bf.announcement
				})
			});
			const result = (await res.json()) as AdminRpcResult;
			if (result.success) {
				bfResult = { ok: true, text: `boss event scheduled (${result.encounter_id}) — audited` };
				encountersLoaded = false;
				await loadEncounters();
			} else {
				bfResult = { ok: false, text: result.message ?? 'scheduling failed' };
			}
		} catch {
			bfResult = { ok: false, text: 'network error' };
		} finally {
			bfBusy = false;
		}
	}

	function districtName(id: string): string {
		return districts.find((d) => d.id === id)?.name ?? id.slice(0, 8);
	}
</script>

<svelte:head>
	<title>Admin — The Faucet</title>
</svelte:head>

<main>
	<h1>Banker controls</h1>
	<p class="muted">parameters · ledger · audit · encounters — every change audited</p>

	<nav class="tabs" aria-label="sections">
		<button type="button" class:active={tab === 'params'} onclick={() => openTab('params')}>Parameters</button>
		<button type="button" class:active={tab === 'ledger'} onclick={() => openTab('ledger')}>Ledger</button>
		<button type="button" class:active={tab === 'audit'} onclick={() => openTab('audit')}>Audit</button>
		<button type="button" class:active={tab === 'encounters'} onclick={() => openTab('encounters')}>Encounters</button>
	</nav>

	{#if tab === 'params'}
		<section class="panel" aria-label="bank parameters">
			<h2>Bank parameters</h2>
			<p class="muted">Rendered from the registry — a new parameter row appears here with no code change. Only integer parameters are editable (the audited RPC rejects floats).</p>
			{#if !paramsLoaded}
				<p class="muted">loading…</p>
			{:else}
				<ul class="param-list">
					{#each parameters as p (p.key)}
						<li class="param">
							<div class="param-head">
								<code>{p.key}</code>
								<span class="badge">{p.value_type}</span>
							</div>
							<p class="muted">{p.description}</p>
							{#if parameterEditable(p)}
								<form
									class="param-edit"
									onsubmit={(e) => {
										e.preventDefault();
										void saveParameter(p.key);
									}}
								>
									<input
										type="text"
										inputmode="numeric"
										value={paramDraft[p.key] ?? formatParameterValue(p)}
										oninput={(e) => (paramDraft[p.key] = e.currentTarget.value)}
									/>
									<button type="submit" disabled={paramBusy === p.key}>
										{paramBusy === p.key ? 'saving…' : 'set'}
									</button>
								</form>
							{:else}
								<p class="param-value"><code>{formatParameterValue(p)}</code></p>
							{/if}
							{#if paramFeedback[p.key]}
								<p class="feedback {paramFeedback[p.key]!.ok ? 'ok' : 'err'}" role="status">
									{paramFeedback[p.key]!.text}
								</p>
							{/if}
						</li>
					{/each}
				</ul>
			{/if}
		</section>
	{/if}

	{#if tab === 'ledger'}
		<section class="panel" aria-label="ledger explorer">
			<h2>Ledger</h2>
			<p class="muted">Append-only source of truth. Read-only here. Newest first.</p>
			<div class="filters">
				<label>
					<span class="muted">player</span>
					<select onchange={(e) => (ledgerProfile = e.currentTarget.value)}>
						<option value="">anyone</option>
						{#each profiles as profile (profile.id)}
							<option value={profile.id}>{profile.display_name}</option>
						{/each}
					</select>
				</label>
				<label>
					<span class="muted">fee kind</span>
					<input
						type="text"
						placeholder="e.g. place_tax"
						value={ledgerFeeKind}
						oninput={(e) => (ledgerFeeKind = e.currentTarget.value)}
					/>
				</label>
				<label>
					<span class="muted">from</span>
					<input type="date" value={ledgerFrom} onchange={(e) => (ledgerFrom = e.currentTarget.value)} />
				</label>
				<label>
					<span class="muted">to</span>
					<input type="date" value={ledgerTo} onchange={(e) => (ledgerTo = e.currentTarget.value)} />
				</label>
				<button type="button" onclick={() => void loadLedger()}>apply</button>
			</div>
			{#if !ledgerLoaded}
				<p class="muted">loading…</p>
			{:else if ledger.length === 0}
				<p class="muted">no matching rows</p>
			{:else}
				<ul class="ledger-list">
					{#each ledger as row (row.id)}
						<li>
							<span class="amount {row.direction}">{ledgerAmountLabel(row)}</span>
							<span class="badge">{feeKindLabel(row.fee_kind)}</span>
							<span class="muted">
								{row.profile_id ? profiles.find((p) => p.id === row.profile_id)?.display_name ?? row.profile_id.slice(0, 8) : 'bank'}
								· {new Date(row.created_at).toLocaleString()}
							</span>
							{#if row.note}<span class="muted note">{row.note}</span>{/if}
						</li>
					{/each}
				</ul>
			{/if}
		</section>
	{/if}

	{#if tab === 'audit'}
		<section class="panel" aria-label="audit log">
			<h2>Admin audit log</h2>
			<p class="muted">Who did what, when — newest first.</p>
			{#if !auditLoaded}
				<p class="muted">loading…</p>
			{:else if audit.length === 0}
				<p class="muted">no audited actions yet</p>
			{:else}
				<ol class="audit-list">
					{#each audit as row (row.id)}
						<li>
							<strong>{row.profiles?.display_name ?? row.admin_id.slice(0, 8)}</strong>
							{auditActionLabel(row.action_type)}
							<span class="muted">{row.target_type} {row.target_id.slice(0, 8)}</span>
							<p class="muted">{row.description}</p>
							<span class="muted when">{new Date(row.created_at).toLocaleString()}</span>
						</li>
					{/each}
				</ol>
			{/if}
		</section>
	{/if}

	{#if tab === 'encounters'}
		<section class="panel" aria-label="encounter list">
			<h2>Encounters</h2>
			{#if !encountersLoaded}
				<p class="muted">loading…</p>
			{:else if encounters.length === 0}
				<p class="muted">nothing scheduled</p>
			{:else}
				<ul class="enc-list">
					{#each encounters as enc (enc.id)}
						<li>
							<div class="enc-head">
								<strong>{enc.announcement ?? enc.type}</strong>
								<span class="badge enc-state {enc.state}">{encounterStateLabel(enc.state)}</span>
							</div>
							<p class="muted">
								{enc.type} → {enc.target_district_ids.map(districtName).join(', ')}
								· {new Date(enc.starts_at).toLocaleString()} – {new Date(enc.ends_at).toLocaleString()}
							</p>
						</li>
					{/each}
				</ul>
			{/if}
		</section>

		<section class="panel" aria-label="schedule commission">
			<h2>Schedule a commission</h2>
			<div class="form-grid">
				<label>
					<span class="muted">target district</span>
					<select onchange={(e) => (cfDistrict = e.currentTarget.value)}>
						<option value="">pick…</option>
						{#each districts as d (d.id)}
							<option value={d.id}>{d.name}</option>
						{/each}
					</select>
				</label>
				<label>
					<span class="muted">starts</span>
					<input type="datetime-local" value={cfStart} onchange={(e) => (cfStart = e.currentTarget.value)} />
				</label>
				<label>
					<span class="muted">ends</span>
					<input type="datetime-local" value={cfEnd} onchange={(e) => (cfEnd = e.currentTarget.value)} />
				</label>
			</div>

			<h3>Pattern (zones)</h3>
			<ul class="zone-list">
				{#each cf.zones as z, i (i)}
					<li>
						<select
							value={z.zone}
							onchange={(e) => {
								z.zone = e.currentTarget.value as typeof z.zone;
								cf.zones = cf.zones;
							}}
						>
							{#each ['nw', 'ne', 'sw', 'se', 'anywhere'] as zoneName}
								<option value={zoneName}>{zoneName}</option>
							{/each}
						</select>
						<input
							type="text"
							placeholder="7ac74f"
							maxlength="6"
							value={z.color}
							oninput={(e) => {
								z.color = e.currentTarget.value;
								cf.zones = cf.zones;
							}}
						/>
						<input
							type="text"
							inputmode="numeric"
							value={String(z.minCells)}
							oninput={(e) => {
								z.minCells = Number(e.currentTarget.value);
								cf.zones = cf.zones;
							}}
						/>
						<button
							type="button"
							onclick={() => {
								cf.zones = cf.zones.filter((_, j) => j !== i);
							}}
						>✕</button>
					</li>
				{/each}
			</ul>
			<button type="button" class="ghost" onclick={addZone}>+ zone</button>

			<div class="form-grid">
				<label>
					<span class="muted">reward ink</span>
					<input
						type="text"
						inputmode="numeric"
						value={String(cf.rewardInk)}
						oninput={(e) => (cf.rewardInk = Number(e.currentTarget.value))}
					/>
				</label>
				<label>
					<span class="muted">reward tokens</span>
					<input
						type="text"
						inputmode="numeric"
						value={String(cf.rewardTokens)}
						oninput={(e) => (cf.rewardTokens = Number(e.currentTarget.value))}
					/>
				</label>
				<label>
					<span class="muted">payout</span>
					<select
						onchange={(e) => (cf.payout = e.currentTarget.value as typeof cf.payout)}
					>
						<option value="contributors">split among contributors</option>
						<option value="owner">district owner</option>
					</select>
				</label>
				<label>
					<span class="muted">announcement (optional)</span>
					<input type="text" value={cf.announcement} oninput={(e) => (cf.announcement = e.currentTarget.value)} />
				</label>
			</div>

			{#if cfErrors.length > 0}
				<ul class="feedback err" role="alert">
					{#each cfErrors as err (err)}<li>{err}</li>{/each}
				</ul>
			{/if}
			{#if cfResult}
				<p class="feedback {cfResult.ok ? 'ok' : 'err'}" role="status">{cfResult.text}</p>
			{/if}
			<button type="button" class="primary" disabled={cfBusy} onclick={() => void scheduleCommission()}>
				{cfBusy ? 'scheduling…' : 'Schedule commission'}
			</button>
		</section>

		<section class="panel" aria-label="schedule boss event">
			<h2>Schedule a boss event</h2>
			<div class="form-grid">
				<label>
					<span class="muted">boss ink</span>
					<select onchange={(e) => (bf.ink = e.currentTarget.value as typeof bf.ink)}>
						<option value="000000">black (000000)</option>
						<option value="ffffff">white (ffffff)</option>
					</select>
				</label>
				<label>
					<span class="muted">mode</span>
					<select onchange={(e) => (bf.mode = e.currentTarget.value as typeof bf.mode)}>
						<option value="clear">clear — wash to bare canvas</option>
						<option value="overwrite">overwrite — repaint in boss ink</option>
					</select>
				</label>
				<label>
					<span class="muted">starts (must be future)</span>
					<input type="datetime-local" value={bfStart} onchange={(e) => (bfStart = e.currentTarget.value)} />
				</label>
				<label>
					<span class="muted">ends</span>
					<input type="datetime-local" value={bfEnd} onchange={(e) => (bfEnd = e.currentTarget.value)} />
				</label>
			</div>
			<label class="stacked">
				<span class="muted">announcement</span>
				<input type="text" value={bf.announcement} oninput={(e) => (bf.announcement = e.currentTarget.value)} />
			</label>
			<label class="stacked">
				<span class="muted">stakes (required — boss events are never arbitrary)</span>
				<input type="text" value={bf.stakes} oninput={(e) => (bf.stakes = e.currentTarget.value)} />
			</label>
			<h3>Targets</h3>
			<div class="target-checks">
				{#each districts as d (d.id)}
					<label>
						<input type="checkbox" checked={bfDistricts.includes(d.id)} onchange={() => toggleBfDistrict(d.id)} />
						{d.name}
					</label>
				{/each}
			</div>

			<div class="boss-preview" aria-label="announcement preview">
				<p class="muted preview-label">Announcement preview (what players will see)</p>
				{#each bfPreview as line (line)}
					<p>{line}</p>
				{/each}
			</div>

			{#if bfResult}
				<p class="feedback {bfResult.ok ? 'ok' : 'err'}" role="status">{bfResult.text}</p>
			{/if}
			<button type="button" class="primary" disabled={bfBusy} onclick={() => void scheduleBoss()}>
				{bfBusy ? 'scheduling…' : 'Schedule boss event'}
			</button>
		</section>
	{/if}
</main>

<style>
	/* Mobile-first: base styles are the phone layout; min-width scales up. */
	main {
		min-height: 100dvh;
		padding: 1rem;
		font-family: system-ui, -apple-system, sans-serif;
		background: #808080;
		color: #fff;
		display: flex;
		flex-direction: column;
		gap: 0.75rem;
	}

	h1 {
		font-size: 1.5rem;
		margin: 0;
	}

	h2 {
		font-size: 1rem;
		text-transform: uppercase;
		letter-spacing: 0.08em;
		opacity: 0.7;
		margin: 0 0 0.5rem;
	}

	h3 {
		font-size: 0.8125rem;
		text-transform: uppercase;
		letter-spacing: 0.08em;
		margin: 0.75rem 0 0.25rem;
	}

	.panel {
		background: rgba(0, 0, 0, 0.25);
		border-radius: 0.5rem;
		padding: 0.75rem 1rem;
		width: 100%;
		max-width: 40rem;
	}

	.tabs {
		display: flex;
		gap: 0.375rem;
		flex-wrap: wrap;
		width: 100%;
		max-width: 40rem;
	}

	.tabs button {
		font: inherit;
		font-weight: 600;
		padding: 0.5rem 0.9rem;
		min-height: 2.5rem; /* mobile touch target */
		border-radius: 0.375rem;
		border: none;
		background: rgba(255, 255, 255, 0.12);
		color: #fff;
		cursor: pointer;
	}

	.tabs button.active {
		background: #ffd23f;
		color: #222;
	}

	.muted {
		opacity: 0.65;
		font-size: 0.875rem;
	}

	code {
		font-family: ui-monospace, monospace;
		font-size: 0.875rem;
	}

	.badge {
		font-size: 0.6875rem;
		text-transform: uppercase;
		letter-spacing: 0.06em;
		padding: 0.15rem 0.45rem;
		border-radius: 999px;
		background: rgba(255, 255, 255, 0.12);
		white-space: nowrap;
	}

	/* parameters */
	.param-list,
	.ledger-list,
	.audit-list,
	.enc-list,
	.zone-list {
		list-style: none;
		padding: 0;
		margin: 0;
		display: flex;
		flex-direction: column;
		gap: 0.5rem;
	}

	.param,
	.enc-list li,
	.audit-list li {
		background: rgba(0, 0, 0, 0.2);
		border-radius: 0.375rem;
		padding: 0.5rem 0.75rem;
	}

	.param-head {
		display: flex;
		justify-content: space-between;
		align-items: baseline;
		gap: 0.5rem;
	}

	.param-edit {
		display: flex;
		gap: 0.5rem;
		margin-top: 0.375rem;
	}

	.param-edit input,
	.form-grid input,
	.form-grid select,
	.zone-list input,
	.zone-list select,
	.stacked input {
		font: inherit;
		padding: 0.5rem 0.6rem;
		border-radius: 0.375rem;
		border: none;
		background: rgba(255, 255, 255, 0.9);
		color: #222;
		min-height: 2.5rem;
		min-width: 0;
	}

	.param-edit input {
		flex: 1;
	}

	.param-edit button,
	.filters button,
	.zone-list button,
	button.ghost,
	button.primary {
		font: inherit;
		font-weight: 600;
		padding: 0.5rem 0.9rem;
		min-height: 2.5rem;
		border-radius: 0.375rem;
		border: none;
		cursor: pointer;
	}

	.param-edit button,
	.filters button,
	button.primary {
		background: #ffd23f;
		color: #222;
	}

	button.ghost,
	.zone-list button {
		background: rgba(255, 255, 255, 0.12);
		color: #fff;
	}

	button.primary {
		margin-top: 0.75rem;
		width: 100%;
	}

	button:disabled {
		opacity: 0.5;
		cursor: default;
	}

	.param-value {
		margin: 0.25rem 0 0;
		font-weight: 600;
	}

	/* ledger */
	.filters {
		display: flex;
		flex-wrap: wrap;
		gap: 0.5rem;
		margin-bottom: 0.75rem;
	}

	.filters label {
		display: flex;
		flex-direction: column;
		gap: 0.2rem;
		font-size: 0.8125rem;
	}

	.filters select,
	.filters input {
		font: inherit;
		padding: 0.4rem 0.5rem;
		border-radius: 0.375rem;
		border: none;
		background: rgba(255, 255, 255, 0.9);
		color: #222;
		min-height: 2.25rem;
	}

	.ledger-list li {
		display: flex;
		flex-wrap: wrap;
		align-items: baseline;
		gap: 0.5rem;
		background: rgba(0, 0, 0, 0.2);
		border-radius: 0.375rem;
		padding: 0.4rem 0.6rem;
		font-size: 0.875rem;
	}

	.ledger-list .amount {
		font-weight: 600;
		font-variant-numeric: tabular-nums;
	}

	.ledger-list .amount.credit {
		color: #b7f0b1;
	}

	.ledger-list .amount.debit {
		color: #ffb3b3;
	}

	.ledger-list .note {
		width: 100%;
	}

	/* audit */
	.audit-list li p {
		margin: 0.2rem 0;
		font-size: 0.875rem;
	}

	.audit-list .when {
		font-size: 0.75rem;
	}

	/* encounters + forms */
	.enc-head {
		display: flex;
		justify-content: space-between;
		align-items: baseline;
		gap: 0.5rem;
	}

	.enc-list p {
		margin: 0.25rem 0 0;
	}

	.badge.enc-state.active {
		background: rgba(255, 210, 63, 0.25);
		color: #ffd23f;
	}

	.badge.enc-state.scheduled {
		background: rgba(158, 203, 255, 0.2);
		color: #9ecbff;
	}

	.badge.enc-state.completed {
		background: rgba(122, 199, 79, 0.25);
		color: #b7f0b1;
	}

	.form-grid {
		display: grid;
		grid-template-columns: 1fr;
		gap: 0.5rem;
		margin: 0.5rem 0;
	}

	.form-grid label,
	.stacked {
		display: flex;
		flex-direction: column;
		gap: 0.2rem;
		font-size: 0.8125rem;
	}

	.stacked {
		margin: 0.5rem 0;
	}

	.zone-list li {
		display: flex;
		gap: 0.375rem;
	}

	.zone-list li select {
		flex: 1;
	}

	.zone-list li input[type='text'] {
		width: 5rem;
		flex: 0 1 5rem;
	}

	.target-checks {
		display: flex;
		flex-wrap: wrap;
		gap: 0.5rem 1rem;
	}

	.target-checks label {
		display: flex;
		align-items: center;
		gap: 0.375rem;
		min-height: 2.25rem; /* mobile touch target */
	}

	.boss-preview {
		margin-top: 0.75rem;
		padding: 0.5rem 0.75rem;
		border-radius: 0.375rem;
		border: 1px solid rgba(255, 255, 255, 0.35);
		background: #000;
	}

	.boss-preview p {
		margin: 0.2rem 0;
	}

	.boss-preview .preview-label {
		color: #999;
		text-transform: uppercase;
		letter-spacing: 0.06em;
		font-size: 0.6875rem;
	}

	.feedback {
		margin: 0.5rem 0 0;
		font-size: 0.875rem;
		list-style: none;
		padding: 0;
	}

	.feedback.ok {
		color: #b7f0b1;
	}

	.feedback.err {
		color: #ffb3b3;
	}

	@media (min-width: 48rem) {
		h1 {
			font-size: 2rem;
		}

		main {
			align-items: center;
		}

		.form-grid {
			grid-template-columns: 1fr 1fr;
		}
	}
</style>