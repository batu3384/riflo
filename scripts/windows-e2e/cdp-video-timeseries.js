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
  await evl(`sendCmd({ cmd: 'connect', peer: '${peer}' }); openSession('${peer}', 'h')`);
  for (let i = 0; i < 8; i++) {
    await new Promise(r => setTimeout(r, 3000));
    const s = await evl(`({ f: VideoPlayer.frames, qs: VideoPlayer.decoder ? VideoPlayer.decoder.decodeQueueSize : -1, seq: VideoPlayer.lastSeq, hvcc: !!VideoPlayer._hvcc })`);
    console.log('t' + i + ':', JSON.stringify(s));
  }
  process.exit(0);
}
main().catch(e => { console.error('err', e.message); process.exit(1); });
