//! Uzaktan oturum sırasında display/system uyku engelleme.
//! Legacy winapp tray davranışı: aktif oturum varken ES_DISPLAY_REQUIRED |
//! ES_SYSTEM_REQUIRED sürekli tutulur, son oturum kapanınca ES_CONTINUOUS'a dönülür.
//!
//! SetThreadExecutionState bayrağı çağıran thread'e aittir; tokio worker'larından
//! doğrudan çağırmak clear'in başka worker'a düşmesi halinde uyku engelini sızdırırdı.
//! Bu yüzden bayrağın tek sahibi özel power thread'idir.

#![cfg(windows)]

use std::sync::OnceLock;
use std::sync::mpsc::{Sender, channel};

use windows::Win32::System::Power::{
    ES_CONTINUOUS, ES_DISPLAY_REQUIRED, ES_SYSTEM_REQUIRED, EXECUTION_STATE,
    SetThreadExecutionState,
};

fn power_thread_main(rx: std::sync::mpsc::Receiver<bool>) {
    let mut active = false;
    while let Ok(wanted) = rx.recv() {
        if wanted == active {
            continue;
        }
        unsafe {
            if wanted {
                let _ = SetThreadExecutionState(EXECUTION_STATE(
                    ES_CONTINUOUS.0 | ES_DISPLAY_REQUIRED.0 | ES_SYSTEM_REQUIRED.0,
                ));
            } else {
                let _ = SetThreadExecutionState(ES_CONTINUOUS);
            }
        }
        active = wanted;
    }
}

fn command_sender() -> Option<&'static Sender<bool>> {
    static SENDER: OnceLock<Option<Sender<bool>>> = OnceLock::new();
    SENDER
        .get_or_init(|| {
            let (tx, rx) = channel();
            std::thread::Builder::new()
                .name("riflo-power-state".to_string())
                .spawn(move || power_thread_main(rx))
                .ok()
                .map(|_| tx)
        })
        .as_ref()
}

/// İdempotent execution-state güncellemesi. Process/thread sonlanırsa Windows
/// bayrağı kendisi temizler; normal çıkışta son oturum kapanışı false gönderir.
pub fn set_session_keep_awake(active: bool) {
    if let Some(sender) = command_sender() {
        let _ = sender.send(active);
    }
}
