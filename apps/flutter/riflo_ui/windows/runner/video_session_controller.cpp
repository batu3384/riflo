#include "video_session_controller.h"

#include <chrono>

namespace {

int64_t NowTicks() {
  return std::chrono::duration_cast<std::chrono::microseconds>(
             std::chrono::steady_clock::now().time_since_epoch())
      .count();
}

__forceinline uint8_t Clamp8(int v) {
  return static_cast<uint8_t>(v < 0 ? 0 : (v > 255 ? 255 : v));
}

}  // namespace

void ConvertNv12ToRgbaRows(const uint8_t* nv12, int width, int height,
                           int row_begin, int row_end, uint8_t* rgba_out) {
  const uint8_t* y_plane = nv12;
  const uint8_t* uv_plane = nv12 + static_cast<size_t>(width) * height;
  for (int row = row_begin; row < row_end; ++row) {
    const uint8_t* y_px = y_plane + static_cast<size_t>(row) * width;
    const uint8_t* uv_px = uv_plane + static_cast<size_t>(row / 2) * width;
    uint8_t* out_px = rgba_out + static_cast<size_t>(row) * width * 4;
    for (int col = 0; col < width; ++col) {
      // BT.709 FULL range NV12 -> RGB, 8-bit fixed point (<<8). Wire formati
      // full-range'dir: macOS host capture'i BiPlanarFullRange uretir ve
      // encoder yeniden olceklemeden gecirir (riflo-host-win render.rs de
      // full-range varsayimiyla cizer — "limited varsayimi renkleri soluk/kayik
      // gosteriyordu" dersi). Limited-range expansion (y-16, 255/219) full-range
      // akista siyahlanlari ezer, beyazlari klipler ve chroma'i oversature eder.
      // 403/48/120/475 katsayilari BT.709 full-range matrisidir:
      // r = y + 1.5748v, g = y - 0.1873u - 0.4681v, b = y + 1.8556u.
      // Bilinen borc: Windows host VideoProcessor ciktisinin nominal range'i
      // dogrulanmadi; wire canonicalization (host tarafinda normalize) ayri
      // bir wave'de yapilacak — ledger'a bak.
      const int y = static_cast<int>(*y_px++);
      const int d = static_cast<int>(uv_px[0]) - 128;
      const int e = static_cast<int>(uv_px[1]) - 128;
      if ((col & 1) != 0) {
        uv_px += 2;
      }
      const int r = (256 * y + 403 * e + 128) >> 8;
      const int g = (256 * y - 48 * d - 120 * e + 128) >> 8;
      const int b = (256 * y + 475 * d + 128) >> 8;
      out_px[0] = Clamp8(r);
      out_px[1] = Clamp8(g);
      out_px[2] = Clamp8(b);
      out_px[3] = 255;
      out_px += 4;
    }
  }
}

void ConvertNv12ToRgba(const uint8_t* nv12, int width, int height,
                       uint8_t* rgba_out) {
  // 1280x720 debug skaler donusum tek cekirdekte input fps'in cok altinda
  // kaliyordu; satir bantlari disjoint oldugundan kisa omurlu worker'larla
  // bolunur. 4 bant i5-10300H'in fiziksel cekirdek sayisini asmadan MFT
  // worker'in 60fps beslemesine yeterli headroom birakir.
  constexpr int kBands = 4;
  if (height < kBands * 8) {
    ConvertNv12ToRgbaRows(nv12, width, height, 0, height, rgba_out);
    return;
  }
  const int rows_per_band = (height + kBands - 1) / kBands;
  std::thread workers[kBands - 1];
  for (int band = 1; band < kBands; ++band) {
    const int begin = band * rows_per_band;
    const int end = (begin + rows_per_band < height) ? begin + rows_per_band : height;
    if (begin >= end) {
      continue;
    }
    workers[band - 1] = std::thread(ConvertNv12ToRgbaRows, nv12, width, height,
                                    begin, end, rgba_out);
  }
  const int first_end = rows_per_band < height ? rows_per_band : height;
  ConvertNv12ToRgbaRows(nv12, width, height, 0, first_end, rgba_out);
  for (auto& worker : workers) {
    if (worker.joinable()) {
      worker.join();
    }
  }
}

VideoSessionController::VideoSessionController(
    flutter::TextureRegistrar* texture_registrar)
    : texture_registrar_(texture_registrar) {
  worker_ = std::thread(&VideoSessionController::WorkerMain, this);
}

VideoSessionController::~VideoSessionController() {
  {
    std::lock_guard<std::mutex> lock(queue_mutex_);
    worker_stop_ = true;
  }
  queue_cv_.notify_all();
  if (worker_.joinable()) {
    worker_.join();
  }
  if (texture_id_ >= 0) {
    texture_registrar_->UnregisterTexture(texture_id_);
    texture_id_ = -1;
  }
}

int64_t VideoSessionController::EnsureTextureRegistered() {
  if (texture_id_ < 0) {
    // Engine run sonrasi cagrildigi varsayimi — dart ancak ui hazir olunca
    // init gonderir; lazy register macOS tarafiyla ayni model.
    pixel_texture_ = std::make_unique<flutter::PixelBufferTexture>(
        [this](size_t width, size_t height) {
          return this->CopyPixelBuffer(width, height);
        });
    texture_variant_ =
        std::make_unique<flutter::TextureVariant>(*pixel_texture_);
    texture_id_ = texture_registrar_->RegisterTexture(texture_variant_.get());
  }
  return texture_id_;
}

int VideoSessionController::EnqueueFrame(const uint8_t* data, size_t size,
                                         bool keyframe, bool reconfigure,
                                         uint32_t seq) {
  int depth = 0;
  bool dropped = false;
  {
    std::lock_guard<std::mutex> lock(queue_mutex_);
    if (queue_.size() >= kMaxQueueDepth) {
      dropped = true;
      depth = static_cast<int>(queue_.size());
    } else {
      FrameJob job;
      job.data.assign(data, data + size);
      job.keyframe = keyframe;
      job.reconfigure = reconfigure;
      job.seq = seq;
      job.enqueue_tick = NowTicks();
      queue_.push_back(std::move(job));
      depth = static_cast<int>(queue_.size());
    }
  }
  // Kilit ic ice gecmesi yok — queue/stats hicbir zaman ayni anda tutulmaz
  // (AB-BA deadlock onlemi: GetStats de ayni kurala uyar).
  queue_cv_.notify_one();
  {
    std::lock_guard<std::mutex> stats_lock(stats_mutex_);
    if (dropped) {
      stats_.drops++;
    } else {
      stats_.issued++;
      if (keyframe) {
        stats_.keyframes++;
      }
    }
  }
  return depth;
}

void VideoSessionController::WorkerMain() {
  // MFT decode COM ister — worker thread'de init sart (decode.rs ayni tuzagi
  // belgeliyor: CoInitializeEx thread'de yoksa sessiz hata).
  CoInitializeEx(nullptr, COINIT_MULTITHREADED);

  std::unique_ptr<HevcMftDecoder> decoder;
  for (;;) {
    FrameJob job;
    {
      std::unique_lock<std::mutex> lock(queue_mutex_);
      queue_cv_.wait(lock, [this] { return worker_stop_ || !queue_.empty(); });
      if (worker_stop_ && queue_.empty()) {
        break;
      }
      job = std::move(queue_.front());
      queue_.pop_front();
    }

    // Reconfigure: decoder yoksa ya da dart param-set degisimi bildirdiyse
    // yeniden kurulur. MFT stream-change'i kendisi yonetir — yeniden kurulum
    // pahali degil ama nadiren olmali; dart hash kontrolu bunu garanti eder.
    if (!decoder || job.reconfigure) {
      decoder = std::make_unique<HevcMftDecoder>();
      if (!decoder->Initialize()) {
        decoder.reset();
        std::lock_guard<std::mutex> stats_lock(stats_mutex_);
        stats_.decode_errors++;
        continue;
      }
      {
        std::lock_guard<std::mutex> stats_lock(stats_mutex_);
        stats_.configures++;
      }
    }

    const int64_t start = NowTicks();
    std::vector<HevcMftDecoder::DecodedFrame> frames;
    // timestamp hns: seq tabanli monotonic deger — 100ns birimi. Gercek fps
    // bilinmediginden seq * 166666 (60fps hns) interpolation'i; decoder yalniz
    // ordering icin kullaniyor.
    const int64_t timestamp_hns = static_cast<int64_t>(job.seq) * 166666;
    const bool ok = decoder->Decode(job.data.data(), job.data.size(),
                                    timestamp_hns, &frames);
    const int64_t elapsed = NowTicks() - start;
    {
      std::lock_guard<std::mutex> stats_lock(stats_mutex_);
      if (!ok) {
        stats_.decode_errors++;
      } else {
        // latency EMA alpha 1/8 — macOS ile ayni seri
        if (latency_ema_us_ == 0.0) {
          latency_ema_us_ = static_cast<double>(elapsed);
        } else {
          latency_ema_us_ += (static_cast<double>(elapsed) - latency_ema_us_) / 8.0;
        }
        stats_.avg_latency_us = static_cast<int>(latency_ema_us_);
      }
    }
    for (auto& frame : frames) {
      PublishFrame(frame);
      std::lock_guard<std::mutex> stats_lock(stats_mutex_);
      stats_.decoded++;
    }
  }
  CoUninitialize();
}

void VideoSessionController::PublishFrame(
    const HevcMftDecoder::DecodedFrame& frame) {
  const int width = static_cast<int>(frame.width);
  const int height = static_cast<int>(frame.height);
  if (width <= 0 || height <= 0) {
    return;
  }
  const size_t rgba_size = static_cast<size_t>(width) * height * 4;
  if (back_rgba_.size() != rgba_size) {
    back_rgba_.resize(rgba_size);
  }
  ConvertNv12ToRgba(frame.nv12.data(), width, height, back_rgba_.data());
  {
    std::lock_guard<std::mutex> lock(frame_mutex_);
    std::swap(front_rgba_, back_rgba_);
    frame_width_ = width;
    frame_height_ = height;
    has_frame_ = true;
  }
  {
    std::lock_guard<std::mutex> stats_lock(stats_mutex_);
    stats_.width = width;
    stats_.height = height;
  }
  if (texture_id_ >= 0) {
    texture_registrar_->MarkTextureFrameAvailable(texture_id_);
  }
}

const FlutterDesktopPixelBuffer* VideoSessionController::CopyPixelBuffer(
    size_t width, size_t height) {
  // Raster thread'den cagrilir; engine copy'i senkron bu callback icinde yapar
  // (TexImage2D) — buffer'in callback suresince stabil olmasi yeterli,
  // mutex bunu garanti eder. pixel_buffer struct'i uye — adres stabilitesi
  // icin thread_local degil member kullanilir.
  std::lock_guard<std::mutex> lock(frame_mutex_);
  if (!has_frame_ || front_rgba_.empty()) {
    return nullptr;
  }
  pixel_buffer_.buffer = front_rgba_.data();
  pixel_buffer_.width = static_cast<size_t>(frame_width_);
  pixel_buffer_.height = static_cast<size_t>(frame_height_);
  pixel_buffer_.release_callback = nullptr;
  pixel_buffer_.release_context = nullptr;
  return &pixel_buffer_;
}

VideoSessionController::Stats VideoSessionController::GetStats() {
  Stats out;
  {
    std::lock_guard<std::mutex> stats_lock(stats_mutex_);
    out = stats_;
  }
  {
    std::lock_guard<std::mutex> queue_lock(queue_mutex_);
    out.in_flight = static_cast<int>(queue_.size());
  }
  return out;
}

void VideoSessionController::ShutdownSession() {
  {
    std::lock_guard<std::mutex> lock(queue_mutex_);
    queue_.clear();
  }
  {
    std::lock_guard<std::mutex> lock(frame_mutex_);
    front_rgba_.clear();
    back_rgba_.clear();
    has_frame_ = false;
    frame_width_ = 0;
    frame_height_ = 0;
  }
  // Decoder worker thread'e ait — burada yikamayiz. Worker bir sonraki
  // frame'de reconfigure gorurse yeniden kurar; yeni oturumun ilk keyframe'i
  // dart tarafinda her zaman reconfigure uretir (controller reset).
  {
    std::lock_guard<std::mutex> stats_lock(stats_mutex_);
    stats_.width = 0;
    stats_.height = 0;
    stats_.in_flight = 0;
  }
}
