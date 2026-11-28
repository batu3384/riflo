#!/usr/bin/env node
// monitor popover e2e: harness 2 simule monitor gonderiyor — pc client popover'i dogrulanir
async function main() {
  const targets = await (await fetch('http://127.0.0.1:9222/json')).json();
  const page = targets.find(t => t.type === 'page' && t.url.includes('riflo'));
  if (!page) { console.log('FAIL: webview yok'); process.exit(1); }
  const ws = new WebSocket(page.webSocketDebuggerUrl);
  let id = 0; const pend = new Map();
  const send = (m, p) => new Promise(r => { const i = ++id; pend.set(i, r); ws.send(JSON.stringify({ id: i, method: m, params: p })); });
  ws.onmessage = e => { const m = JSON.parse(e.data); if (m.id && pend.has(m.id)) { pend.get(m.id)(m.result); pend.delete(m.id); } };
  await new Promise(r => ws.onopen = r);
  const evl = async (expr) => (await send('Runtime.evaluate', { expression: expr, awaitPromise: true, returnByValue: true })).result?.value;

  // harness peer'ini bul ve connect tetikle
  const peer = await evl(`(state.devices.find(d => d.online && d.trusted) || {}).peer_id || ''`);
  if (!peer) { console.log('FAIL: trusted online peer yok'); process.exit(1); }
  await evl(`sendCmd({cmd:'connect', peer:'${peer}'}); openSession('${peer}','harness'); 'ok'`);

  // monitor listesini bekle (retry'li gonderim ~3sn icinde gelmeli)
  let ok = false, detail = '';
  for (let i = 0; i < 15; i++) {
    await new Promise(r => setTimeout(r, 1000));
    const items = await evl(`[...document.querySelectorAll('#pop-monitor .tb-pop-item')].map(x => x.textContent.trim())`);
    if (items && items.length >= 2) {
      ok = true;
      detail = items.join(' | ');
      break;
    }
    if (items && items.length === 1 && items[0].includes('Tek')) detail = 'tek-monitor: ' + items[0];
  }
  console.log((ok ? 'PASS' : 'FAIL') + ' monitor popover' + (detail ? ' — ' + detail : ''));
  // secim zinciri: ikinci monitore tikla, monitor_set gonderilmeli
  if (ok) {
    await evl(`document.querySelectorAll('#pop-monitor .tb-pop-item')[1].click(); 'ok'`);
    await new Promise(r => setTimeout(r, 500));
    const active = await evl(`[...document.querySelectorAll('#pop-monitor .tb-pop-item')].findIndex(x => x.classList.contains('active'))`);
    console.log((active === 1 ? 'PASS' : 'FAIL') + ' monitor secim tik aktif — index=' + active);
  }
  process.exit(ok ? 0 : 1);
}
main().catch(e => { console.error('FAIL', e.message); process.exit(1); });
