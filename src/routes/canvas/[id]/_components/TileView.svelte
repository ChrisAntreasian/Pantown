<script lang="ts">
	import { moveCell, type CellDir } from '#lib/canvas';
	import type { EditOp } from '#lib/editBuffer';

	// The district tile image inside a full-width click target — extracted
	// from the canvas page (ticket 015). Click math stays in #lib/canvas;
	// keyboard navigation steps the cursor through the same cell model.
	let {
		src,
		size,
		name,
		flashCell = null,
		flashToken = 0,
		drawEnabled = false,
		bufferOps = [],
		onCellPointerDown = undefined,
		onCellPointerMove = undefined,
		onCellPointerUp = undefined,
		onclick = undefined
	}: {
		src: string | undefined;
		size: number;
		name: string;
		flashCell?: { x: number; y: number } | null;
		flashToken?: number;
		drawEnabled?: boolean;
		bufferOps?: EditOp[];
		onCellPointerDown?: ((cell: { x: number; y: number }) => void) | undefined;
		onCellPointerMove?: ((cell: { x: number; y: number }) => void) | undefined;
		onCellPointerUp?: (() => void) | undefined;
		onclick?: ((event: MouseEvent) => void) | undefined;
	} = $props();

	// Keyboard model — roving cursor (review observation): focus stays on the
	// tile button; arrows move an in-tile cell cursor (clamped, shown as a
	// marker); Enter/Space clicks the cursor (tile centre until first moved).
	let cursor = $state<{ x: number; y: number } | null>(null);
	let drawing = $state(false);
	let lastDrawCell = $state<{ x: number; y: number } | null>(null);

	function activateCell(target: HTMLElement, cell: { x: number; y: number }) {
		const rect = target.getBoundingClientRect();
		target.dispatchEvent(
			new MouseEvent('click', {
				clientX: rect.left + ((cell.x + 0.5) / size) * rect.width,
				clientY: rect.top + ((cell.y + 0.5) / size) * rect.height,
				bubbles: true
			})
		);
	}

	function cellFromPointerEvent(target: HTMLElement, event: PointerEvent): { x: number; y: number } | null {
		if (size <= 0) return null;
		const rect = target.getBoundingClientRect();
		const x = Math.floor(((event.clientX - rect.left) / rect.width) * size);
		const y = Math.floor(((event.clientY - rect.top) / rect.height) * size);
		if (x < 0 || y < 0 || x >= size || y >= size) return null;
		return { x, y };
	}
</script>

<!-- CR PR #10 round-2 R4: tile selection is a required interaction, so the
	 target keeps a keyboard path — tabindex=0, arrow keys to move a cell
	 cursor, Enter/Space activation that re-dispatches as a click at the
	 cursor's cell (the page's cellFromPoint math owns selection; no parallel
	 keyboard model). role=button because the div carries click+key
	 interactions (CR PR #10 nit 16). -->
<div class="tilewrap">
	<div
		class="tilebutton"
		class:draw-enabled={drawEnabled}
		tabindex="0"
		role="button"
		aria-label={drawEnabled
			? `${name} canvas — drag or tap to draw, Enter selects`
			: `${name} canvas — arrow keys move the cell cursor, Enter selects`}
		{onclick}
		onpointerdown={(event) => {
			cursor = null;
			if (!drawEnabled || !onCellPointerDown) return;
			const target = event.currentTarget as HTMLElement;
			target.setPointerCapture(event.pointerId);
			const cell = cellFromPointerEvent(target, event);
			if (!cell) return;
			drawing = true;
			lastDrawCell = cell;
			onCellPointerDown(cell);
		}}
		onpointermove={(event) => {
			if (!drawEnabled || !drawing || !onCellPointerMove) return;
			const target = event.currentTarget as HTMLElement;
			const cell = cellFromPointerEvent(target, event);
			if (!cell) return;
			if (lastDrawCell && lastDrawCell.x === cell.x && lastDrawCell.y === cell.y) return;
			lastDrawCell = cell;
			onCellPointerMove(cell);
		}}
		onpointerup={(event) => {
			if (!drawEnabled) return;
			const target = event.currentTarget as HTMLElement;
			if (target.hasPointerCapture(event.pointerId)) target.releasePointerCapture(event.pointerId);
			drawing = false;
			lastDrawCell = null;
			onCellPointerUp?.();
		}}
		onpointercancel={(event) => {
			if (!drawEnabled) return;
			const target = event.currentTarget as HTMLElement;
			if (target.hasPointerCapture(event.pointerId)) target.releasePointerCapture(event.pointerId);
			drawing = false;
			lastDrawCell = null;
			onCellPointerUp?.();
		}}
		onkeydown={(event) => {
			if (event.key === 'Enter' || event.key === ' ') {
				event.preventDefault();
				const cell = cursor ?? { x: Math.floor((size - 1) / 2), y: Math.floor((size - 1) / 2) };
				if (drawEnabled && onCellPointerDown) {
					onCellPointerDown(cell);
					onCellPointerUp?.();
				} else {
					activateCell(event.currentTarget as HTMLElement, cell);
				}
				return;
			}
			const dir: CellDir | null =
				event.key === 'ArrowLeft'
					? 'left'
					: event.key === 'ArrowRight'
						? 'right'
						: event.key === 'ArrowUp'
							? 'up'
							: event.key === 'ArrowDown'
								? 'down'
								: null;
			if (!dir) return;
			event.preventDefault();
			cursor = moveCell(cursor, dir, size);
		}}
	>
		<img {src} alt="" width={size} height={size} />
		{#if bufferOps.length > 0 && size > 0}
			{#each bufferOps as op (op.x + ':' + op.y + ':' + op.kind)}
				<div
					class="tilebuffer {op.kind}"
					aria-hidden="true"
					style="left: {(op.x / size) * 100}%; top: {(op.y / size) * 100}%; width: {100 / size}%; height: {100 / size}%; --buffer-color:#{op.color || 'ff2d2d'};"
				></div>
			{/each}
		{/if}
		{#if flashCell && size > 0}
			{#key flashToken}
				<div
					class="tileflash"
					aria-hidden="true"
					style="left: {(flashCell.x / size) * 100}%; top: {(flashCell.y / size) * 100}%; width: {100 / size}%; height: {100 / size}%;"
				></div>
			{/key}
		{/if}
		{#if cursor && size > 0}
			<div
				class="tilecursor"
				aria-hidden="true"
				style="left: {(cursor.x / size) * 100}%; top: {(cursor.y / size) * 100}%; width: {100 / size}%; height: {100 / size}%;"
			></div>
		{/if}
	</div>
</div>

<style>
	.tilewrap {
		width: 100%;
		max-width: 32rem;
	}

	.tilewrap .tilebutton {
		display: block;
		position: relative;
		width: 100%;
		padding: 0;
		border: none;
		background: none;
		touch-action: manipulation;
		cursor: crosshair;
	}

	.tilewrap .tilebutton.draw-enabled {
		touch-action: none;
	}

	.tilewrap .tilebutton:focus-visible {
		outline: 3px solid #ffd23f;
		outline-offset: 2px;
	}

	/* Keyboard cell cursor (roving-cursor model): a highlighted cell outline. */
	.tilewrap .tilecursor {
		position: absolute;
		box-sizing: border-box;
		border: 2px solid #ffd23f;
		border-radius: 0.125rem;
		pointer-events: none;
	}

	.tilewrap .tileflash {
		position: absolute;
		box-sizing: border-box;
		border: 2px solid rgba(255, 210, 63, 0.95);
		border-radius: 0.125rem;
		background: rgba(255, 210, 63, 0.3);
		pointer-events: none;
		animation: tileflash-pop 320ms ease-out;
	}

	.tilewrap .tilebuffer {
		position: absolute;
		box-sizing: border-box;
		pointer-events: none;
	}

	.tilewrap .tilebuffer.place {
		background: var(--buffer-color, #ffd23f);
		opacity: 0.8;
	}

	.tilewrap .tilebuffer.reclaim {
		background: rgba(255, 45, 45, 0.45);
		border: 1px solid rgba(255, 184, 184, 0.75);
	}

	@keyframes tileflash-pop {
		from {
			opacity: 1;
			transform: scale(0.9);
		}
		to {
			opacity: 0;
			transform: scale(1.05);
		}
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

	@media (prefers-reduced-motion: reduce) {
		.tilewrap .tileflash {
			animation: none;
		}
	}
</style>
