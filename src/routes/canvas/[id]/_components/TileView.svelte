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

<!-- Cell selection is pointer-driven; the interactive surface is the
	 CellActions panel. A non-focusable div drops the dead focus affordance
	 (ticket 024 item 21); no role — a click-bearing div should not claim
	 presentation semantics (CR PR #10 nit 16). -->
<div class="tilewrap">
	<!-- svelte-ignore a11y_no_static_element_interactions -->
	<!-- svelte-ignore a11y_click_events_have_key_events -->
	<div class="tilebutton" {onclick}>
		<img {src} alt="{name} canvas tile" width={size} height={size} />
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
