//! Basit teşhis logu — winapp'in uilog'uyla aynı dosyaya yazar.
use std::sync::atomic::{AtomicU32, Ordering};

/// İlk birkaç çağrıyı %LOCALAPPDATA%\riflo-ui.log'a yazar (decode teşhisi).
pub fn dlog(msg: &str) {
    static COUNT: AtomicU32 = AtomicU32::new(0);
    if COUNT.fetch_add(1, Ordering::Relaxed) >= 40 {
        return;
    }
    use std::io::Write;
    let _ = writeln!(std::io::stdout().lock(), "{msg}");
    let Ok(dir) = std::env::var("LOCALAPPDATA") else {
        return;
    };
    let path = format!("{dir}\\riflo-ui.log");
    if let Ok(mut file) = std::fs::OpenOptions::new()
        .create(true)
        .append(true)
        .open(path)
    {
        let _ = writeln!(file, "{msg}");
    }
}
