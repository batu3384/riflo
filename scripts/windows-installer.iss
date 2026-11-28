; Riflo Windows installer — Inno Setup 6
; build: iscc scripts/windows-installer.iss (PC'de, dist\windows\riflo.exe hazir olmali)
; kod imzalama yok — SmartScreen uyarisi beklenir (imza sonrasi kalkar)

#define AppName "Riflo"
#define AppVersion "0.1.0"
#define AppPublisher "Batuhan Yuksel"
#define AppExeName "riflo.exe"

[Setup]
AppId={{7F3A9B2E-5C41-4E8D-9A6F-RIFLO0000001}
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
; servis kurulumu admin ister — kullanici bazli kurulum ileride secenek olabilir

[Files]
Source: "..\dist\windows\riflo.exe"; DestDir: "{app}"; Flags: ignoreversion

[Icons]
Name: "{group}\Riflo"; Filename: "{app}\{#AppExeName}"
Name: "{autodesktop}\Riflo"; Filename: "{app}\{#AppExeName}"; Tasks: desktopicon

[Tasks]
Name: "desktopicon"; Description: "Masaüstü kısayolu"; GroupDescription: "Ek görevler:"
Name: "installservice"; Description: "Windows servisi olarak kur (oturum açılmadan erişim)"; GroupDescription: "Ek görevler:"

[Run]
; servis kurulumu secildiyse — riflo.exe service-install zaten kurdugu mekanizma
Filename: "{app}\{#AppExeName}"; Parameters: "service-install"; Tasks: installservice; Flags: runhidden waituntilterminated
Filename: "{app}\{#AppExeName}"; Description: "Riflo'yu başlat"; Flags: nowait postinstall skipifsilent

[UninstallRun]
; kaldirilmadan once servisi temizle
Filename: "{app}\{#AppExeName}"; Parameters: "service-remove"; Flags: runhidden waituntilterminated; RunOnceId: "removeservice"

[UninstallDelete]
Type: filesandordirs; Name: "{app}"
