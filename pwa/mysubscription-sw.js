/* Service worker for the members' app (/mysubscription).
   Always loads the page fresh from the network; keeps one copy only so the app
   still opens (login screen) when there is no internet. Statement data is never cached. */
const CACHE = "mysub-v1", PAGE = "/mysubscription";
self.addEventListener("install", e => {
  e.waitUntil(caches.open(CACHE).then(c => c.add(PAGE)).catch(() => {}));
  self.skipWaiting();
});
self.addEventListener("activate", e => {
  e.waitUntil(caches.keys().then(ks => Promise.all(ks.filter(k => k !== CACHE).map(k => caches.delete(k)))).then(() => self.clients.claim()));
});
self.addEventListener("fetch", e => {
  if (e.request.mode !== "navigate") return;
  e.respondWith(
    fetch(e.request).then(r => {
      if (r.ok) { const copy = r.clone(); caches.open(CACHE).then(c => c.put(PAGE, copy)); }
      return r;
    }).catch(() => caches.match(PAGE))
  );
});
