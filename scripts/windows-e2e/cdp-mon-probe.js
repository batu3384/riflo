// rifloUpdate hook — monitors push'u js'e ulasiyor mu, canli kanit
async function main() {
  const targets = await (await fetch('http://127.0.0.1:9222/json')).json();
  const page = targets.find(t => t.type === 'page' && t.url.includes('riflo'));
  if (!page) { console.log('FAIL no page'); process.exit(1); }
  const ws = new WebSocket(page.webSocketDebuggerUrl);
  let id = 0; const pend = new Map();
  const send = (m, p) => new Promise(r => { const i = ++id; pend.set(i, r); ws.send(JSON.stringify({ id: i, method: m, params: p })); });
  ws.onmessage = e => { const m = JSON.parse(e.data); if (m.id && pend.has(m.id)) { pend.get(m.id)(m.result); pend.delete(m.id); } };
  await new Promise(r => ws.onopen = r);
  const evl = async (expr) => (await send('Runtime.evaluate', { expression: expr, awaitPromise: true, returnByValue: true })).result?.value;
  // hook kur — 6 sn dinle
  await evl(`(function(){
    if (!window.__origRifloUpdate) {
      window.__origRifloUpdate = window.rifloUpdate;
      window.__pushLog = [];
      window.rifloUpdate = function(data) {
        window.__pushLog.push({ keys: Object.keys(data).join(','), mon: data.monitors ? data.monitors.length : null, t: Date.now() });
        return window.__origRifloUpdate(data);
      };
    }
    return 'hooked';
  })()`);
  await new Promise(r => setTimeout(r, 6000));
  const log = await evl(`JSON.stringify(window.__pushLog.slice(-25))`);
  const detail = await evl(`JSON.stringify({
    detailBuilt: document.getElementById('pop-monitor').dataset.detailBuilt || null,
    items: document.getElementById('pop-monitor').querySelectorAll('.tb-pop-item').length,
    labels: Array.from(document.getElementById('pop-monitor').querySelectorAll('.tb-pop-item')).map(b => b.textContent.trim().slice(0, 40)),
  })`);
  console.log('PUSHES:', log);
  console.log('POP:', detail);
  process.exit(0);
}
main().catch(e => { console.error('FAIL', e.message); process.exit(1); });
