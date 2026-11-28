# webui iterate harness

webui (crates/riflo-winapp/assets/webui/index.html) icin macOS'ta hizli
gorsel iterasyon: Chrome headless + mock state injection, PC deploy gerektirmez.

kullanim:
  shot.sh <cikti.png> [demo|empty] [sayfa] [session]

ornekler:
  shot.sh /tmp/lib.png demo                 # cihaz listesi, mock 4 cihaz
  shot.sh /tmp/settings.png demo settings   # ayarlar sayfasi
  shot.sh /tmp/session.png demo "" 1        # session view, fake video frame

notlar:
- mock data rifloUpdate() cagrilariyla inject edilir — rust backend yok
- platform degerleri kucuk harf: windows/macos/ios (rust std::env::consts::OS)
- chrome --virtual-time-budget animasyonlarin tamamlanmasini saglar
- macOS referansi: dist/Riflo.app -uitest-demo + screencapture -l <wid>
