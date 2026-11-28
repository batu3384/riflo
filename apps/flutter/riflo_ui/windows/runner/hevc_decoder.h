#ifndef RUNNER_HEVC_DECODER_H_
#define RUNNER_HEVC_DECODER_H_

#include <cstdint>
#include <memory>
#include <string>
#include <vector>

#include <windows.h>
#include <mfapi.h>
#include <mftransform.h>
#include <wrl.h>

// MFT tabanli HEVC decoder — crates/riflo-host-win/src/decode.rs'in PC'de
// KANITLANMIS mantiginin birebir C++ portu.
//
// Girdi wire formati length-prefixed (hvcc tarzi) — annexb DEGIL. Ancak
// Windows native MFT decoder (MFVideoFormat_HEVC_ES input subtype) start-code
// delimited byte-stream ister: mfttest ile PC'de kanitlanan tek calisan yol,
// length-prefixed input'un MFT'ye verilmeden once annexb'ye cevrilmesidir.
// (Webview/WebCodecs tarafindaki "annexb yutuluyor" bulgusu Chromium'un kendi
// plumbing'ine ozguydi; native MFT input formati MF dokumaninda byte-stream
// olarak tanimli — iki katman karistirilmamali.)
//
// Cikti tightly-packed NV12 CPU buffer + boyutlar.
class HevcMftDecoder {
 public:
  HevcMftDecoder();
  ~HevcMftDecoder();

  HevcMftDecoder(const HevcMftDecoder&) = delete;
  HevcMftDecoder& operator=(const HevcMftDecoder&) = delete;

  // Decoder'i kurar: donanim tercihli enum, sync MFT, streaming mesajlari.
  // Store HEVC decoder output type olmadan input islemedigi icin kanitli
  // nominal 640x480 type ile baslatilir; ilk MF_E_TRANSFORM_STREAM_CHANGE'de
  // gercek boyutla output type kurulur.
  // MFStartup burada cagrilir (refcount'lu, coklu cagri guvenli).
  bool Initialize();

  bool is_initialized() const { return transform_.Get() != nullptr; }

  struct DecodedFrame {
    std::vector<uint8_t> nv12;
    uint32_t width = 0;
    uint32_t height = 0;
    int64_t timestamp_hns = 0;
  };

  // Bir access unit'i (length-prefixed wire) decode eder; hazir frame'leri
  // dondurur — decoder gecikmesi yuzunden bos olabilir.
  // Hata durumunda false doner.
  bool Decode(const uint8_t* data, size_t size, int64_t timestamp_hns,
              std::vector<DecodedFrame>* out_frames);

 private:
  bool ConfigureDecoder(Microsoft::WRL::ComPtr<IMFTransform> transform);
  bool RefreshOutputType();
  bool DrainOutput(int64_t timestamp_hns, std::vector<DecodedFrame>* out_frames);
  bool OutputDimensions(uint32_t* width, uint32_t* height);

  Microsoft::WRL::ComPtr<IMFTransform> transform_;
  Microsoft::WRL::ComPtr<IMFSample> output_sample_;
  uint32_t sample_size_ = 0;

  // Input buffer icin geri kullanilan scratch — length-prefixed -> annexb
  // donusumu her frame'de alloc yapmak yerine buyur.
  std::vector<uint8_t> annexb_scratch_;
};

// Length-prefixed NAL dizisini annexb start-code'lu hale cevirir.
// Wire formati: her NAL oncesinde 4 bayt big-endian uzunluk.
// Bozuk/truncated suffix'te durur — o ana kadarki gecerli NAL'lar cevrilir.
// wire.rs'deki length_prefixed_to_annexb portu.
void LengthPrefixedToAnnexb(const uint8_t* data, size_t size,
                            std::vector<uint8_t>* out);

// İlk PC dogrulamasinin sinirli teshis logu — method-channel istatistikleri
// dart tarafinda decodeErrors'i disa acmadigi icin native hata ayiklama tek
// guvenilir kanal. Per-frame degil yalnizca sinirli kurulum/hata olaylari.
void NativeVideoLog(const std::string& line);

#endif  // RUNNER_HEVC_DECODER_H_
