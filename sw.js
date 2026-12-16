// Service worker: שומר את קבצי האפליקציה ואת ספריית החיבור, כדי שהאפליקציה תיפתח גם בלי קליטה.
// כל טעינה מנסה קודם רשת טרייה. אם הרשת איטית (מעבר בין וויפי לסלולר) או לא קיימת, מוצג העותק השמור אחרי 4 שניות לכל היותר.
const V = "tmn-v5";
const SHELL = ["./", "./index.html", "./config.js", "./manifest.webmanifest", "./icon-192.png", "./logo.png"];
const LIB = "https://cdn.jsdelivr.net/npm/@supabase/supabase-js@2";
self.addEventListener("install", e => {
  e.waitUntil(caches.open(V).then(c => Promise.all([c.addAll(SHELL).catch(() => {}), c.add(LIB).catch(() => {})])));
  self.skipWaiting();
});
self.addEventListener("activate", e => { e.waitUntil(caches.keys().then(ks => Promise.all(ks.filter(k => k !== V).map(k => caches.delete(k)))).then(() => self.clients.claim())); });
self.addEventListener("fetch", e => {
  const r = e.request, u = new URL(r.url);
  if (r.method !== "GET") return;
  const same = u.origin === location.origin;
  if (!same && r.url !== LIB) return;
  e.respondWith((async () => {
    const cached = await caches.match(r, { ignoreSearch: r.mode === "navigate" });
    const net = fetch(r, { cache: "no-store" }).then(res => {
      if (res && (res.ok || res.type === "opaque")) { const cp = res.clone(); caches.open(V).then(c => c.put(r, cp)); }
      return res;
    });
    if (!cached) return net.catch(() => Promise.resolve(r.mode === "navigate" ? caches.match("./index.html") : null).then(m => m || Response.error()));
    return Promise.race([net.catch(() => cached), new Promise(res => setTimeout(() => res(cached), 4000))]);
  })());
});

// התראות לטלפון (Web Push): השרת שולח, וה-service worker מציג גם כשהאפליקציה סגורה.
self.addEventListener("push", e => {
  let d = {};
  try { d = e.data ? e.data.json() : {}; } catch (_) { d = { body: e.data ? e.data.text() : "" }; }
  e.waitUntil((async () => {
    // באנדרואיד ובמחשב: אם האפליקציה פתוחה מול העיניים, ההתראה כבר מצלצלת בתוכה, אז לא מציגים פעמיים.
    // באייפון תמיד מציגים, כי אייפון מבטל את ההרשמה אם הודעה לא מוצגת.
    const apple = /iPhone|iPad|iPod|Macintosh/.test(self.navigator.userAgent || "");
    if (!apple) {
      const cs = await clients.matchAll({ type: "window", includeUncontrolled: true });
      if (cs.some(c => c.focused && c.visibilityState === "visible")) return;
    }
    await self.registration.showNotification(d.title || "התימניה", {
      body: d.body || "", tag: d.tag, renotify: !!d.tag, icon: "icon-192.png", lang: "he", dir: "rtl",
      vibrate: [250, 120, 250], data: { url: d.url || "./" }
    });
  })());
});
self.addEventListener("notificationclick", e => {
  e.notification.close();
  e.waitUntil((async () => {
    const cs = await clients.matchAll({ type: "window", includeUncontrolled: true });
    for (const c of cs) { try { c.postMessage({ t: "openNotifs" }); } catch (_) {} if ("focus" in c) return c.focus(); }
    return clients.openWindow(new URL("./index.html#notifs", self.registration.scope).href);
  })());
});
