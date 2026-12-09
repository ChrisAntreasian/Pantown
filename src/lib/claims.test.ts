import { describe, expect, it } from 'vitest';
import { describeClaimError, formatCountdown, minNextBid } from './claims';

describe('claims helpers (ticket 007)', () => {
	it('minNextBid starts at the reserve when there is no bid yet', () => {
		expect(minNextBid(100, 0)).toBe(100);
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