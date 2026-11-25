use std::{
    collections::HashMap,
    sync::{
        Arc, Mutex,
        atomic::{AtomicI64, AtomicU64, Ordering},
    },
    time::{Duration, Instant},
};

use bytes::Bytes;
use bytes::BytesMut;
use riflo_protocol::{DatagramType, PingPayload, datagram_type, encode_ping, parse_ping};

use crate::connection::monotonic_time_ns;
use tokio::{
    sync::{mpsc, oneshot},
    task::JoinHandle,
    time::timeout,
};

use crate::{NetError, Result, RifloConnection};

type PendingPings = Arc<Mutex<HashMap<u64, (Instant, oneshot::Sender<Duration>)>>>;

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct DispatchStats {
    pub pings_sent: u64,
    pub pongs_received: u64,
    pub video_forwarded: u64,
    pub video_dropped: u64,
    pub audio_forwarded: u64,
    pub audio_dropped: u64,
}

pub struct DatagramDispatcher {
    connection: RifloConnection,
    pending: PendingPings,
    stats: Arc<DispatchCounters>,
    task: JoinHandle<()>,
}

#[derive(Default)]
struct DispatchCounters {
    pings_sent: AtomicU64,
    pongs_received: AtomicU64,
    clock_offset_ns: AtomicI64,
    video_forwarded: AtomicU64,
    video_dropped: AtomicU64,
    audio_forwarded: AtomicU64,
    audio_dropped: AtomicU64,
}

impl DatagramDispatcher {
    pub fn start(
        connection: RifloConnection,
        video_tx: mpsc::Sender<Bytes>,
        audio_tx: mpsc::Sender<Bytes>,
    ) -> Self {
        let pending: PendingPings = Arc::new(Mutex::new(HashMap::new()));
        let stats = Arc::new(DispatchCounters::default());
        let task = {
            let connection = connection.clone();
            let pending = Arc::clone(&pending);
            let stats = Arc::clone(&stats);
            tokio::spawn(async move {
                dispatch_loop(connection, video_tx, audio_tx, pending, stats).await;
            })
        };
        Self {
            connection,
            pending,
            stats,
            task,
        }
    }

    pub async fn measure_rtt(&self, timeout_duration: Duration) -> Result<Duration> {
        let ping = PingPayload {
            nonce: next_nonce(),
            sender_time_ns: 0,
            responder_time_ns: 0,
        };
        let (tx, rx) = oneshot::channel();
        let started = Instant::now();
        self.pending
            .lock()
            .map_err(|_| NetError::DispatcherPoisoned)?
            .insert(ping.nonce, (started, tx));
        let mut encoded = BytesMut::new();
        encode_ping(DatagramType::Ping, ping, &mut encoded)?;
        if let Err(err) = self.connection.send_datagram(encoded.freeze()) {
            if let Ok(mut pending) = self.pending.lock() {
                pending.remove(&ping.nonce);
            }
            return Err(err);
        }
        self.stats.pings_sent.fetch_add(1, Ordering::Relaxed);
        match timeout(timeout_duration, rx).await {
            Ok(Ok(rtt)) => Ok(rtt),
            Ok(Err(_)) => Err(NetError::Timeout),
            Err(_) => {
                if let Ok(mut pending) = self.pending.lock() {
                    pending.remove(&ping.nonce);
                }
                Err(NetError::Timeout)
            }
        }
    }

    pub fn host_clock_offset_ns(&self) -> Option<i64> {
        let offset = self.stats.clock_offset_ns.load(Ordering::Relaxed);
        if offset == 0 && self.stats.pongs_received.load(Ordering::Relaxed) == 0 {
            return None;
        }
        Some(offset)
    }

    pub fn loss_permille(&self) -> u16 {
        let sent = self.stats.pings_sent.load(Ordering::Relaxed);
        let received = self.stats.pongs_received.load(Ordering::Relaxed);
        if sent == 0 {
            return 0;
        }
        let lost = sent.saturating_sub(received);
        ((lost * 1000) / sent).min(1000) as u16
    }

    pub fn stats(&self) -> DispatchStats {
        DispatchStats {
            pings_sent: self.stats.pings_sent.load(Ordering::Relaxed),
            pongs_received: self.stats.pongs_received.load(Ordering::Relaxed),
            video_forwarded: self.stats.video_forwarded.load(Ordering::Relaxed),
            video_dropped: self.stats.video_dropped.load(Ordering::Relaxed),
            audio_forwarded: self.stats.audio_forwarded.load(Ordering::Relaxed),
            audio_dropped: self.stats.audio_dropped.load(Ordering::Relaxed),
        }
    }

    pub fn connection(&self) -> &RifloConnection {
        &self.connection
    }

    pub fn shutdown(self) {
        self.task.abort();
    }
}

impl Drop for DatagramDispatcher {
    fn drop(&mut self) {
        self.task.abort();
    }
}

async fn dispatch_loop(
    connection: RifloConnection,
    video_tx: mpsc::Sender<Bytes>,
    audio_tx: mpsc::Sender<Bytes>,
    pending: PendingPings,
    stats: Arc<DispatchCounters>,
) {
    loop {
        let datagram = match connection.read_datagram().await {
            Ok(datagram) => datagram,
            Err(_) => break,
        };
        let kind = match datagram_type(&datagram) {
            Ok(kind) => kind,
            Err(_) => continue,
        };
        match kind {
            DatagramType::Ping => {
                if let Ok(mut ping) = parse_ping(&datagram, DatagramType::Ping) {
                    ping.responder_time_ns = monotonic_time_ns();
                    let mut encoded = BytesMut::new();
                    if encode_ping(DatagramType::Pong, ping, &mut encoded).is_ok() {
                        let _ = connection.send_datagram(encoded.freeze());
                    }
                }
            }
            DatagramType::Pong => {
                if let Ok(pong) = parse_ping(&datagram, DatagramType::Pong) {
                    let entry = pending
                        .lock()
                        .ok()
                        .and_then(|mut pending| pending.remove(&pong.nonce));
                    if let Some((started, tx)) = entry {
                        stats.pongs_received.fetch_add(1, Ordering::Relaxed);
                        let rtt = started.elapsed();
                        // NTP-tipi ofset: host_now ≈ client_now + offset
                        let now_client = monotonic_time_ns();
                        let estimated = pong.responder_time_ns as i64 + (rtt.as_nanos() / 2) as i64
                            - now_client as i64;
                        stats.clock_offset_ns.store(estimated, Ordering::Relaxed);
                        let _ = tx.send(rtt);
                    }
                }
            }
            DatagramType::VideoFragment => match video_tx.try_send(datagram) {
                Ok(()) => {
                    stats.video_forwarded.fetch_add(1, Ordering::Relaxed);
                }
                Err(_) => {
                    stats.video_dropped.fetch_add(1, Ordering::Relaxed);
                }
            },
            DatagramType::Audio => match audio_tx.try_send(datagram) {
                Ok(()) => {
                    stats.audio_forwarded.fetch_add(1, Ordering::Relaxed);
                }
                Err(_) => {
                    stats.audio_dropped.fetch_add(1, Ordering::Relaxed);
                }
            },
        }
    }
}

fn next_nonce() -> u64 {
    static NONCE: AtomicU64 = AtomicU64::new(1);
    NONCE.fetch_add(1, Ordering::Relaxed)
}
