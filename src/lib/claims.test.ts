import { describe, expect, it } from 'vitest';
import {
	activeAuction,
	activePending,
	describeClaimError,
	formatCountdown,
	minNextBid,
	ownerLabel,
	type ClaimsState
} from './claims';

describe('claims helpers', () => {
	it('minNextBid starts at the reserve when there is no bid yet', () => {
		expect(minNextBid(100, 0)).toBe(100);
	});

	it('minNextBid lifts to the reserve when the high bid is below it (ticket 022)', () => {
		// place_bid requires >= reserve AND > current_high_bid: a high bid of
		// 40 against a 100 reserve means the next valid bid is 100, not 41.
		expect(minNextBid(100, 40)).toBe(100);
		expect(minNextBid(100, 99)).toBe(100);
		expect(minNextBid(0, 0)).toBe(1);
	});

	it('minNextBid outbids the current high bid by one token', () => {
		expect(minNextBid(100, 149)).toBe(150);
		expect(minNextBid(100, 500)).toBe(501);
	});

	it('minNextBid rejects non-integers and negatives (integer economy)', () => {
		expect(() => minNextBid(100.5, 0)).toThrow(/integer/);
		expect(() => minNextBid(100, -1)).toThrow(/negative/);
	});

	it('formatCountdown returns null for missing/past/invalid instants', () => {
		const now = Date.parse('2026-12-09T12:00:00Z');
		expect(formatCountdown(now, null)).toBeNull();
		expect(formatCountdown(now, undefined)).toBeNull();
		expect(formatCountdown(now, 'not a date')).toBeNull();
		expect(formatCountdown(now, '2026-12-09T11:59:59Z')).toBeNull();
		expect(formatCountdown(now, '2026-12-09T12:00:00Z')).toBeNull(); // exactly now
	});

	it('formatCountdown picks the two largest units', () => {
		const now = Date.parse('2026-12-09T12:00:00Z');
		expect(formatCountdown(now, '2026-12-09T12:00:30Z')).toBe('<1m');
		expect(formatCountdown(now, '2026-12-09T12:05:00Z')).toBe('5m');
		expect(formatCountdown(now, '2026-12-09T13:07:00Z')).toBe('1h 7m');
		expect(formatCountdown(now, '2026-12-09T14:09:00Z')).toBe('2h 9m');
		expect(formatCountdown(now, '2026-12-10T14:09:00Z')).toBe('1d 2h'); // >=1d -> d/h
		expect(formatCountdown(now, '2026-12-11T14:05:00Z')).toBe('2d 2h');
		expect(formatCountdown(now, '2026-12-13T12:00:00Z')).toBe('4d 0h');
	});

	it('describeClaimError covers the RPC error codes', () => {
		expect(describeClaimError('already_owned')).toMatch(/owner/i);
		expect(describeClaimError('auction_in_progress')).toMatch(/auction/i);
		expect(describeClaimError('below_reserve')).toMatch(/reserve/i);
		expect(describeClaimError('insufficient_funds')).toMatch(/tokens/i);
		expect(describeClaimError(undefined)).toMatch(/try again/i);
		expect(describeClaimError('some_future_code')).toMatch(/try again/i);
	});
});

describe('claims state selectors (ticket 015 extraction)', () => {
	const auction = {
		auction_id: 'a1',
		reserve: 100,
		current_high_bid: 0,
		current_high_bidder: null,
		current_high_bidder_name: null,
		bid_count: 0,
		ends_at: '2026-12-10T12:00:00Z',
		extend_minutes: 5,
		resolved_at: null,
		winner_profile_id: null
	};
	const pending = {
		claim_id: 'c1',
		claimer_profile_id: 'p1',
		claimer_name: 'Ada',
		window_end: '2026-12-10T12:00:00Z'
	};

	it('activeAuction only surfaces unresolved auctions in the auction state', () => {
		const base: ClaimsState = { success: true, claim_state: 'auction', auction };
		expect(activeAuction(base)).toBe(auction);
		expect(activeAuction({ ...base, auction: { ...auction, resolved_at: 'x' } })).toBeNull();
		expect(activeAuction({ ...base, claim_state: 'pending' })).toBeNull();
		expect(activeAuction(null)).toBeNull();
		expect(activeAuction(undefined)).toBeNull();
		expect(activeAuction({ success: true, claim_state: 'auction' })).toBeNull();
	});

	it('activePending only surfaces pending claims in the pending state', () => {
		const base: ClaimsState = { success: true, claim_state: 'pending', pending_claim: pending };
		expect(activePending(base)).toBe(pending);
		expect(activePending({ ...base, claim_state: 'auction' })).toBeNull();
		expect(activePending({ ...base, pending_claim: null })).toBeNull();
		expect(activePending(null)).toBeNull();
	});

	it('ownerLabel names the recorded owner, otherwise "another player"', () => {
		const claims: ClaimsState = {
			success: true,
			owner_profile_id: 'owner-1',
			owner_name: 'Ada'
		};
		expect(ownerLabel('owner-1', claims)).toBe('Ada');
		expect(ownerLabel('other', claims)).toBe('another player');
		expect(ownerLabel('owner-1', { ...claims, owner_name: null })).toBe('another player');
		expect(ownerLabel(null, claims)).toBe('another player');
		expect(ownerLabel(undefined, null)).toBe('another player');
	});
});