//! D3D11 NV12 render pipeline — decoder çıktısını HWND swapchain'ine çizer.
//! Shader'lar runtime'da D3DCompile ile derlenir (FXC embed edilmez).

use windows::Win32::Foundation::HWND;
use windows::Win32::Graphics::Direct3D::Fxc::D3DCompile;
use windows::Win32::Graphics::Direct3D11::{
    D3D11_CREATE_DEVICE_BGRA_SUPPORT, D3D11_INPUT_ELEMENT_DESC, D3D11_INPUT_PER_VERTEX_DATA,
    D3D11_SAMPLER_DESC, D3D11_SDK_VERSION, D3D11_TEXTURE2D_DESC, D3D11_VIEWPORT,
    D3D11CreateDevice, ID3D11Device, ID3D11DeviceContext, ID3D11InputLayout,
    ID3D11PixelShader, ID3D11SamplerState, ID3D11Texture2D, ID3D11VertexShader,
};
use windows::Win32::Graphics::Dxgi::Common::{
    DXGI_FORMAT_NV12, DXGI_FORMAT_R8_UNORM, DXGI_FORMAT_R8G8_UNORM, DXGI_FORMAT_R32G32_FLOAT,
    DXGI_FORMAT_R8G8B8A8_UNORM, DXGI_SAMPLE_DESC,
};
use windows::Win32::Graphics::Dxgi::{
    DXGI_SWAP_CHAIN_DESC1, DXGI_SWAP_EFFECT_FLIP_DISCARD, DXGI_USAGE_RENDER_TARGET_OUTPUT,
    IDXGISwapChain1,
};
use windows::core::Interface;

use crate::{HostError, Result};

// fullscreen triangle — üç köşe, rasterizer kapsar; texcoord UV z-plane'ler için
const VS_SRC: &str = r"
struct VSOut { float4 pos : SV_POSITION; float2 uv : TEXCOORD0; };
VSOut main(uint vid : SV_VertexID) {
    float2 pos = float2((vid << 1) & 2, vid & 2) * 2.0 - 1.0;
    VSOut o;
    o.pos = float4(pos.x, -pos.y, 0, 1);
    o.uv = float2((vid << 1) & 2, 2 - (vid & 2)) / 2.0;
    return o;
}
";

// BT.709 FULL range NV12 → RGB — VideoToolbox yuvj420p üretimi full range;
// limited varsayımı renkleri soluk/kayık gösteriyordu
const PS_SRC: &str = r"
Texture2D yTex : register(t0);
Texture2D uvTex : register(t1);
SamplerState samp : register(s0);
float4 main(float4 pos : SV_POSITION, float2 uv : TEXCOORD0) : SV_TARGET {
    float y = yTex.Sample(samp, uv).r;
    float2 uvPair = uvTex.Sample(samp, uv).rg;
    float u = uvPair.x - 0.5;
    float v = uvPair.y - 0.5;
    float r = y + v * 1.5748;
    float g = y - u * 0.1873 - v * 0.4681;
    float b = y + u * 1.8556;
    return float4(saturate(float3(r, g, b)), 1.0);
}
";

pub struct D3D11Renderer {
    device: ID3D11Device,
    context: ID3D11DeviceContext,
    swapchain: IDXGISwapChain1,
    vertex_shader: ID3D11VertexShader,
    pixel_shader: ID3D11PixelShader,
    input_layout: ID3D11InputLayout,
    sampler: ID3D11SamplerState,
    width: u32,
    height: u32,
}

impl D3D11Renderer {
    pub fn new(hwnd: HWND, width: u32, height: u32) -> Result<Self> {
        unsafe {
            let swapchain_desc = DXGI_SWAP_CHAIN_DESC1 {
                Width: width,
                Height: height,
                Format: DXGI_FORMAT_R8G8B8A8_UNORM,
                Stereo: false.into(),
                SampleDesc: DXGI_SAMPLE_DESC {
                    Count: 1,
                    Quality: 0,
                },
                BufferUsage: DXGI_USAGE_RENDER_TARGET_OUTPUT,
                BufferCount: 2,
                Scaling: windows::Win32::Graphics::Dxgi::DXGI_SCALING_STRETCH,
                SwapEffect: DXGI_SWAP_EFFECT_FLIP_DISCARD,
                AlphaMode: windows::Win32::Graphics::Dxgi::Common::DXGI_ALPHA_MODE_IGNORE,
                Flags: 0,
            };
            let mut device: Option<ID3D11Device> = None;
            let swapchain: Option<IDXGISwapChain1> = None;
            let mut context: Option<ID3D11DeviceContext> = None;
            D3D11CreateDevice(
                None,
                windows::Win32::Graphics::Direct3D::D3D_DRIVER_TYPE_HARDWARE,
                windows::Win32::Foundation::HMODULE(std::ptr::null_mut()),
                D3D11_CREATE_DEVICE_BGRA_SUPPORT,
                None,
                D3D11_SDK_VERSION,
                Some(&mut device),
                None,
                Some(&mut context),
            )
            .map_err(|err| HostError::DeviceCreation(err.message()))?;
            let device = device.ok_or(HostError::DeviceCreation("no device".to_string()))?;
            let context = context.ok_or(HostError::DeviceCreation("no context".to_string()))?;
            // flip-model swapchain factory üzerinden yeniden oluşturulmalı — hwnd bağlama
            let dxgi_device: windows::Win32::Graphics::Dxgi::IDXGIDevice = device
                .cast()
                .map_err(|err| HostError::DeviceCreation(err.message()))?;
            let adapter = dxgi_device
                .GetAdapter()
                .map_err(|err| HostError::DeviceCreation(err.message()))?;
            let factory: windows::Win32::Graphics::Dxgi::IDXGIFactory2 = adapter
                .GetParent()
                .map_err(|err| HostError::DeviceCreation(err.message()))?;
            let swapchain1 = factory
                .CreateSwapChainForHwnd(&device, hwnd, &swapchain_desc, None, None)
                .map_err(|err| HostError::DeviceCreation(err.message()))?;
            let _ = swapchain;

            let (vertex_shader, input_layout) = compile_vertex_shader(&device)?;
            let pixel_shader = compile_pixel_shader(&device)?;
            let sampler = create_sampler(&device)?;

            Ok(Self {
                device,
                context,
                swapchain: swapchain1,
                vertex_shader,
                pixel_shader,
                input_layout,
                sampler,
                width,
                height,
            })
        }
    }

    /// NV12 frame'i swapchain'e çizer ve present eder.
    pub fn render_nv12(&self, nv12: &[u8], width: u32, height: u32) -> Result<()> {
        unsafe {
            if width == 0 || height == 0 {
                return Err(HostError::InvalidConfig("zero dimensions"));
            }
            let expected = (width as usize) * (height as usize) * 3 / 2;
            if nv12.len() < expected {
                return Err(HostError::InvalidConfig("nv12 buffer too small"));
            }
            let (y_texture, uv_texture) = self.upload_planes(nv12, width, height)?;

            let back_buffer: ID3D11Texture2D = self
                .swapchain
                .GetBuffer(0)
                .map_err(|err| HostError::TextureCopy(err.message()))?;
            let mut render_target = None;
            self.device
                .CreateRenderTargetView(&back_buffer, None, Some(&mut render_target))
                .map_err(|err| HostError::TextureCopy(err.message()))?;
            self.context.OMSetRenderTargets(Some(&[render_target]), None);

            let viewport = D3D11_VIEWPORT {
                TopLeftX: 0.0,
                TopLeftY: 0.0,
                Width: self.width as f32,
                Height: self.height as f32,
                MinDepth: 0.0,
                MaxDepth: 1.0,
            };
            self.context.RSSetViewports(Some(&[viewport]));

            let mut y_srv = None;
            self.device
                .CreateShaderResourceView(&y_texture, None, Some(&mut y_srv))
                .map_err(|err| HostError::TextureCopy(err.message()))?;
            let mut uv_srv = None;
            self.device
                .CreateShaderResourceView(&uv_texture, None, Some(&mut uv_srv))
                .map_err(|err| HostError::TextureCopy(err.message()))?;

            self.context
                .VSSetShader(&self.vertex_shader, None);
            self.context
                .PSSetShader(&self.pixel_shader, None);
            self.context
                .PSSetShaderResources(0, Some(&[y_srv, uv_srv]));
            self.context
                .PSSetSamplers(0, Some(&[Some(self.sampler.clone())]));
            self.context.IASetInputLayout(&self.input_layout);
            self.context.IASetPrimitiveTopology(
                windows::Win32::Graphics::Direct3D::D3D_PRIMITIVE_TOPOLOGY_TRIANGLELIST,
            );
            self.context.Draw(3, 0);
            self.swapchain
                .Present(1, windows::Win32::Graphics::Dxgi::DXGI_PRESENT(0))
                .ok()
                .map_err(|err| HostError::TextureCopy(err.message()))?;
            Ok(())
        }
    }

    unsafe fn upload_planes(
        &self,
        nv12: &[u8],
        width: u32,
        height: u32,
    ) -> Result<(ID3D11Texture2D, ID3D11Texture2D)> {
        {
            let y_size = (width * height) as usize;
            let y_desc = D3D11_TEXTURE2D_DESC {
                Width: width,
                Height: height,
                MipLevels: 1,
                ArraySize: 1,
                Format: DXGI_FORMAT_R8_UNORM,
                SampleDesc: DXGI_SAMPLE_DESC {
                    Count: 1,
                    Quality: 0,
                },
                Usage: windows::Win32::Graphics::Direct3D11::D3D11_USAGE_DEFAULT,
                BindFlags: windows::Win32::Graphics::Direct3D11::D3D11_BIND_SHADER_RESOURCE.0
                    as u32,
                CPUAccessFlags: 0,
                MiscFlags: 0,
            };
            let uv_width = width / 2;
            let uv_height = height / 2;
            let uv_desc = D3D11_TEXTURE2D_DESC {
                Width: uv_width,
                Height: uv_height,
                Format: DXGI_FORMAT_R8G8_UNORM,
                ..y_desc
            };

            let y_texture = create_and_upload_texture(
                &self.device,
                &self.context,
                &y_desc,
                &nv12[..y_size],
                width,
            )?;
            let uv_texture = create_and_upload_texture(
                &self.device,
                &self.context,
                &uv_desc,
                &nv12[y_size..],
                uv_width * 2,
            )?;
            Ok((y_texture, uv_texture))
        }
    }
}

// shortcut: NV12 tek texture iki-plane yerine ayrı texture'lar — DXGI_FORMAT_NV12 SRV
// luminance/chrominance view gerektirir; iki texture yaklaşımı daha açık ve driver-bağımsız
fn compile_vertex_shader(device: &ID3D11Device) -> Result<(ID3D11VertexShader, ID3D11InputLayout)> {
    unsafe {
        let mut blob = None;
        let mut errors = None;
        D3DCompile(
            VS_SRC.as_ptr().cast(),
            VS_SRC.len(),
            windows::core::s!("vs.hlsl"),
            None,
            None,
            windows::core::s!("main"),
            windows::core::s!("vs_4_0"),
            0,
            0,
            &mut blob,
            Some(&mut errors),
        )
        .map_err(|err| HostError::DeviceCreation(err.message()))?;
        let blob = blob.ok_or(HostError::DeviceCreation("vertex shader blob missing".to_string()))?;
        let bytecode = std::slice::from_raw_parts(blob.GetBufferPointer().cast(), blob.GetBufferSize());
        let mut vertex_shader = None;
        device
            .CreateVertexShader(bytecode, None, Some(&mut vertex_shader))
            .map_err(|err| HostError::DeviceCreation(err.message()))?;
        let vertex_shader = vertex_shader.ok_or(HostError::DeviceCreation("no vs object".to_string()))?;
        // vertex buffer yok — SV_VertexID kullanıyoruz; input layout boş ama gerekli
        let layout_desc = [D3D11_INPUT_ELEMENT_DESC {
            SemanticName: windows::core::s!("POSITION"),
            SemanticIndex: 0,
            Format: DXGI_FORMAT_R32G32_FLOAT,
            InputSlot: 0,
            AlignedByteOffset: 0,
            InputSlotClass: D3D11_INPUT_PER_VERTEX_DATA,
            InstanceDataStepRate: 0,
        }];
        let mut input_layout = None;
        device
            .CreateInputLayout(&layout_desc, bytecode, Some(&mut input_layout))
            .map_err(|err| HostError::DeviceCreation(err.message()))?;
        let input_layout = input_layout.ok_or(HostError::DeviceCreation("no input layout".to_string()))?;
        Ok((vertex_shader, input_layout))
    }
}

fn compile_pixel_shader(device: &ID3D11Device) -> Result<ID3D11PixelShader> {
    unsafe {
        let mut blob = None;
        let mut errors = None;
        D3DCompile(
            PS_SRC.as_ptr().cast(),
            PS_SRC.len(),
            windows::core::s!("ps.hlsl"),
            None,
            None,
            windows::core::s!("main"),
            windows::core::s!("ps_4_0"),
            0,
            0,
            &mut blob,
            Some(&mut errors),
        )
        .map_err(|err| HostError::DeviceCreation(err.message()))?;
        let blob = blob.ok_or(HostError::DeviceCreation("pixel shader blob missing".to_string()))?;
        let bytecode = std::slice::from_raw_parts(blob.GetBufferPointer().cast(), blob.GetBufferSize());
        let mut pixel_shader = None;
        device
            .CreatePixelShader(bytecode, None, Some(&mut pixel_shader))
            .map_err(|err| HostError::DeviceCreation(err.message()))?;
        pixel_shader.ok_or(HostError::DeviceCreation("no ps object".to_string()))
    }
}

fn create_sampler(device: &ID3D11Device) -> Result<ID3D11SamplerState> {
    unsafe {
        let desc = D3D11_SAMPLER_DESC {
            Filter: windows::Win32::Graphics::Direct3D11::D3D11_FILTER_MIN_MAG_MIP_LINEAR,
            AddressU: windows::Win32::Graphics::Direct3D11::D3D11_TEXTURE_ADDRESS_CLAMP,
            AddressV: windows::Win32::Graphics::Direct3D11::D3D11_TEXTURE_ADDRESS_CLAMP,
            AddressW: windows::Win32::Graphics::Direct3D11::D3D11_TEXTURE_ADDRESS_CLAMP,
            MipLODBias: 0.0,
            MaxAnisotropy: 1,
            ComparisonFunc: windows::Win32::Graphics::Direct3D11::D3D11_COMPARISON_NEVER,
            BorderColor: [0.0, 0.0, 0.0, 1.0],
            MinLOD: 0.0,
            MaxLOD: f32::MAX,
        };
        let mut sampler = None;
        device
            .CreateSamplerState(&desc, Some(&mut sampler))
            .map_err(|err| HostError::DeviceCreation(err.message()))?;
        sampler.ok_or(HostError::DeviceCreation("no sampler".to_string()))
    }
}

fn create_and_upload_texture(
    device: &ID3D11Device,
    context: &ID3D11DeviceContext,
    desc: &D3D11_TEXTURE2D_DESC,
    data: &[u8],
    row_bytes: u32,
) -> Result<ID3D11Texture2D> {
    unsafe {
        let mut texture = None;
        device
            .CreateTexture2D(desc, None, Some(&mut texture))
            .map_err(|err| HostError::TextureCopy(err.message()))?;
        let texture = texture.ok_or(HostError::TextureCopy("no texture object".to_string()))?;
        context.UpdateSubresource(&texture, 0, None, data.as_ptr().cast(), row_bytes, 0);
        Ok(texture)
    }
}

// format uyarısı: DXGI_FORMAT_NV12 import edildi ama iki-texture yaklaşımında kullanılmıyor — ileride zero-copy iyileştirmesi için tutulur
const _: u32 = DXGI_FORMAT_NV12.0 as u32;
