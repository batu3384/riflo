//! BGRA → NV12 GPU dönüşümü — D3D11 VideoProcessor.
//! DXGI duplication texture'ı BGRA; donanım encoder MFT'leri NV12 ister.

use windows::Win32::Graphics::Direct3D11::{
    D3D11_BIND_RENDER_TARGET, D3D11_BIND_VIDEO_ENCODER, D3D11_TEXTURE2D_DESC,
    D3D11_USAGE_DEFAULT, D3D11_VIDEO_PROCESSOR_CONTENT_DESC, D3D11_VIDEO_PROCESSOR_INPUT_VIEW_DESC,
    D3D11_VIDEO_PROCESSOR_INPUT_VIEW_DESC_0, D3D11_VIDEO_PROCESSOR_OUTPUT_VIEW_DESC,
    D3D11_VIDEO_PROCESSOR_OUTPUT_VIEW_DESC_0, D3D11_VIDEO_PROCESSOR_STREAM,
    D3D11_VIDEO_USAGE_PLAYBACK_NORMAL, ID3D11Device, ID3D11DeviceContext, ID3D11Texture2D,
    ID3D11VideoContext, ID3D11VideoDevice, ID3D11VideoProcessor, ID3D11VideoProcessorEnumerator,
    ID3D11VideoProcessorInputView, ID3D11VideoProcessorOutputView, D3D11_VPIV_DIMENSION_TEXTURE2D,
    D3D11_VPOV_DIMENSION_TEXTURE2D, D3D11_TEX2D_VPIV, D3D11_TEX2D_VPOV,
    D3D11_VIDEO_FRAME_FORMAT_PROGRESSIVE,
};
use windows::Win32::Graphics::Dxgi::Common::{DXGI_FORMAT_B8G8R8A8_UNORM, DXGI_FORMAT_NV12, DXGI_RATIONAL, DXGI_SAMPLE_DESC};
use windows::core::Interface;

use crate::{HostError, Result};

pub struct Nv12Converter {
    video_device: ID3D11VideoDevice,
    video_context: ID3D11VideoContext,
    enumerator: ID3D11VideoProcessorEnumerator,
    processor: ID3D11VideoProcessor,
    // round-robin: encoder sample'i GPU referansi tuttugundan tek texture yarisi olur
    outputs: [ID3D11Texture2D; 2],
    output_views: [ID3D11VideoProcessorOutputView; 2],
    next: usize,
    width: u32,
    height: u32,
}

impl Nv12Converter {
    pub fn new(device: &ID3D11Device, context: &ID3D11DeviceContext, width: u32, height: u32) -> Result<Self> {
        Self::scaled(device, context, width, height, width, height)
    }

    /// Dinamik cozunurluk: input native boyutta kalir, output hedef boyuta olceklenir —
    /// D3D11 video processor donanimsal scaler'i conversion sirasinda ucretsiz uygular.
    /// ABR dusuk bant genisligi algiladiginda encode input'u boyutlandirmanin tek yolu.
    pub fn scaled(device: &ID3D11Device, context: &ID3D11DeviceContext, width: u32, height: u32, out_width: u32, out_height: u32) -> Result<Self> {
        unsafe {
            let video_device: ID3D11VideoDevice = device
                .cast()
                .map_err(|err| HostError::DeviceCreation(format!("video device cast hr=0x{:08x}", err.code().0 as u32)))?;
            let video_context: ID3D11VideoContext = context
                .cast()
                .map_err(|err| HostError::DeviceCreation(format!("video context cast hr=0x{:08x}", err.code().0 as u32)))?;
            let rate = DXGI_RATIONAL { Numerator: 60, Denominator: 1 };
            let desc = D3D11_VIDEO_PROCESSOR_CONTENT_DESC {
                InputFrameFormat: D3D11_VIDEO_FRAME_FORMAT_PROGRESSIVE,
                InputFrameRate: rate,
                InputWidth: width,
                InputHeight: height,
                OutputFrameRate: rate,
                OutputWidth: out_width,
                OutputHeight: out_height,
                Usage: D3D11_VIDEO_USAGE_PLAYBACK_NORMAL,
            };
            let enumerator = video_device
                .CreateVideoProcessorEnumerator(&desc)
                .map_err(|err| HostError::DeviceCreation(format!("vp enumerator hr=0x{:08x}", err.code().0 as u32)))?;
            let processor = video_device
                .CreateVideoProcessor(&enumerator, 0)
                .map_err(|err| HostError::DeviceCreation(format!("vp create hr=0x{:08x}", err.code().0 as u32)))?;
            let tex_desc = D3D11_TEXTURE2D_DESC {
                Width: out_width,
                Height: out_height,
                MipLevels: 1,
                ArraySize: 1,
                Format: DXGI_FORMAT_NV12,
                SampleDesc: DXGI_SAMPLE_DESC { Count: 1, Quality: 0 },
                Usage: D3D11_USAGE_DEFAULT,
                BindFlags: (D3D11_BIND_RENDER_TARGET.0 | D3D11_BIND_VIDEO_ENCODER.0) as u32,
                CPUAccessFlags: 0,
                MiscFlags: 0,
            };
            let mut outputs_vec = Vec::new();
            let mut views_vec = Vec::new();
            for _ in 0..2 {
                let mut tex = None;
                device
                    .CreateTexture2D(&tex_desc, None, Some(&mut tex))
                    .map_err(|err| HostError::DeviceCreation(format!("nv12 texture hr=0x{:08x}", err.code().0 as u32)))?;
                let tex = tex.ok_or(HostError::InvalidConfig("nv12 texture missing"))?;
                let ov_desc = D3D11_VIDEO_PROCESSOR_OUTPUT_VIEW_DESC {
                    ViewDimension: D3D11_VPOV_DIMENSION_TEXTURE2D,
                    Anonymous: D3D11_VIDEO_PROCESSOR_OUTPUT_VIEW_DESC_0 {
                        Texture2D: D3D11_TEX2D_VPOV { MipSlice: 0 },
                    },
                };
                let mut view = None;
                video_device
                    .CreateVideoProcessorOutputView(&tex, &enumerator, &ov_desc, Some(&mut view))
                    .map_err(|err| HostError::DeviceCreation(format!("vp output view hr=0x{:08x}", err.code().0 as u32)))?;
                let view = view.ok_or(HostError::InvalidConfig("vp output view missing"))?;
                outputs_vec.push(tex);
                views_vec.push(view);
            }
            let outputs: [ID3D11Texture2D; 2] = outputs_vec.try_into().map_err(|_| HostError::InvalidConfig("outputs"))?;
            let output_views: [ID3D11VideoProcessorOutputView; 2] = views_vec.try_into().map_err(|_| HostError::InvalidConfig("views"))?;
            Ok(Self {
                video_device,
                video_context,
                enumerator,
                processor,
                outputs,
                output_views,
                next: 0,
                width: out_width,
                height: out_height,
            })
        }
    }

    /// BGRA frame'i NV12'ye donusturur; encoder'a verilecek texture'u dondurur.
    pub fn convert(&mut self, input: &ID3D11Texture2D) -> Result<&ID3D11Texture2D> {
        unsafe {
            let iv_desc = D3D11_VIDEO_PROCESSOR_INPUT_VIEW_DESC {
                FourCC: 0,
                ViewDimension: D3D11_VPIV_DIMENSION_TEXTURE2D,
                Anonymous: D3D11_VIDEO_PROCESSOR_INPUT_VIEW_DESC_0 {
                    Texture2D: D3D11_TEX2D_VPIV { MipSlice: 0, ArraySlice: 0 },
                },
            };
            let mut input_view_opt = None;
            self
                .video_device
                .CreateVideoProcessorInputView(input, &self.enumerator, &iv_desc, Some(&mut input_view_opt))
                .map_err(|err| HostError::TextureCopy(format!("vp input view hr=0x{:08x}", err.code().0 as u32)))?;
            let input_view: ID3D11VideoProcessorInputView = input_view_opt.ok_or(HostError::TextureCopy("vp input view missing".into()))?;
            let idx = self.next;
            self.next = (self.next + 1) % 2;
            let stream = D3D11_VIDEO_PROCESSOR_STREAM {
                Enable: true.into(),
                OutputIndex: 0,
                InputFrameOrField: 0,
                PastFrames: 0,
                FutureFrames: 0,
                ppPastSurfaces: std::ptr::null_mut(),
                pInputSurface: std::mem::ManuallyDrop::new(Some(input_view)),
                ppFutureSurfaces: std::ptr::null_mut(),
                ppPastSurfacesRight: std::ptr::null_mut(),
                pInputSurfaceRight: std::mem::ManuallyDrop::new(None),
                ppFutureSurfacesRight: std::ptr::null_mut(),
            };
            self.video_context.VideoProcessorBlt(
                &self.processor,
                &self.output_views[idx],
                0,
                &[stream],
            );
            Ok(&self.outputs[idx])
        }
    }
}
