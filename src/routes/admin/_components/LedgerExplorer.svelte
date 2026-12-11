<script lang="ts">
	import { onMount } from 'svelte';
	// Append-only ledger explorer — extracted from the admin page (ticket 015).
	// Read-only; owns its filters + gated player list.
	import type { ProfileInfo } from '#lib/canvas';
	import { feeKindLabel, ledgerAmountLabel, type LedgerRow } from '#lib/admin';

	let ledger = $state<LedgerRow[]>([]);
	let loaded = $state(false);
	let loadError = $state<string | null>(null);
	let profile = $state('');
	let feeKind = $state('');
	let from = $state('');
	let to = $state('');
	let profiles = $state<ProfileInfo[]>([]);

	async function loadLedger() {
		// Outage must never render as "no rows yet" (ticket 022).
		loadError = null;
		const q = new URLSearchParams({ limit: '50' });
		if (profile) q.set('profile', profile);
		if (feeKind.trim()) q.set('fee_kind', feeKind.trim());
		if (from) q.set('from', from);
		if (to) q.set('to', to);
		try {
			const res = await fetch(`/api/admin/ledger?${q}`);
			if (!res.ok) throw new Error(`request failed (${res.status})`);
			const body = (await res.json()) as { ledger?: LedgerRow[] };
			ledger = body.ledger ?? [];
			loaded = true;
		} catch {
			loadError = 'could not load the ledger';
		}
	}

	// Mounts when its tab opens — same lazy-load timing as before extraction
	// (and SSR-safe: relative-URL fetches must not run eagerly during SSR).
	// Gated player list (ticket 013 removed the public /api/profiles).
	onMount(() => {
		void loadLedger();
		void fetch('/api/admin/profiles')
			.then((r) => (r.ok ? r.json() : []))
			.then((rows: ProfileInfo[]) => (profiles = rows))
			.catch(() => {});
	});
</script>

<h2>Ledger</h2>
<p class="muted">Append-only source of truth. Read-only here. Newest first.</p>
<div class="filters">
	<label>
		<span class="muted">player</span>
		<select onchange={(e) => (profile = e.currentTarget.value)}>
			<option value="">anyone</option>
			{#each profiles as p (p.id)}
				<option value={p.id}>{p.display_name}</option>
			{/each}
		</select>
	</label>
	<label>
		<span class="muted">fee kind</span>
		<input
			type="text"
			placeholder="e.g. place_tax"
			value={feeKind}
			oninput={(e) => (feeKind = e.currentTarget.value)}
		/>
	</label>
	<label>
		<span class="muted">from</span>
		<input type="date" value={from} onchange={(e) => (from = e.currentTarget.value)} />
	</label>
	<label>
		<span class="muted">to</span>
		<input type="date" value={to} onchange={(e) => (to = e.currentTarget.value)} />
	</label>
	<button type="button" onclick={() => void loadLedger()}>apply</button>
</div>
{#if loadError}
	<p class="load-error" role="alert">{loadError} <button type="button" onclick={() => void loadLedger()}>retry</button></p>
{:else if !loaded}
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

	.filters button {
		font: inherit;
		font-weight: 600;
		padding: 0.5rem 0.9rem;
		min-height: 2.5rem;
		border-radius: 0.375rem;
		border: none;
		cursor: pointer;
		background: #ffd23f;
		color: #222;
	}

	.ledger-list {
		list-style: none;
		padding: 0;
		margin: 0;
		display: flex;
		flex-direction: column;
		gap: 0.5rem;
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
</style>