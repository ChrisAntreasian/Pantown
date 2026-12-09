<script lang="ts">
	// Telegraphed adversary banner: countdown, live warning, aftermath —
	// extracted from the landing encounter feed (ticket 015). Pure view;
	// the status line comes from the tested #lib/encounters.
	import { bossStatusLine, type EncounterFeedItem } from '#lib/encounters';

	let { enc }: { enc: EncounterFeedItem } = $props();

	let status = $derived(bossStatusLine(enc));
</script>

<div class="boss-banner" class:boss-live={enc.state === 'active'}>
	{#if enc.boss?.valid}
		<p class="boss-status">{status}</p>
		{#if enc.boss.stakes}
			<p class="boss-stakes">Stakes: {enc.boss.stakes}</p>
		{/if}
	{:else}
		<p class="enc-feedback" role="alert">{enc.boss?.message ?? 'Boss spec invalid.'}</p>
	{/if}
</div>

<style>
	.boss-banner {
		margin-top: 0.5rem;
		padding: 0.5rem 0.75rem;
		border-radius: 0.375rem;
		border: 1px solid rgba(255, 255, 255, 0.35);
		background: #000;
		color: #fff;
	}

	.boss-banner.boss-live {
		border-color: #fff;
		box-shadow: 0 0 0 2px rgba(255, 255, 255, 0.35);
		animation: boss-pulse 2s ease-in-out infinite;
	}

	.boss-status {
		margin: 0;
		font-weight: 600;
	}

	.boss-stakes {
		margin: 0.35rem 0 0;
		font-size: 0.875rem;
		opacity: 0.85;
	}

	.enc-feedback {
		margin: 0.5rem 0 0;
		font-size: 0.875rem;
		color: #ffd23f;
	}

	@keyframes boss-pulse {
		0%,
		100% {
			box-shadow: 0 0 0 2px rgba(255, 255, 255, 0.35);
		}
		50% {
			box-shadow: 0 0 0 4px rgba(255, 255, 255, 0.15);
		}
	}

	@media (prefers-reduced-motion: reduce) {
		.boss-banner.boss-live {
			animation: none;
		}
	}
</style>