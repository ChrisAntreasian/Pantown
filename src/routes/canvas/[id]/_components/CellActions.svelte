<script lang="ts">
	// Cell action bar for the selected pixel — extracted from the canvas page
	// (ticket 015). Owns the place/reclaim write flow; every write still goes
	// through /api routes -> place_pixel / reclaim_pixel RPCs.
	import { describeError, taxPreview, type CanvasParams, type CanvasRpcResult, type PixelRow } from '#lib/canvas';

	let {
		pending,
		pixel,
		pendingOwnerName,
		selectedColor,
		params,
		districtId,
		actorId,
		busy = $bindable(false),
		onClose,
		onDone,
		onCommitted,
		onRefresh
	}: {
		pending: { x: number; y: number };
		pixel: PixelRow | null;
		pendingOwnerName: string | null;
		selectedColor: string;
		params: CanvasParams;
		districtId: string;
		actorId: string | null;
		busy: boolean;
		/** Clear the cell selection (close/cancel buttons). */
		onClose: () => void;
		onDone: (kind: 'error' | 'ok', text: string) => void;
		/** After a successful write: page refreshes, rechecks objectives if home. */
		onCommitted: () => Promise<void>;
		/** On cell_occupied: page just refreshes (its pixel data is stale). */
		onRefresh: () => Promise<void>;
	} = $props();

	let pendingIsMine = $derived(Boolean(pixel && pixel.owner_profile_id === actorId));
	let pendingIsOthers = $derived(Boolean(pixel && pixel.owner_profile_id !== actorId));

	let placeTax = $derived(taxPreview(params.pixel_ink_cost, params.place_tax_percent));
	// Reclaim preview: recorded-cost approximation (the refund is the pixel's
	// recorded ink_cost) minus district tax and the district flat fee (021).
	let reclaimFee = $derived(params.reclaim_fee ?? 0);
	let reclaimTax = $derived(taxPreview(params.pixel_ink_cost, params.reclaim_tax_percent));

	async function place() {
		if (!actorId) return;
		busy = true;
		try {
			const res = await fetch(`/api/districts/${districtId}/pixels`, {
				method: 'POST',
				headers: { 'content-type': 'application/json' },
				body: JSON.stringify({
					x: pending.x,
					y: pending.y,
					color_hex: selectedColor
				})
			});
			const result = (await res.json()) as CanvasRpcResult;
			if (result.success) {
				onDone('ok', `Placed at (${pending.x}, ${pending.y}): ${result.ink_spent} ink + ${result.tax} tax`);
				await onCommitted();
			} else {
				onDone('error', describeError(result.error));
				if (result.error === 'cell_occupied') await onRefresh();
			}
		} catch {
			onDone('error', 'Network error — placement not committed. Try again.');
		} finally {
			busy = false;
		}
	}

	async function reclaim() {
		if (!actorId) return;
		busy = true;
		try {
			const res = await fetch(`/api/districts/${districtId}/pixels`, {
				method: 'DELETE',
				headers: { 'content-type': 'application/json' },
				body: JSON.stringify({ x: pending.x, y: pending.y })
			});
			const result = (await res.json()) as CanvasRpcResult;
			if (result.success) {
				onDone('ok', `Reclaimed from (${pending.x}, ${pending.y}): +${result.ink_received} ink − ${result.tax} tax`);
				await onCommitted();
			} else {
				onDone('error', describeError(result.error));
			}
		} catch {
			onDone('error', 'Network error — reclaim not committed. Try again.');
		} finally {
			busy = false;
		}
	}
</script>

<div class="actionbar" role="group" aria-label="cell actions">
	{#if pendingIsOthers}
		<p>Cell ({pending.x}, {pending.y}) is occupied — owned by {pendingOwnerName}.</p>
		<button onclick={onClose}>close</button>
	{:else if pendingIsMine && pixel}
		<p>Your pixel ({pixel.color_hex}) at ({pending.x}, {pending.y}).</p>
		<div class="actions">
			<button disabled={busy} onclick={place}>
				Repaint {selectedColor} · −{params.pixel_ink_cost + placeTax} ink
			</button>
			<button disabled={busy} onclick={reclaim}>
				Reclaim · +{params.pixel_ink_cost - reclaimTax - reclaimFee} ink
			</button>
			<button onclick={onClose}>cancel</button>
		</div>
	{:else}
		<p>
			Paint ({pending.x}, {pending.y})
			<span class="swatch" style:background-color="#{selectedColor}"></span>
			{selectedColor} · costs {params.pixel_ink_cost} ink + {placeTax} tax
		</p>
		<div class="actions">
			<button disabled={busy} onclick={place}>Place</button>
			<button onclick={onClose}>cancel</button>
		</div>
	{/if}
</div>

<style>
	.actionbar {
		width: 100%;
		max-width: 32rem;
		background: linear-gradient(180deg, #242424 0%, #1a1a1a 100%);
		border: 1px solid #5f5f5f;
		border-radius: 0.5rem;
		padding: 0.6rem 0.75rem;
		font-size: 0.9rem;
	}

	.actionbar p {
		margin: 0 0 0.5rem;
	}

	.actions {
		display: flex;
		flex-wrap: wrap;
		gap: 0.5rem;
	}

	.actionbar button {
		background: linear-gradient(180deg, #4a4a4a 0%, #353535 100%);
		color: #f5f5f5;
		border: 1px solid #666;
		border-radius: 0.5rem;
		padding: 0.6rem 0.9rem;
		font-size: 0.95rem;
		min-height: 2.5rem; /* mobile touch target */
		cursor: pointer;
		transition:
			transform 120ms ease-out,
			box-shadow 120ms ease-out,
			filter 120ms ease-out;
	}

	.actionbar button:hover:not(:disabled) {
		filter: brightness(1.08);
		box-shadow: 0 0 0 1px rgba(255, 255, 255, 0.06);
	}

	.actionbar button:active:not(:disabled) {
		transform: scale(0.97);
	}

	.actionbar button:disabled {
		opacity: 0.5;
	}

	.swatch {
		display: inline-block;
		width: 0.9rem;
		height: 0.9rem;
		border-radius: 0.2rem;
		border: 1px solid #000;
		vertical-align: middle;
		box-shadow: 0 0 0 1px rgba(255, 255, 255, 0.14);
	}

	@media (prefers-reduced-motion: reduce) {
		.actionbar button {
			transition: none;
		}

		.actionbar button:active:not(:disabled) {
			transform: none;
		}
	}
</style>