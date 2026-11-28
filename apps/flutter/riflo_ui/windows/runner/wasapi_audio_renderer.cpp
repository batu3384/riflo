#include "wasapi_audio_renderer.h"

#include <windows.h>

#include <audioclient.h>
#include <mmdeviceapi.h>
#include <wrl/client.h>

#include <algorithm>
#include <chrono>
#include <cmath>

using Microsoft::WRL::ComPtr;

// WASAPI state'i — tum COM nesneleri yalnizca render thread'inde yasar.
struct WasapiAudioRenderer::WasapiState {
  ComPtr<IAudioClient> client;
  ComPtr<IAudioRenderClient> render;
  uint32_t buffer_frames = 0;
  uint32_t mix_rate = 48000;
  uint16_t mix_channels = 2;
};

namespace {

constexpr int64_t kBufferDurationReftimes = 1000000;  // 100ms — legacy parity

int16_t Clamp16(double v) {
  if (v > 32767.0) return 32767;
  if (v < -32768.0) return -32768;
  return static_cast<int16_t>(v);
}

}  // namespace

WasapiAudioRenderer::~WasapiAudioRenderer() {
  Shutdown();
}

bool WasapiAudioRenderer::EnsureStarted() {
  std::lock_guard<std::mutex> lock(mutex_);
  if (render_thread_.joinable()) {
    return true;
  }
  stop_render_ = false;
  render_thread_ = std::thread(&WasapiAudioRenderer::RenderMain, this);
  return true;
}

void WasapiAudioRenderer::WritePcm(const uint8_t* data, size_t bytes) {
  std::lock_guard<std::mutex> lock(mutex_);
  written_ += 1;
  const size_t sample_count = bytes / 2;
  for (size_t i = 0; i < sample_count; ++i) {
    if (count_ == kRingCapacitySamples) {
      read_pos_ = (read_pos_ + 1) % kRingCapacitySamples;
      count_ -= 1;
      dropped_overflow_ += 1;
    }
    // wire sozlesmesi little-endian i16 — byte birlestirme alignment/dogru
    // endianness garantisi verir (x86/arm64 zaten LE ama acik yazim tasininir).
    ring_[write_pos_] = static_cast<int16_t>(
        static_cast<uint16_t>(data[i * 2]) |
        static_cast<uint16_t>(data[i * 2 + 1]) << 8);
    write_pos_ = (write_pos_ + 1) % kRingCapacitySamples;
    count_ += 1;
  }
  // Latency sinirlama — macOS ile ayni yuksek-su/target politikasi.
  if (count_ > kHighWaterSamples) {
    const size_t excess = count_ - kTargetSamples;
    read_pos_ = (read_pos_ + excess) % kRingCapacitySamples;
    count_ -= excess;
    dropped_overflow_ += static_cast<int>(excess / 2);
  }
}

bool WasapiAudioRenderer::EnsureWasapiLocked() {
  // Yalnizca render thread'i cagirir; mutex gerektirmez — state thread-ozel.
  if (wasapi_ready_) {
    return true;
  }
  HRESULT hr = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
  if (FAILED(hr) && hr != RPC_E_CHANGED_MODE && hr != S_FALSE) {
    return false;
  }
  ComPtr<IMMDeviceEnumerator> enumerator;
  if (FAILED(CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr,
                              CLSCTX_ALL, IID_PPV_ARGS(&enumerator)))) {
    return false;
  }
  ComPtr<IMMDevice> device;
  if (FAILED(enumerator->GetDefaultAudioEndpoint(eRender, eConsole, &device))) {
    return false;
  }
  auto* state = new WasapiState();
  if (FAILED(device->Activate(
          __uuidof(IAudioClient), CLSCTX_ALL, nullptr,
          reinterpret_cast<void**>(state->client.GetAddressOf())))) {
    delete state;
    return false;
  }
  WAVEFORMATEX* mix = nullptr;
  if (FAILED(state->client->GetMixFormat(&mix)) || mix == nullptr) {
    delete state;
    return false;
  }
  state->mix_rate = mix->nSamplesPerSec;
  state->mix_channels = mix->nChannels;
  const WAVEFORMATEX mix_copy = *mix;
  CoTaskMemFree(mix);
  if (state->mix_channels == 0 || state->mix_rate == 0) {
    delete state;
    return false;
  }
  if (FAILED(state->client->Initialize(AUDCLNT_SHAREMODE_SHARED, 0,
                                       kBufferDurationReftimes, 0, &mix_copy,
                                       nullptr))) {
    delete state;
    return false;
  }
  if (FAILED(state->client->GetBufferSize(&state->buffer_frames))) {
    delete state;
    return false;
  }
  if (FAILED(state->client->GetService(
          IID_PPV_ARGS(&state->render)))) {
    delete state;
    return false;
  }
  if (FAILED(state->client->Start())) {
    delete state;
    return false;
  }
  wasapi_ = state;
  wasapi_ready_ = true;
  return true;
}

void WasapiAudioRenderer::RenderMain() {
  if (!EnsureWasapiLocked()) {
    return;
  }
  RenderLoopUnlocked();
  if (wasapi_ != nullptr) {
    wasapi_->client->Stop();
    delete wasapi_;
    wasapi_ = nullptr;
  }
  wasapi_ready_ = false;
  CoUninitialize();
}

void WasapiAudioRenderer::RenderLoopUnlocked() {
  const double ratio =
      static_cast<double>(kSampleRate) / static_cast<double>(wasapi_->mix_rate);
  for (;;) {
    {
      std::lock_guard<std::mutex> lock(mutex_);
      if (stop_render_) {
        break;
      }
    }
    std::this_thread::sleep_for(std::chrono::milliseconds(5));

    uint32_t padding = 0;
    if (FAILED(wasapi_->client->GetCurrentPadding(&padding))) {
      continue;
    }
    const uint32_t available = wasapi_->buffer_frames - padding;
    if (available == 0) {
      continue;
    }
    BYTE* out_bytes = nullptr;
    if (FAILED(wasapi_->render->GetBuffer(available, &out_bytes)) ||
        out_bytes == nullptr) {
      continue;
    }
    const int out_channels = wasapi_->mix_channels;
    float* out = reinterpret_cast<float*>(out_bytes);

    // Halka erisimi render turu boyunca kilitli — tur en fazla ~10ms ses
    // uretir; yazma tarafi 20ms'de bir mikrosaniye kilit tutar, contention
    // ihmal edilebilir.
    std::lock_guard<std::mutex> lock(mutex_);
    // Acliktan cikis ani: tur basinda veri varsa ilk kFadeFrames frame'e
    // lineer rampa uygulanir — macOS PcmAudioPlayer parity'si (click onleme).
    const bool resuming = starving_ && count_ >= static_cast<size_t>(kChannels);
    for (uint32_t frame = 0; frame < available; ++frame) {
      // Linear interpolasyon: input konumu src_pos_ (fractional, stereo
      // frame). 48k mix'te ratio==1 ve frac==0 — duz kopya yoluyla ayni maliyet.
      const size_t i0 = static_cast<size_t>(src_pos_);
      const double frac = src_pos_ - static_cast<double>(i0);
      double left = 0.0;
      double right = 0.0;
      bool have = false;
      // i0+1 interpolasyon icin de gerekli — ring derinligi yeterliyse veri var.
      if (count_ >= (i0 + 2) * static_cast<size_t>(kChannels) ||
          (frac == 0.0 &&
           count_ >= (i0 + 1) * static_cast<size_t>(kChannels))) {
        have = true;
        const size_t base0 =
            (read_pos_ + i0 * kChannels) % kRingCapacitySamples;
        const size_t base1 =
            (read_pos_ + (i0 + 1) * kChannels) % kRingCapacitySamples;
        const double l0 = ring_[base0];
        const double r0 = ring_[base0 + 1];
        const double l1 = ring_[base1];
        const double r1 = ring_[base1 + 1];
        left = l0 + (l1 - l0) * frac;
        right = r0 + (r1 - r0) * frac;
      }

      if (!have) {
        // Aclik: son output genliginden 2ms sonum, sonrasi sifir.
        // fade_pos instance state'inde tasinir — starvation buffer ortasinda
        // baslayip tur sinirlarini asabilir; boylece sonum hic ani sifira
        // dusmez (click yok).
        if (!starving_) {
          starving_ = true;
          underruns_ += 1;
          tail_left_ = last_out_left_;
          tail_right_ = last_out_right_;
          starve_fade_pos_ = 0;
        }
        double scale = 0.0;
        if (starve_fade_pos_ < kFadeFrames) {
          scale = static_cast<double>(kFadeFrames - starve_fade_pos_) /
                  static_cast<double>(kFadeFrames);
          starve_fade_pos_ += 1;
        }
        left = tail_left_ * scale;
        right = tail_right_ * scale;
      } else if (resuming && frame < static_cast<uint32_t>(kFadeFrames)) {
        // Acliktan cikis rampasi — ilk 2ms lineer fade-in.
        const double scale = static_cast<double>(frame + 1) /
                             static_cast<double>(kFadeFrames);
        left *= scale;
        right *= scale;
      }
      if (have) {
        starving_ = false;
      }

      last_out_left_ = left;
      last_out_right_ = right;
      // Kanal eslemesi — legacy stereo_channel_sample parity'si:
      // mono stereo ortalamasi, stereo+ L/R ilk iki kanal, kalan sessiz.
      for (int ch = 0; ch < out_channels; ++ch) {
        double sample = 0.0;
        if (out_channels == 1) {
          sample = (left + right) * 0.5;
        } else if (ch == 0) {
          sample = left;
        } else if (ch == 1) {
          sample = right;
        }
        out[frame * out_channels + ch] =
            static_cast<float>(sample / 32768.0);
      }

      src_pos_ += ratio;
    }

    // Tuketilen tam input frame'leri halkadan dus.
    const size_t consumed = static_cast<size_t>(src_pos_);
    if (consumed > 0) {
      const size_t consumed_samples =
          std::min(consumed * static_cast<size_t>(kChannels), count_);
      read_pos_ = (read_pos_ + consumed_samples) % kRingCapacitySamples;
      count_ -= consumed_samples;
      src_pos_ -= static_cast<double>(consumed_samples / kChannels);
      if (count_ == 0) {
        src_pos_ = 0.0;
      }
    }
    played_ += 1;
    wasapi_->render->ReleaseBuffer(available, 0);
  }
}

WasapiAudioRenderer::Stats WasapiAudioRenderer::GetStats() {
  std::lock_guard<std::mutex> lock(mutex_);
  Stats out;
  out.written = written_;
  out.played = played_;
  out.underruns = underruns_;
  out.dropped_overflow = dropped_overflow_;
  out.ring_ms = static_cast<int>(count_ / kChannels) * 1000 / kSampleRate;
  return out;
}

void WasapiAudioRenderer::Shutdown() {
  {
    std::lock_guard<std::mutex> lock(mutex_);
    if (!render_thread_.joinable()) {
      // Thread hic kurulmadi — yine de halka temizlensin.
      read_pos_ = 0;
      write_pos_ = 0;
      count_ = 0;
      starving_ = true;
      src_pos_ = 0.0;
      return;
    }
    stop_render_ = true;
  }
  render_thread_.join();
  std::lock_guard<std::mutex> lock(mutex_);
  read_pos_ = 0;
  write_pos_ = 0;
  count_ = 0;
  starving_ = true;
  src_pos_ = 0.0;
  tail_left_ = 0.0;
  tail_right_ = 0.0;
  starve_fade_pos_ = 0;
}
