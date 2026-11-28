//! `riflo-service.exe` — Riflo Windows servis yöneticisi.
//!
//! Yalnızca servis yaşam döngüsü komutlarını taşır; masaüstü agent'ı ayrı bir
//! süreçtir ve servis exe'sinin yanındaki `riflo.exe`'den başlatılır.

#[cfg(windows)]
mod service;

/// Servisin console oturumunda aradığı ve başlattığı agent binary'si.
/// Flutter binary adlandırması değişirse yalnızca bu sabit güncellenir.
#[cfg(any(windows, test))]
pub(crate) const AGENT_EXE_NAME: &str = "riflo.exe";

#[cfg(any(windows, test))]
pub(crate) fn sibling_agent_exe(service_exe: &std::path::Path) -> std::path::PathBuf {
    match service_exe.parent() {
        Some(dir) => dir.join(AGENT_EXE_NAME),
        None => std::path::PathBuf::from(AGENT_EXE_NAME),
    }
}

#[cfg(any(windows, test))]
pub(crate) fn is_agent_process_name(name: &str) -> bool {
    name.eq_ignore_ascii_case(AGENT_EXE_NAME)
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Command {
    Install,
    Remove,
    Run,
}

fn parse_command(arg: Option<&str>) -> Option<Command> {
    match arg? {
        "service-install" | "--service-install" => Some(Command::Install),
        "service-remove" | "--service-remove" => Some(Command::Remove),
        "service-run" | "--service-run" => Some(Command::Run),
        _ => None,
    }
}

#[cfg(windows)]
fn run_command(command: Command) -> Result<(), String> {
    match command {
        Command::Install => service::service_install(),
        Command::Remove => service::service_remove(),
        Command::Run => service::service_run(),
    }
}

fn print_usage() {
    eprintln!("kullanım: riflo-service.exe --service-install [--quiet]");
    eprintln!("       riflo-service.exe --service-remove [--quiet]");
    eprintln!("       riflo-service.exe --service-run   (yalnızca SCM)");
}

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let Some(command) = parse_command(args.first().map(String::as_str)) else {
        print_usage();
        std::process::exit(2);
    };

    #[cfg(not(windows))]
    {
        let _ = command;
        eprintln!("riflo-service yalnızca Windows'ta çalışır");
        std::process::exit(1);
    }

    #[cfg(windows)]
    {
        // Installer/unattended zincirlerde başarı çıktısı bastırılır; hatalar
        // yine stderr'e yazılır ve çıkış kodu 1 olur.
        let quiet = args.iter().any(|arg| arg == "--quiet");
        if let Err(err) = run_command(command) {
            eprintln!("{err}");
            std::process::exit(1);
        }
        if !quiet {
            match command {
                Command::Install => println!("Riflo servisi kuruldu ve başlatıldı."),
                Command::Remove => println!("Riflo servisi kaldırıldı."),
                Command::Run => {}
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::path::{Path, PathBuf};

    #[test]
    fn parses_only_service_commands() {
        assert_eq!(
            parse_command(Some("service-install")),
            Some(Command::Install)
        );
        assert_eq!(
            parse_command(Some("--service-install")),
            Some(Command::Install)
        );
        assert_eq!(parse_command(Some("service-remove")), Some(Command::Remove));
        assert_eq!(
            parse_command(Some("--service-remove")),
            Some(Command::Remove)
        );
        assert_eq!(parse_command(Some("service-run")), Some(Command::Run));
        assert_eq!(parse_command(Some("--service-run")), Some(Command::Run));
        assert_eq!(parse_command(Some("connect")), None);
        assert_eq!(parse_command(Some("pair")), None);
        assert_eq!(parse_command(None), None);
    }

    #[test]
    fn sibling_agent_exe_uses_service_directory_and_constant() {
        let service = Path::new("/opt/riflo/riflo-service.exe");
        assert_eq!(
            sibling_agent_exe(service),
            PathBuf::from("/opt/riflo").join(AGENT_EXE_NAME)
        );
    }

    #[test]
    fn agent_process_matching_is_exact_and_case_insensitive() {
        assert!(is_agent_process_name(AGENT_EXE_NAME));
        assert!(is_agent_process_name(&AGENT_EXE_NAME.to_uppercase()));
        assert!(!is_agent_process_name("riflo-service.exe"));
        assert!(!is_agent_process_name(&format!("{AGENT_EXE_NAME}.tmp")));
    }
}
