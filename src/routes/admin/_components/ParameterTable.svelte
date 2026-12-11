<script lang="ts">
	import { onMount } from 'svelte';
	// Bank parameter registry table — extracted from the admin page (ticket 015).
	// Owns its data + save flow; every save still goes through the audited
	// /api/admin/parameters RPC route.
	import {
		formatParameterValue,
		parameterEditable,
		parseIntegerParam,
		type AdminRpcResult,
		type BankParameter
	} from '#lib/admin';

	let parameters = $state<BankParameter[]>([]);
	let loaded = $state(false);
	let loadError = $state<string | null>(null);
	let paramDraft = $state<Record<string, string>>({});
	let paramBusy = $state<string | null>(null);
	let paramFeedback = $state<Record<string, { ok: boolean; text: string } | null>>({});

	async function loadParameters() {
		// Outage must never render as "no rows yet" (ticket 022).
		loadError = null;
		try {
			const res = await fetch('/api/admin/parameters');
			if (!res.ok) throw new Error(`request failed (${res.status})`);
			const body = (await res.json()) as { parameters?: BankParameter[] };
			parameters = body.parameters ?? [];
			loaded = true;
		} catch {
			loadError = 'could not load the parameter registry';
		}
	}

	async function saveParameter(key: string) {
		const value = parseIntegerParam(paramDraft[key] ?? '');
		paramFeedback[key] = null;
		if (value === null) {
			paramFeedback[key] = { ok: false, text: 'integer values only (admin RPC is integer-only)' };
			return;
		}
		paramBusy = key;
		try {
			const res = await fetch('/api/admin/parameters', {
				method: 'POST',
				headers: { 'content-type': 'application/json' },
				body: JSON.stringify({ key, value })
			});
			const result = (await res.json()) as AdminRpcResult;
			if (result.success) {
				paramFeedback[key] = { ok: true, text: 'saved — audited' };
				await loadParameters();
			} else {
				paramFeedback[key] = { ok: false, text: result.message ?? 'save failed' };
			}
		} catch {
			paramFeedback[key] = { ok: false, text: 'network error' };
		} finally {
			paramBusy = null;
		}
	}

	// Mounts when its tab opens — same lazy-load timing as before extraction
	// (and SSR-safe: relative-URL fetches must not run eagerly during SSR).
	onMount(() => {
		void loadParameters();
	});
</script>

<h2>Bank parameters</h2>
<p class="muted">Rendered from the registry — a new parameter row appears here with no code change. Only integer parameters are editable (the audited RPC rejects floats).</p>
{#if loadError}
	<p class="load-error" role="alert">{loadError} <button type="button" onclick={() => void loadParameters()}>retry</button></p>
{:else if !loaded}
	<p class="muted">loading…</p>
{:else}
	<ul class="param-list">
		{#each parameters as p (p.key)}
			<li class="param">
				<div class="param-head">
					<code>{p.key}</code>
					<span class="badge">{p.value_type}</span>
				</div>
				<p class="muted">{p.description}</p>
				{#if parameterEditable(p)}
					<form
						class="param-edit"
						onsubmit={(e) => {
							e.preventDefault();
							void saveParameter(p.key);
						}}
					>
						<input
							type="text"
							inputmode="numeric"
							value={paramDraft[p.key] ?? formatParameterValue(p)}
							oninput={(e) => (paramDraft[p.key] = e.currentTarget.value)}
						/>
						<button type="submit" disabled={paramBusy === p.key}>
							{paramBusy === p.key ? 'saving…' : 'set'}
						</button>
					</form>
				{:else}
					<p class="param-value"><code>{formatParameterValue(p)}</code></p>
				{/if}
				{#if paramFeedback[p.key]}
					<p class="feedback {paramFeedback[p.key]!.ok ? 'ok' : 'err'}" role="status">
						{paramFeedback[p.key]!.text}
					</p>
				{/if}
			</li>
		{/each}
	</ul>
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

	.load-error {
		margin: 0 0 0.5rem;
		color: #ffb3b3;
		font-size: 0.875rem;
	}

	.load-error button {
		font: inherit;
		font-weight: 600;
		padding: 0.3rem 0.7rem;
		min-height: 2rem;
		border-radius: 0.375rem;
		border: none;
		cursor: pointer;
		background: #ffd23f;
		color: #222;
	}

	code {
		font-family: ui-monospace, monospace;
		font-size: 0.875rem;
	}

	.badge {
		font-size: 0.6875rem;
		text-transform: uppercase;
		letter-spacing: 0.06em;
		padding: 0.15rem 0.45rem;
		border-radius: 999px;
		background: rgba(255, 255, 255, 0.12);
		white-space: nowrap;
	}

	.param-list {
		list-style: none;
		padding: 0;
		margin: 0;
		display: flex;
		flex-direction: column;
		gap: 0.5rem;
	}

	.param {
		background: rgba(0, 0, 0, 0.2);
		border-radius: 0.375rem;
		padding: 0.5rem 0.75rem;
	}

	.param-head {
		display: flex;
		justify-content: space-between;
		align-items: baseline;
		gap: 0.5rem;
	}

	.param-edit {
		display: flex;
		gap: 0.5rem;
		margin-top: 0.375rem;
	}

	.param-edit input {
		font: inherit;
		padding: 0.5rem 0.6rem;
		border-radius: 0.375rem;
		border: none;
		background: rgba(255, 255, 255, 0.9);
		color: #222;
		min-height: 2.5rem;
		min-width: 0;
		flex: 1;
	}

	.param-edit button {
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

	.param-value {
		margin: 0.25rem 0 0;
		font-weight: 600;
	}

	.feedback {
		margin: 0.5rem 0 0;
		font-size: 0.875rem;
		list-style: none;
		padding: 0;
	}

	.feedback.ok {
		color: #b7f0b1;
	}

	.feedback.err {
		color: #ffb3b3;
	}
</style>