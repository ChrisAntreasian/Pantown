<script lang="ts">
	// Admin dashboard shell: tab navigation only — parameters, ledger explorer,
	// audit timeline, encounter scheduler, and the bank panel (ticket 021:
	// district economics + ink issuance with colour picker) live in
	// ./_components (ticket 015). Gated server-side (+page.server.ts); all
	// mutations go through the audited admin RPCs — nothing privileged is
	// written from here.

	// Ticket 013: identity is session-derived — the page load gates on
	// locals.user + is_admin; no actor parameter exists anywhere.

	import AuditTimeline from './_components/AuditTimeline.svelte';
	import DistrictEcon from './_components/DistrictEcon.svelte';
	import EncounterScheduler from './_components/EncounterScheduler.svelte';
	import IssueInk from './_components/IssueInk.svelte';
	import LedgerExplorer from './_components/LedgerExplorer.svelte';
	import ParameterTable from './_components/ParameterTable.svelte';

	type Tab = 'params' | 'bank' | 'ledger' | 'audit' | 'encounters';
	let tab = $state<Tab>('params');
</script>

<svelte:head>
	<title>Admin — Pantown</title>
</svelte:head>

<main>
	<h1>Banker controls</h1>
	<p class="muted">parameters · bank · ledger · audit · encounters — every change audited</p>

	<nav class="tabs" aria-label="sections">
		<button type="button" class:active={tab === 'params'} onclick={() => (tab = 'params')}>Parameters</button>
		<button type="button" class:active={tab === 'bank'} onclick={() => (tab = 'bank')}>Bank</button>
		<button type="button" class:active={tab === 'ledger'} onclick={() => (tab = 'ledger')}>Ledger</button>
		<button type="button" class:active={tab === 'audit'} onclick={() => (tab = 'audit')}>Audit</button>
		<button type="button" class:active={tab === 'encounters'} onclick={() => (tab = 'encounters')}>Encounters</button>
	</nav>

	{#if tab === 'params'}
		<section class="panel" aria-label="bank parameters">
			<ParameterTable />
		</section>
	{/if}

	{#if tab === 'bank'}
		<section class="panel" aria-label="issue ink">
			<IssueInk />
		</section>
		<section class="panel" aria-label="district economics">
			<DistrictEcon />
		</section>
	{/if}

	{#if tab === 'ledger'}
		<section class="panel" aria-label="ledger explorer">
			<LedgerExplorer />
		</section>
	{/if}

	{#if tab === 'audit'}
		<section class="panel" aria-label="audit log">
			<AuditTimeline />
		</section>
	{/if}

	{#if tab === 'encounters'}
		<EncounterScheduler />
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

	@media (min-width: 48rem) {
		h1 {
			font-size: 2rem;
		}

		main {
			align-items: center;
		}
	}
</style>