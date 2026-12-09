import { describe, expect, it } from 'vitest';
import { GAME_NAME, TAGLINE } from './index';

describe('placeholder', () => {
	it('exposes the game name and tagline', () => {
		expect(GAME_NAME).toBe('The Faucet');
		expect(TAGLINE).toBe('city of ink. Coming soon.');
	});
});