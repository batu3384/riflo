//! Capture/encode zamanlama hesapları — platformdan bağımsız, test edilebilir.

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) struct FrameTiming {
    pub(crate) frame_duration_hns: i64,
    pub(crate) frame_interval_ns: u64,
    pub(crate) acquire_timeout_ms: u32,
}

/// Runtime fps değerinden encoder sample duration, pacing interval ve DXGI
/// acquire timeout'unu tek yerden türetir. Sıfır fps hiçbir zaman bölme/content
/// cadence hatası üretmez; 1fps'e clamp edilir.
pub(crate) fn frame_timing(fps: u32) -> FrameTiming {
    let fps = fps.max(1);
    let fps64 = u64::from(fps);
    FrameTiming {
        frame_duration_hns: (10_000_000_u64 / fps64) as i64,
        frame_interval_ns: 1_000_000_000_u64 / fps64,
        // timeout throughput'u throttle etmez; yalnızca idle wake üst sınırıdır.
        // 30fps'te eski davranışla aynı 33ms, 60fps'te 16ms, 120fps'te 8ms.
        acquire_timeout_ms: (1000_u32 / fps).clamp(1, 33),
    }
}

#[cfg(test)]
mod tests {
    use super::frame_timing;

    #[test]
    fn fps_60_produces_nominal_frame_timing() {
        let timing = frame_timing(60);
        assert_eq!(timing.frame_duration_hns, 166_666);
        assert_eq!(timing.frame_interval_ns, 16_666_666);
        assert_eq!(timing.acquire_timeout_ms, 16);
    }

    #[test]
    fn fps_30_and_120_scale_timeout() {
        assert_eq!(frame_timing(30).acquire_timeout_ms, 33);
        assert_eq!(frame_timing(120).acquire_timeout_ms, 8);
    }

    #[test]
    fn zero_fps_is_clamped_instead_of_dividing_by_zero() {
        let timing = frame_timing(0);
        assert_eq!(timing.frame_duration_hns, 10_000_000);
        assert_eq!(timing.frame_interval_ns, 1_000_000_000);
        assert_eq!(timing.acquire_timeout_ms, 33);
    }
}
