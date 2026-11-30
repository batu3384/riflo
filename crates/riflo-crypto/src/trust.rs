use std::{collections::HashMap, sync::RwLock};

use crate::{CryptoError, DevicePublicKey, Result};

/// `eprintln!` kapalı stderr'da panic eder; teşhis logu write hatasını yutar.
macro_rules! log_line {
    ($($arg:tt)*) => {{
        use std::io::Write as _;
        let _ = ::std::writeln!(::std::io::stderr().lock(), $($arg)*);
    }};
}

#[cfg(not(target_os = "ios"))]
use keyring::Entry;
#[cfg(target_os = "ios")]
use keyring_core::Entry;

const TRUSTED_SERVICE: &str = "com.riflo.trusted-peers";

/// SECURITY.md §6 zorunlu alanları — cihaz adı kullanıcıya gösterilir,
/// paired/last_used unix saniye, revoked kayıtlar bağlanamaz ama listede görünür.
#[derive(Debug, Clone, Default)]
pub struct PeerMetadata {
    pub name: String,
    pub paired_at: u64,
    pub last_used: u64,
    pub revoked: bool,
    pub allow_without_approval: bool,
}

#[derive(Debug, Clone)]
pub struct TrustedPeerRecord {
    pub public_key: DevicePublicKey,
    pub metadata: PeerMetadata,
}

fn now_unix() -> u64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|dur| dur.as_secs())
        .unwrap_or(0)
}

/// Metadata alanlarında TAB/newline kullanılamaz — satır formatını bozar.
fn sanitize_name(name: &str) -> String {
    name.chars()
        .map(|ch| if ch == '\t' || ch == '\n' || ch == '\r' { ' ' } else { ch })
        .collect()
}

/// Kalıcılık backend'i — startup'ta bir kez probe edilir ve loglanır.
/// Keyring intermittent erişilemezken (windows ssh/servis oturumu) her işlemde
/// yeniden denemek nondeterministic okuma kaynağı üretiyordu; probe tek seferlik.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum TrustBackend {
    /// Platform korumalı depo erişilebilir — birincil kaynak.
    Keyring,
    /// Keyring erişilemez ya da explicit `file:` backend — dosya tek kaynak.
    File,
    /// Account yok — kalıcılık kapalı (test/bellek modu).
    Memory,
}

#[derive(Debug, Default)]
pub struct TrustedPeers {
    peers: RwLock<HashMap<DevicePublicKey, PeerMetadata>>,
    account: Option<String>,
    backend: std::sync::OnceLock<TrustBackend>,
}

impl TrustedPeers {
    pub fn new() -> Self {
        Self {
            peers: RwLock::new(HashMap::new()),
            account: None,
            backend: std::sync::OnceLock::new(),
        }
    }

    /// Dosya-tabanli kalici kayit — test harness'i gibi keychain'e erisemeyen
    /// (ad-hoc signed binary) ortamlarda reconnect/pair persistence icin.
    /// Uretim yolu her zaman keyring; bu yalnizca test otomasyonu icindir.
    pub fn persistent_file(path: std::path::PathBuf) -> Self {
        Self {
            peers: RwLock::new(HashMap::new()),
            account: Some(format!("file:{}", path.display())),
            backend: std::sync::OnceLock::new(),
        }
    }

    /// Keychain-backed kalıcı kayıt — SECURITY.md §6: kayıtlar platform korumalı
    /// depoda tutulur. Startup'ta `load` çağrılır; trust/revote otomatik persist eder.
    /// Test ortamlarında RIFLO_IDENTITY_MEMORY=1 persistence'ı devre dışı bırakır.
    pub fn persistent(account: &str) -> Self {
        if std::env::var("RIFLO_IDENTITY_MEMORY").as_deref() == Ok("1") {
            return Self::new();
        }
        Self {
            peers: RwLock::new(HashMap::new()),
            account: Some(account.to_owned()),
            backend: std::sync::OnceLock::new(),
        }
    }

    /// Backend probe — ilk load/persist'te bir kez çalışır, sonuç loglanır ve
    /// process ömrünce sabit kalır. Keyring probe'u `get_secret` ile yapılır:
    /// kayıt yokluğu (NoEntry) erişilebilirlik sayılır, asıl hata erişimsizliktir.
    fn backend(&self) -> TrustBackend {
        *self.backend.get_or_init(|| {
            let backend = if self.file_path().is_some() {
                TrustBackend::File
            } else if self.account.is_none() {
                TrustBackend::Memory
            } else {
                match self.entry() {
                    Some(Ok(entry)) => match entry.get_secret() {
                        Ok(_) | Err(keyring::Error::NoEntry) => TrustBackend::Keyring,
                        Err(_) => TrustBackend::File,
                    },
                    _ => TrustBackend::File,
                }
            };
            log_line!(
                "riflo-crypto: trust backend = {backend:?} (account: {:?})",
                self.account
            );
            backend
        })
    }

    fn entry(&self) -> Option<Result<Entry>> {
        if self.file_path().is_some() {
            return None;
        }
        self.account
            .as_ref()
            .map(|account| Entry::new(TRUSTED_SERVICE, account).map_err(|err| CryptoError::Keyring(err.to_string())))
    }

    /// Keychain'deki kayıtları memory'ye yükler — startup'ta bir kez.
    /// Kayıt bütünlüğü bozuksa (parse hatası) o satır atlanır; spec gereği
    /// bütünlüğü bozulan peer zaten bağlanamaz çünkü listeye girmez.
    /// Okuma kaynağı probe edilmiş backend'e göre deterministik seçilir:
    /// keyring backend'inde NoEntry (kayıt yok) dosya fallback'ine bakar —
    /// eski sürümle file'a yazılmış kayıtların migration'ı korunur.
    pub fn load(&self) -> Result<()> {
        if let Some(path) = self.file_path() {
            let Ok(bytes) = std::fs::read(path) else { return Ok(()) };
            let Ok(text) = String::from_utf8(bytes) else { return Ok(()) };
            let loaded = parse_peers(&text);
            let mut peers = self.peers.write().map_err(|_| CryptoError::StorePoisoned)?;
            *peers = loaded;
            return Ok(());
        }
        let backend = self.backend();
        if backend == TrustBackend::Memory {
            return Ok(());
        }
        // file backend'i deterministik: keyring intermittent erişilebilir olup
        // stale veri döndürse bile bakılmaz — mirror sayesinde dosya her zaman güncel
        let text = if backend == TrustBackend::File {
            self.fallback_file_path()
                .and_then(|path| std::fs::read_to_string(path).ok())
        } else {
            let Some(entry) = self.entry() else { return Ok(()) };
            let entry = entry?;
            let keyring_text = entry
                .get_secret()
                .ok()
                .and_then(|secret| String::from_utf8(secret).ok());
            match keyring_text {
                Some(text) => Some(text),
                None => self
                    .fallback_file_path()
                    .and_then(|path| std::fs::read_to_string(path).ok()),
            }
        };
        let Some(text) = text else { return Ok(()) };
        let loaded = parse_peers(&text);
        let mut peers = self.peers.write().map_err(|_| CryptoError::StorePoisoned)?;
        *peers = loaded;
        Ok(())
    }

    fn persist(&self) -> Result<()> {
        let peers = self.peers.read().map_err(|_| CryptoError::StorePoisoned)?;
        self.persist_records(&peers)
    }

    fn persist_records(&self, peers: &HashMap<DevicePublicKey, PeerMetadata>) -> Result<()> {
        if let Some(path) = self.file_path() {
            // parent dizin yoksa write fail eder — harness ilk trust yazımında patlıyordu
            if let Some(parent) = path.parent() {
                let _ = std::fs::create_dir_all(parent);
            }
            return std::fs::write(path, serialize_peers(peers).as_bytes())
                .map_err(|err| CryptoError::Keyring(err.to_string()));
        }
        let Some(entry) = self.entry() else { return Ok(()) };
        let entry = entry?;
        let data = serialize_peers(peers);
        // mirror her iki backend'e de yazılır — yalnızca keyring fail'inde dosyaya
        // yazmak iki store'u diverge ediyordu (keyring'de A, dosyada B; sonraki
        // startup hangisini okuyacağı nondeterministic). mirror sonrası hangi
        // backend okunursa okunsun içerik aynı.
        let mut file_outcome = None;
        if let Some(path) = self.fallback_file_path() {
            if let Some(parent) = path.parent() {
                let _ = std::fs::create_dir_all(parent);
            }
            file_outcome = Some(std::fs::write(&path, data.as_bytes()));
        }
        match (entry.set_secret(data.as_bytes()), file_outcome) {
            (Ok(()), file_result) => {
                if let Some(Err(err)) = file_result {
                    log_line!(
                        "riflo-crypto: trust mirror dosyası yazılamadı (keyring güncel): {err}"
                    );
                }
                Ok(())
            }
            (Err(keyring_err), Some(Ok(()))) => {
                log_line!(
                    "riflo-crypto: trust keyring yazımı başarısız, dosya mirror güncel: {keyring_err}"
                );
                Ok(())
            }
            (Err(keyring_err), Some(Err(file_err))) => {
                // iki backend de yazamadı — kayıt memory-only kalır, restart'ta kaybolur
                Err(CryptoError::Keyring(format!(
                    "keyring: {keyring_err}; dosya: {file_err}"
                )))
            }
            (Err(keyring_err), None) => Err(CryptoError::Keyring(keyring_err.to_string())),
        }
    }

    /// account alani `file:` prefix'i tasiyorsa dosya backend'i — entry() uretmez.
    fn file_path(&self) -> Option<std::path::PathBuf> {
        self.account
            .as_ref()
            .and_then(|a| a.strip_prefix("file:"))
            .map(std::path::PathBuf::from)
    }

    /// Keyring'in erisilemedigi ortamlarda (windows servis/ssh oturumu, linux
    /// headless) dosya fallback'i — identity.rs'deki identity.key kalibiyla ayni.
    /// Keyring sessizce fail edip trust kayitlari memory-only kalinca her restart'ta
    /// tum cihazlar yeniden eslesme istiyordu (windows pc test ortaminda kanitli).
    #[cfg(any(target_os = "windows", target_os = "linux"))]
    fn fallback_file_path(&self) -> Option<std::path::PathBuf> {
        let account = self.account.as_ref()?;
        if account.starts_with("file:") {
            return None;
        }
        let safe: String = account
            .chars()
            .map(|c| if c.is_alphanumeric() || c == '-' || c == '_' { c } else { '_' })
            .collect();
        let base = std::env::var_os(if cfg!(target_os = "windows") { "APPDATA" } else { "HOME" })
            .map(std::path::PathBuf::from)
            .unwrap_or_else(|| std::path::PathBuf::from("."));
        Some(base.join("Riflo").join(format!("trusted-{safe}.store")))
    }
    #[cfg(not(any(target_os = "windows", target_os = "linux")))]
    fn fallback_file_path(&self) -> Option<std::path::PathBuf> {
        None
    }

    pub fn trust(&self, peer: DevicePublicKey) -> Result<bool> {
        self.trust_with_name(peer, "")
    }

    /// İsimli trust — pairing anında peer cihaz adı biliniyorsa.
    pub fn trust_with_name(&self, peer: DevicePublicKey, name: &str) -> Result<bool> {
        let inserted = {
            let mut peers = self.peers.write().map_err(|_| CryptoError::StorePoisoned)?;
            if peers.contains_key(&peer) {
                false
            } else {
                let now = now_unix();
                peers.insert(
                    peer,
                    PeerMetadata {
                        name: sanitize_name(name),
                        paired_at: now,
                        last_used: now,
                        revoked: false,
                        allow_without_approval: false,
                    },
                );
                true
            }
        };
        if inserted {
            self.persist()?;
        }
        Ok(inserted)
    }

    /// Mevcut kaydın cihaz adını günceller — pairing anında trust isimsiz oluşabilir,
    /// isim wire'dan sonra gelir. Kayıt yoksa no-op false döner.
    pub fn set_name(&self, peer: &DevicePublicKey, name: &str) -> Result<bool> {
        let updated = {
            let mut peers = self.peers.write().map_err(|_| CryptoError::StorePoisoned)?;
            if let Some(meta) = peers.get_mut(peer) {
                meta.name = sanitize_name(name);
                true
            } else {
                false
            }
        };
        if updated {
            self.persist()?;
        }
        Ok(updated)
    }

    /// Son kullanım zamanını günceller — oturum kurulumunda çağrılır (spec: son kullanım).
    /// Persist yazımı batchelenmez; oturum sıklığı düşük olduğundan kabul edilebilir.
    pub fn touch(&self, peer: &DevicePublicKey) -> Result<()> {
        {
            let mut peers = self.peers.write().map_err(|_| CryptoError::StorePoisoned)?;
            let Some(meta) = peers.get_mut(peer) else { return Ok(()) };
            meta.last_used = now_unix();
        }
        self.persist()
    }

    /// Revoked flag'i ayrı tutulur — spec: iptal edilmiş/inaktif durumu kayda yazılır.
    /// `revoke` kaydı tamamen siler; bu API inaktif işaretleme içindir.
    pub fn mark_revoked(&self, peer: &DevicePublicKey) -> Result<bool> {
        let marked = {
            let mut peers = self.peers.write().map_err(|_| CryptoError::StorePoisoned)?;
            if let Some(meta) = peers.get_mut(peer) {
                meta.revoked = true;
                meta.allow_without_approval = false;
                true
            } else {
                false
            }
        };
        if marked {
            self.persist()?;
        }
        Ok(marked)
    }

    /// Kayıtları metadata ile döner — yönetim arayüzü listelemesi için.
    pub fn records(&self) -> Result<Vec<TrustedPeerRecord>> {
        let peers = self.peers.read().map_err(|_| CryptoError::StorePoisoned)?;
        Ok(peers
            .iter()
            .map(|(key, metadata)| TrustedPeerRecord {
                public_key: *key,
                metadata: metadata.clone(),
            })
            .collect())
    }

    pub fn revoke(&self, peer: &DevicePublicKey) -> Result<bool> {
        let removed = {
            let mut peers = self.peers.write().map_err(|_| CryptoError::StorePoisoned)?;
            peers.remove(peer).is_some()
        };
        if removed {
            self.persist()?;
        }
        Ok(removed)
    }

    pub fn contains(&self, peer: &DevicePublicKey) -> bool {
        self.peers
            .read()
            .map(|peers| peers.get(peer).is_some_and(|meta| !meta.revoked))
            .unwrap_or(false)
    }

    pub fn allows_without_approval(&self, peer: &DevicePublicKey) -> bool {
        self.peers.read().is_ok_and(|peers| {
            peers.get(peer).is_some_and(|meta| !meta.revoked && meta.allow_without_approval)
        })
    }

    pub fn set_allow_without_approval(&self, peer: &DevicePublicKey, enabled: bool) -> Result<bool> {
        let mut peers = self.peers.write().map_err(|_| CryptoError::StorePoisoned)?;
        let Some(meta) = peers.get_mut(peer).filter(|meta| !meta.revoked) else {
            return Ok(false);
        };
        let prior = meta.allow_without_approval;
        meta.allow_without_approval = enabled;
        if let Err(error) = self.persist_records(&peers) {
            if enabled {
                peers.get_mut(peer).expect("peer is locked").allow_without_approval = prior;
            }
            return Err(error);
        }
        Ok(true)
    }

    /// Aktif (revoke edilmemiş) peer anahtarları — trust policy kontrolü için.
    pub fn snapshot(&self) -> Result<Vec<DevicePublicKey>> {
        let peers = self.peers.read().map_err(|_| CryptoError::StorePoisoned)?;
        Ok(peers
            .iter()
            .filter(|(_, meta)| !meta.revoked)
            .map(|(key, _)| *key)
            .collect())
    }
}

/// Persist formatı serialize — satır başına hex<TAB>name<TAB>paired<TAB>last_used<TAB>flags.
fn serialize_peers(peers: &HashMap<DevicePublicKey, PeerMetadata>) -> String {
    let mut lines: Vec<String> = peers
        .iter()
        .map(|(key, meta)| {
            let flags = if meta.revoked { "revoked" } else { "" };
            format!(
                "{}\t{}\t{}\t{}\t{}\t{}",
                hex_encode(key.as_bytes()),
                sanitize_name(&meta.name),
                meta.paired_at,
                meta.last_used,
                flags,
                if meta.allow_without_approval && !meta.revoked { "unattended" } else { "" }
            )
        })
        .collect();
    lines.sort();
    lines.join("\n")
}

/// Persist parse — bütünlüğü bozuk satırlar atlanır (spec: bozulan peer bağlanamaz).
/// Geriye uyumlu: eski hex-only satırlar metadata'sız yüklenir.
fn parse_peers(text: &str) -> HashMap<DevicePublicKey, PeerMetadata> {
    let mut loaded = HashMap::new();
    for line in text.lines() {
        let line = line.trim_end_matches('\n');
        if line.is_empty() {
            continue;
        }
        let mut fields = line.split('\t');
        let Some(hex_part) = fields.next() else { continue };
        if hex_part.len() != 64 {
            continue;
        }
        let Ok(bytes) = hex_decode(hex_part) else { continue };
        let mut raw = [0_u8; 32];
        raw.copy_from_slice(&bytes);
        let Ok(key) = DevicePublicKey::from_bytes(&raw) else { continue };
        let metadata = PeerMetadata {
            name: fields.next().unwrap_or("").to_owned(),
            paired_at: fields.next().and_then(|v| v.parse().ok()).unwrap_or(0),
            last_used: fields.next().and_then(|v| v.parse().ok()).unwrap_or(0),
            revoked: fields.next().is_some_and(|v| v == "revoked"),
            allow_without_approval: fields.next() == Some("unattended"),
        };
        loaded.insert(key, metadata);
    }
    loaded
}

fn hex_encode(bytes: &[u8]) -> String {
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}

fn hex_decode(text: &str) -> std::result::Result<Vec<u8>, ()> {
    if text.len() % 2 != 0 {
        return Err(());
    }
    (0..text.len())
        .step_by(2)
        .map(|i| u8::from_str_radix(&text[i..i + 2], 16).map_err(|_| ()))
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::DeviceIdentity;

    #[test]
    fn persist_roundtrip_preserves_metadata() {
        // keychain'e yazılan formatın geri okunması — restart sonrası trust kalıcılığının özü
        let mut peers = HashMap::new();
        let id1 = DeviceIdentity::generate().expect("id1");
        let id2 = DeviceIdentity::generate().expect("id2");
        peers.insert(
            id1.public_key(),
            PeerMetadata {
                name: "Batu iPad".to_owned(),
                paired_at: 1_700_000_000,
                last_used: 1_700_100_000,
                revoked: false,
                allow_without_approval: true,
            },
        );
        peers.insert(
            id2.public_key(),
            PeerMetadata {
                name: "eski cihaz".to_owned(),
                paired_at: 1_600_000_000,
                last_used: 1_600_000_000,
                revoked: true,
                allow_without_approval: false,
            },
        );
        let text = serialize_peers(&peers);
        let parsed = parse_peers(&text);
        assert_eq!(parsed.len(), 2);
        let rec1 = parsed.get(&id1.public_key()).expect("id1");
        assert_eq!(rec1.name, "Batu iPad");
        assert_eq!(rec1.paired_at, 1_700_000_000);
        assert_eq!(rec1.last_used, 1_700_100_000);
        assert!(!rec1.revoked);
        assert!(rec1.allow_without_approval);
        let rec2 = parsed.get(&id2.public_key()).expect("id2");
        assert!(rec2.revoked, "revoked flag roundtrip korunmalı");
    }

    #[test]
    fn persist_parse_tolerates_corruption_and_legacy() {
        let id1 = DeviceIdentity::generate().expect("id1");
        let hex1 = hex_encode(id1.public_key().as_bytes());
        // legacy hex-only satır + bozuk satırlar karışık — spec: bütünlüğü bozulan atlanır
        let text = format!(
            "{hex1}\nnot-valid-hex-line\n{kisa}\t\t\n\n{bozuk}",
            kisa = "abcd",
            bozuk = "zz".repeat(32)
        );
        let parsed = parse_peers(&text);
        assert_eq!(parsed.len(), 1, "yalnızca geçerli legacy satır yüklenmeli");
        let meta = parsed.get(&id1.public_key()).expect("legacy");
        assert_eq!(meta.name, "", "legacy kayıt metadata'sız");
        assert!(!meta.revoked);
    }

    #[test]
    fn metadata_lifecycle() {
        // SECURITY.md §6: cihaz adı, pairing zamanı, son kullanım, iptal durumu
        let peers = TrustedPeers::new();
        let identity = DeviceIdentity::generate().expect("identity");
        let key = identity.public_key();

        peers.trust_with_name(key, "Batu iPad\t injection").expect("trust");
        let records = peers.records().expect("records");
        assert_eq!(records.len(), 1);
        let meta = &records[0].metadata;
        // sanitize: tab injection temizlenmiş olmalı
        assert_eq!(meta.name, "Batu iPad  injection");
        assert!(meta.paired_at > 0, "pairing zamanı yazılmalı");
        assert!(!meta.revoked);

        // touch: son kullanım güncellenir
        let before = meta.last_used;
        std::thread::sleep(std::time::Duration::from_millis(1100));
        peers.touch(&key).expect("touch");
        let after = peers.records().expect("records2")[0].metadata.last_used;
        assert!(after >= before, "last_used monotonic güncellenmeli");

        // mark_revoked: kayıt kalır ama contains false döner (spec: iptal durumu)
        assert!(peers.mark_revoked(&key).expect("mark"));
        assert!(!peers.contains(&key), "revoked peer bağlanamaz");
        assert!(peers.snapshot().expect("snap").is_empty(), "snapshot revoked'u filtreler");
        assert_eq!(peers.records().expect("records3").len(), 1, "kayıt listede kalır");
    }

    #[test]
    fn trust_revoke_and_fail_closed_lookup() {
        let peers = TrustedPeers::new();
        let identity = DeviceIdentity::generate().expect("generate identity");
        let key = identity.public_key();
        assert!(!peers.contains(&key));
        assert!(peers.trust(key).expect("trust peer"));
        assert!(peers.contains(&key));
        assert!(peers.revoke(&key).expect("revoke peer"));
        assert!(!peers.contains(&key));
    }

    #[test]
    fn file_backend_persists_across_instances_deterministically() {
        // trust persistence determinism: explicit file backend her zaman aynı
        // kaynaktan okur/yazar — restart simülasyonu (yeni instance, aynı path)
        let dir = std::env::temp_dir().join(format!("riflo-trust-test-{}", std::process::id()));
        let path = dir.join("trusted.store");
        let _ = std::fs::remove_file(&path);
        let identity = DeviceIdentity::generate().expect("identity");
        let key = identity.public_key();

        let first = TrustedPeers::persistent_file(path.clone());
        first.load().expect("load empty");
        first.trust_with_name(key, "determinism-test").expect("trust");
        assert!(!first.allows_without_approval(&key));
        assert!(first.set_allow_without_approval(&key, true).expect("grant"));
        drop(first);

        let second = TrustedPeers::persistent_file(path.clone());
        second.load().expect("load persisted");
        assert!(
            second.contains(&key),
            "file backend kaydı restart sonrası okunabilmeli"
        );
        let rec = second.records().expect("records");
        assert_eq!(rec[0].metadata.name, "determinism-test");
        assert!(second.allows_without_approval(&key));

        // revoke da persist edilmeli — üçüncü instance kaydı görmemeli
        second.revoke(&key).expect("revoke");
        drop(second);
        let third = TrustedPeers::persistent_file(path.clone());
        third.load().expect("load after revoke");
        assert!(!third.contains(&key), "revoke file backend'de kalıcı olmalı");
        third.trust(key).expect("re-pair");
        assert!(!third.allows_without_approval(&key));
        let _ = std::fs::remove_file(&path);
        let _ = std::fs::remove_dir(&dir);
    }
}
