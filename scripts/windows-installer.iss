; Riflo Windows installer — Inno Setup 6
; build: iscc windows-installer.iss (scripts\ dizininden; once flutter release
; bundle ve dist\windows\riflo-service.exe hazir olmali)
; kod imzalama yok — SmartScreen uyarisi beklenir (imza sonrasi kalkar)
;
; Legacy migration notlari:
; - Eski payload tek parca winapp dist\windows\riflo.exe idi; artik Flutter
;   release bundle recursive kurulur (riflo.exe + flutter_windows.dll +
;   rust_lib_riflo_ui.dll + data\).
; - Servis komutlari artik agent'in icinde degil; ayrı riflo-service.exe SCM
;   yasam dongusunu tasir ve sibling riflo.exe'yi masaustu oturumunda baslatir.
; - Close artik arka plana gizlenir; upgrade oncesi setup'in Restart Manager /
;   CloseApplications akisinin process'i kapatabilmesi gerekir. Tray Exit tek
;   kullanici tarafli temiz cikis yoludur.

#define AppName "Riflo"
#define AppVersion "0.1.0"
#define AppPublisher "Batuhan Yuksel"
#define AppExeName "riflo.exe"
#define FlutterReleaseDir "..\apps\flutter\riflo_ui\build\windows\x64\runner\Release"
#define ServicePayload "..\dist\windows\riflo-service.exe"

[Setup]
AppId={{23C3BF5B-DD99-5D27-BCA7-0892FF44A72F}
AppName={#AppName}
AppVersion={#AppVersion}
AppPublisher={#AppPublisher}
DefaultDirName={autopf}\Riflo
DefaultGroupName=Riflo
OutputDir=..\dist\windows\installer
OutputBaseFilename=riflo-setup-{#AppVersion}
Compression=lzma2/ultra64
SolidCompression=yes
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
PrivilegesRequired=admin
WizardStyle=modern
; runner'ın single-instance mutex'i. Close artık process'i kapatmadığı için
; upgrade/uninstall öncesi kullanıcıya açık prompt verilir; tray Exit gerekir.
AppMutex=RifloGuiSingleInstance
; servis kurulumu admin ister — kullanici bazli kurulum ileride secenek olabilir

[Files]
; Flutter release output bir bütün olarak taşınır — data\ icudtl.dat,
; flutter_assets ve release app.so alt ağacı zorunlu. riflo_ui.exe binary
; rename öncesi stale build artefaktıdır; eski build dizinlerinde kalabildiği
; için açıkça dışlanır.
Source: "{#FlutterReleaseDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs; Excludes: "riflo_ui.exe"
Source: "{#ServicePayload}"; DestDir: "{app}"; Flags: ignoreversion

[Icons]
Name: "{group}\Riflo"; Filename: "{app}\{#AppExeName}"
Name: "{autodesktop}\Riflo"; Filename: "{app}\{#AppExeName}"; Tasks: desktopicon

[Tasks]
Name: "desktopicon"; Description: "Masaüstü kısayolu"; GroupDescription: "Ek görevler:"
Name: "installservice"; Description: "Windows servisi olarak kur (oturum açılmadan erişim)"; GroupDescription: "Ek görevler:"

[Run]
; Servis yasam dongusu standalone exe'de; agent riflo.exe servisin sibling
; kontratidir (crates/riflo-winservice AGENT_EXE_NAME).
Filename: "{app}\riflo-service.exe"; Parameters: "--service-install --quiet"; Tasks: installservice; Flags: runhidden waituntilterminated
Filename: "{app}\{#AppExeName}"; Description: "Riflo'yu başlat"; Flags: nowait postinstall skipifsilent

[Code]
procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
var
  ResultCode: Integer;
begin
  { usAppMutexCheck kullanıcı onayından sonra, Inno'nun mutex denetiminden hemen
    önce gelir. Watchdog agent'ı birkaç saniye içinde geri başlatabildiği için
    önce servisi durdurmak gerekir; aksi halde silent uninstall mutex prompt'unu
    suppressed-Cancel ile karşılar ve hiç başlayamaz. }
  if CurUninstallStep = usAppMutexCheck then
  begin
    Exec(ExpandConstant('{sys}\sc.exe'), 'stop RifloService', '', SW_HIDE,
      ewWaitUntilTerminated, ResultCode);
    Log('uninstall: sc stop RifloService exit=' + IntToStr(ResultCode));
    Sleep(2000);
    Exec(ExpandConstant('{sys}\taskkill.exe'), '/F /IM riflo.exe /T', '', SW_HIDE,
      ewWaitUntilTerminated, ResultCode);
    Log('uninstall: taskkill riflo.exe exit=' + IntToStr(ResultCode));
    Sleep(1000);
  end;
end;

[UninstallRun]
; kaldirilmadan once servisi temizle; ikinci taskkill servis durdurma
; basarisiz/respawn race edge'inde agent'in dosyalari kilitlemesini engeller.
Filename: "{app}\riflo-service.exe"; Parameters: "--service-remove --quiet"; Flags: runhidden waituntilterminated; RunOnceId: "removeservice"
Filename: "{sys}\taskkill.exe"; Parameters: "/F /IM riflo.exe /T"; Flags: runhidden waituntilterminated; RunOnceId: "stopagent"

[UninstallDelete]
Type: filesandordirs; Name: "{app}"
