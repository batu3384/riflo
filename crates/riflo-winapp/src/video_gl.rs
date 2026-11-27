//! NV12 video GPU renderer — egui PaintCallback ile OpenGL'de.
//! macOS MetalRenderer'a denk gelir: Y+UV texture, BT.709 full-range shader.

#[cfg(windows)]
fn vlog(msg: &str) {
    crate::app::uilog(msg);
}
#[cfg(not(windows))]
fn vlog(msg: &str) {
    eprintln!("{msg}");
}

use std::sync::Arc;
use std::sync::Mutex;

/// Son decode edilmiş kare — decoder thread yazar, egui okur.
pub struct SharedFrame {
    pub nv12: Vec<u8>,
    pub width: u32,
    pub height: u32,
    /// frame sayacı — aynı frame'i tekrar yüklememek için
    pub seq: u64,
}

pub type SharedFrameSlot = Arc<Mutex<Option<SharedFrame>>>;

pub fn new_shared_frame() -> SharedFrameSlot {
    Arc::new(Mutex::new(None))
}

/// GPU kaynakları — gl context'te bir kez kurulur, PaintCallback closure'ları
/// Arc üzerinden paylaşır. İç state Mutex ile korunur (callback'ler paint
/// thread'inde sıralı çağrılır ama paylaşım kolaylığı için).
pub struct Nv12Renderer {
    inner: Mutex<Option<GlState>>,
    frame: SharedFrameSlot,
    last_seq: Mutex<u64>,
}

struct GlState {
    program: eframe::glow::Program,
    y_tex: eframe::glow::Texture,
    uv_tex: eframe::glow::Texture,
    vao: eframe::glow::VertexArray,
    tex_w: u32,
    tex_h: u32,
}

use eframe::glow::HasContext;

const VS: &str = r#"#version 100
precision mediump float;
attribute vec2 pos;
attribute vec2 uv;
varying vec2 vuv;
void main() {
    vuv = uv;
    gl_Position = vec4(pos, 0.0, 1.0);
}
"#;

// BT.709 full range — VideoToolbox yuvj420p standardı (render.rs ile aynı matris)
const FS: &str = r#"#version 100
precision mediump float;
varying vec2 vuv;
uniform sampler2D ytex;
uniform sampler2D uvtex;
void main() {
    float y = texture2D(ytex, vuv).r;
    vec2 uvp = texture2D(uvtex, vuv).rg;
    float u = uvp.x - 0.5;
    float v = uvp.y - 0.5;
    float r = y + v * 1.5748;
    float g = y - u * 0.1873 - v * 0.4681;
    float b = y + u * 1.8556;
    gl_FragColor = vec4(clamp(vec3(r, g, b), 0.0, 1.0), 1.0);
}
"#;

impl Nv12Renderer {
    pub fn new(frame: SharedFrameSlot) -> Self {
        Self {
            inner: Mutex::new(None),
            frame,
            last_seq: Mutex::new(0),
        }
    }

    fn ensure_gl(&self, gl: &eframe::glow::Context) {
        let mut guard = self.inner.lock().unwrap();
        if guard.is_some() {
            return;
        }
        unsafe {
            let program = gl.create_program().expect("gl program");
            let vs = gl.create_shader(eframe::glow::VERTEX_SHADER).expect("vs");
            gl.shader_source(vs, VS);
            gl.compile_shader(vs);
            if !gl.get_shader_compile_status(vs) {
                vlog(&format!("video-gl: vs hata {}", gl.get_shader_info_log(vs)));
                return;
            }
            let fs = gl.create_shader(eframe::glow::FRAGMENT_SHADER).expect("fs");
            gl.shader_source(fs, FS);
            gl.compile_shader(fs);
            if !gl.get_shader_compile_status(fs) {
                vlog(&format!("video-gl: fs hata {}", gl.get_shader_info_log(fs)));
                return;
            }
            gl.attach_shader(program, vs);
            gl.attach_shader(program, fs);
            gl.link_program(program);
            if !gl.get_program_link_status(program) {
                vlog(&format!("video-gl: link hata {}", gl.get_program_info_log(program)));
                return;
            }
            let y_tex = gl.create_texture().expect("ytex");
            let uv_tex = gl.create_texture().expect("uvtex");
            let vao = gl.create_vertex_array().expect("vao");
            vlog("video-gl: gl state kuruldu");
            *guard = Some(GlState {
                program,
                y_tex,
                uv_tex,
                vao,
                tex_w: 0,
                tex_h: 0,
            });
        }
    }

    /// Frame'i GPU'ya yükle (yalnızca seq değiştiyse).
    fn upload(&self, gl: &eframe::glow::Context) {
        let frame = {
            let slot = self.frame.lock().unwrap();
            slot.as_ref().map(|f| SharedFrame {
                nv12: f.nv12.clone(),
                width: f.width,
                height: f.height,
                seq: f.seq,
            })
        };
        let Some(frame) = frame else { return };
        {
            let last = self.last_seq.lock().unwrap();
            if *last == frame.seq {
                return;
            }
        }
        let mut guard = self.inner.lock().unwrap();
        let Some(state) = guard.as_mut() else { return };
        let (w, h) = (frame.width, frame.height);
        let need_size = (w * h + (w * h) / 2) as usize;
        if frame.nv12.len() < need_size {
            return;
        }
        unsafe {
            gl.active_texture(eframe::glow::TEXTURE0);
            gl.bind_texture(eframe::glow::TEXTURE_2D, Some(state.y_tex));
            gl.tex_parameter_i32(eframe::glow::TEXTURE_2D, eframe::glow::TEXTURE_MIN_FILTER, eframe::glow::LINEAR as i32);
            gl.tex_parameter_i32(eframe::glow::TEXTURE_2D, eframe::glow::TEXTURE_MAG_FILTER, eframe::glow::LINEAR as i32);
            gl.tex_parameter_i32(eframe::glow::TEXTURE_2D, eframe::glow::TEXTURE_WRAP_S, eframe::glow::CLAMP_TO_EDGE as i32);
            gl.tex_parameter_i32(eframe::glow::TEXTURE_2D, eframe::glow::TEXTURE_WRAP_T, eframe::glow::CLAMP_TO_EDGE as i32);
            gl.pixel_store_i32(eframe::glow::UNPACK_ALIGNMENT, 1);
            gl.tex_image_2d(
                eframe::glow::TEXTURE_2D,
                0,
                eframe::glow::R8 as i32,
                w as i32,
                h as i32,
                0,
                eframe::glow::RED,
                eframe::glow::UNSIGNED_BYTE,
                eframe::glow::PixelUnpackData::Slice(Some(&frame.nv12[..(w * h) as usize])),
            );
            gl.active_texture(eframe::glow::TEXTURE1);
            gl.bind_texture(eframe::glow::TEXTURE_2D, Some(state.uv_tex));
            gl.tex_parameter_i32(eframe::glow::TEXTURE_2D, eframe::glow::TEXTURE_MIN_FILTER, eframe::glow::LINEAR as i32);
            gl.tex_parameter_i32(eframe::glow::TEXTURE_2D, eframe::glow::TEXTURE_MAG_FILTER, eframe::glow::LINEAR as i32);
            gl.tex_parameter_i32(eframe::glow::TEXTURE_2D, eframe::glow::TEXTURE_WRAP_S, eframe::glow::CLAMP_TO_EDGE as i32);
            gl.tex_parameter_i32(eframe::glow::TEXTURE_2D, eframe::glow::TEXTURE_WRAP_T, eframe::glow::CLAMP_TO_EDGE as i32);
            gl.tex_image_2d(
                eframe::glow::TEXTURE_2D,
                0,
                eframe::glow::RG8 as i32,
                (w / 2) as i32,
                (h / 2) as i32,
                0,
                eframe::glow::RG,
                eframe::glow::UNSIGNED_BYTE,
                eframe::glow::PixelUnpackData::Slice(Some(&frame.nv12[(w * h) as usize..need_size])),
            );
            gl.bind_texture(eframe::glow::TEXTURE_2D, None);
            state.tex_w = w;
            state.tex_h = h;
            {
                use std::sync::atomic::{AtomicBool, Ordering};
                static LOGGED: AtomicBool = AtomicBool::new(false);
                if !LOGGED.swap(true, Ordering::Relaxed) {
                    let err = gl.get_error();
                    let probe: Vec<u8> = frame.nv12[..16.min(frame.nv12.len())].to_vec();
                    let uvprobe: Vec<u8> = frame.nv12[(w*h) as usize..((w*h) as usize + 16).min(frame.nv12.len())].to_vec();
                    vlog(&format!("video-gl: upload {}x{} err=0x{:x} y={:02x?} uv={:02x?}", w, h, err, probe, uvprobe));
                }
            }
        }
        *self.last_seq.lock().unwrap() = frame.seq;
    }

    /// egui paint callback üret — verilen rect'e fullscreen-triangle benzeri
    /// quad çizer. NDC hesabı paint info'daki ekran boyutundan yapılır.
    pub fn paint_callback(self: &Arc<Self>, rect: eframe::egui::Rect) -> eframe::egui::Shape {
        let this = Arc::clone(self);
        eframe::egui::Shape::Callback(eframe::egui::PaintCallback {
            rect,
            callback: Arc::new(eframe::egui_glow::CallbackFn::new(move |info, painter| {
                {
                    use std::sync::atomic::{AtomicBool, Ordering};
                    static LOGGED: AtomicBool = AtomicBool::new(false);
                    if !LOGGED.swap(true, Ordering::Relaxed) {
                        vlog("video-gl: paint callback ilk cagri");
                    }
                }
                let gl = painter.gl();
                this.ensure_gl(gl);
                this.upload(gl);
                let guard = this.inner.lock().unwrap();
                let Some(state) = guard.as_ref() else { return };
                if state.tex_w == 0 {
                    return;
                }
                // rect → ndc: info.screen_size_px fiziksel px
                let [sw, sh] = info.screen_size_px;
                let ppp = info.pixels_per_point;
                let x0 = rect.min.x * ppp;
                let y0 = rect.min.y * ppp;
                let x1 = rect.max.x * ppp;
                let y1 = rect.max.y * ppp;
                let ndc_x0 = (x0 / sw as f32) * 2.0 - 1.0;
                let ndc_x1 = (x1 / sw as f32) * 2.0 - 1.0;
                // gl y ekseni yukarı — egui yukarıdan aşağı
                let ndc_y0 = 1.0 - (y0 / sh as f32) * 2.0;
                let ndc_y1 = 1.0 - (y1 / sh as f32) * 2.0;
                unsafe {
                    gl.use_program(Some(state.program));
                    gl.active_texture(eframe::glow::TEXTURE0);
                    gl.bind_texture(eframe::glow::TEXTURE_2D, Some(state.y_tex));
                    gl.active_texture(eframe::glow::TEXTURE1);
                    gl.bind_texture(eframe::glow::TEXTURE_2D, Some(state.uv_tex));
                    if let Some(loc) = gl.get_uniform_location(state.program, "ytex") {
                        gl.uniform_1_i32(Some(&loc), 0);
                    }
                    if let Some(loc) = gl.get_uniform_location(state.program, "uvtex") {
                        gl.uniform_1_i32(Some(&loc), 1);
                    }
                    gl.bind_vertex_array(Some(state.vao));
                    // quad vertex'leri attribute'a yazılacak — buffer yerine
                    // attribute pointer ile basit tutuyoruz (eski gl yok):
                    // vertex buffer oluşturup her seferinde doldur
                    // interleaved: (pos.x, pos.y, uv.x, uv.y) × 4 — strip sırası
                    // sol-alt, sağ-alt, sol-üst, sağ-üst; uv texture yönüne göre
                    let verts: [f32; 16] = [
                        ndc_x0, ndc_y1, 0.0, 1.0,
                        ndc_x1, ndc_y1, 1.0, 1.0,
                        ndc_x0, ndc_y0, 0.0, 0.0,
                        ndc_x1, ndc_y0, 1.0, 0.0,
                    ];
                    let vb = gl.create_buffer().expect("vb");
                    gl.bind_buffer(eframe::glow::ARRAY_BUFFER, Some(vb));
                    gl.buffer_data_u8_slice(
                        eframe::glow::ARRAY_BUFFER,
                        std::slice::from_raw_parts(verts.as_ptr() as *const u8, 64),
                        eframe::glow::STREAM_DRAW,
                    );
                    let pos_attrib = gl.get_attrib_location(state.program, "pos").expect("pos");
                    let uv_attrib = gl.get_attrib_location(state.program, "uv").expect("uv");
                    gl.enable_vertex_attrib_array(pos_attrib);
                    gl.vertex_attrib_pointer_f32(pos_attrib, 2, eframe::glow::FLOAT, false, 16, 0);
                    gl.enable_vertex_attrib_array(uv_attrib);
                    gl.vertex_attrib_pointer_f32(uv_attrib, 2, eframe::glow::FLOAT, false, 16, 8);
                    gl.enable(eframe::glow::SCISSOR_TEST);
                    gl.scissor(x0 as i32, (sh as f32 - y1) as i32, (x1 - x0) as i32, (y1 - y0) as i32);
                    gl.draw_arrays(eframe::glow::TRIANGLE_STRIP, 0, 4);
                    gl.disable(eframe::glow::SCISSOR_TEST);
                    gl.disable_vertex_attrib_array(pos_attrib);
                    gl.disable_vertex_attrib_array(uv_attrib);
                    gl.delete_buffer(vb);
                    gl.bind_vertex_array(None);
                    gl.bind_texture(eframe::glow::TEXTURE_2D, None);
                    gl.active_texture(eframe::glow::TEXTURE0);
                    gl.bind_texture(eframe::glow::TEXTURE_2D, None);
                }
            })),
        })
    }
}

/// Frame'in egui rect'ine sığacak boyutu — aspect koruyarak letterbox.
pub fn fit_rect(avail: eframe::egui::Rect, vw: u32, vh: u32) -> eframe::egui::Rect {
    if vw == 0 || vh == 0 {
        return avail;
    }
    let va = avail.width() / avail.height();
    let fa = vw as f32 / vh as f32;
    if fa > va {
        let h = avail.width() / fa;
        let y = avail.min.y + (avail.height() - h) / 2.0;
        eframe::egui::Rect::from_min_size(eframe::egui::pos2(avail.min.x, y), eframe::egui::vec2(avail.width(), h))
    } else {
        let w = avail.height() * fa;
        let x = avail.min.x + (avail.width() - w) / 2.0;
        eframe::egui::Rect::from_min_size(eframe::egui::pos2(x, avail.min.y), eframe::egui::vec2(w, avail.height()))
    }
}
