use bytes::BytesMut;
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::Duration;

use riflo_protocol::StreamKind;
use riflo_protocol::file_transfer::{
    FileTransferMessage, decode_file_message, encode_file_message,
};
use sha2::Digest;
use tokio::io::{AsyncReadExt, AsyncWriteExt};

use crate::{NetError, Result, RifloConnection};

pub const FILE_STREAM_CHUNK_SIZE: usize = 128 * 1024;
pub const DEFAULT_RATE_LIMIT_BYTES_PER_SEC: u64 = 8 * 1024 * 1024;
// receiver decision window 120s + ağ payı — daha kısa olsa kullanıcı karar
// vermeden transfer ölür (30sn idi: 30-120s arası kabul edilen teklifler sessizce düşüyordu)
pub const TRANSFER_RESPONSE_TIMEOUT: Duration = Duration::from_secs(130);

#[derive(Debug, Clone)]
pub struct IncomingOffer {
    pub transfer_id: u32,
    pub name: String,
    pub size: u64,
    reply:
        std::sync::Arc<tokio::sync::Mutex<Option<tokio::sync::oneshot::Sender<Option<PathBuf>>>>>,
}

/// Uzaktan gelen dosya adını güvenli leaf'e indirger — path traversal koruması.
/// macOS `FileNames.sanitized` ile birebir parity: her iki separator'a göre son
/// segment, control char + `:` filtre, baştaki noktalar kaldırılır, max 200 char.
/// Boş kalırsa "riflo-dosya". `..` içeren isimler son segmente indirgendiği için
/// traversal imkânsız — `dir.join(sanitize_file_name(name))` her zaman leaf kalır.
pub fn sanitize_file_name(raw: &str) -> String {
    let normalized = raw.replace('\\', "/");
    let last = normalized.rsplit('/').next().unwrap_or("");
    let mut name: String = last
        .chars()
        .filter(|c| !c.is_control() && *c != ':')
        .collect();
    while name.starts_with('.') {
        name.remove(0);
    }
    name = name.trim().to_string();
    if name.chars().count() > 200 {
        name = name.chars().rev().take(200).collect::<Vec<_>>().into_iter().rev().collect();
    }
    if name.is_empty() { "riflo-dosya".to_string() } else { name }
}

impl IncomingOffer {
    pub async fn accept(self, dest_path: PathBuf) -> bool {
        let mut guard = self.reply.lock().await;
        if let Some(reply) = guard.take() {
            return reply.send(Some(dest_path)).is_ok();
        }
        false
    }

    pub async fn reject(self) -> bool {
        let mut guard = self.reply.lock().await;
        if let Some(reply) = guard.take() {
            return reply.send(None).is_ok();
        }
        false
    }
}

pub type OfferCallback = Arc<dyn Fn(IncomingOffer) + Send + Sync>;
pub type ProgressCallback = Arc<dyn Fn(u64, u64) + Send + Sync>;

async fn write_message(
    send: &mut iroh::endpoint::SendStream,
    message: &FileTransferMessage,
) -> Result<()> {
    crate::write_frame(
        send,
        message.message_type(),
        0,
        &frame_message_payload(message)?,
    )
    .await
}

fn frame_message_payload(message: &FileTransferMessage) -> Result<Vec<u8>> {
    let mut payload = BytesMut::new();
    encode_file_message(message, &mut payload)?;
    Ok(payload.to_vec())
}

async fn read_message(recv: &mut iroh::endpoint::RecvStream) -> Result<FileTransferMessage> {
    let mut scratch = Vec::new();
    let header = crate::read_frame_into(recv, &mut scratch).await?;
    Ok(decode_file_message(
        header.message_type,
        &scratch[..header.payload_len],
    )?)
}

pub struct TransferOutcome {
    pub bytes_sent: u64,
    pub sha256: [u8; 32],
}

/// Dosyayı karşı tarafa gönderir: offer → accept bekle → pacing'li chunk'lar → done+sha256.
/// Hız sınırı token-bucket benzeri uyku ile uygulanır; input akışını boğmamak için
/// stream düşük öncelikli sayılır (spec: byte/sec kotası).
pub async fn send_file(
    connection: &RifloConnection,
    path: &Path,
    transfer_id: u32,
    rate_limit_bytes_per_sec: u64,
    progress: Option<ProgressCallback>,
) -> Result<TransferOutcome> {
    send_file_inner(connection, path, None, transfer_id, rate_limit_bytes_per_sec, progress).await
}

/// Dosyayı karşı tarafın seçtiği klasöre yazar. Alıcı onay sormaz.
pub async fn send_file_into(
    connection: &RifloConnection,
    path: &Path,
    directory: &str,
    transfer_id: u32,
    rate_limit_bytes_per_sec: u64,
    progress: Option<ProgressCallback>,
) -> Result<TransferOutcome> {
    send_file_inner(
        connection,
        path,
        Some(directory),
        transfer_id,
        rate_limit_bytes_per_sec,
        progress,
    )
    .await
}

async fn send_file_inner(
    connection: &RifloConnection,
    path: &Path,
    directory: Option<&str>,
    transfer_id: u32,
    rate_limit_bytes_per_sec: u64,
    progress: Option<ProgressCallback>,
) -> Result<TransferOutcome> {
    let metadata = tokio::fs::metadata(path)
        .await
        .map_err(|err| NetError::InvalidConfig(format!("file metadata: {err}")))?;
    let size = metadata.len();
    let name = path
        .file_name()
        .and_then(|n| n.to_str())
        .ok_or_else(|| NetError::InvalidConfig("invalid file name".to_string()))?
        .to_string();

    let (mut send, mut recv) = connection.open_bi_stream(StreamKind::FileTransfer).await?;
    let opening = if let Some(directory) = directory {
        FileTransferMessage::Place {
            transfer_id,
            directory: directory.to_string(),
            name,
            size,
        }
    } else {
        FileTransferMessage::Offer {
            transfer_id,
            name,
            size,
        }
    };
    write_message(&mut send, &opening).await?;

    let response = tokio::time::timeout(TRANSFER_RESPONSE_TIMEOUT, read_message(&mut recv))
        .await
        .map_err(|_| NetError::StreamOpen("file transfer response timeout".to_string()))??;
    let resume_offset = match response {
        FileTransferMessage::Accept {
            transfer_id: id,
            resume_offset,
        } if id == transfer_id => resume_offset,
        FileTransferMessage::Reject { .. } => {
            return Err(NetError::EndpointClosed);
        }
        _ => {
            return Err(NetError::StreamOpen(
                "unexpected file transfer response".to_string(),
            ));
        }
    };

    let mut file = tokio::fs::File::open(path)
        .await
        .map_err(|err| NetError::InvalidConfig(format!("file open: {err}")))?;
    if resume_offset > 0 {
        use tokio::io::AsyncSeekExt;
        file.seek(std::io::SeekFrom::Start(resume_offset))
            .await
            .map_err(|err| NetError::InvalidConfig(format!("file seek: {err}")))?;
    }

    let mut hasher = sha2::Sha256::new();
    if resume_offset > 0 {
        // resume: hash yeniden hesaplanmalı — baştan okuyup atlanan kısmı hash'le
        let mut skip_file = tokio::fs::File::open(path)
            .await
            .map_err(|err| NetError::InvalidConfig(format!("file reopen: {err}")))?;
        let mut remaining = resume_offset;
        let mut buf = vec![0_u8; FILE_STREAM_CHUNK_SIZE];
        while remaining > 0 {
            let take = remaining.min(FILE_STREAM_CHUNK_SIZE as u64) as usize;
            let read = skip_file
                .read(&mut buf[..take])
                .await
                .map_err(|err| NetError::StreamRead(err.to_string()))?;
            if read == 0 {
                break;
            }
            hasher.update(&buf[..read]);
            remaining -= read as u64;
        }
    }

    let started = tokio::time::Instant::now();
    let mut offset = resume_offset;
    let mut buf = vec![0_u8; FILE_STREAM_CHUNK_SIZE];
    loop {
        let read = file
            .read(&mut buf)
            .await
            .map_err(|err| NetError::StreamRead(err.to_string()))?;
        if read == 0 {
            break;
        }
        hasher.update(&buf[..read]);
        write_message(
            &mut send,
            &FileTransferMessage::Chunk {
                transfer_id,
                offset,
                data: buf[..read].to_vec(),
            },
        )
        .await?;
        offset += read as u64;
        if let Some(progress) = &progress {
            progress(offset, size);
        }
        // pacing: hedef hızı aşarsak uyu
        let elapsed = started.elapsed().as_secs_f64();
        if elapsed > 0.0 && rate_limit_bytes_per_sec > 0 {
            let expected = (offset - resume_offset) as f64 / rate_limit_bytes_per_sec as f64;
            if expected > elapsed {
                let deficit = expected - elapsed;
                if deficit > 0.005 {
                    tokio::time::sleep(Duration::from_secs_f64(deficit.min(0.25))).await;
                }
            }
        }
    }

    let digest: [u8; 32] = hasher.finalize().into();
    write_message(
        &mut send,
        &FileTransferMessage::Done {
            transfer_id,
            sha256: digest,
        },
    )
    .await?;
    let _ = send.finish();
    // pairing ile aynı flush gereksinimi
    tokio::time::sleep(Duration::from_millis(150)).await;
    Ok(TransferOutcome {
        bytes_sent: offset - resume_offset,
        sha256: digest,
    })
}

pub enum ReceiveOutcome {
    Completed { path: PathBuf, size: u64 },
    Rejected,
    Cancelled,
    Listed,
    Pull(PathBuf),
}

/// Tek bir gelen transfer akışını işler (kabul edilmiş stream üzerinde).
/// Alım ilerlemesi UI'a taşınır: (transfer_id, alınan bayt, toplam bayt, durum)
/// durum: 0=devam, 1=tamamlandı, -1=hata, -2=iptal — sender tarafındaki
/// progress/done çiftinin tek callback'te birleşimi
pub type RecvProgressCallback = std::sync::Arc<dyn Fn(u32, u64, u64, i32) + Send + Sync>;

pub async fn receive_file(
    send: &mut iroh::endpoint::SendStream,
    recv: &mut iroh::endpoint::RecvStream,
    offer_callback: &OfferCallback,
    progress_callback: &RecvProgressCallback,
) -> Result<ReceiveOutcome> {
    let first = read_message(recv).await?;
    if let FileTransferMessage::List { request_id, path } = &first {
        let listing = build_listing(*request_id, path).await;
        write_message(send, &listing).await?;
        let _ = send.finish();
        return Ok(ReceiveOutcome::Listed);
    }
    if let FileTransferMessage::Pull { request_id, path } = &first {
        let file = safe_existing_file(path);
        let status = u8::from(file.is_err());
        write_message(
            send,
            &FileTransferMessage::PullResult {
                request_id: *request_id,
                status,
            },
        )
        .await?;
        let _ = send.finish();
        return match file {
            Ok(path) => Ok(ReceiveOutcome::Pull(path)),
            Err(_) => Ok(ReceiveOutcome::Listed),
        };
    }
    let (transfer_id, size, dest_path) = match first {
        FileTransferMessage::Place {
            transfer_id,
            directory,
            name,
            size,
        } => {
            let dest = match place_destination(&directory, &name) {
                Ok(path) => path,
                Err(reason) => {
                    write_message(send, &FileTransferMessage::Reject { transfer_id }).await?;
                    let _ = send.finish();
                    return Err(NetError::InvalidConfig(reason));
                }
            };
            (transfer_id, size, dest)
        }
        FileTransferMessage::Offer {
            transfer_id,
            name,
            size,
        } => {
            let dest = decide_offer(transfer_id, name, size, offer_callback).await?;
            let Some(dest) = dest else {
                write_message(send, &FileTransferMessage::Reject { transfer_id }).await?;
                let _ = send.finish();
                return Ok(ReceiveOutcome::Rejected);
            };
            (transfer_id, size, dest)
        }
        _ => {
            return Err(NetError::StreamOpen(
                "expected file offer first".to_string(),
            ));
        }
    };

    // §10 symlink overwrite koruması: hedef symlink ise yazım reddedilir —
    // symlink_metadata takip etmeden bakar; trusted peer kötü niyetli olsa bile
    // kullanıcının bilmediği bir hedefe yönlendirme yapamaz
    if let Ok(meta) = tokio::fs::symlink_metadata(&dest_path).await
        && meta.file_type().is_symlink()
    {
        write_message(send, &FileTransferMessage::Reject { transfer_id }).await?;
        let _ = send.finish();
        return Err(NetError::InvalidConfig(
            "hedef symlink — overwrite engellendi".to_string(),
        ));
    }

    // §10 disk alanı kontrolü yazma öncesi — kalan gerekli bayt için yeterli alan yoksa
    // transferi başlatmak yerine reddetmek kullanıcıyı dolu diskle bırakmaz
    let needed = size;
    if let Some(parent) = dest_path.parent()
        && !check_disk_space(parent, needed).await
    {
        write_message(send, &FileTransferMessage::Reject { transfer_id }).await?;
        let _ = send.finish();
        return Err(NetError::InvalidConfig("yetersiz disk alanı".to_string()));
    }

    // resume desteği: hedef varsa mevcut boyuttan devam
    let existing = tokio::fs::metadata(&dest_path)
        .await
        .map(|m| m.len())
        .unwrap_or(0);
    let resume_offset = if existing < size { existing } else { 0 };
    write_message(
        send,
        &FileTransferMessage::Accept {
            transfer_id,
            resume_offset,
        },
    )
    .await?;

    let mut file = tokio::fs::OpenOptions::new()
        .create(true)
        .write(true)
        .truncate(resume_offset == 0)
        .open(&dest_path)
        .await
        .map_err(|err| NetError::InvalidConfig(format!("dest open: {err}")))?;
    if resume_offset > 0 {
        use tokio::io::AsyncSeekExt;
        file.seek(std::io::SeekFrom::Start(resume_offset))
            .await
            .map_err(|err| NetError::InvalidConfig(format!("dest seek: {err}")))?;
    }

    let mut received = resume_offset;
    // ilerleme bildirimi throttle'ı: chunk 128KB, her 4. chunk'ta (512KB) bildir —
    // büyük dosyalarda FFI→main-actor zinciri binlerce task'le boğulmaz
    let mut last_reported = 0_u64;
    let mut hasher = sha2::Sha256::new();
    if resume_offset > 0 {
        let mut existing_file = tokio::fs::File::open(&dest_path)
            .await
            .map_err(|err| NetError::InvalidConfig(format!("dest read: {err}")))?;
        let mut remaining = resume_offset;
        let mut buf = vec![0_u8; FILE_STREAM_CHUNK_SIZE];
        while remaining > 0 {
            let take = remaining.min(FILE_STREAM_CHUNK_SIZE as u64) as usize;
            let read = existing_file
                .read(&mut buf[..take])
                .await
                .map_err(|err| NetError::StreamRead(err.to_string()))?;
            if read == 0 {
                break;
            }
            hasher.update(&buf[..read]);
            remaining -= read as u64;
        }
    }

    loop {
        let message = match read_message(recv).await {
            Ok(message) => message,
            Err(_) => return Err(NetError::EndpointClosed),
        };
        match message {
            FileTransferMessage::Chunk {
                transfer_id: id,
                offset,
                data,
            } if id == transfer_id => {
                if offset != received {
                    return Err(NetError::StreamOpen("chunk offset mismatch".to_string()));
                }
                let next = received
                    .checked_add(data.len() as u64)
                    .ok_or_else(|| NetError::StreamOpen("chunk offset overflow".to_string()))?;
                if next > size {
                    return Err(NetError::StreamOpen(
                        "chunk exceeds declared file size".to_string(),
                    ));
                }
                file.write_all(&data)
                    .await
                    .map_err(|err| NetError::StreamWrite(err.to_string()))?;
                hasher.update(&data);
                received = next;
                if received - last_reported >= 512 * 1024 || received == size {
                    last_reported = received;
                    progress_callback(transfer_id, received, size, 0);
                }
            }
            FileTransferMessage::Done {
                transfer_id: id,
                sha256,
            } if id == transfer_id => {
                if received != size {
                    progress_callback(transfer_id, received, size, -1);
                    return Err(NetError::StreamOpen(
                        "received byte count does not match declared size".to_string(),
                    ));
                }
                let digest: [u8; 32] = hasher.finalize().into();
                file.flush()
                    .await
                    .map_err(|err| NetError::StreamWrite(err.to_string()))?;
                if digest != sha256 {
                    progress_callback(transfer_id, received, size, -1);
                    return Err(NetError::StreamOpen(
                        "sha256 mismatch on received file".to_string(),
                    ));
                }
                progress_callback(transfer_id, received, size, 1);
                return Ok(ReceiveOutcome::Completed {
                    path: dest_path,
                    size: received,
                });
            }
            FileTransferMessage::Cancel { .. } => {
                progress_callback(transfer_id, received, size, -2);
                return Ok(ReceiveOutcome::Cancelled);
            }
            _ => {}
        }
    }
}

/// Bağlantıda uzaktan açılan FileTransfer stream'lerini dinleyen kabul döngüsü.
pub async fn file_accept_loop(
    connection: RifloConnection,
    offer_callback: OfferCallback,
    progress_callback: RecvProgressCallback,
) {
    loop {
        let Ok((kind, mut send, mut recv)) = connection.accept_bi_stream().await else {
            return;
        };
        if kind != StreamKind::FileTransfer {
            continue;
        }
        let callback = Arc::clone(&offer_callback);
        let progress = Arc::clone(&progress_callback);
        let connection = connection.clone();
        tokio::spawn(async move {
            let id_hint = progress.clone();
            match receive_file(&mut send, &mut recv, &callback, &progress).await {
                Ok(ReceiveOutcome::Pull(path)) => {
                    let id = next_transfer_id();
                    if let Err(err) = send_file(
                        &connection,
                        &path,
                        id,
                        DEFAULT_RATE_LIMIT_BYTES_PER_SEC,
                        None,
                    )
                    .await
                    {
                        crate::log_line!("riflo-net: çekilen dosya gönderilemedi: {err}");
                    }
                }
                Err(err) => {
                    let _ = id_hint;
                    crate::log_line!("riflo-net: receive_file hatası: {err}");
                }
                _ => {}
            }
        });
    }
}

pub async fn request_directory(connection: &RifloConnection, path: &str) -> Result<(String, Vec<riflo_protocol::file_transfer::DirEntry>)> {
    let (mut send, mut recv) = connection.open_bi_stream(StreamKind::FileTransfer).await?;
    write_message(
        &mut send,
        &FileTransferMessage::List {
            request_id: next_transfer_id(),
            path: path.to_string(),
        },
    )
    .await?;
    match read_message(&mut recv).await? {
        FileTransferMessage::Listing {
            status: 0,
            path,
            entries,
            ..
        } => Ok((path, entries)),
        FileTransferMessage::Listing { .. } => Err(NetError::InvalidConfig("klasör açılamadı".to_string())),
        _ => Err(NetError::StreamOpen("beklenmeyen klasör yanıtı".to_string())),
    }
}

pub async fn request_pull(connection: &RifloConnection, path: &str) -> Result<()> {
    let (mut send, mut recv) = connection.open_bi_stream(StreamKind::FileTransfer).await?;
    write_message(
        &mut send,
        &FileTransferMessage::Pull {
            request_id: next_transfer_id(),
            path: path.to_string(),
        },
    )
    .await?;
    match read_message(&mut recv).await? {
        FileTransferMessage::PullResult { status: 0, .. } => Ok(()),
        FileTransferMessage::PullResult { .. } => {
            Err(NetError::InvalidConfig("dosya bulunamadı".to_string()))
        }
        _ => Err(NetError::StreamOpen("beklenmeyen indirme yanıtı".to_string())),
    }
}

fn next_transfer_id() -> u32 {
    use std::sync::atomic::{AtomicU32, Ordering};
    static NEXT: AtomicU32 = AtomicU32::new(1);
    NEXT.fetch_add(1, Ordering::Relaxed)
}

async fn decide_offer(
    transfer_id: u32,
    name: String,
    size: u64,
    offer_callback: &OfferCallback,
) -> Result<Option<PathBuf>> {
    let (reply_tx, reply_rx) = tokio::sync::oneshot::channel();
    let incoming = IncomingOffer {
        transfer_id,
        name,
        size,
        reply: Arc::new(tokio::sync::Mutex::new(Some(reply_tx))),
    };
    offer_callback(incoming);
    tokio::time::timeout(Duration::from_secs(120), reply_rx)
        .await
        .map_err(|_| NetError::StreamOpen("offer decision timeout".to_string()))?
        .map_err(|_| NetError::EndpointClosed)
}

fn home_dir() -> std::result::Result<PathBuf, String> {
    std::env::var_os("HOME")
        .or_else(|| std::env::var_os("USERPROFILE"))
        .map(PathBuf::from)
        .ok_or_else(|| "ev klasörü yok".to_string())
}

fn open_directory(raw: &str) -> std::result::Result<PathBuf, String> {
    let path = if raw.is_empty() {
        home_dir()?
    } else {
        PathBuf::from(raw)
    };
    let canon = std::fs::canonicalize(&path).map_err(|err| err.to_string())?;
    if !canon.is_dir() {
        return Err("klasör değil".to_string());
    }
    Ok(canon)
}

fn safe_existing_file(raw: &str) -> std::result::Result<PathBuf, String> {
    let canon = std::fs::canonicalize(raw).map_err(|err| err.to_string())?;
    if !canon.is_file() {
        return Err("dosya değil".to_string());
    }
    Ok(canon)
}

fn place_destination(directory: &str, name: &str) -> std::result::Result<PathBuf, String> {
    let dir = open_directory(directory)?;
    if std::fs::symlink_metadata(&dir)
        .map(|meta| meta.file_type().is_symlink())
        .unwrap_or(false)
    {
        return Err("klasör symlink".to_string());
    }
    let base = Path::new(name)
        .file_name()
        .and_then(|item| item.to_str())
        .filter(|item| !item.is_empty() && *item != "." && *item != ".." && !item.contains('\0'))
        .ok_or_else(|| "geçersiz dosya adı".to_string())?;
    let mut dest = dir.join(base);
    if dest.exists() {
        let stem = dest.file_stem().and_then(|s| s.to_str()).unwrap_or(base);
        let ext = dest.extension().and_then(|s| s.to_str());
        let mut counter = 2;
        loop {
            let candidate = match ext {
                Some(ext) => dir.join(format!("{stem} {counter}.{ext}")),
                None => dir.join(format!("{stem} {counter}")),
            };
            if !candidate.exists() {
                dest = candidate;
                break;
            }
            counter += 1;
            if counter > 1000 {
                return Err("ad çakışması".to_string());
            }
        }
    }
    if std::fs::symlink_metadata(&dest)
        .map(|meta| meta.file_type().is_symlink())
        .unwrap_or(false)
    {
        return Err("hedef symlink".to_string());
    }
    Ok(dest)
}

async fn build_listing(request_id: u32, raw: &str) -> FileTransferMessage {
    let Ok(dir) = open_directory(raw) else {
        return FileTransferMessage::Listing {
            request_id,
            status: 1,
            path: raw.to_string(),
            entries: Vec::new(),
        };
    };
    let mut entries = Vec::new();
    if let Ok(mut read) = tokio::fs::read_dir(&dir).await {
        while let Ok(Some(item)) = read.next_entry().await {
            if entries.len() >= riflo_protocol::file_transfer::FILE_LIST_MAX_ENTRIES {
                break;
            }
            let name = item.file_name().to_string_lossy().into_owned();
            if name.is_empty() || name.len() > 255 {
                continue;
            }
            let meta = item.metadata().await.ok();
            entries.push(riflo_protocol::file_transfer::DirEntry {
                is_dir: meta.as_ref().is_some_and(|meta| meta.is_dir()),
                size: meta.as_ref().map(|meta| meta.len()).unwrap_or(0),
                name,
            });
        }
    }
    entries.sort_by(|left, right| {
        right
            .is_dir
            .cmp(&left.is_dir)
            .then(left.name.to_lowercase().cmp(&right.name.to_lowercase()))
    });
    FileTransferMessage::Listing {
        request_id,
        status: 0,
        path: dir.to_string_lossy().into_owned(),
        entries,
    }
}

#[cfg(test)]
mod browser_tests {
    use super::sanitize_file_name;
    #[test]
    fn sanitize_file_name_blocks_traversal() {
        assert_eq!(sanitize_file_name("../../etc/passwd"), "passwd");
        assert_eq!(sanitize_file_name("..\\..\\windows\\system32\\evil.dll"), "evil.dll");
        assert_eq!(sanitize_file_name(".."), "riflo-dosya");
        assert_eq!(sanitize_file_name(""), "riflo-dosya");
        assert_eq!(sanitize_file_name("normal adı.txt"), "normal adı.txt");
        assert_eq!(sanitize_file_name("...gizli"), "gizli");
        assert_eq!(sanitize_file_name("a\u{1}b.txt"), "ab.txt");
    }

    use super::place_destination;

    #[test]
    fn place_strips_parent_segments() {
        let dir = std::env::temp_dir();
        let dest = place_destination(dir.to_str().unwrap(), "../gizli.txt").expect("ad");
        assert_eq!(dest.parent().unwrap(), std::fs::canonicalize(&dir).unwrap());
        assert_eq!(dest.file_name().unwrap(), "gizli.txt");
    }
}

/// Hedef dizinde `needed` bayt boş alan var mı — unix statvfs ile.
/// Windows'ta şimdilik hep true: windows crate riflo-net'e bağımlılık eklememek için
/// shortcut; riflo-host-win tarafında ayrıca ele alınmalı.
async fn check_disk_space(dir: &std::path::Path, needed: u64) -> bool {
    let dir = dir.to_path_buf();
    tokio::task::spawn_blocking(move || disk_space_available(&dir, needed))
        .await
        .unwrap_or(false)
}

#[cfg(unix)]
fn disk_space_available(dir: &std::path::Path, needed: u64) -> bool {
    // sorgu hatasında güvenli taraf: alan okunamıyorsa izin ver —
    // yazma hatası zaten transferi durdurur; yanlış pozitif bloklamak istemeyiz
    let Ok(stat) = nix::sys::statvfs::statvfs(dir) else {
        return true;
    };
    let available = u64::from(stat.blocks_available()) * stat.fragment_size();
    available >= needed
}

#[cfg(not(unix))]
fn disk_space_available(_dir: &std::path::Path, _needed: u64) -> bool {
    true
}
