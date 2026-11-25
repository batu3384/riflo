use std::collections::{HashMap, VecDeque};

use crate::{CoreError, Result};

pub const MAX_CURSOR_DIMENSION: u16 = 256;
pub const DEFAULT_CURSOR_CACHE_CAPACITY: usize = 32;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CursorBitmap {
    pub width: u16,
    pub height: u16,
    pub hotspot_x: i16,
    pub hotspot_y: i16,
    pub rgba: Vec<u8>,
}

impl CursorBitmap {
    pub fn new(
        width: u16,
        height: u16,
        hotspot_x: i16,
        hotspot_y: i16,
        rgba: Vec<u8>,
    ) -> Result<Self> {
        if width == 0
            || height == 0
            || width > MAX_CURSOR_DIMENSION
            || height > MAX_CURSOR_DIMENSION
            || usize::from(width) * usize::from(height) * 4 != rgba.len()
        {
            return Err(CoreError::CursorBitmapTooLarge);
        }
        Ok(Self {
            width,
            height,
            hotspot_x,
            hotspot_y,
            rgba,
        })
    }

    pub fn hash(&self) -> u64 {
        let mut hash = 0xcbf2_9ce4_8422_2325_u64;
        let mut mix = |byte: u8| {
            hash ^= u64::from(byte);
            hash = hash.wrapping_mul(0x0000_0100_0000_01b3);
        };
        for byte in self.width.to_be_bytes() {
            mix(byte);
        }
        for byte in self.height.to_be_bytes() {
            mix(byte);
        }
        for byte in self.hotspot_x.to_be_bytes() {
            mix(byte);
        }
        for byte in self.hotspot_y.to_be_bytes() {
            mix(byte);
        }
        for &byte in &self.rgba {
            mix(byte);
        }
        hash
    }
}

pub struct CursorCache {
    capacity: usize,
    entries: HashMap<u64, CursorBitmap>,
    order: VecDeque<u64>,
}

impl CursorCache {
    pub fn new(capacity: usize) -> Self {
        Self {
            capacity: capacity.max(1),
            entries: HashMap::new(),
            order: VecDeque::new(),
        }
    }

    pub fn insert(&mut self, bitmap: CursorBitmap) -> u64 {
        let hash = bitmap.hash();
        if !self.entries.contains_key(&hash) {
            while self.entries.len() >= self.capacity {
                if let Some(oldest) = self.order.pop_front() {
                    self.entries.remove(&oldest);
                } else {
                    break;
                }
            }
            self.order.push_back(hash);
        }
        self.entries.insert(hash, bitmap);
        hash
    }

    pub fn get(&self, hash: u64) -> Result<&CursorBitmap> {
        self.entries
            .get(&hash)
            .ok_or(CoreError::CursorCacheMiss(hash))
    }

    pub fn contains(&self, hash: u64) -> bool {
        self.entries.contains_key(&hash)
    }

    pub fn len(&self) -> usize {
        self.entries.len()
    }

    pub fn is_empty(&self) -> bool {
        self.entries.is_empty()
    }
}

impl Default for CursorCache {
    fn default() -> Self {
        Self::new(DEFAULT_CURSOR_CACHE_CAPACITY)
    }
}

#[derive(Debug, Clone, Copy, Default)]
pub struct CursorEncodeState {
    last_hash: Option<u64>,
}

impl CursorEncodeState {
    pub fn needs_bitmap(&mut self, bitmap: &CursorBitmap) -> (u64, bool) {
        let hash = bitmap.hash();
        let needs = self.last_hash != Some(hash);
        if needs {
            self.last_hash = Some(hash);
        }
        (hash, needs)
    }
}

pub struct ClipboardEchoFilter {
    last_sent_hash: Option<u64>,
    last_received_hash: Option<u64>,
}

impl Default for ClipboardEchoFilter {
    fn default() -> Self {
        Self::new()
    }
}

impl ClipboardEchoFilter {
    pub const fn new() -> Self {
        Self {
            last_sent_hash: None,
            last_received_hash: None,
        }
    }

    pub fn should_send(&mut self, content_hash: u64) -> bool {
        if self.last_received_hash == Some(content_hash) {
            return false;
        }
        if self.last_sent_hash == Some(content_hash) {
            return false;
        }
        self.last_sent_hash = Some(content_hash);
        true
    }

    pub fn should_apply_remote(&mut self, content_hash: u64) -> bool {
        if self.last_received_hash == Some(content_hash) {
            return false;
        }
        self.last_received_hash = Some(content_hash);
        true
    }
}
