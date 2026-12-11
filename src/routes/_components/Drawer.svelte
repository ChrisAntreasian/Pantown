<script lang="ts">
	// Right slide-in drawer (design §2): the app's menu surface. Sections
	// load on first open only; focus goes to the close button on open and is
	// restored on close; Escape closes while open.
	import type { MeResponse } from '../api/me/+server';
	import EncounterFeed from './EncounterFeed.svelte';
	import FavoritesSection from './FavoritesSection.svelte';
	import IncomePanel from './IncomePanel.svelte';
	import InkJars from './InkJars.svelte';

	let {
		open = $bindable(false),
		me
	}: {
		open: boolean;
		me: MeResponse | null;
	} = $props();

	let closeBtn = $state<HTMLButtonElement | null>(null);
	let edgeTab = $state<HTMLButtonElement | null>(null);
	let previouslyFocused: HTMLElement | null = null;
	/** Sections fetch once the drawer has been opened at least once. */
	let everOpened = $state(false);

	// Focus management: remember what was focused, focus the close button on
	// open; the cleanup restores focus when the drawer closes.
	$effect(() => {
		if (!open) return;
		everOpened = true;
		previouslyFocused = document.activeElement instanceof HTMLElement ? document.activeElement : null;
		closeBtn?.focus();
		return () => {
			if (open) return;
			const target = previouslyFocused?.isConnected ? previouslyFocused : edgeTab;
			target?.focus();
		};
	});

	// Escape closes the drawer while it is open.
	$effect(() => {
		if (!open) return;
		const onKeydown = (e: KeyboardEvent) => {
			if (e.key === 'Escape') open = false;
		};
		window.addEventListener('keydown', onKeydown);
		return () => window.removeEventListener('keydown', onKeydown);
	});
</script>

<!-- Collapsed state keeps a slim edge tab (design §2: collapsed = tab/edge). -->
{#if !open}
	<button
		type="button"
		bind:this={edgeTab}
		class="edge-tab"
		aria-label="open menu"
		onclick={() => (open = true)}
	>
		menu
	</button>
{/if}

<aside
	id="drawer"
	class="drawer"
	class:open
	aria-label="menu"
	aria-hidden={!open}
>
	<div class="drawer-head">
		<span class="drawer-title">menu</span>
		<button
			type="button"
			bind:this={closeBtn}
			class="close-btn"
			aria-label="close menu"
			onclick={() => (open = false)}
		>
			✕
		</button>
	</div>

	<div class="drawer-body">
		<section class="drawer-section" aria-label="ink at work">
			<IncomePanel {me} active={everOpened} />
			<h3 class="sub-h">your jars</h3>
			<InkJars {me} active={everOpened} />
			<p class="stub-note">more ink-at-work detail coming soon</p>
		</section>

		<section class="drawer-section" aria-label="encounters">
			<EncounterFeed active={everOpened} />
		</section>

		<section class="drawer-section" aria-label="favorite districts">
			<h2 class="section-h">Favorite districts</h2>
			<FavoritesSection {me} active={everOpened} />
		</section>
	</div>
</aside>

<style>
	/* Mobile-first: full-height panel from the right edge; width is bounded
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

	/* FavoritesSection renders no heading of its own; this keeps its section
	   heading consistent with the other sections. */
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
