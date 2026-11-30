use std::sync::atomic::{AtomicBool, AtomicU32, AtomicUsize, Ordering};

static ENV_LOCK: std::sync::Mutex<()> = std::sync::Mutex::new(());

static FRAME_LEN: AtomicUsize = AtomicUsize::new(0);
static KEYFRAME_REQUESTS: AtomicU32 = AtomicU32::new(0);
static INPUT_KIND: AtomicU32 = AtomicU32::new(0);
static INPUT_A: AtomicU32 = AtomicU32::new(0);

// §7 onay testi — callback yakalanan request_id'yi paylaşır, test thread'i resolve eder
static APPROVAL_REQUEST: std::sync::atomic::AtomicU32 = std::sync::atomic::AtomicU32::new(0);

static APPROVAL_IDS: std::sync::Mutex<Vec<u32>> = std::sync::Mutex::new(Vec::new());

extern "C" fn on_approval_request_collect(
    _user_data: *mut core::ffi::c_void,
    _peer_hex: *const std::ffi::c_char,
    request_id: u32,
) {
    if let Ok(mut ids) = APPROVAL_IDS.lock() {
        ids.push(request_id);
    }
}

extern "C" fn on_approval_request(
    _user_data: *mut core::ffi::c_void,
    _peer_hex: *const std::ffi::c_char,
    request_id: u32,
) {
    APPROVAL_REQUEST.store(request_id, std::sync::atomic::Ordering::Release);
}

extern "C" fn on_frame(
    _user: *mut core::ffi::c_void,
    _pts: u64,
    _codec: u8,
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

static CLIPBOARD_PNG_LEN: AtomicUsize = AtomicUsize::new(0);
static CHAT_LEN: AtomicUsize = AtomicUsize::new(0);
static CHAT_CLIENT_LEN: AtomicUsize = AtomicUsize::new(0);

unsafe extern "C" fn chat_client_callback(_user_data: *mut std::ffi::c_void, text: *const std::ffi::c_char) {
    if !text.is_null() {
        let len = unsafe { std::ffi::CStr::from_ptr(text) }.to_bytes().len();
        CHAT_CLIENT_LEN.store(len, Ordering::SeqCst);
    }
}

unsafe extern "C" fn chat_callback(_user_data: *mut std::ffi::c_void, text: *const std::ffi::c_char) {
    if !text.is_null() {
        let len = unsafe { std::ffi::CStr::from_ptr(text) }.to_bytes().len();
        CHAT_LEN.store(len, Ordering::SeqCst);
    }
}

extern "C" fn on_clipboard(_user: *mut core::ffi::c_void, kind: i32, _data: *const u8, len: usize) {
    if kind == 1 {
        CLIPBOARD_LEN.store(len, Ordering::SeqCst);
    } else if kind == 2 {
        CLIPBOARD_PNG_LEN.store(len, Ordering::SeqCst);
    }
}

extern "C" fn on_input(_user: *mut core::ffi::c_void, kind: i32, a: i32, _b: i32, _c: i64) {
    INPUT_KIND.store(kind as u32, Ordering::SeqCst);
    INPUT_A.store(a as u32, Ordering::SeqCst);
}

static CURSOR_KIND: AtomicU32 = AtomicU32::new(0);
static AUDIO_LEN: AtomicUsize = AtomicUsize::new(0);

extern "C" fn on_cursor(_user: *mut core::ffi::c_void, kind: i32, _a: i32, _b: i32, _c: i64) {
    CURSOR_KIND.store(kind as u32, Ordering::SeqCst);
}

extern "C" fn on_audio(_user: *mut core::ffi::c_void, _data: *const i16, len: usize) {
    AUDIO_LEN.fetch_add(len, Ordering::SeqCst);
}

#[test]
fn ffi_host_client_video_and_input_roundtrip() {
    let _guard = ENV_LOCK.lock().unwrap_or_else(|e| e.into_inner());
    // paylaşılan static'ler önceki testin değerlerini taşır — bekleme döngüleri
    // bayat nonzero ile erken geçmesin diye sıfırlanır
    FRAME_LEN.store(0, Ordering::SeqCst);
    INPUT_KIND.store(0, Ordering::SeqCst);
    INPUT_A.store(0, Ordering::SeqCst);
    KEYFRAME_REQUESTS.store(0, Ordering::SeqCst);
    unsafe { std::env::set_var("RIFLO_IDENTITY_MEMORY", "1") };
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
            on_quality: None,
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
            Some(on_cursor),
            std::ptr::null_mut(),
            None,
            std::ptr::null_mut(),
            Some(on_audio),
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
                1,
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

    // close-reason observability smoke: sağlıklı açık oturumda untrusted=0 ve
    // reason "açık" — accessor'ların pointer/buffer zinciri doğrulanır
    assert_eq!(
        unsafe { riflo_ffi::riflo_session_closed_untrusted(client_session) },
        0,
        "açık oturum untrusted sayılmamalı"
    );
    let mut reason_buf = [0_i8; 256];
    let written = unsafe {
        riflo_ffi::riflo_session_close_reason(
            client_session,
            reason_buf.as_mut_ptr(),
            reason_buf.len(),
        )
    };
    assert!(written > 0, "close reason yazılmalı (açık durumu bile raporlanır)");
    let reason_text = unsafe { std::ffi::CStr::from_ptr(reason_buf.as_ptr()) }
        .to_str()
        .expect("utf8");
    assert_eq!(reason_text, "açık", "bağlantı açıkken reason metni");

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

    // png pano — baytlar wire'dan birebir geçmeli (içerik doğrulanmaz, taşıma testi)
    let png: Vec<u8> = vec![137, 80, 78, 71, 13, 10, 26, 10, 42, 42];
    assert_eq!(
        unsafe { riflo_ffi::riflo_session_send_clipboard_png(client_session, png.as_ptr(), png.len()) },
        0
    );
    let deadline = std::time::Instant::now() + std::time::Duration::from_secs(5);
    while CLIPBOARD_PNG_LEN.load(Ordering::SeqCst) == 0 && std::time::Instant::now() < deadline {
        std::thread::sleep(std::time::Duration::from_millis(10));
    }
    assert_eq!(
        CLIPBOARD_PNG_LEN.load(Ordering::SeqCst),
        png.len(),
        "clipboard png bytes must reach host through ffi"
    );

    // 16 MB üzeri reddedilir — pano akışı kilitlememeli
    let huge = vec![0u8; 16 * 1024 * 1024 + 1];
    assert_eq!(
        unsafe { riflo_ffi::riflo_session_send_clipboard_png(client_session, huge.as_ptr(), huge.len()) },
        -1,
        "oversized png rejected"
    );

    // sohbet — control stream üzerinden host'a ulaşmalı
    assert_eq!(
        unsafe { riflo_ffi::riflo_session_set_chat_callback(host_session, Some(chat_callback), std::ptr::null_mut()) },
        0
    );
    let chat = std::ffi::CString::new("merhaba").expect("cstring");
    assert_eq!(
        unsafe { riflo_ffi::riflo_session_send_chat(client_session, chat.as_ptr()) },
        0
    );
    let deadline = std::time::Instant::now() + std::time::Duration::from_secs(5);
    while CHAT_LEN.load(Ordering::SeqCst) == 0 && std::time::Instant::now() < deadline {
        std::thread::sleep(std::time::Duration::from_millis(10));
    }
    assert_eq!(CHAT_LEN.load(Ordering::SeqCst), "merhaba".len(), "chat must reach host through ffi");

    // ters yön: host → client da akmalı (control loop dispatch'i iki tarafta da var)
    assert_eq!(
        unsafe { riflo_ffi::riflo_session_set_chat_callback(client_session, Some(chat_client_callback), std::ptr::null_mut()) },
        0
    );
    let reply = std::ffi::CString::new("selam").expect("cstring");
    assert_eq!(
        unsafe { riflo_ffi::riflo_session_send_chat(host_session, reply.as_ptr()) },
        0
    );
    let deadline = std::time::Instant::now() + std::time::Duration::from_secs(5);
    while CHAT_CLIENT_LEN.load(Ordering::SeqCst) == 0 && std::time::Instant::now() < deadline {
        std::thread::sleep(std::time::Duration::from_millis(10));
    }
    assert_eq!(CHAT_CLIENT_LEN.load(Ordering::SeqCst), "selam".len(), "chat must reach client through ffi");

    assert_eq!(
        unsafe { riflo_ffi::riflo_session_send_cursor_position(host_session, 1000, 2000) },
        0,
        "cursor send must succeed"
    );
    let deadline = std::time::Instant::now() + std::time::Duration::from_secs(5);
    while CURSOR_KIND.load(Ordering::SeqCst) == 0 && std::time::Instant::now() < deadline {
        std::thread::sleep(std::time::Duration::from_millis(10));
    }
    assert_eq!(
        CURSOR_KIND.load(Ordering::SeqCst),
        6,
        "cursor position must reach client through ffi"
    );

    let pcm = vec![100_i16; 1920];
    let audio_rc =
        unsafe { riflo_ffi::riflo_session_send_audio_pcm(host_session, pcm.as_ptr(), pcm.len()) };
    assert_eq!(audio_rc, 0, "audio send must succeed, got rc={audio_rc}");
    let deadline = std::time::Instant::now() + std::time::Duration::from_secs(5);
    while AUDIO_LEN.load(Ordering::SeqCst) == 0 && std::time::Instant::now() < deadline {
        std::thread::sleep(std::time::Duration::from_millis(10));
    }
    assert!(
        AUDIO_LEN.load(Ordering::SeqCst) > 0,
        "audio pcm must reach client through ffi"
    );

    // capabilities çift yönlü ilan + sorgulama
    assert_eq!(
        unsafe { riflo_ffi::riflo_session_announce_capabilities(client_session, 0x81, 60, 2560, 1440) },
        0
    );
    assert_eq!(
        unsafe { riflo_ffi::riflo_session_announce_capabilities(host_session, 0x42, 120, 5120, 2880) },
        0
    );
    let mut host_caps = [0_u32; 4];
    let mut client_caps = [0_u32; 4];
    let deadline = std::time::Instant::now() + std::time::Duration::from_secs(5);
    loop {
        let host_rc = unsafe { riflo_ffi::riflo_session_peer_capabilities(host_session, host_caps.as_mut_ptr()) };
        let client_rc = unsafe { riflo_ffi::riflo_session_peer_capabilities(client_session, client_caps.as_mut_ptr()) };
        if host_rc == 0 && client_rc == 0 {
            break;
        }
        assert!(std::time::Instant::now() < deadline, "capabilities must arrive through ffi");
        std::thread::sleep(std::time::Duration::from_millis(20));
    }
    assert_eq!(host_caps[0], 0x81, "host sees client capabilities");
    assert_eq!(host_caps[1], 60, "client max fps");
    assert_eq!(client_caps[0], 0x42, "client sees host capabilities");
    assert_eq!(client_caps[2], 5120, "host max width");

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
    let _guard = ENV_LOCK.lock().unwrap_or_else(|e| e.into_inner());
    unsafe { std::env::remove_var("RIFLO_IDENTITY_ACCOUNT") };
    unsafe { std::env::set_var("RIFLO_IDENTITY_MEMORY", "1") };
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

static MAC_SEEN: AtomicBool = AtomicBool::new(false);

static PLATFORM_SEEN: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(false);

extern "C" fn on_discovered(
    _user: *mut core::ffi::c_void,
    _peer_id: *const i8,
    name: *const i8,
    _ip: *const i8,
    port: u16,
    mac: *const i8,
    platform: *const i8,
) {
    if !platform.is_null() {
        let text = unsafe { std::ffi::CStr::from_ptr(platform) }.to_string_lossy().into_owned();
        if text == std::env::consts::OS {
            PLATFORM_SEEN.store(true, Ordering::SeqCst);
        }
    }
    if !mac.is_null() {
        let text = unsafe { std::ffi::CStr::from_ptr(mac) }
            .to_string_lossy()
            .to_string();
        if text == "aabbccddeeff" {
            MAC_SEEN.store(true, Ordering::SeqCst);
        }
    }
    if !name.is_null() {
        let text = unsafe { std::ffi::CStr::from_ptr(name) }
            .to_string_lossy()
            .into_owned();
        // ağda başka Riflo advertiser'ları olabilir (ör. XCUITest harness'ı) —
        // yalnızca bu testin kendi hostu kaydedilir, yoksa test ortama bağlı flaky olur
        if text == "riflo-test-host" {
            DISCOVERED_PORT.store(port, Ordering::SeqCst);
            if let Ok(mut guard) = DISCOVERED_NAME.lock() {
                *guard = text;
            }
        }
    }
}

#[test]
fn ffi_discovery_finds_advertised_host() {
    let _guard = ENV_LOCK.lock().unwrap_or_else(|e| e.into_inner());
    unsafe { std::env::set_var("RIFLO_IDENTITY_MEMORY", "1") };
    assert_eq!(riflo_ffi::riflo_init(), 0);
    unsafe { std::env::set_var("RIFLO_IDENTITY_ACCOUNT", "test-discovery-host") };
    let mut host: *mut riflo_ffi::RifloHost = std::ptr::null_mut();
    assert_eq!(unsafe { riflo_ffi::riflo_host_create(&mut host) }, 0);
    unsafe { std::env::remove_var("RIFLO_IDENTITY_ACCOUNT") };

    let name = std::ffi::CString::new("riflo-test-host").expect("cstring");
    assert_eq!(
        unsafe {
            let mac = std::ffi::CString::new("aabbccddeeff").expect("cstring");
            riflo_ffi::riflo_host_advertise(host, name.as_ptr(), mac.as_ptr())
        },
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
    // WoL: advertise edilen MAC discovery TXT parse ile client'a ulaşmalı
    assert!(MAC_SEEN.load(Ordering::SeqCst), "WoL MAC discovery üzerinden öğrenilemedi");
    assert!(PLATFORM_SEEN.load(Ordering::SeqCst), "platform (os) TXT alanı discovery üzerinden gelmedi");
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
    let _guard = ENV_LOCK.lock().unwrap_or_else(|e| e.into_inner());
    unsafe { std::env::set_var("RIFLO_IDENTITY_MEMORY", "1") };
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

    // isim wire akışı — SECURITY.md §6: kullanıcı cihaz adını görebilmeli
    let host_name_c = std::ffi::CString::new("ffi-test-host").expect("host name");
    assert_eq!(unsafe { riflo_ffi::riflo_host_set_device_name(host, host_name_c.as_ptr()) }, 0);
    let client_name_c = std::ffi::CString::new("ffi-test-client").expect("client name");
    assert_eq!(unsafe { riflo_ffi::riflo_client_set_device_name(client, client_name_c.as_ptr()) }, 0);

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
            on_quality: None,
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
            Some(on_cursor),
            std::ptr::null_mut(),
            None,
            std::ptr::null_mut(),
            Some(on_audio),
            std::ptr::null_mut(),
            &mut client_session,
        )
    };
    assert_eq!(connect_status, 0, "paired devices must connect");
    assert!(!client_session.is_null());

    let (accept_status, host_session) = accept_handle.join().expect("accept join");
    assert_eq!(accept_status, 0);
    assert_ne!(host_session, 0);

    // single-use regression: aynı PIN ile ikinci pairing -4 dönmeli ve blocklanmamalı —
    // iOS XCUITest'te ikinci bağlanışın takılmasının kök nedeni bu yoldaydı
    let second_pair = unsafe {
        riflo_ffi::riflo_client_pair(
            client,
            ip_c.as_ptr(),
            port,
            host_peer_c.as_ptr(),
            pin_c.as_ptr(),
        )
    };
    assert!(second_pair == -4 || second_pair == -3, "reused PIN must fail fast (-4 rejected / -3 timeout), got {second_pair}");

    // trusted listeleme + revoke — SECURITY.md §6 kullanıcı peer'i görebilmeli ve silebilmeli
    let mut list_buf = [0_i8; 4096];
    let listed = unsafe {
        riflo_ffi::riflo_client_trusted_peers(client, list_buf.as_mut_ptr(), list_buf.len())
    };
    assert!(listed > 0, "pairing sonrası client trusted listesi boş olmamalı");
    let list_text = unsafe { std::ffi::CStr::from_ptr(list_buf.as_ptr()) }
        .to_str()
        .expect("list str")
        .to_owned();
    assert!(list_text.contains(&host_peer), "host pubkey listede olmalı");
    assert!(list_text.contains("ffi-test-host"), "host ismi pairing ile client kaydına yazılmalı: {list_text}");
    // host tarafında da client ismi kaydedilmiş olmalı
    let mut host_list_buf2 = [0_i8; 4096];
    let hl2 = unsafe {
        riflo_ffi::riflo_host_trusted_peers(host, host_list_buf2.as_mut_ptr(), host_list_buf2.len())
    };
    assert!(hl2 > 0);
    let host_list2 = unsafe { std::ffi::CStr::from_ptr(host_list_buf2.as_ptr()) }
        .to_str().expect("host list str 2").to_owned();
    assert!(host_list2.contains("ffi-test-client"), "client ismi host kaydına yazılmalı: {host_list2}");

    // acil kesme — SECURITY.md §7: tüm aktif oturumlar tek çağrıyla sonlandırılır
    let active_count = unsafe { riflo_ffi::riflo_host_active_session_count(host) };
    assert_eq!(active_count, 1, "oturum açıkken count 1 olmalı");
    let terminated = unsafe { riflo_ffi::riflo_host_terminate_all_sessions(host) };
    assert_eq!(terminated, 1, "bir oturum sonlandırılmalı");
    std::thread::sleep(std::time::Duration::from_millis(400));
    let after_terminate = unsafe { riflo_ffi::riflo_host_active_session_count(host) };
    assert_eq!(after_terminate, 0, "kesme sonrası aktif oturum kalmamalı");
    let post_terminate_input = unsafe { riflo_ffi::riflo_session_send_key_input(client_session, 30, true) };
    assert!(post_terminate_input != 0, "kesme sonrası input fail etmeli, got {post_terminate_input}");

    // trusted reconnect — kesme sonrası yeni oturum kurulabilmeli (revoke testi conn2 üzerinde)
    let host_addr2 = host as usize;
    let accept_handle2 = std::thread::spawn(move || {
        let host = host_addr2 as *mut riflo_ffi::RifloHost;
        let callbacks = riflo_ffi::RifloEncoderCallbacks {
            user_data: std::ptr::null_mut(),
            on_keyframe_request: Some(on_keyframe),
            on_bitrate: Some(on_bitrate),
            on_fps: Some(on_fps),
            on_quality: None,
        };
        let mut session: *mut riflo_ffi::RifloSession = std::ptr::null_mut();
        let status = unsafe {
            riflo_ffi::riflo_host_accept(
                host, callbacks, Some(on_input), std::ptr::null_mut(),
                Some(on_clipboard), std::ptr::null_mut(), &mut session,
            )
        };
        (status, session as usize)
    });
    std::thread::sleep(std::time::Duration::from_millis(200));
    let mut client_session2: *mut riflo_ffi::RifloSession = std::ptr::null_mut();
    let reconnect = unsafe {
        riflo_ffi::riflo_client_connect(
            client, ip_c.as_ptr(), port, host_peer_c.as_ptr(),
            Some(on_frame), std::ptr::null_mut(), Some(on_cursor), std::ptr::null_mut(),
            None, std::ptr::null_mut(), Some(on_audio), std::ptr::null_mut(),
            &mut client_session2,
        )
    };
    assert_eq!(reconnect, 0, "trusted reconnect başarılı olmalı");
    let (accept_status2, host_session2) = accept_handle2.join().expect("accept join 2");
    assert_eq!(accept_status2, 0);
    let client_session = client_session2;
    let host_session = host_session2;

    // host-revoke oturum sonlandırma — SECURITY.md §6: silme sonrası açık oturum da sonlandırılır.
    // client'ın peer id'si: host trusted listesindeki tek kayıt pairing sonrası client'tır
    let mut host_list_buf = [0_i8; 4096];
    let hl = unsafe {
        riflo_ffi::riflo_host_trusted_peers(host, host_list_buf.as_mut_ptr(), host_list_buf.len())
    };
    assert!(hl > 0, "host trusted listesi dolu olmalı");
    let host_list = unsafe { std::ffi::CStr::from_ptr(host_list_buf.as_ptr()) }
        .to_str().expect("host list str").to_owned();
    // liste formatı hex<TAB>name<TAB>... — revoke için yalnızca hex alanı
    let client_peer_hex = host_list.lines().next().expect("ilk kayıt")
        .split('\t').next().expect("hex alanı").to_owned();
    let client_peer_c = std::ffi::CString::new(client_peer_hex.clone()).expect("client peer cstr");

    // revoke öncesi input akıyor — bağlantı canlı
    let pre_input = unsafe { riflo_ffi::riflo_session_send_key_input(client_session, 30, true) };
    assert_eq!(pre_input, 0, "revoke öncesi input gönderimi başarılı");

    let host_revoke = unsafe { riflo_ffi::riflo_host_revoke_peer(host, client_peer_c.as_ptr()) };
    assert_eq!(host_revoke, 0, "host revoke başarılı olmalı");

    // close frame yayılımı için bekleme — iroh relay/direct path propagation
    std::thread::sleep(std::time::Duration::from_millis(1500));
    // host perspektifi: local close sonrası host'un kendi write'ı hemen fail etmeli —
    // bu, clone'ların aynı QUIC connection'ı paylaştığını doğrular
    let dummy = [0u8; 16];
    let host_video = unsafe {
        riflo_ffi::riflo_session_send_video(
            host_session as *mut riflo_ffi::RifloSession,
            dummy.as_ptr(), dummy.len(), 0, 1, true,
        )
    };
    let post_input = unsafe { riflo_ffi::riflo_session_send_key_input(client_session, 30, true) };
    assert!(post_input != 0, "revoke sonrası input gönderimi fail etmeli (oturum sonlandı), got {post_input}");

    let revoke_status = unsafe { riflo_ffi::riflo_client_revoke_peer(client, host_peer_c.as_ptr()) };
    assert_eq!(revoke_status, 0, "revoke başarılı olmalı");
    let after = unsafe {
        riflo_ffi::riflo_client_trusted_peers(client, list_buf.as_mut_ptr(), list_buf.len())
    };
    let after_text = unsafe { std::ffi::CStr::from_ptr(list_buf.as_ptr()) }
        .to_str()
        .expect("after str")
        .to_owned();
    assert!(!after_text.contains(&host_peer), "revoke sonrası host listede olmamalı (len={after})");

    unsafe {
        riflo_ffi::riflo_host_pairing_end(host);
        riflo_ffi::riflo_client_destroy(client);
        riflo_ffi::riflo_host_destroy(host);
    }
}

struct FileOfferState {
    transfer_id: std::sync::atomic::AtomicU32,
    name_seen: std::sync::atomic::AtomicBool,
}

extern "C" fn on_file_offer(
    user_data: *mut core::ffi::c_void,
    transfer_id: u32,
    _name: *const std::ffi::c_char,
    _size: u64,
) {
    let state = unsafe { &*(user_data as *const FileOfferState) };
    state
        .transfer_id
        .store(transfer_id, std::sync::atomic::Ordering::Release);
    state
        .name_seen
        .store(true, std::sync::atomic::Ordering::Release);
}

extern "C" fn on_file_progress(_user_data: *mut core::ffi::c_void, _done: u64, _total: u64) {}

extern "C" fn on_file_done(user_data: *mut core::ffi::c_void, status: i32) {
    let flag = unsafe { &*(user_data as *const std::sync::atomic::AtomicI32) };
    flag.store(status, std::sync::atomic::Ordering::Release);
}

#[test]
fn ffi_file_transfer_roundtrip() {
    let _guard = ENV_LOCK.lock().unwrap_or_else(|e| e.into_inner());
    unsafe { std::env::set_var("RIFLO_IDENTITY_MEMORY", "1") };
    assert_eq!(riflo_ffi::riflo_init(), 0);

    let mut host: *mut riflo_ffi::RifloHost = std::ptr::null_mut();
    let mut client: *mut riflo_ffi::RifloClient = std::ptr::null_mut();
    unsafe { std::env::set_var("RIFLO_IDENTITY_ACCOUNT", "ft-host-identity") };
    assert_eq!(unsafe { riflo_ffi::riflo_host_create(&mut host) }, 0);
    unsafe { std::env::set_var("RIFLO_IDENTITY_ACCOUNT", "ft-client-identity") };
    assert_eq!(unsafe { riflo_ffi::riflo_client_create(&mut client) }, 0);
    unsafe { std::env::remove_var("RIFLO_IDENTITY_ACCOUNT") };

    let mut host_peer_buf = [0_i8; 65];
    assert_eq!(
        unsafe { riflo_ffi::riflo_host_peer_id(host, host_peer_buf.as_mut_ptr(), 65) },
        0
    );
    let host_peer = unsafe { std::ffi::CStr::from_ptr(host_peer_buf.as_ptr()) }
        .to_str()
        .expect("str")
        .to_owned();
    let mut client_peer_buf = [0_i8; 65];
    assert_eq!(
        unsafe { riflo_ffi::riflo_client_peer_id(client, client_peer_buf.as_mut_ptr(), 65) },
        0
    );
    let client_peer = unsafe { std::ffi::CStr::from_ptr(client_peer_buf.as_ptr()) }
        .to_str()
        .expect("str")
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

    let offer_state = Box::leak(Box::new(FileOfferState {
        transfer_id: std::sync::atomic::AtomicU32::new(0),
        name_seen: std::sync::atomic::AtomicBool::new(false),
    }));

    let host_addr = host as usize;
    let offer_ptr = offer_state as *const FileOfferState as usize;
    let accept_handle = std::thread::spawn(move || {
        let host = host_addr as *mut riflo_ffi::RifloHost;
        let callbacks = riflo_ffi::RifloEncoderCallbacks {
            user_data: std::ptr::null_mut(),
            on_keyframe_request: Some(on_keyframe),
            on_bitrate: Some(on_bitrate),
            on_fps: Some(on_fps),
            on_quality: None,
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
        assert_eq!(status, 0);
        // gelen dosya callback'ini kaydet
        assert_eq!(
            unsafe {
                riflo_ffi::riflo_session_set_file_offer_callback(
                    session,
                    Some(on_file_offer),
                    offer_ptr as *mut core::ffi::c_void,
                )
            },
            0
        );
        (status, session as usize)
    });

    std::thread::sleep(std::time::Duration::from_millis(200));
    let mut port = 0_u16;
    assert_eq!(
        unsafe { riflo_ffi::riflo_host_udp_port(host, &mut port) },
        0
    );

    let host_peer_c = std::ffi::CString::new(host_peer).expect("cstring");
    let ip_c = std::ffi::CString::new("127.0.0.1").expect("cstring");
    let mut client_session: *mut riflo_ffi::RifloSession = std::ptr::null_mut();
    assert_eq!(
        unsafe {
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
        },
        0
    );

    // 512 KiB test dosyası
    let dir = std::env::temp_dir().join(format!("riflo-ffi-ft-{}", std::process::id()));
    std::fs::create_dir_all(&dir).expect("dir");
    let src = dir.join("payload.bin");
    let mut content = vec![0_u8; 512 * 1024 + 123];
    for (i, b) in content.iter_mut().enumerate() {
        *b = ((i * 17 + 3) % 241) as u8;
    }
    std::fs::write(&src, &content).expect("write");
    let dest = dir.join("received.bin");

    let done_flag = Box::leak(Box::new(std::sync::atomic::AtomicI32::new(-99)));
    let src_c = std::ffi::CString::new(src.to_str().expect("path")).expect("cstring");
    assert_eq!(
        unsafe {
            riflo_ffi::riflo_session_send_file(
                client_session,
                src_c.as_ptr(),
                Some(on_file_progress),
                Some(on_file_done),
                done_flag as *const std::sync::atomic::AtomicI32 as *mut core::ffi::c_void,
            )
        },
        0
    );

    // host tarafında offer gelene dek bekle, sonra kabul et
    let dest_clone = dest.clone();
    let accept_thread = std::thread::spawn(move || {
        for _ in 0..100 {
            if offer_state
                .name_seen
                .load(std::sync::atomic::Ordering::Acquire)
            {
                break;
            }
            std::thread::sleep(std::time::Duration::from_millis(50));
        }
        assert!(
            offer_state
                .name_seen
                .load(std::sync::atomic::Ordering::Acquire),
            "offer must arrive"
        );
        let transfer_id = offer_state
            .transfer_id
            .load(std::sync::atomic::Ordering::Acquire);
        (transfer_id, dest_clone)
    });
    let (transfer_id, dest_path) = accept_thread.join().expect("join");

    // host session üzerinden accept — host session handle'ı gerekli
    let (_, host_session) = accept_handle.join().expect("accept join");
    let dest_c = std::ffi::CString::new(dest_path.to_str().expect("path")).expect("cstring");
    assert_eq!(
        unsafe {
            riflo_ffi::riflo_session_file_accept(
                host_session as *mut riflo_ffi::RifloSession,
                transfer_id,
                dest_c.as_ptr(),
            )
        },
        0
    );

    // done callback gelene dek bekle
    for _ in 0..200 {
        if done_flag.load(std::sync::atomic::Ordering::Acquire) != -99 {
            break;
        }
        std::thread::sleep(std::time::Duration::from_millis(50));
    }
    assert_eq!(
        done_flag.load(std::sync::atomic::Ordering::Acquire),
        0,
        "transfer must complete"
    );

    // sha256 receiver tarafında doğrulanıyor; içerik birebir olmalı
    for _ in 0..40 {
        if std::fs::metadata(&dest).map(|m| m.len()).unwrap_or(0) == content.len() as u64 {
            break;
        }
        std::thread::sleep(std::time::Duration::from_millis(50));
    }
    let received = std::fs::read(&dest).expect("read dest");
    assert_eq!(received, content, "ffi file transfer must be byte-exact");

    let _ = std::fs::remove_dir_all(&dir);
    unsafe {
        riflo_ffi::riflo_client_destroy(client);
        riflo_ffi::riflo_host_destroy(host);
    }
}


#[test]
fn ffi_approval_policy_gates_connection() {
    let _guard = ENV_LOCK.lock().unwrap_or_else(|e| e.into_inner());
    unsafe { std::env::set_var("RIFLO_IDENTITY_MEMORY", "1") };
    assert_eq!(riflo_ffi::riflo_init(), 0);

    let mut host: *mut riflo_ffi::RifloHost = std::ptr::null_mut();
    let mut client: *mut riflo_ffi::RifloClient = std::ptr::null_mut();
    unsafe { std::env::set_var("RIFLO_IDENTITY_ACCOUNT", "approval-host") };
    assert_eq!(unsafe { riflo_ffi::riflo_host_create_with_approval(&mut host) }, 0);
    unsafe { std::env::set_var("RIFLO_IDENTITY_ACCOUNT", "approval-client") };
    assert_eq!(unsafe { riflo_ffi::riflo_client_create(&mut client) }, 0);
    unsafe { std::env::remove_var("RIFLO_IDENTITY_ACCOUNT") };

    // trust doğrudan — pairing akışını tekrarlamaya gerek yok
    let mut host_peer_buf = [0_i8; 65];
    assert_eq!(unsafe { riflo_ffi::riflo_host_peer_id(host, host_peer_buf.as_mut_ptr(), 65) }, 0);
    let host_peer = unsafe { std::ffi::CStr::from_ptr(host_peer_buf.as_ptr()) }
        .to_str().expect("peer str").to_owned();
    let mut client_peer_buf = [0_i8; 65];
    assert_eq!(unsafe { riflo_ffi::riflo_client_peer_id(client, client_peer_buf.as_mut_ptr(), 65) }, 0);
    let client_peer = unsafe { std::ffi::CStr::from_ptr(client_peer_buf.as_ptr()) }
        .to_str().expect("client peer str").to_owned();
    let host_peer_c = std::ffi::CString::new(host_peer.clone()).expect("cstring");
    let client_peer_c = std::ffi::CString::new(client_peer.clone()).expect("cstring");
    assert_eq!(unsafe { riflo_ffi::riflo_client_trust_peer(client, host_peer_c.as_ptr()) }, 0);
    assert_eq!(unsafe { riflo_ffi::riflo_host_trust_peer(host, client_peer_c.as_ptr()) }, 0);

    let mut port = 0_u16;
    assert_eq!(unsafe { riflo_ffi::riflo_host_udp_port(host, &mut port) }, 0);
    let ip_c = std::ffi::CString::new("127.0.0.1").expect("cstring");

    // The approval policy is already in force when the host starts.
    assert_eq!(unsafe {
        riflo_ffi::riflo_host_set_approval_callback(host, Some(on_approval_request), std::ptr::null_mut())
    }, 0);

    // senaryo 1: kullanıcı reddeder — connect fail etmeli
    APPROVAL_REQUEST.store(0, std::sync::atomic::Ordering::Release);
    let host_addr = host as usize;
    let reject_handle = std::thread::spawn(move || {
        // onay isteğini bekle ve reddet
        for _ in 0..100 {
            let id = APPROVAL_REQUEST.load(std::sync::atomic::Ordering::Acquire);
            if id != 0 {
                let host = host_addr as *mut riflo_ffi::RifloHost;
                return unsafe { riflo_ffi::riflo_host_resolve_approval(host, id, 0) };
            }
            std::thread::sleep(std::time::Duration::from_millis(20));
        }
        -9
    });
    let mut rejected_session: *mut riflo_ffi::RifloSession = std::ptr::null_mut();
    let rejected = unsafe {
        riflo_ffi::riflo_client_connect(
            client, ip_c.as_ptr(), port, host_peer_c.as_ptr(),
            Some(on_frame), std::ptr::null_mut(), Some(on_cursor), std::ptr::null_mut(),
            None, std::ptr::null_mut(), Some(on_audio), std::ptr::null_mut(),
            &mut rejected_session,
        )
    };
    let reject_rc = reject_handle.join().expect("reject join");
    assert_eq!(reject_rc, 0, "resolve başarılı olmalı");
    assert_eq!(rejected, -11, "denial must not be returned as a network failure");
    assert!(rejected_session.is_null());

    // senaryo 2: kullanıcı onaylar — connect başarılı
    APPROVAL_REQUEST.store(0, std::sync::atomic::Ordering::Release);
    let approve_handle = std::thread::spawn(move || {
        for _ in 0..100 {
            let id = APPROVAL_REQUEST.load(std::sync::atomic::Ordering::Acquire);
            if id != 0 {
                let host = host_addr as *mut riflo_ffi::RifloHost;
                return unsafe { riflo_ffi::riflo_host_resolve_approval(host, id, 1) };
            }
            std::thread::sleep(std::time::Duration::from_millis(20));
        }
        -9
    });
    let host_addr2 = host as usize;
    let accept_session = || std::thread::spawn(move || {
        let host = host_addr2 as *mut riflo_ffi::RifloHost;
        let callbacks = riflo_ffi::RifloEncoderCallbacks {
            user_data: std::ptr::null_mut(),
            on_keyframe_request: Some(on_keyframe),
            on_bitrate: Some(on_bitrate),
            on_fps: Some(on_fps),
            on_quality: None,
        };
        let mut session: *mut riflo_ffi::RifloSession = std::ptr::null_mut();
        let status = unsafe {
            riflo_ffi::riflo_host_accept(
                host, callbacks, Some(on_input), std::ptr::null_mut(),
                Some(on_clipboard), std::ptr::null_mut(), &mut session,
            )
        };
        (status, session as usize)
    });
    let accept_handle = accept_session();
    let mut approved_session: *mut riflo_ffi::RifloSession = std::ptr::null_mut();
    let approved = unsafe {
        riflo_ffi::riflo_client_connect(
            client, ip_c.as_ptr(), port, host_peer_c.as_ptr(),
            Some(on_frame), std::ptr::null_mut(), Some(on_cursor), std::ptr::null_mut(),
            None, std::ptr::null_mut(), Some(on_audio), std::ptr::null_mut(),
            &mut approved_session,
        )
    };
    let approve_rc = approve_handle.join().expect("approve join");
    assert_eq!(approve_rc, 0, "approve resolve başarılı");
    assert_eq!(approved, 0, "onay sonrası connect başarılı olmalı, got {approved}");
    let (accept_status, host_session) = accept_handle.join().expect("accept join");
    assert_eq!(accept_status, 0);

    unsafe {
        riflo_ffi::riflo_session_close(approved_session);
        riflo_ffi::riflo_session_close(host_session as *mut riflo_ffi::RifloSession);
        assert_eq!(riflo_ffi::riflo_host_set_peer_unattended(host, client_peer_c.as_ptr(), 1), 0);
    }

    APPROVAL_REQUEST.store(0, std::sync::atomic::Ordering::Release);
    let accept_handle = accept_session();
    let mut unattended_session = std::ptr::null_mut();
    let status = unsafe {
        riflo_ffi::riflo_client_connect(
            client, ip_c.as_ptr(), port, host_peer_c.as_ptr(),
            Some(on_frame), std::ptr::null_mut(), Some(on_cursor), std::ptr::null_mut(),
            None, std::ptr::null_mut(), Some(on_audio), std::ptr::null_mut(),
            &mut unattended_session,
        )
    };
    assert_eq!(status, 0);
    assert_eq!(APPROVAL_REQUEST.load(std::sync::atomic::Ordering::Acquire), 0);
    let (accept_status, host_session) = accept_handle.join().expect("unattended accept");
    assert_eq!(accept_status, 0);
    unsafe {
        riflo_ffi::riflo_session_close(unattended_session);
        riflo_ffi::riflo_session_close(host_session as *mut riflo_ffi::RifloSession);
        assert_eq!(riflo_ffi::riflo_host_set_peer_unattended(host, client_peer_c.as_ptr(), 0), 0);
        assert_eq!(riflo_ffi::riflo_host_set_approval_callback(host, None, std::ptr::null_mut()), 0);
    }
    let mut no_prompt_session = std::ptr::null_mut();
    let status = unsafe {
        riflo_ffi::riflo_client_connect(
            client, ip_c.as_ptr(), port, host_peer_c.as_ptr(),
            Some(on_frame), std::ptr::null_mut(), Some(on_cursor), std::ptr::null_mut(),
            None, std::ptr::null_mut(), Some(on_audio), std::ptr::null_mut(),
            &mut no_prompt_session,
        )
    };
    assert_eq!(status, -11, "without a prompt handler, fail closed");
    assert!(no_prompt_session.is_null());
    unsafe {
        riflo_ffi::riflo_client_destroy(client);
        riflo_ffi::riflo_host_destroy(host);
    }
}

/// SECURITY.md §6: erişimi kaldırılan cihazın yalnızca kendi oturumu kesilmeli.
/// terminate_peer hedefli kesme yapar, başka cihazların oturumuna dokunmaz.
#[test]
fn ffi_host_terminate_peer_closes_only_that_peer() {
    let _guard = ENV_LOCK.lock().unwrap_or_else(|e| e.into_inner());
    unsafe { std::env::set_var("RIFLO_IDENTITY_MEMORY", "1") };
    assert_eq!(riflo_ffi::riflo_init(), 0);

    let mut host: *mut riflo_ffi::RifloHost = std::ptr::null_mut();
    let mut client: *mut riflo_ffi::RifloClient = std::ptr::null_mut();
    unsafe { std::env::set_var("RIFLO_IDENTITY_ACCOUNT", "term-host") };
    assert_eq!(unsafe { riflo_ffi::riflo_host_create(&mut host) }, 0);
    unsafe { std::env::set_var("RIFLO_IDENTITY_ACCOUNT", "term-client") };
    assert_eq!(unsafe { riflo_ffi::riflo_client_create(&mut client) }, 0);
    unsafe { std::env::remove_var("RIFLO_IDENTITY_ACCOUNT") };

    // geçersiz girdiler oturum kurulmadan önce de reddedilmeli
    let bogus = std::ffi::CString::new("zz").expect("cstring");
    assert_eq!(
        unsafe { riflo_ffi::riflo_host_terminate_peer(host, bogus.as_ptr()) },
        -1,
        "geçersiz peer id reddedilmeli"
    );

    let mut host_peer_buf = [0_i8; 65];
    assert_eq!(unsafe { riflo_ffi::riflo_host_peer_id(host, host_peer_buf.as_mut_ptr(), 65) }, 0);
    let host_peer = unsafe { std::ffi::CStr::from_ptr(host_peer_buf.as_ptr()) }
        .to_str().expect("peer str").to_owned();
    let mut client_peer_buf = [0_i8; 65];
    assert_eq!(unsafe { riflo_ffi::riflo_client_peer_id(client, client_peer_buf.as_mut_ptr(), 65) }, 0);
    let client_peer = unsafe { std::ffi::CStr::from_ptr(client_peer_buf.as_ptr()) }
        .to_str().expect("peer str").to_owned();

    let client_peer_c = std::ffi::CString::new(client_peer.clone()).expect("cstring");
    assert_eq!(unsafe { riflo_ffi::riflo_host_trust_peer(host, client_peer_c.as_ptr()) }, 0);
    let host_peer_c = std::ffi::CString::new(host_peer.clone()).expect("cstring");
    assert_eq!(unsafe { riflo_ffi::riflo_client_trust_peer(client, host_peer_c.as_ptr()) }, 0);

    // bağlı olmayan cihaz için terminate 0 döner — oturum yoktu
    assert_eq!(
        unsafe { riflo_ffi::riflo_host_terminate_peer(host, client_peer_c.as_ptr()) },
        0,
        "oturumu olmayan cihaz için 0"
    );

    let host_addr = host as usize;
    let accept_handle = std::thread::spawn(move || {
        let host = host_addr as *mut riflo_ffi::RifloHost;
        let callbacks = riflo_ffi::RifloEncoderCallbacks {
            user_data: std::ptr::null_mut(),
            on_keyframe_request: Some(on_keyframe),
            on_bitrate: Some(on_bitrate),
            on_fps: Some(on_fps),
            on_quality: None,
        };
        let mut session: *mut riflo_ffi::RifloSession = std::ptr::null_mut();
        let status = unsafe {
            riflo_ffi::riflo_host_accept(
                host, callbacks, Some(on_input), std::ptr::null_mut(),
                Some(on_clipboard), std::ptr::null_mut(), &mut session,
            )
        };
        (status, session as usize)
    });
    std::thread::sleep(std::time::Duration::from_millis(200));

    let mut port = 0_u16;
    assert_eq!(unsafe { riflo_ffi::riflo_host_udp_port(host, &mut port) }, 0);
    let ip_c = std::ffi::CString::new("127.0.0.1").expect("cstring");
    let mut client_session: *mut riflo_ffi::RifloSession = std::ptr::null_mut();
    let connect_status = unsafe {
        riflo_ffi::riflo_client_connect(
            client, ip_c.as_ptr(), port, host_peer_c.as_ptr(),
            Some(on_frame), std::ptr::null_mut(), Some(on_cursor), std::ptr::null_mut(),
            None, std::ptr::null_mut(), Some(on_audio), std::ptr::null_mut(),
            &mut client_session,
        )
    };
    assert_eq!(connect_status, 0);
    let (accept_status, _) = accept_handle.join().expect("join");
    assert_eq!(accept_status, 0);

    assert_eq!(
        unsafe { riflo_ffi::riflo_host_active_session_count(host) },
        1,
        "oturum kayıtlı olmalı"
    );

    // hedefli kesme — yalnızca bu cihazın oturumu kapanır
    assert_eq!(
        unsafe { riflo_ffi::riflo_host_terminate_peer(host, client_peer_c.as_ptr()) },
        1,
        "açık oturum kapatılmalı"
    );
    assert_eq!(
        unsafe { riflo_ffi::riflo_host_active_session_count(host) },
        0,
        "oturum kaydı düşmeli"
    );

    // ikinci çağrı artık oturum bulamaz
    assert_eq!(
        unsafe { riflo_ffi::riflo_host_terminate_peer(host, client_peer_c.as_ptr()) },
        0
    );

    unsafe {
        riflo_ffi::riflo_session_close(client_session);
        riflo_ffi::riflo_client_destroy(client);
        riflo_ffi::riflo_host_destroy(host);
    }
}

/// Shutdown primitive'i bloklu accept'i bekletmeden uyandırmalı; aksi halde
/// destroy çağrısı accept thread'i hâlâ host handle okurken belleği serbest bırakırdı.
#[test]
fn ffi_host_shutdown_wakes_blocked_accept_and_is_idempotent() {
    let _guard = ENV_LOCK.lock().unwrap_or_else(|e| e.into_inner());
    unsafe { std::env::set_var("RIFLO_IDENTITY_MEMORY", "1") };
    assert_eq!(riflo_ffi::riflo_init(), 0);
    unsafe { std::env::set_var("RIFLO_IDENTITY_ACCOUNT", "shutdown-host") };
    let mut host: *mut riflo_ffi::RifloHost = std::ptr::null_mut();
    assert_eq!(unsafe { riflo_ffi::riflo_host_create(&mut host) }, 0);
    unsafe { std::env::remove_var("RIFLO_IDENTITY_ACCOUNT") };

    let host_addr = host as usize;
    let (tx, rx) = std::sync::mpsc::channel();
    std::thread::spawn(move || {
        let host = host_addr as *mut riflo_ffi::RifloHost;
        let callbacks = riflo_ffi::RifloEncoderCallbacks {
            user_data: std::ptr::null_mut(),
            on_keyframe_request: Some(on_keyframe),
            on_bitrate: Some(on_bitrate),
            on_fps: Some(on_fps),
            on_quality: None,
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
        let _ = tx.send((status, session as usize));
    });
    std::thread::sleep(std::time::Duration::from_millis(150));

    let started = std::time::Instant::now();
    assert_eq!(unsafe { riflo_ffi::riflo_host_shutdown(host) }, 0);
    assert_eq!(unsafe { riflo_ffi::riflo_host_shutdown(host) }, 0, "idempotent");
    assert!(started.elapsed() < std::time::Duration::from_secs(2));
    let (status, session) = rx
        .recv_timeout(std::time::Duration::from_secs(2))
        .expect("blocked accept must wake");
    assert_ne!(status, 0, "shutdown sonrası accept hata dönmeli");
    assert_eq!(session, 0, "shutdown'da session çıkmamalı");
    unsafe { riflo_ffi::riflo_host_destroy(host) };
}

/// Require-approval beklemede olan yavaş/kötü niyetli ilk aday accept loop'unu
/// kilitlememeli: ikinci adayın approval isteği ilk karar verilmeden önce çıkmalı.
#[test]
fn ffi_approval_candidates_do_not_head_of_line_block() {
    let _guard = ENV_LOCK.lock().unwrap_or_else(|e| e.into_inner());
    unsafe { std::env::set_var("RIFLO_IDENTITY_MEMORY", "1") };
    assert_eq!(riflo_ffi::riflo_init(), 0);
    let mut host: *mut riflo_ffi::RifloHost = std::ptr::null_mut();
    let mut client: *mut riflo_ffi::RifloClient = std::ptr::null_mut();
    unsafe { std::env::set_var("RIFLO_IDENTITY_ACCOUNT", "hol-host") };
    assert_eq!(unsafe { riflo_ffi::riflo_host_create(&mut host) }, 0);
    unsafe { std::env::set_var("RIFLO_IDENTITY_ACCOUNT", "hol-client") };
    assert_eq!(unsafe { riflo_ffi::riflo_client_create(&mut client) }, 0);
    unsafe { std::env::remove_var("RIFLO_IDENTITY_ACCOUNT") };

    let mut host_peer_buf = [0_i8; 65];
    assert_eq!(unsafe { riflo_ffi::riflo_host_peer_id(host, host_peer_buf.as_mut_ptr(), 65) }, 0);
    let host_peer = unsafe { std::ffi::CStr::from_ptr(host_peer_buf.as_ptr()) }
        .to_str().expect("peer str").to_owned();
    let mut client_peer_buf = [0_i8; 65];
    assert_eq!(unsafe { riflo_ffi::riflo_client_peer_id(client, client_peer_buf.as_mut_ptr(), 65) }, 0);
    let client_peer = unsafe { std::ffi::CStr::from_ptr(client_peer_buf.as_ptr()) }
        .to_str().expect("client peer str").to_owned();
    let host_peer_c = std::ffi::CString::new(host_peer).expect("cstring");
    let client_peer_c = std::ffi::CString::new(client_peer).expect("cstring");
    assert_eq!(unsafe { riflo_ffi::riflo_client_trust_peer(client, host_peer_c.as_ptr()) }, 0);
    assert_eq!(unsafe { riflo_ffi::riflo_host_trust_peer(host, client_peer_c.as_ptr()) }, 0);
    assert_eq!(unsafe { riflo_ffi::riflo_host_set_require_approval(host, 1) }, 0);
    assert_eq!(unsafe {
        riflo_ffi::riflo_host_set_approval_callback(host, Some(on_approval_request_collect), std::ptr::null_mut())
    }, 0);

    let mut port = 0_u16;
    assert_eq!(unsafe { riflo_ffi::riflo_host_udp_port(host, &mut port) }, 0);
    let ip_c = std::ffi::CString::new("127.0.0.1").expect("cstring");
    let client_addr = client as usize;
    let ip_text = ip_c.to_str().expect("ip").to_owned();
    let spawn_connect = |index: usize| {
        let ip_text = ip_text.clone();
        let host_peer_c = host_peer_c.clone();
        std::thread::spawn(move || {
            let client = client_addr as *mut riflo_ffi::RifloClient;
            let ip_c = std::ffi::CString::new(ip_text).expect("cstring");
            let mut session: *mut riflo_ffi::RifloSession = std::ptr::null_mut();
            let status = unsafe {
                riflo_ffi::riflo_client_connect(
                    client, ip_c.as_ptr(), port, host_peer_c.as_ptr(),
                    Some(on_frame), std::ptr::null_mut(), Some(on_cursor), std::ptr::null_mut(),
                    None, std::ptr::null_mut(), Some(on_audio), std::ptr::null_mut(),
                    &mut session,
                )
            };
            (index, status, session as usize)
        })
    };
    let first = spawn_connect(1);
    let deadline = std::time::Instant::now() + std::time::Duration::from_secs(8);
    while APPROVAL_IDS.lock().map(|ids| ids.len()).unwrap_or(0) < 1 {
        assert!(std::time::Instant::now() < deadline, "ilk approval gelmedi");
        std::thread::sleep(std::time::Duration::from_millis(20));
    }
    let second = spawn_connect(2);
    while APPROVAL_IDS.lock().map(|ids| ids.len()).unwrap_or(0) < 2 {
        assert!(
            std::time::Instant::now() < deadline,
            "ikinci approval ilk karar beklenirken gelmedi — accept loop HOL bloklu"
        );
        std::thread::sleep(std::time::Duration::from_millis(20));
    }
    let ids: Vec<u32> = APPROVAL_IDS.lock().expect("ids").drain(..).collect();
    assert_ne!(ids[0], ids[1], "approval id'leri ayrı olmalı");
    for id in ids {
        assert_eq!(unsafe { riflo_ffi::riflo_host_resolve_approval(host, id, 0) }, 0);
    }
    let _ = first.join().expect("first join");
    let _ = second.join().expect("second join");
    unsafe {
        riflo_ffi::riflo_client_destroy(client);
        riflo_ffi::riflo_host_destroy(host);
    }
}
