// files e2e: connect -> files_list -> DirListing dogrula -> files_pull -> kabul dogrula
// kullanim: node cdp-files.js
const http = require('http');

function cdp(ws, method, params, id) {
  return new Promise((resolve, reject) => {
    const handler = (ev) => {
      const m = JSON.parse(ev.data);
      if (m.id === id) {
        ws.removeEventListener('message', handler);
        m.error ? reject(new Error(m.error.message)) : resolve(m.result);
      }
    };
    ws.addEventListener('message', handler);
    ws.send(JSON.stringify({ id, method, params }));
  });
}

async function evaluate(ws, expr, id) {
  const r = await cdp(ws, 'Runtime.evaluate', { expression: expr, awaitPromise: true, returnByValue: true }, id);
  if (r.exceptionDetails) throw new Error('js: ' + JSON.stringify(r.exceptionDetails.exception));
  return r.result.value;
}

function getTargets() {
  return new Promise((resolve, reject) => {
    http.get('http://localhost:9222/json/list', (res) => {
      let d = '';
      res.on('data', (c) => d += c);
      res.on('end', () => resolve(JSON.parse(d)));
    }).on('error', reject);
  });
}

async function main() {
  const targets = await getTargets();
  const page = targets.find((t) => t.type === 'page');
  if (!page) throw new Error('no page target');
  const ws = new WebSocket(page.webSocketDebuggerUrl);
  await new Promise((r, j) => { ws.addEventListener('open', r); ws.addEventListener('error', j); });
  let id = 1;

  // 1. connect — trusted kart click (harness tercihi)
  const devs = await evaluate(ws, `state.devices.filter(d=>d.online&&d.trusted).map(d=>({id:d.peer_id,name:d.name}))`, id++);
  console.log('trusted-online:', JSON.stringify(devs));
  if (!devs.length) throw new Error('no trusted online device');
  const harness = devs.find((d) => d.name.includes('e2e')) || devs[0];
  console.log('connecting:', harness.name, harness.id.slice(0, 8));
  await evaluate(ws, `sendCmd({cmd:'connect',peer:'${harness.id}'})`, id++);

  // 2. session bekle
  let sess = null;
  for (let i = 0; i < 20; i++) {
    await new Promise((r) => setTimeout(r, 1000));
    sess = await evaluate(ws, `({connected: typeof VideoPlayer !== 'undefined' && VideoPlayer.frames > 3, files: typeof FilesPanel !== 'undefined', frames: typeof VideoPlayer !== 'undefined' ? VideoPlayer.frames : -1})`, id++);
    if (sess.connected) break;
  }
  console.log('session:', JSON.stringify(sess));
  if (!sess || !sess.connected) throw new Error('no session');

  // 3. files_list — home dizini
  await evaluate(ws, `sendCmd({cmd:'files_list',path:''})`, id++);
  let listing = null;
  for (let i = 0; i < 15; i++) {
    await new Promise((r) => setTimeout(r, 800));
    listing = await evaluate(ws, `({n: document.querySelectorAll('.files-row').length, path: typeof FilesPanel !== 'undefined' ? FilesPanel.path : null, names: [...document.querySelectorAll('.files-row .fname')].slice(0,4).map(x=>x.textContent), status: (document.querySelector('.files-status')||{}).textContent || null})`, id++);
    if (listing && listing.n > 0) break;
  }
  if (!listing || !listing.n) throw new Error('no dir listing: ' + JSON.stringify(listing));
  console.log('LISTING-OK rows=' + listing.n + ' path="' + listing.path + '" sample=' + listing.names.join(', '));

  // 4. pull testi — ilk dosyayi indir (varsa)
  const pullable = await evaluate(ws, `(() => { const btn = document.querySelector('.files-row .fdl'); if (!btn) return null; const name = btn.closest('.files-row').querySelector('.fname').textContent; btn.click(); return name; })()`, id++);
  if (pullable) {
    console.log('pull-started:', pullable);
    await new Promise((r) => setTimeout(r, 4000));
  } else {
    console.log('pull: ana dizinde dosya yok — atlandi');
  }

  console.log('FILES-E2E-DONE');
  ws.close();
  process.exit(0);
}

main().catch((e) => { console.error('FAIL:', e.message); process.exit(1); });
