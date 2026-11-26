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
    output_sample: IMFSample,
    width: u32,
    height: u32,
    codec_api: Option<ICodecAPI>,
}

impl MftEncoder {
    pub fn new(config: EncoderConfig) -> Result<Self> {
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
                match Self::try_activate(&activate, config) {
                    Ok(built) => {
                        encoder = Some(built);
                        break;
                    }
                    Err(err) => last_error = err.to_string(),
                }
            }
            windows::Win32::System::Com::CoTaskMemFree(Some(activates.cast()));
            let encoder = encoder.ok_or(HostError::InvalidConfig("encoder activation failed"))?;
            let _ = last_error;
            Ok(encoder)
        }
    }

    unsafe fn try_activate(activate: &IMFActivate, config: EncoderConfig) -> Result<Self> {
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
            let output_sample =
                MFCreateSample().map_err(|err| HostError::DeviceCreation(err.message()))?;
            let buffer = MFCreateMemoryBuffer(OUTPUT_BUFFER_SIZE)
                .map_err(|err| HostError::DeviceCreation(err.message()))?;
            output_sample
                .AddBuffer(&buffer)
                .map_err(|err| HostError::DeviceCreation(err.message()))?;
            Ok(Self {
                transform,
                output_sample,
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
            self.transform
                .ProcessInput(0, &input_sample, 0)
                .map_err(|err| HostError::AcquireFailed(err.message()))?;
            self.drain_output()
        }
    }

    fn drain_output(&self) -> Result<Vec<EncodedOutput>> {
        unsafe {
            let mut outputs = Vec::new();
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
                if result.is_err() {
                    break;
                }
                let total_length = self
                    .output_sample
                    .GetTotalLength()
                    .map_err(|err| HostError::TextureCopy(err.message()))?;
                if total_length > 0 {
                    let timestamp = self.output_sample.GetSampleTime().unwrap_or(0);
                    let contiguous = self
                        .output_sample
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
                self.output_sample
                    .RemoveAllBuffers()
                    .map_err(|err| HostError::TextureCopy(err.message()))?;
                let fresh = MFCreateMemoryBuffer(OUTPUT_BUFFER_SIZE)
                    .map_err(|err| HostError::TextureCopy(err.message()))?;
                self.output_sample
                    .AddBuffer(&fresh)
                    .map_err(|err| HostError::TextureCopy(err.message()))?;
            }
            Ok(outputs)
        }
    }

    /// Çalışma zamanında bitrate güncellemesi — ABR/kalite profili bunu kullanır.
    /// ICodecAPI yoksa (vendor sınırı) false döner; çağıran encoder'ı yeniden kurmayı seçebilir.
    pub fn set_bitrate(&self, bitrate: u32) -> bool {
        use windows::Win32::Media::MediaFoundation::CODECAPI_AVEncCommonMeanBitRate;
        use windows::Win32::System::Variant::VARIANT;
        let Some(codec_api) = &self.codec_api else { return false };
        unsafe {
            let value = VARIANT::from(bitrate);
            codec_api.SetValue(&CODECAPI_AVEncCommonMeanBitRate, &value).is_ok()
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
