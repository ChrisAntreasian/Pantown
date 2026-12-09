import { defineConfig } from 'vitest/config';

// Separate from vite.config.ts so unit tests don't load the SvelteKit plugin.
export default defineConfig({
	test: {
		include: ['src/**/*.test.ts']
	}
});