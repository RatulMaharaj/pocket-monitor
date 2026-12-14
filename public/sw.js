// Keeps a copy of the app so the installed version opens without a connection.
// Pages are fetched fresh when online; built files, which have unique names,
// are served from the copy. Calls to the local helper are never stored.
const CACHE = 'pocket-monitor-v1';
const HELPER = /^\/(luts|lut|gimbal|record)(\/|$)/;

self.addEventListener('install', () => self.skipWaiting());
self.addEventListener('activate', (e) => e.waitUntil(
  caches.keys().then((keys) => Promise.all(keys.filter((k) => k !== CACHE).map((k) => caches.delete(k))))
    .then(() => self.clients.claim())));

self.addEventListener('fetch', (e) => {
  const url = new URL(e.request.url);
  if (e.request.method !== 'GET' || url.origin !== location.origin || HELPER.test(url.pathname)) return;
  const keep = (res) => {
    if (res.ok) { const copy = res.clone(); caches.open(CACHE).then((c) => c.put(e.request, copy)); }
    return res;
  };
  if (e.request.mode === 'navigate') {
    e.respondWith(fetch(e.request).then(keep).catch(() => caches.match(e.request).then((r) => r || caches.match('/'))));
  } else {
    e.respondWith(caches.match(e.request).then((hit) => hit || fetch(e.request).then(keep)));
  }
});
