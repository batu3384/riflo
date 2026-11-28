use windows::Win32::Graphics::Direct3D11::ID3D11Texture2D;
use windows::Win32::Media::MediaFoundation::{
    CODECAPI_AVLowLatencyMode, CODECAPI_AVEncMPVDefaultBPictureCount, ICodecAPI,
    IMFActivate, IMFMediaBuffer, IMFMediaType, IMFSample, IMFTransform, MF_MT_AVG_BITRATE,
    MF_MT_FRAME_RATE, MF_MT_FRAME_SIZE, MF_MT_INTERLACE_MODE, MF_MT_MAJOR_TYPE, MF_MT_SUBTYPE,
    MF_VERSION, MFCreateDXGISurfaceBuffer, MFCreateMediaType, MFCreateMemoryBuffer, MFCreateSample,
    MFMediaType_Video, MFStartup, MFT_CATEGORY_VIDEO_ENCODER, MFT_ENUM_FLAG,
    MFT_ENUM_FLAG_HARDWARE, MFT_OUTPUT_DATA_BUFFER, MFT_REGISTER_TYPE_INFO, MFTEnumEx,
    MFVideoFormat_HEVC, MFVideoFormat_NV12, MFVideoInterlace_Progressive,
};
use windows::core::Interface;

use crate::{HostError, Result};

const OUTPUT_BUFFER_SIZE: u32 = 2 * 1024 * 1024;
const HNS_PER_SECOND: u64 = 10_000_000;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct EncoderConfig {
    pub width: u32,
    pub height: u32,
    pub bitrate: u32,
    pub fps: u32,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct EncodedOutput {
    pub data: Vec<u8>,
    pub timestamp_hns: i64,
}

pub struct MftEncoder {
    transform: IMFTransform,
    #[allow(dead_code)]
    devmgr: Option<windows::Win32::Media::MediaFoundation::IMFDXGIDeviceManager>,
    output_sample: Option<IMFSample>,
    output_buf_size: u32,
    width: u32,
    height: u32,
    codec_api: Option<ICodecAPI>,
}

impl MftEncoder {
    pub fn new(config: EncoderConfig, device: Option<&windows::Win32::Graphics::Direct3D11::ID3D11Device>) -> Result<Self> {
        unsafe {
            crate::audio::com_init()?;
            MFStartup(MF_VERSION, 0).map_err(|err| HostError::DeviceCreation(err.message()))?;
            let input_info = MFT_REGISTER_TYPE_INFO {
                guidMajorType: MFMediaType_Video,
                guidSubtype: MFVideoFormat_NV12,
            };
            let output_info = MFT_REGISTER_TYPE_INFO {
                guidMajorType: MFMediaType_Video,
                guidSubtype: MFVideoFormat_HEVC,
            };
            let mut activates: *mut Option<IMFActivate> = std::ptr::null_mut();
            let mut count = 0_u32;
            MFTEnumEx(
                MFT_CATEGORY_VIDEO_ENCODER,
                MFT_ENUM_FLAG(MFT_ENUM_FLAG_HARDWARE.0 | 1),
                Some(&input_info),
                Some(&output_info),
                &mut activates,
                &mut count,
            )
            .map_err(|err| HostError::DuplicationFailed(err.message()))?;
            if activates.is_null() || count == 0 {
                return Err(HostError::InvalidConfig("no hardware HEVC encoder MFT"));
            }
            let activates_slice = std::slice::from_raw_parts_mut(activates, count as usize);
            let mut last_error = String::from("no activation succeeded");
            let mut encoder = None;
            for activate in activates_slice.iter_mut() {
                let Some(activate) = activate.take() else {
                    continue;
                };
                match Self::try_activate(&activate, config, device) {
                    Ok(built) => {
                        encoder = Some(built);
                        break;
                    }
                    Err(err) => last_error = err.to_string(),
                }
            }
            windows::Win32::System::Com::CoTaskMemFree(Some(activates.cast()));
            let encoder = encoder.ok_or(HostError::DeviceCreation(format!("encoder activation failed: {last_error}")))?;
            Ok(encoder)
        }
    }

    unsafe fn try_activate(activate: &IMFActivate, config: EncoderConfig, device: Option<&windows::Win32::Graphics::Direct3D11::ID3D11Device>) -> Result<Self> {
        unsafe {
            let transform: IMFTransform = activate
                .ActivateObject()
                .map_err(|err| HostError::DeviceCreation(err.message()))?;
            // düşük gecikme: B-kare yok + low-latency mode — remote desktop için gecikme kritik;
            // ICodecAPI tüm MFT'lerde yok (yazılım encoder'larda var, donanım vendor'a bağlı) —
            // başarısız olursa sessizce devam: varsayılan profil de çalışır
            let codec_api = transform.cast::<ICodecAPI>().ok();
            if let Some(codec_api) = &codec_api {
                use windows::Win32::System::Variant::VARIANT;
                let low_latency = VARIANT::from(true);
                let _ = codec_api.SetValue(&CODECAPI_AVLowLatencyMode, &low_latency);
                let no_bframes = VARIANT::from(0_i32);
                let _ = codec_api.SetValue(&CODECAPI_AVEncMPVDefaultBPictureCount, &no_bframes);
            }
            let output_type = make_video_type(true, config)?;
            transform
                .SetOutputType(0, &output_type, 0)
                .map_err(|err| HostError::DeviceCreation(err.message()))?;
            let input_type = make_video_type(false, config)?;
            transform
                .SetInputType(0, &input_type, 0)
                .map_err(|err| HostError::DeviceCreation(err.message()))?;
            // DXGI surface input icin zorunlu: encoder'a capture'in D3D device'ini ver.
            // Olmadan ProcessInput DXGI_ERROR_INVALID_CALL ile reddediyordu.
            let mut devmgr = None;
            if let Some(device) = device {
                use windows::Win32::Media::MediaFoundation::{
                    MFCreateDXGIDeviceManager, MFT_MESSAGE_SET_D3D_MANAGER,
                };
                let mut token = 0_u32;
                let mut mgr_opt = None;
                MFCreateDXGIDeviceManager(&mut token, &mut mgr_opt)
                    .map_err(|err| HostError::DeviceCreation(format!("dxgi devmgr hr=0x{:08x}", err.code().0 as u32)))?;
                let mgr = mgr_opt.ok_or(HostError::InvalidConfig("dxgi devmgr bos"))?;
                mgr.ResetDevice(device, token)
                    .map_err(|err| HostError::DeviceCreation(format!("devmgr reset hr=0x{:08x}", err.code().0 as u32)))?;
                use windows::core::Interface;
                let raw = mgr.as_raw() as usize;
                // E_NOTIMPL donen MFT'ler D3D-aware degil — memory-buffer fallback'e birakilir;
                // activation'i oldurme, surface denemesi encode_frame'de elenir
                match transform.ProcessMessage(MFT_MESSAGE_SET_D3D_MANAGER, raw) {
                    Ok(()) => devmgr = Some(mgr),
                    Err(err) => crate::diag::dlog(&format!("host: set-d3d-manager pas gecildi hr=0x{:08x}", err.code().0 as u32)),
                }
            }
            use windows::Win32::Media::MediaFoundation::{
                MFT_MESSAGE_NOTIFY_BEGIN_STREAMING, MFT_MESSAGE_NOTIFY_START_OF_STREAM,
            };
            transform
                .ProcessMessage(MFT_MESSAGE_NOTIFY_BEGIN_STREAMING, 0)
                .map_err(|err| HostError::DeviceCreation(format!("begin-streaming hr=0x{:08x} {}", err.code().0 as u32, err.message())))?;
            transform
                .ProcessMessage(MFT_MESSAGE_NOTIFY_START_OF_STREAM, 0)
                .map_err(|err| HostError::DeviceCreation(format!("start-of-stream hr=0x{:08x} {}", err.code().0 as u32, err.message())))?;
            // encoder sample'i kendisi mi uretiyor yoksa biz mi verecegiz — cbSize gercek gereksinim
            let stream_info = transform
                .GetOutputStreamInfo(0)
                .map_err(|err| HostError::DeviceCreation(format!("output stream info hr=0x{:08x}", err.code().0 as u32)))?;
            let provides_samples = (stream_info.dwFlags & windows::Win32::Media::MediaFoundation::MFT_OUTPUT_STREAM_PROVIDES_SAMPLES.0 as u32) != 0;
            let needed = (stream_info.cbSize).max(OUTPUT_BUFFER_SIZE);
            crate::diag::dlog(&format!("host: encoder stream info provides_samples={provides_samples} cbSize={} kullanilan={needed}", stream_info.cbSize));
            let output_sample = if provides_samples {
                None
            } else {
                let sample = MFCreateSample().map_err(|err| HostError::DeviceCreation(err.message()))?;
                let buffer = MFCreateMemoryBuffer(needed)
                    .map_err(|err| HostError::DeviceCreation(err.message()))?;
                sample
                    .AddBuffer(&buffer)
                    .map_err(|err| HostError::DeviceCreation(err.message()))?;
                Some(sample)
            };
            Ok(Self {
                transform,
                devmgr,
                output_sample,
                output_buf_size: needed,
                width: config.width,
                height: config.height,
                codec_api,
            })
        }
    }

    pub fn dimensions(&self) -> (u32, u32) {
        (self.width, self.height)
    }

    pub fn encode_frame(
        &self,
        texture: &ID3D11Texture2D,
        timestamp_hns: i64,
        duration_hns: i64,
    ) -> Result<Vec<EncodedOutput>> {
        unsafe {
            let surface_buffer =
                MFCreateDXGISurfaceBuffer(&ID3D11Texture2D::IID, texture, 0, false)
                    .map_err(|err| HostError::TextureCopy(err.message()))?;
            let input_sample =
                MFCreateSample().map_err(|err| HostError::TextureCopy(err.message()))?;
            input_sample
                .AddBuffer(&surface_buffer)
                .map_err(|err| HostError::TextureCopy(err.message()))?;
            input_sample
                .SetSampleTime(timestamp_hns)
                .map_err(|err| HostError::TextureCopy(err.message()))?;
            input_sample
                .SetSampleDuration(duration_hns)
                .map_err(|err| HostError::TextureCopy(err.message()))?;
            if let Err(err) = self.transform.ProcessInput(0, &input_sample, 0) {
                // 0xc00d36b5 NOTACCEPTING: encoder fifo dolu — once output cek, frame'i atla;
                // capture loop'un olmemesi lazim (eski davranis supervisor restart dongusuydu)
                if err.code().0 as u32 == 0xc00d36b5 {
                    let drained = self.drain_output()?;
                    return Ok(drained);
                }
                return Err(HostError::AcquireFailed(format!("enc-processinput hr=0x{:08x} {}", err.code().0 as u32, err.message())));
            }
            self.drain_output()
        }
    }

    fn drain_output(&self) -> Result<Vec<EncodedOutput>> {
        unsafe {
            let mut outputs = Vec::new();
            loop {
                // provides_samples ise None verilir, MFT kendi sample'ini dondurur;
                // degilse bizim buffer'li sample kullanilir
                let give = self.output_sample.clone();
                let mut data = [MFT_OUTPUT_DATA_BUFFER {
                    dwStreamID: 0,
                    pSample: std::mem::ManuallyDrop::new(give),
                    dwStatus: 0,
                    pEvents: std::mem::ManuallyDrop::new(None),
                }];
                let mut status = 0_u32;
                let result = self.transform.ProcessOutput(0, &mut data, &mut status);
                let returned =
                    std::mem::replace(&mut data[0].pSample, std::mem::ManuallyDrop::new(None));
                let returned_sample = std::mem::ManuallyDrop::into_inner(returned);
                if let Err(err) = result {
                    use std::sync::atomic::{AtomicU32, Ordering};
                    static LOGGED: AtomicU32 = AtomicU32::new(0);
                    if LOGGED.fetch_add(1, Ordering::Relaxed) < 6 {
                        crate::diag::dlog(&format!("host: drain output hr=0x{:08x}", err.code().0 as u32));
                    }
                    break;
                }
                // dogru sample: MFT dondurmusse o, yoksa bizimki (icine yazilmis olur)
                let sample = returned_sample.or_else(|| self.output_sample.clone());
                let Some(sample) = sample else { break };
                let total_length = sample
                    .GetTotalLength()
                    .map_err(|err| HostError::TextureCopy(err.message()))?;
                if total_length > 0 {
                    let timestamp = sample.GetSampleTime().unwrap_or(0);
                    let contiguous = sample
                        .ConvertToContiguousBuffer()
                        .map_err(|err| HostError::TextureCopy(err.message()))?;
                    {
                        let buffer: IMFMediaBuffer = contiguous;
                        let mut ptr: *mut u8 = std::ptr::null_mut();
                        let mut max_len = 0_u32;
                        let mut cur_len = 0_u32;
                        if buffer
                            .Lock(&mut ptr, Some(&mut max_len), Some(&mut cur_len))
                            .is_ok()
                        {
                            let bytes = std::slice::from_raw_parts(ptr, cur_len as usize).to_vec();
                            let _ = buffer.Unlock();
                            outputs.push(EncodedOutput {
                                data: bytes,
                                timestamp_hns: timestamp,
                            });
                        }
                    }
                }
                // bizim sample kullaniliyorsa sonraki tur icin buffer'i tazele
                if let Some(own) = &self.output_sample {
                    own.RemoveAllBuffers()
                        .map_err(|err| HostError::TextureCopy(err.message()))?;
                    let fresh = MFCreateMemoryBuffer(self.output_buf_size)
                        .map_err(|err| HostError::TextureCopy(err.message()))?;
                    own.AddBuffer(&fresh)
                        .map_err(|err| HostError::TextureCopy(err.message()))?;
                }
            }
            Ok(outputs)
        }
    }

    pub fn set_bitrate(&self, bitrate: u32) -> bool {
        use windows::Win32::Media::MediaFoundation::CODECAPI_AVEncCommonMeanBitRate;
        use windows::Win32::System::Variant::VARIANT;
        let Some(codec_api) = &self.codec_api else { return false };
        unsafe {
            let value = VARIANT::from(bitrate);
            codec_api.SetValue(&CODECAPI_AVEncCommonMeanBitRate, &value).is_ok()
        }
    }

    /// MF_MT_MPEG_SEQUENCE_HEADER blob'unu output type'tan okur (annexb VPS/SPS/PPS).
    /// Encoder ilk keyframe'i uretmeden once dolu olmayabilir — encode akisi sirasinda
    /// cagrilmasi gerekir. Windows MFT keyframe'lerine parameter setleri GOMMEZ;
    /// apple decode zinciri her keyframe'de extract bekler — host prepend etmeli.
    pub fn sequence_header(&self) -> Option<Vec<u8>> {
        use windows::Win32::Media::MediaFoundation::MF_MT_MPEG_SEQUENCE_HEADER;
        unsafe {
            let out_type = self.transform.GetOutputCurrentType(0).ok()?;
            let len = out_type.GetBlobSize(&MF_MT_MPEG_SEQUENCE_HEADER).ok()?;
            if len == 0 || len > 4096 {
                return None;
            }
            let mut buf = vec![0_u8; len as usize];
            out_type
                .GetBlob(&MF_MT_MPEG_SEQUENCE_HEADER, &mut buf, None)
                .ok()?;
            Some(buf)
        }
    }

    /// Encoder'ı yeniden kurmadan keyframe zorlar — akış kesintisiz devam eder.
    pub fn force_keyframe(&self) -> bool {
        use windows::Win32::Media::MediaFoundation::CODECAPI_AVEncVideoForceKeyFrame;
        use windows::Win32::System::Variant::VARIANT;
        let Some(codec_api) = &self.codec_api else { return false };
        unsafe {
            let value = VARIANT::from(true);
            codec_api.SetValue(&CODECAPI_AVEncVideoForceKeyFrame, &value).is_ok()
        }
    }

    pub fn frame_duration_hns(fps: u32) -> i64 {
        (HNS_PER_SECOND / u64::from(fps.max(1))) as i64
    }
}

unsafe fn make_video_type(output: bool, config: EncoderConfig) -> Result<IMFMediaType> {
    unsafe {
        let media_type =
            MFCreateMediaType().map_err(|err| HostError::DeviceCreation(err.message()))?;
        media_type
            .SetGUID(&MF_MT_MAJOR_TYPE, &MFMediaType_Video)
            .map_err(|err| HostError::DeviceCreation(err.message()))?;
        let subtype = if output {
            MFVideoFormat_HEVC
        } else {
            MFVideoFormat_NV12
        };
        media_type
            .SetGUID(&MF_MT_SUBTYPE, &subtype)
            .map_err(|err| HostError::DeviceCreation(err.message()))?;
        if output {
            media_type
                .SetUINT32(&MF_MT_AVG_BITRATE, config.bitrate)
                .map_err(|err| HostError::DeviceCreation(err.message()))?;
        }
        media_type
            .SetUINT32(&MF_MT_INTERLACE_MODE, MFVideoInterlace_Progressive.0 as u32)
            .map_err(|err| HostError::DeviceCreation(err.message()))?;
        let frame_size = (u64::from(config.width) << 32) | u64::from(config.height);
        media_type
            .SetUINT64(&MF_MT_FRAME_SIZE, frame_size)
            .map_err(|err| HostError::DeviceCreation(err.message()))?;
        let frame_rate = (u64::from(config.fps.max(1)) << 32) | 1_u64;
        media_type
            .SetUINT64(&MF_MT_FRAME_RATE, frame_rate)
            .map_err(|err| HostError::DeviceCreation(err.message()))?;
        Ok(media_type)
    }
}
