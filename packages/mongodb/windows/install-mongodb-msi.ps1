<#
.SYNOPSIS
  사내 저장소(S3)에서 mongosh 또는 MongoDB Database Tools MSI 를 받아 설치/업그레이드한다.
  (Windows 서버에서 관리자 권한으로 실행)

.DESCRIPTION
  1) <RepoUrl>/SHA256SUMS 와 MSI 를 받는다 (버전 미지정 시 <RepoUrl>/LATEST)
  2) SHA256 과 MongoDB 코드 서명(Authenticode)을 확인한다. 하나라도 다르면 설치하지 않는다.
  3) msiexec 로 조용히, 모든 사용자용(ALLUSERS=1)으로 설치한다.
     이미 설치되어 있으면 같은 명령으로 업그레이드된다 (낮은 버전으로 내리는 것은 MSI 가 막는다).
  4) 명령어 경로를 시스템 PATH 에 넣는다.
       mongosh          : C:\Program Files\mongosh                 (MSI 가 직접 추가)
       mongodb-tools    : C:\Program Files\MongoDB\Tools\100\bin   (MSI 가 추가하지 않아 이 스크립트가 추가)
     새로 연 콘솔부터 적용된다.

.EXAMPLE
  .\install-mongodb-msi.ps1 -Repo mongosh2         -RepoUrl https://<버킷>.s3.<리전>.amazonaws.com/windows/mongosh2
  .\install-mongodb-msi.ps1 -Repo mongodb-tools100 -RepoUrl https://<버킷>.s3.<리전>.amazonaws.com/windows/mongodb-tools100
  .\install-mongodb-msi.ps1 -Repo mongosh2 -RepoUrl ... -Version 2.14.3
  .\install-mongodb-msi.ps1 -Repo mongosh2 -RepoUrl D:\repo\windows\mongosh2 -DownloadOnly   # 받기·검증만
#>
param(
  [Parameter(Mandatory = $true)][ValidateSet('mongosh2', 'mongodb-tools100')][string]$Repo,
  [Parameter(Mandatory = $true)][string]$RepoUrl,       # https 주소 또는 로컬/공유 폴더
  [string]$Version,
  [string]$LogDir = $env:TEMP,
  [switch]$DownloadOnly                                  # 받기와 검증만 하고 설치하지 않음
)
$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$SignerRe = '(^|, )O="?MongoDB, Inc\.?"?(,|$)'
$Cfg = @{
  'mongosh2'         = @{ Prefix = 'mongosh-';       Product = 'MongoDB Shell';     Exe = 'C:\Program Files\mongosh\mongosh.exe';                  AddPath = $null }
  'mongodb-tools100' = @{ Prefix = 'mongodb-tools-'; Product = 'MongoDB Tools 100'; Exe = 'C:\Program Files\MongoDB\Tools\100\bin\mongodump.exe'; AddPath = 'C:\Program Files\MongoDB\Tools\100\bin' }
}[$Repo]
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
# 설치된 버전 (제품 이름으로 Uninstall 레지스트리 검색, 모든 사용자/현재 사용자)
function Get-InstalledVersion {
  $keys = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
          'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*',
          'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*'
  $e = Get-ItemProperty $keys -ErrorAction SilentlyContinue | Where-Object { $_.DisplayName -eq $Cfg.Product } |
    Sort-Object { [version]$_.DisplayVersion } | Select-Object -Last 1
  if ($e) { $e.DisplayVersion } else { '' }
}

if (-not $DownloadOnly) {
  $admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
  if (-not $admin) { throw '관리자 권한으로 실행하세요.' }
}

# ---------- 설치할 버전 ----------
if (-not $Version) { $Version = (Get-RepoText 'LATEST').Trim() }
$name = "$($Cfg.Prefix)$Version-x86_64.msi"
$installed = Get-InstalledVersion
Write-Step "$($Cfg.Product): 설치 대상 $Version (현재: $(if ($installed) { $installed } else { '없음' }))"
if ($installed -eq $Version -and -not $DownloadOnly) { Write-Host '    이미 같은 버전이 설치되어 있습니다.'; exit 0 }

# ---------- 다운로드 + 검증 ----------
$work = Join-Path $env:TEMP "mongodb-msi-$PID"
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
  $sig = Get-AuthenticodeSignature -FilePath $msi
  if ($sig.Status -ne 'Valid' -or $sig.SignerCertificate.Subject -notmatch $SignerRe) {
    throw "MongoDB 코드 서명이 확인되지 않습니다: $($sig.Status) $($sig.SignerCertificate.Subject)"
  }
  Write-Host '    [OK] MongoDB 코드 서명 유효'
  if ($DownloadOnly) { Write-Step "받기·검증 완료 (-DownloadOnly: 설치하지 않음)"; return }

  # ---------- 설치 / 업그레이드 ----------
  $log = Join-Path $LogDir "$($Cfg.Prefix)$Version-install.log"
  # ALLUSERS=1 MSIINSTALLPERUSER="": mongosh MSI 의 기본값(사용자별 설치) 대신 모든 사용자용으로 설치
  $msiArgs = @('/i', "`"$msi`"", '/qn', '/norestart', 'ALLUSERS=1', 'MSIINSTALLPERUSER=""', '/l*v', "`"$log`"")
  Write-Step "msiexec 실행 (로그: $log)"
  $p = Start-Process msiexec.exe -ArgumentList $msiArgs -Wait -PassThru
  # 0: 성공, 3010: 성공(재부팅 필요)
  if ($p.ExitCode -notin 0, 3010) { throw "설치 실패 (msiexec 종료 코드 $($p.ExitCode)). 로그 확인: $log" }

  $now = Get-InstalledVersion
  if ($now -ne $Version) { throw "설치 후 버전이 다릅니다: $now (기대: $Version)" }
  if (-not (Test-Path $Cfg.Exe)) { throw "설치 후 실행 파일이 없습니다: $($Cfg.Exe)" }

  # ---------- 시스템 PATH ----------
  if ($Cfg.AddPath) {
    $mp = [Environment]::GetEnvironmentVariable('Path', 'Machine')
    if (($mp -split ';' | ForEach-Object { $_.TrimEnd('\') }) -notcontains $Cfg.AddPath) {
      [Environment]::SetEnvironmentVariable('Path', ($mp.TrimEnd(';') + ';' + $Cfg.AddPath), 'Machine')
      Write-Host "    시스템 PATH 에 추가: $($Cfg.AddPath) (새 콘솔부터 적용)"
    }
  }
  Write-Step "완료: $($Cfg.Product) $now$(if ($p.ExitCode -eq 3010) { ' (재부팅 필요)' })"
  & $Cfg.Exe --version
} finally {
  Remove-Item -Recurse -Force $work -ErrorAction SilentlyContinue
}
