#!/bin/bash
# PC host motion throughput testi — deploy gerektirmez.
# 1) CDP pair_start + PIN oku  2) harness connect  3) webui'de fullscreen rAF
# animasyonu baslat (ekran surekli degisir)  4) harness frame rate olcum
set -u
SSH="ssh -i $HOME/.ssh/riflo-pc-test batuhan@192.168.1.146"

PIN=$($SSH "node -e \"fetch('http://localhost:9222/json/list').then(r=>r.json()).then(async(t)=>{const p=t.find(x=>x.type==='page');const ws=new WebSocket(p.webSocketDebuggerUrl);ws.onopen=async()=>{ws.send(JSON.stringify({id:1,method:'Runtime.evaluate',params:{expression:'sendCmd({cmd:\\\"pair_start\\\"});1',returnByValue:true}}));setTimeout(()=>{ws.send(JSON.stringify({id:2,method:'Runtime.evaluate',params:{expression:'document.getElementById(\\\"pair-code\\\").textContent',returnByValue:true}}))},3000)};ws.onmessage=(e)=>{const m=JSON.parse(e.data);if(m.id===2){console.log(m.result.result.value);process.exit(0)}}})\"" 2>/dev/null | tail -1)
echo "pin: $PIN"
[ ${#PIN} -ne 6 ] && { echo "FAIL: pin alinamadi"; exit 1; }
echo -n "$PIN" > /tmp/riflo-app-pin

# harness connect arka planda
RIFLO_CONNECT_PEER=afe70ae7 /Users/batuhanyuksel/Documents/riflo/apps/apple/RifloMac/.build/debug/RifloE2EHarness --connect > /tmp/motion-conn.log 2>&1 &
HPID=$!
sleep 12

# baseline fps (statik/animasyonsuz)
BASE=$(grep -oE "frames=[0-9]+" /tmp/motion-conn.log | tail -1)
echo "baseline: $BASE"

# motion injection: webui'de tam ekran rAF animasyonu — desktop surekli degisir
$SSH "node -e \"fetch('http://localhost:9222/json/list').then(r=>r.json()).then(async(t)=>{const p=t.find(x=>x.type==='page');const ws=new WebSocket(p.webSocketDebuggerUrl);ws.onopen=()=>{const expr='(function(){if(window.__motion)return\\\"already\\\";window.__motion=1;const d=document.createElement(\\\"div\\\");d.style=\\\"position:fixed;inset:0;z-index:99999;pointer-events:none;background:linear-gradient(90deg,#f00,#0f0,#00f,#f00);background-size:400% 100%;\\\";document.body.appendChild(d);let x=0;(function tick(){x=(x+4)%400;d.style.backgroundPosition=x+\\\"% 0\\\";requestAnimationFrame(tick)})();return\\\"started\\\"})()';ws.send(JSON.stringify({id:1,method:'Runtime.evaluate',params:{expression:expr,returnByValue:true}}))};ws.onmessage=(e)=>{const m=JSON.parse(e.data);if(m.id===1){console.log('motion:',m.result.result.value);process.exit(0)}}})\"" 2>/dev/null | tail -1

sleep 12
MOTION=$(grep -oE "frames=[0-9]+" /tmp/motion-conn.log | tail -3 | tr '\n' ' ')
echo "motion-counters: $MOTION"
kill $HPID 2>/dev/null
echo "--- cikti ---"
grep -E "tick|CONNECT" /tmp/motion-conn.log | tail -8
