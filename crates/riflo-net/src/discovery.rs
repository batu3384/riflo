use std::{
    collections::HashMap,
    net::{SocketAddr, SocketAddrV4, SocketAddrV6},
    time::Duration,
};

use mdns_sd::{ResolvedService, ScopedIp, ServiceDaemon, ServiceEvent, ServiceInfo};
use riflo_protocol::MAX_DEVICE_NAME_LEN;

use crate::{DiscoveredPeer, NetError, PeerId, Result};

pub const MDNS_SERVICE_TYPE: &str = "_riflo._udp.local.";

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct MdnsPorts {
    pub ipv4: Option<u16>,
    pub ipv6: Option<u16>,
}

impl MdnsPorts {
    pub fn new(ipv4: Option<u16>, ipv6: Option<u16>) -> Result<Self> {
        if ipv4 == Some(0) || ipv6 == Some(0) || (ipv4.is_none() && ipv6.is_none()) {
            return Err(NetError::InvalidDiscoveredPeer(
                "at least one nonzero mDNS port is required",
            ));
        }
        Ok(Self { ipv4, ipv6 })
    }

    pub fn single(port: u16) -> Result<Self> {
        Self::new(Some(port), None)
    }

    pub const fn primary(self) -> Option<u16> {
        if let Some(port) = self.ipv4 {
            Some(port)
        } else {
            self.ipv6
        }
    }
}

pub struct MdnsAdvertiser {
    daemon: ServiceDaemon,
    fullname: String,
}

impl MdnsAdvertiser {
    /// `mac` verilirse TXT kaydına hex formatında eklenir — WoL için client'lar
    /// çevrimdışı cihazın MAC'ini discovery üzerinden öğrenip önbelleğe alır.
    pub fn start(peer_id: PeerId, ports: MdnsPorts, device_name: &str, mac: Option<[u8; 6]>) -> Result<Self> {
        let primary_port = ports
            .primary()
            .ok_or(NetError::InvalidDiscoveredPeer("missing mDNS port"))?;
        if device_name.len() > MAX_DEVICE_NAME_LEN {
            return Err(NetError::InvalidDiscoveredPeer("device name too long"));
        }
        let daemon = ServiceDaemon::new().map_err(|err| NetError::Mdns(err.to_string()))?;
        let peer_text = peer_id.to_string();
        let peer_suffix: String = peer_text.chars().take(16).collect();
        let instance = format!("riflo-{peer_suffix}");
        let hostname = format!("{}.local.", instance);
        let mut properties = HashMap::new();
        properties.insert("v".to_owned(), "1".to_owned());
        properties.insert("id".to_owned(), peer_text);
        properties.insert("name".to_owned(), device_name.to_owned());
        properties.insert("os".to_owned(), std::env::consts::OS.to_owned());
        if let Some(port) = ports.ipv4 {
            properties.insert("p4".to_owned(), port.to_string());
        }
        if let Some(port) = ports.ipv6 {
            properties.insert("p6".to_owned(), port.to_string());
        }
        if let Some(mac) = mac {
            let hex: String = mac.iter().map(|byte| format!("{byte:02x}")).collect();
            properties.insert("mac".to_owned(), hex);
        }
        let service = ServiceInfo::new(
            MDNS_SERVICE_TYPE,
            &instance,
            &hostname,
            (),
            primary_port,
            properties,
        )
        .map_err(|err| NetError::Mdns(err.to_string()))?
        .enable_addr_auto();
        let fullname = service.get_fullname().to_owned();
        daemon
            .register(service)
            .map_err(|err| NetError::Mdns(err.to_string()))?;
        Ok(Self { daemon, fullname })
    }

    pub fn fullname(&self) -> &str {
        &self.fullname
    }
}

impl Drop for MdnsAdvertiser {
    fn drop(&mut self) {
        let _ = self.daemon.unregister(&self.fullname);
        let _ = self.daemon.shutdown();
    }
}

pub enum BrowseEvent {
    Found(DiscoveredPeer),
    Lost(String),
}

pub struct MdnsBrowser {
    daemon: ServiceDaemon,
    receiver: mdns_sd::Receiver<ServiceEvent>,
}

impl MdnsBrowser {
    pub fn start() -> Result<Self> {
        let daemon = ServiceDaemon::new().map_err(|err| NetError::Mdns(err.to_string()))?;
        let receiver = daemon
            .browse(MDNS_SERVICE_TYPE)
            .map_err(|err| NetError::Mdns(err.to_string()))?;
        Ok(Self { daemon, receiver })
    }

    /// Bulunan ve kaybolan servisler — kaybolma, servis `goodbye` yolladığında veya
    /// `verify` sorgusu yanıtsız kaldığında gelir.
    pub async fn next_event(&self) -> Result<BrowseEvent> {
        loop {
            let event = self
                .receiver
                .recv_async()
                .await
                .map_err(|err| NetError::Mdns(err.to_string()))?;
            match event {
                ServiceEvent::ServiceResolved(resolved) => match parse_resolved_service(&resolved) {
                    Ok(peer) => return Ok(BrowseEvent::Found(peer)),
                    Err(NetError::InvalidDiscoveredPeer(_)) => continue,
                    Err(err) => return Err(err),
                },
                ServiceEvent::ServiceRemoved(_, fullname) => return Ok(BrowseEvent::Lost(fullname)),
                _ => continue,
            }
        }
    }

    /// Bilinen servisi yeniden sorgular; yanıt gelmezse kayıt silinir ve `Lost` üretilir.
    /// Uykuya geçen cihaz goodbye göndermez; PTR TTL'i 75 dk olduğundan bu olmadan
    /// liste saatlerce bayat "çevrimiçi" gösterirdi.
    pub fn verify(&self, fullname: &str, timeout: Duration) {
        let _ = self.daemon.verify(fullname.to_owned(), timeout);
    }

    pub async fn next_peer(&self) -> Result<DiscoveredPeer> {
        loop {
            let event = self
                .receiver
                .recv_async()
                .await
                .map_err(|err| NetError::Mdns(err.to_string()))?;
            if let ServiceEvent::ServiceResolved(resolved) = event {
                match parse_resolved_service(&resolved) {
                    Ok(peer) => return Ok(peer),
                    Err(NetError::InvalidDiscoveredPeer(_)) => continue,
                    Err(err) => return Err(err),
                }
            }
        }
    }

    pub async fn discover_one(&self, timeout_duration: Duration) -> Result<DiscoveredPeer> {
        tokio::time::timeout(timeout_duration, self.next_peer())
            .await
            .map_err(|_| NetError::Timeout)?
    }
}

impl Drop for MdnsBrowser {
    fn drop(&mut self) {
        let _ = self.daemon.shutdown();
    }
}

pub fn parse_resolved_service(resolved: &ResolvedService) -> Result<DiscoveredPeer> {
    let version = resolved
        .txt_properties
        .get_property_val_str("v")
        .ok_or(NetError::InvalidDiscoveredPeer("missing protocol version"))?;
    if version != "1" {
        return Err(NetError::InvalidDiscoveredPeer(
            "unsupported protocol version",
        ));
    }
    let id = resolved
        .txt_properties
        .get_property_val_str("id")
        .ok_or(NetError::InvalidDiscoveredPeer("missing peer id"))?;
    let peer_id = id.parse::<PeerId>()?;
    let device_name = resolved
        .txt_properties
        .get_property_val_str("name")
        .map(str::to_owned);
    let ipv4_port = parse_port_property(resolved, "p4")?;
    let ipv6_port = parse_port_property(resolved, "p6")?;
    let has_family_ports = ipv4_port.is_some() || ipv6_port.is_some();
    let mut direct_addrs = Vec::new();
    for scoped_ip in &resolved.addresses {
        let socket_addr = match scoped_ip {
            ScopedIp::V4(addr) => {
                let Some(port) = ipv4_port.or((!has_family_ports).then_some(resolved.port)) else {
                    continue;
                };
                SocketAddr::V4(SocketAddrV4::new(*addr.addr(), port))
            }
            ScopedIp::V6(addr) => {
                let Some(port) = ipv6_port.or((!has_family_ports).then_some(resolved.port)) else {
                    continue;
                };
                SocketAddr::V6(SocketAddrV6::new(
                    *addr.addr(),
                    port,
                    0,
                    addr.scope_id().index,
                ))
            }
            _ => continue,
        };
        if socket_addr.ip().is_unspecified() || socket_addr.port() == 0 {
            continue;
        }
        direct_addrs.push(socket_addr);
    }
    direct_addrs.sort_unstable();
    direct_addrs.dedup();
    if direct_addrs.is_empty() {
        return Err(NetError::InvalidDiscoveredPeer(
            "no usable direct addresses",
        ));
    }
    // WoL MAC — spec §12: yanlış format reddedilir (12 hex karakter zorunlu)
    let mac = resolved
        .txt_properties
        .get_property_val_str("mac")
        .and_then(|hex| {
            if hex.len() != 12 {
                return None;
            }
            let mut mac = [0u8; 6];
            for (index, byte) in mac.iter_mut().enumerate() {
                *byte = u8::from_str_radix(hex.get(index * 2..index * 2 + 2)?, 16).ok()?;
            }
            Some(mac)
        });
    Ok(DiscoveredPeer {
        peer_id,
        direct_addrs,
        device_name,
        mac,
        service_name: Some(resolved.fullname.clone()),
        platform: resolved
            .txt_properties
            .get_property_val_str("os")
            .map(str::to_owned),
    })
}

fn parse_port_property(resolved: &ResolvedService, key: &str) -> Result<Option<u16>> {
    let Some(value) = resolved.txt_properties.get_property_val_str(key) else {
        return Ok(None);
    };
    let port = value
        .parse::<u16>()
        .ok()
        .filter(|port| *port != 0)
        .ok_or(NetError::InvalidDiscoveredPeer("invalid family port"))?;
    Ok(Some(port))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn mdns_ports_validate_and_prefer_ipv4_primary() {
        assert!(MdnsPorts::new(None, None).is_err());
        assert!(MdnsPorts::new(Some(0), None).is_err());
        let ports = MdnsPorts::new(Some(1000), Some(1001)).expect("valid ports");
        assert_eq!(ports.primary(), Some(1000));
        let ipv6_only = MdnsPorts::new(None, Some(1001)).expect("valid ports");
        assert_eq!(ipv6_only.primary(), Some(1001));
    }
}
