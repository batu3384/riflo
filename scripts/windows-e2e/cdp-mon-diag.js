async function main() {
  const targets = await (await fetch('http://127.0.0.1:9222/json')).json();
  const page = targets.find(t => t.type === 'page' && t.url.includes('riflo'));
  const ws = new WebSocket(page.webSocketDebuggerUrl);
  let id = 0; const pend = new Map();
  const send = (m, p) => new Promise(r => { const i = ++id; pend.set(i, r); ws.send(JSON.stringify({ id: i, method: m, params: p })); });
  ws.onmessage = e => { const m = JSON.parse(e.data); if (m.id && pend.has(m.id)) { pend.get(m.id)(m.result); pend.delete(m.id); } };
  await new Promise(r => ws.onopen = r);
  const evl = async (expr) => (await send('Runtime.evaluate', { expression: expr, awaitPromise: true })).result?.value;
  const out = await evl(`(function(){
    const pop = document.getElementById('pop-monitor');
    // push handler'in son aldigi payload'i gormek icin enstrumantasyon yok —
    // ama session view acik mi ve popover dom durumu ne
    return JSON.stringify({
      popExists: !!pop,
      built: pop ? pop.dataset.built : null,
      detailBuilt: pop ? pop.dataset.detailBuilt : null,
      itemCount: pop ? pop.querySelectorAll('.tb-pop-item').length : -1,
      sessionOpen: document.getElementById('session-view').classList.contains('open'),
      monitorsStateVar: typeof state !== 'undefined' && state.monitors ? state.monitors.length : -99,
    });
  })()`);
  console.log('DIAG:', out);
  process.exit(0);
}
main().catch(e => { console.error('FAIL', e.message); process.exit(1); });
