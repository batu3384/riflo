#ifndef RIFLO_H
#define RIFLO_H

#include <stdint.h>
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct RifloHost RifloHost;
typedef struct RifloClient RifloClient;
typedef struct RifloSession RifloSession;

typedef enum RifloStatus {
    RIFLO_OK = 0,
    RIFLO_ERR_INVALID_ARGUMENT = -1,
    RIFLO_ERR_INTERNAL = -2,
    RIFLO_ERR_NETWORK = -3,
    RIFLO_ERR_CLOSED = -4
} RifloStatus;

typedef enum RifloInputKind {
    RIFLO_INPUT_KEY = 1,
    RIFLO_INPUT_MOUSE_MOVE_ABS = 2,
    RIFLO_INPUT_MOUSE_MOVE_REL = 3,
    RIFLO_INPUT_MOUSE_BUTTON = 4,
    RIFLO_INPUT_SCROLL = 5,
    RIFLO_INPUT_CURSOR_POSITION = 6,
    RIFLO_INPUT_CURSOR_SHAPE_REF = 7
} RifloInputKind;

typedef void (*RifloFrameCallback)(
    void* user_data,
    uint64_t pts_ns,
    uint8_t codec,
    bool keyframe,
    const uint8_t* data,
    uintptr_t len
);

typedef void (*RifloInputCallback)(
    void* user_data,
    int32_t kind,
    int32_t a,
    int32_t b,
    int64_t c
);

typedef void (*RifloAudioPcmCallback)(void* user_data, const int16_t* pcm, uintptr_t samples);
typedef void (*RifloClipboardCallback)(void* user_data, int32_t kind, const uint8_t* data, uintptr_t len);
typedef void (*RifloKeyframeRequestCallback)(void* user_data);
typedef void (*RifloBitrateCallback)(void* user_data, uint32_t bitrate);
typedef void (*RifloFpsCallback)(void* user_data, uint16_t fps);
typedef void (*RifloQualityCallback)(void* user_data, uint8_t profile);

typedef struct RifloEncoderCallbacks {
    void* user_data;
    RifloKeyframeRequestCallback on_keyframe_request;
    RifloBitrateCallback on_bitrate;
    RifloFpsCallback on_fps;
    RifloQualityCallback on_quality;
} RifloEncoderCallbacks;

typedef struct RifloPeerInfo {
    char peer_id[65]; /* hex, 64 chars + NUL */
    char name[64];
} RifloPeerInfo;

typedef void (*RifloDiscoveryCallback)(void* user_data, const RifloPeerInfo* peer);

typedef struct RifloDiscovery RifloDiscovery;

typedef void (*RifloDiscoveredCallback)(
    void* user_data,
    const char* peer_id,
    const char* name,
    const char* ip,
    uint16_t port,
    const char* mac_hex,
    const char* platform
);
/* ip boş ve port 0 ise cihaz ağdan kayboldu demektir. platform: "macos", "windows", "ios" veya boş. */

typedef struct RifloTelemetry {
    uint32_t rtt_us;
    uint32_t loss_permille;
    uint16_t fps;
    uint32_t bitrate_bps;
    bool rtt_valid;
} RifloTelemetry;

int32_t riflo_init(void);

int32_t riflo_host_create(RifloHost** out_host);
int32_t riflo_client_create(RifloClient** out_client);
void riflo_host_destroy(RifloHost* host);
void riflo_client_destroy(RifloClient* client);
/* Host endpoint + mDNS ilanını kapatır ve bloklu riflo_host_accept'i hata ile uyandırır.
 * Idempotent. destroy da aynı kapatmayı yapar; önce açıkça shutdown çağırmak
 * accept thread'inin düzenli çıkmasını sağlar. */
int32_t riflo_host_shutdown(RifloHost* host);

int32_t riflo_host_peer_id(RifloHost* host, char* out_buffer, uintptr_t buffer_len);
int32_t riflo_client_peer_id(RifloClient* client, char* out_buffer, uintptr_t buffer_len);

int32_t riflo_host_udp_port(RifloHost* host, uint16_t* out_port);
int32_t riflo_host_advertise(RifloHost* host, const char* device_name, const char* mac_hex);
int32_t riflo_discovery_start(RifloDiscoveredCallback callback, void* user_data, RifloDiscovery** out_discovery);
void riflo_discovery_stop(RifloDiscovery* discovery);
int32_t riflo_client_trust_peer(RifloClient* client, const char* peer_id);
int32_t riflo_host_trust_peer(RifloHost* host, const char* peer_id);
/* SECURITY.md §6: pairing'de karşı tarafa ilan edilen cihaz adı — kullanıcı trusted
 * listesinde cihazları isimleriyle görebilmeli. 64 karakterle sınırlı. */
int32_t riflo_host_set_device_name(RifloHost* host, const char* name);
int32_t riflo_client_set_device_name(RifloClient* client, const char* name);

/* SECURITY.md §7: acil kesme — tüm aktif oturumları sonlandırır, kapatılan sayıyı döndürür.
 * active_session_count oturum göstergesi için canlı oturum sayısını verir. */
/* SECURITY.md §7: bağlantı onay politikası.
 * require nonzero ise her trusted bağlantı için approval callback çağrılır;
 * karar riflo_host_resolve_approval ile döner. 30s içinde karar gelmezse ret. */
typedef void (*RifloApprovalCallback)(void* user_data, const char* peer_hex, uint32_t request_id);
int32_t riflo_host_set_require_approval(RifloHost* host, int32_t require);
int32_t riflo_host_create_with_approval(RifloHost** out_host);
int32_t riflo_host_set_peer_unattended(RifloHost* host, const char* peer_id, int32_t enabled);
int32_t riflo_host_set_approval_callback(RifloHost* host, RifloApprovalCallback callback, void* user_data);
int32_t riflo_host_resolve_approval(RifloHost* host, uint32_t request_id, int32_t approved);

/* SECURITY.md §7: nonzero = yalnızca yerel ağ (relay kapalı). create öncesi çağrılmalı. */
void riflo_set_lan_only(int32_t lan_only);

/* Host birincil UDP portu — QR pairing payload'u için. */
uint16_t riflo_host_port(RifloHost* host);

/* Ağ değişimi bildirimi — iroh connection migration'ı tetikler. */
int32_t riflo_host_network_change(RifloHost* host);
int32_t riflo_client_network_change(RifloClient* client);

/* Bağlantı kaybı algılama — session bağlantısı kapandıysa 1, açıksa 0. */
int32_t riflo_session_is_closed(RifloSession* session);

/* Bağlantı host'un auth-failure close'uyla (untrusted rejection) kapandıysa 1,
   açık ya da başka nedenle kapalıysa 0, hatada negatif. */
int32_t riflo_session_closed_untrusted(RifloSession* session);

/* QUIC close reason'ın okunabilir özeti null-terminated yazılır — bağlantı
   açıksa "açık". Dönüş: yazılan byte sayısı (null hariç), hatada negatif. */
int32_t riflo_session_close_reason(RifloSession* session, char* out_buffer, size_t buffer_len);

int32_t riflo_host_terminate_all_sessions(RifloHost* host);

/* Yalnizca verilen cihazin oturumunu kapatir — peer_id hex string.
   Donus: 1 oturum kapatildi, 0 oturumu yoktu, negatif hata. */
int32_t riflo_host_terminate_peer(RifloHost* host, const char* peer_id);

/* Pano PNG goruntusu gonderir — data len byte okunabilir olmali; 16 MB uzeri reddedilir. */
int32_t riflo_session_send_clipboard_png(RifloSession* session, const uint8_t* data, size_t len);
int32_t riflo_host_active_session_count(RifloHost* host);

int32_t riflo_client_revoke_peer(RifloClient* client, const char* peer_id);
int32_t riflo_host_revoke_peer(RifloHost* host, const char* peer_id);
/* Trusted peer pubkey'leri hex satirlari halinde buf'a yazilir (newline ayrimli, null-terminated).
   Donus: yazilan byte sayisi; buffer kucukse gereken boyutun negatifi. */
int32_t riflo_client_trusted_peers(RifloClient* client, char* buf, size_t buf_len);
int32_t riflo_host_trusted_peers(RifloHost* host, char* buf, size_t buf_len);
int32_t riflo_client_connect(
    RifloClient* client,
    const char* host_ip,
    uint16_t host_port,
    const char* peer_id,
    RifloFrameCallback frame_callback,
    void* frame_user_data,
    RifloInputCallback cursor_callback,
    void* cursor_user_data,
    RifloClipboardCallback clipboard_callback,
    void* clipboard_user_data,
    RifloAudioPcmCallback audio_callback,
    void* audio_user_data,
    RifloSession** out_session
);
/* Yalnızca peer ID ile WAN bağlantısı — relay/holepunching. LAN-only modda başarısız olur. */
int32_t riflo_client_connect_remote(
    RifloClient* client,
    const char* peer_id,
    RifloFrameCallback frame_callback,
    void* frame_user_data,
    RifloInputCallback cursor_callback,
    void* cursor_user_data,
    RifloClipboardCallback clipboard_callback,
    void* clipboard_user_data,
    RifloAudioPcmCallback audio_callback,
    void* audio_user_data,
    RifloSession** out_session
);

int32_t riflo_host_pairing_begin(RifloHost* host, uint64_t ttl_secs, char* pin_out);

/// PIN yaşam durumu: 0=disarmed 1=valid 2=expired 3=used-up.
/// PIN single-use ve kısa ömürlü — UI bayat PIN göstermemeli.
int32_t riflo_host_pairing_status(RifloHost* host);
void riflo_host_pairing_end(RifloHost* host);
int32_t riflo_client_pair(RifloClient* client, const char* host_ip, uint16_t host_port, const char* peer_id, const char* pin_digits);

int32_t riflo_host_accept(
    RifloHost* host,
    RifloEncoderCallbacks encoder_callbacks,
    RifloInputCallback input_callback,
    void* input_user_data,
    RifloClipboardCallback clipboard_callback,
    void* clipboard_user_data,
    RifloSession** out_session
);

int32_t riflo_session_send_video(
    RifloSession* session,
    const uint8_t* data,
    uintptr_t len,
    uint64_t pts_ns,
    uint8_t codec,
    bool keyframe
);
int32_t riflo_session_send_key_input(RifloSession* session, uint32_t usage_id, bool down);
int32_t riflo_session_send_mouse_move(RifloSession* session, bool relative, int32_t x, int32_t y);
int32_t riflo_session_send_mouse_button(RifloSession* session, uint8_t button, bool down);
int32_t riflo_session_send_scroll(RifloSession* session, int16_t dx, int16_t dy);
int32_t riflo_session_request_keyframe(RifloSession* session);
int32_t riflo_session_send_clipboard_text(RifloSession* session, const char* text);
typedef void (*RifloChatCallback)(void* user_data, const char* text);
int32_t riflo_session_set_chat_callback(RifloSession* session, RifloChatCallback callback, void* user_data);
int32_t riflo_session_send_chat(RifloSession* session, const char* text);
int32_t riflo_session_send_audio_pcm(RifloSession* session, const int16_t* pcm, uintptr_t samples);

/* Yerel yetenekleri karşı tarafa ilan eder. */
int32_t riflo_session_announce_capabilities(RifloSession* session, uint64_t capabilities, uint16_t max_fps, uint32_t max_width, uint32_t max_height);

/* Karşı taraf yeteneklerini okur; out 4 u32'lık dizi: [capabilities, max_fps, max_width, max_height]. İlan henüz gelmediyse -5. */
int32_t riflo_session_peer_capabilities(RifloSession* session, uint32_t* out);
int32_t riflo_session_send_cursor_position(RifloSession* session, int32_t x, int32_t y);
/* İstemci mikrofonu host hoparlörüne. pcm 20 ms stereo 48 kHz kareleridir. */
int32_t riflo_session_set_remote_audio_callback(RifloSession* session, RifloAudioPcmCallback callback, void* user_data);

/* İmleç görüntüsü: rgba, width*height*4 bayt, en fazla 256x256. Hotspot piksel. */
typedef void (*RifloCursorBitmapCallback)(
    void* user_data,
    uint64_t hash,
    int16_t hotspot_x,
    int16_t hotspot_y,
    uint16_t width,
    uint16_t height,
    const uint8_t* rgba,
    uintptr_t len
);
int32_t riflo_session_send_cursor_bitmap(
    RifloSession* session,
    uint64_t hash,
    int16_t hotspot_x,
    int16_t hotspot_y,
    uint16_t width,
    uint16_t height,
    const uint8_t* rgba,
    uintptr_t len
);
int32_t riflo_session_set_cursor_bitmap_callback(
    RifloSession* session,
    RifloCursorBitmapCallback callback,
    void* user_data
);
int32_t riflo_session_telemetry(RifloSession* session, RifloTelemetry* out_telemetry);
int32_t riflo_session_measure_rtt_us(RifloSession* session, uint32_t* out_rtt_us);
void riflo_session_close(RifloSession* session);

uint32_t riflo_input_macos_keycode_to_usage(uint16_t keycode);
uint32_t riflo_input_windows_scancode_to_usage(uint16_t scancode);

int32_t riflo_wol_send(const char* mac_hex, const char* broadcast_ipv4);
#ifdef __cplusplus
}
#endif

#endif

typedef void (*RifloFileOfferCallback)(void* user_data, uint32_t transfer_id, const char* name, uint64_t size);
typedef void (*RifloFileProgressCallback)(void* user_data, uint64_t done, uint64_t total);
typedef void (*RifloFileDoneCallback)(void* user_data, int32_t status);

int32_t riflo_session_set_file_offer_callback(RifloSession* session, RifloFileOfferCallback callback, void* user_data);

/* alım ilerlemesi: (user_data, transfer_id, alınan bayt, toplam bayt, durum) — durum 0=devam, 1=tamamlandı, -1=hata, -2=iptal */
typedef void (*RifloRecvProgressCallback)(void* user_data, uint32_t transfer_id, uint64_t done, uint64_t total, int32_t status);
int32_t riflo_session_set_file_recv_progress_callback(RifloSession* session, RifloRecvProgressCallback callback, void* user_data);
int32_t riflo_session_file_accept(RifloSession* session, uint32_t transfer_id, const char* dest_path);
int32_t riflo_session_file_reject(RifloSession* session, uint32_t transfer_id);
int32_t riflo_session_send_file(RifloSession* session, const char* path, RifloFileProgressCallback progress, RifloFileDoneCallback done, void* user_data);
/* Klasör listesi. is_dir 2 olan ilk çağrı kanonik yolu taşır, adı path'tir. */
typedef void (*RifloDirEntryCallback)(void* user_data, const char* name, uint8_t is_dir, uint64_t size);
int32_t riflo_session_list_dir(RifloSession* session, const char* path, RifloDirEntryCallback entry, RifloFileDoneCallback done, void* user_data);
int32_t riflo_session_pull_file(RifloSession* session, const char* path, RifloFileDoneCallback done, void* user_data);
int32_t riflo_session_send_file_into(RifloSession* session, const char* path, const char* directory, RifloFileProgressCallback progress, RifloFileDoneCallback done, void* user_data);

uint64_t riflo_monotonic_time_ns(void);
int32_t riflo_session_host_clock_offset_ns(RifloSession *session, int64_t *out_offset_ns);
int32_t riflo_session_set_quality(RifloSession *session, uint8_t quality);

typedef struct {
    uint8_t monitor_id;
    uint32_t width;
    uint32_t height;
    uint32_t refresh_mhz;
    uint16_t scale_x100;
    int32_t position_x;
    int32_t position_y;
    uint8_t primary;
} RifloMonitorInfo;

typedef void (*RifloMonitorSelectCallback)(void *user_data, uint8_t monitor_id);
typedef void (*RifloMonitorListCallback)(void *user_data, const RifloMonitorInfo *monitors, size_t count);

int32_t riflo_session_set_monitor_select_callback(RifloSession *session, RifloMonitorSelectCallback callback, void *user_data);
int32_t riflo_session_set_monitor_list_callback(RifloSession *session, RifloMonitorListCallback callback, void *user_data);
int32_t riflo_session_select_monitor(RifloSession *session, uint8_t monitor_id);
int32_t riflo_host_session_send_monitors(RifloSession *session, const RifloMonitorInfo *monitors, size_t count);