<script lang="ts">
	// Reusable tooltip (design doc §7 — one pattern for the whole app).
	// Hover mode: hover/focus shows, click pins. Click mode: only
	// click/keyboard opens (design §7 — hover is too aggressive on a dense
	// canvas). Pinned bubbles stay open until an outside pointerdown or
	// Escape; parents react via `onpinned`.

	/** Open tooltips, outermost last — only the top reacts to Escape. */
	const openTooltipStack: Array<() => void> = [];

	import type { Snippet } from 'svelte';
	import {
		choosePlacement,
		type TooltipPlacement,
		type TooltipSide
	} from '#lib/tooltip';

	let {
		/** Trigger content; falls back to a small "i" dot when omitted. */
		children,
		/** Bubble content (plain markup, snippets, whatever the parent needs). */
		content,
		/** Preferred side; `auto` picks the first side with room (top → bottom → right → left). */
		placement = 'top',
		/** `hover` (default): hover/focus shows, click pins. `click`: only click/keyboard opens. */
		mode = 'hover',
		/** Whether the bubble is currently visible (bindable). */
		open = $bindable(false),
		/** Fires whenever the pinned flag flips — parents use this for highlight reactions. */
		onpinned,
		/** Let clicks land inside the bubble (ticket 018: the pinned pixel tooltip
		 * carries a home-district link). Off by default — bubbles are inert
		 * annotations; only opt in when the content is interactive. */
		interactive = false
	}: {
		children?: Snippet;
		content: Snippet;
		placement?: TooltipPlacement;
		mode?: 'hover' | 'click';
		open?: boolean;
		onpinned?: (pinned: boolean) => void;
		interactive?: boolean;
	} = $props();

	let wrapEl = $state<HTMLSpanElement | null>(null);
	let side = $state<TooltipSide>('top');
	let pinned = $state(false);
	let uid = $state('');

	// Lazy unique id for aria-describedby — generated client-side only (the
	// bubble never exists during SSR), avoiding a hydration mismatch.
	$effect(() => {
		if (!uid) uid = `tooltip-${crypto.randomUUID()}`;
	});

	function setPinned(next: boolean) {
		if (pinned === next) return;
		pinned = next;
		onpinned?.(next);
	}

	function close() {
		open = false;
		setPinned(false);
	}

	function resolvePlacement() {
		if (placement !== 'auto' || !wrapEl) {
			side = placement === 'auto' ? 'top' : placement;
			return;
		}
		const rect = wrapEl.getBoundingClientRect();
		side = choosePlacement('auto', {
			top: rect.top,
			bottom: window.innerHeight - rect.bottom,
			left: rect.left,
			right: window.innerWidth - rect.right
		});
	}

	/** Click / Enter / Space on the trigger: toggles pinning. */
	function togglePinned() {
		resolvePlacement();
		if (pinned || open) {
			close();
		} else {
			open = true;
			setPinned(true);
		}
	}

	// While open, Escape and outside pointerdown dismiss the bubble.
	// Escape is stack-scoped: only the topmost open tooltip reacts, so nested
	// tooltips (or other Escape consumers like a future map mode-exit) don't
	// all fire at once.
	$effect(() => {
		if (!open) return;
		openTooltipStack.push(close);
		function onKeydown(event: KeyboardEvent) {
			if (event.key === 'Escape' && openTooltipStack[openTooltipStack.length - 1] === close) {
				event.stopPropagation();
				close();
			}
		}
		function onPointerDown(event: PointerEvent) {
			const target = event.target;
			if (target instanceof Node && wrapEl?.contains(target)) return;
			close();
		}
		window.addEventListener('keydown', onKeydown);
		window.addEventListener('pointerdown', onPointerDown);
		return () => {
			const i = openTooltipStack.lastIndexOf(close);
			if (i >= 0) openTooltipStack.splice(i, 1);
			window.removeEventListener('keydown', onKeydown);
			window.removeEventListener('pointerdown', onPointerDown);
		};
	});

	function onHoverStart() {
		if (mode !== 'hover' || pinned) return;
		resolvePlacement();
		open = true;
	}

	function onHoverEnd() {
		if (mode !== 'hover' || pinned) return;
		open = false;
	}
</script>

<span class="tooltip-wrap" bind:this={wrapEl}>
	<span
		class="tooltip-trigger"
		role="button"
		tabindex="0"
		aria-describedby={open ? uid : undefined}
		onmouseenter={onHoverStart}
		onmouseleave={onHoverEnd}
		onfocus={onHoverStart}
		onblur={onHoverEnd}
		onclick={togglePinned}
		onkeydown={(event) => {
			if (event.key === 'Enter' || event.key === ' ') {
				event.preventDefault();
				togglePinned();
			}
		}}
	>
		{#if children}
			{@render children()}
		{:else}
			<span class="tooltip-dot" aria-hidden="true">i</span>
		{/if}
	</span>
	{#if open}
		<span
			class="tooltip-bubble tooltip-{side}"
			class:tooltip-interactive={interactive}
			id={uid}
			role="tooltip"
		>
			{@render content()}
		</span>
	{/if}
</span>

<style>
	/* Tooltip-local styles (global tokens from ticket 016 not on main yet —
	   these names are prefixed so they won't collide). Mobile-first: the
	   bubble wraps up to 16rem and never exceeds the viewport. */
	.tooltip-wrap {
		position: relative;
		display: inline-block;
	}

	.tooltip-trigger {
		display: inline-block;
		cursor: pointer;
		outline-offset: 2px;
	}

	.tooltip-dot {
		display: inline-flex;
		align-items: center;
		justify-content: center;
		width: 1.25rem;
		height: 1.25rem;
		border-radius: 50%;
		border: 1px solid currentColor;
		font-size: 0.75rem;
		font-style: italic;
		font-family: Georgia, 'Times New Roman', serif;
		line-height: 1;
	}

	.tooltip-bubble {
		position: absolute;
		z-index: 50;
		max-width: min(16rem, 80vw);
		padding: 0.375rem 0.625rem;
		border-radius: 0.375rem;
		background: #1f1f1f;
		color: #f4e7ce;
		border: 1px solid #3a3a3a;
		box-shadow: 0 2px 8px rgb(0 0 0 / 40%);
		font-size: 0.8125rem;
		line-height: 1.35;
		text-align: start;
		white-space: normal;
		pointer-events: none;
	}

	/* Opt-in (ticket 018): interactive bubbles receive clicks so embedded
	   links/buttons work. The outside-pointerdown guard already treats the
	   whole wrap (bubble included) as "inside", so this stays dismissal-safe. */
	.tooltip-interactive {
		pointer-events: auto;
	}

	.tooltip-top {
		bottom: calc(100% + 8px);
		left: 50%;
		transform: translateX(-50%);
	}

	.tooltip-bottom {
		top: calc(100% + 8px);
		left: 50%;
		transform: translateX(-50%);
	}

	.tooltip-left {
		right: calc(100% + 8px);
		top: 50%;
		transform: translateY(-50%);
	}

	.tooltip-right {
		left: calc(100% + 8px);
		top: 50%;
		transform: translateY(-50%);
	}
</style>
