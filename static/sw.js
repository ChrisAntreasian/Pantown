// Service worker placeholder (ticket 001).
// No caching strategy yet — real offline/tile-caching work lands with later tickets.
self.addEventListener('install', () => self.skipWaiting());

self.addEventListener('activate', (event) => event.waitUntil(self.clients.claim()));