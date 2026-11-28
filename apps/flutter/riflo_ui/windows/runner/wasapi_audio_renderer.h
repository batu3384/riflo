#ifndef RUNNER_WASAPI_AUDIO_RENDERER_H_
#define RUNNER_WASAPI_AUDIO_RENDERER_H_

#include <cstdint>
#include <mutex>
#include <thread>
#include <vector>

// PCM ses render katmani — `riflo/audio` kanalinin windows tarafi.
// macos/Runner/PcmAudioPlayer.swift ile ayni mimari ve tampon politikasi:
// dart method channel'dan iter (48kHz stereo interleaved i16, 20ms katlari),
// render thread donanim saatiyle halkadan ceker.
//
// Referans: crates/riflo-host-win/src/audio.rs WasapiRender — ayni mix-format
// float32 donusumu ve kanal eslemesi (mono ortalama, L/R ilk iki kanal).
// Fark: legacy push-modeldir (aranan yazar); burada donanim saati dart push
// hizindan bagimsiz oldugundan render thread + halka tampon zorunludur.
// Mix rate 48kHz degilse lineer interpolasyonla yeniden ornekleme yapilir —
// legacy'deki pitch-kaymasi shortcut'i bu entegrasyonda kaldirilmistir.
class WasapiAudioRenderer {
 public:
  WasapiAudioRenderer() = default;
  ~WasapiAudioRenderer();

  // Idempotent kurulum — render thread'i ilk cagrida baslatir.
  // Cikis aygiti yoksa false doner; dart tarafi sesi sessizce kapali sayar.
  bool EnsureStarted();

  // 20ms stereo chunk(lar)i halkaya yazar (method channel thread'i).
  void WritePcm(const uint8_t* data, size_t bytes);

  struct Stats {
    int written = 0;
    int played = 0;
    int underruns = 0;
    int dropped_overflow = 0;
    int ring_ms = 0;
  };
  Stats GetStats();

  // Oturum kapanisi — render thread durur, halka temizlenir.
  // Sayaclar video parity'si geregi kumulatif kalir.
  void Shutdown();

 private:
  // Halka tampon parametreleri — macOS tarafiyla birebir ayni sozlesme.
  static constexpr int kSampleRate = 48000;
  static constexpr int kChannels = 2;
  static constexpr size_t kRingCapacitySamples = 48000;  // 0.5sn interleaved
  static constexpr size_t kHighWaterSamples = 11520;     // 120ms
  static constexpr size_t kTargetSamples = 5760;         // 60ms
  static constexpr int kFadeFrames = 96;                 // ~2ms @48k

  void RenderMain();
  void RenderLoopUnlocked();
  bool EnsureWasapiLocked();

  std::mutex mutex_;
  // int16 interleaved halka tampon (input domaini, 48k stereo).
  std::vector<int16_t> ring_ = std::vector<int16_t>(kRingCapacitySamples, 0);
  size_t read_pos_ = 0;
  size_t write_pos_ = 0;
  size_t count_ = 0;

  bool starving_ = true;  // veri gelene kadar aclik — ilk veri fade-in'li girer
  double tail_left_ = 0.0;
  double tail_right_ = 0.0;
  int starve_fade_pos_ = 0;  // sonum rampasi tur sinirlarini asar — click yok

  int written_ = 0;
  int played_ = 0;
  int underruns_ = 0;
  int dropped_overflow_ = 0;

  std::thread render_thread_;
  bool stop_render_ = false;
  bool wasapi_ready_ = false;

  // WASAPI state'i yalnizca render thread'ine aittir — COM nesneleri
  // thread'ler arasi paylasilmaz (host.rs SendRender sozlesmesiyle ayni).
  struct WasapiState;
  WasapiState* wasapi_ = nullptr;  // render thread'i sahiplenir
  double src_pos_ = 0.0;           // input frame fractional okuma konumu
  double last_out_left_ = 0.0;
  double last_out_right_ = 0.0;
};

#endif  // RUNNER_WASAPI_AUDIO_RENDERER_H_
