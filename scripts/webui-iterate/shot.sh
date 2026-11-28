#!/bin/bash
# webui iterate: index.html + mock state → chrome headless screenshot
# kullanim: shot.sh <cikti.png> [demo|empty]
SRC=/Users/batuhanyuksel/Documents/riflo/crates/riflo-winapp/assets/webui/index.html
OUT=${1:-/tmp/webui-iterate/shot.png}
MODE=${2:-demo}
TMP=/tmp/webui-iterate/test.html

python3 - "$SRC" "$TMP" "$MODE" <<'PYEOF'
import sys
src, dst, mode = sys.argv[1], sys.argv[2], sys.argv[3]
s = open(src).read()
mock = ''
if mode == 'demo':
    mock = '''
<script>
// test mock — iterate harness enjekte eder, uretim kodunda yok
window.addEventListener('load', () => {
  setTimeout(() => {
    rifloUpdate({ peer_id: 'ab12cd34ef56' });
    rifloUpdate({ devices: [
      { peer_id: 'aaaa1111', name: 'BATU', platform: 'windows', online: true, trusted: false, lan: true },
      { peer_id: 'bbbb2222', name: 'riflo-e2e-adv', platform: 'macos', online: true, trusted: false, lan: true },
      { peer_id: 'cccc3333', name: 'Batuhan Mac mini', platform: 'macos', online: true, trusted: true, lan: true },
      { peer_id: 'dddd4444', name: 'iPad', platform: 'ios', online: false, trusted: true, lan: false },
    ]});
    if (new URLSearchParams(location.search).get('session')) {
      setTimeout(() => {
        openSession('cccc3333', 'Batuhan Mac mini');
        // fake video frame — canvas'i boyama
        const c = document.getElementById('video-canvas');
        c.width = 1280; c.height = 720;
        const ctx = c.getContext('2d');
        const g = ctx.createLinearGradient(0,0,1280,720);
        g.addColorStop(0,'#2a3a5a'); g.addColorStop(1,'#1a2a4a');
        ctx.fillStyle = g; ctx.fillRect(0,0,1280,720);
        ctx.fillStyle = '#8ab4f8'; ctx.font = '40px sans-serif';
        ctx.fillText('Uzak masaüstü', 100, 200);
        VideoPlayer.videoW = 1280; VideoPlayer.videoH = 720;
        VideoPlayer.running = true;
        document.getElementById('session-status').style.display = 'none';
        if (window.layoutVideo) layoutVideo();
      }, 350);
    }
    const pg = new URLSearchParams(location.search).get('page');
    if (pg) setTimeout(() => { const nav = document.querySelector('[data-section="' + pg + '"]') || document.querySelectorAll('.nav-item'); if (nav && nav.click) nav.click(); }, 200);
  }, 300);
});
</script>
'''
s = s.replace('</body>', mock + '</body>')
open(dst, 'w').write(s)
PYEOF

"/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" \
  --headless --disable-gpu --hide-scrollbars \
  --window-size=1234,866 --virtual-time-budget=3000 --screenshot="$OUT" \
  "file://$TMP?page=${3:-}&session=${4:-}" 2>/dev/null
echo "shot: $OUT ($(stat -f%z "$OUT" 2>/dev/null) bytes)"
