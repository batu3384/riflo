#!/usr/bin/env node
// windows webui uzerinden harness ile pair otomasyonu — CDP (localhost:9222) uzerinden.
// kullanim: node scripts/windows-e2e/cdp-pair.js   (harness pin'ini /tmp/riflo-test-pin'den okur)
// eski olu harness kayitlarini da "unut" ile temizler.
const fs = require('fs');

async function main() {
  const tmp = process.env.TMPDIR || process.env.TEMP || '/tmp';
  const path = require('path');
  const pin = fs.readFileSync(path.join(tmp, 'riflo-test-pin'), 'utf8').trim();
  const peerId = fs.readFileSync(path.join(tmp, 'riflo-test-peer'), 'utf8').trim();
  const targets = await (await fetch('http://127.0.0.1:9222/json')).json();
  const page = targets.find(t => t.type === 'page' && t.url.includes('riflo'));
  if (!page) { console.log('FAIL: webview yok'); process.exit(1); }
  const ws = new WebSocket(page.webSocketDebuggerUrl);
  let id = 0; const pend = new Map();
  const send = (method, params) => new Promise(r => { const i = ++id; pend.set(i, r); ws.send(JSON.stringify({ id: i, method, params })); });
  ws.onmessage = e => { const m = JSON.parse(e.data); if (m.id && pend.has(m.id)) { pend.get(m.id)(m.result); pend.delete(m.id); } };
  await new Promise(r => ws.onopen = r);
  const evl = async (expr) => (await send('Runtime.evaluate', { expression: expr, awaitPromise: true })).result?.value;
  await new Promise(r => setTimeout(r, 2000));

  // 1) eski olu trusted kayitlari unut (online olmayan riflo-e2e-adv kartlari)
  const forgotten = await evl(`(() => {
    let n = 0;
    for (const d of Object.values(state.devices)) {
      const isCurrent = d.peer_id.startsWith('${peerId.slice(0, 12)}');
      if (!isCurrent && d.trusted && /riflo-e2e/.test(d.name)) { sendCmd({ cmd: 'forget', peer: d.peer_id }); n++; }
    }
    return n;
  })()`);
  if (forgotten) console.log('temizlendi: ' + forgotten + ' olu kayit');

  // 2) nearby pill'de harness gorunuyor mu — esles butonuna tikla
  await new Promise(r => setTimeout(r, 1500));
  const clicked = await evl('(() => {'
    + 'const peer = "' + peerId + '";'
    + 'const b = document.querySelector("[data-pair=\\"" + peer + "\\"]")'
    + '  || [...document.querySelectorAll("[data-pair]")].find(x => peer.startsWith(x.dataset.pair) || x.dataset.pair.startsWith(peer.slice(0, 12)));'
    + 'if (!b) return "yok";'
    + 'b.click();'
    + 'return "ok";'
    + '})()');
  console.log('esles tikla:', clicked);
  await new Promise(r => setTimeout(r, 800));

  // 3) pin input'a yaz + onayla
  const pinOk = await evl(`(() => {
    const inp = document.getElementById('pair-input');
    if (!inp) return 'input-yok';
    inp.value = '${pin}';
    inp.dispatchEvent(new Event('input', { bubbles: true }));
    const go = document.getElementById('pair-go');
    if (!go) return 'buton-yok';
    go.click();
    return 'ok';
  })()`);
  console.log('pin akisi:', pinOk);

  // 4) 8sn icinde trusted+online gorundu mu
  for (let i = 0; i < 15; i++) {
    await new Promise(r => setTimeout(r, 1000));
    const ok = await evl(`Object.values(state.devices).some(d => d.online && d.trusted && d.peer_id.startsWith('${peerId.slice(0, 12)}'))`);
    if (ok) { console.log('PASS pair — harness trusted+online'); ws.close(); process.exit(0); }
  }
  console.log('FAIL pair — 15sn icinde trusted gorunmedi');
  ws.close(); process.exit(1);
}
main().catch(e => { console.log('FAIL runner:', e.message); process.exit(1); });
