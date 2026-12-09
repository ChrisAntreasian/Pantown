import { fileURLToPath } from 'node:url';
import { defineConfig } from 'vitest/config';

// Separate from vite.config.ts so unit tests don't load the SvelteKit plugin.
export default defineConfig({
	resolve: {
		alias: {
			// Kit 3 server env module — stubbed for unit tests (see test/env-stubs.ts).
			'$app/env/private': fileURLToPath(new URL('./test/env-stubs.ts', import.meta.url))
		}
	},
	test: {
		include: ['src/**/*.test.ts']
	}
});
