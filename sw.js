// Geld-App: Seite immer zuerst aus dem Netz laden (Updates sofort), ohne Netz aus dem Speicher.
const C='geld-v24',FILES=['./','index.html','manifest.webmanifest','icon-192.png','icon-512.png','icon-maskable-192.png','icon-maskable-512.png','apple-touch-icon.png'];
// Jede Datei einzeln: fehlt eine (z. B. ein Symbol), bleibt die App trotzdem offline nutzbar
self.addEventListener('install',e=>{e.waitUntil(caches.open(C).then(c=>Promise.all(FILES.map(f=>c.add(f).catch(()=>{})))).then(()=>self.skipWaiting()))});
self.addEventListener('activate',e=>{e.waitUntil(caches.keys().then(k=>Promise.all(k.filter(x=>x!=C).map(x=>caches.delete(x)))).then(()=>self.clients.claim()))});
self.addEventListener('fetch',e=>{
  const q=e.request;if(q.method!='GET'||new URL(q.url).origin!=location.origin)return;
  e.respondWith(fetch(q,{cache:'no-cache'}).then(r=>{if(r.ok){const cp=r.clone();caches.open(C).then(c=>c.put(q,cp))}return r})
    .catch(()=>caches.match(q).then(h=>h||(q.mode=='navigate'?caches.match('./'):undefined))));
});
