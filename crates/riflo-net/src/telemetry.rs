use std::sync::Arc;
use std::time::Duration;

use iroh::endpoint::SendStream;
use riflo_core::{AbrController, AbrMeasurement, RttJitterTracker};
use riflo_protocol::{ConnectionPath, ControlMessage, TelemetrySnapshot};

use crate::{DatagramDispatcher, EncoderControl, Result, send_control_message};

pub struct TelemetryReporter {
    jitter: RttJitterTracker,
}

impl Default for TelemetryReporter {
    fn default() -> Self {
        Self::new()
    }
}

impl TelemetryReporter {
    pub const fn new() -> Self {
        Self {
            jitter: RttJitterTracker::new(),
        }
    }

    pub async fn measure(
        &mut self,
        dispatcher: &DatagramDispatcher,
        timeout_duration: Duration,
    ) -> TelemetrySnapshot {
        let rtt = dispatcher.measure_rtt(timeout_duration).await.ok();
        if let Some(rtt) = rtt {
            self.jitter.record(rtt.as_micros() as u32);
        }
        let loss = dispatcher.loss_permille();
        let stats = dispatcher.stats();
        if rtt.is_none() && stats.pings_sent == 0 {
            return TelemetrySnapshot::default();
        }
        TelemetrySnapshot {
            rtt_us: rtt.map(|value| value.as_micros() as u32),
            jitter_us: self.jitter.jitter_us(),
            loss_permille: if stats.pings_sent > 0 {
                Some(loss)
            } else {
                None
            },
            fps_x100: None,
            bitrate_bps: None,
            path: Some(ConnectionPath::Lan),
            codec: None,
        }
    }
}

pub fn apply_telemetry(
    snapshot: &TelemetrySnapshot,
    abr: &mut AbrController,
    encoder: &Arc<dyn EncoderControl>,
    elapsed: Duration,
) -> riflo_core::AbrDecision {
    let measurement = AbrMeasurement {
        rtt_us: snapshot.rtt_us,
        jitter_us: snapshot.jitter_us,
        loss_permille: snapshot.loss_permille,
    };
    let decision = abr.update(measurement, elapsed);
    if decision.bitrate_changed {
        encoder.set_target_bitrate(decision.target_bitrate);
    }
    if decision.fps_changed {
        encoder.set_target_fps(decision.fps);
    }
    decision
}

pub fn apply_control_message(message: &ControlMessage, encoder: &Arc<dyn EncoderControl>) -> bool {
    match message {
        ControlMessage::RequestKeyframe { .. } => {
            encoder.request_keyframe();
            true
        }
        _ => false,
    }
}

pub async fn report_once(
    reporter: &mut TelemetryReporter,
    dispatcher: &DatagramDispatcher,
    send: &mut SendStream,
    timeout_duration: Duration,
) -> Result<TelemetrySnapshot> {
    let snapshot = reporter.measure(dispatcher, timeout_duration).await;
    send_control_message(send, &ControlMessage::Telemetry(snapshot.clone())).await?;
    Ok(snapshot)
}
