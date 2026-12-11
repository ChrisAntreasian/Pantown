<script lang="ts">
	import { onMount } from 'svelte';
	// Encounter scheduler: live list + commission and boss-event forms —
	// extracted from the admin page (ticket 015). Owns its data and both
	// scheduling flows; every schedule goes through the audited admin RPC routes.
	import { encounterStateLabel } from '#lib/encounters';
	import {
		bossPreviewLines,
		commissionSpecFromForm,
		parseIntegerParam,
		type AdminEncounter,
		type AdminRpcResult,
		type BossForm,
		type CommissionForm
	} from '#lib/admin';

	let encounters = $state<AdminEncounter[]>([]);
	let loaded = $state(false);
	let loadError = $state<string | null>(null);
	let districts = $state<{ id: string; name: string }[]>([]);

	async function loadEncounters() {
		// Outage must never render as "nothing scheduled" (ticket 022).
		loadError = null;
		try {
			const res = await fetch('/api/admin/encounters');
			if (!res.ok) throw new Error(`request failed (${res.status})`);
			const body = (await res.json()) as { encounters?: AdminEncounter[] };
			encounters = body.encounters ?? [];
			loaded = true;
		} catch {
			loadError = 'could not load the encounter list';
		}
	}

	// Mounts when its tab opens — same lazy-load timing as before extraction
	// (and SSR-safe: relative-URL fetches must not run eagerly during SSR).
	onMount(() => {
		void loadEncounters();
		void fetch('/api/districts')
			.then((r) => (r.ok ? r.json() : []))
			.then((rows) => (districts = rows))
			.catch(() => {});
	});

	function districtName(id: string): string {
		return districts.find((d) => d.id === id)?.name ?? id.slice(0, 8);
	}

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
</script>

<section class="panel" aria-label="encounter list">
	<h2>Encounters</h2>
	{#if loadError}
		<p class="load-error" role="alert">{loadError} <button type="button" onclick={() => void loadEncounters()}>retry</button></p>
	{:else if !loaded}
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
					}}
				/>
				<input
					type="text"
					inputmode="numeric"
					value={Number.isInteger(z.minCells) ? String(z.minCells) : ''}
					oninput={(e) => {
						// Ticket 024 item 19: repo integer guard — empty/garbage
						// becomes NaN (rejected by commissionSpecFromForm), never
						// a silent 0 or a NaN serialized into the spec.
						z.minCells = parseIntegerParam(e.currentTarget.value) ?? Number.NaN;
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
				value={Number.isInteger(cf.rewardInk) ? String(cf.rewardInk) : ''}
				oninput={(e) => (cf.rewardInk = parseIntegerParam(e.currentTarget.value) ?? Number.NaN)}
			/>
		</label>
		<label>
			<span class="muted">reward tokens</span>
			<input
				type="text"
				inputmode="numeric"
				value={Number.isInteger(cf.rewardTokens) ? String(cf.rewardTokens) : ''}
				oninput={(e) => (cf.rewardTokens = parseIntegerParam(e.currentTarget.value) ?? Number.NaN)}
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

<style>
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

	.muted {
		opacity: 0.65;
		font-size: 0.875rem;
	}

	.load-error {
		margin: 0 0 0.5rem;
		color: #ffb3b3;
		font-size: 0.875rem;
	}

	.load-error button {
		font: inherit;
		font-weight: 600;
		padding: 0.3rem 0.7rem;
		min-height: 2rem;
		border-radius: 0.375rem;
		border: none;
		cursor: pointer;
		background: #ffd23f;
		color: #222;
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

	.enc-list,
	.zone-list {
		list-style: none;
		padding: 0;
		margin: 0;
		display: flex;
		flex-direction: column;
		gap: 0.5rem;
	}

	.enc-list li {
		background: rgba(0, 0, 0, 0.2);
		border-radius: 0.375rem;
		padding: 0.5rem 0.75rem;
	}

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

	.zone-list button,
	button.ghost {
		font: inherit;
		font-weight: 600;
		padding: 0.5rem 0.9rem;
		min-height: 2.5rem;
		border-radius: 0.375rem;
		border: none;
		cursor: pointer;
		background: rgba(255, 255, 255, 0.12);
		color: #fff;
	}

	button.primary {
		font: inherit;
		font-weight: 600;
		padding: 0.5rem 0.9rem;
		min-height: 2.5rem;
		border-radius: 0.375rem;
		border: none;
		cursor: pointer;
		background: #ffd23f;
		color: #222;
		margin-top: 0.75rem;
		width: 100%;
	}

	button:disabled {
		opacity: 0.5;
		cursor: default;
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
		.form-grid {
			grid-template-columns: 1fr 1fr;
		}
	}
</style>
