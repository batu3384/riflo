#!/usr/bin/env node
// PC discovery durumu — cihaz listesi + peer id + monitor zinciri state'i
async function main() {
  const targets = await (await fetch('http://127.0.0.1:9222/json')).json();
  const page = targets.find(t => t.type === 'page' && t.url.includes('riflo'));
  if (!page) { console.log('FAIL: webview sayfasi yok'); process.exit(1); }
  const ws = new WebSocket(page.webSocketDebuggerUrl);
  let id = 0; const pend = new Map();
  const send = (method, params) => new Promise(r => { const i = ++id; pend.set(i, r); ws.send(JSON.stringify({ id: i, method, params })); });
  ws.onmessage = e => { const m = JSON.parse(e.data); if (m.id && pend.has(m.id)) { pend.get(m.id)(m.result); pend.delete(m.id); } };
  await new Promise(r => ws.onopen = r);
  const evl = async (expr) => (await send('Runtime.evaluate', { expression: expr, awaitPromise: true })).result?.value;
  const out = await evl(`(function(){
    const cards = [...document.querySelectorAll('.card[data-connect], .pill[data-peer]')].map(el => ({
      peer: (el.dataset.connect || el.dataset.peer || '').slice(0,8),
      text: (el.textContent||'').replace(/\\s+/g,' ').slice(0,40),
    }));
    return JSON.stringify({
      peerId: (document.getElementById('local-peerid')||{}).textContent || null,
      cardCount: cards.length,
      cards: cards.slice(0,5),
      devCount: typeof state !== 'undefined' ? state.devices.length : -99,
      devices: typeof state !== 'undefined' ? state.devices.map(d => ({name: d.name, peer: (d.peer_id||'').slice(0,8), online: d.online})) : [],
    });
  })()`);
  console.log('STATE:', out);
  process.exit(0);
}
main().catch(e => { console.error('FAIL', e.message); process.exit(1); });
