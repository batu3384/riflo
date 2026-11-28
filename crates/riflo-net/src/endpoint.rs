use std::{net::SocketAddr, sync::Arc};

use iroh::{Endpoint, endpoint::presets};
use riflo_crypto::DeviceIdentity;
use riflo_protocol::ALPN;

use crate::{DiscoveredPeer, MdnsPorts, NetError, PeerId, Result, RifloConnection, TrustPolicy};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum NetworkMode {
    LanOnly,
    Internet,
}

pub struct EndpointConfig {
    pub identity: DeviceIdentity,
    pub mode: NetworkMode,
    pub trust_policy: Arc<dyn TrustPolicy>,
    pub bind_addr: Option<SocketAddr>,
    /// Self-host relay URL'si (örn. `https://relay.example.com`). Boşsa n0 public
    /// relay ağı kullanılır. İki taraf da aynı relay'i kullanmalı — yoksa relay
    /// üzerinden birbirlerini bulamazlar (doğrudan bağlantı yine çalışır).
    pub relay_url: Option<String>,
}

impl EndpointConfig {
    pub fn new(
        identity: DeviceIdentity,
        mode: NetworkMode,
        trust_policy: Arc<dyn TrustPolicy>,
    ) -> Self {
        Self {
            identity,
            mode,
            trust_policy,
            bind_addr: None,
            relay_url: None,
        }
    }

    pub fn with_bind_addr(mut self, addr: SocketAddr) -> Self {
        self.bind_addr = Some(addr);
        self
    }
}

#[derive(Clone)]
pub struct RifloEndpoint {
    endpoint: Endpoint,
    trust_policy: Arc<dyn TrustPolicy>,
    local_peer: PeerId,
    mode: NetworkMode,
}

impl RifloEndpoint {
    pub async fn bind(config: EndpointConfig) -> Result<Self> {
        let seed = config.identity.seed_bytes();
        let secret_key = iroh::SecretKey::from_bytes(&seed);
        let mut builder = match config.mode {
            NetworkMode::LanOnly => Endpoint::builder(presets::Minimal),
            NetworkMode::Internet => {
                let builder = Endpoint::builder(presets::N0);
                match &config.relay_url {
                    Some(url) => {
                        let relay_url: iroh::RelayUrl = url
                            .parse()
                            .map_err(|_| NetError::InvalidConfig(format!("geçersiz relay url: {url}")))?;
                        let map = iroh::RelayMap::from_iter([relay_url]);
                        builder.relay_mode(iroh::RelayMode::Custom(map))
                    }
                    None => builder,
                }
            }
        };
        builder = builder.secret_key(secret_key).alpns(vec![ALPN.to_vec()]);
        if let Some(bind_addr) = config.bind_addr {
            builder = builder
                .clear_ip_transports()
                .bind_addr(bind_addr)
                .map_err(|err| NetError::EndpointBind(err.to_string()))?;
        }
        let endpoint = builder
            .bind()
            .await
            .map_err(|err| NetError::EndpointBind(err.to_string()))?;
        let local_peer = PeerId::from_endpoint_id(endpoint.id());
        let expected_peer = PeerId::from_device_public_key(&config.identity.public_key())?;
        if local_peer != expected_peer {
            return Err(NetError::EndpointBind(
                "endpoint identity does not match device identity".to_owned(),
            ));
        }
        Ok(Self {
            endpoint,
            trust_policy: config.trust_policy,
            local_peer,
            mode: config.mode,
        })
    }

    /// Relay bağlantısı kurulup addressing discovery'de yayınlanana kadar bekler.
    /// Internet mode'da uzaktan peer'ların bizi bulabilmesi için önkoşul — uygulama
    /// "uzaktan erişilebilir" durumunu ancak bu döndükten sonra ilan etmeli.
    pub async fn online(&self) {
        self.endpoint.online().await;
    }

    /// İşletim sisteminin ağ değişimini algılayamadığı durumlar için bildirim —
    /// spec §8 migration altyapısı: iroh path'leri yeniden değerlendirip QUIC migration'ı
    /// tetikler. macOS'ta iroh değişimi kendisi algılar; mobil platformlarda uygulama
    /// ağ değişimini buradan bildirmeli.
    pub async fn network_change_notify(&self) {
        self.endpoint.network_change().await;
    }

    pub fn local_peer(&self) -> PeerId {
        self.local_peer
    }

    pub const fn mode(&self) -> NetworkMode {
        self.mode
    }

    pub fn bound_sockets(&self) -> Vec<SocketAddr> {
        self.endpoint.bound_sockets()
    }

    pub fn socket_ports(&self) -> Option<MdnsPorts> {
        let sockets = self.bound_sockets();
        let ipv4 = sockets
            .iter()
            .find(|addr| addr.is_ipv4())
            .map(|addr| addr.port());
        let ipv6 = sockets
            .iter()
            .find(|addr| addr.is_ipv6())
            .map(|addr| addr.port());
        MdnsPorts::new(ipv4, ipv6).ok()
    }

    pub fn primary_udp_port(&self) -> Option<u16> {
        self.socket_ports().and_then(MdnsPorts::primary)
    }

    pub async fn connect(&self, peer: &DiscoveredPeer) -> Result<RifloConnection> {
        if !self.trust_policy.is_trusted(&peer.peer_id) {
            return Err(NetError::UntrustedPeer(peer.peer_id));
        }
        let endpoint_addr = peer.endpoint_addr();
        let connection = self
            .endpoint
            .connect(endpoint_addr, ALPN)
            .await
            .map_err(|err| NetError::Connect(err.to_string()))?;
        let remote_peer = PeerId::from_endpoint_id(connection.remote_id());
        if remote_peer != peer.peer_id {
            connection.close(
                iroh::endpoint::VarInt::from_u32(CONNECTION_CLOSE_AUTH_FAILURE),
                b"endpoint identity mismatch",
            );
            return Err(NetError::UntrustedPeer(remote_peer));
        }
        Ok(RifloConnection::new(connection, remote_peer))
    }

    pub async fn accept(&self) -> Result<RifloConnection> {
        loop {
            let Some(incoming) = self.endpoint.accept().await else {
                return Err(NetError::EndpointClosed);
            };
            let Ok(accepting) = incoming.accept() else {
                continue;
            };
            let Ok(connection) = accepting.await else {
                continue;
            };
            let remote_peer = PeerId::from_endpoint_id(connection.remote_id());
            if self.trust_policy.is_trusted(&remote_peer) {
                return Ok(RifloConnection::new(connection, remote_peer));
            }
            connection.close(
                iroh::endpoint::VarInt::from_u32(CONNECTION_CLOSE_AUTH_FAILURE),
                b"untrusted peer",
            );
        }
    }

    pub async fn close(&self) {
        self.endpoint.close().await;
    }
}

pub const CONNECTION_CLOSE_AUTH_FAILURE: u32 = 0x5246_0001;
