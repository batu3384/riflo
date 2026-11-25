use std::{
    net::{IpAddr, Ipv4Addr, SocketAddr},
    sync::Arc,
    time::Duration,
};

use bytes::BytesMut;
use riflo_crypto::{DeviceIdentity, TrustedPeers};
use riflo_net::{
    DiscoveredPeer, EndpointConfig, MdnsAdvertiser, MdnsBrowser, MdnsPorts, NetworkMode, PeerId,
    RifloEndpoint, TrustPolicy, read_frame_into, write_encoded_frame, write_frame,
};
use riflo_protocol::{
    CAP_CLIENT, ControlMessage, StreamKind, decode_control_message, encode_control_frame,
};
use tokio::time::timeout;

struct EndpointPair {
    host: RifloEndpoint,
    client: RifloEndpoint,
    host_peer: DiscoveredPeer,
}

async fn endpoint_pair() -> EndpointPair {
    let host_identity = DeviceIdentity::generate().expect("generate host identity");
    let client_identity = DeviceIdentity::generate().expect("generate client identity");

    let host_peers = Arc::new(TrustedPeers::new());
    host_peers
        .trust(client_identity.public_key())
        .expect("trust client");
    let client_peers = Arc::new(TrustedPeers::new());
    client_peers
        .trust(host_identity.public_key())
        .expect("trust host");

    let host_policy: Arc<dyn TrustPolicy> = host_peers;
    let client_policy: Arc<dyn TrustPolicy> = client_peers;
    let host = RifloEndpoint::bind(
        EndpointConfig::new(host_identity, NetworkMode::LanOnly, host_policy)
            .with_bind_addr(SocketAddr::new(IpAddr::V4(Ipv4Addr::UNSPECIFIED), 0)),
    )
    .await
    .expect("bind host endpoint");
    let client = RifloEndpoint::bind(
        EndpointConfig::new(client_identity, NetworkMode::LanOnly, client_policy)
            .with_bind_addr(SocketAddr::new(IpAddr::V4(Ipv4Addr::UNSPECIFIED), 0)),
    )
    .await
    .expect("bind client endpoint");

    assert_eq!(host.bound_sockets().len(), 1);
    assert_eq!(client.bound_sockets().len(), 1);
    let host_port = host.primary_udp_port().expect("host UDP port");
    let host_peer = DiscoveredPeer::lan(
        host.local_peer(),
        vec![SocketAddr::new(IpAddr::V4(Ipv4Addr::LOCALHOST), host_port)],
    )
    .expect("host peer address");

    EndpointPair {
        host,
        client,
        host_peer,
    }
}

#[tokio::test]
async fn mutually_authenticated_control_stream_roundtrip() {
    let pair = endpoint_pair().await;
    let accept_host = pair.host.clone();
    let accept_task = tokio::spawn(async move { accept_host.accept().await });

    let client_conn = pair
        .client
        .connect(&pair.host_peer)
        .await
        .expect("connect client to host");
    let host_conn = accept_task
        .await
        .expect("join accept task")
        .expect("accept client");
    assert_eq!(client_conn.remote_peer(), pair.host_peer.peer_id);
    assert_eq!(host_conn.remote_peer(), pair.client.local_peer());

    let (mut control_send, _control_recv) = client_conn
        .open_bi_stream(StreamKind::Control)
        .await
        .expect("open control stream");
    let accept_control = host_conn.accept_bi_stream();
    let hello = ControlMessage::Hello {
        capabilities: CAP_CLIENT,
        device_name: "Riflo Test Client".to_owned(),
    };
    let mut encoded = BytesMut::new();
    encode_control_frame(&hello, &mut encoded).expect("encode hello");
    write_encoded_frame(&mut control_send, &encoded)
        .await
        .expect("write hello frame");

    let (kind, _host_send, mut host_recv) = timeout(Duration::from_secs(2), accept_control)
        .await
        .expect("control stream accept timeout")
        .expect("accept control stream");
    assert_eq!(kind, StreamKind::Control);
    let mut payload = Vec::new();
    let header = read_frame_into(&mut host_recv, &mut payload)
        .await
        .expect("read hello frame");
    let decoded = decode_control_message(header.message_type, &payload).expect("decode hello");
    assert_eq!(decoded, hello);

    pair.client.close().await;
    pair.host.close().await;
}

#[tokio::test]
async fn input_stream_carries_client_input_and_host_cursor_frames() {
    let pair = endpoint_pair().await;
    let accept_host = pair.host.clone();
    let accept_task = tokio::spawn(async move { accept_host.accept().await });

    let client_conn = pair
        .client
        .connect(&pair.host_peer)
        .await
        .expect("connect client to host");
    let host_conn = accept_task
        .await
        .expect("join accept task")
        .expect("accept client");

    let (mut client_input_send, mut client_input_recv) = client_conn
        .open_bi_stream(StreamKind::Input)
        .await
        .expect("open input stream");
    write_frame(&mut client_input_send, 0x02, 0, b"pointer")
        .await
        .expect("write input frame");
    let (kind, mut host_input_send, mut host_input_recv) =
        timeout(Duration::from_secs(2), host_conn.accept_bi_stream())
            .await
            .expect("input stream accept timeout")
            .expect("accept input stream");
    assert_eq!(kind, StreamKind::Input);

    let mut payload = Vec::new();
    let header = read_frame_into(&mut host_input_recv, &mut payload)
        .await
        .expect("read input frame");
    assert_eq!(header.message_type, 0x02);
    assert_eq!(payload, b"pointer");

    write_frame(&mut host_input_send, 0x06, 0, b"cursor-position")
        .await
        .expect("write cursor frame");
    let header = read_frame_into(&mut client_input_recv, &mut payload)
        .await
        .expect("read cursor frame");
    assert_eq!(header.message_type, 0x06);
    assert_eq!(payload, b"cursor-position");

    pair.client.close().await;
    pair.host.close().await;
}

#[tokio::test]
async fn unreliable_datagram_ping_pong_measures_rtt() {
    let pair = endpoint_pair().await;
    let accept_host = pair.host.clone();
    let accept_task = tokio::spawn(async move { accept_host.accept().await });

    let client_conn = pair
        .client
        .connect(&pair.host_peer)
        .await
        .expect("connect client to host");
    let host_conn = accept_task
        .await
        .expect("join accept task")
        .expect("accept client");

    let (ping_result, rtt_result) = tokio::join!(
        host_conn.respond_to_ping(),
        client_conn.measure_rtt(Duration::from_secs(2))
    );
    let ping = ping_result.expect("host ping response");
    let rtt = rtt_result.expect("measure RTT");
    assert_ne!(ping.nonce, 0);
    assert!(
        rtt < Duration::from_millis(500),
        "loopback RTT too high: {rtt:?}"
    );
    assert!(client_conn.max_datagram_size().is_some());

    pair.client.close().await;
    pair.host.close().await;
}

#[tokio::test]
async fn host_rejects_untrusted_client_after_mutual_tls_handshake() {
    let host_identity = DeviceIdentity::generate().expect("generate host identity");
    let client_identity = DeviceIdentity::generate().expect("generate client identity");

    let host_peers = Arc::new(TrustedPeers::new());
    let client_peers = Arc::new(TrustedPeers::new());
    client_peers
        .trust(host_identity.public_key())
        .expect("trust host");
    let host_policy: Arc<dyn TrustPolicy> = host_peers;
    let client_policy: Arc<dyn TrustPolicy> = client_peers;
    let host = RifloEndpoint::bind(
        EndpointConfig::new(host_identity, NetworkMode::LanOnly, host_policy)
            .with_bind_addr(SocketAddr::new(IpAddr::V4(Ipv4Addr::UNSPECIFIED), 0)),
    )
    .await
    .expect("bind host endpoint");
    let client = RifloEndpoint::bind(
        EndpointConfig::new(client_identity, NetworkMode::LanOnly, client_policy)
            .with_bind_addr(SocketAddr::new(IpAddr::V4(Ipv4Addr::UNSPECIFIED), 0)),
    )
    .await
    .expect("bind client endpoint");
    let host_port = host.primary_udp_port().expect("host UDP port");
    let host_peer = DiscoveredPeer::lan(
        host.local_peer(),
        vec![SocketAddr::new(IpAddr::V4(Ipv4Addr::LOCALHOST), host_port)],
    )
    .expect("host peer address");

    let accept_host = host.clone();
    let accept_task = tokio::spawn(async move { accept_host.accept().await });
    if let Ok(connection) = client.connect(&host_peer).await {
        let stream_result = timeout(
            Duration::from_secs(2),
            connection.open_bi_stream(StreamKind::Control),
        )
        .await
        .expect("untrusted connection close timeout");
        if stream_result.is_ok() {
            let close_result = timeout(Duration::from_secs(2), connection.read_datagram())
                .await
                .expect("untrusted connection close timeout");
            assert!(
                close_result.is_err(),
                "untrusted connection must be closed by host"
            );
        }
    }
    accept_task.abort();
    client.close().await;
    host.close().await;
}

#[tokio::test]
async fn mdns_advertised_peer_is_discovered_on_loopback_host() {
    let identity = DeviceIdentity::generate().expect("generate identity");
    let peer_id = PeerId::from_device_public_key(&identity.public_key()).expect("peer id");
    let port_probe = std::net::UdpSocket::bind((Ipv4Addr::LOCALHOST, 0)).expect("reserve port");
    let port = port_probe.local_addr().expect("probe address").port();
    drop(port_probe);

    let ports = MdnsPorts::single(port).expect("mDNS ports");
    let advertiser =
        MdnsAdvertiser::start(peer_id, ports, "Riflo Test Host").expect("advertise mDNS");
    let browser = MdnsBrowser::start().expect("browse mDNS");
    let discovered = browser
        .discover_one(Duration::from_secs(5))
        .await
        .expect("discover advertised peer");
    assert_eq!(discovered.peer_id, peer_id);
    assert_eq!(discovered.device_name.as_deref(), Some("Riflo Test Host"));
    assert!(!discovered.direct_addrs.is_empty());
    assert!(
        discovered
            .direct_addrs
            .iter()
            .any(|addr| addr.port() == port)
    );
    drop(advertiser);
}
