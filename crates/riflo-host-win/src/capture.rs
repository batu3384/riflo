use windows::Win32::Foundation::{HMODULE, RECT};
use windows::Win32::Graphics::Direct3D::{D3D_DRIVER_TYPE_HARDWARE, D3D_FEATURE_LEVEL_11_0};
use windows::Win32::Graphics::Direct3D11::{
    D3D11_CREATE_DEVICE_BGRA_SUPPORT, D3D11_SDK_VERSION, D3D11CreateDevice, ID3D11Device,
    ID3D11DeviceContext, ID3D11Texture2D,
};
use windows::Win32::Graphics::Dxgi::{
    DXGI_ERROR_ACCESS_LOST, DXGI_ERROR_WAIT_TIMEOUT, DXGI_OUTDUPL_FRAME_INFO, IDXGIAdapter,
    IDXGIAdapter1, IDXGIDevice, IDXGIOutput1, IDXGIOutputDuplication, IDXGIResource,
};
use windows::core::Interface;

use crate::{HostError, Result};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct DxgiFrameInfo {
    pub width: u32,
    pub height: u32,
    pub last_present_time_ns: u64,
    pub accumulated_frames: u32,
    pub metadata_buffer_size: u32,
}

pub struct AcquiredFrame {
    pub texture: ID3D11Texture2D,
    pub info: DxgiFrameInfo,
}

pub struct DxgiCapture {
    device: ID3D11Device,
    context: ID3D11DeviceContext,
    duplication: IDXGIOutputDuplication,
    frame_held: bool,
    width: u32,
    height: u32,
}

impl DxgiCapture {
    pub fn new(output_index: u32) -> Result<Self> {
        unsafe {
        crate::audio::com_init()?;
            let mut device = None;
            let mut context = None;
            let feature_levels = [D3D_FEATURE_LEVEL_11_0];
            D3D11CreateDevice(
                None::<&IDXGIAdapter>,
                D3D_DRIVER_TYPE_HARDWARE,
                HMODULE::default(),
                D3D11_CREATE_DEVICE_BGRA_SUPPORT,
                Some(&feature_levels),
                D3D11_SDK_VERSION,
                Some(&mut device),
                None,
                Some(&mut context),
            )
            .map_err(|err| HostError::DeviceCreation(err.message()))?;
            let device = device.ok_or(HostError::InvalidConfig("device missing"))?;
            let context = context.ok_or(HostError::InvalidConfig("context missing"))?;

            let dxgi_device: IDXGIDevice = device
                .cast()
                .map_err(|err| HostError::DeviceCreation(err.message()))?;
            let adapter: IDXGIAdapter1 = dxgi_device
                .GetParent()
                .map_err(|err| HostError::DeviceCreation(err.message()))?;
            // hibrit grafik tuzağı: EnumOutputs sırası masaüstüne bağlı output'u
            // garanti etmez — bağlı olmayan output'ta DuplicateOutput başarılı olur ama
            // ilk AcquireNextFrame DXGI_ERROR_INVALID_CALL verir. output_index'e kadar
            // bağlı output'lar sayılır; bağlı olan yoksa ilk çıktıyla devam edilir.
            let mut chosen = None;
            let mut attached_seen = 0u32;
            let mut idx = 0u32;
            loop {
                match adapter.EnumOutputs(idx) {
                    Ok(candidate) => {
                        let attached = candidate
                            .GetDesc()
                            .map(|d| d.AttachedToDesktop.as_bool())
                            .unwrap_or(false);
                        if chosen.is_none() {
                            chosen = Some(candidate.clone());
                        }
                        if attached {
                            if attached_seen == output_index {
                                chosen = Some(candidate);
                                break;
                            }
                            attached_seen += 1;
                        }
                        idx += 1;
                        if idx > 8 {
                            break;
                        }
                    }
                    Err(_) => break,
                }
            }
            let output = chosen.ok_or(HostError::NoOutput(output_index))?;
            let desc = output
                .GetDesc()
                .map_err(|err| HostError::DuplicationFailed(err.message()))?;
            let output1: IDXGIOutput1 = output
                .cast()
                .map_err(|err| HostError::DuplicationFailed(err.message()))?;
            let unknown: windows::core::IUnknown = device
                .cast()
                .map_err(|err| HostError::DuplicationFailed(err.message()))?;
            let duplication = output1
                .DuplicateOutput(&unknown)
                .map_err(|err| HostError::DuplicationFailed(err.message()))?;
            let width = desc.DesktopCoordinates.right - desc.DesktopCoordinates.left;
            let height = desc.DesktopCoordinates.bottom - desc.DesktopCoordinates.top;
            Ok(Self {
                device,
                context,
                duplication,
                frame_held: false,
                width: width.max(0) as u32,
                height: height.max(0) as u32,
            })
        }
    }

    pub fn dimensions(&self) -> (u32, u32) {
        (self.width, self.height)
    }

    pub const fn device(&self) -> &ID3D11Device {
        &self.device
    }

    pub const fn context(&self) -> &ID3D11DeviceContext {
        &self.context
    }

    pub fn acquire_frame(&mut self, timeout_ms: u32) -> Result<AcquiredFrame> {
        unsafe {
            if self.frame_held {
                let _ = self.duplication.ReleaseFrame();
                self.frame_held = false;
            }
            let mut frame_info = DXGI_OUTDUPL_FRAME_INFO::default();
            let mut resource: Option<IDXGIResource> = None;
            if let Err(err) =
                self.duplication
                    .AcquireNextFrame(timeout_ms, &mut frame_info, &mut resource)
            {
                if err.code() == DXGI_ERROR_WAIT_TIMEOUT {
                    return Err(HostError::AcquireTimeout);
                }
                if err.code() == DXGI_ERROR_ACCESS_LOST {
                    return Err(HostError::AcquireFailed("access lost".to_string()));
                }
                return Err(HostError::AcquireFailed(format!("hr=0x{:08x} {}", err.code().0 as u32, err.message())));
            }
            let resource =
                resource.ok_or_else(|| HostError::AcquireFailed("no resource".to_string()))?;
            self.frame_held = true;
            let texture: ID3D11Texture2D = resource
                .cast()
                .map_err(|err| HostError::TextureCopy(err.message()))?;
            let info = DxgiFrameInfo {
                width: self.width,
                height: self.height,
                last_present_time_ns: frame_info.LastPresentTime as u64,
                accumulated_frames: frame_info.AccumulatedFrames,
                metadata_buffer_size: frame_info.TotalMetadataBufferSize,
            };
            Ok(AcquiredFrame { texture, info })
        }
    }

    pub fn release_frame(&mut self) -> Result<()> {
        unsafe {
            if self.frame_held {
                self.duplication
                    .ReleaseFrame()
                    .map_err(|err| HostError::AcquireFailed(format!("release hr=0x{:08x} {}", err.code().0 as u32, err.message())))?;
                self.frame_held = false;
            }
            Ok(())
        }
    }

    pub fn read_dirty_rects(&self, buffer: &mut [RECT]) -> Result<u32> {
        unsafe {
            let mut size_needed = 0_u32;
            let byte_len = std::mem::size_of_val(buffer) as u32;
            self.duplication
                .GetFrameDirtyRects(byte_len, buffer.as_mut_ptr(), &mut size_needed)
                .map_err(|err| HostError::AcquireFailed(format!("dirtyrects hr=0x{:08x} {}", err.code().0 as u32, err.message())))?;
            Ok(size_needed / std::mem::size_of::<RECT>() as u32)
        }
    }
}

impl Drop for DxgiCapture {
    fn drop(&mut self) {
        let _ = self.release_frame();
    }
}

#[cfg(feature = "net-session")]
/// Bagli masaustu output'larini DxgiCapture ile ayni siralamada numaralandirir —
/// monitor_id, capture output_index'iyle birebir eslesmeli yoksa client yanlis
/// monitore gecer. Tek adapter varsayimi capture ile ayni (hibrit GPU notu orada).
pub fn enumerate_outputs() -> Vec<riflo_protocol::MonitorInfo> {
    use windows::Win32::Graphics::Dxgi::{CreateDXGIFactory1, IDXGIFactory1};
    use windows::Win32::Graphics::Gdi::{
        EnumDisplaySettingsW, DEVMODEW, ENUM_CURRENT_SETTINGS,
    };
    unsafe {
        let mut out = Vec::new();
        let Ok(factory) = CreateDXGIFactory1::<IDXGIFactory1>() else {
            return out;
        };
        let Ok(adapter) = factory.EnumAdapters1(0) else {
            return out;
        };
        let mut monitor_id = 0u8;
        let mut idx = 0u32;
        loop {
            match adapter.EnumOutputs(idx) {
                Ok(output) => {
                    idx += 1;
                    if idx > 8 {
                        break;
                    }
                    let Ok(desc) = output.GetDesc() else { continue };
                    if !desc.AttachedToDesktop.as_bool() {
                        continue;
                    }
                    let rc = desc.DesktopCoordinates;
                    let width = (rc.right - rc.left).max(0) as u32;
                    let height = (rc.bottom - rc.top).max(0) as u32;
                    // primary masaustu koordinatlarinin orijinindedir
                    let primary = rc.left == 0 && rc.top == 0;
                    // yenileme hizi DXGI'de yok — ayni cihaz adiyla Win32'den sor
                    let name_len = desc
                        .DeviceName
                        .iter()
                        .position(|c| *c == 0)
                        .unwrap_or(desc.DeviceName.len());
                    let device_name = windows::core::PCWSTR(desc.DeviceName.as_ptr());
                    let _ = name_len;
                    let mut refresh_mhz = 60000u32;
                    let mut devmode = DEVMODEW {
                        dmSize: std::mem::size_of::<DEVMODEW>() as u16,
                        ..Default::default()
                    };
                    if EnumDisplaySettingsW(
                        device_name,
                        ENUM_CURRENT_SETTINGS,
                        &mut devmode,
                    )
                    .as_bool()
                        && devmode.dmDisplayFrequency > 0
                    {
                        refresh_mhz = devmode.dmDisplayFrequency * 1000;
                    }
                    out.push(riflo_protocol::MonitorInfo {
                        monitor_id,
                        width,
                        height,
                        refresh_mhz,
                        scale_x100: 100,
                        position_x: rc.left,
                        position_y: rc.top,
                        primary,
                    });
                    monitor_id = monitor_id.saturating_add(1);
                }
                Err(_) => break,
            }
        }
        out
    }
}

