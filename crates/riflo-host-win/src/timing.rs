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

/// Pacing deadline'ını sabit takvime bağlar: bir önceki deadline üzerine tek
/// interval eklenir, encode başlangıcına yeniden çapalanmaz. Acquire bekleme
/// süresi interval bütçesinin DIŞINDA kaldığından, encode-start'a çapalamak her
/// kareye bekleme+overshoot'u ekler ve efektif hızı hedefin altına kilitlerdi
/// (60fps hedefinde wire'da ~30fps ölçülmüştü). Takvim çapalanınca bu ekstralar
/// rate kaybı yerine kare-kare jitter'a dönüşür; ortalama hız hedefe oturur.
///
/// Deadline geçmişe düştüyse (encoder acquire+encode'u interval'a sığdıramıyor)
/// birikmiş gecikme borcu pacing'i kalıcı devre dışı bırakmasın diye takvim
/// bu kareye çekilir — donanım zaten en hızlısını veriyordur, best-effort serbest
/// koşu doğru davranıştır. `None` giriş taze başlangıçtır (rebuild/ölçek/monitör
/// değişimi sonrası).
pub(crate) fn next_frame_deadline(
    previous: Option<std::time::Instant>,
    encode_started: std::time::Instant,
    interval_ns: u64,
) -> std::time::Instant {
    let interval = std::time::Duration::from_nanos(interval_ns);
    let base = previous.unwrap_or(encode_started);
    let next = base + interval;
    if next <= encode_started {
        encode_started + interval
    } else {
        next
    }
}

#[cfg(test)]
mod tests {
    use super::frame_timing;
    use super::next_frame_deadline;
    use std::time::{Duration, Instant};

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

    /// 60fps interval, iş yükü bütçeye sığıyor: deadline sabit takvimde ilerler,
    /// acquire bekleme süresi rate'e EKLENMEZ. Eski encode-start çapası olsaydı
    /// her kare 16.67ms+bekleme olurdu; takvim çapasında ardışık deadline'lar
    /// tam interval aralıklıdır.
    #[test]
    fn deadline_stays_on_fixed_schedule_when_work_fits_budget() {
        let interval = 16_666_666_u64; // 60fps
        let t0 = Instant::now();
        // ilk kare: previous yok — encode_start + interval
        let d1 = next_frame_deadline(None, t0, interval);
        assert_eq!(d1, t0 + Duration::from_nanos(interval));
        // acquire+encode 10ms sürdü, encode_start d1+10ms — iş bütçeye sığıyor;
        // bir sonraki deadline d1+interval olmalı, encode_start+interval DEĞİL
        let encode_started = d1 + Duration::from_millis(10);
        let d2 = next_frame_deadline(Some(d1), encode_started, interval);
        assert_eq!(d2, d1 + Duration::from_nanos(interval));
        // zincir uzun vadede drift etmez: 60 kare sonra deadline hâlâ takvimde
        let mut deadline = d1;
        for i in 1..60u64 {
            let started = deadline + Duration::from_millis(10);
            deadline = next_frame_deadline(Some(deadline), started, interval);
            assert_eq!(deadline, d1 + Duration::from_nanos(interval * i));
        }
    }

    /// Deadline geçmişe düştüyse (encoder yavaş) takvim bu kareye çekilir —
    /// aksi halde gecikme borcu birikir ve pacing kalıcı olarak devre dışı kalırdı.
    #[test]
    fn past_deadline_is_reanchored_instead_of_accumulating_debt() {
        let interval = 16_666_666_u64;
        let t0 = Instant::now();
        let d1 = t0 + Duration::from_nanos(interval);
        // encode deadline'dan 40ms geç başladı — takvim 2+ interval geride
        let encode_started = d1 + Duration::from_millis(40);
        let d2 = next_frame_deadline(Some(d1), encode_started, interval);
        assert_eq!(d2, encode_started + Duration::from_nanos(interval));
    }

    /// Deadline'a tam sınırda başlayan encode borç biriktirmez ama geleceğe de
    /// taşmaz — bir sonraki deadline yine takvimdedir.
    #[test]
    fn encode_starting_exactly_at_deadline_keeps_schedule() {
        let interval = 16_666_666_u64;
        let t0 = Instant::now();
        let d1 = t0 + Duration::from_nanos(interval);
        let d2 = next_frame_deadline(Some(d1), d1, interval);
        assert_eq!(d2, d1 + Duration::from_nanos(interval));
    }
}
