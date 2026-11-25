use crate::usage;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum HostOs {
    MacOs,
    Windows,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ClientOs {
    MacOs,
    Windows,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum RemapMode {
    Physical,
    Natural,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct TranslatedKey {
    pub usage_id: u32,
    pub down: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum SuppressedMeta {
    None,
    Left,
    Right,
}

pub struct RemapEngine {
    mode: RemapMode,
    host: HostOs,
    client: ClientOs,
    meta_held: bool,
    suppressed_meta: SuppressedMeta,
    alt_pressed_for_combo: bool,
    combo_key: Option<u32>,
}

impl RemapEngine {
    pub const fn new(mode: RemapMode, host: HostOs, client: ClientOs) -> Self {
        Self {
            mode,
            host,
            client,
            meta_held: false,
            suppressed_meta: SuppressedMeta::None,
            alt_pressed_for_combo: false,
            combo_key: None,
        }
    }

    pub fn translate(&mut self, usage_id: u32, down: bool) -> Vec<TranslatedKey> {
        if self.mode == RemapMode::Physical || self.host == self.client_like() {
            return vec![TranslatedKey { usage_id, down }];
        }
        match (self.client, self.host) {
            (ClientOs::MacOs, HostOs::Windows) => self.translate_mac_to_windows(usage_id, down),
            (ClientOs::Windows, HostOs::MacOs) => self.translate_windows_to_mac(usage_id, down),
            _ => vec![TranslatedKey { usage_id, down }],
        }
    }

    const fn client_like(&self) -> HostOs {
        match self.client {
            ClientOs::MacOs => HostOs::MacOs,
            ClientOs::Windows => HostOs::Windows,
        }
    }

    fn press(&self, usage_id: u32, down: bool) -> Vec<TranslatedKey> {
        vec![TranslatedKey { usage_id, down }]
    }

    fn translate_mac_to_windows(&mut self, usage_id: u32, down: bool) -> Vec<TranslatedKey> {
        if usage_id == usage::KEY_LEFT_META || usage_id == usage::KEY_RIGHT_META {
            if down {
                self.meta_held = true;
                return self.press(
                    if usage_id == usage::KEY_LEFT_META {
                        usage::KEY_LEFT_CTRL
                    } else {
                        usage::KEY_RIGHT_CTRL
                    },
                    true,
                );
            }
            self.meta_held = false;
            let mut out = Vec::new();
            if self.combo_key.is_some() || self.alt_pressed_for_combo {
                out.push(TranslatedKey {
                    usage_id: usage::KEY_LEFT_ALT,
                    down: false,
                });
                self.alt_pressed_for_combo = false;
                self.combo_key = None;
                return out;
            }
            let ctrl = if self.suppressed_meta == SuppressedMeta::None {
                if usage_id == usage::KEY_LEFT_META {
                    usage::KEY_LEFT_CTRL
                } else {
                    usage::KEY_RIGHT_CTRL
                }
            } else {
                self.suppressed_meta = SuppressedMeta::None;
                return out;
            };
            out.push(TranslatedKey {
                usage_id: ctrl,
                down: false,
            });
            return out;
        }

        if down && self.meta_held {
            if let Some((special_key, hold_alt)) = special_combo(usage_id) {
                let mut out = Vec::new();
                out.push(TranslatedKey {
                    usage_id: usage::KEY_LEFT_CTRL,
                    down: false,
                });
                out.push(TranslatedKey {
                    usage_id: usage::KEY_LEFT_ALT,
                    down: true,
                });
                self.alt_pressed_for_combo = hold_alt;
                self.combo_key = Some(usage_id);
                self.suppressed_meta = SuppressedMeta::Left;
                out.push(TranslatedKey {
                    usage_id: special_key,
                    down: true,
                });
                return out;
            }
        }
        if !down && self.combo_key == Some(usage_id) {
            if let Some((special_key, _)) = special_combo(usage_id) {
                let mut out = Vec::new();
                out.push(TranslatedKey {
                    usage_id: special_key,
                    down: false,
                });
                out.push(TranslatedKey {
                    usage_id: usage::KEY_LEFT_ALT,
                    down: false,
                });
                out.push(TranslatedKey {
                    usage_id: usage::KEY_LEFT_CTRL,
                    down: true,
                });
                self.alt_pressed_for_combo = false;
                self.combo_key = None;
                return out;
            }
        }
        self.press(usage_id, down)
    }

    fn translate_windows_to_mac(&mut self, usage_id: u32, down: bool) -> Vec<TranslatedKey> {
        let translated = match usage_id {
            usage::KEY_LEFT_CTRL => usage::KEY_LEFT_META,
            usage::KEY_RIGHT_CTRL => usage::KEY_RIGHT_META,
            usage::KEY_LEFT_META => usage::KEY_LEFT_CTRL,
            usage::KEY_RIGHT_META => usage::KEY_RIGHT_CTRL,
            other => other,
        };
        self.press(translated, down)
    }
}

fn special_combo(usage_id: u32) -> Option<(u32, bool)> {
    match usage_id {
        usage::KEY_Q => Some((usage::KEY_F4, true)),
        usage::KEY_TAB => Some((usage::KEY_TAB, true)),
        _ => None,
    }
}
