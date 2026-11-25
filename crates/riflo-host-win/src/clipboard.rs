//! Windows pano entegrasyonu — metin odaklı, sequence number polling.
//! macOS ClipboardSync ile aynı sözleşme: değişimi poll ile yakala, loop prevention
//! son uygulanan uzak metinle.

use crate::error::HostError;

#[cfg(windows)]
use windows::Win32::Foundation::{HANDLE, HGLOBAL};
#[cfg(windows)]
#[cfg(windows)]
// windows crate CF_UNICODETEXT sabitini expose etmiyor — Win32 degeri 13
#[cfg(windows)]
const CF_UNICODETEXT: u32 = 13;

use windows::Win32::System::DataExchange::{
    CloseClipboard, GetClipboardData, GetClipboardSequenceNumber, IsClipboardFormatAvailable,
    OpenClipboard, SetClipboardData, EmptyClipboard,
};
#[cfg(windows)]
use windows::Win32::System::Memory::{GlobalAlloc, GlobalLock, GlobalUnlock, GMEM_MOVEABLE};

/// Windows panosu — thread-local kullanım; clipboard zaten serialized system resource.
#[cfg(windows)]
pub struct ClipboardSync {
    last_sequence: u32,
    last_applied_remote: Option<String>,
}

#[cfg(windows)]
impl Default for ClipboardSync {
    fn default() -> Self {
        Self::new()
    }
}

#[cfg(windows)]
impl ClipboardSync {
    pub fn new() -> Self {
        let seq = unsafe { GetClipboardSequenceNumber() };
        Self {
            last_sequence: seq,
            last_applied_remote: None,
        }
    }

    /// Pano değiştiyse yeni metni döner — yoksa None.
    /// Uzak-taraftan-uygulanan metinle aynıysa loop prevention: bildirmez.
    pub fn poll_local_change(&mut self) -> Option<String> {
        let seq = unsafe { GetClipboardSequenceNumber() };
        if seq == self.last_sequence {
            return None;
        }
        self.last_sequence = seq;
        let text = read_clipboard_text().ok()?;
        if text.is_empty() {
            return None;
        }
        if self.last_applied_remote.as_deref() == Some(text.as_str()) {
            return None;
        }
        Some(text)
    }

    /// Uzak metni panoya uygular — sonraki poll'da loop prevention için saklar.
    pub fn apply_remote(&mut self, text: &str) -> Result<(), HostError> {
        self.last_applied_remote = Some(text.to_string());
        write_clipboard_text(text)?;
        self.last_sequence = unsafe { GetClipboardSequenceNumber() };
        Ok(())
    }
}

#[cfg(windows)]
fn read_clipboard_text() -> Result<String, HostError> {
    unsafe {
        if IsClipboardFormatAvailable(CF_UNICODETEXT).is_err() {
            return Err(HostError::Clipboard("unicode format yok".into()));
        }
        OpenClipboard(None)
            .map_err(|err| HostError::Clipboard(format!("open: {err}")))?;
        let result = (|| {
            let handle = GetClipboardData(CF_UNICODETEXT)
                .map_err(|err| HostError::Clipboard(format!("get data: {err}")))?;
            let hmem = HGLOBAL(handle.0);
            if hmem.is_invalid() {
                return Err(HostError::Clipboard("bos handle".into()));
            }
            let ptr = GlobalLock(hmem);
            if ptr.is_null() {
                return Err(HostError::Clipboard("lock basarisiz".into()));
            }
            let mut len = 0usize;
            let wide = ptr as *const u16;
            while *wide.add(len) != 0 {
                len += 1;
            }
            let slice = std::slice::from_raw_parts(wide, len);
            let text = String::from_utf16_lossy(slice);
            let _ = GlobalUnlock(hmem);
            Ok(text)
        })();
        let _ = CloseClipboard();
        result
    }
}

#[cfg(windows)]
fn write_clipboard_text(text: &str) -> Result<(), HostError> {
    let wide: Vec<u16> = text.encode_utf16().chain(std::iter::once(0)).collect();
    let byte_len = wide.len() * 2;
    unsafe {
        OpenClipboard(None)
            .map_err(|err| HostError::Clipboard(format!("open: {err}")))?;
        let result = (|| {
            EmptyClipboard().map_err(|err| HostError::Clipboard(format!("empty: {err}")))?;
            let mem = GlobalAlloc(GMEM_MOVEABLE, byte_len)
                .map_err(|err| HostError::Clipboard(format!("alloc: {err}")))?;
            let ptr = GlobalLock(mem);
            if ptr.is_null() {
                return Err(HostError::Clipboard("lock basarisiz".into()));
            }
            std::ptr::copy_nonoverlapping(wide.as_ptr(), ptr as *mut u16, wide.len());
            let _ = GlobalUnlock(mem);
            // SetClipboardData basarili olursa sahiplik sisteme gecer — free etmiyoruz
            SetClipboardData(CF_UNICODETEXT, Some(HANDLE(mem.0)))
                .map_err(|err| HostError::Clipboard(format!("set data: {err}")))?;
            Ok(())
        })();
        let _ = CloseClipboard();
        result
    }
}

#[cfg(not(windows))]
pub struct ClipboardSync;
