/* PraiaPedido — Service Worker v11 (Cache local seguro p/ 4G fraco de praia) */
var CACHE_NAME = "praiapedido-shell-v11";
var SHELL_FILES = [
  "./",
  "./index.html",
  "./app.html",
  "./manifest.json",
  "./assets/logo.png",
  "./assets/icon-192.png",
  "./assets/favicon.png",
  "./js/qrcode.js",
  "./js/supabase.min.js",
  "./js/supabase-client.js"
];

self.addEventListener("install", function (ev) {
  ev.waitUntil(
    caches.open(CACHE_NAME).then(function (cache) {
      return cache.addAll(SHELL_FILES).catch(function () {});
    })
  );
  self.skipWaiting();
});

self.addEventListener("activate", function (ev) {
  ev.waitUntil(
    caches.keys().then(function (keys) {
      return Promise.all(
        keys.filter(function (k) { return k !== CACHE_NAME; }).map(function (k) { return caches.delete(k); })
      );
    })
  );
  self.clients.claim();
});

self.addEventListener("fetch", function (ev) {
  var req = ev.request;
  if (req.method !== "GET") return;

  // Nunca intercepta requisições externas (Supabase API, Realtime, etc.)
  var url;
  try {
    url = new URL(req.url);
  } catch (e) {
    return;
  }
  if (url.origin !== self.location.origin) return;

  ev.respondWith(
    fetch(req).then(function (res) {
      if (res && res.status === 200 && res.type === "basic") {
        var clone = res.clone();
        caches.open(CACHE_NAME).then(function (cache) { cache.put(req, clone); });
      }
      return res;
    }).catch(function () {
      return caches.match(req).then(function (cached) {
        if (cached) return cached;
        if (req.mode === "navigate") {
          var isApp = url.pathname.indexOf("app") !== -1 || url.search.indexOf("qr=") !== -1 || url.search.indexOf("convite=") !== -1 || url.search.indexOf("apresentacao=") !== -1;
          return caches.match(isApp ? "./app.html" : "./index.html");
        }
        return Response.error();
      });
    })
  );
});
