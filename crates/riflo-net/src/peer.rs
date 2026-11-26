use std::{fmt, net::SocketAddr, str::FromStr};

use iroh::{EndpointAddr, EndpointId};
use riflo_crypto::DevicePublicKey;

use crate::{NetError, Result};

pub const PEER_ID_LEN: usize = 32;

#[derive(Clone, Copy, PartialEq, Eq, Hash, PartialOrd, Ord)]
pub struct PeerId(EndpointId);

impl PeerId {
    pub fn from_device_public_key(key: &DevicePublicKey) -> Result<Self> {
        EndpointId::from_bytes(key.as_bytes())
            .map(Self)
            .map_err(|err| NetError::InvalidPeerId(err.to_string()))
    }

    pub fn from_bytes(bytes: &[u8; 32]) -> Result<Self> {
        EndpointId::from_bytes(bytes)
            .map(Self)
            .map_err(|err| NetError::InvalidPeerId(err.to_string()))
    }

    pub fn as_bytes(&self) -> &[u8; 32] {
        self.0.as_bytes()
    }

    pub fn to_z32(self) -> String {
        self.0.to_z32()
    }

    pub(crate) fn endpoint_id(self) -> EndpointId {
        self.0
    }

    pub(crate) fn from_endpoint_id(endpoint_id: EndpointId) -> Self {
        Self(endpoint_id)
    }
}

impl fmt::Display for PeerId {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        fmt::Display::fmt(&self.0, f)
    }
}

impl fmt::Debug for PeerId {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "PeerId({self})")
    }
}

impl FromStr for PeerId {
    type Err = NetError;

    fn from_str(input: &str) -> Result<Self> {
        EndpointId::from_str(input)
            .map(Self)
            .map_err(|err| NetError::InvalidPeerId(err.to_string()))
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DiscoveredPeer {
    pub peer_id: PeerId,
    pub direct_addrs: Vec<SocketAddr>,
    pub device_name: Option<String>,
    pub service_name: Option<String>,
    /// WoL için discovery üzerinden öğrenilen MAC — advertise edilmemişse None.
    pub mac: Option<[u8; 6]>,
    /// TXT `os` alanı (`macos`, `windows`, `ios`…) — UI cihaz türünü gösterir.
    pub platform: Option<String>,
}

impl DiscoveredPeer {
    pub fn lan(peer_id: PeerId, direct_addrs: Vec<SocketAddr>) -> Result<Self> {
        if direct_addrs.is_empty() {
            return Err(NetError::MissingDirectAddresses);
        }
        if direct_addrs
            .iter()
            .any(|addr| addr.port() == 0 || addr.ip().is_unspecified())
        {
            return Err(NetError::InvalidDiscoveredPeer(
                "direct addresses must be concrete and use nonzero ports",
            ));
        }
        Ok(Self {
            peer_id,
            direct_addrs,
            device_name: None,
            service_name: None,
            mac: None,
            platform: None,
        })
    }

    /// Relay/holepunching üzerinden ulaşılacak uzak peer — direct adres yok.
    /// iroh NodeId'ye relay fallback ile bağlanır; WAN senaryosunun tek yolu.
    pub fn remote(peer_id: PeerId) -> Self {
        Self {
            peer_id,
            direct_addrs: Vec::new(),
            mac: None,
            device_name: None,
            service_name: None,
            platform: None,
        }
    }

    pub(crate) fn endpoint_addr(&self) -> EndpointAddr {
        let mut addr = EndpointAddr::new(self.peer_id.endpoint_id());
        for direct_addr in &self.direct_addrs {
            addr = addr.with_ip_addr(*direct_addr);
        }
        addr
    }
}

#[cfg(test)]
mod tests {
    use std::net::{IpAddr, Ipv4Addr, SocketAddr};

    use riflo_crypto::DeviceIdentity;

    use super::*;

    #[test]
    fn peer_id_text_roundtrip() {
        let identity = DeviceIdentity::generate().expect("generate identity");
        let peer = PeerId::from_device_public_key(&identity.public_key()).expect("peer id");
        assert_eq!(
            peer.to_string().parse::<PeerId>().expect("parse peer id"),
            peer
        );
    }

    #[test]
    fn lan_peer_rejects_unspecified_or_zero_port_addresses() {
        let identity = DeviceIdentity::generate().expect("generate identity");
        let peer = PeerId::from_device_public_key(&identity.public_key()).expect("peer id");
        assert!(matches!(
            DiscoveredPeer::lan(
                peer,
                vec![SocketAddr::new(IpAddr::V4(Ipv4Addr::UNSPECIFIED), 1000)],
            ),
            Err(NetError::InvalidDiscoveredPeer(_))
        ));
        assert!(matches!(
            DiscoveredPeer::lan(
                peer,
                vec![SocketAddr::new(IpAddr::V4(Ipv4Addr::LOCALHOST), 0)],
            ),
            Err(NetError::InvalidDiscoveredPeer(_))
        ));
    }
}
