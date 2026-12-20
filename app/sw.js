// Service worker: bewaart de app-bestanden op de telefoon, zodat de app direct (en zonder internet) opent.
// De agenda (data/*.json) komt altijd eerst van internet; lukt dat niet, dan de laatst bewaarde versie
// met de kopregel x-gv-offline: 1, zodat de app 'offline' kan melden.
// Verhoog VERSION (en APP_VERSION in js/app.js) bij elke wijziging van de app-bestanden.
const VERSION = '1.1.1';
const CACHE = `gv-${VERSION}`;
const DATA_CACHE = 'gv-data';
const ASSETS = [
  './',
  './index.html',
  './manifest.webmanifest',
  './css/app.css',
  './js/app.js',
  './fonts/saira-latin.woff2',
  './fonts/gantari-latin.woff2',
  './icons/icon-192.png',
  './icons/icon-512.png',
  './icons/apple-touch-icon.png',
];

self.addEventListener('install', (event) => {
  event.waitUntil(
    caches
      .open(CACHE)
      .then((cache) => cache.addAll(ASSETS.map((url) => new Request(url, { cache: 'reload' }))))
      .then(() => self.skipWaiting())
  );
});

self.addEventListener('activate', (event) => {
  event.waitUntil(
    caches
      .keys()
      .then((keys) => Promise.all(keys.filter((k) => k.startsWith('gv-') && k !== CACHE && k !== DATA_CACHE).map((k) => caches.delete(k))))
      .then(() => self.clients.claim())
  );
});

async function dataNetworkFirst(event) {
  const req = event.request;
  const url = new URL(req.url);
  const key = url.origin + url.pathname; // zonder ?t=... zodat er maar een kopie bewaard wordt
  const cache = await caches.open(DATA_CACHE);
  try {
    const res = await fetch(req, { cache: 'no-store' });
    if (res.ok) event.waitUntil(cache.put(key, res.clone()));
    return res;
  } catch (err) {
    const hit = await cache.match(key);
    if (!hit) throw err;
    const headers = new Headers(hit.headers);
    headers.set('x-gv-offline', '1');
    return new Response(await hit.blob(), { status: 200, statusText: 'OK', headers });
  }
}

self.addEventListener('fetch', (event) => {
  const req = event.request;
  if (req.method !== 'GET') return;
  const url = new URL(req.url);
  if (url.origin !== self.location.origin) return; // afbeeldingen en ticketsites gaan altijd via internet
  if (url.pathname.includes('/data/')) {
    event.respondWith(dataNetworkFirst(event));
    return;
  }
  event.respondWith(
    caches.match(req, { ignoreSearch: true }).then(
      (hit) =>
        hit ||
        fetch(req).catch(() => (req.mode === 'navigate' ? caches.match('./index.html') : Response.error()))
    )
  );
});
