// Geld-App: Seite zuerst aus dem Netz laden (Updates sofort), ohne Netz oder bei sehr langsamem Netz aus dem Speicher.
const C='geld-v37',FILES=['./','index.html','manifest.webmanifest','icon-192.png','icon-512.png','icon-maskable-192.png','icon-maskable-512.png','apple-touch-icon.png'];
// Safari zeigt eine weiße Seite, wenn die gespeicherte Antwort über eine Umleitung kam – daher immer als „saubere“ Antwort ablegen/ausliefern
const clean=r=>r&&r.redirected?r.blob().then(b=>new Response(b,{status:r.status,statusText:r.statusText,headers:r.headers})):Promise.resolve(r);
self.addEventListener('install',e=>{e.waitUntil(caches.open(C).then(c=>Promise.all(FILES.map(f=>fetch(f,{cache:'reload'}).then(r=>r.ok?clean(r).then(x=>c.put(f,x)):0).catch(()=>{})))).then(()=>self.skipWaiting()))});
self.addEventListener('activate',e=>{e.waitUntil(caches.keys().then(k=>Promise.all(k.filter(x=>x!=C).map(x=>caches.delete(x)))).then(()=>self.clients.claim()))});
const fromCache=q=>caches.open(C).then(c=>c.match(q,{ignoreSearch:true}).then(h=>h||(q.mode=='navigate'?c.match('index.html').then(x=>x||c.match('./')):undefined)));
self.addEventListener('fetch',e=>{
  const q=e.request;if(q.method!='GET'||new URL(q.url).origin!=location.origin)return;
  // Netz mit Zeitlimit: hängt die Verbindung (z. B. schlechter Empfang), kommt nach 3 s die gespeicherte Version
  const net=fetch(q,{cache:'no-cache'}).then(r=>clean(r)).then(r=>{if(r&&r.ok){const cp=r.clone();caches.open(C).then(c=>{c.put(q,cp.clone());if(q.mode=='navigate')c.put('index.html',cp)})}return r});
  e.respondWith(new Promise(res=>{let done=0;const t=setTimeout(()=>fromCache(q).then(h=>{if(h&&!done){done=1;res(h)}}),3000);
    net.then(r=>{if(!done){done=1;clearTimeout(t);res(r)}}).catch(()=>{clearTimeout(t);fromCache(q).then(h=>{if(!done){done=1;res(h||Response.error())}})})}));
});
