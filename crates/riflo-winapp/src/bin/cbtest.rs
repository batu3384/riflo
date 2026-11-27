//! minimal glow paint-callback repro — callback tetikleniyor mu?
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::Arc;

static COUNT: AtomicU64 = AtomicU64::new(0);

struct T;
impl eframe::App for T {
    fn update(&mut self, ctx: &eframe::egui::Context, _f: &mut eframe::Frame) {
        eframe::egui::CentralPanel::default().show(ctx, |ui| {
            let rect = ui.max_rect().shrink(100.0);
            ui.painter().add(eframe::egui::Shape::Callback(eframe::egui::PaintCallback {
                rect,
                callback: Arc::new(eframe::egui_glow::CallbackFn::new(move |_info, _painter| {
                    COUNT.fetch_add(1, Ordering::Relaxed);
                })),
            }));
            ui.label(format!("callback sayisi: {}", COUNT.load(Ordering::Relaxed)));
        });
    }
}

fn main() {
    std::thread::spawn(|| {
        std::thread::sleep(std::time::Duration::from_secs(4));
        let msg = format!("CBTEST-RESULT count={}", COUNT.load(Ordering::Relaxed));
        println!("{msg}");
        #[cfg(target_os = "windows")]
        {
            let dir = std::env::var("LOCALAPPDATA").unwrap_or_else(|_| "C:\\Temp".into());
            let _ = std::fs::write(format!("{dir}\\cbtest-out.txt"), msg);
        }
        std::process::exit(0);
    });
    let options = eframe::NativeOptions {
        renderer: eframe::Renderer::Glow,
        ..Default::default()
    };
    eframe::run_native("cbtest", options, Box::new(|_cc| Ok(Box::new(T)))).unwrap();
}
