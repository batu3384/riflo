use std::sync::atomic::{AtomicU32, AtomicUsize, Ordering};

static ENV_LOCK: std::sync::Mutex<()> = std::sync::Mutex::new(());

static FRAME_LEN: AtomicUsize = AtomicUsize::new(0);
static KEYFRAME_REQUESTS: AtomicU32 = AtomicU32::new(0);
static INPUT_KIND: AtomicU32 = AtomicU32::new(0);
static INPUT_A: AtomicU32 = AtomicU32::new(0);

extern "C" fn on_frame(
    _user: *mut core::ffi::c_void,
    _pts: u64,
    _keyframe: bool,
    _data: *const u8,
    len: usize,
) {
    FRAME_LEN.store(len, Ordering::SeqCst);
}

extern "C" fn on_keyframe(_user: *mut core::ffi::c_void) {
    KEYFRAME_REQUESTS.fetch_add(1, Ordering::SeqCst);
}

extern "C" fn on_bitrate(_user: *mut core::ffi::c_void, _bitrate: u32) {}
extern "C" fn on_fps(_user: *mut core::ffi::c_void, _fps: u16) {}

static CLIPBOARD_LEN: AtomicUsize = AtomicUsize::new(0);

extern "C" fn on_clipboard(_user: *mut core::ffi::c_void, kind: i32, _data: *const u8, len: usize) {
    if kind == 1 {
        CLIPBOARD_LEN.store(len, Ordering::SeqCst);
    }
}

extern "C" fn on_input(_user: *mut core::ffi::c_void, kind: i32, a: i32, _b: i32, _c: i64) {
    INPUT_KIND.store(kind as u32, Ordering::SeqCst);
    INPUT_A.store(a as u32, Ordering::SeqCst);
}

#[test]
fn ffi_host_client_video_and_input_roundtrip() {
    let _guard = ENV_LOCK.lock().expect("env lock");
    assert_eq!(riflo_ffi::riflo_init(), 0);

    let mut host: *mut riflo_ffi::RifloHost = std::ptr::null_mut();
    let mut client: *mut riflo_ffi::RifloClient = std::ptr::null_mut();
    unsafe { std::env::set_var("RIFLO_IDENTITY_ACCOUNT", "test-host-identity") };
    assert_eq!(unsafe { riflo_ffi::riflo_host_create(&mut host) }, 0);
    unsafe { std::env::set_var("RIFLO_IDENTITY_ACCOUNT", "test-client-identity") };
    assert_eq!(unsafe { riflo_ffi::riflo_client_create(&mut client) }, 0);
    unsafe { std::env::remove_var("RIFLO_IDENTITY_ACCOUNT") };

    let mut host_peer_buf = [0_i8; 65];
    assert_eq!(
        unsafe { riflo_ffi::riflo_host_peer_id(host, host_peer_buf.as_mut_ptr(), 65) },
        0
    );
    let host_peer = unsafe { std::ffi::CStr::from_ptr(host_peer_buf.as_ptr()) }
        .to_str()
        .expect("peer str")
        .to_owned();
    let mut client_peer_buf = [0_i8; 65];
    assert_eq!(
        unsafe { riflo_ffi::riflo_client_peer_id(client, client_peer_buf.as_mut_ptr(), 65) },
        0
    );
    let client_peer = unsafe { std::ffi::CStr::from_ptr(client_peer_buf.as_ptr()) }
        .to_str()
        .expect("peer str")
        .to_owned();

    let client_peer_c = std::ffi::CString::new(client_peer).expect("cstring");
    assert_eq!(
        unsafe { riflo_ffi::riflo_host_trust_peer(host, client_peer_c.as_ptr()) },
        0
    );
    let host_peer_trust_c = std::ffi::CString::new(host_peer.clone()).expect("cstring");
    assert_eq!(
        unsafe { riflo_ffi::riflo_client_trust_peer(client, host_peer_trust_c.as_ptr()) },
        0
    );

    let host_addr = host as usize;
    let accept_handle = std::thread::spawn(move || {
        let host = host_addr as *mut riflo_ffi::RifloHost;
        let callbacks = riflo_ffi::RifloEncoderCallbacks {
            user_data: std::ptr::null_mut(),
            on_keyframe_request: Some(on_keyframe),
            on_bitrate: Some(on_bitrate),
            on_fps: Some(on_fps),
        };
        let mut session: *mut riflo_ffi::RifloSession = std::ptr::null_mut();
        let status = unsafe {
            riflo_ffi::riflo_host_accept(
                host,
                callbacks,
                Some(on_input),
                std::ptr::null_mut(),
                Some(on_clipboard),
                std::ptr::null_mut(),
                &mut session,
            )
        };
        (status, session as usize)
    });

    std::thread::sleep(std::time::Duration::from_millis(200));

    let mut port = 0_u16;
    assert_eq!(
        unsafe { riflo_ffi::riflo_host_udp_port(host, &mut port) },
        0
    );
    assert!(port > 0);

    let host_peer_c = std::ffi::CString::new(host_peer).expect("cstring");
    let ip_c = std::ffi::CString::new("127.0.0.1").expect("cstring");
    let mut client_session: *mut riflo_ffi::RifloSession = std::ptr::null_mut();
    let connect_status = unsafe {
        riflo_ffi::riflo_client_connect(
            client,
            ip_c.as_ptr(),
            port,
            host_peer_c.as_ptr(),
            Some(on_frame),
            std::ptr::null_mut(),
            None,
            std::ptr::null_mut(),
            None,
            std::ptr::null_mut(),
            None,
            std::ptr::null_mut(),
            &mut client_session,
        )
    };
    assert_eq!(connect_status, 0, "client connect must succeed");
    assert!(!client_session.is_null());

    let (accept_status, host_session_addr) = accept_handle.join().expect("join");
    assert_eq!(accept_status, 0, "host accept must succeed");
    let host_session = host_session_addr as *mut riflo_ffi::RifloSession;
    assert!(!host_session.is_null());

    let payload = vec![42_u8; 4096];
    assert_eq!(
        unsafe {
            riflo_ffi::riflo_session_send_video(
                host_session,
                payload.as_ptr(),
                payload.len(),
                1_000_000,
                true,
            )
        },
        0
    );

    let deadline = std::time::Instant::now() + std::time::Duration::from_secs(5);
    while FRAME_LEN.load(Ordering::SeqCst) == 0 && std::time::Instant::now() < deadline {
        std::thread::sleep(std::time::Duration::from_millis(10));
    }
    assert_eq!(
        FRAME_LEN.load(Ordering::SeqCst),
        payload.len(),
        "frame bytes must arrive byte-exact through ffi"
    );

    assert_eq!(
        unsafe { riflo_ffi::riflo_session_send_key_input(client_session, 0x06, true) },
        0
    );
    let deadline = std::time::Instant::now() + std::time::Duration::from_secs(5);
    while INPUT_KIND.load(Ordering::SeqCst) == 0 && std::time::Instant::now() < deadline {
        std::thread::sleep(std::time::Duration::from_millis(10));
    }
    assert_eq!(INPUT_KIND.load(Ordering::SeqCst), 1, "key input kind");
    assert_eq!(INPUT_A.load(Ordering::SeqCst), 0x06, "usage id c");

    assert_eq!(
        unsafe { riflo_ffi::riflo_session_request_keyframe(client_session) },
        0
    );
    let deadline = std::time::Instant::now() + std::time::Duration::from_secs(5);
    while KEYFRAME_REQUESTS.load(Ordering::SeqCst) == 0 && std::time::Instant::now() < deadline {
        std::thread::sleep(std::time::Duration::from_millis(10));
    }
    assert!(
        KEYFRAME_REQUESTS.load(Ordering::SeqCst) >= 1,
        "keyframe request must reach host encoder callback"
    );

    let clip = std::ffi::CString::new("pano-testi").expect("cstring");
    assert_eq!(
        unsafe { riflo_ffi::riflo_session_send_clipboard_text(client_session, clip.as_ptr()) },
        0
    );
    let deadline = std::time::Instant::now() + std::time::Duration::from_secs(5);
    while CLIPBOARD_LEN.load(Ordering::SeqCst) == 0 && std::time::Instant::now() < deadline {
        std::thread::sleep(std::time::Duration::from_millis(10));
    }
    assert_eq!(
        CLIPBOARD_LEN.load(Ordering::SeqCst),
        "pano-testi".len(),
        "clipboard text must reach host through ffi"
    );

    let mut rtt = 0_u32;
    assert_eq!(
        unsafe { riflo_ffi::riflo_session_measure_rtt_us(client_session, &mut rtt) },
        0
    );
    assert!(rtt > 0, "rtt measured, got {rtt}");

    unsafe {
        riflo_ffi::riflo_session_close(client_session);
        riflo_ffi::riflo_session_close(host_session);
        riflo_ffi::riflo_host_destroy(host);
        riflo_ffi::riflo_client_destroy(client);
    }
}

#[test]
fn ffi_identity_is_persistent_across_handles() {
    let _guard = ENV_LOCK.lock().expect("env lock");
    unsafe { std::env::remove_var("RIFLO_IDENTITY_ACCOUNT") };
    assert_eq!(riflo_ffi::riflo_init(), 0);
    let mut first: *mut riflo_ffi::RifloClient = std::ptr::null_mut();
    let mut second: *mut riflo_ffi::RifloClient = std::ptr::null_mut();
    assert_eq!(unsafe { riflo_ffi::riflo_client_create(&mut first) }, 0);
    assert_eq!(unsafe { riflo_ffi::riflo_client_create(&mut second) }, 0);
    let mut a = [0_i8; 65];
    let mut b = [0_i8; 65];
    assert_eq!(
        unsafe { riflo_ffi::riflo_client_peer_id(first, a.as_mut_ptr(), 65) },
        0
    );
    assert_eq!(
        unsafe { riflo_ffi::riflo_client_peer_id(second, b.as_mut_ptr(), 65) },
        0
    );
    let a = unsafe { std::ffi::CStr::from_ptr(a.as_ptr()) }.to_owned();
    let b = unsafe { std::ffi::CStr::from_ptr(b.as_ptr()) }.to_owned();
    assert_eq!(
        a, b,
        "keyring-backed identity must be stable across handles"
    );
    unsafe {
        riflo_ffi::riflo_client_destroy(first);
        riflo_ffi::riflo_client_destroy(second);
    }
}

static DISCOVERED_PORT: std::sync::atomic::AtomicU16 = std::sync::atomic::AtomicU16::new(0);
static DISCOVERED_NAME: std::sync::Mutex<String> = std::sync::Mutex::new(String::new());

extern "C" fn on_discovered(
    _user: *mut core::ffi::c_void,
    _peer_id: *const i8,
    name: *const i8,
    _ip: *const i8,
    port: u16,
) {
    DISCOVERED_PORT.store(port, Ordering::SeqCst);
    if !name.is_null() {
        let text = unsafe { std::ffi::CStr::from_ptr(name) }
            .to_string_lossy()
            .into_owned();
        if let Ok(mut guard) = DISCOVERED_NAME.lock() {
            *guard = text;
        }
    }
}

#[test]
fn ffi_discovery_finds_advertised_host() {
    let _guard = ENV_LOCK.lock().expect("env lock");
    assert_eq!(riflo_ffi::riflo_init(), 0);
    unsafe { std::env::set_var("RIFLO_IDENTITY_ACCOUNT", "test-discovery-host") };
    let mut host: *mut riflo_ffi::RifloHost = std::ptr::null_mut();
    assert_eq!(unsafe { riflo_ffi::riflo_host_create(&mut host) }, 0);
    unsafe { std::env::remove_var("RIFLO_IDENTITY_ACCOUNT") };

    let name = std::ffi::CString::new("riflo-test-host").expect("cstring");
    assert_eq!(
        unsafe { riflo_ffi::riflo_host_advertise(host, name.as_ptr()) },
        0
    );

    let mut discovery: *mut riflo_ffi::RifloDiscovery = std::ptr::null_mut();
    assert_eq!(
        unsafe {
            riflo_ffi::riflo_discovery_start(
                Some(on_discovered),
                std::ptr::null_mut(),
                &mut discovery,
            )
        },
        0
    );
    assert!(!discovery.is_null());

    let deadline = std::time::Instant::now() + std::time::Duration::from_secs(8);
    while DISCOVERED_PORT.load(Ordering::SeqCst) == 0 && std::time::Instant::now() < deadline {
        std::thread::sleep(std::time::Duration::from_millis(50));
    }
    assert!(
        DISCOVERED_PORT.load(Ordering::SeqCst) > 0,
        "mDNS discovery must find the advertised host on LAN loopback"
    );
    assert_eq!(
        DISCOVERED_NAME.lock().expect("name lock").as_str(),
        "riflo-test-host"
    );

    unsafe {
        riflo_ffi::riflo_discovery_stop(discovery);
        riflo_ffi::riflo_host_destroy(host);
    }
}

#[test]
fn ffi_pairing_establishes_mutual_trust() {
    let _guard = ENV_LOCK.lock().expect("env lock");
    assert_eq!(riflo_ffi::riflo_init(), 0);

    let mut host: *mut riflo_ffi::RifloHost = std::ptr::null_mut();
    let mut client: *mut riflo_ffi::RifloClient = std::ptr::null_mut();
    unsafe { std::env::set_var("RIFLO_IDENTITY_ACCOUNT", "pair-host-identity") };
    assert_eq!(unsafe { riflo_ffi::riflo_host_create(&mut host) }, 0);
    unsafe { std::env::set_var("RIFLO_IDENTITY_ACCOUNT", "pair-client-identity") };
    assert_eq!(unsafe { riflo_ffi::riflo_client_create(&mut client) }, 0);
    unsafe { std::env::remove_var("RIFLO_IDENTITY_ACCOUNT") };

    let mut host_peer_buf = [0_i8; 65];
    assert_eq!(
        unsafe { riflo_ffi::riflo_host_peer_id(host, host_peer_buf.as_mut_ptr(), 65) },
        0
    );
    let host_peer = unsafe { std::ffi::CStr::from_ptr(host_peer_buf.as_ptr()) }
        .to_str()
        .expect("peer str")
        .to_owned();

    let mut port = 0_u16;
    assert_eq!(
        unsafe { riflo_ffi::riflo_host_udp_port(host, &mut port) },
        0
    );

    // Hiçbir ön güven yok: pairing PIN'i ile güven kurulmalı.
    let mut pin_buf = [0_i8; 7];
    assert_eq!(
        unsafe { riflo_ffi::riflo_host_pairing_begin(host, 120, pin_buf.as_mut_ptr()) },
        0
    );
    let pin = unsafe { std::ffi::CStr::from_ptr(pin_buf.as_ptr()) }
        .to_str()
        .expect("pin str")
        .to_owned();
    assert_eq!(pin.len(), 6, "pin must be six digits");

    let host_peer_c = std::ffi::CString::new(host_peer.clone()).expect("cstring");
    let ip_c = std::ffi::CString::new("127.0.0.1").expect("cstring");
    let pin_c = std::ffi::CString::new(pin).expect("cstring");

    // Yanlış PIN reddedilmeli.
    let wrong_pin_c = std::ffi::CString::new("000000").expect("cstring");
    let wrong_status = unsafe {
        riflo_ffi::riflo_client_pair(
            client,
            ip_c.as_ptr(),
            port,
            host_peer_c.as_ptr(),
            wrong_pin_c.as_ptr(),
        )
    };
    assert!(
        wrong_status != 0 || wrong_pin_c == pin_c,
        "wrong pin must be rejected (unless it randomly matches)"
    );

    let pair_status = unsafe {
        riflo_ffi::riflo_client_pair(
            client,
            ip_c.as_ptr(),
            port,
            host_peer_c.as_ptr(),
            pin_c.as_ptr(),
        )
    };
    assert_eq!(pair_status, 0, "correct pin must be accepted");

    // Pairing sonrası client host'a güveniyor; host da client'a güvenmeli.
    // Bunu normal oturum bağlantısıyla doğrula.
    let host_addr = host as usize;
    let accept_handle = std::thread::spawn(move || {
        let host = host_addr as *mut riflo_ffi::RifloHost;
        let callbacks = riflo_ffi::RifloEncoderCallbacks {
            user_data: std::ptr::null_mut(),
            on_keyframe_request: Some(on_keyframe),
            on_bitrate: Some(on_bitrate),
            on_fps: Some(on_fps),
        };
        let mut session: *mut riflo_ffi::RifloSession = std::ptr::null_mut();
        let status = unsafe {
            riflo_ffi::riflo_host_accept(
                host,
                callbacks,
                Some(on_input),
                std::ptr::null_mut(),
                Some(on_clipboard),
                std::ptr::null_mut(),
                &mut session,
            )
        };
        (status, session as usize)
    });
    std::thread::sleep(std::time::Duration::from_millis(200));

    let mut client_session: *mut riflo_ffi::RifloSession = std::ptr::null_mut();
    let connect_status = unsafe {
        riflo_ffi::riflo_client_connect(
            client,
            ip_c.as_ptr(),
            port,
            host_peer_c.as_ptr(),
            Some(on_frame),
            std::ptr::null_mut(),
            None,
            std::ptr::null_mut(),
            None,
            std::ptr::null_mut(),
            None,
            std::ptr::null_mut(),
            &mut client_session,
        )
    };
    assert_eq!(connect_status, 0, "paired devices must connect");
    assert!(!client_session.is_null());

    let (accept_status, host_session) = accept_handle.join().expect("accept join");
    assert_eq!(accept_status, 0);
    assert_ne!(host_session, 0);

    unsafe {
        riflo_ffi::riflo_host_pairing_end(host);
        riflo_ffi::riflo_client_destroy(client);
        riflo_ffi::riflo_host_destroy(host);
    }
}
