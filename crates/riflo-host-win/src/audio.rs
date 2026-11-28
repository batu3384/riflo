//! WASAPI ses katmanı — host'ta loopback capture, client'ta render.
//! Format: float32 48kHz stereo mix formatından i16 PCM'e çevrim (riflo-audio wire formatı).

use windows::Win32::Media::Audio::{
    AUDCLNT_SHAREMODE_SHARED, AUDCLNT_STREAMFLAGS_LOOPBACK, IAudioCaptureClient, IAudioClient,
    IAudioRenderClient, IMMDeviceEnumerator, MMDeviceEnumerator, eConsole, eRender,
};
use windows::Win32::Media::Audio::{eCapture, EDataFlow};
use windows::Win32::System::Com::{
    CLSCTX_ALL, CoCreateInstance, CoInitializeEx, COINIT_MULTITHREADED,
};

use crate::{HostError, Result};

const REFTIMES_PER_SECOND: i64 = 10_000_000;
const BUFFER_DURATION_REFTIMES: i64 = REFTIMES_PER_SECOND / 10; // 100ms

/// Sistem çıkışını (loopback) yakalar — host tarafı.
pub struct WasapiLoopbackCapture {
    client: IAudioClient,
    capture: IAudioCaptureClient,
    channels: u16,
    sample_rate: u32,
    format_tag: u16,
}

/// PCM'i varsayılan çıkışa yazar — client tarafı.
pub struct WasapiRender {
    client: IAudioClient,
    render: IAudioRenderClient,
    channels: u16,
}

pub(crate) fn com_init() -> Result<()> {
    unsafe {
        // zaten initialize edilmişse S_FALSE döner — hata değil
        let hr = CoInitializeEx(None, COINIT_MULTITHREADED);
        if hr.is_err() {
            return Err(HostError::DeviceCreation(format!("com init failed: {hr:?}")));
        }
    }
    Ok(())
}

fn default_render_client() -> Result<IAudioClient> {
    default_endpoint_client(eRender)
}

fn default_capture_endpoint_client() -> Result<IAudioClient> {
    default_endpoint_client(eCapture)
}

fn default_endpoint_client(flow: EDataFlow) -> Result<IAudioClient> {
    unsafe {
        com_init()?;
        let enumerator: IMMDeviceEnumerator = CoCreateInstance(&MMDeviceEnumerator, None, CLSCTX_ALL)
            .map_err(|err| HostError::DeviceCreation(err.message()))?;
        let device = enumerator
            .GetDefaultAudioEndpoint(flow, eConsole)
            .map_err(|err| HostError::DeviceCreation(err.message()))?;
        let client: IAudioClient = device
            .Activate(CLSCTX_ALL, None)
            .map_err(|err| HostError::DeviceCreation(err.message()))?;
        Ok(client)
    }
}

/// WAVEFORMATEX alanlarını okur — mix format 16 bayt veya extensible.
struct MixFormat {
    format_tag: u16,
    channels: u16,
    sample_rate: u32,
}

unsafe fn read_mix_format(client: &IAudioClient) -> Result<MixFormat> {
    unsafe {
        let format_ptr = client
            .GetMixFormat()
            .map_err(|err| HostError::DeviceCreation(err.message()))?;
        let base = format_ptr as *const u16;
        let format_tag = base.read_unaligned();
        let channels = base.add(1).read_unaligned();
        let sample_rate = (base.add(2) as *const u32).read_unaligned();
        windows::Win32::System::Com::CoTaskMemFree(Some(format_ptr.cast()));
        Ok(MixFormat {
            format_tag,
            channels,
            sample_rate,
        })
    }
}

impl WasapiLoopbackCapture {
    pub fn new() -> Result<Self> {
        Self::with_endpoint(default_render_client()?, AUDCLNT_STREAMFLAGS_LOOPBACK)
    }

    fn with_endpoint(client: IAudioClient, flags: u32) -> Result<Self> {
        unsafe {
            let mix = read_mix_format(&client)?;
            let format_ptr = client
                .GetMixFormat()
                .map_err(|err| HostError::DeviceCreation(err.message()))?;
            client
                .Initialize(
                    AUDCLNT_SHAREMODE_SHARED,
                    flags,
                    BUFFER_DURATION_REFTIMES,
                    0,
                    format_ptr,
                    None,
                )
                .map_err(|err| HostError::DeviceCreation(err.message()))?;
            windows::Win32::System::Com::CoTaskMemFree(Some(format_ptr.cast()));
            let capture: IAudioCaptureClient = client
                .GetService()
                .map_err(|err| HostError::DeviceCreation(err.message()))?;
            client
                .Start()
                .map_err(|err| HostError::DeviceCreation(err.message()))?;
            Ok(Self {
                client,
                capture,
                channels: mix.channels,
                sample_rate: mix.sample_rate,
                format_tag: mix.format_tag,
            })
        }
    }

    pub const fn format(&self) -> (u32, u16) {
        (self.sample_rate, self.channels)
    }

    /// Bekleyen tüm frame'leri okur, f32'yi i16 stereo PCM'e çevirir.
    /// Dönüş: interleaved i16 örnekleri (wire formatı 48kHz stereo bekler — dönüşüm
    /// client mix formatı farklıysa yaklaşık birebir geçilir; yeniden örnekleme shortcut).
    pub fn read_pending(&self) -> Result<Vec<i16>> {
        unsafe {
            let mut pcm = Vec::new();
            loop {
                let packet_frames = self
                    .capture
                    .GetNextPacketSize()
                    .map_err(|err| HostError::AcquireFailed(err.message()))?;
                if packet_frames == 0 {
                    break;
                }
                let mut data: *mut u8 = std::ptr::null_mut();
                let mut frames = 0_u32;
                let mut flags = 0_u32;
                self.capture
                    .GetBuffer(&mut data, &mut frames, &mut flags, None, None)
                    .map_err(|err| HostError::AcquireFailed(err.message()))?;
                // mix formatı f32 stereo varsayımı — yaygın Windows varsayılanı
                if self.format_tag == 3 || self.format_tag == 0xfffe {
                    // IEEE float veya extensible (genelde float)
                    let float_count = frames as usize * self.channels as usize;
                    let floats = std::slice::from_raw_parts(data as *const f32, float_count);
                    if self.channels == 2 {
                        pcm.extend(floats.iter().map(|sample| {
                            (sample.clamp(-1.0, 1.0) * i16::MAX as f32) as i16
                        }));
                    } else {
                        // stereo olmayan mix — ilk iki kanalı al, yoksa mono tekrarla
                        for frame in floats.chunks(self.channels as usize) {
                            let left = frame.first().copied().unwrap_or(0.0);
                            let right = frame.get(1).copied().unwrap_or(left);
                            pcm.push((left.clamp(-1.0, 1.0) * i16::MAX as f32) as i16);
                            pcm.push((right.clamp(-1.0, 1.0) * i16::MAX as f32) as i16);
                        }
                    }
                }
                self.capture
                    .ReleaseBuffer(frames)
                    .map_err(|err| HostError::AcquireFailed(err.message()))?;
            }
            Ok(pcm)
        }
    }
}

impl Drop for WasapiLoopbackCapture {
    fn drop(&mut self) {
        unsafe {
            let _ = self.client.Stop();
        }
    }
}

impl WasapiRender {
    pub fn new() -> Result<Self> {
        unsafe {
            let client = default_render_client()?;
            let mix = read_mix_format(&client)?;
            let format_ptr = client
                .GetMixFormat()
                .map_err(|err| HostError::DeviceCreation(err.message()))?;
            client
                .Initialize(
                    AUDCLNT_SHAREMODE_SHARED,
                    0,
                    BUFFER_DURATION_REFTIMES,
                    0,
                    format_ptr,
                    None,
                )
                .map_err(|err| HostError::DeviceCreation(err.message()))?;
            windows::Win32::System::Com::CoTaskMemFree(Some(format_ptr.cast()));
            let render: IAudioRenderClient = client
                .GetService()
                .map_err(|err| HostError::DeviceCreation(err.message()))?;
            client
                .Start()
                .map_err(|err| HostError::DeviceCreation(err.message()))?;
            Ok(Self {
                client,
                render,
                channels: mix.channels,
            })
        }
    }

    /// i16 stereo 48kHz PCM'i mix formatına çevirip yazar.
    /// shortcut: yeniden örnekleme yok — 48kHz mix formatı varsayımı (Windows varsayılanı);
    /// farklı mix rate'lerinde pitch kayması olur, WinUI entegrasyonunda yükseltilecek.
    pub fn write_pcm(&self, pcm: &[i16]) -> Result<()> {
        unsafe {
            let buffer_frames = self
                .client
                .GetBufferSize()
                .map_err(|err| HostError::AcquireFailed(err.message()))?;
            let padding = self
                .client
                .GetCurrentPadding()
                .map_err(|err| HostError::AcquireFailed(err.message()))?;
            let available = buffer_frames.saturating_sub(padding);
            if available == 0 {
                return Ok(());
            }
            let pcm_frames = pcm.len() / self.channels as usize;
            let frames_to_write = (pcm_frames as u32).min(available);
            if frames_to_write == 0 {
                return Ok(());
            }
            let data = self
                .render
                .GetBuffer(frames_to_write)
                .map_err(|err| HostError::AcquireFailed(err.message()))?;
            // i16 → f32 çevrimi (mix formatı float varsayımı)
            let sample_count = frames_to_write as usize * self.channels as usize;
            let out = std::slice::from_raw_parts_mut(data as *mut f32, sample_count);
            for (index, slot) in out.iter_mut().enumerate() {
                let sample = pcm.get(index).copied().unwrap_or(0);
                *slot = f32::from(sample) / i16::MAX as f32;
            }
            self.render
                .ReleaseBuffer(frames_to_write, 0)
                .map_err(|err| HostError::AcquireFailed(err.message()))?;
            Ok(())
        }
    }
}

/// Mikrofon yakalama — client tarafi. loopback ile ayni okuma yuzeyi,
/// capture endpoint'i ve flagsiz init disinda.
pub struct WasapiMicCapture {
    inner: WasapiLoopbackCapture,
}

impl WasapiMicCapture {
    pub fn new() -> Result<Self> {
        // mikrofonda izin diyalogu windows'ta winrt privacy apisine bagli;
        // masaustu uygulamalari icin mikrofon privacy ayari acik olmali
        let client = default_capture_endpoint_client()?;
        Ok(Self {
            inner: WasapiLoopbackCapture::with_endpoint(client, 0)?,
        })
    }

    pub const fn format(&self) -> (u32, u16) {
        self.inner.format()
    }

    pub fn read_pending(&self) -> Result<Vec<i16>> {
        self.inner.read_pending()
    }
}

impl Drop for WasapiRender {
    fn drop(&mut self) {
        unsafe {
            let _ = self.client.Stop();
        }
    }
}
