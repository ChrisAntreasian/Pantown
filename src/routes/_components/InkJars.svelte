<script lang="ts">
	// Ink jars (design §5): one CSS jar per colour the user owns; fill =
	// deployed / total from /api/ink-jars. Total = 0 renders an empty jar.
	import type { MeResponse } from '../api/me/+server';
	import type { InkJar, InkJarsResponse } from '#lib/jars';
	import { isColorKey, jarFillFraction, jarRemainingAmount } from '#lib/jars';
	import { loadJson } from '#lib/loadJson';
	import Tooltip from './Tooltip.svelte';

	let {
		me,
		/** Sections stay idle until the drawer has been opened once. */
		active = true
	}: {
		me: MeResponse | null;
		active?: boolean;
	} = $props();

	let jars = $state<Record<string, InkJar>>({});
	let colourNames = $state<Record<string, string>>({});
	let loading = $state(false);
	let loadError = $state(false);

	async function load() {
		loading = true;
		loadError = false;
		const [jarsData, namesData] = await Promise.all([
			loadJson<InkJarsResponse>('/api/ink-jars'),
			loadJson<Array<{ color_hex: string; name: string }>>('/api/colour-names')
		]);
		// Error state stays distinct from "no jars yet" (CR PR #8).
		if (jarsData?.success) {
			jars = jarsData.jars ?? {};
		} else {
			loadError = true;
		}
		if (namesData) {
			colourNames = Object.fromEntries(
				namesData.map((n) => [n.color_hex.toLowerCase(), n.name])
			);
		}
		loading = false;
	}

	$effect(() => {
		if (!active) return;
		if (me?.authenticated && me.profile) void load();
		else jars = {};
	});

	const entries = $derived(
		Object.entries(jars).sort(([a], [b]) => a.localeCompare(b))
	);
</script>

{#if loadError}
	<p class="error-text" role="alert">couldn't measure your ink</p>
	<button type="button" class="retry" onclick={() => void load()}>retry</button>
{:else if entries.length === 0}
	<p class="muted">{loading ? 'measuring ink…' : 'no ink jars yet — issue colours to start'}</p>
{:else}
	<ul class="jars" aria-label="ink jars">
		{#each entries as [color, jar] (color)}
			{@const fill = jarFillFraction(jar)}
			{@const label = colourNames[color] ?? `#${color}`}
			{@const ink = isColorKey(color) ? color : '808080'}
			<li>
				<Tooltip placement="top">
					{#snippet children()}
						<span class="jar" style={`--ink:#${ink}`}>
							<span class="jar-fill" style={`height:${fill * 100}%`}></span>
						</span>
					{/snippet}
					{#snippet content()}
						<strong>{label}</strong>
						<div>remaining {jarRemainingAmount(jar)}</div>
						<div>{Math.round(fill * 100)}% jar fill</div>
					{/snippet}
				</Tooltip>
				<span class="jar-label">{label}</span>
			</li>
		{/each}
	</ul>
{/if}

<style>
	/* Mobile-first: jars wrap in a row; each entry is a labelled jar column. */
	p {
		margin: 0;
	}

	.muted {
		opacity: 0.65;
		font-size: 0.875rem;
	}

	.error-text {
		font-size: 0.875rem;
		color: #ffb3b3;
	}

	.retry {
		font: inherit;
		font-size: 0.8125rem;
		margin-top: 0.25rem;
		padding: 0.5rem 0.75rem;
		min-height: 2.5rem;
		border: 1px solid rgba(255, 255, 255, 0.3);
		border-radius: 0.375rem;
		background: transparent;
		color: inherit;
		cursor: pointer;
	}

	.jars {
		list-style: none;
		padding: 0;
		margin: 0;
		display: flex;
		flex-wrap: wrap;
		gap: var(--space-1);
	}

	.jars li {
		display: flex;
		flex-direction: column;
		align-items: center;
		gap: 0.25rem;
		width: 3rem;
	}

	/* The jar itself (design §5: CSS jar): a fill layer, height = fill %. */
	.jar {
		position: relative;
		display: flex;
		align-items: flex-end;
		width: 2rem;
		height: 2.75rem;
		border: 2px solid rgba(255, 255, 255, 0.8);
		border-top-width: 3px;
		border-radius: 0.25rem 0.25rem 0.58rem 0.58rem;
		background: rgba(255, 255, 255, 0.08);
		overflow: hidden;
		box-shadow: inset 0 0 0 1px rgba(0, 0, 0, 0.25);
	}

	.jar-fill {
		width: 100%;
		background: var(--ink, #808080);
		transition: height 0.3s ease;
	}

	.jar::before {
		content: '';
		position: absolute;
		top: 0.08rem;
		left: 30%;
		width: 40%;
		height: 0.22rem;
		border-radius: 0.2rem;
		border: 1px solid rgba(255, 255, 255, 0.45);
		background: rgba(0, 0, 0, 0.22);
	}

	.jar::after {
		content: '';
		position: absolute;
		left: 0.16rem;
		top: 0.34rem;
		bottom: 0.3rem;
		width: 0.2rem;
		border-radius: 999px;
		background: rgba(255, 255, 255, 0.28);
		pointer-events: none;
	}

	.jar-label {
		font-size: 0.625rem;
		opacity: 0.8;
		max-width: 100%;
		overflow: hidden;
		text-overflow: ellipsis;
		white-space: nowrap;
	}
</style>
