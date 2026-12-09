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

<div class="tilewrap">
	<button type="button" class="tilebutton" {onclick}>
		<img {src} alt="{name} canvas tile" width={size} height={size} />
	</button>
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
		outline: 3px solid #7f9cf5;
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