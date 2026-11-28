// input->video roundtrip latency: scaling-invariant dikey gecis cizgisi.
// harness mouse x'in solunu parlak, sagini koyu encode eder; client canvas
// orta satirinda gecis fraction'ini okur. input gonderme ve readback ayni
// pc clock'unda — clock skew olculen degere girmez.
// kullanim: node cdp-latency.js [roundSayisi]
const http = require('http');
const crypto = require('crypto');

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
          if (payload.length < 126) header = Buffer.from([0x81, 0x80 | payload.length]);
          else { header = Buffer.alloc(4); header[0] = 0x81; header[1] = 0x80 | 126; header.writeUInt16BE(payload.length, 2); }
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

(async () => {
  const rounds = Number(process.argv[2] || 8);
  const targets = await httpJson('/json/list');
  const page = targets.find(t => t.type === 'page');
  if (!page) { console.error('sayfa yok'); process.exit(1); }
  const ws = await wsConnect(page.webSocketDebuggerUrl);
  let nid = 1;
  function ev(expr) {
    return new Promise(resolve => {
      const id = nid++;
      ws.handlers[id] = msg => resolve(msg.result && msg.result.result ? msg.result.result.value : undefined);
      ws.send(JSON.stringify({ id, method: 'Runtime.evaluate', params: { expression: expr, returnByValue: true, awaitPromise: true } }));
    });
  }

  // bagli degilse connect
  const st = JSON.parse(await ev('JSON.stringify({run:VideoPlayer.running, frames:VideoPlayer.frames})') || '{}');
  // aktif session varsa once kes — yanlis peer'a bagli olabiliriz
  if (st.run) {
    const cur = await ev(`(() => { const s = state.sessionPeer || (window._sessionPeer); return s || 'bilinmiyor'; })()`);
    console.log('aktif session peer:', cur);
    await ev(`(() => { const b = document.querySelector('[data-disconnect], .session-close, #btn-disconnect'); if (b) { b.click(); return 'kesildi'; } sendCmd({ cmd: 'disconnect' }); return 'cmd'; })()`);
    await new Promise(r => setTimeout(r, 2000));
    st.run = false;
  }
  if (!st.run) {
    // harness peer tercih edilir (roundtrip encoding yalnizca harness'ta var);
    // yoksa ilk online+trusted — production mac yanlis olcum uretir
    const HARNESS = '6c502cd3f23f99e3f8c65aba5026ec53a68b3c96aeca603ef57cbfda28f4681f';
    const peer = await ev(`(() => {
      const devs = Object.values(state.devices);
      const h = devs.find(d => d.peer_id === '${HARNESS}' && d.online);
      if (h) return h.trusted ? h.peer_id : 'harness-untrusted';
      const d = devs.find(x => x.online && x.trusted);
      return d ? d.peer_id : null;
    })()`);
    if (!peer) { console.error('online+trusted peer yok'); process.exit(1); }
    if (peer === 'harness-untrusted') { console.error('harness online ama trusted degil — once pair'); process.exit(1); }
    console.log('connect:', peer.slice(0, 8));
    await ev(`(() => { const c = document.querySelector('[data-connect^="${peer}"]'); if (!c) return 'yok'; c.click(); return 'ok'; })()`);
    await new Promise(r => setTimeout(r, 8000));
  }
  const st2 = JSON.parse(await ev('JSON.stringify({run:VideoPlayer.running, frames:VideoPlayer.frames, vw:VideoPlayer.videoW, vh:VideoPlayer.videoH})') || '{}');
  if (!st2.run || !st2.frames) { console.error('video akmiyor', st2); process.exit(1); }
  console.log('video aktif:', st2.vw + 'x' + st2.vh, 'frames=' + st2.frames);

  // readback helper'i sayfaya kur: orta satirda parlak->koyu gecis fraction'i
  await ev(`(() => {
    window._latRead = () => {
      const c = VideoPlayer.canvas;
      if (!c || !c.width) return null;
      const ctx = c.getContext('2d', { willReadFrequently: true });
      const row = Math.floor(c.height / 2);
      const img = ctx.getImageData(0, row, c.width, 1).data;
      // gecis: ilk konum x where r[x] < 100 ve r[x-1..x-4] > 150 — kenar bul
      let sum = 0;
      for (let x = 0; x < c.width; x++) sum += img[x * 4];
      const mean = sum / c.width;
      // iki seviyeli mi degil mi kontrol: mean ara degerde olmali
      for (let x = 8; x < c.width; x++) {
        if (img[x * 4] < mean && img[(x - 8) * 4] > mean) return x / c.width;
      }
      return -1; // tekduze — input henuz yansimadi
    };
    return 'ok';
  })()`);

  const results = [];
  for (let round = 0; round < rounds; round++) {
    // hedef fraction — kenarlardan uzak sec
    const target = 0.15 + (round % 5) * 0.17;
    const tx = Math.round(target * st2.vw);
    const ty = Math.round(st2.vh / 2);
    // input gonder + t0
    const r = await ev(`(() => {
      InputFwd.active = true;
      InputFwd.send({ kind: 'move', x: ${tx}, y: ${ty} });
      window._latT0 = performance.now();
      return 'sent';
    })()`);
    if (r !== 'sent') { console.log('round', round, 'input gonderilemedi:', r); continue; }
    // poll: 4ms interval, 2000ms timeout
    const res = await ev(`(async () => {
      const t0 = performance.now();
      while (performance.now() - t0 < 2000) {
        const f = window._latRead();
        if (f !== null && f >= 0 && Math.abs(f - ${target}) < 0.04) {
          return JSON.stringify({ lat: performance.now() - window._latT0, frac: f });
        }
        await new Promise(r2 => requestAnimationFrame(r2));
      }
      const lastF = window._latRead();
      return JSON.stringify({ timeout: true, lastFrac: lastF });
    })()`);
    const parsed = JSON.parse(res || '{}');
    if (parsed.lat !== undefined) {
      results.push(parsed.lat);
      console.log('round', round, 'lat=' + parsed.lat.toFixed(1) + 'ms frac=' + parsed.frac.toFixed(3));
    } else {
      console.log('round', round, 'TIMEOUT lastFrac=' + parsed.lastFrac);
    }
    await new Promise(r2 => setTimeout(r2, 150));
  }
  if (!results.length) { console.log('SONUC: hic olcum yok'); process.exit(1); }
  const avg = results.reduce((a, b) => a + b, 0) / results.length;
  console.log('SONUC: roundtrip ort=' + avg.toFixed(1) + 'ms min=' + Math.min(...results).toFixed(1) +
    ' max=' + Math.max(...results).toFixed(1) + ' n=' + results.length);
  process.exit(0);
})().catch(e => { console.error('hata:', e.message); process.exit(1); });
