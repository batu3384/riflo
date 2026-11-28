[CmdletBinding()]
param(
  [ValidateSet('Debug', 'Release')]
  [string]$Configuration = 'Release',

  [string]$Repo = 'C:\Users\batuhan\riflo-flutter-src',
  [string]$Archive = 'C:\Users\batuhan\riflo-flutter-src.tar',
  [string]$DeployDir = 'C:\Users\batuhan\riflo-flutter'
)

$ErrorActionPreference = 'Stop'

# Exact sync: deploy.sh archive'i HEAD+owned-overlay olarak hazirlar. Repo test
# clone'u dedicated oldugundan kaynak agaci her deploy'da temizlenir; boylece
# parallel agent'larin dirty/untracked rust artefaktlari ve silinmis dosyalar
# stale kalmaz. Buyuk flutter/cargo build cache'i tasinarak korunur.
if (-not (Test-Path $Archive)) {
  throw "source archive yok: $Archive"
}

$appBuildDir = Join-Path $Repo 'apps\flutter\riflo_ui\build'
$buildCacheBackup = 'C:\Users\batuhan\riflo-flutter-buildcache'
if (Test-Path $buildCacheBackup) {
  Remove-Item $buildCacheBackup -Recurse -Force
}
if (Test-Path $appBuildDir) {
  Move-Item $appBuildDir $buildCacheBackup
}

if (Test-Path $Repo) {
  Get-ChildItem $Repo -Force |
    Where-Object { $_.Name -ne '.git' } |
    Remove-Item -Recurse -Force
} else {
  New-Item -ItemType Directory -Force $Repo | Out-Null
}
& tar.exe -xf $Archive -C $Repo
if ($LASTEXITCODE -ne 0) {
  throw "source archive extract failed (tar exit $LASTEXITCODE)"
}
if (Test-Path $buildCacheBackup) {
  $appParent = Join-Path $Repo 'apps\flutter\riflo_ui'
  New-Item -ItemType Directory -Force $appParent | Out-Null
  Move-Item $buildCacheBackup $appBuildDir
}

$appDir = Join-Path $Repo 'apps\flutter\riflo_ui'
# Tar ozgun mtime'i korur; korunan build cache'teki objeler daha yeni gorunup
# degisen runner kaynaklarini stale birakabilir. Windows runner'i bilincli touch
# ediyoruz — tum Rust rebuild'ini zorlamadan native C++ incremental derlenir.
$runnerDir = Join-Path $appDir 'windows\runner'
if (Test-Path $runnerDir) {
  $now = Get-Date
  Get-ChildItem $runnerDir -File | ForEach-Object { $_.LastWriteTime = $now }
  $windowsCmake = Join-Path $appDir 'windows\CMakeLists.txt'
  if (Test-Path $windowsCmake) {
    (Get-Item $windowsCmake).LastWriteTime = $now
  }
}
$flutter = 'C:\flutter-extract\flutter\bin\flutter.bat'
if (-not (Test-Path $flutter)) {
  throw "flutter yok: $flutter"
}
if (-not (Test-Path $appDir)) {
  throw "flutter app yok: $appDir"
}

$mode = $Configuration.ToLowerInvariant()
Set-Location $appDir
$modeArg = '--' + $mode
& $flutter build windows $modeArg
if ($LASTEXITCODE -ne 0) {
  throw "flutter build windows --$mode failed"
}

$configDir = if ($mode -eq 'release') { 'Release' } else { 'Debug' }
$sourceDir = Join-Path $appDir ("build\windows\x64\runner\" + $configDir)
$exePath = Join-Path $DeployDir 'riflo.exe'
$builtExe = Join-Path $sourceDir 'riflo.exe'
if (-not (Test-Path $builtExe)) {
  throw "build output eksik: $builtExe"
}

# Binary rename oncesi stale artifact eski build dizinlerinde kalabiliyor;
# deploy payload'ina karismamali.
Remove-Item (Join-Path $sourceDir 'riflo_ui.exe') -Force -ErrorAction SilentlyContinue

$required = @(
  'flutter_windows.dll',
  'rust_lib_riflo_ui.dll',
  'data\icudtl.dat',
  'data\flutter_assets'
)
if ($mode -eq 'release') {
  $required += 'data\app.so'
}
foreach ($relative in $required) {
  $path = Join-Path $sourceDir $relative
  if (-not (Test-Path $path)) {
    throw "flutter bundle eksik: $path"
  }
}

# GUI yalnizca interactive scheduled task uzerinden baslatilir; plain ssh
# session'inda pencere olusmaz. Deploy dir dedicated oldugundan /MIR guvenli.
foreach ($task in @('riflo-flutter-test', 'riflo-test')) {
  cmd.exe /c "schtasks /End /TN $task 2>nul" | Out-Null
}
cmd.exe /c "taskkill /F /IM riflo.exe 2>nul" | Out-Null
cmd.exe /c "taskkill /F /IM riflo_ui.exe 2>nul" | Out-Null
Start-Sleep -Seconds 1

& robocopy $sourceDir $DeployDir /MIR /NFL /NDL /NP | Out-Host
$robocopyExit = $LASTEXITCODE
if ($robocopyExit -ge 8) {
  throw "robocopy failed (exit $robocopyExit)"
}

$launcherPath = 'C:\Users\batuhan\riflo-flutter-launch.ps1'
Set-Content -Path $launcherPath -Encoding ASCII -Value ('& "{0}"' -f $exePath)

$taskName = 'riflo-flutter-test'
cmd.exe /c "schtasks /Delete /TN $taskName /F 2>nul" | Out-Null
$actionArgs = '-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File "{0}"' -f $launcherPath
$action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument $actionArgs
$principal = New-ScheduledTaskPrincipal -UserId $env:USERNAME -LogonType Interactive
Register-ScheduledTask -TaskName $taskName -Action $action -Principal $principal -Force | Out-Null
Start-ScheduledTask -TaskName $taskName
Start-Sleep -Seconds 5

$process = Get-CimInstance Win32_Process -Filter "Name='riflo.exe'" |
  Where-Object { $_.ExecutablePath -eq $exePath } |
  Select-Object -First 1
if ($null -eq $process) {
  throw "riflo.exe baslamadi: $exePath"
}
Write-Output ("deployed config=" + $Configuration + " pid=" + $process.ProcessId + " exe=" + $exePath)
