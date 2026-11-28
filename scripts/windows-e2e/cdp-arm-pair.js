// PC'de pairing arm et + pin'i oku + /tmp/riflo-app-pin'e yaz
const fs = require('fs');
async function main() {
  const targets = await (await fetch('http://127.0.0.1:9222/json')).json();
  const page = targets.find(t => t.type === 'page' && t.url.includes('riflo'));
  if (!page) { console.log('FAIL: webview yok'); process.exit(1); }
  const ws = new WebSocket(page.webSocketDebuggerUrl);
  let id = 0; const pend = new Map();
  const send = (m, p) => new Promise(r => { const i = ++id; pend.set(i, r); ws.send(JSON.stringify({ id: i, method: m, params: p })); });
  ws.onmessage = e => { const m = JSON.parse(e.data); if (m.id && pend.has(m.id)) { pend.get(m.id)(m.result); pend.delete(m.id); } };
  await new Promise(r => ws.onopen = r);
  const evl = async (x) => (await send('Runtime.evaluate', { expression: x, awaitPromise: true })).result?.value;
  await evl(`sendCmd({cmd:'pair_start'})`);
  await new Promise(r => setTimeout(r, 1500));
  // pin state'te ya da pair-code elementinde
  for (let i = 0; i < 8; i++) {
    const pin = await evl(`(state.pair_code && state.pair_code.length===6) ? state.pair_code : (document.getElementById('pair-code')||{}).textContent?.trim() || ''`);
    if (pin && /^[0-9]{6}$/.test(pin)) {
      fs.writeFileSync('/tmp/riflo-app-pin', pin);
      console.log('PIN-OK', pin);
      process.exit(0);
    }
    await new Promise(r => setTimeout(r, 800));
  }
  console.log('FAIL: pin okunamadi — state anahtarlari:', await evl('Object.keys(state).join(",")'));
  process.exit(1);
}
main().catch(e => { console.error('FAIL', e.message); process.exit(1); });
