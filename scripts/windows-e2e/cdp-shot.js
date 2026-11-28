// webui screenshot — kullanim: node cdp-shot.js <cikti.png> [evalExpr]
const http = require('http');
const crypto = require('crypto');
const fs = require('fs');

function wsConnect(url) {
  return new Promise((resolve, reject) => {
    const key = crypto.randomBytes(16).toString('base64');
    const u = new URL(url);
    const req = http.request({
      host: u.hostname, port: u.port, path: u.pathname,
      headers: { Connection: 'Upgrade', Upgrade: 'websocket', 'Sec-WebSocket-Key': key, 'Sec-WebSocket-Version': 13 },
    });
    req.on('upgrade', (res, socket) => {
      const handlers = {};
      const ws = {
        send: data => {
          const payload = Buffer.from(data);
          const mask = crypto.randomBytes(4);
          const masked = Buffer.alloc(payload.length);
          for (let i = 0; i < payload.length; i++) masked[i] = payload[i] ^ mask[i % 4];
          let header;
          if (payload.length < 126) header = Buffer.from([0x81, 0x80 | payload.length]);
          else if (payload.length < 65536) { header = Buffer.alloc(4); header[0] = 0x81; header[1] = 0x80 | 126; header.writeUInt16BE(payload.length, 2); }
          else { header = Buffer.alloc(10); header[0] = 0x81; header[1] = 0x80 | 127; header.writeBigUInt64BE(BigInt(payload.length), 2); }
          socket.write(Buffer.concat([header, mask, masked]));
        },
        handlers,
      };
      let buf = Buffer.alloc(0);
      let fragments = [];
      socket.on('data', chunk => {
        buf = Buffer.concat([buf, chunk]);
        while (buf.length >= 2) {
          let len = buf[1] & 0x7f, off = 2;
          if (len === 126) { len = buf.readUInt16BE(2); off = 4; }
          else if (len === 127) { len = Number(buf.readBigUInt64BE(2)); off = 10; }
          if (buf.length < off + len) break;
          const fin = (buf[0] & 0x80) !== 0;
          const payload = buf.subarray(off, off + len);
          buf = buf.subarray(off + len);
          fragments.push(payload);
          if (fin) {
            const full = Buffer.concat(fragments).toString();
            fragments = [];
            try {
              const msg = JSON.parse(full);
              if (msg.id && handlers[msg.id]) { handlers[msg.id](msg); delete handlers[msg.id]; }
            } catch (e) {}
          }
        }
      });
      resolve(ws);
    });
    req.on('error', reject);
    req.end();
  });
}

(async () => {
  const out = process.argv[2] || 'shot.png';
  let evalExpr = process.argv[3];
  // b64: oneki — ssh+powershell quoting zincirini bypass eder
  if (evalExpr && evalExpr.startsWith('b64:')) evalExpr = Buffer.from(evalExpr.slice(4), 'base64').toString('utf8');
  const targets = await new Promise((resolve, reject) => {
    http.get({ host: '127.0.0.1', port: 9222, path: '/json/list' }, res => {
      let d = '';
      res.on('data', c => d += c);
      res.on('end', () => resolve(JSON.parse(d)));
    }).on('error', reject);
  });
  const page = targets.find(t => t.type === 'page');
  if (!page) { console.error('sayfa yok'); process.exit(1); }
  const ws = await wsConnect(page.webSocketDebuggerUrl);
  let nid = 1;
  function cmd(method, params) {
    return new Promise(resolve => {
      const id = nid++;
      ws.handlers[id] = msg => resolve(msg.result);
      ws.send(JSON.stringify({ id, method, params: params || {} }));
    });
  }
  if (evalExpr) {
    const r = await cmd('Runtime.evaluate', { expression: evalExpr, returnByValue: true, awaitPromise: true });
    console.log('eval:', JSON.stringify(r && r.result ? r.result.value : null));
    await new Promise(r2 => setTimeout(r2, 800));
  }
  const shot = await cmd('Page.captureScreenshot', { format: 'png', fromSurface: process.argv.includes('--surface') });
  if (!shot || !shot.data) { console.error('screenshot alinamadi'); process.exit(1); }
  fs.writeFileSync(out, Buffer.from(shot.data, 'base64'));
  console.log('yazildi:', out);
  process.exit(0);
})().catch(e => { console.error('hata:', e.message); process.exit(1); });
