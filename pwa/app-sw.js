/* Service worker for the main web app (/).
   Always loads fresh from network; caches '/' shell only for offline start and installability. */
const CACHE = "rcsh-app-v1", PAGE = "/";
self.addEventListener("install", e => {
  e.waitUntil(caches.open(CACHE).then(c => c.add(PAGE)).catch(() => {}));
  self.skipWaiting();
});
self.addEventListener("activate", e => {
  e.waitUntil(caches.keys().then(ks => Promise.all(ks.filter(k => k.startsWith("rcsh-app-") && k !== CACHE).map(k => caches.delete(k)))).then(() => self.clients.claim()));
});
self.addEventListener("fetch", e => {
  if (e.request.mode !== "navigate") return;
  const u = new URL(e.request.url);
  if (u.pathname !== "/") return;
  e.respondWith(
    fetch(e.request).then(r => {
      if (r.ok) { const copy = r.clone(); caches.open(CACHE).then(c => c.put(PAGE, copy)); }
      return r;
    }).catch(() => caches.match(PAGE))
  );
});
