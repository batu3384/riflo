//! MFT tabanlı HEVC decoder — donanım tercihli, yazılım fallback'li.
//! Girdi: wire formatı (length-prefixed NAL, AVCC benzeri) — Annex B'ye çevrilerek beslenir.
//! Çıktı: NV12 CPU buffer + boyutlar.

use windows::Win32::Media::MediaFoundation::{
    IMFMediaType, IMFSample, IMFTransform, MF_MT_FRAME_SIZE, MF_MT_MAJOR_TYPE, MF_MT_SUBTYPE,
    MF_VERSION, MFCreateMediaType, MFCreateMemoryBuffer, MFCreateSample, MFMediaType_Video,
    MFStartup, MFT_CATEGORY_VIDEO_DECODER, MFT_ENUM_FLAG, MFT_OUTPUT_DATA_BUFFER,
    MFT_REGISTER_TYPE_INFO, MFTEnumEx, MFVideoFormat_H264, MFVideoFormat_HEVC,
    MFVideoFormat_NV12,
};

use crate::wire::length_prefixed_to_annexb;
use crate::{HostError, Result};


/// IMFActivate üzerinden MFT dostu adı — teşhis için.
fn activate_name(
    activate: &windows::Win32::Media::MediaFoundation::IMFActivate,
) -> Option<String> {
    use windows::Win32::Media::MediaFoundation::MFT_FRIENDLY_NAME_Attribute;
    unsafe {
        let len = activate
            .GetStringLength(&MFT_FRIENDLY_NAME_Attribute)
            .ok()?;
        let mut buf = vec![0_u16; len as usize + 1];
        let mut out_len = 0_u32;
        activate
            .GetString(&MFT_FRIENDLY_NAME_Attribute, &mut buf, Some(&mut out_len))
            .ok()?;
        buf.truncate(out_len as usize);
        String::from_utf16(&buf).ok()
    }
}

const DECODE_OUTPUT_BUFFER_SIZE: u32 = 16 * 1024 * 1024;

/// Decoder codec seçimi — wire codec değerleriyle uyumlu.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum DecodeCodec {
    Hevc,
    H264,
}

impl DecodeCodec {
    /// riflo-protocol wire codec değeri: Hevc=1, H264=3
    pub fn from_wire(value: u8) -> Option<Self> {
        match value {
            1 => Some(Self::Hevc),
            3 => Some(Self::H264),
            _ => None,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DecodedFrame {
    pub nv12: Vec<u8>,
    pub width: u32,
    pub height: u32,
    pub timestamp_hns: i64,
}

pub struct MftDecoder {
    transform: IMFTransform,
    output_sample: IMFSample,
}


impl MftDecoder {
    pub fn new() -> Result<Self> {
        Self::with_codec(DecodeCodec::Hevc)
    }

    pub fn with_codec(codec: DecodeCodec) -> Result<Self> {
        // boyut bilinmeden — store HEVC decoder MF_MT_FRAME_SIZE istedigi icin
        // buyuk ihtimalle SetOutputType'da patlar; ilk karede with_codec_sized kullanilir
        Self::with_codec_sized(codec, 0, 0)
    }

    /// Decoder'ı gerçek çözünürlükle kurar — Microsoft HEVC/H264 decoder MFT'leri
    /// input/output media type'ta MF_MT_FRAME_SIZE olmadan SetOutputType'ta
    /// MF_E_ATTRIBUTENOTFOUND döndürüyor.
    pub fn with_codec_sized(codec: DecodeCodec, width: u32, height: u32) -> Result<Self> {
        unsafe {
            crate::audio::com_init()?;
            MFStartup(MF_VERSION, 0).map_err(|err| HostError::DeviceCreation(err.message()))?;
            let input_subtype = match codec {
                DecodeCodec::Hevc => MFVideoFormat_HEVC,
                DecodeCodec::H264 => MFVideoFormat_H264,
            };
            let input_info = MFT_REGISTER_TYPE_INFO {
                guidMajorType: MFMediaType_Video,
                guidSubtype: input_subtype,
            };
            let output_info = MFT_REGISTER_TYPE_INFO {
                guidMajorType: MFMediaType_Video,
                guidSubtype: MFVideoFormat_NV12,
            };
            // donanım tercihli ama yazılım decoder'a da izin ver — HEVC inbox decoder donanımsız da çalışır
            let mut activates: *mut Option<windows::Win32::Media::MediaFoundation::IMFActivate> =
                std::ptr::null_mut();
            let mut count = 0_u32;
            MFTEnumEx(
                MFT_CATEGORY_VIDEO_DECODER,
                MFT_ENUM_FLAG(1), // MFT_ENUM_FLAG_SYNCMFT — sync işlem modeli
                Some(&input_info),
                Some(&output_info),
                &mut activates,
                &mut count,
            )
            .map_err(|err| HostError::DeviceCreation(err.message()))?;
            if activates.is_null() || count == 0 {
                return Err(HostError::InvalidConfig("no decoder MFT available for codec"));
            }
            let activates_slice = std::slice::from_raw_parts_mut(activates, count as usize);
            let mut last_error = String::from("no decoder activation succeeded");
            let mut built = None;
            let mut tried_names = Vec::new();
            for activate in activates_slice.iter_mut() {
                let Some(activate) = activate.take() else {
                    continue;
                };
                let name = activate_name(&activate).unwrap_or_else(|| "?".into());
                match Self::try_activate(&activate, input_subtype, width, height) {
                    Ok(decoder) => {
                        built = Some(decoder);
                        break;
                    }
                    Err(err) => {
                        last_error = err.to_string();
                        tried_names.push(format!("{name}: {err}"));
                    }
                }
            }
            if built.is_none() && !tried_names.is_empty() {
                last_error = tried_names.join(" | ");
            }
            windows::Win32::System::Com::CoTaskMemFree(Some(activates.cast()));
            match built {
                Some(decoder) => Ok(decoder),
                None => Err(HostError::DeviceCreation(format!(
                    "decoder activation failed: {last_error}"
                ))),
            }
        }
    }

    unsafe fn try_activate(
        activate: &windows::Win32::Media::MediaFoundation::IMFActivate,
        input_subtype: windows::core::GUID,
        width: u32,
        height: u32,
    ) -> Result<Self> {
        unsafe {
            let transform: IMFTransform = activate
                .ActivateObject()
                .map_err(|err| HostError::DeviceCreation(format!("ActivateObject: {} ({:#x})", err.message(), err.code().0 as u32)))?;
            let input_type = make_decode_type(input_subtype)?;
            if width > 0 && height > 0 {
                let packed = ((width as u64) << 32) | height as u64;
                input_type
                    .SetUINT64(&MF_MT_FRAME_SIZE, packed)
                    .map_err(|err| HostError::DeviceCreation(format!("input frame size: {}", err.message())))?;
            }
            transform
                .SetInputType(0, &input_type, 0)
                .map_err(|err| HostError::DeviceCreation(format!("SetInputType: {} ({:#x})", err.message(), err.code().0 as u32)))?;
            // output type'ı decoder'ın kendi önerdiği tipten al — kendi frame size
            // ve interlace özniteliklerini taşır; el yapımı tip ATTRIBUTENOTFOUND'a takılıyor
            let mut output_type = None;
            for index in 0..16_u32 {
                match transform.GetOutputAvailableType(0, index) {
                    Ok(candidate) => {
                        if let Ok(subtype) = candidate.GetGUID(&MF_MT_SUBTYPE) {
                            if subtype == MFVideoFormat_NV12 {
                                output_type = Some(candidate);
                                break;
                            }
                        }
                    }
                    Err(_) => break,
                }
            }
            let output_type = match output_type {
                Some(t) => t,
                None => {
                    let handmade = make_decode_type(MFVideoFormat_NV12)?;
                    if width > 0 && height > 0 {
                        let packed = ((width as u64) << 32) | height as u64;
                        handmade
                            .SetUINT64(&MF_MT_FRAME_SIZE, packed)
                            .map_err(|err| HostError::DeviceCreation(format!("output frame size: {}", err.message())))?;
                    }
                    handmade
                }
            };
            transform
                .SetOutputType(0, &output_type, 0)
                .map_err(|err| HostError::DeviceCreation(format!("SetOutputType: {} ({:#x})", err.message(), err.code().0 as u32)))?;
            let output_sample =
                MFCreateSample().map_err(|err| HostError::DeviceCreation(err.message()))?;
            let buffer = MFCreateMemoryBuffer(DECODE_OUTPUT_BUFFER_SIZE)
                .map_err(|err| HostError::DeviceCreation(err.message()))?;
            output_sample
                .AddBuffer(&buffer)
                .map_err(|err| HostError::DeviceCreation(err.message()))?;
            Ok(Self {
                transform,
                output_sample,
            })
        }
    }

    /// Bir access unit'i decode eder; hazır frame'leri döndürür (boş olabilir — decoder gecikmesi).
    /// `access_unit` length-prefixed wire formatındadır.
    pub fn decode(&self, access_unit: &[u8], timestamp_hns: i64) -> Result<Vec<DecodedFrame>> {
        let annexb = length_prefixed_to_annexb(access_unit);
        if annexb.is_empty() {
            return Err(HostError::InvalidConfig("empty access unit"));
        }
        unsafe {
            let input_sample =
                MFCreateSample().map_err(|err| HostError::TextureCopy(err.message()))?;
            let buffer = MFCreateMemoryBuffer(annexb.len() as u32)
                .map_err(|err| HostError::TextureCopy(err.message()))?;
            {
                let mut lock: *mut u8 = std::ptr::null_mut();
                let mut max_len = 0_u32;
                let mut current_len = 0_u32;
                buffer
                    .Lock(&mut lock, Some(&mut max_len), Some(&mut current_len))
                    .map_err(|err| HostError::TextureCopy(err.message()))?;
                std::ptr::copy_nonoverlapping(annexb.as_ptr(), lock, annexb.len());
                buffer
                    .SetCurrentLength(annexb.len() as u32)
                    .map_err(|err| HostError::TextureCopy(err.message()))?;
                let _ = buffer.Unlock();
            }
            input_sample
                .AddBuffer(&buffer)
                .map_err(|err| HostError::TextureCopy(err.message()))?;
            input_sample
                .SetSampleTime(timestamp_hns)
                .map_err(|err| HostError::TextureCopy(err.message()))?;
            // decoder input'i kabul etmeyebilir (MF_E_NOTACCEPTING) — drain sonrası retry
            let input_result = self.transform.ProcessInput(0, &input_sample, 0);
            if input_result.is_err() {
                let drained = self.drain_output(timestamp_hns)?;
                self.transform
                    .ProcessInput(0, &input_sample, 0)
                    .map_err(|err| HostError::AcquireFailed(err.message()))?;
                return Ok(drained);
            }
            self.drain_output(timestamp_hns)
        }
    }


    /// Stream change sonrası output type'ı decoder'ın önerdiği NV12 tipiyle yeniler.
    fn refresh_output_type(&self) -> Result<()> {
        unsafe {
            for index in 0..16_u32 {
                match self.transform.GetOutputAvailableType(0, index) {
                    Ok(candidate) => {
                        if let Ok(subtype) = candidate.GetGUID(&MF_MT_SUBTYPE) {
                            if subtype == MFVideoFormat_NV12 {
                                return self
                                    .transform
                                    .SetOutputType(0, &candidate, 0)
                                    .map_err(|err| HostError::DeviceCreation(format!("refresh output: {}", err.message())));
                            }
                        }
                    }
                    Err(_) => break,
                }
            }
            crate::diag::dlog("decode: refresh — hic nv12 output type yok");
            Err(HostError::InvalidConfig("no nv12 output type after stream change"))
        }
    }

    fn drain_output(&self, timestamp_hns: i64) -> Result<Vec<DecodedFrame>> {
        unsafe {
            let mut frames = Vec::new();
            loop {
                let mut data = [MFT_OUTPUT_DATA_BUFFER {
                    dwStreamID: 0,
                    pSample: std::mem::ManuallyDrop::new(Some(self.output_sample.clone())),
                    dwStatus: 0,
                    pEvents: std::mem::ManuallyDrop::new(None),
                }];
                let mut status = 0_u32;
                let result = self.transform.ProcessOutput(0, &mut data, &mut status);
                let returned =
                    std::mem::replace(&mut data[0].pSample, std::mem::ManuallyDrop::new(None));
                drop(std::mem::ManuallyDrop::into_inner(returned));
                if let Err(err) = result {
                    // MF_E_TRANSFORM_STREAM_CHANGE (0xC00D36B5): decoder gerçek boyutları
                    // bitstream'den öğrendi — output type'ı yenile ve drain'e devam et.
                    // Bu olmazsa boyut uyuşmazlığında decoder hiç kare üretmez.
                    const MF_E_TRANSFORM_STREAM_CHANGE: i32 = 0xC00D36B5_u32 as i32;
                    // TYPE_NOT_SET (0xc00d36b1): store HEVC decoder stream change'i
                    // klasik kod yerine output type'i geçersizleştirerek bildiriyor —
                    // ikisi de aynı yenileme yoluna girer
                    const MF_E_TRANSFORM_TYPE_NOT_SET: i32 = 0xC00D36B1_u32 as i32;
                    if err.code().0 == MF_E_TRANSFORM_STREAM_CHANGE
                        || err.code().0 == MF_E_TRANSFORM_TYPE_NOT_SET
                    {
                        match self.refresh_output_type() {
                            Ok(()) => {
                                crate::diag::dlog("decode: stream change — output type yenilendi");
                                continue;
                            }
                            Err(e) => {
                                crate::diag::dlog(&format!("decode: stream change refresh HATA: {e}"));
                            }
                        }
                    }
                    crate::diag::dlog(&format!("decode: ProcessOutput cikis {:#x}", err.code().0 as u32));
                    break;
                }
                let total_length = self
                    .output_sample
                    .GetTotalLength()
                    .map_err(|err| HostError::TextureCopy(err.message()))?;
                if total_length > 0 {
                    let mut nv12 = vec![0_u8; total_length as usize];
                    let buffer = self
                        .output_sample
                        .GetBufferByIndex(0)
                        .map_err(|err| HostError::TextureCopy(err.message()))?;
                    let mut lock: *mut u8 = std::ptr::null_mut();
                    buffer
                        .Lock(&mut lock, None, None)
                        .map_err(|err| HostError::TextureCopy(err.message()))?;
                    std::ptr::copy_nonoverlapping(lock, nv12.as_mut_ptr(), nv12.len());
                    let _ = buffer.Unlock();
                    // boyutlar output type'tan okunur — decoder stream change sonrası günceller
                    let (width, height) = self.output_dimensions().unwrap_or((0, 0));
                    frames.push(DecodedFrame {
                        nv12,
                        width,
                        height,
                        timestamp_hns,
                    });
                }
                // bir sonraki drain için buffer'ı sıfırla
                let _ = self.output_sample.RemoveAllBuffers();
                let fresh = MFCreateMemoryBuffer(DECODE_OUTPUT_BUFFER_SIZE)
                    .map_err(|err| HostError::DeviceCreation(err.message()))?;
                self.output_sample
                    .AddBuffer(&fresh)
                    .map_err(|err| HostError::DeviceCreation(err.message()))?;
            }
            Ok(frames)
        }
    }

    fn output_dimensions(&self) -> Option<(u32, u32)> {
        unsafe {
            let output_type = self.transform.GetOutputCurrentType(0).ok()?;
            let packed = output_type.GetUINT64(&MF_MT_FRAME_SIZE).ok()?;
            let width = (packed >> 32) as u32;
            let height = packed as u32;
            Some((width, height))
        }
    }
}

fn make_decode_type(
    subtype: windows::core::GUID,
) -> Result<IMFMediaType> {
    unsafe {
        let media_type =
            MFCreateMediaType().map_err(|err| HostError::DeviceCreation(err.message()))?;
        media_type
            .SetGUID(&MF_MT_MAJOR_TYPE, &MFMediaType_Video)
            .map_err(|err| HostError::DeviceCreation(err.message()))?;
        media_type
            .SetGUID(&MF_MT_SUBTYPE, &subtype)
            .map_err(|err| HostError::DeviceCreation(err.message()))?;
        Ok(media_type)
    }
}

