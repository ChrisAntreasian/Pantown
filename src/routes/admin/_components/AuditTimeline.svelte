<script lang="ts">
	import { onMount } from 'svelte';
	// Admin audit timeline — extracted from the admin page (ticket 015).
	// Read-only view of the audited-actions feed.
	import { auditActionLabel, type AuditRow } from '#lib/admin';

	let audit = $state<AuditRow[]>([]);
	let loaded = $state(false);
	let loadError = $state<string | null>(null);

	async function loadAudit() {
		// Outage must never render as "no rows yet" (ticket 022): surface the
		// failure and offer a retry, canvas feed.loadError pattern.
		loadError = null;
		try {
			const res = await fetch('/api/admin/audit?limit=50');
			if (!res.ok) throw new Error(`request failed (${res.status})`);
			const body = (await res.json()) as { audit?: AuditRow[] };
			audit = body.audit ?? [];
			loaded = true;
		} catch {
			loadError = 'could not load the audit log';
		}
	}

	// Mounts when its tab opens — same lazy-load timing as before extraction
	// (and SSR-safe: relative-URL fetches must not run eagerly during SSR).
	onMount(() => {
		void loadAudit();
	});
</script>

<h2>Admin audit log</h2>
<p class="muted">Who did what, when — newest first.</p>
{#if loadError}
	<p class="load-error" role="alert">{loadError} <button type="button" onclick={() => void loadAudit()}>retry</button></p>
{:else if !loaded}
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

	.audit-list {
		list-style: none;
		padding: 0;
		margin: 0;
		display: flex;
		flex-direction: column;
		gap: 0.5rem;
	}

	.audit-list li {
		background: rgba(0, 0, 0, 0.2);
		border-radius: 0.375rem;
		padding: 0.5rem 0.75rem;
	}

	.audit-list li p {
		margin: 0.2rem 0;
		font-size: 0.875rem;
	}

	.audit-list .when {
		font-size: 0.75rem;
	}
</style>