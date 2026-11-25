use std::net::{Ipv4Addr, SocketAddr};

use tokio::net::UdpSocket;

use crate::{NetError, Result};

pub const WOL_PACKET_LEN: usize = 102;
pub const WOL_DEFAULT_PORT: u16 = 9;

pub fn magic_packet(mac: &[u8]) -> Result<[u8; WOL_PACKET_LEN]> {
    if mac.len() != 6 {
        return Err(NetError::InvalidMacLength(mac.len()));
    }
    let mut packet = [0xff_u8; WOL_PACKET_LEN];
    for repetition in 0..16 {
        let start = 6 + repetition * 6;
        packet[start..start + 6].copy_from_slice(mac);
    }
    Ok(packet)
}

pub async fn send_wake_on_lan(mac: &[u8], broadcast_addr: SocketAddr) -> Result<()> {
    let packet = magic_packet(mac)?;
    let socket = UdpSocket::bind((Ipv4Addr::UNSPECIFIED, 0)).await?;
    socket.set_broadcast(true)?;
    let sent = socket.send_to(&packet, broadcast_addr).await?;
    if sent != packet.len() {
        return Err(NetError::Io(std::io::Error::new(
            std::io::ErrorKind::WriteZero,
            "incomplete Wake-on-LAN packet write",
        )));
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn magic_packet_has_required_layout() {
        let mac = [0x11, 0x22, 0x33, 0x44, 0x55, 0x66];
        let packet = magic_packet(&mac).expect("build magic packet");
        assert_eq!(packet.len(), 102);
        assert!(packet[..6].iter().all(|byte| *byte == 0xff));
        for repetition in 0..16 {
            let start = 6 + repetition * 6;
            assert_eq!(&packet[start..start + 6], &mac);
        }
    }

    #[test]
    fn invalid_mac_is_rejected() {
        assert!(matches!(
            magic_packet(&[1, 2, 3]),
            Err(NetError::InvalidMacLength(3))
        ));
    }

    #[tokio::test]
    async fn wol_packet_can_be_sent_to_explicit_udp_target() {
        let receiver = UdpSocket::bind((Ipv4Addr::LOCALHOST, 0))
            .await
            .expect("bind receiver");
        let target = receiver.local_addr().expect("receiver addr");
        let mac = [0xaa, 0xbb, 0xcc, 0xdd, 0xee, 0xff];
        send_wake_on_lan(&mac, target).await.expect("send WoL");
        let mut buffer = [0_u8; WOL_PACKET_LEN];
        let (len, _) = receiver.recv_from(&mut buffer).await.expect("receive WoL");
        assert_eq!(len, WOL_PACKET_LEN);
        assert_eq!(buffer, magic_packet(&mac).expect("expected packet"));
    }
}
