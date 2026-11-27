//! MFT tabanlı HEVC decoder — donanım tercihli, yazılım fallback'li.
//! Girdi: wire formatı (length-prefixed NAL, AVCC benzeri) — Annex B'ye çevrilerek beslenir.
//! Çıktı: NV12 CPU buffer + boyutlar.

use windows::Win32::Media::MediaFoundation::{
    CLSID_MSH264DecoderMFT,
    IMFMediaType, IMFSample, IMFTransform, MF_E_TRANSFORM_STREAM_CHANGE, MF_MT_FRAME_RATE, MF_MT_FRAME_SIZE, MF_MT_ALL_SAMPLES_INDEPENDENT, MF_MT_DEFAULT_STRIDE,
    MF_MT_FIXED_SIZE_SAMPLES, MF_MT_INTERLACE_MODE, MF_MT_MAJOR_TYPE,
    MF_MT_PIXEL_ASPECT_RATIO, MF_MT_SAMPLE_SIZE, MF_MT_SUBTYPE, MF_MT_VIDEO_NOMINAL_RANGE,
    MF_VERSION, MFCreateMediaType, MFCreateMemoryBuffer, MFCreateSample, MFMediaType_Video,
    MFStartup, MFT_CATEGORY_VIDEO_DECODER, MFT_ENUM_FLAG, MFT_OUTPUT_DATA_BUFFER,
    MFT_REGISTER_TYPE_INFO, MFTEnumEx, MFVideoFormat_H264, MFVideoFormat_H264_ES,
    MFVideoFormat_HEVC, MFVideoFormat_HEVC_ES, MFVideoFormat_NV12,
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
    sample_size: std::sync::atomic::AtomicU32,
}

impl MftDecoder {
    /// teşhis/test erişimi — stream info sorgulamak için
    pub fn transform_for_test(&self) -> &IMFTransform {
        &self.transform
    }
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
        // H264: software inbox decoder doğrudan — mfttest ile decode'u kanıtlı tek yol
        if codec == DecodeCodec::H264 {
            unsafe {
                // CoCreateInstance COM init ister — thread'de yoksa sessizce basarisiz
                // olup enum fallback'e dusuyordu (hardware decoder farkli davraniyor)
                let _ = windows::Win32::System::Com::CoInitializeEx(
                    None,
                    windows::Win32::System::Com::COINIT_MULTITHREADED,
                );
                if let Ok(transform) =
                    windows::Win32::System::Com::CoCreateInstance(
                        &CLSID_MSH264DecoderMFT,
                        None,
                        windows::Win32::System::Com::CLSCTX_INPROC_SERVER,
                    )
                {
                    crate::diag::dlog("decode: h264 direct clsid aktivasyonu");
                    match Self::configure(transform, MFVideoFormat_H264_ES, width, height) {
                        Ok(this) => return Ok(this),
                        Err(e) => crate::diag::dlog(&format!("decode: h264 direct setup basarisiz ({e}) — enum fallback")),
                    }
                }
            }
        }
        unsafe {
            crate::audio::com_init()?;
            MFStartup(MF_VERSION, 0).map_err(|err| HostError::DeviceCreation(err.message()))?;
            let input_subtype = match codec {
                DecodeCodec::Hevc => MFVideoFormat_HEVC_ES,
                DecodeCodec::H264 => MFVideoFormat_H264_ES,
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
            Self::configure(transform, input_subtype, width, height)
        }
    }

    /// Transform'u input/output type ve streaming mesajlarıyla kurar.
    unsafe fn configure(
        transform: IMFTransform,
        input_subtype: windows::core::GUID,
        width: u32,
        height: u32,
    ) -> Result<Self> {
        unsafe {
            let input_type = make_decode_type(input_subtype)?;
            // input type: ES akışında minimal yeterli ama store HEVC decoder
            // SetOutputType validasyonunda input'un frame size'ini okuyor — boyut
            // biliniyorsa ekle (bilinmiyorsa eklenmez, output handmade type zaten
            // boyut gerektirdiği için bu yol yalnızca sized varyantta işler)
            if width > 0 && height > 0 && input_subtype == MFVideoFormat_HEVC_ES {
                // HEVC store decoder output type validasyonunda input frame size okur;
                // H264 inbox decoder ES akisinda minimal type ile kanitli calisiyor —
                // ekstra oznitelikler stream kabulunu bozabiliyor
                let packed = ((width as u64) << 32) | height as u64;
                let _ = input_type.SetUINT64(&MF_MT_FRAME_SIZE, packed);
                let rate = (60_u64 << 32) | 1;
                let _ = input_type.SetUINT64(&MF_MT_FRAME_RATE, rate);
                let _ = input_type.SetUINT32(&MF_MT_INTERLACE_MODE, 2);
                let par = (1_u64 << 32) | 1;
                let _ = input_type.SetUINT64(&MF_MT_PIXEL_ASPECT_RATIO, par);
            }
            transform
                .SetInputType(0, &input_type, 0)
                .map_err(|err| HostError::DeviceCreation(format!("SetInputType: {} ({:#x})", err.message(), err.code().0 as u32)))?;
            // output type: decoder'ın önerdiği ilk tip denenir — H264 inbox kabul eder;
            // HEVC store decoder boyut bilinmeden reddeder (ATTRIBUTENOTFOUND), o durumda
            // output type'sız devam edilir — ilk stream change'de gerçek boyutla kurulur
            // output type stratejisi: önce decoder'ın önerisi, reddederse gerçek
            // boyutlu handmade NV12 — store HEVC decoder frame size OLMADAN hiçbir
            // output type'ı kabul etmiyor, output type OLMADAN da input işlemiyor
            let mut output_set = false;
            if let Ok(output_type) = transform.GetOutputAvailableType(0, 0) {
                output_set = transform.SetOutputType(0, &output_type, 0).is_ok();
            }
            if !output_set && width > 0 && height > 0 {
                let handmade = make_decode_type(MFVideoFormat_NV12)?;
                let packed = ((width as u64) << 32) | height as u64;
                handmade
                    .SetUINT64(&MF_MT_FRAME_SIZE, packed)
                    .map_err(|err| HostError::DeviceCreation(format!("output frame size: {}", err.message())))?;
                let rate = (60_u64 << 32) | 1;
                let _ = handmade.SetUINT64(&MF_MT_FRAME_RATE, rate);
                let _ = handmade.SetUINT32(&MF_MT_INTERLACE_MODE, 2);
                let par = (1_u64 << 32) | 1;
                let _ = handmade.SetUINT64(&MF_MT_PIXEL_ASPECT_RATIO, par);
                let _ = handmade.SetUINT32(&MF_MT_FIXED_SIZE_SAMPLES, 1);
                let _ = handmade.SetUINT32(&MF_MT_ALL_SAMPLES_INDEPENDENT, 1);
                let _ = handmade.SetUINT32(&MF_MT_SAMPLE_SIZE, width * height * 3 / 2);
                let _ = handmade.SetUINT32(&MF_MT_DEFAULT_STRIDE, width);
                // nominal range zorunlu — H264 available type dump'ında bulunan tek
                // eksik attribute buydu; HEVC store decoder yokluğunda ATTRIBUTENOTFOUND
                // veriyordu (1 = MFNominalRange_Normal/limited studio)
                let _ = handmade.SetUINT32(&MF_MT_VIDEO_NOMINAL_RANGE, 1);
                match transform.SetOutputType(0, &handmade, 0) {
                    Ok(()) => {
                        crate::diag::dlog("decode: handmade output type kabul edildi");
                        output_set = true;
                    }
                    Err(err) => {
                        crate::diag::dlog(&format!("decode: handmade output HATA {:#x}", err.code().0 as u32));
                    }
                }
            }
            let _ = output_set;
            // output sample buffersız başlar — stream change'de MF_MT_SAMPLE_SIZE
            // okunup tam boyutlu buffer eklenir (kanıtlı kalıp; büyük buffer bile
            // decoder'ın çıktı üretmesini engelleyebiliyor)
            let output_sample =
                MFCreateSample().map_err(|err| HostError::DeviceCreation(err.message()))?;

            // async mi? — store donanım/yazılım decoder'ları async olabilir; async MFT'ler
            // event modeli ister ama START_OF_STREAM sonrası polling çoğunda çalışır
            use windows::Win32::Media::MediaFoundation::{
                MF_TRANSFORM_ASYNC, MFT_MESSAGE_NOTIFY_BEGIN_STREAMING,
                MFT_MESSAGE_NOTIFY_START_OF_STREAM,
            };
            if let Ok(attrs) = transform.GetAttributes() {
                let async_flag = attrs.GetUINT32(&MF_TRANSFORM_ASYNC).unwrap_or(0);
                crate::diag::dlog(&format!("decode: transform async={async_flag}"));
            }
            // kanonik streaming başlatma — sync MFT'ler yok sayar, async için zorunlu
            let _ = transform.ProcessMessage(MFT_MESSAGE_NOTIFY_BEGIN_STREAMING, 0);
            let _ = transform.ProcessMessage(MFT_MESSAGE_NOTIFY_START_OF_STREAM, 0);

            Ok(Self {
                transform,
                output_sample,
                sample_size: std::sync::atomic::AtomicU32::new(0),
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
            // kanıtlı kalıp (MfEsDecode): duration ZORUNLU — yoksa decoder AU
            // sınırlarını bilemeyip input'u yutar, sonsuz NEED_MORE_INPUT
            let _ = input_sample.SetSampleDuration(1);
            // decoder input'i kabul etmeyebilir (MF_E_NOTACCEPTING) — drain sonrası retry
            let input_result = self.transform.ProcessInput(0, &input_sample, 0);
            if input_result.is_err() {
                let drained = self.drain_output(timestamp_hns)?;
                self.transform
                    .ProcessInput(0, &input_sample, 0)
                    .map_err(|err| HostError::AcquireFailed(err.message()))?;
                return Ok(drained);
            }
            // drain her frame'de GONDERILMEZ — decoder keyframe sonrasi referanslari
            // kaybeder ve P-frame'ler cozulemez (yalnizca keyframe output veriyordu).
            // stream sonunda bir kez gonderilir; burada yalnizca output toplanir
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
                                // sample size'i oku ve HEMEN dogru boyutlu buffer tak —
                                // kanitli kalip (MfEsDecode): stream change sonrasi ilk
                                // ProcessOutput'a buffer hazir girer; buffersiz sample'da
                                // decoder output uretmiyor (E_FAIL / NEED_MORE_INPUT)
                                let mut sz = candidate.GetUINT32(&MF_MT_SAMPLE_SIZE).unwrap_or(0);
                                if sz == 0 {
                                    sz = DECODE_OUTPUT_BUFFER_SIZE;
                                }
                                self.sample_size
                                    .store(sz, std::sync::atomic::Ordering::Relaxed);
                                let _ = self.output_sample.RemoveAllBuffers();
                                if let Ok(buf) = MFCreateMemoryBuffer(sz) {
                                    let _ = self.output_sample.AddBuffer(&buf);
                                }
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
                    // windows crate sabiti: MF_E_TRANSFORM_STREAM_CHANGE = 0xC00D6D61
                    // (0xC00D36B5 yanlış — o kod başka bir hata; stream change hiç
                    // yakalanamıyordu, decoder sonsuz NEED_MORE_INPUT'ta kalıyordu)
                    if err.code() == MF_E_TRANSFORM_STREAM_CHANGE
                        || err.code().0 == 0xC00D36B1_u32 as i32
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
                    let buffer = self
                        .output_sample
                        .GetBufferByIndex(0)
                        .map_err(|err| HostError::TextureCopy(err.message()))?;
                    // MFT output IMF2DBuffer: stride width'ten buyukse contiguous kopya
                    // padding'i de alir — renderer tightly-packed varsayinca karolu artifact
                    // cikiyordu. Lock2D pitch verir; satir satir sikistir.
                    let (dw, dh) = self.output_dimensions().unwrap_or((0, 0));
                    let packed_len = (dw * dh * 3 / 2) as usize;
                    let mut nv12 = vec![0_u8; packed_len.max(total_length as usize)];
                    let mut copied_packed = false;
                    if dw > 0 && dh > 0 {
                        if let Ok(buf2d) = windows::core::Interface::cast::<windows::Win32::Media::MediaFoundation::IMF2DBuffer>(&buffer) {
                            unsafe {
                                let mut scanline: *mut u8 = std::ptr::null_mut();
                                let mut pitch: i32 = 0;
                                if buf2d.Lock2D(&mut scanline, &mut pitch).is_ok() {
                                    let pitch = pitch as usize;
                                    use std::sync::atomic::{AtomicU32, Ordering};
                                    static LOGGED: AtomicU32 = AtomicU32::new(0);
                                    if LOGGED.fetch_add(1, Ordering::Relaxed) < 3 {
                                        crate::diag::dlog(&format!("decode: pitch={pitch} width={dw} height={dh} total={total_length}"));
                                    }
                                    let (w, h) = (dw as usize, dh as usize);
                                    if pitch >= w && packed_len <= nv12.len() {
                                        for row in 0..h {
                                            let src = scanline.add(row * pitch);
                                            let dst = nv12.as_mut_ptr().add(row * w);
                                            std::ptr::copy_nonoverlapping(src, dst, w);
                                        }
                                        let uv_src_base = scanline.add(pitch * h);
                                        let uv_dst_base = nv12.as_mut_ptr().add(w * h);
                                        for row in 0..(h / 2) {
                                            let src = uv_src_base.add(row * pitch);
                                            let dst = uv_dst_base.add(row * w);
                                            std::ptr::copy_nonoverlapping(src, dst, w);
                                        }
                                        nv12.truncate(packed_len);
                                        copied_packed = true;
                                    }
                                    let _ = buf2d.Unlock2D();
                                }
                            }
                        }
                    }
                    if !copied_packed {
                        nv12.truncate(total_length as usize);
                        let mut lock: *mut u8 = std::ptr::null_mut();
                        buffer
                            .Lock(&mut lock, None, None)
                            .map_err(|err| HostError::TextureCopy(err.message()))?;
                        std::ptr::copy_nonoverlapping(lock, nv12.as_mut_ptr(), nv12.len());
                        let _ = buffer.Unlock();
                    }
                    // boyutlar output type'tan okunur — decoder stream change sonrası günceller
                    let (width, height) = self.output_dimensions().unwrap_or((0, 0));
                    frames.push(DecodedFrame {
                        nv12,
                        width,
                        height,
                        timestamp_hns,
                    });
                }
                // bir sonraki drain için buffer'ı sıfırla — bilinen son sample size ile
                let _ = self.output_sample.RemoveAllBuffers();
                let size = self
                    .sample_size
                    .load(std::sync::atomic::Ordering::Relaxed)
                    .max(DECODE_OUTPUT_BUFFER_SIZE);
                let fresh = MFCreateMemoryBuffer(size)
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

