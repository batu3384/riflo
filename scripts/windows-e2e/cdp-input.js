async function main() {
  const targets = await (await fetch('http://127.0.0.1:9222/json')).json();
  const page = targets.find(t => t.type === 'page' && t.url.includes('riflo'));
  const ws = new WebSocket(page.webSocketDebuggerUrl);
  let id = 0; const pend = new Map();
  const send = (method, params) => new Promise(r => { const i = ++id; pend.set(i, r); ws.send(JSON.stringify({ id: i, method, params })); });
  ws.onmessage = e => { const m = JSON.parse(e.data); if (m.id && pend.has(m.id)) { pend.get(m.id)(m.result); pend.delete(m.id); } };
  await new Promise(r => ws.onopen = r);
  const evl = async (expr) => {
    const res = await send('Runtime.evaluate', { expression: expr, awaitPromise: true, returnByValue: true });
    return res?.result?.value;
  };
  const peer = '6c502cd3f23f99e3f8c65aba5026ec53a68b3c96aeca603ef57cbfda28f4681f';
  // session acik mi — degilse ac
  const isOpen = await evl(`document.getElementById('session-view').classList.contains('open')`);
  if (!isOpen) {
    await evl(`sendCmd({ cmd: 'connect', peer: '${peer}' }); openSession('${peer}', 'h')`);
    await new Promise(r => setTimeout(r, 5000));
  }
  // canvas'a mouse event dispatch — InputFwd yakalamali
  console.log('dispatch:', await evl(`
    const c = document.getElementById('video-canvas');
    if (!c) 'canvas-yok';
    else {
      const rect = c.getBoundingClientRect();
      const cx = rect.left + rect.width / 2, cy = rect.top + rect.height / 2;
      c.dispatchEvent(new MouseEvent('mousemove', { clientX: cx, clientY: cy, bubbles: true }));
      c.dispatchEvent(new MouseEvent('mousedown', { clientX: cx, clientY: cy, button: 0, bubbles: true }));
      c.dispatchEvent(new MouseEvent('mouseup', { clientX: cx, clientY: cy, button: 0, bubbles: true }));
      // klavye — unicode 'a'
      document.dispatchEvent(new KeyboardEvent('keydown', { key: 'a', bubbles: true, cancelable: true }));
      document.dispatchEvent(new KeyboardEvent('keyup', { key: 'a', bubbles: true, cancelable: true }));
      'events-dispatched active=' + InputFwd.active + ' videoW=' + VideoPlayer.videoW
    }
  `));
  await new Promise(r => setTimeout(r, 2500));
  process.exit(0);
}
main().catch(e => { console.error('err', e.message); process.exit(1); });
