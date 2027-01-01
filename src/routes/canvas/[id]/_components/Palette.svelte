<script lang="ts">
	// Color palette grid — extracted from the canvas page (ticket 015).
	import { PALETTE } from '#lib/canvas';

	let {
		selected = $bindable(),
		levels = {}
	}: { selected: string; levels?: Record<string, number> } = $props();
</script>

<div class="palette" role="group" aria-label="color palette">
	{#each PALETTE as color (color)}
		{@const level = Math.max(0, Math.min(1, levels[color.toLowerCase()] ?? 1))}
		<button
			class="swatch-btn"
			class:selected={selected === color}
			style={`--swatch-color:#${color}; --jar-level:${Math.round(level * 100)}%;`}
			aria-label="select color {color}"
			onclick={() => (selected = color)}
		>
			<span class="jar-fill" aria-hidden="true"></span>
		</button>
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
		position: relative;
		overflow: hidden;
		aspect-ratio: 1;
		min-height: 2.75rem;
		border-radius: 0.35rem 0.35rem 0.55rem 0.55rem;
		border: 2px solid rgba(255, 255, 255, 0.65);
		padding: 0;
		background: rgba(0, 0, 0, 0.28);
		cursor: pointer;
		transition:
			transform 120ms ease-out,
			box-shadow 120ms ease-out,
			filter 120ms ease-out,
			border-color 120ms ease-out;
	}

	.swatch-btn .jar-fill {
		position: absolute;
		inset: auto 0 0 0;
		height: var(--jar-level, 100%);
		background: var(--swatch-color, #808080);
	}

	.swatch-btn::before {
		content: '';
		position: absolute;
		top: 0.15rem;
		left: 28%;
		width: 44%;
		height: 0.3rem;
		border-radius: 0.25rem;
		border: 1px solid rgba(255, 255, 255, 0.45);
		background: rgba(0, 0, 0, 0.22);
		z-index: 1;
	}

	.swatch-btn::after {
		content: '';
		position: absolute;
		left: 0.22rem;
		top: 0.42rem;
		bottom: 0.4rem;
		width: 0.26rem;
		border-radius: 999px;
		background: rgba(255, 255, 255, 0.28);
		pointer-events: none;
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
		border-color: #fff8c4;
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