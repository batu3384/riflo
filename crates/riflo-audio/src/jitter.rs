use std::collections::BTreeMap;

pub const MIN_TARGET_DEPTH_PACKETS: u32 = 2;
pub const MAX_TARGET_DEPTH_PACKETS: u32 = 12;
pub const DEFAULT_TARGET_DEPTH_PACKETS: u32 = 3;
pub const PACKET_DURATION_US: u32 = 20_000;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct JitterBufferConfig {
    pub min_depth: u32,
    pub max_depth: u32,
    pub initial_depth: u32,
}

impl Default for JitterBufferConfig {
    fn default() -> Self {
        Self {
            min_depth: MIN_TARGET_DEPTH_PACKETS,
            max_depth: MAX_TARGET_DEPTH_PACKETS,
            initial_depth: DEFAULT_TARGET_DEPTH_PACKETS,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PopResult {
    Packet,
    Concealed,
    Empty,
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct JitterStats {
    pub played: u64,
    pub concealed: u64,
    pub late: u64,
}

pub struct JitterBuffer {
    config: JitterBufferConfig,
    packets: BTreeMap<u32, Vec<u8>>,
    target_depth: u32,
    next_playout_seq: Option<u32>,
    stats: JitterStats,
    jitter_x16: u32,
    last_transit_us: Option<i64>,
}

impl JitterBuffer {
    pub fn new(config: JitterBufferConfig) -> Self {
        Self {
            config,
            packets: BTreeMap::new(),
            target_depth: config
                .initial_depth
                .clamp(config.min_depth, config.max_depth),
            next_playout_seq: None,
            stats: JitterStats::default(),
            jitter_x16: 0,
            last_transit_us: None,
        }
    }

    pub fn insert(&mut self, seq: u32, packet: &[u8], transit_us: i64) {
        if let Some(next) = self.next_playout_seq
            && seq_less(seq, next)
        {
            self.stats.late += 1;
            return;
        }
        if let Some(previous) = self.last_transit_us {
            let deviation = (transit_us - previous).unsigned_abs() as u32;
            let deviation_x16 = deviation.saturating_mul(16);
            self.jitter_x16 = self
                .jitter_x16
                .saturating_add(deviation_x16.saturating_sub(self.jitter_x16) / 16);
        }
        self.last_transit_us = Some(transit_us);
        if self.packets.len() >= 64 {
            if let Some(oldest) = self.packets.keys().next().copied() {
                self.packets.remove(&oldest);
            }
        }
        self.packets.entry(seq).or_insert_with(|| packet.to_vec());
    }

    pub fn pop(&mut self) -> (PopResult, Option<Vec<u8>>) {
        let next = match self.next_playout_seq {
            Some(next) => next,
            None => match self.packets.keys().next() {
                Some(first) if self.packets.len() as u32 >= self.target_depth => {
                    self.next_playout_seq = Some(*first);
                    *first
                }
                _ => return (PopResult::Empty, None),
            },
        };
        if let Some(packet) = self.packets.remove(&next) {
            self.stats.played += 1;
            self.next_playout_seq = Some(next.wrapping_add(1));
            self.adapt_depth();
            return (PopResult::Packet, Some(packet));
        }
        if let Some(newest) = self.packets.keys().next_back().copied()
            && seq_less(next, newest)
        {
            self.stats.concealed += 1;
            self.next_playout_seq = Some(next.wrapping_add(1));
            self.adapt_depth();
            return (PopResult::Concealed, None);
        }
        (PopResult::Empty, None)
    }

    pub fn target_depth(&self) -> u32 {
        self.target_depth
    }

    pub fn jitter_us(&self) -> u32 {
        self.jitter_x16 / 16
    }

    pub fn stats(&self) -> JitterStats {
        self.stats
    }

    pub fn buffered(&self) -> usize {
        self.packets.len()
    }

    fn adapt_depth(&mut self) {
        let jitter = self.jitter_us().min(500_000);
        let packet_span = jitter.div_ceil(PACKET_DURATION_US);
        let needed = packet_span.saturating_add(self.config.min_depth);
        self.target_depth = needed.clamp(self.config.min_depth, self.config.max_depth);
    }
}

fn seq_less(a: u32, b: u32) -> bool {
    a != b && b.wrapping_sub(a) < (1 << 31)
}
