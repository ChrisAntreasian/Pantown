<script lang="ts">
	// The district tile image inside a full-width click target — extracted
	// from the canvas page (ticket 015). Pure view; click math stays in #lib/canvas.
	let {
		src,
		size,
		name,
		onclick
	}: {
		src: string | undefined;
		size: number;
		name: string;
		onclick: (event: MouseEvent) => void;
	} = $props();
</script>

<!-- CR PR #10 round-2 R4: tile selection is a required interaction, so the
	 target keeps a keyboard path — tabindex=0 + Enter/Space activation that
	 re-dispatches as a click at the element centre (the page's cellFromPoint
	 math owns selection; no parallel keyboard model). role=button because the
	 div carries click+key interactions (CR PR #10 nit 16). -->
<div class="tilewrap">
	<div
		class="tilebutton"
		tabindex="0"
		role="button"
		aria-label="{name} canvas — press Enter to select the centre cell"
		{onclick}
		onkeydown={(event) => {
			if (event.key !== 'Enter' && event.key !== ' ') return;
			event.preventDefault();
			const rect = event.currentTarget.getBoundingClientRect();
			event.currentTarget.dispatchEvent(
				new MouseEvent('click', {
					clientX: rect.left + rect.width / 2,
					clientY: rect.top + rect.height / 2,
					bubbles: true
				})
			);
		}}
	>
		<img {src} alt="" width={size} height={size} />
	</div>
</div>

<style>
	.tilewrap {
		width: 100%;
		max-width: 32rem;
	}

	.tilewrap .tilebutton {
		display: block;
		width: 100%;
		padding: 0;
		border: none;
		background: none;
		touch-action: manipulation;
		cursor: crosshair;
	}

	.tilewrap .tilebutton:focus-visible {
		outline: 3px solid #ffd23f;
		outline-offset: 2px;
	}

	.tilewrap img {
		display: block;
		width: 100%;
		height: auto;
		aspect-ratio: 1;
		border: 2px solid #555;
		border-radius: 0.25rem;
		user-select: none;
	}
</style>
