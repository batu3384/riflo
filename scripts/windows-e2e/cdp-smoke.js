#!/usr/bin/env node
// riflo windows webui CDP smoke testi — ssh tunnel (localhost:9222) uzerinden.
// kullanim: once tunnel: ssh -N -L 9222:localhost:9222 -i ~/.ssh/riflo-pc-test batuhan@<pc-ip>
//           node scripts/windows-e2e/cdp-smoke.js [peer-prefix]
// dogrular: cihaz listesi render, connect, video decode akisi, toolbar, dil degisimi.
let PEER = process.argv[2] || null;

async function main() {
  const targets = await (await fetch('http://127.0.0.1:9222/json')).json();
  const page = targets.find(t => t.type === 'page' && t.url.includes('riflo'));
  if (!page) { console.log('FAIL: webview sayfasi bulunamadi — RIFLO_CDP=1 ile mi basladi?'); process.exit(1); }
  const ws = new WebSocket(page.webSocketDebuggerUrl);
  let id = 0; const pend = new Map();
  const send = (method, params) => new Promise(r => { const i = ++id; pend.set(i, r); ws.send(JSON.stringify({ id: i, method, params })); });
  ws.onmessage = e => { const m = JSON.parse(e.data); if (m.id && pend.has(m.id)) { pend.get(m.id)(m.result); pend.delete(m.id); } };
  await new Promise(r => ws.onopen = r);
  const evl = async (expr) => (await send('Runtime.evaluate', { expression: expr, awaitPromise: true })).result?.value;
  let pass = 0, fail = 0;
  const check = (name, ok, detail = '') => {
    console.log((ok ? 'PASS' : 'FAIL') + ' ' + name + (detail ? ' — ' + detail : ''));
    ok ? pass++ : fail++;
  };

  // 1) cihaz listesi render edildi mi
  await new Promise(r => setTimeout(r, 2500));
  const cards = await evl(`document.querySelectorAll('[data-connect]').length`);
  check('cihaz-kartlari-render', cards > 0, cards + ' kart');

  // 2) connect + video akisi — peer dinamik: online+trusted ilk cihaz
  if (!PEER) {
    PEER = await evl(`(() => { for (const d of Object.values(state.devices)) { if (d.online && d.trusted) return d.peer_id; } return null; })()`);
    if (PEER) console.log('dinamik peer: ' + PEER.slice(0, 8));
  }
  // temiz zincir: acik session varken connect tiklamasi eski/yeni cakismasi
  // yaratiyor (video-surekli +1 kare fail artefakti) — once kapat, sonra baglan
  await evl(`try { closeSession(); } catch (_) {} 1`);
  await new Promise(r => setTimeout(r, 800));
  const clicked = PEER ? await evl(`(() => { const c = document.querySelector('[data-connect^="${PEER}"]'); if (!c) return 'yok'; c.click(); return 'ok'; })()`) : 'yok';
  if (clicked !== 'ok') {
    check('connect', false, 'peer ' + PEER + ' karti yok — harness canli mi / pair durumu?');
  } else {
    await new Promise(r => setTimeout(r, 7000));
    const frames = await evl(`VideoPlayer.frames`);
    check('video-decode-akiyor', frames > 5, frames + ' kare');
    const f2 = await evl(`(async()=>{const a=VideoPlayer.frames;await new Promise(r=>setTimeout(r,2000));return VideoPlayer.frames-a})()`);
    check('video-surekli', f2 > 3, '+' + f2 + ' kare/2sn');
    // 3) toolbar auto-hide — ust kenar hover
    await send('Input.dispatchMouseEvent', { type: 'mouseMoved', x: 200, y: 20 });
    await new Promise(r => setTimeout(r, 500));
    const tb = await evl(`document.querySelector('.session-toolbar').classList.contains('visible')`);
    check('toolbar-autohide', tb === true);
    // 4) stats dolu mu
    const stats = await evl(`document.getElementById('tb-stats').textContent`);
    check('stats-label', /fps/.test(stats || ''), stats);
    // kapat
    await evl(`closeSession(); 1`);
  }

  // 5) dil degisimi
  await evl(`(() => { for (const n of document.querySelectorAll('.nav-item')) { if (/Ayarlar|Settings/.test(n.textContent)) { n.click(); break; } } })(); 1`);
  await new Promise(r => setTimeout(r, 400));
  await evl(`document.querySelector('[data-lang="en"]').click(); 1`);
  await new Promise(r => setTimeout(r, 500));
  const h1en = await evl(`(document.querySelector('h1')||{textContent:'?'}).textContent`);
  check('dil-en', /devices/i.test(h1en || ''), h1en);
  await evl(`document.querySelector('[data-lang="tr"]')?.click(); document.querySelector('[data-lang="tr"]').click(); 1`);

  console.log(`\n${pass} pass, ${fail} fail`);
  ws.close();
  process.exit(fail ? 1 : 0);
}
main().catch(e => { console.log('FAIL runner:', e.message); process.exit(1); });
