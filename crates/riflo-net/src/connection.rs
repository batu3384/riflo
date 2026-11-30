use std::{
    collections::VecDeque,
    sync::{
        Arc,
        atomic::{AtomicU64, Ordering},
    },
    time::{Duration, Instant},
};

use bytes::Bytes;
use bytes::BytesMut;
use iroh::endpoint::{Connection, RecvStream, SendStream, VarInt};
use riflo_protocol::{
    DatagramType, PingPayload, STREAM_PREAMBLE_LEN, StreamKind, datagram_type, decode_preamble,
    encode_ping, encode_preamble, parse_ping,
};
use tokio::time::timeout;

use crate::{NetError, PeerId, Result};

/// Preamble'i kısmen okunmuş accept edilmiş stream — accept future'ı preamble
/// ortasında cancel edilirse ilerleme burada saklanır; sonraki `accept_bi_stream`
/// kaldığı bayttan devam eder. `filled` yalnızca tam kopyalanmış baytları sayar:
/// quinn read future'ı Pending düşerken hiç byte tüketmez, Ready dönüşünde
/// senkron kod günceller — cancel anında yerel durum her zaman doğrudur.
struct PartialAccept {
    send: SendStream,
    recv: RecvStream,
    buf: [u8; STREAM_PREAMBLE_LEN],
    filled: usize,
}

/// Accept ilerlemesinin drop guard'ı — explicit return path'lerinde defuse edilir,
/// dolayısıyla slot'a geri yazım YALNIZCA future cancel edildiğinde gerçekleşir.
/// Hata path'lerinde stream zaten kırıktır; resume edilmesi accept kuyruğunu
/// zehirlerdi, bu yüzden hatalar state'i bilerek drop eder.
struct AcceptProgressGuard {
    slot: Arc<std::sync::Mutex<Option<PartialAccept>>>,
    state: Option<PartialAccept>,
}

impl AcceptProgressGuard {
    fn defuse(&mut self) -> PartialAccept {
        self.state.take().expect("guard state present")
    }
}

impl Drop for AcceptProgressGuard {
    fn drop(&mut self) {
        if let Some(state) = self.state.take() {
            // stream accept kuyruğundan tüketildi — guard'siz drop'ta stream tamamen
            // kaybolurdu ve sıradaki accept bir SONRAKİ stream'i okurdu (host'un
            // Input'u Control sanması bug'ının kökü). std mutex: drop async olamaz.
            if let Ok(mut slot) = self.slot.lock() {
                *slot = Some(state);
            }
        }
    }
}

/// Reverse-asymmetry probe'unun sonucu — accept loop pairing niyetini session
/// akışından ayırt ederken kullanır.
pub enum ProbeOutcome {
    /// İlk stream accept edildi, preamble eksiksiz okundu.
    Stream(StreamKind, SendStream, RecvStream),
    /// Timeout içinde hiç stream gelmedi — hiçbir ilerleme tüketilmedi.
    Timeout,
    /// Accept ya da preamble okuma hatası — bağlantı kırık sayılmalı.
    Error(NetError),
}

#[derive(Clone)]
pub struct RifloConnection {
    inner: Connection,
    remote_peer: PeerId,
    rtt_measurement_lock: Arc<tokio::sync::Mutex<()>>,
    // accept edilip yanlış path'te olduğu anlaşılan stream'lerin geri konduğu
    // kuyruk — asimetrik trust senaryosunda accept loop pairing niyetini ancak
    // ilk stream'i accept ederek ayırt edebilir; session stream'i çıkarsa buraya
    // geri konur ve HostSession'ın accept'i şeffaf biçimde kuyruktan okur.
    // FIFO: birden çok pushback birikirse açılış sırası korunur.
    pushback: Arc<tokio::sync::Mutex<VecDeque<(StreamKind, SendStream, RecvStream)>>>,
    // cancellation-safe accept: probe timeout'u preamble ortasında düşerse partial
    // state burada bekler. std mutex — drop guard async lock alamaz.
    partial_accept: Arc<std::sync::Mutex<Option<PartialAccept>>>,
}

impl RifloConnection {
    pub(crate) fn new(inner: Connection, remote_peer: PeerId) -> Self {
        Self {
            inner,
            remote_peer,
            rtt_measurement_lock: Arc::new(tokio::sync::Mutex::new(())),
            pushback: Arc::new(tokio::sync::Mutex::new(VecDeque::new())),
            partial_accept: Arc::new(std::sync::Mutex::new(None)),
        }
    }

    /// Accept edilmiş bir bi-stream'i kuyruğa geri koyar — sonraki
    /// `accept_bi_stream` çağrısı bunu döndürür. Yalnızca accept loop'unun
    /// niyet ayırt etmesi (pairing vs session) için kullanılmalı.
    pub async fn pushback_bi_stream(&self, kind: StreamKind, send: SendStream, recv: RecvStream) {
        self.pushback.lock().await.push_back((kind, send, recv));
    }

    pub const fn remote_peer(&self) -> PeerId {
        self.remote_peer
    }

    pub fn max_datagram_size(&self) -> Option<usize> {
        self.inner.max_datagram_size()
    }

    pub async fn open_bi_stream(&self, kind: StreamKind) -> Result<(SendStream, RecvStream)> {
        let (mut send, recv) = self
            .inner
            .open_bi()
            .await
            .map_err(|err| NetError::StreamOpen(err.to_string()))?;
        write_preamble(&mut send, kind).await?;
        Ok((send, recv))
    }

    /// Sıradaki gelen bi-stream'i preamble'iyle birlikte accept eder.
    ///
    /// Cancellation-safe: future preamble okuması ortasında drop edilirse (probe
    /// timeout'u gibi) accept edilmiş stream ve okunan kısmi baytlar kaybolmaz —
    /// sonraki çağrı aynı stream'in kaldığı bayttan devam eder. quinn'in accept'i
    /// tamamlanmadan drop edilirse stream kuyruktan hiç tüketilmemiştir; iki faz
    /// da kayıpsızdır. Tüketim sırası: pushback (FIFO) → kısmi accept → yeni accept;
    /// kısmi accept varken pushback'in öne geçemeyeceği usage-ordering ile garantidir.
    pub async fn accept_bi_stream(&self) -> Result<(StreamKind, SendStream, RecvStream)> {
        if let Some(pushed) = self.pushback.lock().await.pop_front() {
            return Ok(pushed);
        }
        let resumed = self
            .partial_accept
            .lock()
            .ok()
            .and_then(|mut slot| slot.take());
        let initial = match resumed {
            Some(state) => state,
            None => {
                let (send, recv) = self
                    .inner
                    .accept_bi()
                    .await
                    .map_err(|err| NetError::StreamOpen(err.to_string()))?;
                PartialAccept {
                    send,
                    recv,
                    buf: [0_u8; STREAM_PREAMBLE_LEN],
                    filled: 0,
                }
            }
        };
        self.finish_preamble(initial).await
    }

    /// Reverse-asymmetry probe'u: ilk stream'in gelişini `accept_timeout` ile
    /// bekler, kind'ı döner. İki fazlı cancellation-safety:
    /// - accept fazı: timeout düşerse hiç stream tüketilmemiştir (quinn accept
    ///   cancel-safe) — `Timeout` kayıpsızdır, session path'i etkilenmez.
    /// - preamble fazı: stream accept edildiği anda timeout penceresi kapanır —
    ///   probe okumayı tamamlar. Burada ek timeout koymak mid-preamble drop ile
    ///   stream kaybettiren eski bug'ın ta kendisiydi; kırık/resetlenen stream
    ///   zaten hata ile hızla döner. Future dışarıdan cancel edilirse partial
    ///   state connection'da saklanır — ilerleme yine kaybolmaz.
    pub async fn probe_bi_stream(&self, accept_timeout: Duration) -> ProbeOutcome {
        let pending_progress = !self.pushback.lock().await.is_empty()
            || self
                .partial_accept
                .lock()
                .map(|slot| slot.is_some())
                .unwrap_or(false);
        if pending_progress {
            // devam eden accept ilerlemesi var — probe onu tamamlayarak sınıflandırır
            return match self.accept_bi_stream().await {
                Ok((kind, send, recv)) => ProbeOutcome::Stream(kind, send, recv),
                Err(err) => ProbeOutcome::Error(err),
            };
        }
        let accepted = tokio::time::timeout(accept_timeout, self.inner.accept_bi()).await;
        match accepted {
            Err(_) => ProbeOutcome::Timeout,
            Ok(Err(err)) => ProbeOutcome::Error(NetError::StreamOpen(err.to_string())),
            Ok(Ok((send, recv))) => {
                let initial = PartialAccept {
                    send,
                    recv,
                    buf: [0_u8; STREAM_PREAMBLE_LEN],
                    filled: 0,
                };
                match self.finish_preamble(initial).await {
                    Ok((kind, send, recv)) => ProbeOutcome::Stream(kind, send, recv),
                    Err(err) => ProbeOutcome::Error(err),
                }
            }
        }
    }

    /// Preamble okumasının ortak state machine'i — cancel edilirse partial state
    /// connection'a geri yazılır, explicit hata/başarı path'leri defuse eder.
    async fn finish_preamble(
        &self,
        initial: PartialAccept,
    ) -> Result<(StreamKind, SendStream, RecvStream)> {
        let mut guard = AcceptProgressGuard {
            slot: Arc::clone(&self.partial_accept),
            state: Some(initial),
        };
        loop {
            let state = guard.state.as_mut().expect("guard state present");
            if state.filled >= STREAM_PREAMBLE_LEN {
                break;
            }
            // read_exact yerine manuel döngü: cancel anında `filled` tam kaç baytın
            // kopyalandığını bilir — read_exact'in iç sayacına erişilemezdi
            match state.recv.read(&mut state.buf[state.filled..]).await {
                Ok(Some(n)) => state.filled += n,
                Ok(None) => {
                    // stream preamble ortasında kapandı — kırık, resume edilemez;
                    // defuse et ki sonraki accept'ler zehirlenmiş partial'a takılmasın
                    let _ = guard.defuse();
                    return Err(NetError::StreamRead(
                        "stream finished mid-preamble".to_string(),
                    ));
                }
                Err(err) => {
                    let _ = guard.defuse();
                    return Err(NetError::StreamRead(err.to_string()));
                }
            }
        }
        let state = guard.defuse();
        let kind = decode_preamble(&state.buf)?.kind;
        Ok((kind, state.send, state.recv))
    }

    /// Test/diyagnostik desteği — preamble YAZMAZ, ham stream döner. Üretim
    /// kodu `open_bi_stream` kullanmalı; bu yalnızca kısmi-preamble senaryolarını
    /// kontrollü üretmek içindir.
    #[doc(hidden)]
    pub async fn open_bi_stream_raw(&self) -> Result<(SendStream, RecvStream)> {
        self.inner
            .open_bi()
            .await
            .map_err(|err| NetError::StreamOpen(err.to_string()))
    }

    pub async fn measure_rtt(&self, timeout_duration: Duration) -> Result<Duration> {
        let _guard = self.rtt_measurement_lock.lock().await;
        let ping = PingPayload {
            nonce: next_ping_nonce(),
            sender_time_ns: monotonic_time_ns(),
            responder_time_ns: 0,
        };
        let mut encoded = BytesMut::new();
        encode_ping(DatagramType::Ping, ping, &mut encoded)?;
        let started = Instant::now();
        self.send_datagram(encoded.freeze())?;
        let measurement = async {
            loop {
                let datagram = self.read_datagram().await?;
                let kind = datagram_type(&datagram)?;
                if kind != DatagramType::Pong {
                    return Err(riflo_protocol::ProtocolError::UnexpectedDatagramType {
                        expected: DatagramType::Pong.as_u8(),
                        actual: kind.as_u8(),
                    }
                    .into());
                }
                let pong = parse_ping(&datagram, DatagramType::Pong)?;
                if pong.nonce == ping.nonce && pong.sender_time_ns == ping.sender_time_ns {
                    return Ok(started.elapsed());
                }
            }
        };
        match timeout(timeout_duration, measurement).await {
            Ok(result) => result,
            Err(_) => Err(NetError::Timeout),
        }
    }

    pub async fn respond_to_ping(&self) -> Result<PingPayload> {
        let datagram = self.read_datagram().await?;
        let mut ping = parse_ping(&datagram, DatagramType::Ping)?;
        ping.responder_time_ns = monotonic_time_ns();
        let mut encoded = BytesMut::new();
        encode_ping(DatagramType::Pong, ping, &mut encoded)?;
        self.send_datagram(encoded.freeze())?;
        Ok(ping)
    }

    pub fn send_datagram(&self, data: Bytes) -> Result<()> {
        self.inner
            .send_datagram(data)
            .map_err(|err| NetError::DatagramSend(err.to_string()))
    }

    pub async fn read_datagram(&self) -> Result<Bytes> {
        self.inner
            .read_datagram()
            .await
            .map_err(|err| NetError::DatagramReceive(err.to_string()))
    }

    pub fn close(&self, error_code: u32, reason: &[u8]) {
        self.inner.close(VarInt::from_u32(error_code), reason);
    }

    /// Connection kapandıysa true — active-session kayıt hijyeni için.
    pub fn is_closed(&self) -> bool {
        self.inner.close_reason().is_some()
    }

    pub async fn wait_closed(&self) {
        self.inner.closed().await;
    }

    /// Host'un trust-red close'u ile kapanıp kapanmadığı. Asimetrik trust
    /// self-heal: client bu bayrağı görünce stale trust kaydını düşürüp yeniden
    /// eşleştirme akışı açar — sessiz deadlock yerine.
    /// İki kod kabul edilir: dominant sinyal endpoint katmanının
    /// CONNECTION_CLOSE_AUTH_FAILURE'ı (trust policy accept'te reddeder),
    /// legacy/fallback uygulama katmanının close(1)'i (pairing-armed race).
    pub fn closed_as_untrusted(&self) -> bool {
        match self.inner.close_reason() {
            Some(iroh::endpoint::ConnectionError::ApplicationClosed(close)) => {
                let code = close.error_code.into_inner();
                code == u64::from(crate::CONNECTION_CLOSE_AUTH_FAILURE)
                    || code == CLOSE_CODE_UNTRUSTED
            }
            _ => false,
        }
    }

    pub(crate) fn closed_without_approval(&self) -> bool {
        match self.inner.close_reason() {
            Some(iroh::endpoint::ConnectionError::ApplicationClosed(close)) => {
                let code = close.error_code.into_inner();
                code == u64::from(CLOSE_CODE_APPROVAL_REQUIRED)
                    || (code == 5
                        && matches!(close.reason.as_ref(), b"user rejected" | b"connection rejected by user"))
            }
            _ => false,
        }
    }

    /// Kapanma nedeninin okunabilir özeti — teşhis logları için.
    pub fn close_reason_text(&self) -> String {
        match self.inner.close_reason() {
            None => "açık".to_string(),
            Some(reason) => format!("{reason:?}"),
        }
    }
}

/// Host'un trust-olmayan client'ı reddettiği application close kodu —
/// accept loop'u bununla kapatır, client `closed_as_untrusted` ile tanır.
pub const CLOSE_CODE_UNTRUSTED: u64 = 1;
pub const CLOSE_CODE_APPROVAL_REQUIRED: u32 = 8;

async fn write_preamble(send: &mut SendStream, kind: StreamKind) -> Result<()> {
    let mut preamble = [0_u8; STREAM_PREAMBLE_LEN];
    encode_preamble(kind, &mut preamble);
    send.write_all(&preamble)
        .await
        .map_err(|err| NetError::StreamWrite(err.to_string()))
}

fn next_ping_nonce() -> u64 {
    static PING_NONCE_COUNTER: AtomicU64 = AtomicU64::new(1);
    PING_NONCE_COUNTER.fetch_add(1, Ordering::Relaxed)
}

/// Makine-geneli monotonik saat (boot bazlı, tüm process'lerde aynı domain).
/// unix: CLOCK_MONOTONIC; windows: QueryPerformanceCounter.
pub fn monotonic_time_ns() -> u64 {
    #[cfg(unix)]
    // allow: cross-machine gecikme ölçümü makine-geneli saat gerektirir; std bunu expose etmez
    #[allow(unsafe_code)]
    {
        let mut ts = libc::timespec {
            tv_sec: 0,
            tv_nsec: 0,
        };
        // safety: ts gecerli yazilabilir bellek, clock_gettime her zaman doldurur
        unsafe { libc::clock_gettime(libc::CLOCK_MONOTONIC, &mut ts) };
        (ts.tv_sec as u64) * 1_000_000_000 + (ts.tv_nsec as u64)
    }
    #[cfg(windows)]
    // allow: cross-machine gecikme ölçümü makine-geneli saat gerektirir; std bunu expose etmez
    #[allow(unsafe_code)]
    {
        // QueryPerformanceCounter makine-geneli monotoniktir — cross-machine
        // gecikme ölçümünde iki tarafın saat domain'i uyumludur
        use windows_sys::Win32::System::Performance::{
            QueryPerformanceCounter, QueryPerformanceFrequency,
        };
        static FREQUENCY: std::sync::OnceLock<u64> = std::sync::OnceLock::new();
        let frequency = *FREQUENCY.get_or_init(|| {
            let mut freq = 0_i64;
            // safety: freq geçerli yazılabilir bellek
            unsafe { QueryPerformanceFrequency(&mut freq) };
            freq.max(1) as u64
        });
        let mut counter = 0_i64;
        // safety: counter geçerli yazılabilir bellek
        unsafe { QueryPerformanceCounter(&mut counter) };
        // taşmasız dönüşüm: önce böl, kalanı ölçekle (ring aritmetiği yerine exact)
        let counter = counter as u64;
        let secs = counter / frequency;
        let remainder = counter % frequency;
        secs * 1_000_000_000 + remainder * 1_000_000_000 / frequency
    }
}
