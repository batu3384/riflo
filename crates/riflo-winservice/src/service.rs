//! Windows servisi — Session 0'da SYSTEM olarak çalışır, aktif kullanıcı
//! oturumunda sibling `riflo.exe` agent'ını başlatır ve izler (çökerse yeniden).
//!
//! Güvenlik modeli (SECURITY.md §Windows): servis yalnızca agent yaşam döngüsünü
//! yönetir — uzak peer'ın verisi hiçbir zaman ayrıcalıklı bağlama girmez.
//! UAC/kilit ekranı input piping'i sonraki dilim; bu dilimde servis agent'ı
//! yalnızca kullanıcı login olduktan sonra erişilebilir kılar (oturum açılmamışsa
//! console oturumu yoktur, beklenir).
//!
//! Komutlar: `riflo-service.exe --service-install` (admin), `--service-remove`,
//! `--service-run` (yalnızca SCM tarafından çağrılır).

use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};

use windows::Win32::Foundation::{
    CloseHandle, ERROR_SERVICE_DOES_NOT_EXIST, HANDLE, WAIT_OBJECT_0,
};
use windows::Win32::Security::{
    DuplicateTokenEx, SecurityImpersonation, TOKEN_ALL_ACCESS, TokenPrimary,
};
use windows::Win32::System::RemoteDesktop::{WTSGetActiveConsoleSessionId, WTSQueryUserToken};
use windows::Win32::System::Services::{
    CloseServiceHandle, ControlService, CreateServiceW, DeleteService, OpenSCManagerW,
    OpenServiceW, QueryServiceStatus, RegisterServiceCtrlHandlerW, SC_MANAGER_CREATE_SERVICE,
    SERVICE_ACCEPT_STOP, SERVICE_ALL_ACCESS, SERVICE_AUTO_START, SERVICE_CONTROL_STOP,
    SERVICE_RUNNING, SERVICE_START_PENDING, SERVICE_STATUS, SERVICE_STATUS_CURRENT_STATE,
    SERVICE_STATUS_HANDLE, SERVICE_STOP_PENDING, SERVICE_STOPPED, SERVICE_WIN32_OWN_PROCESS,
    StartServiceCtrlDispatcherW, StartServiceW,
};
use windows::Win32::System::Threading::{
    CREATE_UNICODE_ENVIRONMENT, CreateProcessAsUserW, PROCESS_INFORMATION, STARTUPINFOW,
    WaitForSingleObject,
};
use windows::core::PCWSTR;

const SERVICE_NAME: &str = "RifloService";
const SERVICE_DISPLAY: &str = "Riflo Uzak Erişim Servisi";

fn wide(s: &str) -> Vec<u16> {
    s.encode_utf16().chain(std::iter::once(0)).collect()
}

fn log_line(msg: &str) {
    // servis session 0'da çalışır — logu agent logunun yanına değil kendi
    // dosyasına yazar; event log entegrasyonu sonraki dilim
    let path = std::env::var("LOCALSYSTEM_LOG")
        .unwrap_or_else(|_| r"C:\Windows\Temp\riflo-service.log".to_string());
    if let Ok(mut f) = std::fs::OpenOptions::new()
        .create(true)
        .append(true)
        .open(&path)
    {
        use std::io::Write;
        let _ = writeln!(f, "{} {}", chrono_stamp(), msg);
    }
}

fn chrono_stamp() -> String {
    let secs = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0);
    format!("[{secs}]")
}

/// `riflo-service.exe --service-install` — admin yetkisi gerekir. Servisi SC'ye
/// kaydeder ve başlatır. Binary yolu mevcut exe'nin tam yolu + `--service-run`.
pub fn service_install() -> Result<(), String> {
    let exe = std::env::current_exe().map_err(|e| e.to_string())?;
    let bin_line = format!("\"{}\" --service-run", exe.display());
    unsafe {
        let scm = OpenSCManagerW(PCWSTR::null(), PCWSTR::null(), SC_MANAGER_CREATE_SERVICE)
            .map_err(|e| format!("SCM açılamadı (admin misiniz?): {e}"))?;
        // marked-for-deletion zombie döngüsü: uninstall sonrası handle'lar
        // kapanmadan reinstall gelirse kayıt deletion işaretli bekler — CreateService
        // EXISTS döner ama mevcut kayıt da kullanılamaz (start edilemez). handle'lar
        // tipik olarak birkaç yüz ms'de düşer; retry ile create'i yeniden dene.
        let mut created = None;
        let mut last_err = None;
        for attempt in 0..8 {
            match CreateServiceW(
                scm,
                PCWSTR(wide(SERVICE_NAME).as_ptr()),
                PCWSTR(wide(SERVICE_DISPLAY).as_ptr()),
                SERVICE_ALL_ACCESS,
                SERVICE_WIN32_OWN_PROCESS,
                SERVICE_AUTO_START,
                windows::Win32::System::Services::SERVICE_ERROR_NORMAL,
                PCWSTR(wide(&bin_line).as_ptr()),
                PCWSTR::null(),
                None,
                PCWSTR::null(),
                PCWSTR::null(),
                PCWSTR::null(),
            ) {
                Ok(svc) => {
                    created = Some(svc);
                    break;
                }
                Err(err) => {
                    let code = err.code();
                    let exists = code.0 as u32 == 0x80070431 || (code.0 as u32 & 0xffff) == 1073;
                    if !exists {
                        let _ = CloseServiceHandle(scm);
                        return Err(format!("servis oluşturulamadı: {err}"));
                    }
                    last_err = Some(err);
                    if attempt < 7 {
                        std::thread::sleep(std::time::Duration::from_millis(400));
                    }
                }
            }
        }
        let svc = match created {
            Some(svc) => svc,
            None => {
                let err = match last_err {
                    Some(e) => e,
                    None => {
                        let _ = CloseServiceHandle(scm);
                        return Err("servis oluşturulamadı: bilinmeyen hata".to_string());
                    }
                };
                use windows::Win32::System::Services::{
                    ChangeServiceConfigW, ENUM_SERVICE_TYPE, SERVICE_ERROR, SERVICE_NO_CHANGE,
                    SERVICE_START_TYPE,
                };
                let _ = err;
                // zombie düşmedi — son çare mevcut kaydı güncelle (nadiren buraya
                // gelinir; düşmemiş zombie'de start zaten başarısız olur ve bunu
                // aşağıda raporlarız)
                let existing =
                    OpenServiceW(scm, PCWSTR(wide(SERVICE_NAME).as_ptr()), SERVICE_ALL_ACCESS)
                        .map_err(|e| {
                            let _ = CloseServiceHandle(scm);
                            format!("mevcut servis açılamadı: {e}")
                        })?;
                let _ = ChangeServiceConfigW(
                    existing,
                    ENUM_SERVICE_TYPE(SERVICE_NO_CHANGE),
                    SERVICE_START_TYPE(SERVICE_NO_CHANGE),
                    SERVICE_ERROR(SERVICE_NO_CHANGE),
                    PCWSTR(wide(&bin_line).as_ptr()),
                    PCWSTR::null(),
                    None,
                    PCWSTR::null(),
                    PCWSTR::null(),
                    PCWSTR::null(),
                    PCWSTR::null(),
                );
                existing
            }
        };
        // start sonucu: zaten-çalışıyor hatası değilse ve başka bir hata varsa
        // sessizce yutma — reinstall-zombie senaryosunda servis hiç başlamaz
        // ve kurulum "başarılı" görünürdü (installer e2e'de yakalandı)
        if let Err(err) = StartServiceW(svc, None) {
            let already = (err.code().0 as u32 & 0xffff) == 1056;
            if !already {
                let _ = CloseServiceHandle(svc);
                let _ = CloseServiceHandle(scm);
                return Err(format!("servis başlatılamadı: {err}"));
            }
        }
        let _ = CloseServiceHandle(svc);
        let _ = CloseServiceHandle(scm);
    }
    Ok(())
}

/// `riflo-service.exe --service-remove` — durdur + kaydı sil.
pub fn service_remove() -> Result<(), String> {
    unsafe {
        let scm = OpenSCManagerW(PCWSTR::null(), PCWSTR::null(), SC_MANAGER_CREATE_SERVICE)
            .map_err(|e| format!("SCM açılamadı: {e}"))?;
        let svc = OpenServiceW(scm, PCWSTR(wide(SERVICE_NAME).as_ptr()), SERVICE_ALL_ACCESS)
            .map_err(|e| {
                let _ = CloseServiceHandle(scm);
                if e.code() == ERROR_SERVICE_DOES_NOT_EXIST.to_hresult() {
                    "servis zaten kurulu değil".to_string()
                } else {
                    format!("servis açılamadı: {e}")
                }
            })?;
        let mut status = SERVICE_STATUS::default();
        let _ = ControlService(svc, SERVICE_CONTROL_STOP, &mut status);
        // durmasını bekle — en fazla 10sn
        for _ in 0..20 {
            let mut st = SERVICE_STATUS::default();
            if QueryServiceStatus(svc, &mut st).is_ok() && st.dwCurrentState == SERVICE_STOPPED {
                break;
            }
            std::thread::sleep(std::time::Duration::from_millis(500));
        }
        DeleteService(svc).map_err(|e| format!("servis silinemedi: {e}"))?;
        let _ = CloseServiceHandle(svc);
        let _ = CloseServiceHandle(scm);
    }
    Ok(())
}

// --- servis runtime (yalnızca SCM başlatır) ---

// SCM control handler ayrı thread'de çağrılır; raw pointer'lı static mut paylaşımı
// data race/UB idi. Handle bit-pattern'i atomik usize olarak taşınır.
static STATUS_HANDLE: AtomicUsize = AtomicUsize::new(0);
static STOP_REQUESTED: AtomicBool = AtomicBool::new(false);

fn report_status(state: SERVICE_STATUS_CURRENT_STATE) {
    let raw_handle = STATUS_HANDLE.load(Ordering::Acquire);
    if raw_handle == 0 {
        return;
    }
    let status = SERVICE_STATUS {
        dwServiceType: SERVICE_WIN32_OWN_PROCESS,
        dwCurrentState: state,
        dwControlsAccepted: if state == SERVICE_RUNNING {
            SERVICE_ACCEPT_STOP
        } else {
            0
        },
        ..Default::default()
    };
    SetServiceStatus(
        SERVICE_STATUS_HANDLE(raw_handle as *mut core::ffi::c_void),
        &status,
    );
}

#[allow(non_snake_case)]
fn SetServiceStatus(handle: SERVICE_STATUS_HANDLE, status: &SERVICE_STATUS) {
    unsafe {
        let _ = windows::Win32::System::Services::SetServiceStatus(handle, status);
    }
}

unsafe extern "system" fn service_ctrl_handler(ctrl: u32) {
    if ctrl == SERVICE_CONTROL_STOP {
        STOP_REQUESTED.store(true, Ordering::Release);
        report_status(SERVICE_STOP_PENDING);
    }
}

unsafe extern "system" fn service_main(_argc: u32, _argv: *mut windows::core::PWSTR) {
    unsafe {
        let handle = RegisterServiceCtrlHandlerW(
            PCWSTR(wide(SERVICE_NAME).as_ptr()),
            Some(service_ctrl_handler),
        );
        match handle {
            Ok(h) => STATUS_HANDLE.store(h.0 as usize, Ordering::Release),
            Err(_) => return,
        }
    }
    report_status(SERVICE_START_PENDING);
    report_status(SERVICE_RUNNING);
    log_line("servis başladı — agent izleme döngüsü");
    agent_watch_loop();
    report_status(SERVICE_STOPPED);
    log_line("servis durdu");
}

/// SCM dispatcher — `riflo-service.exe --service-run` buraya düşer. Bu çağrı SCM
/// bağlanana kadar bloklar; servis bağlamı dışında çağrılırsa hata verir.
pub fn service_run() -> Result<(), String> {
    // SERVICE_TABLE_ENTRYW pointer'ları dispatcher dönene kadar yaşamalı;
    // temporary Vec üzerinden pointer saklamak dangling pointer olurdu.
    let service_name = wide(SERVICE_NAME);
    let table = [
        windows::Win32::System::Services::SERVICE_TABLE_ENTRYW {
            lpServiceName: windows::core::PWSTR(service_name.as_ptr() as *mut u16),
            lpServiceProc: Some(service_main),
        },
        windows::Win32::System::Services::SERVICE_TABLE_ENTRYW::default(),
    ];
    unsafe {
        StartServiceCtrlDispatcherW(table.as_ptr()).map_err(|e| {
            format!("servis dispatcher başlatılamadı (SCM dışından mı çağrıldı?): {e}")
        })
    }
}

/// Aktif console oturumunda agent'ı başlat; ölürse yeniden. Kullanıcı login
/// değilse console session yok — 5sn aralıklarla tekrar dene.
fn agent_watch_loop() {
    let service_exe = match std::env::current_exe() {
        Ok(p) => p,
        Err(_) => return,
    };
    let agent_exe = crate::sibling_agent_exe(&service_exe);
    let mut child: Option<HANDLE> = None;
    loop {
        if STOP_REQUESTED.load(Ordering::Acquire) {
            // agent'ı öldürme — kullanıcı oturumundaki ui bağımsız yaşasın;
            // servis yeniden başlayınca adopt edilemez ama yeni agent açılmaz
            // (agent zaten çalışıyorsa tray tek-instance korur)
            return;
        }
        unsafe {
            if let Some(h) = child
                && WaitForSingleObject(h, 0) == WAIT_OBJECT_0
            {
                log_line("agent çıktı — yeniden başlatılacak");
                let _ = CloseHandle(h);
                child = None;
            }
            if child.is_none() {
                // agent zaten çalışıyorsa (kullanıcı/test launcher başlattıysa) spawn
                // etme — yeni instance tek-instance mutex'inden hemen çıkar ve watchdog
                // crash-loop'a girerdi. mutex session-local, servis göremez — process
                // enumeration ile console oturumundaki agent'ı bul.
                if agent_running_in_console() {
                    // adopt edilemez (handle yok) — izleme pasif kalır; agent ölürse
                    // bir sonraki turda yokluğu görülüp yenisi başlatılır
                } else {
                    match spawn_agent_in_console_session(&agent_exe) {
                        Ok(h) => {
                            log_line("agent başlatıldı");
                            child = Some(h);
                        }
                        Err(e) => {
                            log_line(&format!("agent başlatılamadı: {e}"));
                        }
                    }
                }
            }
        }
        // 5sn'lik turu dilimle — SCM stop isteğine 500ms içinde yanıt verilsin,
        // yoksa servis STOP_PENDING'de takılı kalıyor (10sn'lik shutdown'larda sorun)
        for _ in 0..10 {
            if STOP_REQUESTED.load(Ordering::Acquire) {
                break;
            }
            std::thread::sleep(std::time::Duration::from_millis(500));
        }
    }
}

/// Aktif console oturumunun kullanıcı token'ıyla agent process'i oluştur.
/// Oturum yoksa (kilit/uzak/logoff) WTSQueryUserToken hata verir — watch loop
/// tekrar dener.
fn spawn_agent_in_console_session(exe: &std::path::Path) -> Result<HANDLE, String> {
    unsafe {
        let session_id = WTSGetActiveConsoleSessionId();
        if session_id == 0xFFFFFFFF {
            return Err("aktif console oturumu yok".to_string());
        }
        let mut user_token = HANDLE::default();
        WTSQueryUserToken(session_id, &mut user_token)
            .map_err(|e| format!("kullanıcı token alınamadı (oturum {session_id}): {e}"))?;
        let mut primary = HANDLE::default();
        let dup = DuplicateTokenEx(
            user_token,
            TOKEN_ALL_ACCESS,
            None,
            SecurityImpersonation,
            TokenPrimary,
            &mut primary,
        );
        let _ = CloseHandle(user_token);
        dup.map_err(|e| format!("token kopyalanamadı: {e}"))?;
        let cmd = wide(&format!("\"{}\"", exe.display()));
        let mut si = STARTUPINFOW {
            cb: std::mem::size_of::<STARTUPINFOW>() as u32,
            ..Default::default()
        };
        // winsta0\default — kullanıcının interaktif masaüstü
        let desktop = wide("winsta0\\default");
        si.lpDesktop = windows::core::PWSTR(desktop.as_ptr() as *mut u16);
        let mut pi = PROCESS_INFORMATION::default();
        let created = CreateProcessAsUserW(
            Some(primary),
            PCWSTR::null(),
            Some(windows::core::PWSTR(cmd.as_ptr() as *mut u16)),
            None,
            None,
            false,
            CREATE_UNICODE_ENVIRONMENT,
            None,
            PCWSTR::null(),
            &si,
            &mut pi,
        );
        let _ = CloseHandle(primary);
        match created {
            Ok(()) => {
                let _ = CloseHandle(pi.hThread);
                Ok(pi.hProcess)
            }
            Err(e) => Err(format!("CreateProcessAsUser: {e}")),
        }
    }
}

/// Console oturumunda çalışan agent var mı — servis process'ini (session 0) ve
/// kendini hariç tutar. Toolhelp32 snapshot ile tarar.
fn agent_running_in_console() -> bool {
    use windows::Win32::System::Diagnostics::ToolHelp::{
        CreateToolhelp32Snapshot, PROCESSENTRY32W, Process32FirstW, Process32NextW,
        TH32CS_SNAPPROCESS,
    };
    use windows::Win32::System::Threading::GetCurrentProcessId;
    unsafe {
        let Ok(snapshot) = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0) else {
            return false; // snapshot alınamazsa spawn'a izin ver — watchdog düzeltir
        };
        let mut entry = PROCESSENTRY32W {
            dwSize: std::mem::size_of::<PROCESSENTRY32W>() as u32,
            ..Default::default()
        };
        let self_pid = GetCurrentProcessId();
        let mut found = false;
        if Process32FirstW(snapshot, &mut entry).is_ok() {
            loop {
                let name_len = entry.szExeFile.iter().position(|c| *c == 0).unwrap_or(0);
                let name = String::from_utf16_lossy(&entry.szExeFile[..name_len]);
                if crate::is_agent_process_name(&name) && entry.th32ProcessID != self_pid {
                    // session 0'daki servis yardımcı process'leri agent değildir —
                    // yalnızca console oturumundaki (session > 0) agent sayılır
                    let mut session_id = 0u32;
                    if windows::Win32::System::RemoteDesktop::ProcessIdToSessionId(
                        entry.th32ProcessID,
                        &mut session_id,
                    )
                    .is_ok()
                        && session_id > 0
                    {
                        found = true;
                        break;
                    }
                }
                if Process32NextW(snapshot, &mut entry).is_err() {
                    break;
                }
            }
        }
        let _ = CloseHandle(snapshot);
        found
    }
}
