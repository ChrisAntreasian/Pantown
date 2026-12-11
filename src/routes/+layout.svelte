<script lang="ts">
	import { onMount } from 'svelte';
	import favicon from '#lib/assets/favicon.svg';
	import '../app.css';
	import type { LayoutProps } from './$types';

	let { children }: LayoutProps = $props();

	// Register the service worker in production builds only.
	onMount(() => {
		if (import.meta.env.PROD && 'serviceWorker' in navigator) {
			navigator.serviceWorker.register('/sw.js').catch(() => {
				// placeholder SW — failure is non-fatal
			});
		}
	});
</script>

<svelte:head>
	<link rel="icon" href={favicon} />
	<!-- iOS home-screen icon (CR PR #10 round-2 R10) — SVG isn't supported. -->
	<link rel="apple-touch-icon" href="/icon-192.png" />
	<link rel="manifest" href="/manifest.webmanifest" />
	<meta name="theme-color" content="#808080" />
</svelte:head>

{@render children()}
