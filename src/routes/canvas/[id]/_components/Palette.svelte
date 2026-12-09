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
	}

	.swatch-btn.selected {
		border-color: #fff;
		box-shadow: 0 0 0 2px #000;
	}

	@media (min-width: 48rem) {
		.palette {
			grid-template-columns: repeat(12, 1fr);
		}
	}
</style>