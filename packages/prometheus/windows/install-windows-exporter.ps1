<#
.SYNOPSIS
  사내 저장소(S3)에서 windows_exporter MSI 를 받아 설치/업그레이드한다. (Windows 서버에서 관리자 권한으로 실행)

.DESCRIPTION
  1) <RepoUrl>/SHA256SUMS 와 MSI 를 받는다 (버전 미지정 시 <RepoUrl>/LATEST)
  2) SHA256 과 MSI 제품 정보(windows_exporter, 버전)를 확인한다. 다르면 설치하지 않는다.
     (windows_exporter 는 Windows 가 신뢰하는 코드 서명이 없어 체크섬으로 확인.
      저장소에 넣을 때 fetch-windows.ps1 이 GitHub 릴리스의 sha256sums.txt 로 검증함)
  3) msiexec 로 조용히 설치한다. 서비스 windows_exporter 가 등록되고 자동 시작된다.
     이미 설치되어 있으면 같은 명령으로 업그레이드된다.
     업그레이드할 때도 처음 설치할 때와 같은 옵션(수집기, 포트 등)으로 실행할 것
     (주지 않은 옵션은 MSI 기본값이 적용될 수 있음).
  4) http://localhost:<포트>/metrics 에서 버전을 확인한다.

.EXAMPLE
  .\install-windows-exporter.ps1 -RepoUrl https://<버킷>.s3.<리전>.amazonaws.com/windows/windows-exporter0
  .\install-windows-exporter.ps1 -RepoUrl ... -Collectors 'cpu,cs,logical_disk,memory,net,os,service,system,mssql' -Firewall
  .\install-windows-exporter.ps1 -RepoUrl ... -Version 0.32.2 -ListenPort 9182
  .\install-windows-exporter.ps1 -RepoUrl D:\repo\windows\windows-exporter0 -DownloadOnly   # 받기·검증만
#>
param(
  [Parameter(Mandatory = $true)][string]$RepoUrl,       # https 주소 또는 로컬/공유 폴더
  [string]$Version,
  [string]$Collectors,                                   # ENABLED_COLLECTORS (비우면 MSI 기본 수집기)
  [int]$ListenPort = 9182,                               # LISTEN_PORT
  [string]$ConfigFile,                                   # CONFIG_FILE (미리 만들어 둔 config.yaml)
  [string]$ExtraFlags,                                   # EXTRA_FLAGS (그 밖의 명령행 옵션)
  [switch]$Firewall,                                     # ADDLOCAL=FirewallException (방화벽 허용 규칙 추가)
  [string]$LogDir = $env:TEMP,
  [switch]$DownloadOnly
)
$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$Product = 'windows_exporter'
$Prefix = 'windows-exporter-'
$RepoUrl = $RepoUrl.TrimEnd('/', '\')
$IsLocal = Test-Path -LiteralPath $RepoUrl -PathType Container

function Write-Step($m) { Write-Host "==> $m" -ForegroundColor Cyan }
function Get-RepoText($name) {
  if ($IsLocal) { return [IO.File]::ReadAllText((Join-Path $RepoUrl $name)) }
  $c = (Invoke-WebRequest "$RepoUrl/$name" -UseBasicParsing).Content
  if ($c -is [byte[]]) { $c = [Text.Encoding]::UTF8.GetString($c) }
  return $c
}
function Save-RepoFile($name, $dest) {
  if ($IsLocal) { Copy-Item -LiteralPath (Join-Path $RepoUrl $name) $dest } else { Invoke-WebRequest "$RepoUrl/$name" -OutFile $dest -UseBasicParsing }
}
# 설치된 버전 (Uninstall 레지스트리의 DisplayVersion: 0.32.2.1000 처럼 네 자리)
function Get-InstalledVersion {
  $keys = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
          'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
  $e = Get-ItemProperty $keys -ErrorAction SilentlyContinue | Where-Object { $_.DisplayName -eq $Product } |
    Sort-Object { [version]$_.DisplayVersion } | Select-Object -Last 1
  if ($e) { ($e.DisplayVersion -split '\.')[0..2] -join '.' } else { '' }
}
function Get-MsiProperty($path, $name) {
  $installer = New-Object -ComObject WindowsInstaller.Installer
  # [string]: Join-Path 결과(PSObject)를 그대로 넘기면 COM 이 형식 불일치 오류를 냄
  $db = $installer.GetType().InvokeMember('OpenDatabase', 'InvokeMethod', $null, $installer, @([string]$path, 0))
  $view = $db.GetType().InvokeMember('OpenView', 'InvokeMethod', $null, $db, @("SELECT Value FROM Property WHERE Property='$name'"))
  $view.GetType().InvokeMember('Execute', 'InvokeMethod', $null, $view, $null) | Out-Null
  $rec = $view.GetType().InvokeMember('Fetch', 'InvokeMethod', $null, $view, $null)
  $val = if ($rec) { $rec.GetType().InvokeMember('StringData', 'GetProperty', $null, $rec, 1) } else { '' }
  $view.GetType().InvokeMember('Close', 'InvokeMethod', $null, $view, $null) | Out-Null
  foreach ($o in $view, $db, $installer) { [Runtime.InteropServices.Marshal]::ReleaseComObject($o) | Out-Null }
  return $val
}

if (-not $DownloadOnly) {
  $admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
  if (-not $admin) { throw '관리자 권한으로 실행하세요.' }
  if ($ConfigFile -and -not (Test-Path -LiteralPath $ConfigFile)) { throw "CONFIG_FILE 이 없습니다 (설치 전에 만들어 둘 것): $ConfigFile" }
}

# ---------- 설치할 버전 ----------
if (-not $Version) { $Version = (Get-RepoText 'LATEST').Trim() }
$name = "$Prefix$Version-x86_64.msi"
$installed = Get-InstalledVersion
Write-Step "${Product}: 설치 대상 $Version (현재: $(if ($installed) { $installed } else { '없음' }))"
if ($installed -eq $Version -and -not $DownloadOnly) {
  Write-Host '    이미 같은 버전이 설치되어 있습니다. (옵션을 바꾸려면 제어판에서 제거 후 다시 실행)'; exit 0
}

# ---------- 다운로드 + 검증 ----------
$work = Join-Path $env:TEMP "windows-exporter-$PID"
New-Item -ItemType Directory -Force $work | Out-Null
$msi = Join-Path $work $name
try {
  Write-Step "다운로드: $RepoUrl/$name"
  $sums = Get-RepoText 'SHA256SUMS'
  $expect = ($sums -split "`n" | Where-Object { $_ -match "\s$([regex]::Escape($name))\s*$" } | ForEach-Object { ($_ -split '\s+')[0] }) | Select-Object -First 1
  if (-not $expect) { throw "SHA256SUMS 에 $name 이 없습니다." }
  Save-RepoFile $name $msi
  $hash = (Get-FileHash $msi -Algorithm SHA256).Hash.ToLower()
  if ($hash -ne $expect.ToLower()) { throw "SHA256 이 다릅니다. 기대 $expect, 실제 $hash" }
  Write-Host '    [OK] SHA256 일치'
  $prod = Get-MsiProperty $msi 'ProductName'; $pver = Get-MsiProperty $msi 'ProductVersion'
  if ($prod -ne $Product -or ($pver -notlike "$Version.*" -and $pver -ne $Version)) { throw "MSI 제품 정보가 다릅니다: $prod $pver" }
  Write-Host "    [OK] MSI 제품: $prod $pver"
  if ($DownloadOnly) { Write-Step "받기·검증 완료 (-DownloadOnly: 설치하지 않음)"; return }

  # ---------- 설치 / 업그레이드 ----------
  $log = Join-Path $LogDir "$Prefix$Version-install.log"
  $msiArgs = @('/i', "`"$msi`"", '/qn', '/norestart', "LISTEN_PORT=$ListenPort", '/l*v', "`"$log`"")
  if ($Collectors) { $msiArgs += "ENABLED_COLLECTORS=`"$Collectors`"" }
  if ($ConfigFile) { $msiArgs += "CONFIG_FILE=`"$ConfigFile`"" }
  if ($ExtraFlags) { $msiArgs += "EXTRA_FLAGS=`"$($ExtraFlags -replace '"', '""')`"" }
  if ($Firewall)   { $msiArgs += 'ADDLOCAL=FirewallException' }
  Write-Step "msiexec 실행 (로그: $log)"
  Write-Host "    msiexec $($msiArgs -join ' ')"
  $p = Start-Process msiexec.exe -ArgumentList $msiArgs -Wait -PassThru
  if ($p.ExitCode -notin 0, 3010) { throw "설치 실패 (msiexec 종료 코드 $($p.ExitCode)). 로그 확인: $log" }

  $now = Get-InstalledVersion
  if ($now -ne $Version) { throw "설치 후 버전이 다릅니다: $now (기대: $Version)" }

  # ---------- 서비스·메트릭 확인 ----------
  $svc = Get-Service windows_exporter -ErrorAction SilentlyContinue
  if (-not $svc) { throw '서비스 windows_exporter 가 등록되지 않았습니다.' }
  if ($svc.Status -ne 'Running') { Start-Service windows_exporter }
  $ok = $false
  for ($i = 0; $i -lt 30 -and -not $ok; $i++) {
    try {
      $m = (Invoke-WebRequest "http://localhost:$ListenPort/metrics" -UseBasicParsing -TimeoutSec 5).Content
      if ($m -is [byte[]]) { $m = [Text.Encoding]::UTF8.GetString($m) }
      $ok = $m -match "windows_exporter_build_info\{[^}]*version=`"v?$([regex]::Escape($Version))`""
    } catch { }
    if (-not $ok) { Start-Sleep 1 }
  }
  if (-not $ok) { throw "http://localhost:$ListenPort/metrics 에서 버전 $Version 을 확인하지 못했습니다." }
  Write-Step "완료: windows_exporter $now (서비스 실행 중, http://localhost:$ListenPort/metrics)$(if ($p.ExitCode -eq 3010) { ' (재부팅 필요)' })"
} finally {
  Remove-Item -Recurse -Force $work -ErrorAction SilentlyContinue
}
