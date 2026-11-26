use crate::error::HostError;

#[cfg(windows)]
use windows::Win32::UI::Input::KeyboardAndMouse::{
    INPUT, INPUT_0, INPUT_KEYBOARD, INPUT_MOUSE, KEYBDINPUT, KEYBD_EVENT_FLAGS, KEYEVENTF_KEYUP,
    KEYEVENTF_SCANCODE, KEYEVENTF_UNICODE, MOUSEINPUT, MOUSE_EVENT_FLAGS, MOUSEEVENTF_HWHEEL, MOUSEEVENTF_LEFTDOWN,
    MOUSEEVENTF_LEFTUP, MOUSEEVENTF_MIDDLEDOWN, MOUSEEVENTF_MIDDLEUP, MOUSEEVENTF_MOVE,
    MOUSEEVENTF_RIGHTDOWN, MOUSEEVENTF_RIGHTUP, MOUSEEVENTF_VIRTUALDESK, MOUSEEVENTF_ABSOLUTE,
    MOUSEEVENTF_WHEEL, MOUSEEVENTF_XDOWN, MOUSEEVENTF_XUP, SendInput,
};

// windows crate XBUTTON sabitlerini expose etmiyor — Win32 değerleri (mouseData alanı)
#[cfg(windows)]
const XBUTTON1: u32 = 0x0001;
#[cfg(windows)]
const XBUTTON2: u32 = 0x0002;

#[cfg(windows)]
pub struct InputInjector;

#[cfg(windows)]
impl Default for InputInjector {
    fn default() -> Self {
        Self::new()
    }
}

#[cfg(windows)]
impl InputInjector {
    pub fn new() -> Self {
        Self
    }

    /// riflo_protocol::Self::UNICODE_FLAG ile aynı (protokol bağımlılığı bu derlemede isteğe bağlı).
    const UNICODE_FLAG: u32 = 0x8000_0000;

    pub fn inject_key(&self, usage_id: u32, down: bool) -> Result<(), HostError> {
        // Unicode metin tuşu: karakter düzenden bağımsız UTF-16 birimleri olarak basılır
        if usage_id & Self::UNICODE_FLAG != 0 {
            let Some(ch) = char::from_u32(usage_id & !Self::UNICODE_FLAG) else {
                return Ok(());
            };
            let mut units = [0u16; 2];
            let inputs: Vec<INPUT> = ch
                .encode_utf16(&mut units)
                .iter()
                .map(|unit| INPUT {
                    r#type: INPUT_KEYBOARD,
                    Anonymous: INPUT_0 {
                        ki: KEYBDINPUT {
                            wVk: Default::default(),
                            wScan: *unit,
                            dwFlags: KEYBD_EVENT_FLAGS(
                                KEYEVENTF_UNICODE.0 | if down { 0 } else { KEYEVENTF_KEYUP.0 },
                            ),
                            time: 0,
                            dwExtraInfo: 0,
                        },
                    },
                })
                .collect();
            return send(&inputs);
        }
        let Some(scancode) = riflo_input::windows::usage_to_scancode(usage_id) else {
            return Ok(());
        };
        let mut flags = KEYEVENTF_SCANCODE;
        if !down {
            flags |= KEYEVENTF_KEYUP;
        }
        let input = INPUT {
            r#type: INPUT_KEYBOARD,
            Anonymous: INPUT_0 {
                ki: KEYBDINPUT {
                    wVk: Default::default(),
                    wScan: scancode,
                    dwFlags: KEYBD_EVENT_FLAGS(flags.0),
                    time: 0,
                    dwExtraInfo: 0,
                },
            },
        };
        send(&[input])
    }

    pub fn inject_mouse_move_relative(&self, dx: i32, dy: i32) -> Result<(), HostError> {
        let input = mouse_input(dx, dy, MOUSEEVENTF_MOVE.0, 0);
        send(&[input])
    }

    pub fn inject_mouse_move_absolute(&self, x: i32, y: i32) -> Result<(), HostError> {
        let flags = MOUSEEVENTF_MOVE.0 | MOUSEEVENTF_ABSOLUTE.0 | MOUSEEVENTF_VIRTUALDESK.0;
        let input = mouse_input(x, y, flags, 0);
        send(&[input])
    }

    pub fn inject_mouse_button(&self, button: u8, down: bool) -> Result<(), HostError> {
        let (flags, data) = match (button, down) {
            (0, true) => (MOUSEEVENTF_LEFTDOWN.0, 0),
            (0, false) => (MOUSEEVENTF_LEFTUP.0, 0),
            (1, true) => (MOUSEEVENTF_RIGHTDOWN.0, 0),
            (1, false) => (MOUSEEVENTF_RIGHTUP.0, 0),
            (2, true) => (MOUSEEVENTF_MIDDLEDOWN.0, 0),
            (2, false) => (MOUSEEVENTF_MIDDLEUP.0, 0),
            (3, true) => (MOUSEEVENTF_XDOWN.0, XBUTTON1),
            (3, false) => (MOUSEEVENTF_XUP.0, XBUTTON1),
            (4, true) => (MOUSEEVENTF_XDOWN.0, XBUTTON2),
            (4, false) => (MOUSEEVENTF_XUP.0, XBUTTON2),
            _ => return Ok(()),
        };
        let input = mouse_input(0, 0, flags, data);
        send(&[input])
    }

    pub fn inject_scroll(&self, dx: i16, dy: i16) -> Result<(), HostError> {
        let mut inputs = Vec::with_capacity(2);
        if dy != 0 {
            // protokol birimi satırın 1/10'u; WHEEL_DELTA (120) bir satır → ×12, ince kaydırma
            inputs.push(mouse_input(0, 0, MOUSEEVENTF_WHEEL.0, (i32::from(dy) * 12) as u32));
        }
        if dx != 0 {
            inputs.push(mouse_input(0, 0, MOUSEEVENTF_HWHEEL.0, (i32::from(dx) * 12) as u32));
        }
        if inputs.is_empty() {
            return Ok(());
        }
        send(&inputs)
    }
}

#[cfg(windows)]
fn mouse_input(dx: i32, dy: i32, flags: u32, data: u32) -> INPUT {
    INPUT {
        r#type: INPUT_MOUSE,
        Anonymous: INPUT_0 {
            mi: MOUSEINPUT {
                dx,
                dy,
                mouseData: data,
                dwFlags: MOUSE_EVENT_FLAGS(flags),
                time: 0,
                dwExtraInfo: 0,
            },
        },
    }
}

#[cfg(windows)]
fn send(inputs: &[INPUT]) -> Result<(), HostError> {
    let sent = unsafe { SendInput(inputs, std::mem::size_of::<INPUT>() as i32) };
    if sent as usize == inputs.len() {
        Ok(())
    } else {
        Err(HostError::InputInjectionFailed {
            expected: inputs.len(),
            sent: sent as usize,
        })
    }
}
