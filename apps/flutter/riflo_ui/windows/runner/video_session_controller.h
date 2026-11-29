#ifndef RUNNER_VIDEO_SESSION_CONTROLLER_H_
#define RUNNER_VIDEO_SESSION_CONTROLLER_H_

#include <atomic>
#include <condition_variable>
#include <cstdint>
#include <deque>
#include <memory>
#include <mutex>
#include <thread>
#include <vector>

#include <flutter/texture_registrar.h>

#include "hevc_decoder.h"

// Video oturum kontrolcusu — method channel (platform thread) ile MFT decode
// (worker thread) arasinda. macOS HevcVideoRenderer.swift'in Windows karsiligi;
// kanal protokolu ve istatistik anahtarlari birebir ayni.
//
// Model:
// - Platform thread'i frame'i kuyruga birakir ve derhal doner — decode pahali,
//   platform thread'i bloklanmaz (window message loop'u saglikli kalir).
// - Worker thread: bounded kuyruktan is alir, MFT ile decode eder, NV12'yi
//   RGBA'ya cevirir, front buffer'i degistirip textureFrameAvailable isaretler.
// - Kuyruk dolu ise frame dusurulur (drop sayaci) — dart tarafi depth
//   sinyalinden recovery'ye gecip keyframe ister; delta zinciri corrupt
//   oldugunda tek dogru recovery budur.
// - Reconfigure: dart bayragi ya da decoder yoklugu — worker decoder'i
//   yeniden kurar. MFT stream-change'i kendisi yonettigi icin yeniden
//   kurulum yalnizca param-set hash degisiminde (nadiren) olur.
class VideoSessionController {
 public:
  explicit VideoSessionController(flutter::TextureRegistrar* texture_registrar);
  ~VideoSessionController();

  VideoSessionController(const VideoSessionController&) = delete;
  VideoSessionController& operator=(const VideoSessionController&) = delete;

  // Texture'i register eder (ilk cagrida) ve id'yi dondurur.
  int64_t EnsureTextureRegistered();

  // Frame'i decode kuyruguna birakir. Donus: kuyruk derinligi (dart
  // backpressure sinyali). Kuyruk doluysa frame dusurulur ve sayac islenir.
  int EnqueueFrame(const uint8_t* data, size_t size, bool keyframe,
                   bool reconfigure, uint32_t seq);

  // Kumulatif sayaclar — macOS stats map'iyle ayni anahtarlar.
  struct Stats {
    int decoded = 0;
    int issued = 0;
    int configures = 0;
    int keyframes = 0;
    int drops = 0;
    int decode_errors = 0;
    int in_flight = 0;
    int avg_latency_us = 0;
    int width = 0;
    int height = 0;
  };
  Stats GetStats();

  // Oturum kapanisi: kuyruk bosaltilir, decoder yikilir, front buffer silinir.
  // Texture kaydi KORUNUR — sonraki oturum ayni id ile devam eder.
  void ShutdownSession();

 private:
  struct FrameJob {
    std::vector<uint8_t> data;
    bool keyframe = false;
    bool reconfigure = false;
    uint32_t seq = 0;
    int64_t enqueue_tick = 0;
  };

  void WorkerMain();
  void PublishFrame(const HevcMftDecoder::DecodedFrame& frame);
  const FlutterDesktopPixelBuffer* CopyPixelBuffer(size_t width, size_t height);

  flutter::TextureRegistrar* texture_registrar_;  // sahiplik bizde degil

  // Texture registration — variant objesi register sonrasi da yasamali
  // (engine callback'i icinden okur); uye olarak tutulur.
  std::unique_ptr<flutter::PixelBufferTexture> pixel_texture_;
  std::unique_ptr<flutter::TextureVariant> texture_variant_;
  int64_t texture_id_ = -1;

  std::thread worker_;
  std::mutex queue_mutex_;
  std::condition_variable queue_cv_;
  std::deque<FrameJob> queue_;
  bool worker_stop_ = false;

  // Front/back RGBA buffer'lar — conversion back'e yazar, swap mutex altinda.
  std::mutex frame_mutex_;
  FlutterDesktopPixelBuffer pixel_buffer_ = {};
  std::vector<uint8_t> front_rgba_;
  std::vector<uint8_t> back_rgba_;
  int frame_width_ = 0;
  int frame_height_ = 0;
  bool has_frame_ = false;

  // Sayaclar — worker thread yazar, stats okuma mutex altinda.
  mutable std::mutex stats_mutex_;
  Stats stats_;
  double latency_ema_us_ = 0.0;

  static constexpr size_t kMaxQueueDepth = 4;
};

// NV12 -> RGBA32 (R byte ilk — flutter windows pixel texture GL_RGBA kontrati).
// BT.709 limited range — 4:2:0 decode output type'i Windows MFT nominal range
// ve macOS BiPlanarVideoRange tarafinda video range'dir. Saf skaler —
// simd/multithread ve D3D11 shared texture upgrade yollari raporda; 1080p'de
// ~2-4ms/frame olcumu PC'de dogrulanacak.
void ConvertNv12ToRgba(const uint8_t* nv12, int width, int height,
                       uint8_t* rgba_out);

#endif  // RUNNER_VIDEO_SESSION_CONTROLLER_H_
