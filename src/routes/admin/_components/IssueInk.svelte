<script lang="ts">
	import { onMount } from 'svelte';
	// Bank panel ink issuance (tickets 021, 023): issue any amount of ink to
	// any player in an ARBITRARY colour — free hex input + live preview swatch
	// + palette quick-picks — optionally naming the colour for everyone (the
	// global colour_names registry: jar labels / tooltips, ticket 023).
	// POST -> /api/admin/issue-ink -> admin_issue_ink.
	import { parseIssueColor } from '#lib/district-econ';
	import { PALETTE } from '#lib/canvas';
	import type { ProfileInfo } from '#lib/canvas';
	import type { AdminRpcResult } from '#lib/admin';

	// Registry row as served by GET /api/colour-names (ticket 023).
	interface ColourNameRow {
		color_hex: string;
		name: string;
		updated_at: string;
	}

	let profiles = $state<ProfileInfo[]>([]);
	let loaded = $state(false);
	let profileId = $state('');
	let amount = $state('');
	let color = $state('#ff2d2d');
	let colorName = $state('');
	let registry = $state<ColourNameRow[]>([]);
	let note = $state('');
	let busy = $state(false);
	let feedback = $state<{ ok: boolean; text: string } | null>(null);

	const normalized = $derived(parseIssueColor(color));
	const previewColor = $derived(normalized !== null ? `#${normalized}` : 'transparent');
	// Current registry name for the picked colour (ticket 023), if any.
	const currentName = $derived(
		normalized !== null ? (registry.find((r) => r.color_hex === normalized)?.name ?? null) : null
	);

	async function load() {
		const [profilesRes, namesRes] = await Promise.all([
			fetch('/api/admin/profiles'),
			fetch('/api/colour-names')
		]);
		const rows = (await profilesRes.json()) as ProfileInfo[];
		profiles = Array.isArray(rows) ? rows : [];
		const names = (await namesRes.json()) as ColourNameRow[];
		registry = Array.isArray(names) ? names : [];
		loaded = true;
	}

	async function issue() {
		feedback = null;
		if (!profileId) {
			feedback = { ok: false, text: 'pick a player' };
			return;
		}
		const n = Number(amount.trim());
		if (!Number.isSafeInteger(n) || n <= 0) {
			feedback = { ok: false, text: 'amount must be a positive integer' };
			return;
		}
		if (normalized === null) {
			feedback = { ok: false, text: 'colour must be 6 hex characters' };
			return;
		}
		busy = true;
		try {
			const res = await fetch('/api/admin/issue-ink', {
				method: 'POST',
				headers: { 'content-type': 'application/json' },
				body: JSON.stringify({
					profile_id: profileId,
					amount: n,
					color_hex: normalized,
					color_name: colorName.trim() === '' ? null : colorName.trim(),
					note: note.trim() === '' ? null : note.trim()
				})
			});
			const result = (await res.json()) as AdminRpcResult & { ink_issued?: number };
			if (result.success) {
				feedback = { ok: true, text: `issued ${result.ink_issued ?? n} ink — audited` };
				amount = '';
				colorName = '';
				note = '';
			} else {
				feedback = { ok: false, text: result.message ?? 'issuance failed' };
			}
		} catch {
			feedback = { ok: false, text: 'network error' };
		} finally {
			busy = false;
		}
	}

	onMount(() => {
		void load();
	});
</script>

<h2>Issue ink</h2>
<p class="muted">
	Any colour — free hex, not just the palette. Black/white are allowed here (they stay
	off-limits to players). Every issuance is audited.
</p>

<form onsubmit={(e) => { e.preventDefault(); void issue(); }}>
	<label class="field">
		<span>Player</span>
		{#if !loaded}
			<span class="muted">loading…</span>
		{:else}
			<select bind:value={profileId}>
				<option value="">pick a player…</option>
				{#each profiles as p (p.id)}
					<option value={p.id}>{p.display_name}</option>
				{/each}
			</select>
		{/if}
	</label>

	<label class="field">
		<span>Amount (ink)</span>
		<input type="text" inputmode="numeric" bind:value={amount} placeholder="e.g. 500" />
	</label>

	<div class="field">
		<span>Colour</span>
		<div class="color-row">
			<input
				type="text"
				bind:value={color}
				placeholder="#ff2d2d"
				aria-label="ink colour, 6 hex characters"
				class:invalid={color.trim() !== '' && normalized === null}
			/>
			<input type="color" bind:value={color} aria-label="ink colour picker" class="picker" />
			<span class="swatch" style:background-color={previewColor} aria-hidden="true"></span>
			<code>{normalized ?? '—'}</code>
		</div>
		<div class="palette" role="group" aria-label="palette quick-picks">
			{#each PALETTE as hex (hex)}
				<button
					type="button"
					class="chip"
					style:background-color="#{hex}"
					onclick={() => (color = `#${hex}`)}
					aria-label="use colour {hex}"
				></button>
			{/each}
		</div>
	</div>

	<label class="field">
		<span>Colour name (optional)</span>
		<input
			type="text"
			bind:value={colorName}
			maxlength="64"
			placeholder="Sunset Yellow"
			aria-label="colour name shown to everyone, 1-64 characters"
		/>
		{#if currentName !== null}
			<span class="muted">current name for #{normalized}: {currentName}</span>
		{/if}
	</label>

	<label class="field">
		<span>Note (optional)</span>
		<input type="text" bind:value={note} maxlength="120" placeholder="why this issuance" />
	</label>

	<button type="submit" disabled={busy}>
		{busy ? 'issuing…' : 'issue ink'}
	</button>
</form>

{#if feedback}
	<p class="feedback {feedback.ok ? 'ok' : 'err'}" role="status">{feedback.text}</p>
{/if}

<style>
	h2 {
		font-size: 1rem;
		text-transform: uppercase;
		letter-spacing: 0.08em;
		opacity: 0.7;
		margin: 0 0 0.5rem;
	}

	.muted {
		opacity: 0.65;
		font-size: 0.875rem;
	}

	form {
		display: flex;
		flex-direction: column;
		gap: 0.5rem;
	}

	.field {
		display: flex;
		flex-direction: column;
		gap: 0.125rem;
		font-size: 0.8125rem;
	}

	.field input,
	.field select {
		font: inherit;
		padding: 0.5rem 0.6rem;
		border-radius: 0.375rem;
		border: none;
		background: rgba(255, 255, 255, 0.9);
		color: #222;
		min-height: 2.5rem;
		min-width: 0;
	}

	.color-row {
		display: flex;
		align-items: center;
		gap: 0.5rem;
		flex-wrap: wrap;
	}

	.color-row input[type='text'] {
		flex: 1;
	}

	.color-row input.invalid {
		outline: 2px solid #ffb3b3;
	}

	.picker {
		inline-size: 2.5rem;
		block-size: 2.5rem;
		padding: 0.125rem;
		border: none;
		border-radius: 0.375rem;
		background: rgba(255, 255, 255, 0.9);
		cursor: pointer;
	}

	.swatch {
		inline-size: 2.5rem;
		block-size: 2.5rem;
		border-radius: 0.375rem;
		border: 1px solid #000;
	}

	code {
		font-family: ui-monospace, monospace;
		font-size: 0.875rem;
	}

	.palette {
		display: flex;
		flex-wrap: wrap;
		gap: 0.375rem;
		margin-top: 0.25rem;
	}

	.chip {
		inline-size: 1.75rem;
		block-size: 1.75rem;
		border-radius: 0.25rem;
		border: 1px solid rgba(0, 0, 0, 0.5);
		cursor: pointer;
	}

	button[type='submit'] {
		font: inherit;
		font-weight: 600;
		padding: 0.5rem 0.9rem;
		min-height: 2.5rem;
		border-radius: 0.375rem;
		border: none;
		cursor: pointer;
		background: #ffd23f;
		color: #222;
	}

	button:disabled {
		opacity: 0.5;
		cursor: default;
	}

	.feedback {
		margin: 0.5rem 0 0;
		font-size: 0.875rem;
	}

	.feedback.ok {
		color: #b7f0b1;
	}

	.feedback.err {
		color: #ffb3b3;
	}
</style>