<script lang="ts">
	// Ink jars (ticket 020, design brief §5): one small CSS jar per colour the
	// user owns; fill height = deployed / total from the server (/api/ink-jars,
	// get_ink_jars RPC). total = 0 renders an empty jar — no divide-by-zero
	// (jarFillFraction guards). Tooltip (ticket 017) shows the numbers.
	import type { MeResponse } from '../api/me/+server';
	import type { InkJarsResponse, InkJar } from '#lib/jars';
	import { jarFillFraction } from '#lib/jars';
	import Tooltip from './Tooltip.svelte';

	let { me }: { me: MeResponse | null } = $props();

	let jars = $state<Record<string, InkJar>>({});
	let colourNames = $state<Record<string, string>>({});
	let loading = $state(false);

	async function load() {
		loading = true;
		try {
			const [jarsRes, namesRes] = await Promise.all([
				fetch('/api/ink-jars'),
				fetch('/api/colour-names')
			]);
			if (jarsRes.ok) {
				const data = (await jarsRes.json()) as InkJarsResponse;
				jars = data.success ? (data.jars ?? {}) : {};
			}
			if (namesRes.ok) {
				const names = (await namesRes.json()) as Array<{ color_hex: string; name: string }>;
				colourNames = Object.fromEntries(
					names.map((n) => [n.color_hex.toLowerCase(), n.name])
				);
			}
		} catch {
			// Keep whatever we had — jars are a dashboard nicety, not critical.
		} finally {
			loading = false;
		}
	}

	// Load as soon as a signed-in profile is known (same pattern as IncomePanel).
	$effect(() => {
		if (me?.authenticated && me.profile) void load();
		else jars = {};
	});

	const entries = $derived(
		Object.entries(jars).sort(([a], [b]) => a.localeCompare(b))
	);
</script>

{#if entries.length === 0}
	<p class="muted">{loading ? 'measuring ink…' : 'no ink jars yet — issue colours to start'}</p>
{:else}
	<ul class="jars" aria-label="ink jars">
		{#each entries as [color, jar] (color)}
			{@const fill = jarFillFraction(jar)}
			{@const label = colourNames[color] ?? `#${color}`}
			<li>
				<Tooltip placement="top">
					{#snippet children()}
						<span class="jar" style={`--ink:#${color}`}>
							<span class="jar-fill" style={`height:${fill * 100}%`}></span>
						</span>
					{/snippet}
					{#snippet content()}
						<strong>{label}</strong>
						<div>deployed {jar.deployed} / total {jar.total}</div>
						<div>{Math.round(fill * 100)}% out in the city</div>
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

	/* The jar itself (design §5: CSS jar, not vector icon): a div with a fill
	   layer whose height = fill %. */
	.jar {
		display: flex;
		align-items: flex-end;
		width: 2rem;
		height: 2.75rem;
		border: 2px solid rgba(255, 255, 255, 0.75);
		border-top-width: 3px;
		border-radius: 0.25rem 0.25rem 0.5rem 0.5rem;
		background: rgba(0, 0, 0, 0.3);
		overflow: hidden;
	}

	.jar-fill {
		width: 100%;
		background: var(--ink, #808080);
		transition: height 0.3s ease;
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