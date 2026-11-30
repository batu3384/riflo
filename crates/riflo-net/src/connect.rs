//! Connect-race structural fix — generation-token bağlantı denemeleri.
//!
//! Sistemik bug sınıfı: yarışan connect denemeleri canlı oturumları sahipsiz
//! bırakabiliyor ya da eski denemenin timeout/teardown'u YENİ oturumu
//! söndürebiliyordu; reconnect zincirleri çoğalabiliyordu (watchdog + kullanıcı
//! tıklaması paralel iki QUIC connection + iki host oturumu üretiyordu).
//!
//! `ClientConnector` peer başına in-flight denemeyi sahiplenir:
//! - her deneme monotonik generation token taşır; eski generation'ın hiçbir
//!   bookkeeping/teardown adımı yenisine dokunamaz
//! - aynı peer'a in-flight deneme varken yeni deneme eskisini geçersiz kılar
//!   (supersede) — in-flight oturumun kullanıcı değeri henüz yoktur, replacement
//!   her zaman güvenlidir ve duplicate zinciri kaynağında keser
//! - canlı oturum varken yeni deneme coalesce-by-refusal: typed `AlreadyConnected`.
//!   Coalesce-by-return imkansız çünkü her çağrı kendi callback pipeline'ını
//!   taşır ve ClientSession tekil sahiplidir; sessiz auto-replace ise sağlıklı
//!   oturumu habersiz söndürürdü. Replace doğru sırayla yapılır: uygulama önce
//!   `session.shutdown()` (bağlantı anında closed düşer), sonra connect.
//! - deneme abandon edilirse (caller future'ı drop etti — timeout zincirleri)
//!   AttemptGuard bağlantıyı explicit close eder: host oturumu idle-timeout
//!   beklemek yerine derhal söndürülür, orphan live session kalmaz.

use std::collections::HashMap;
use std::sync::{Arc, Mutex};

use bytes::Bytes;
use riflo_core::ReassemblerConfig;
use tokio::sync::{mpsc, watch};

use crate::{
    ClientMediaPipeline, ClientSession, DatagramDispatcher, DiscoveredPeer, NetError, PeerId,
    Result, RifloConnection, RifloEndpoint,
};

/// Kurulmuş client oturumu + generation token'ı. Generation uygulama katmanına
/// stale-teardown ayrımı için expose edilir: bir teardown kararı yalnızca
/// üretildiği generation'a uygulanmalı.
pub struct ConnectedSession {
    pub session: ClientSession,
    pub dispatcher: Arc<DatagramDispatcher>,
    pub generation: u64,
}

struct PeerEntry {
    generation: u64,
    cancel: watch::Sender<bool>,
    /// Kurulmuş oturumun bağlantı tanıklığı — liveness yalnızca QUIC close
    /// durumundan okunur (session shutdown → anında closed). Clone'un maliyeti
    /// küçük; entry yeni denemede ya da prune'da yenilenir.
    live: Option<RifloConnection>,
}

struct ConnectorInner {
    next_generation: u64,
    peers: HashMap<PeerId, PeerEntry>,
}

/// Client connect denemelerini peer bazında generation-token ile yöneten sahip.
/// Clone ucuzdur — endpoint ve iç state Arc paylaşılır. Kullanım: uygulama
/// endpoint başına bir connector tutar, tüm connect/reconnect zincirleri
/// üzerinden geçer.
#[derive(Clone)]
pub struct ClientConnector {
    endpoint: RifloEndpoint,
    inner: Arc<Mutex<ConnectorInner>>,
}

impl ClientConnector {
    pub fn new(endpoint: RifloEndpoint) -> Self {
        Self {
            endpoint,
            inner: Arc::new(Mutex::new(ConnectorInner {
                next_generation: 0,
                peers: HashMap::new(),
            })),
        }
    }

    /// Peer'a bağlantı denemesi başlatır — media kanallarının tx uçları
    /// caller'a ait kalır (rx uçları pipeline içinde), dispatcher kablolaması
    /// denemenin içinde kurulur.
    ///
    /// Semantikler (üstteki modül dokümanı):
    /// - in-flight deneme varsa: supersede — eski deneme `ConnectSuperseded`
    ///   typed hatası alır (retry EDİLMEMELİ) ve kaynakları söndürülür
    /// - canlı oturum varsa: `AlreadyConnected` — mevcut oturuma dokunulmaz
    /// - future drop edilirse: bağlantı explicit close — orphan yok
    pub async fn connect(
        &self,
        peer: &DiscoveredPeer,
        video_tx: mpsc::Sender<Bytes>,
        audio_tx: mpsc::Sender<Bytes>,
        pipeline: ClientMediaPipeline,
        reassembler_config: ReassemblerConfig,
    ) -> Result<ConnectedSession> {
        let (_external_tx, external_rx) = watch::channel(false);
        self.connect_with_cancellation(
            peer,
            video_tx,
            audio_tx,
            pipeline,
            reassembler_config,
            external_rx,
        )
        .await
    }

    /// `connect` plus an application-owned cancellation token. This closes the
    /// registration race in fire-and-forget bridges: user disconnect can occur
    /// after the bridge validates its generation but before connector attempt
    /// registration exists. The external token is independent of peer supersede
    /// and terminates the handshake as `ConnectSuperseded` either way.
    pub async fn connect_with_cancellation(
        &self,
        peer: &DiscoveredPeer,
        video_tx: mpsc::Sender<Bytes>,
        audio_tx: mpsc::Sender<Bytes>,
        pipeline: ClientMediaPipeline,
        reassembler_config: ReassemblerConfig,
        mut external_cancel: watch::Receiver<bool>,
    ) -> Result<ConnectedSession> {
        let (generation, mut cancel_rx) = self.begin_attempt(peer)?;
        let attempt = run_attempt(
            self.endpoint.clone(),
            Arc::clone(&self.inner),
            peer.clone(),
            generation,
            video_tx,
            audio_tx,
            pipeline,
            reassembler_config,
        );
        tokio::select! {
            // biased: iptal hazırsa completion'a tercih edilir — eşzamanlılıkta
            // superseded deneme asla success dönmemeli (duplicate önlemi)
            biased;
            _ = wait_cancelled(&mut cancel_rx) => Err(NetError::ConnectSuperseded),
            _ = wait_cancelled(&mut external_cancel) => Err(NetError::ConnectSuperseded),
            outcome = attempt => outcome,
        }
    }

    /// Peer için connector'a kayıtlı canlı oturum tanıklığı var mı —
    /// reconnect zinciri karar verirken kullanır. Ölü witness lazily temizlenir.
    pub fn has_live_session(&self, peer: &PeerId) -> bool {
        let Ok(mut inner) = self.inner.lock() else {
            return false;
        };
        prune_dead_witness(&mut inner, peer);
        inner
            .peers
            .get(peer)
            .is_some_and(|entry| entry.live.is_some())
    }

    /// Cancel the currently in-flight attempt for `peer`, if one exists.
    ///
    /// A completed live session is deliberately not cancelled here: ownership of
    /// an established session belongs to the application session slot, while this
    /// method exists for user-disconnect/reconnect teardown of a handshake that
    /// has not produced a session yet. The attempt future observes the watch
    /// cancellation and its `AttemptGuard` closes any half-open connection.
    pub fn cancel_attempt(&self, peer: &PeerId) -> bool {
        let Ok(mut inner) = self.inner.lock() else {
            return false;
        };
        prune_dead_witness(&mut inner, peer);
        let Some(entry) = inner.peers.get(&peer) else {
            return false;
        };
        if entry.live.is_some() {
            return false;
        }
        entry.cancel.send(true).is_ok()
    }

    /// Deneme kaydı açar: canlı oturum varsa reddeder, in-flight varsa
    /// geçersiz kılar, yeni generation tahsis eder. Tüm state transition'ları
    /// tek mutex altında — completion registration ile supersede kararı asla
    /// araya girmez (post-completion race'in kapanması buna dayanır).
    fn begin_attempt(&self, peer: &DiscoveredPeer) -> Result<(u64, watch::Receiver<bool>)> {
        let mut inner = self
            .inner
            .lock()
            .map_err(|_| NetError::DispatcherPoisoned)?;
        let peer_id = peer.peer_id;
        prune_dead_witness(&mut inner, &peer_id);
        if let Some(entry) = inner.peers.get(&peer_id) {
            if entry.live.is_some() {
                return Err(NetError::AlreadyConnected(peer_id));
            }
            // in-flight denemeyi geçersiz kıl — receiver düşmüşse send sessizce
            // başarısız olur (deneme zaten bitmiştir, zararsız)
            let _ = entry.cancel.send(true);
        }
        inner.next_generation += 1;
        let generation = inner.next_generation;
        let (cancel_tx, cancel_rx) = watch::channel(false);
        inner.peers.insert(
            peer_id,
            PeerEntry {
                generation,
                cancel: cancel_tx,
                live: None,
            },
        );
        Ok((generation, cancel_rx))
    }
}

/// Ölü liveness witness'ını düşürür — shutdown edilmiş oturumlar yeni denemeyi
/// bloklamaz. close() çağrısı is_closed'u anında set ettiğinden
/// teardown-then-reconnect sıralaması bekleme gerektirmez.
fn prune_dead_witness(inner: &mut ConnectorInner, peer: &PeerId) {
    if let Some(entry) = inner.peers.get_mut(peer) {
        if entry.live.as_ref().is_some_and(|conn| conn.is_closed()) {
            entry.live = None;
        }
    }
}

/// Completion registration — generation hâlâ current ise liveness witness'ını
/// kaydeder. Mutex begin_attempt'in supersede kararıyla sıralandığından tam
/// olarak bir deneme live'a geçebilir: ya A kaydeder (B reddedilir) ya da B
/// önce başlar (A stale bulur ve kendi oturumunu teslim etmeden söndürür).
fn complete_attempt(
    inner: &Arc<Mutex<ConnectorInner>>,
    peer: &PeerId,
    generation: u64,
    connection: &RifloConnection,
) -> bool {
    let Ok(mut inner) = inner.lock() else {
        return false;
    };
    let Some(entry) = inner.peers.get_mut(peer) else {
        return false;
    };
    if entry.generation != generation {
        return false;
    }
    entry.live = Some(connection.clone());
    true
}

/// watch tabanlı iptal bekleyicisi — select kolu yalnızca gerçek iptalde
/// tamamlanmalı; sender'ın iptalsiz düşmesi (connector drop) denemeyi
/// etkilememeli, aksi halde attempt kolu haksız düşürülürdü.
async fn wait_cancelled(rx: &mut watch::Receiver<bool>) {
    loop {
        if *rx.borrow() {
            return;
        }
        if rx.changed().await.is_err() {
            if *rx.borrow() {
                return;
            }
            // sender düştü ve iptal yok — artık iptal asla gelemez;
            // bu kol hiç tamamlanmasın
            std::future::pending::<()>().await;
        }
    }
}

/// Deneme kaynak sahibi — explicit return path'leri defuse eder; drop'a düşen
/// tek senaryo future cancellation/abandonment'dır ve orada bağlantı explicit
/// close edilir. Close idempotent'tir; host tarafı close frame'iyle oturum
/// kaynaklarını derhal söndürür.
struct AttemptGuard {
    inner: Arc<Mutex<ConnectorInner>>,
    peer: PeerId,
    generation: u64,
    connection: Option<RifloConnection>,
    defused: bool,
}

impl Drop for AttemptGuard {
    fn drop(&mut self) {
        if self.defused {
            return;
        }
        if let Some(conn) = self.connection.take() {
            if !conn.is_closed() {
                conn.close(0, b"connect abandoned");
            }
        }
        // kayıt hijyeni yalnızca kendi generation'ıma — yenisi başladıysa
        // onun entry'sine ASLA dokunma (stale-teardown invariantının
        // bookkeeping yarısı)
        if let Ok(mut inner) = self.inner.lock() {
            let mine = inner
                .peers
                .get(&self.peer)
                .is_some_and(|entry| entry.generation == self.generation && entry.live.is_none());
            if mine {
                inner.peers.remove(&self.peer);
            }
        }
    }
}

#[allow(clippy::too_many_arguments)]
async fn run_attempt(
    endpoint: RifloEndpoint,
    inner: Arc<Mutex<ConnectorInner>>,
    peer: DiscoveredPeer,
    generation: u64,
    video_tx: mpsc::Sender<Bytes>,
    audio_tx: mpsc::Sender<Bytes>,
    pipeline: ClientMediaPipeline,
    reassembler_config: ReassemblerConfig,
) -> Result<ConnectedSession> {
    let mut guard = AttemptGuard {
        inner,
        peer: peer.peer_id,
        generation,
        connection: None,
        defused: false,
    };
    let connection = endpoint.connect(&peer).await?;
    guard.connection = Some(connection.clone());
    let dispatcher = Arc::new(DatagramDispatcher::start(
        connection.clone(),
        video_tx,
        audio_tx,
    ));
    // dispatcher cleanup ayrıca guard gerektirmez: son Arc düşünce read task'i
    // abort edilir (DatagramDispatcher::drop); guard'ın connection close'u
    // read loop'u zaten hata ile bitirir
    let session = ClientSession::new(
        connection.clone(),
        Arc::clone(&dispatcher),
        pipeline,
        reassembler_config,
    )
    .await?;
    // post-completion generation check — cancel sinyali select'i geçmiş olsa
    // bile mutex-serialized karar stale completion'ı yakalar. stale ise bu
    // oturum ASLA teslim edilmez; yalnızca kendi bağlantısı söndürülür.
    if !complete_attempt(&guard.inner, &peer.peer_id, generation, &connection) {
        session.shutdown();
        return Err(NetError::ConnectSuperseded);
    }
    guard.defused = true;
    Ok(ConnectedSession {
        session,
        dispatcher,
        generation,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Guard drop bookkeeping'i generation-aware: stale guard'ın drop'u yerine
    /// geçen denemenin entry'sine DOKUNMAZ; current generation'ın guard'ı
    /// (live yoksa) entry'yi temizler. Stale-teardown invariantının bookkeeping yarısı.
    #[test]
    fn guard_drop_never_touches_newer_generation_entry() {
        let inner = Arc::new(Mutex::new(ConnectorInner {
            next_generation: 2,
            peers: HashMap::new(),
        }));
        // geçerli key bytes gerekli — rastgele array valid ed25519 noktası değil
        let identity = riflo_crypto::DeviceIdentity::generate().expect("identity");
        let peer = PeerId::from_device_public_key(&identity.public_key()).expect("peer");
        {
            let (cancel_tx, _rx) = watch::channel(false);
            inner.lock().expect("lock").peers.insert(
                peer,
                PeerEntry {
                    generation: 2,
                    cancel: cancel_tx,
                    live: None,
                },
            );
        }
        // generation 1'in guard'ı drop oluyor — gen2 entry'si korunmalı
        drop(AttemptGuard {
            inner: Arc::clone(&inner),
            peer,
            generation: 1,
            connection: None,
            defused: false,
        });
        assert!(
            inner.lock().expect("lock").peers.contains_key(&peer),
            "stale guard yeni generation'ın entry'sini sildi — teardown cross-talk"
        );
        // generation 2'nin (current) guard'ı drop oluyor — live yok, entry temizlenmeli
        drop(AttemptGuard {
            inner: Arc::clone(&inner),
            peer,
            generation: 2,
            connection: None,
            defused: false,
        });
        assert!(
            inner.lock().expect("lock").peers.get(&peer).is_none(),
            "current guard live'suz drop'ta entry'yi temizlemeli — kayıt hijyeni"
        );
    }
}
