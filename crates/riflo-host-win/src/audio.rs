//! WASAPI ses katmanı — host'ta loopback capture, client'ta render.
//! Format: float32 48kHz stereo mix formatından i16 PCM'e çevrim (riflo-audio wire formatı).

use windows::Win32::Media::Audio::{
    AUDCLNT_SHAREMODE_SHARED, AUDCLNT_STREAMFLAGS_LOOPBACK, IAudioCaptureClient, IAudioClient,
    IAudioRenderClient, IMMDeviceEnumerator, MMDeviceEnumerator, eConsole, eRender,
};
use windows::Win32::Media::Audio::{EDataFlow, eCapture};
use windows::Win32::System::Com::{
    CLSCTX_ALL, COINIT_MULTITHREADED, CoCreateInstance, CoInitializeEx,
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
    aligner: std::sync::Mutex<crate::audio_frame::PcmFrameAligner>,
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
            return Err(HostError::DeviceCreation(format!(
                "com init failed: {hr:?}"
            )));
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
        let enumerator: IMMDeviceEnumerator =
            CoCreateInstance(&MMDeviceEnumerator, None, CLSCTX_ALL)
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

/// WASAPI buffer pointer'ı byte-addressed döner; `*const f32` cast'i hizalama
/// varsayımıyla UB riski taşır. Little-endian byte'ları alignment gerektirmeden oku.
fn read_f32_unaligned(bytes: &[u8], sample_index: usize) -> f32 {
    let start = sample_index.saturating_mul(std::mem::size_of::<f32>());
    let Some(end) = start.checked_add(std::mem::size_of::<f32>()) else {
        return 0.0;
    };
    bytes
        .get(start..end)
        .and_then(|chunk| <[u8; 4]>::try_from(chunk).ok())
        .map(f32::from_le_bytes)
        .unwrap_or(0.0)
}

fn write_f32_unaligned(bytes: &mut [u8], sample_index: usize, sample: f32) {
    let start = sample_index.saturating_mul(std::mem::size_of::<f32>());
    let Some(end) = start.checked_add(std::mem::size_of::<f32>()) else {
        return;
    };
    if let Some(chunk) = bytes.get_mut(start..end) {
        chunk.copy_from_slice(&sample.to_le_bytes());
    }
}

fn float_to_i16(sample: f32) -> i16 {
    (sample.clamp(-1.0, 1.0) * i16::MAX as f32) as i16
}

impl WasapiLoopbackCapture {
    pub fn new() -> Result<Self> {
        Self::with_endpoint(default_render_client()?, AUDCLNT_STREAMFLAGS_LOOPBACK)
    }

    fn with_endpoint(client: IAudioClient, flags: u32) -> Result<Self> {
        unsafe {
            let mix = read_mix_format(&client)?;
            if mix.channels == 0 || mix.sample_rate == 0 {
                return Err(HostError::InvalidConfig("invalid audio mix format"));
            }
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
                aligner: std::sync::Mutex::new(crate::audio_frame::PcmFrameAligner::new()),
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
                // mix formatı f32 varsayımı — yaygın Windows varsayılanı.
                // Byte-erişim alignment gerektirmez; multichannel mix frame sınırı
                // korunarak ilk L/R kanallarına indirgenir (mono L'i tekrarlar).
                if self.format_tag == 3 || self.format_tag == 0xfffe {
                    let frame_count = frames as usize;
                    let channels = self.channels as usize;
                    let byte_len = frame_count * channels * std::mem::size_of::<f32>();
                    let bytes = std::slice::from_raw_parts(data, byte_len);
                    for frame_index in 0..frame_count {
                        let base = frame_index * channels;
                        let left = read_f32_unaligned(bytes, base);
                        let right = if channels > 1 {
                            read_f32_unaligned(bytes, base + 1)
                        } else {
                            left
                        };
                        pcm.push(float_to_i16(left));
                        pcm.push(float_to_i16(right));
                    }
                }
                self.capture
                    .ReleaseBuffer(frames)
                    .map_err(|err| HostError::AcquireFailed(err.message()))?;
            }
            // Wire/Opus codec'i yalnızca tam 20ms stereo frame kabul eder. WASAPI
            // paket boyutu sistem periyoduna bağlıdır; kısmî frame göndermek
            // AudioSender'ın tüm batch'i reddetmesine yol açıyordu.
            let mut aligner = self
                .aligner
                .lock()
                .map_err(|_| HostError::AcquireFailed("audio frame aligner poisoned".into()))?;
            Ok(aligner.push_and_drain_wire_frames(&pcm))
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
            if mix.channels == 0 || mix.sample_rate == 0 {
                return Err(HostError::InvalidConfig("invalid audio render mix format"));
            }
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
            // Input her zaman stereo wire formatıdır; frame sayısı çıkış cihazının
            // kanal sayısına bölünemez. Eski kod 6-kanal cihazda stereo sample'ları
            // ardışık tüm kanallara dağıtarak frame hizasını bozuyordu.
            let pcm_frames = pcm.len() / riflo_audio::CHANNELS;
            let frames_to_write = (pcm_frames as u32).min(available);
            if frames_to_write == 0 {
                return Ok(());
            }
            let data = self
                .render
                .GetBuffer(frames_to_write)
                .map_err(|err| HostError::AcquireFailed(err.message()))?;
            // i16 → f32 çevrimi (mix formatı float varsayımı); byte yazımı
            // alignment gerektirmez. L/R çıkış kanal düzenine frame-frame maplenir.
            let output_channels = self.channels as usize;
            let sample_count = frames_to_write as usize * output_channels;
            let byte_len = sample_count * std::mem::size_of::<f32>();
            let out = std::slice::from_raw_parts_mut(data, byte_len);
            for frame_index in 0..frames_to_write as usize {
                for channel in 0..output_channels {
                    let sample = crate::audio_frame::stereo_channel_sample(
                        pcm,
                        frame_index,
                        channel,
                        output_channels,
                    );
                    write_f32_unaligned(
                        out,
                        frame_index * output_channels + channel,
                        f32::from(sample) / i16::MAX as f32,
                    );
                }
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
