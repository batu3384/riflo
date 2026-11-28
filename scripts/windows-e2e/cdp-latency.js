// backlog latency olcumu: wire pts (mac monotonic) - decoded frame pts.
// iki deger ayni clock domain'inde — makineler arasi clock skew etkilemez.
// kullanim: node cdp-latency.js [sureSn]
const http = require('http');
const crypto = require('crypto');

function cdpSend(ws, id, method, params) {
  ws.send(JSON.stringify({ id, method, params: params || {} }));
}
function wsConnect(url) {
  return new Promise((resolve, reject) => {
    const key = crypto.randomBytes(16).toString('base64');
    const u = new URL(url);
    const req = http.request({
      host: u.hostname, port: u.port, path: u.pathname,
      headers: { Connection: 'Upgrade', Upgrade: 'websocket', 'Sec-WebSocket-Key': key, 'Sec-WebSocket-Version': 13 },
    });
    req.on('upgrade', (res, socket) => {
      const ws = {
        send: data => {
          const payload = Buffer.from(data);
          const mask = crypto.randomBytes(4);
          const masked = Buffer.alloc(payload.length);
          for (let i = 0; i < payload.length; i++) masked[i] = payload[i] ^ mask[i % 4];
          let header;
          if (payload.length < 126) {
            header = Buffer.from([0x81, 0x80 | payload.length]);
          } else {
            header = Buffer.alloc(4);
            header[0] = 0x81; header[1] = 0x80 | 126;
            header.writeUInt16BE(payload.length, 2);
          }
          socket.write(Buffer.concat([header, mask, masked]));
        },
        handlers: {},
      };
      let buf = Buffer.alloc(0);
      socket.on('data', chunk => {
        buf = Buffer.concat([buf, chunk]);
        while (buf.length >= 2) {
          let len = buf[1] & 0x7f, off = 2;
          if (len === 126) { len = buf.readUInt16BE(2); off = 4; }
          else if (len === 127) { len = Number(buf.readBigUInt64BE(2)); off = 10; }
          if (buf.length < off + len) break;
          const payload = buf.subarray(off, off + len).toString();
          buf = buf.subarray(off + len);
          try {
            const msg = JSON.parse(payload);
            if (msg.id && ws.handlers[msg.id]) { ws.handlers[msg.id](msg); delete ws.handlers[msg.id]; }
          } catch (e) {}
        }
      });
      resolve(ws);
    });
    req.on('error', reject);
    req.end();
  });
}
function httpJson(path) {
  return new Promise((resolve, reject) => {
    http.get({ host: '127.0.0.1', port: 9222, path }, res => {
      let data = '';
      res.on('data', c => data += c);
      res.on('end', () => resolve(JSON.parse(data)));
    }).on('error', reject);
  });
}
function ev(ws, idgen, expr) {
  return new Promise(resolve => {
    const id = idgen.n++;
    ws.handlers[id] = msg => resolve(msg.result && msg.result.result ? msg.result.result.value : undefined);
    cdpSend(ws, id, 'Runtime.evaluate', { expression: expr, returnByValue: true, awaitPromise: true });
  });
}

(async () => {
  const durSec = Number(process.argv[2] || 20);
  const targets = await httpJson('/json/list');
  const page = targets.find(t => t.type === 'page');
  if (!page) { console.error('sayfa yok'); process.exit(1); }
  const ws = await wsConnect(page.webSocketDebuggerUrl);
  const idgen = { n: 1 };

  // bagli degilse connect — dinamik peer (online+trusted ilk cihaz)
  const st = await ev(ws, idgen, 'JSON.stringify({run:VideoPlayer.running, frames:VideoPlayer.frames})');
  const state = JSON.parse(st || '{}');
  if (!state.run) {
    const peer = await ev(ws, idgen, `(() => { for (const d of Object.values(state.devices)) { if (d.online && d.trusted) return d.peer_id; } return null; })()`);
    if (!peer) { console.error('online+trusted peer yok — harness canli mi'); process.exit(1); }
    console.log('connect:', peer.slice(0, 8));
    await ev(ws, idgen, `(() => { const c = document.querySelector('[data-connect^="${peer}"]'); if (!c) return 'kart-yok'; c.click(); return 'ok'; })()`);
    await new Promise(r => setTimeout(r, 8000));
  }

  const samples = [];
  const t0 = Date.now();
  while ((Date.now() - t0) / 1000 < durSec) {
    const v = await ev(ws, idgen,
      'JSON.stringify({frames:VideoPlayer.frames, lat:VideoPlayer.latencyMs, q:VideoPlayer.decoder?VideoPlayer.decoder.decodeQueueSize:-1})');
    if (v) samples.push(JSON.parse(v));
    await new Promise(r => setTimeout(r, 1000));
  }
  const valid = samples.filter(s => s.lat !== undefined && s.lat !== null);
  if (!valid.length) { console.log('SONUC: latency okunamadi — video akmiyor olabilir. frames:', samples.map(s => s.frames).join(',')); process.exit(1); }
  const lats = valid.map(s => s.lat);
  const fpses = [];
  for (let i = 1; i < samples.length; i++) fpses.push(samples[i].frames - samples[i - 1].frames);
  const avg = a => a.reduce((x, y) => x + y, 0) / a.length;
  console.log('SONUC: latency ort=' + avg(lats).toFixed(1) + 'ms min=' + Math.min(...lats).toFixed(1) + ' max=' + Math.max(...lats).toFixed(1) +
    ' | fps ort=' + avg(fpses).toFixed(1) + ' | ornek=' + valid.length);
  process.exit(0);
})().catch(e => { console.error('hata:', e.message); process.exit(1); });
