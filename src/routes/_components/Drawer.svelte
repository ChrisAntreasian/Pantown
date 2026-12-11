<script lang="ts">
	// Right slide-in drawer (ticket 020, design brief §2): the app's side
	// panel. Sections top-down: Ink at Work (jars + income stats + coming-soon
	// stub), Encounters, Favorite districts. Slides in from the right; when
	// collapsed it leaves a small edge tab; the header toggle (HeaderShell)
	// also opens/closes it. Mobile-first: full height, bounded width on phones.
	import type { MeResponse } from '../api/me/+server';
	import EncounterFeed from './EncounterFeed.svelte';
	import FavoritesSection from './FavoritesSection.svelte';
	import IncomePanel from './IncomePanel.svelte';
	import InkJars from './InkJars.svelte';

	let {
		/** Drawer visibility (bindable — the header toggle and edge tab flip it). */
		open = $bindable(false),
		me
	}: {
		open: boolean;
		me: MeResponse | null;
	} = $props();
</script>

<!-- Collapsed state keeps a slim edge tab (design §2: collapsed = tab/edge). -->
{#if !open}
	<button
		type="button"
		class="edge-tab"
		aria-label="open side panel"
		onclick={() => (open = true)}
	>
		panel
	</button>
{/if}

<aside
	class="drawer"
	class:open
	aria-label="side panel"
	aria-hidden={!open}
>
	<div class="drawer-head">
		<span class="drawer-title">panel</span>
		<button type="button" class="close-btn" aria-label="close side panel" onclick={() => (open = false)}>
			✕
		</button>
	</div>

	<div class="drawer-body">
		<section class="drawer-section" aria-label="ink at work">
			<IncomePanel {me} />
			<h3 class="sub-h">your jars</h3>
			<InkJars {me} />
			<p class="stub-note">more ink-at-work detail coming soon</p>
		</section>

		<section class="drawer-section" aria-label="encounters">
			<h2 class="section-h">Encounters</h2>
			<EncounterFeed />
		</section>

		<section class="drawer-section" aria-label="favorite districts">
			<h2 class="section-h">Favorite districts</h2>
			<FavoritesSection {me} />
		</section>
	</div>
</aside>

<style>
	/* Mobile-first: full-height panel from the right edge; width is sensible
	   on phones (88vw capped) and fixed when expanded on larger screens. */
	.edge-tab {
		position: fixed;
		right: 0;
		top: 45%;
		z-index: 30;
		writing-mode: vertical-rl;
		font: inherit;
		font-size: 0.75rem;
		letter-spacing: 0.1em;
		text-transform: uppercase;
		padding: 0.75rem 0.375rem;
		border: none;
		border-radius: 0.375rem 0 0 0.375rem;
		background: rgba(0, 0, 0, 0.45);
		color: #fff;
		cursor: pointer;
	}

	.edge-tab:hover {
		background: rgba(0, 0, 0, 0.65);
	}

	.drawer {
		position: fixed;
		top: var(--header-h, 3.25rem);
		right: 0;
		bottom: 0;
		z-index: 40;
		width: min(22rem, 88vw);
		display: flex;
		flex-direction: column;
		background: rgba(20, 20, 20, 0.92);
		color: #fff;
		border-left: 1px solid rgba(255, 255, 255, 0.12);
		transform: translateX(100%);
		transition: transform 0.25s ease;
		visibility: hidden;
	}

	.drawer.open {
		transform: translateX(0);
		visibility: visible;
	}

	.drawer-head {
		display: flex;
		align-items: center;
		justify-content: space-between;
		padding: var(--space-1) var(--space-2);
		border-bottom: 1px solid rgba(255, 255, 255, 0.1);
	}

	.drawer-title {
		font-weight: 700;
		font-size: 0.875rem;
		text-transform: uppercase;
		letter-spacing: 0.08em;
		opacity: 0.8;
	}

	.close-btn {
		font: inherit;
		font-size: 1rem;
		padding: 0.375rem 0.625rem;
		min-width: 2.5rem;
		min-height: 2.5rem; /* mobile touch target */
		border: none;
		border-radius: 0.375rem;
		background: transparent;
		color: inherit;
		cursor: pointer;
	}

	.close-btn:hover {
		background: rgba(255, 255, 255, 0.1);
	}

	.drawer-body {
		flex: 1;
		overflow-y: auto;
		padding: var(--space-2);
		display: flex;
		flex-direction: column;
		gap: var(--space-2);
	}

	.drawer-section {
		text-align: left;
	}

	/* IncomePanel renders its own "Ink at work" heading with the same look;
	   these styles keep sibling section headings consistent with it. */
	.section-h {
		font-size: 1rem;
		text-transform: uppercase;
		letter-spacing: 0.08em;
		opacity: 0.7;
		margin: 0 0 0.5rem;
	}

	.sub-h {
		font-size: 0.8125rem;
		text-transform: uppercase;
		letter-spacing: 0.08em;
		margin: 0.75rem 0 0.25rem;
		opacity: 0.7;
	}

	.stub-note {
		margin: 0.75rem 0 0;
		font-size: 0.8125rem;
		opacity: 0.5;
		font-style: italic;
	}
</style>