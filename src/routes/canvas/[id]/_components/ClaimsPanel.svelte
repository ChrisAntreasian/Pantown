<script lang="ts">
	// Ownership / claim / auction panel — extracted from the canvas page
	// (ticket 015). Owns the bid box + claim/contest actions; the page owns
	// refresh and passes it as onChanged so the tile state stays authoritative.
	import {
		activeAuction,
		activePending,
		describeClaimError,
		formatCountdown,
		minNextBid,
		type BidRpcResult,
		type ClaimRpcResult,
		type ClaimsState
	} from '#lib/claims';

	let {
		claims,
		actorId,
		districtId,
		districtName,
		nowMs,
		onChanged,
		onBanner
	}: {
		claims: ClaimsState | null;
		actorId: string | null;
		districtId: string;
		districtName: string;
		nowMs: number;
		onChanged: () => Promise<void>;
		/** The page owns the banner (shared with paint/reclaim feedback); relay up. */
		onBanner: (kind: 'error' | 'ok', text: string) => void;
	} = $props();

	let bidAmount = $state('');
	let claimBusy = $state(false);

	let districtOwnerName = $derived(claims?.owner_name ?? null);
	let liveAuction = $derived(activeAuction(claims));
	let livePending = $derived(activePending(claims));
	let livePendingIsMine = $derived(
		Boolean(livePending && actorId && livePending.claimer_profile_id === actorId)
	);
	let auctionCountdown = $derived(formatCountdown(nowMs, liveAuction?.ends_at));
	let windowCountdown = $derived(formatCountdown(nowMs, livePending?.window_end));
	let minBid = $derived(liveAuction ? minNextBid(liveAuction.reserve, liveAuction.current_high_bid) : 0);

	/** Claim the district (or contest a pending claim -> auction). */
	async function claimDistrict() {
		if (!actorId || claimBusy) return;
		claimBusy = true;
		try {
			const res = await fetch(`/api/districts/${districtId}/claims`, {
				method: 'POST',
				headers: { 'content-type': 'application/json' },
				body: '{}'
			});
			const result = (await res.json()) as ClaimRpcResult;
			if (result.success) {
				if (result.outcome === 'auction_started') {
					showBanner('ok', `Auction started — reserve ${result.reserve} tokens, timer extended per bid.`);
				} else if (result.outcome === 'claimed') {
					showBanner('ok', 'Window expired — the district is yours!');
				} else {
					showBanner('ok', `Claim pending for ${result.window_hours}h — first come, first served.`);
				}
				bidAmount = '';
				await onChanged();
			} else {
				showBanner('error', describeClaimError(result.error));
				await onChanged();
			}
		} catch {
			showBanner('error', 'Network error — claim not committed. Try again.');
		} finally {
			claimBusy = false;
		}
	}

	/** Bid on the live auction — escrowed tokens, anti-snipe extension. */
	async function bid() {
		if (!actorId || !liveAuction || claimBusy) return;
		const amount = Number.parseInt(bidAmount, 10);
		if (!Number.isInteger(amount) || amount <= 0) {
			showBanner('error', 'Bid must be a positive whole number of tokens.');
			return;
		}
		claimBusy = true;
		try {
			const res = await fetch(`/api/auctions/${liveAuction.auction_id}/bids`, {
				method: 'POST',
				headers: { 'content-type': 'application/json' },
				body: JSON.stringify({ amount })
			});
			const result = (await res.json()) as BidRpcResult;
			if (result.success) {
				const notes = [`Bid escrowed: ${result.amount} tokens.`];
				if (result.extended) notes.push(`Timer extended +${result.extend_minutes}m.`);
				if ((result.refunded_prev_bid ?? 0) > 0) {
					notes.push(`Outbid refund: +${result.refunded_prev_bid} tokens.`);
				}
				showBanner('ok', notes.join(' '));
				bidAmount = '';
				await onChanged();
			} else {
				showBanner('error', describeClaimError(result.error));
				await onChanged();
			}
		} catch {
			showBanner('error', 'Network error — bid not committed. Try again.');
		} finally {
			claimBusy = false;
		}
	}

	// The page owns the banner (shared with paint/reclaim feedback); relay up.
	function showBanner(kind: 'error' | 'ok', text: string) {
		onBanner(kind, text);
	}
</script>

{#if claims?.owner_profile_id}
	<p class="banner owner-badge" role="status">
		🏷 owned by <strong>{districtOwnerName ?? 'a player'}</strong>
		{#if claims.owner_profile_id === actorId} — that’s you{/if}
	</p>
{:else if liveAuction}
	<section class="claimsbar auction" aria-label="district auction">
		<h2>🔨 Auction — {districtName}</h2>
		<p class="claim-line">
			reserve <strong>{liveAuction.reserve}</strong> tokens ·
			high bid <strong>{liveAuction.current_high_bid}</strong>
			({liveAuction.current_high_bidder_name ?? 'none yet'}) ·
			{liveAuction.bid_count} {liveAuction.bid_count === 1 ? 'bid' : 'bids'}
		</p>
		{#if auctionCountdown}
			<p class="countdown" role="timer">⏳ ends in <strong>{auctionCountdown}</strong> — any bid inside the last {liveAuction.extend_minutes}m pushes the timer out</p>
		{:else}
			<p class="countdown">deadline passed — the bank is resolving this auction</p>
		{/if}
		{#if actorId && auctionCountdown}
			<div class="bidbox">
				<label>
					<span class="muted">your bid (tokens, min {minBid})</span>
					<input
						type="text"
						inputmode="numeric"
						pattern="[0-9]*"
						placeholder={String(minBid)}
						value={bidAmount}
						oninput={(e) => (bidAmount = e.currentTarget.value)}
						disabled={claimBusy}
					/>
				</label>
				<button disabled={claimBusy} onclick={bid}>
					{claimBusy ? 'escrowing…' : `Bid ≥ ${minBid}`}
				</button>
			</div>
		{:else if !actorId}
			<p class="muted">sign in from the city page to bid</p>
		{/if}
	</section>
{:else if livePending}
	<section class="claimsbar" aria-label="pending claim">
		<h2>📋 Claim pending</h2>
		<p class="claim-line">
			{livePending.claimer_name ?? 'A player'} claimed this district —
			{#if windowCountdown}
				window closes in <strong>{windowCountdown}</strong>
			{:else}
				window is closing…
			{/if}
		</p>
		{#if actorId && !livePendingIsMine}
			<p class="muted">A second claim now starts a token auction.</p>
			<button disabled={claimBusy} onclick={claimDistrict}>
				{claimBusy ? 'contesting…' : 'Contest → start auction'}
			</button>
		{:else if livePendingIsMine}
			<p class="muted">that’s you — no rivals, you take it when the window expires.</p>
		{/if}
	</section>
{:else if claims?.claim_state === 'failed'}
	<p class="banner auction-failed" role="status">
		The last auction drew no bids — this district is up for grabs again.
		{#if actorId}
			<button disabled={claimBusy} onclick={claimDistrict}>
				{claimBusy ? 'claiming…' : 'Claim this district'}
			</button>
		{/if}
	</p>
{:else if claims}
	<p class="banner claim-cta" role="status">
		Unclaimed district — no owner, no rent.
		{#if actorId}
			<button disabled={claimBusy} onclick={claimDistrict}>
				{claimBusy ? 'claiming…' : 'Claim this district'}
			</button>
		{:else}
			<span class="muted">sign in from the city page to claim it</span>
		{/if}
	</p>
{/if}

<style>
	.banner {
		width: 100%;
		max-width: 32rem;
		margin: 0;
		padding: 0.6rem 0.75rem;
		border-radius: 0.5rem;
		font-size: 0.9rem;
	}

	.banner button {
		margin-left: 0.5rem;
		background: #3a3a3a;
		color: #eee;
		border: 1px solid #666;
		border-radius: 0.5rem;
		padding: 0.6rem 0.9rem;
		font-size: 0.95rem;
		min-height: 2.5rem; /* mobile touch target */
		cursor: pointer;
	}

	.banner button:disabled {
		opacity: 0.5;
	}

	.banner.owner-badge {
		background: #1e2a1e;
		border: 1px solid #4a7;
	}

	.banner.auction-failed,
	.banner.claim-cta {
		display: flex;
		flex-wrap: wrap;
		align-items: center;
		gap: 0.5rem;
	}

	.banner.claim-cta {
		background: #2a2417;
		border: 1px solid #a83;
	}

	.claimsbar {
		width: 100%;
		max-width: 32rem;
		background: #1e1e1e;
		border: 1px solid #555;
		border-radius: 0.5rem;
		padding: 0.6rem 0.75rem;
		font-size: 0.9rem;
	}

	.claimsbar.auction {
		border-color: #ffd23f;
	}

	.claimsbar h2 {
		font-size: 0.8125rem;
		text-transform: uppercase;
		letter-spacing: 0.08em;
		opacity: 0.8;
		margin: 0 0 0.4rem;
	}

	.claimsbar .claim-line {
		margin: 0 0 0.4rem;
	}

	.claimsbar .countdown {
		margin: 0 0 0.5rem;
		color: #ffd23f;
	}

	.claimsbar button {
		background: #3a3a3a;
		color: #eee;
		border: 1px solid #666;
		border-radius: 0.5rem;
		padding: 0.6rem 0.9rem;
		font-size: 0.95rem;
		min-height: 2.5rem; /* mobile touch target */
		cursor: pointer;
	}

	.claimsbar button:disabled {
		opacity: 0.5;
	}

	.bidbox {
		display: flex;
		flex-wrap: wrap;
		align-items: flex-end;
		gap: 0.5rem;
	}

	.bidbox label {
		display: flex;
		flex-direction: column;
		gap: 0.2rem;
		flex: 1;
		min-width: 8rem;
	}

	.bidbox input {
		font: inherit;
		font-variant-numeric: tabular-nums;
		padding: 0.5rem 0.6rem;
		border-radius: 0.375rem;
		border: 1px solid #555;
		background: #141414;
		color: #eee;
		min-height: 2.5rem; /* mobile touch target */
	}
</style>