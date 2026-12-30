<script lang="ts">
	// Color palette grid — extracted from the canvas page (ticket 015).
	import { PALETTE } from '#lib/canvas';

	let { selected = $bindable() }: { selected: string } = $props();
</script>

<div class="palette" role="group" aria-label="color palette">
	{#each PALETTE as color (color)}
		<button
			class="swatch-btn"
			class:selected={selected === color}
			style:background-color="#{color}"
			aria-label="select color {color}"
			onclick={() => (selected = color)}
		></button>
	{/each}
</div>

<style>
	.palette {
		width: 100%;
		max-width: 32rem;
		display: grid;
		grid-template-columns: repeat(6, 1fr);
		gap: 0.5rem;
	}

	.swatch-btn {
		aspect-ratio: 1;
		min-height: 2.75rem;
		border-radius: 0.5rem;
		border: 2px solid transparent;
		padding: 0;
		background: #3a3a3a; /* base button tone; overridden inline */
		cursor: pointer;
		transition:
			transform 120ms ease-out,
			box-shadow 120ms ease-out,
			filter 120ms ease-out,
			border-color 120ms ease-out;
	}

	.swatch-btn:hover {
		filter: saturate(1.16) brightness(1.06);
		transform: translateY(-1px);
		box-shadow: 0 4px 12px rgba(0, 0, 0, 0.28);
	}

	.swatch-btn:active {
		transform: scale(0.96);
	}

	.swatch-btn.selected {
		border-color: #fff;
		box-shadow:
			0 0 0 2px #000,
			0 0 0 5px rgba(255, 210, 63, 0.28),
			0 8px 18px rgba(0, 0, 0, 0.32);
		filter: saturate(1.2) brightness(1.08);
		transform: translateY(-1px);
	}

	@media (prefers-reduced-motion: reduce) {
		.swatch-btn {
			transition: none;
		}

		.swatch-btn:hover,
		.swatch-btn:active,
		.swatch-btn.selected {
			transform: none;
		}
	}

	@media (min-width: 48rem) {
		.palette {
			grid-template-columns: repeat(12, 1fr);
		}
	}
</style>