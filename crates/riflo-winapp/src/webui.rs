//! WebView tabanlı UI — wry (Windows: WebView2, macOS: WKWebView).
//! macOS SwiftUI arayüzünün birebir HTML/CSS/JS replikası assets/webui/ altında.
//! IPC: JS `window.ipc.postMessage` → Rust handler; Rust `evaluate_script` ile push.

use std::sync::mpsc::Sender;

/// WebUI'dan Rust'a gelen komutlar.
#[derive(Debug, serde::Deserialize)]
#[serde(tag = "cmd")]
pub enum UiCommand {
    #[serde(rename = "connect")]
    Connect { peer: String },
    #[serde(rename = "pair")]
    Pair { peer: String, pin: String },
    #[serde(rename = "open_connect_sheet")]
    OpenConnectSheet,
    #[serde(rename = "ready")]
    Ready,
}

pub struct WebUI {
    // ileride: device push kanalı vs
}

pub fn run() -> ! {
    use tao::event_loop::{ControlFlow, EventLoopBuilder};
    use tao::window::WindowBuilder;
    use wry::WebViewBuilder;

    let event_loop = EventLoopBuilder::new().build();
    let window = WindowBuilder::new()
        .with_title("Riflo")
        .with_inner_size(tao::dpi::LogicalSize::new(1140.0, 780.0))
        .with_min_inner_size(tao::dpi::LogicalSize::new(900.0, 600.0))
        .build(&event_loop)
        .expect("pencere");

    let html = include_str!("../assets/webui/index.html");
    let _webview = WebViewBuilder::new()
        .with_html(html)
        .with_ipc_handler(|req| {
            let body = req.body();
            eprintln!("ipc: {body}");
        })
        .with_transparent(false)
        .build(&window)
        .expect("webview");

    event_loop.run(move |event, _, control_flow| {
        *control_flow = ControlFlow::Wait;
        if let tao::event::Event::WindowEvent {
            event: tao::event::WindowEvent::CloseRequested,
            ..
        } = event
        {
            *control_flow = ControlFlow::Exit;
        }
    });
}
