<script lang="ts">
	import { onMount } from 'svelte';
	// Per-district economic rules (ticket 021): view + edit each district's
	// pixel cost, reclaim fee, tax percents, rent yield, and volume discount
	// tiers. Empty field = inherit the global bank_parameters fallback. Every
	// save goes through /api/admin/districts -> admin_set_district_econ
	// (audited, server-validated).
	import {
		districtEconFormToRpc,
		validateDistrictEconForm,
		type DistrictEconForm,
		type VolumeDiscountTier
	} from '#lib/district-econ';
	import type { AdminRpcResult, AdminDistrictEconRow } from '#lib/admin';

	let districts = $state<AdminDistrictEconRow[]>([]);
	let loaded = $state(false);
	let drafts = $state<Record<string, DistrictEconForm>>({});
	let busy = $state<string | null>(null);
	let feedback = $state<Record<string, { ok: boolean; text: string } | null>>({});

	const FIELDS: { key: keyof Omit<DistrictEconForm, 'volume_discount_on' | 'tiers'>; label: string; hint: string }[] = [
		{ key: 'pixel_cost', label: 'Pixel cost (ink)', hint: 'empty = global pixel_ink_cost' },
		{ key: 'reclaim_cost', label: 'Reclaim fee (ink)', hint: 'empty = no flat fee' },
		{ key: 'place_tax_pct', label: 'Place tax %', hint: 'empty = global place_tax_percent' },
		{ key: 'reclaim_tax_pct', label: 'Reclaim tax %', hint: 'empty = global reclaim_tax_percent' },
		{ key: 'rent_yield_pct', label: 'Rent yield %', hint: 'empty = global rent_yield_percent' }
	];

	function draftFrom(row: AdminDistrictEconRow): DistrictEconForm {
		const str = (v: number | null) => (v === null ? '' : String(v));
		return {
			pixel_cost: str(row.pixel_cost),
			reclaim_cost: str(row.reclaim_cost),
			place_tax_pct: str(row.place_tax_pct),
			reclaim_tax_pct: str(row.reclaim_tax_pct),
			rent_yield_pct: str(row.rent_yield_pct),
			volume_discount_on: row.volume_discount !== null && row.volume_discount.tiers.length > 0,
			tiers:
				row.volume_discount?.tiers.map((t: VolumeDiscountTier) => ({
					at_least: String(t.at_least),
					discount_pct: String(t.discount_pct)
				})) ?? []
		};
	}

	async function load() {
		const res = await fetch('/api/admin/districts');
		const body = (await res.json()) as { districts?: AdminDistrictEconRow[] };
		districts = body.districts ?? [];
		for (const d of districts) {
			if (!drafts[d.id]) drafts[d.id] = draftFrom(d);
		}
		loaded = true;
	}

	function addTier(id: string) {
		drafts[id].tiers.push({ at_least: '10', discount_pct: '10' });
		// trigger reactivity for the array push
		drafts[id].tiers = [...drafts[id].tiers];
	}

	function removeTier(id: string, i: number) {
		drafts[id].tiers = drafts[id].tiers.filter((_, j) => j !== i);
	}

	async function save(id: string) {
		const form = drafts[id];
		feedback[id] = null;
		const errors = validateDistrictEconForm(form);
		if (errors.length > 0) {
			feedback[id] = { ok: false, text: errors.join('; ') };
			return;
		}
		busy = id;
		try {
			const res = await fetch('/api/admin/districts', {
				method: 'POST',
				headers: { 'content-type': 'application/json' },
				body: JSON.stringify({ district_id: id, ...districtEconFormToRpc(form) })
			});
			const result = (await res.json()) as AdminRpcResult;
			if (result.success) {
				feedback[id] = { ok: true, text: 'saved — audited; previews follow the district now' };
				await load();
			} else {
				feedback[id] = { ok: false, text: result.message ?? 'save failed' };
			}
		} catch {
			feedback[id] = { ok: false, text: 'network error' };
		} finally {
			busy = null;
		}
	}

	onMount(() => {
		void load();
	});
</script>

<h2>District economics</h2>
<p class="muted">
	Per-district rules — empty fields inherit the global bank parameters. Integer values only; the
	audited RPC re-validates everything.
</p>
{#if !loaded}
	<p class="muted">loading…</p>
{:else}
	<ul class="district-list">
		{#each districts as d (d.id)}
			<li class="district">
				<div class="district-head">
					<strong>{d.name}</strong>
					<span class="badge">{d.zone_type}</span>
					<span class="muted">{d.size}×{d.size}</span>
				</div>
				<form
					onsubmit={(e) => {
						e.preventDefault();
						void save(d.id);
					}}
				>
					<div class="field-grid">
						{#each FIELDS as f (f.key)}
							<label class="field">
								<span>{f.label}</span>
								<input
									type="text"
									inputmode="numeric"
									placeholder={f.hint}
									value={drafts[d.id][f.key]}
									oninput={(e) => (drafts[d.id][f.key] = e.currentTarget.value)}
								/>
							</label>
						{/each}
					</div>

					<label class="toggle">
						<input
							type="checkbox"
							checked={drafts[d.id].volume_discount_on}
							onchange={(e) => {
								drafts[d.id].volume_discount_on = e.currentTarget.checked;
								if (e.currentTarget.checked && drafts[d.id].tiers.length === 0) addTier(d.id);
							}}
						/>
						volume discount (off by default)
					</label>
					{#if drafts[d.id].volume_discount_on}
						<p class="muted">Tier applies once a player already holds N pixels in this district:</p>
						<ul class="tiers">
							{#each drafts[d.id].tiers as tier, i (i)}
								<li>
									<input
										type="text"
										inputmode="numeric"
										aria-label="tier {i + 1} at_least pixels"
										value={tier.at_least}
										oninput={(e) => (tier.at_least = e.currentTarget.value)}
									/>
									<span class="muted">pixels →</span>
									<input
										type="text"
										inputmode="numeric"
										aria-label="tier {i + 1} discount percent"
										value={tier.discount_pct}
										oninput={(e) => (tier.discount_pct = e.currentTarget.value)}
									/>
									<span class="muted">% off</span>
									<button type="button" class="remove" onclick={() => removeTier(d.id, i)}>✕</button>
								</li>
							{/each}
						</ul>
						<button type="button" class="add" onclick={() => addTier(d.id)}>+ tier</button>
					{/if}

					<button type="submit" disabled={busy === d.id}>
						{busy === d.id ? 'saving…' : 'save district rules'}
					</button>
				</form>
				{#if feedback[d.id]}
					<p class="feedback {feedback[d.id]!.ok ? 'ok' : 'err'}" role="status">
						{feedback[d.id]!.text}
					</p>
				{/if}
			</li>
		{/each}
	</ul>
{/if}

<style>
	h2 {
		font-size: 1rem;
		text-transform: uppercase;
		letter-spacing: 0.08em;
		opacity: 0.7;
		margin: 0 0 0.5rem;
	}

	.muted {
		opacity: 0.65;
		font-size: 0.875rem;
	}

	.district-list {
		list-style: none;
		padding: 0;
		margin: 0;
		display: flex;
		flex-direction: column;
		gap: 0.75rem;
	}

	.district {
		background: rgba(0, 0, 0, 0.2);
		border-radius: 0.375rem;
		padding: 0.5rem 0.75rem;
	}

	.district-head {
		display: flex;
		align-items: baseline;
		gap: 0.5rem;
		flex-wrap: wrap;
		margin-bottom: 0.375rem;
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

	.field-grid {
		display: grid;
		grid-template-columns: 1fr;
		gap: 0.375rem;
	}

	.field {
		display: flex;
		flex-direction: column;
		gap: 0.125rem;
		font-size: 0.8125rem;
	}

	.field input,
	.tiers input {
		font: inherit;
		padding: 0.5rem 0.6rem;
		border-radius: 0.375rem;
		border: none;
		background: rgba(255, 255, 255, 0.9);
		color: #222;
		min-height: 2.5rem;
		min-width: 0;
	}

	.toggle {
		display: flex;
		align-items: center;
		gap: 0.5rem;
		margin-top: 0.5rem;
		font-size: 0.875rem;
	}

	.tiers {
		list-style: none;
		padding: 0;
		margin: 0.25rem 0;
		display: flex;
		flex-direction: column;
		gap: 0.375rem;
	}

	.tiers li {
		display: flex;
		align-items: center;
		gap: 0.375rem;
	}

	.tiers input {
		flex: 1;
	}

	.tiers .remove {
		font: inherit;
		min-height: 2.5rem;
		min-width: 2.5rem;
		border-radius: 0.375rem;
		border: none;
		background: rgba(255, 255, 255, 0.12);
		color: #fff;
		cursor: pointer;
	}

	.add,
	form > button[type='submit'] {
		font: inherit;
		font-weight: 600;
		padding: 0.5rem 0.9rem;
		min-height: 2.5rem;
		border-radius: 0.375rem;
		border: none;
		cursor: pointer;
		background: #ffd23f;
		color: #222;
		margin-top: 0.375rem;
	}

	button:disabled {
		opacity: 0.5;
		cursor: default;
	}

	.feedback {
		margin: 0.5rem 0 0;
		font-size: 0.875rem;
	}

	.feedback.ok {
		color: #b7f0b1;
	}

	.feedback.err {
		color: #ffb3b3;
	}

	@media (min-width: 48rem) {
		.field-grid {
			grid-template-columns: repeat(2, 1fr);
		}
	}
</style>