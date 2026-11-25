use std::time::Duration;

pub const DEFAULT_MIN_BITRATE: u32 = 500_000;
pub const DEFAULT_MAX_BITRATE: u32 = 40_000_000;
pub const DEFAULT_START_BITRATE: u32 = 8_000_000;
pub const LOSS_CONGESTION_PERMILLE: u16 = 30;
pub const JITTER_CONGESTION_US: u32 = 12_000;
pub const FPS_TIERS: [u16; 3] = [120, 60, 30];

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct AbrConfig {
    pub min_bitrate: u32,
    pub max_bitrate: u32,
    pub start_bitrate: u32,
    pub loss_congestion_permille: u16,
    pub jitter_congestion_us: u32,
    pub additive_increase_bps: u32,
    pub decrease_numerator: u32,
    pub decrease_denominator: u32,
    pub stable_intervals_for_recovery: u8,
    pub congested_intervals_for_fps_drop: u8,
}

impl Default for AbrConfig {
    fn default() -> Self {
        Self {
            min_bitrate: DEFAULT_MIN_BITRATE,
            max_bitrate: DEFAULT_MAX_BITRATE,
            start_bitrate: DEFAULT_START_BITRATE,
            loss_congestion_permille: LOSS_CONGESTION_PERMILLE,
            jitter_congestion_us: JITTER_CONGESTION_US,
            additive_increase_bps: 500_000,
            decrease_numerator: 7,
            decrease_denominator: 10,
            stable_intervals_for_recovery: 10,
            congested_intervals_for_fps_drop: 2,
        }
    }
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct AbrMeasurement {
    pub rtt_us: Option<u32>,
    pub jitter_us: Option<u32>,
    pub loss_permille: Option<u16>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CongestionSignal {
    None,
    Loss,
    Jitter,
    LossAndJitter,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct AbrDecision {
    pub target_bitrate: u32,
    pub fps: u16,
    pub signal: CongestionSignal,
    pub bitrate_changed: bool,
    pub fps_changed: bool,
}

pub struct AbrController {
    config: AbrConfig,
    bitrate: u32,
    fps_tier: usize,
    stable_intervals: u8,
    congested_intervals: u8,
}

impl AbrController {
    pub fn new(config: AbrConfig) -> Self {
        let bitrate = config
            .start_bitrate
            .clamp(config.min_bitrate, config.max_bitrate);
        Self {
            config,
            bitrate,
            fps_tier: 0,
            stable_intervals: 0,
            congested_intervals: 0,
        }
    }

    pub fn decision(&self) -> AbrDecision {
        AbrDecision {
            target_bitrate: self.bitrate,
            fps: FPS_TIERS[self.fps_tier],
            signal: CongestionSignal::None,
            bitrate_changed: false,
            fps_changed: false,
        }
    }

    pub fn current_bitrate(&self) -> u32 {
        self.bitrate
    }

    pub fn current_fps(&self) -> u16 {
        FPS_TIERS[self.fps_tier]
    }

    pub fn update(&mut self, measurement: AbrMeasurement, _elapsed: Duration) -> AbrDecision {
        let signal = classify(measurement, self.config);
        let previous_bitrate = self.bitrate;
        let previous_tier = self.fps_tier;
        if signal != CongestionSignal::None {
            self.stable_intervals = 0;
            self.congested_intervals = self.congested_intervals.saturating_add(1);
            let decreased = u64::from(self.bitrate) * u64::from(self.config.decrease_numerator)
                / u64::from(self.config.decrease_denominator);
            self.bitrate = (decreased as u32).max(self.config.min_bitrate);
            if self.congested_intervals >= self.config.congested_intervals_for_fps_drop
                && self.fps_tier + 1 < FPS_TIERS.len()
            {
                self.fps_tier += 1;
                self.congested_intervals = 0;
            }
        } else {
            self.congested_intervals = 0;
            self.stable_intervals = self.stable_intervals.saturating_add(1);
            if self.bitrate < self.config.max_bitrate {
                self.bitrate = self
                    .bitrate
                    .saturating_add(self.config.additive_increase_bps)
                    .min(self.config.max_bitrate);
            }
            if self.stable_intervals >= self.config.stable_intervals_for_recovery
                && self.fps_tier > 0
            {
                self.fps_tier -= 1;
                self.stable_intervals = 0;
            }
        }
        AbrDecision {
            target_bitrate: self.bitrate,
            fps: FPS_TIERS[self.fps_tier],
            signal,
            bitrate_changed: self.bitrate != previous_bitrate,
            fps_changed: self.fps_tier != previous_tier,
        }
    }
}

fn classify(measurement: AbrMeasurement, config: AbrConfig) -> CongestionSignal {
    let loss = measurement
        .loss_permille
        .is_some_and(|loss| loss >= config.loss_congestion_permille);
    let jitter = measurement
        .jitter_us
        .is_some_and(|jitter| jitter >= config.jitter_congestion_us);
    match (loss, jitter) {
        (true, true) => CongestionSignal::LossAndJitter,
        (true, false) => CongestionSignal::Loss,
        (false, true) => CongestionSignal::Jitter,
        (false, false) => CongestionSignal::None,
    }
}

pub struct RttJitterTracker {
    jitter_us: f64,
    previous_rtt_us: Option<u32>,
    sample_count: u32,
}

impl Default for RttJitterTracker {
    fn default() -> Self {
        Self::new()
    }
}

impl RttJitterTracker {
    pub const fn new() -> Self {
        Self {
            jitter_us: 0.0,
            previous_rtt_us: None,
            sample_count: 0,
        }
    }

    pub fn record(&mut self, rtt_us: u32) {
        if let Some(previous) = self.previous_rtt_us {
            let deviation = (i64::from(rtt_us) - i64::from(previous)).abs() as f64;
            self.jitter_us += (deviation - self.jitter_us) / 16.0;
        }
        self.previous_rtt_us = Some(rtt_us);
        self.sample_count = self.sample_count.saturating_add(1);
    }

    pub fn jitter_us(&self) -> Option<u32> {
        if self.sample_count >= 2 {
            Some(self.jitter_us.round() as u32)
        } else {
            None
        }
    }
}
