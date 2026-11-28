#include "hevc_decoder.h"

#include <cstring>

#include <mferror.h>
#include <mfidl.h>

using Microsoft::WRL::ComPtr;

namespace {

constexpr uint32_t kDecodeOutputBufferSize = 16 * 1024 * 1024;

// IMFActivate uzerinden MFT dostu adi — teshis icin (kanitli rust portu).
// Kullanilmiyor ama ilk PC dogrulamasinda hangi decoder'in secildigini
// gormek icin hazir tutulur.

bool MakeDecodeType(REFGUID subtype, ComPtr<IMFMediaType>* out) {
  ComPtr<IMFMediaType> media_type;
  if (FAILED(MFCreateMediaType(&media_type))) {
    return false;
  }
  if (FAILED(media_type->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Video))) {
    return false;
  }
  if (FAILED(media_type->SetGUID(MF_MT_SUBTYPE, subtype))) {
    return false;
  }
  *out = media_type;
  return true;
}

}  // namespace

void LengthPrefixedToAnnexb(const uint8_t* data, size_t size,
                            std::vector<uint8_t>* out) {
  out->clear();
  out->reserve(size + 16);
  size_t cursor = 0;
  while (cursor + 4 <= size) {
    const uint32_t len = (static_cast<uint32_t>(data[cursor]) << 24) |
                         (static_cast<uint32_t>(data[cursor + 1]) << 16) |
                         (static_cast<uint32_t>(data[cursor + 2]) << 8) |
                         static_cast<uint32_t>(data[cursor + 3]);
    cursor += 4;
    if (len == 0 || cursor + len > size) {
      break;
    }
    out->push_back(0);
    out->push_back(0);
    out->push_back(0);
    out->push_back(1);
    out->insert(out->end(), data + cursor, data + cursor + len);
    cursor += len;
  }
}

HevcMftDecoder::HevcMftDecoder() = default;

HevcMftDecoder::~HevcMftDecoder() {
  if (transform_) {
    transform_->ProcessMessage(MFT_MESSAGE_COMMAND_FLUSH, 0);
    transform_.Reset();
  }
  output_sample_.Reset();
}

bool HevcMftDecoder::Initialize() {
  // COM ve MF init — worker thread'de ilk cagri. MFStartup refcount'ludur;
  // reconfigure'da degil yalniz kurulumda cagrilir. MFShutdown bilerek
  // cagrilmiyor: renderer process omru boyunca yasar, cikista OS temizler
  // (decode.rs de ayni modeli kullaniyor).
  if (FAILED(MFStartup(MF_VERSION, MFSTARTUP_NOSOCKET))) {
    return false;
  }

  const MFT_REGISTER_TYPE_INFO input_info = {MFMediaType_Video,
                                             MFVideoFormat_HEVC_ES};
  const MFT_REGISTER_TYPE_INFO output_info = {MFMediaType_Video,
                                              MFVideoFormat_NV12};

  IMFActivate** activates = nullptr;
  UINT32 count = 0;
  // donanim tercihli ama yazilim decoder'a da izin ver — HEVC inbox decoder
  // donanimsiz da calisir (decode.rs yorumu).
  HRESULT hr = MFTEnumEx(MFT_CATEGORY_VIDEO_DECODER, MFT_ENUM_FLAG_SYNCMFT,
                         &input_info, &output_info, &activates, &count);
  if (FAILED(hr) || activates == nullptr || count == 0) {
    return false;
  }

  bool built = false;
  for (UINT32 i = 0; i < count && !built; ++i) {
    ComPtr<IMFActivate> activate = activates[i];
    if (activate.Get() == nullptr) {
      continue;
    }
    ComPtr<IMFTransform> transform;
    if (FAILED(activate->ActivateObject(IID_PPV_ARGS(&transform)))) {
      continue;
    }
    if (ConfigureDecoder(transform)) {
      built = true;
    }
  }
  // Kullanilmayan activate'ler ve dizi bellegi serbest — MFEnumEx kontrati.
  for (UINT32 i = 0; i < count; ++i) {
    if (activates[i]) {
      activates[i]->Release();
    }
  }
  CoTaskMemFree(activates);
  return built;
}

bool HevcMftDecoder::ConfigureDecoder(ComPtr<IMFTransform> transform) {
  ComPtr<IMFMediaType> input_type;
  if (!MakeDecodeType(MFVideoFormat_HEVC_ES, &input_type)) {
    return false;
  }
  // Boyut bilinmiyor: input type minimal birakilir. decode.rs yorumu:
  // store HEVC decoder output type validasyonunda input frame size okur —
  // frame size bilinmedigi icin output type hic kurulmaz; ilk stream
  // change'de gercek boyutla kurulur.
  if (FAILED(transform->SetInputType(0, input_type.Get(), 0))) {
    return false;
  }
  // output type: decoder'in onerdigi ilk tip denenir — boyut bilinmeden
  // store HEVC decoder reddeder; bu durumda output type'siz devam edilir.
  ComPtr<IMFMediaType> output_type;
  if (SUCCEEDED(transform->GetOutputAvailableType(0, 0, &output_type)) &&
      output_type.Get() != nullptr) {
    transform->SetOutputType(0, output_type.Get(), 0);
  }

  ComPtr<IMFSample> output_sample;
  if (FAILED(MFCreateSample(&output_sample))) {
    return false;
  }

  // kanonik streaming baslatma — sync MFT'ler yok sayar, async icin zorunlu
  transform->ProcessMessage(MFT_MESSAGE_NOTIFY_BEGIN_STREAMING, 0);
  transform->ProcessMessage(MFT_MESSAGE_NOTIFY_START_OF_STREAM, 0);

  transform_ = transform;
  output_sample_ = output_sample;
  sample_size_ = 0;
  return true;
}

bool HevcMftDecoder::Decode(const uint8_t* data, size_t size,
                            int64_t timestamp_hns,
                            std::vector<DecodedFrame>* out_frames) {
  if (transform_.Get() == nullptr) {
    return false;
  }
  LengthPrefixedToAnnexb(data, size, &annexb_scratch_);
  if (annexb_scratch_.empty()) {
    return false;
  }

  ComPtr<IMFSample> input_sample;
  if (FAILED(MFCreateSample(&input_sample))) {
    return false;
  }
  ComPtr<IMFMediaBuffer> buffer;
  if (FAILED(MFCreateMemoryBuffer(static_cast<DWORD>(annexb_scratch_.size()),
                                  &buffer))) {
    return false;
  }
  {
    BYTE* lock_ptr = nullptr;
    DWORD max_len = 0;
    DWORD current_len = 0;
    if (FAILED(buffer->Lock(&lock_ptr, &max_len, &current_len))) {
      return false;
    }
    memcpy(lock_ptr, annexb_scratch_.data(), annexb_scratch_.size());
    buffer->SetCurrentLength(static_cast<DWORD>(annexb_scratch_.size()));
    buffer->Unlock();
  }
  if (FAILED(input_sample->AddBuffer(buffer.Get()))) {
    return false;
  }
  if (FAILED(input_sample->SetSampleTime(timestamp_hns))) {
    return false;
  }
  // kanitli kalip (MfEsDecode): duration ZORUNLU — yoksa decoder AU
  // sinirlarini bilemeyip input'u yutar, sonsuz NEED_MORE_INPUT.
  input_sample->SetSampleDuration(1);

  // decoder input'i kabul etmeyebilir (MF_E_NOTACCEPTING) — drain sonrasi retry
  HRESULT input_result = transform_->ProcessInput(0, input_sample.Get(), 0);
  if (FAILED(input_result)) {
    if (!DrainOutput(timestamp_hns, out_frames)) {
      return false;
    }
    if (FAILED(transform_->ProcessInput(0, input_sample.Get(), 0))) {
      return false;
    }
    return true;
  }
  // drain her frame'de GONDERILMEZ — decoder keyframe sonrasi referanslari
  // kaybeder ve P-frame'ler cozulemez (decode.rs yorumu). Burada yalnizca
  // output toplanir.
  return DrainOutput(timestamp_hns, out_frames);
}

bool HevcMftDecoder::RefreshOutputType() {
  for (DWORD index = 0; index < 16; ++index) {
    ComPtr<IMFMediaType> candidate;
    if (FAILED(transform_->GetOutputAvailableType(0, index, &candidate)) ||
        !candidate) {
      break;
    }
    GUID subtype;
    if (FAILED(candidate->GetGUID(MF_MT_SUBTYPE, &subtype))) {
      continue;
    }
    if (subtype != MFVideoFormat_NV12) {
      continue;
    }
    // sample size'i oku ve HEMEN dogru boyutlu buffer tak — kanitli kalip:
    // stream change sonrasi ilk ProcessOutput'a buffer hazir girer;
    // buffersiz sample'da decoder output uretmiyor.
    UINT32 size = 0;
    if (FAILED(candidate->GetUINT32(MF_MT_SAMPLE_SIZE, &size)) || size == 0) {
      size = kDecodeOutputBufferSize;
    }
    sample_size_ = size;
    output_sample_->RemoveAllBuffers();
    ComPtr<IMFMediaBuffer> buffer;
    if (SUCCEEDED(MFCreateMemoryBuffer(size, &buffer))) {
      output_sample_->AddBuffer(buffer.Get());
    }
    return SUCCEEDED(transform_->SetOutputType(0, candidate.Get(), 0));
  }
  return false;
}

bool HevcMftDecoder::DrainOutput(int64_t timestamp_hns,
                                 std::vector<DecodedFrame>* out_frames) {
  for (;;) {
    MFT_OUTPUT_DATA_BUFFER data = {};
    data.dwStreamID = 0;
    // Rust kanitli portun sahiplik semantigi: gecerken AddRef, donen ne
    // olursa olsun Release. MFT ayni sample'i yerinde kullanirsa eklenen
    // ref dengelenir; degistirirse replacement'in ref'i bizdedir ve yine
    // dengeli kapanir. pSample NULL donerse release atlanir.
    IMFSample* sample_in = output_sample_.Get();
    sample_in->AddRef();
    data.pSample = sample_in;
    DWORD status = 0;
    HRESULT result = transform_->ProcessOutput(0, 1, &data, &status);
    // Release HEMEN: continue/break yollari hic atlamasina izin vermez.
    // Okuma output_sample_ uzerinden yapiliyor (rust kanitli port ile ayni —
    // sync video decoder MFT'leri verilen sample'i yerinde kullanir).
    if (data.pSample) {
      data.pSample->Release();
      data.pSample = nullptr;
    }
    if (data.pEvents) {
      data.pEvents->Release();
    }
    if (FAILED(result)) {
      // MF_E_TRANSFORM_STREAM_CHANGE: decoder gercek boyutlari bitstream'den
      // ogrendi — output type yenilenip drain'e devam edilir. Bu olmazsa
      // boyut uyusmazliginda decoder hic kare uretmez.
      // decode.rs notu: windows crate sabiti 0xC00D6D61; bazi decoder'lar
      // 0xC00D36B1 donduruyor — ikisi de stream change olarak islenir.
      if (result == MF_E_TRANSFORM_STREAM_CHANGE ||
          result == static_cast<HRESULT>(0xC00D36B1)) {
        if (!RefreshOutputType()) {
          // refresh basarisiz — decode durur ama pipeline oli degil
        }
        continue;
      }
      // MF_E_TRANSFORM_NEED_MORE_INPUT (0xC00D6D72) normal akis — drain bitti.
      break;
    }

    DWORD total_length = 0;
    if (SUCCEEDED(output_sample_->GetTotalLength(&total_length)) &&
        total_length > 0) {
      ComPtr<IMFMediaBuffer> out_buffer;
      if (SUCCEEDED(output_sample_->GetBufferByIndex(0, &out_buffer)) &&
          out_buffer.Get() != nullptr) {
        uint32_t width = 0;
        uint32_t height = 0;
        OutputDimensions(&width, &height);

        DecodedFrame frame;
        frame.width = width;
        frame.height = height;
        frame.timestamp_hns = timestamp_hns;

        const size_t packed_len =
            static_cast<size_t>(width) * height * 3 / 2;
        bool copied_packed = false;
        if (width > 0 && height > 0) {
          // IMF2DBuffer: stride width'ten buyukse contiguous kopya padding'i
          // de alir — tightly-packed varsayimini bozar (karolu artifact'in
          // kokuydu). Lock2D pitch verir; satir satir sikistirilir.
          ComPtr<IMF2DBuffer> buffer2d;
          if (SUCCEEDED(out_buffer->QueryInterface(IID_PPV_ARGS(&buffer2d)))) {
            BYTE* scanline = nullptr;
            LONG pitch = 0;
            if (SUCCEEDED(buffer2d->Lock2D(&scanline, &pitch)) &&
              scanline != nullptr) {
              const size_t pitch_size = static_cast<size_t>(pitch);
              const size_t w = width;
              const size_t h = height;
              if (pitch_size >= w) {
                frame.nv12.resize(packed_len);
                for (size_t row = 0; row < h; ++row) {
                  memcpy(frame.nv12.data() + row * w,
                         scanline + row * pitch_size, w);
                }
                const BYTE* uv_src = scanline + pitch_size * h;
                uint8_t* uv_dst = frame.nv12.data() + w * h;
                for (size_t row = 0; row < h / 2; ++row) {
                  memcpy(uv_dst + row * w, uv_src + row * pitch_size, w);
                }
                copied_packed = true;
              }
              buffer2d->Unlock2D();
            }
          }
        }
        if (!copied_packed) {
          frame.nv12.resize(total_length);
          BYTE* lock_ptr = nullptr;
          if (SUCCEEDED(out_buffer->Lock(&lock_ptr, nullptr, nullptr))) {
            memcpy(frame.nv12.data(), lock_ptr, total_length);
            out_buffer->Unlock();
          }
        }
        if (!frame.nv12.empty()) {
          out_frames->push_back(std::move(frame));
        }
      }
    }

    // bir sonraki drain icin buffer'i sifirla — bilinen son sample size ile
    output_sample_->RemoveAllBuffers();
    const uint32_t size =
        sample_size_ > 0 ? sample_size_ : kDecodeOutputBufferSize;
    ComPtr<IMFMediaBuffer> fresh;
    if (FAILED(MFCreateMemoryBuffer(size, &fresh))) {
      return false;
    }
    if (FAILED(output_sample_->AddBuffer(fresh.Get()))) {
      return false;
    }
  }
  return true;
}

bool HevcMftDecoder::OutputDimensions(uint32_t* width, uint32_t* height) {
  ComPtr<IMFMediaType> output_type;
  if (FAILED(transform_->GetOutputCurrentType(0, &output_type)) ||
      output_type.Get() == nullptr) {
    return false;
  }
  UINT64 packed = 0;
  if (FAILED(output_type->GetUINT64(MF_MT_FRAME_SIZE, &packed))) {
    return false;
  }
  *width = static_cast<uint32_t>(packed >> 32);
  *height = static_cast<uint32_t>(packed & 0xFFFFFFFF);
  return true;
}
