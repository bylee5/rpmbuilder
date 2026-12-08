<#
.SYNOPSIS
  사내 저장소(S3)에서 sql_exporter Windows zip 을 받아 설치/업그레이드하고 Windows 서비스로 등록한다.
  (Windows 서버에서 관리자 권한으로 실행)

.DESCRIPTION
  1) <RepoUrl>/SHA256SUMS 와 zip 을 받는다 (버전 미지정 시 <RepoUrl>/LATEST). SHA256 이 다르면 설치하지 않는다.
  2) 프로그램: <Prefix>\sql_exporter\<버전>\sql_exporter.exe  (버전별 폴더, 이전 버전은 남겨 둠 → 되돌리기 쉬움)
  3) 설정    : <ConfigDir>\sql_exporter.yml, mssql_standard.collector.yml
               처음 설치할 때만 벤더 기본 파일을 복사한다 (이후 업그레이드에서 덮어쓰지 않음).
               접속 비밀번호가 들어가므로 폴더 권한을 Administrators, SYSTEM 만 읽을 수 있게 제한한다.
  4) 서비스  : sql_exporter (자동 시작, LocalSystem). 이미 있으면 새 버전 경로로 바꾸고,
               실행 중이었으면 재시작한다. 처음 설치이고 접속 주소가 벤더 예시 그대로면 시작하지 않는다.
               (sql_exporter 는 Windows 서비스로 직접 동작함)

  처음 설치 후:
    notepad C:\ProgramData\DBA\sql_exporter\sql_exporter.yml     (data_source_name 수정)
    Start-Service sql_exporter
    Invoke-WebRequest http://localhost:9399/metrics -UseBasicParsing | Select-Object -Expand Content
    (PowerShell 에서 sql_exporter 옵션은 '-config.check' 처럼 따옴표로 감쌀 것: 점이 있으면 인수가 둘로 나뉨)

.EXAMPLE
  .\install-sql-exporter.ps1 -RepoUrl https://<버킷>.s3.<리전>.amazonaws.com/windows/sql-exporter0
  .\install-sql-exporter.ps1 -RepoUrl ... -Version 0.25.0 -ListenPort 9399
  .\install-sql-exporter.ps1 -RepoUrl D:\repo\windows\sql-exporter0 -DownloadOnly    # 받기·검증만
#>
param(
  [Parameter(Mandatory = $true)][string]$RepoUrl,           # https 주소 또는 로컬/공유 폴더
  [string]$Version,
  [string]$Prefix = 'C:\Program Files\DBA',
  [string]$ConfigDir = 'C:\ProgramData\DBA\sql_exporter',
  [int]$ListenPort = 9399,
  [string]$ServiceName = 'sql_exporter',
  [switch]$DownloadOnly
)
$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$RepoUrl = $RepoUrl.TrimEnd('/', '\')
$IsLocal = Test-Path -LiteralPath $RepoUrl -PathType Container
$ExampleHost = 'dbserver1.example.com'      # 벤더 기본 설정의 예시 접속 주소

function Write-Step($m) { Write-Host "==> $m" -ForegroundColor Cyan }
function Write-Ok($m)   { Write-Host "    [OK] $m" -ForegroundColor Green }
function Get-RepoText($name) {
  if ($IsLocal) { return [IO.File]::ReadAllText((Join-Path $RepoUrl $name)) }
  $c = (Invoke-WebRequest "$RepoUrl/$name" -UseBasicParsing).Content
  if ($c -is [byte[]]) { $c = [Text.Encoding]::UTF8.GetString($c) }
  return $c
}
function Save-RepoFile($name, $dest) {
  if ($IsLocal) { Copy-Item -LiteralPath (Join-Path $RepoUrl $name) $dest } else { Invoke-WebRequest "$RepoUrl/$name" -OutFile $dest -UseBasicParsing }
}

if (-not $DownloadOnly) {
  $admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
  if (-not $admin) { throw '관리자 권한으로 실행하세요.' }
}

# ---------- 설치할 버전 ----------
if (-not $Version) { $Version = (Get-RepoText 'LATEST').Trim() }
$name = "sql-exporter-$Version-x86_64.zip"
$AppDir = Join-Path $Prefix "sql_exporter\$Version"
$Exe = Join-Path $AppDir 'sql_exporter.exe'
$Conf = Join-Path $ConfigDir 'sql_exporter.yml'
$svc = Get-Service $ServiceName -ErrorAction SilentlyContinue
Write-Step "sql_exporter: 설치 대상 $Version (서비스: $(if ($svc) { "$($svc.Status)" } else { '없음' }))"

$work = Join-Path $env:TEMP "sql-exporter-$PID"
New-Item -ItemType Directory -Force $work | Out-Null
try {
  # ---------- 다운로드 + 검증 ----------
  Write-Step "다운로드: $RepoUrl/$name"
  $sums = Get-RepoText 'SHA256SUMS'
  $expect = ($sums -split "`n" | Where-Object { $_ -match "\s$([regex]::Escape($name))\s*$" } | ForEach-Object { ($_ -split '\s+')[0] }) | Select-Object -First 1
  if (-not $expect) { throw "SHA256SUMS 에 $name 이 없습니다." }
  $zip = Join-Path $work $name
  Save-RepoFile $name $zip
  $hash = (Get-FileHash $zip -Algorithm SHA256).Hash.ToLower()
  if ($hash -ne $expect.ToLower()) { throw "SHA256 이 다릅니다. 기대 $expect, 실제 $hash" }
  Write-Ok 'SHA256 일치'
  Expand-Archive -LiteralPath $zip -DestinationPath (Join-Path $work 'x')
  $src = (Get-ChildItem (Join-Path $work 'x') -Directory | Select-Object -First 1).FullName
  if (-not (Test-Path (Join-Path $src 'sql_exporter.exe'))) { throw 'zip 에 sql_exporter.exe 가 없습니다.' }
  $v = & (Join-Path $src 'sql_exporter.exe') '-version' 2>&1 | Out-String
  if ($v -notmatch "version $([regex]::Escape($Version))\b") { throw "sql_exporter.exe 버전이 다릅니다: $($v.Trim())" }
  Write-Ok "sql_exporter.exe 버전 $Version"
  if ($DownloadOnly) { Write-Step '받기·검증 완료 (-DownloadOnly: 설치하지 않음)'; return }

  # ---------- 프로그램 (버전별 폴더) ----------
  if (Test-Path $Exe) {
    Write-Ok "프로그램 이미 있음: $AppDir"
  } else {
    New-Item -ItemType Directory -Force $AppDir | Out-Null
    Copy-Item (Join-Path $src '*') $AppDir -Recurse
    Write-Ok "프로그램 설치: $AppDir"
  }

  # ---------- 설정 (처음만 복사, 권한 제한) ----------
  $fresh = -not (Test-Path $Conf)
  New-Item -ItemType Directory -Force $ConfigDir | Out-Null
  & icacls.exe $ConfigDir /inheritance:r /grant:r '*S-1-5-32-544:(OI)(CI)F' '*S-1-5-18:(OI)(CI)F' | Out-Null
  if ($LASTEXITCODE -ne 0) { throw "설정 폴더 권한 설정 실패: $ConfigDir" }
  foreach ($f in 'sql_exporter.yml', 'mssql_standard.collector.yml') {
    $dst = Join-Path $ConfigDir $f
    if (Test-Path $dst) { Write-Ok "설정 유지: $dst" } else { Copy-Item (Join-Path $src $f) $dst; Write-Ok "설정 복사 (벤더 기본값): $dst" }
  }
  $check = & $Exe "-config.file=$Conf" '-config.check' 2>&1 | Out-String
  if ($LASTEXITCODE -ne 0) { throw "설정 확인 실패 (sql_exporter -config.check):`n$check" }
  Write-Ok '설정 확인 (-config.check)'

  # ---------- 서비스 ----------
  $bin = "`"$Exe`" -config.file=`"$Conf`" -web.listen-address=:$ListenPort"
  $wasRunning = $svc -and $svc.Status -eq 'Running'
  if ($svc) {
    if ($wasRunning) { Stop-Service $ServiceName }
    & sc.exe config $ServiceName binPath= $bin start= auto | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "서비스 경로 변경 실패: $ServiceName" }
    Write-Ok "서비스 경로 변경: $bin"
  } else {
    New-Service -Name $ServiceName -BinaryPathName $bin -StartupType Automatic -DisplayName 'Prometheus SQL Exporter' `
      -Description ("Prometheus SQL Exporter (sql_exporter). 설정: $Conf") | Out-Null
    & sc.exe failure $ServiceName reset= 86400 actions= restart/5000/restart/5000/restart/60000 | Out-Null
    Write-Ok "서비스 등록: $ServiceName (자동 시작)"
  }

  $example = (Get-Content $Conf -Raw) -match [regex]::Escape($ExampleHost)
  if ($fresh -and $example) {
    Write-Step "설치 완료 (서비스는 시작하지 않음): 접속 주소를 고친 뒤 Start-Service $ServiceName"
    Write-Host "    notepad $Conf     (target.data_source_name 의 $ExampleHost 를 실제 SQL Server 로)"
    return
  }
  if ($wasRunning -or $fresh -or ((Get-Service $ServiceName).Status -ne 'Running')) {
    Start-Service $ServiceName
    $ok = $false
    for ($i = 0; $i -lt 30 -and -not $ok; $i++) {
      try {
        # /metrics 는 대상 DB 에 접속해야 응답하므로 익스포터 자체 메트릭으로 버전 확인
        $m = (Invoke-WebRequest "http://localhost:$ListenPort/sql_exporter_metrics" -UseBasicParsing -TimeoutSec 5).Content
        if ($m -is [byte[]]) { $m = [Text.Encoding]::UTF8.GetString($m) }
        $ok = $m -match "sql_exporter_build_info\{[^}]*version=`"$([regex]::Escape($Version))`""
      } catch { }
      if (-not $ok) { Start-Sleep 1 }
    }
    if (-not $ok) { throw "http://localhost:$ListenPort/sql_exporter_metrics 에서 버전 $Version 을 확인하지 못했습니다 (이벤트 로그 확인)." }
  }
  Write-Step "완료: sql_exporter $Version (서비스 $ServiceName 실행 중, http://localhost:$ListenPort/metrics)"
  $old = @(Get-ChildItem (Join-Path $Prefix 'sql_exporter') -Directory | Where-Object { $_.Name -ne $Version } | ForEach-Object Name)
  if ($old.Count) { Write-Host "    이전 버전 폴더(되돌릴 때 사용, 필요 없으면 직접 삭제): $($old -join ', ')" }
} finally {
  Remove-Item -Recurse -Force $work -ErrorAction SilentlyContinue
}
