//! Kalıcı host/UI ayarları ve legacy winapp kimlik/trust migration'ı.
//!
//! Tek fiziksel store: `app_data_dir()/ui-settings.json`. Dil tercihi Dart
//! tarafında aynı dosyayı merge eder; host boolean'ları burada yazılır.

#[cfg(any(target_os = "windows", test))]
use std::collections::BTreeMap;
use std::path::{Path, PathBuf};

use serde_json::{Map, Value};

#[derive(Debug, Clone, Copy)]
pub(crate) struct HostSettings {
    pub(crate) sharing_enabled: bool,
    pub(crate) clipboard_sync: bool,
    pub(crate) lan_only: bool,
    pub(crate) require_approval: bool,
    pub(crate) privacy_shield: bool,
    pub(crate) keep_awake: bool,
    pub(crate) start_at_boot: bool,
}

impl Default for HostSettings {
    fn default() -> Self {
        Self {
            sharing_enabled: false,
            clipboard_sync: true,
            lan_only: false,
            require_approval: false,
            privacy_shield: false,
            keep_awake: true,
            start_at_boot: false,
        }
    }
}

pub(crate) struct HostSettingsStore {
    path: PathBuf,
}

impl HostSettingsStore {
    pub(crate) const fn new(path: PathBuf) -> Self {
        Self { path }
    }

    pub(crate) fn load(&self) -> HostSettings {
        let object = read_object(&self.path);
        let get =
            |key: &str, default: bool| object.get(key).and_then(Value::as_bool).unwrap_or(default);
        let defaults = HostSettings::default();
        HostSettings {
            sharing_enabled: get("sharing_enabled", defaults.sharing_enabled),
            clipboard_sync: get("clipboard_sync", defaults.clipboard_sync),
            lan_only: get("lan_only", defaults.lan_only),
            require_approval: get("require_approval", defaults.require_approval),
            privacy_shield: get("privacy_shield", defaults.privacy_shield),
            keep_awake: get("keep_awake", defaults.keep_awake),
            start_at_boot: get("start_at_boot", defaults.start_at_boot),
        }
    }

    pub(crate) fn set_bool(&self, key: &str, enabled: bool) -> anyhow::Result<()> {
        let mut object = read_object(&self.path);
        object.insert(key.to_string(), Value::Bool(enabled));
        write_object(&self.path, &object)
    }
}

fn read_object(path: &Path) -> Map<String, Value> {
    let Ok(text) = std::fs::read_to_string(path) else {
        return Map::new();
    };
    serde_json::from_str::<Value>(&text)
        .ok()
        .and_then(|value| value.as_object().cloned())
        .unwrap_or_default()
}

fn write_object(path: &Path, object: &Map<String, Value>) -> anyhow::Result<()> {
    let bytes = serde_json::to_vec_pretty(&Value::Object(object.clone()))?;
    write_file_atomic(path, &bytes)
}

#[cfg(target_os = "windows")]
fn replace_file_atomic(temp: &Path, target: &Path) -> std::io::Result<()> {
    use windows::Win32::Storage::FileSystem::{
        MoveFileExW, MOVEFILE_REPLACE_EXISTING, MOVEFILE_WRITE_THROUGH,
    };
    fn wide(path: &Path) -> Vec<u16> {
        path.as_os_str()
            .to_string_lossy()
            .encode_utf16()
            .chain(std::iter::once(0))
            .collect()
    }
    let temp_wide = wide(temp);
    let target_wide = wide(target);
    let result = unsafe {
        MoveFileExW(
            windows::core::PCWSTR(temp_wide.as_ptr()),
            windows::core::PCWSTR(target_wide.as_ptr()),
            MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH,
        )
    };
    result.map_err(|err| std::io::Error::other(err.to_string()))
}

#[cfg(not(target_os = "windows"))]
fn replace_file_atomic(temp: &Path, target: &Path) -> std::io::Result<()> {
    std::fs::rename(temp, target)
}

/// Kimlik/trust migration'da crash yarım dosya bırakmasın diye temp+replace.
/// Özellikle identity kritik: yarım `identity.key` var sayılır ama parse edilemez;
/// bu hem migration retry'ını hem normal init'i bozardı.
fn write_file_atomic(path: &Path, bytes: &[u8]) -> anyhow::Result<()> {
    use std::io::Write;
    if let Some(parent) = path.parent() {
        std::fs::create_dir_all(parent)?;
    }
    let filename = path
        .file_name()
        .and_then(|name| name.to_str())
        .unwrap_or("riflo-store");
    let unique = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|duration| duration.as_nanos())
        .unwrap_or(0);
    let temp = path.with_file_name(format!(".{filename}.{}.{}.tmp", std::process::id(), unique));
    let write_result = (|| -> anyhow::Result<()> {
        let mut file = std::fs::File::create(&temp)?;
        file.write_all(bytes)?;
        file.sync_all()?;
        drop(file);
        replace_file_atomic(&temp, path)?;
        Ok(())
    })();
    if write_result.is_err() {
        let _ = std::fs::remove_file(&temp);
    }
    write_result
}

// ---------------------------------------------------------------------------
// Legacy winapp migration
// ---------------------------------------------------------------------------

#[cfg(any(target_os = "windows", test))]
pub(crate) const LEGACY_CLIENT_TRUST_ACCOUNT: &str = "riflo-default-trusted";
#[cfg(any(target_os = "windows", test))]
pub(crate) const LEGACY_HOST_TRUST_ACCOUNT: &str = "riflo-default-trusted-host";
#[cfg(any(target_os = "windows", test))]
const LEGACY_TRUST_SERVICE: &str = "com.riflo.trusted-peers";
#[cfg(any(target_os = "windows", test))]
const LEGACY_IDENTITY_SERVICE: &str = "ai.riflo";
#[cfg(any(target_os = "windows", test))]
const LEGACY_IDENTITY_ACCOUNT: &str = "device-identity";

#[cfg(any(target_os = "windows", test))]
#[derive(Debug, Default, PartialEq, Eq)]
pub(crate) struct MigrationOutcome {
    pub(crate) identity_copied: bool,
    pub(crate) trust_records: usize,
}

/// `%APPDATA%/Riflo` çözümü. Testler `RIFLO_LEGACY_DATA_DIR` ile temp dir verir;
/// override yoksa legacy winapp'in kullandığı tek path kullanılır.
#[cfg(any(target_os = "windows", test))]
#[allow(dead_code)] // macOS test buildinde yalnizca windows init yolu kullanir
pub(crate) fn legacy_data_dir() -> PathBuf {
    if let Some(custom) = std::env::var_os("RIFLO_LEGACY_DATA_DIR") {
        return PathBuf::from(custom);
    }
    std::env::var_os("APPDATA")
        .map(PathBuf::from)
        .unwrap_or_else(|| PathBuf::from("."))
        .join("Riflo")
}

/// trust.rs `fallback_file_path` ile aynı sanitize/path kuralı.
#[cfg(any(target_os = "windows", test))]
fn legacy_trust_fallback_path(base: &Path, account: &str) -> PathBuf {
    let safe: String = account
        .chars()
        .map(|c| {
            if c.is_alphanumeric() || c == '-' || c == '_' {
                c
            } else {
                '_'
            }
        })
        .collect();
    base.join(format!("trusted-{safe}.store"))
}

#[cfg(target_os = "windows")]
fn keyring_secret(service: &str, account: &str) -> Option<Vec<u8>> {
    keyring::Entry::new(service, account)
        .ok()?
        .get_secret()
        .ok()
}

#[cfg(all(not(target_os = "windows"), test))]
fn keyring_secret(_service: &str, _account: &str) -> Option<Vec<u8>> {
    None
}

#[cfg(any(target_os = "windows", test))]
fn valid_identity_secret(bytes: &[u8]) -> bool {
    bytes.len() == riflo_crypto::DEVICE_SECRET_KEY_LEN
}

#[cfg(any(target_os = "windows", test))]
fn read_legacy_identity(legacy_dir: &Path) -> Option<Vec<u8>> {
    // winapp identity.rs çözümü: keyring kaydı varsa o kullanılır; yoksa/okunamıyorsa
    // dosya fallback'i kullanılır. Burada load_or_create ÇAĞRILMAZ — migration asla
    // legacy keyring'de yeni kimlik üretmez.
    if let Some(secret) = keyring_secret(LEGACY_IDENTITY_SERVICE, LEGACY_IDENTITY_ACCOUNT)
        .filter(|secret| valid_identity_secret(secret))
    {
        return Some(secret);
    }
    std::fs::read(legacy_dir.join("identity.key"))
        .ok()
        .filter(|secret| valid_identity_secret(secret))
}

#[cfg(any(target_os = "windows", test))]
fn read_legacy_trust(legacy_dir: &Path, account: &str) -> Option<String> {
    // trust.rs çözümü: keyring secret varsa o; yoksa veya UTF-8 değilse dosya fallback.
    if let Some(text) = keyring_secret(LEGACY_TRUST_SERVICE, account)
        .and_then(|bytes| String::from_utf8(bytes).ok())
    {
        return Some(text);
    }
    std::fs::read_to_string(legacy_trust_fallback_path(legacy_dir, account)).ok()
}

#[cfg(any(target_os = "windows", test))]
fn valid_trust_key(hex: &str) -> bool {
    hex.len() == 64 && hex.bytes().all(|byte| byte.is_ascii_hexdigit())
}

#[cfg(any(target_os = "windows", test))]
#[derive(Clone, Default)]
struct TrustFields {
    name: String,
    paired_at: u64,
    last_used: u64,
    revoked: bool,
}

#[cfg(any(target_os = "windows", test))]
fn parse_trust_line(line: &str) -> Option<(String, TrustFields)> {
    let mut fields = line.split('\t');
    let key = fields.next()?.trim();
    if !valid_trust_key(key) {
        return None;
    }
    Some((
        key.to_ascii_lowercase(),
        TrustFields {
            name: fields.next().unwrap_or("").to_string(),
            paired_at: fields.next().and_then(|v| v.parse().ok()).unwrap_or(0),
            last_used: fields.next().and_then(|v| v.parse().ok()).unwrap_or(0),
            revoked: fields.next().is_some_and(|v| v == "revoked"),
        },
    ))
}

#[cfg(any(target_os = "windows", test))]
fn merge_fields(current: TrustFields, incoming: TrustFields) -> TrustFields {
    TrustFields {
        // İki rol kaydı aynı peer için farklı isim taşıyabilir; kullanıcıya görünen
        // non-empty isim korunur, eşitlikte önceki kaynak (flutter, sonra host,
        // sonra client) kazanır.
        name: if current.name.is_empty() {
            incoming.name
        } else {
            current.name
        },
        paired_at: match (current.paired_at, incoming.paired_at) {
            (0, incoming) => incoming,
            (current, 0) => current,
            (current, incoming) => current.min(incoming),
        },
        last_used: current.last_used.max(incoming.last_used),
        // Flutter tek rol deposu kullanır: peer iki legacy rolden birinde hâlâ aktifse
        // aktif kalmalı; revoked ancak iki rolde de revoked ise taşınır.
        revoked: current.revoked && incoming.revoked,
    }
}

/// Mevcut flutter store + legacy client/host store satırlarını deterministic
/// birleştirir. Bozuk satırlar trust.rs parse davranışıyla aynı şekilde atlanır.
#[cfg(any(target_os = "windows", test))]
fn merge_trust_texts(texts: &[String]) -> String {
    let mut merged: BTreeMap<String, TrustFields> = BTreeMap::new();
    for text in texts {
        for line in text.lines() {
            let Some((key, incoming)) = parse_trust_line(line) else {
                continue;
            };
            let merged_fields = match merged.remove(&key) {
                Some(current) => merge_fields(current, incoming),
                None => incoming,
            };
            merged.insert(key, merged_fields);
        }
    }
    if merged.is_empty() {
        return String::new();
    }
    let mut output = String::new();
    for (key, fields) in merged {
        let flags = if fields.revoked { "revoked" } else { "" };
        output.push_str(&format!(
            "{key}\t{}\t{}\t{}\t{flags}\n",
            fields.name.replace(['\t', '\n', '\r'], " "),
            fields.paired_at,
            fields.last_used,
        ));
    }
    output
}

#[cfg(any(target_os = "windows", test))]
fn write_bytes(path: &Path, bytes: &[u8]) -> anyhow::Result<()> {
    write_file_atomic(path, bytes)
}

/// Legacy winapp kimliği ve iki rol trust store'unu Flutter konumlarına taşır.
/// Explicit harness override'ları (`RIFLO_*_FILE`) varken çağrılmamalıdır; gate
/// üst katmandadır. İdempotenttir: hedef identity varsa hiçbir şey yapmaz.
#[cfg(any(target_os = "windows", test))]
pub(crate) fn migrate_legacy_state(
    legacy_dir: &Path,
    flutter_identity: &Path,
    flutter_trust: &Path,
) -> anyhow::Result<MigrationOutcome> {
    if flutter_identity.exists() {
        return Ok(MigrationOutcome::default());
    }
    let Some(identity) = read_legacy_identity(legacy_dir) else {
        return Ok(MigrationOutcome::default());
    };

    // Önce trust hazırlanıp yazılır: identity yazımı başarısız olursa sonraki
    // başlatmada migration tekrar denenebilir (identity hâlâ yok). İşlem idempotent.
    let sources = [
        std::fs::read_to_string(flutter_trust).unwrap_or_default(),
        read_legacy_trust(legacy_dir, LEGACY_HOST_TRUST_ACCOUNT).unwrap_or_default(),
        read_legacy_trust(legacy_dir, LEGACY_CLIENT_TRUST_ACCOUNT).unwrap_or_default(),
    ];
    let merged = merge_trust_texts(&sources);
    let trust_records = merged.lines().count();
    if !merged.is_empty() {
        write_bytes(flutter_trust, merged.as_bytes())?;
    }
    write_bytes(flutter_identity, &identity)?;
    Ok(MigrationOutcome {
        identity_copied: true,
        trust_records,
    })
}

#[cfg(any(target_os = "windows", test))]
#[allow(dead_code)] // macOS test buildinde yalnizca windows init yolu kullanir
pub(crate) fn migration_is_supported_for_current_paths() -> bool {
    std::env::var_os("RIFLO_FLUTTER_IDENTITY_FILE").is_none()
        && std::env::var_os("RIFLO_IDENTITY_FILE").is_none()
        && std::env::var_os("RIFLO_FLUTTER_TRUST_FILE").is_none()
        && std::env::var_os("RIFLO_TRUST_FILE").is_none()
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::{SystemTime, UNIX_EPOCH};

    fn temp_dir(name: &str) -> PathBuf {
        let unique = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let dir = std::env::temp_dir().join(format!("riflo-settings-test-{name}-{unique}"));
        std::fs::create_dir_all(&dir).unwrap();
        dir
    }

    #[test]
    fn settings_roundtrip_preserves_unknown_language_key() {
        let dir = temp_dir("settings");
        let path = dir.join("ui-settings.json");
        std::fs::write(&path, r#"{"language":"tr","other":3}"#).unwrap();
        let store = HostSettingsStore::new(path.clone());
        assert!(store.load().clipboard_sync);
        store.set_bool("lan_only", true).unwrap();
        let value: Value = serde_json::from_str(&std::fs::read_to_string(path).unwrap()).unwrap();
        assert_eq!(value["language"], "tr");
        assert_eq!(value["other"], 3);
        assert_eq!(value["lan_only"], true);
    }

    #[test]
    fn migration_copies_identity_and_merges_both_legacy_trust_roles() {
        let dir = temp_dir("migration");
        let legacy = dir.join("legacy");
        let flutter = dir.join("flutter");
        std::fs::create_dir_all(&legacy).unwrap();
        let identity = [7_u8; 32];
        std::fs::write(legacy.join("identity.key"), identity).unwrap();
        let host_key = "aa".repeat(32);
        let client_key = "bb".repeat(32);
        std::fs::write(
            legacy_trust_fallback_path(&legacy, LEGACY_HOST_TRUST_ACCOUNT),
            format!("{host_key}\tHost Peer\t10\t20\t\n"),
        )
        .unwrap();
        std::fs::write(
            legacy_trust_fallback_path(&legacy, LEGACY_CLIENT_TRUST_ACCOUNT),
            format!("{client_key}\tClient Peer\t11\t21\t\nbozuk\n"),
        )
        .unwrap();

        let outcome = migrate_legacy_state(
            &legacy,
            &flutter.join("identity.key"),
            &flutter.join("trusted.store"),
        )
        .unwrap();
        assert!(outcome.identity_copied);
        assert_eq!(outcome.trust_records, 2);
        assert_eq!(
            std::fs::read(flutter.join("identity.key")).unwrap(),
            identity
        );
        let trust = std::fs::read_to_string(flutter.join("trusted.store")).unwrap();
        assert!(trust.contains(&format!("{host_key}\tHost Peer\t10\t20")));
        assert!(trust.contains(&format!("{client_key}\tClient Peer\t11\t21")));
        assert!(!trust.contains("bozuk"));

        // Idempotent gate: flutter identity varken legacy değişiklikleri ezmez.
        std::fs::write(legacy.join("identity.key"), [9_u8; 32]).unwrap();
        let second = migrate_legacy_state(
            &legacy,
            &flutter.join("identity.key"),
            &flutter.join("trusted.store"),
        )
        .unwrap();
        assert_eq!(second, MigrationOutcome::default());
        assert_eq!(
            std::fs::read(flutter.join("identity.key")).unwrap(),
            identity
        );
    }

    #[test]
    fn duplicate_trust_records_merge_to_active_union() {
        let key = "cc".repeat(32);
        let first = format!("{key}\t\t10\t20\trevoked\n");
        let second = format!("{key}\tName\t5\t30\t\n");
        let merged = merge_trust_texts(&[first, second]);
        assert!(merged.contains(&format!("{key}\tName\t5\t30\t\n")));
    }
}
