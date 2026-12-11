<script lang="ts">
		// City encounters feed (ticket 015): "Check" triggers server-side
	// commission detection; nothing is decided client-side.
	import {
		describeCheckResult,
		encounterStateLabel,
		requirementLines,
		type CheckEncounterResult,
		type EncounterFeedItem
	} from '#lib/encounters';
	import BossBanner from './BossBanner.svelte';
	import { loadJson } from '#lib/loadJson';

	let {
		/** Sections stay idle until the drawer has been opened once. */
		active = true
	}: {
		active?: boolean;
	} = $props();

	let encounters = $state<EncounterFeedItem[]>([]);
	// Ticket 024 item 16: load failure is its own state — never conflate it
	// with "calendar empty" (loadJson resolves undefined on any failure).
	let loadError = $state(false);
	let checkingId = $state<string | null>(null);
	let checkFeedback = $state<Record<string, string | null>>({});

	async function loadEncounters() {
		loadError = false;
		const data = await loadJson<{ success?: boolean; encounters?: EncounterFeedItem[] }>(
			'/api/encounters'
		);
		if (data === undefined) {
			loadError = true;
			return;
		}
		encounters = data.encounters ?? [];
	}

	async function checkEncounter(id: string) {
		if (checkingId) return;
		checkingId = id;
		checkFeedback[id] = null;
		try {
			const res = await fetch(`/api/encounters/${id}/check`, { method: 'POST' });
			const result = (await res.json()) as CheckEncounterResult;
			checkFeedback[id] =
				describeCheckResult(result) ??
				(result.success ? null : (result.message ?? 'Check failed — try again.'));
			if (result.success) void loadEncounters(); // state/progress may have changed
		} catch {
			checkFeedback[id] = 'Network error — try again.';
		} finally {
			checkingId = null;
		}
	}

	// $effect is client-only, so the relative-URL fetch stays SSR-safe; the
	// drawer keeps this section idle until first open (CR PR #8).
	$effect(() => {
		if (!active) return;
		void loadEncounters();
	});
</script>

<h2>Encounters</h2>
{#if loadError}
	<p class="enc-feedback" role="alert">couldn't load the calendar —</p>
	<button type="button" class="enc-retry" onclick={() => void loadEncounters()}>retry</button>
{:else if encounters.length === 0}
	<p class="muted">nothing on the calendar yet</p>
{:else}
	<ul class="enc-list">
		{#each encounters as enc (enc.id)}
			<li class="enc">
				<div class="enc-head">
					<strong>{enc.announcement ?? enc.type}</strong>
					<span class="badge enc-state {enc.state}">{encounterStateLabel(enc.state)}</span>
				</div>
				<div class="muted">{#each enc.districts as d (d.id)}<a href="/canvas/{d.id}">{d.name}</a>{/each}</div>
				{#if enc.state === 'scheduled'}
					<p class="muted">starts {new Date(enc.starts_at).toLocaleDateString()}</p>
				{/if}
				{#if enc.commission?.valid}
					<ul class="enc-reqs">
						{#each requirementLines(enc.commission) as line (line)}
							<li>{line}</li>
						{/each}
					</ul>
					<p class="muted enc-reward">
						Reward {enc.commission.reward?.ink ?? 0} ink +
						{enc.commission.reward?.tokens ?? 0} tokens —
						{enc.commission.payout === 'owner'
							? 'goes to the district owner'
							: 'split among all contributors'}.
					</p>
					{#if enc.state === 'active'}
						<button
							type="button"
							class="enc-check"
							disabled={checkingId !== null}
							onclick={() => void checkEncounter(enc.id)}
						>
							{checkingId === enc.id ? 'checking…' : 'Check pattern'}
						</button>
					{/if}
					{#if checkFeedback[enc.id]}
						<p class="enc-feedback" role="status">{checkFeedback[enc.id]}</p>
					{/if}
				{:else if enc.commission && !enc.commission.valid}
					<p class="enc-feedback" role="alert">{enc.commission.message ?? 'Pattern spec invalid.'}</p>
				{:else if enc.boss}
					<BossBanner {enc} />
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

	p {
		margin: 0;
	}

	.muted {
		opacity: 0.65;
		font-size: 0.875rem;
	}

	.enc-list {
		list-style: none;
		padding: 0;
		margin: 0;
		display: flex;
		flex-direction: column;
		gap: 0.75rem;
	}

	.enc {
		background: rgba(0, 0, 0, 0.2);
		border-radius: 0.375rem;
		padding: 0.6rem 0.75rem;
	}

	.enc-head {
		display: flex;
		justify-content: space-between;
		align-items: baseline;
		gap: 0.5rem;
	}

	.enc a {
		color: #fff;
	}

	.badge {
		font-size: 0.6875rem;
		text-transform: uppercase;
		letter-spacing: 0.06em;
		padding: 0.15rem 0.45rem;
		border-radius: 999px;
		white-space: nowrap;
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

	.badge.enc-state.expired,
	.badge.enc-state.cancelled,
	.badge.enc-state.failed {
		background: rgba(255, 255, 255, 0.12);
		opacity: 0.75;
	}

	.enc-reqs {
		margin: 0.4rem 0 0;
		padding-left: 1.1rem;
		font-size: 0.9375rem;
	}

	.enc-reward {
		margin: 0.35rem 0 0;
	}

	.enc-check {
		margin-top: 0.5rem;
		font: inherit;
		font-weight: 600;
		padding: 0.4rem 0.8rem;
		min-height: 2.5rem; /* mobile touch target */
		border-radius: 0.375rem;
		border: none;
		background: rgba(255, 255, 255, 0.9);
		color: #222;
		cursor: pointer;
	}

	.enc-check:disabled {
		opacity: 0.5;
		cursor: default;
	}

	.enc-retry {
		margin-top: 0.4rem;
		font: inherit;
		padding: 0.3rem 0.7rem;
		min-height: 2.25rem;
		border-radius: 0.375rem;
		border: 1px solid rgba(255, 255, 255, 0.3);
		background: transparent;
		color: inherit;
		cursor: pointer;
	}

	.enc-feedback {
		margin: 0.5rem 0 0;
		font-size: 0.875rem;
		color: #ffd23f;
	}
</style>
