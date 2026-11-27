// webview creation'i pencere gorunur olduktan sonraya tasima testi
use tao::{
    event::{Event, WindowEvent},
    event_loop::{ControlFlow, EventLoop},
    window::WindowBuilder,
};
use wry::WebViewBuilder;

fn main() -> wry::Result<()> {
    let event_loop = EventLoop::new();
    let window = WindowBuilder::new().build(&event_loop).unwrap();
    // once gorunur yap — webview2 hic gosterilmemis hwnd'i reddediyor
    window.set_visible(true);

    let mut webview = None;
    event_loop.run(move |event, _, control_flow| {
        *control_flow = ControlFlow::Wait;
        match event {
            Event::WindowEvent {
                event: WindowEvent::CloseRequested,
                ..
            } => *control_flow = ControlFlow::Exit,
            Event::RedrawRequested(_) | Event::Resumed => {
                if webview.is_none() {
                    let wv = WebViewBuilder::new()
                        .with_html("<html><body style='background:#1a5cff;color:#fff;font-size:40px;display:flex;align-items:center;justify-content:center;height:100vh;margin:0'>WRY TEST OK</body></html>")
                        .build(&window);
                    match wv {
                        Ok(w) => {
                            eprintln!("webview build TAMAM");
                            webview = Some(w);
                        }
                        Err(e) => {
                            eprintln!("webview build HATA: {e:?}");
                        }
                    }
                }
            }
            _ => {}
        }
    });
}
