<#
.SYNOPSIS
  사내 저장소(S3)에서 dbtop 도구(mysqltop·postgresqltop·mongodbtop·mssqltop·oracletop) MSI 를 받아 설치/업그레이드한다.
  (Windows 서버에서 관리자 권한으로 실행)

.DESCRIPTION
  1) <RepoUrl>/SHA256SUMS 와 MSI 를 받는다 (버전 미지정 시 <RepoUrl>/LATEST)
  2) SHA256 을 확인한다 (MSI 에 코드 서명이 없으므로 이 값이 유일한 검증). 다르면 설치하지 않는다.
  3) msiexec 로 조용히 설치한다. 이미 설치되어 있으면 같은 명령으로 업그레이드된다.
       설치 위치: C:\Program Files\<도구>\<도구>.exe  (MSI 가 시스템 PATH 에 추가, 새 콘솔부터 적용)
  4) 예전 Python 판(install-pytool.ps1 로 설치, 0.1.x)이 있으면 지운다.
       C:\Program Files\DBA\bin\<도구>.cmd   (PATH 에서 새 실행 파일보다 앞에 올 수 있어 반드시 지움)
       C:\Program Files\DBA\<도구>\           (버전별 venv)
     남겨 두려면 -KeepPython. 설정 파일(~\.<도구>.ini)은 그대로 쓴다.

.EXAMPLE
  .\install-dbtop.ps1 -Repo mysqltop0 -RepoUrl https://<버킷>.s3.<리전>.amazonaws.com/windows/mysqltop0
  .\install-dbtop.ps1 -Repo mssqltop0 -RepoUrl ... -Version 0.3.0
  .\install-dbtop.ps1 -Repo mysqltop0 -RepoUrl D:\repo\windows\mysqltop0 -DownloadOnly   # 받기·검증만
#>
param(
  [Parameter(Mandatory = $true)][ValidateSet('mysqltop0', 'postgresqltop0', 'mongodbtop0', 'mssqltop0', 'oracletop0')][string]$Repo,
  [Parameter(Mandatory = $true)][string]$RepoUrl,       # https 주소 또는 로컬/공유 폴더
  [string]$Version,
  [string]$LogDir = $env:TEMP,
  [string]$PythonPrefix = (Join-Path $env:ProgramFiles 'DBA'),   # 예전 Python 판 설치 위치 (install-pytool.ps1 의 -Prefix)
  [switch]$KeepPython,                                   # 예전 Python 판을 지우지 않음
  [switch]$DownloadOnly                                  # 받기와 검증만 하고 설치하지 않음
)
$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$Tool = $Repo -replace '0$', ''
$Exe = Join-Path $env:ProgramFiles "$Tool\$Tool.exe"
$RepoUrl = $RepoUrl.TrimEnd('/', '\')
$IsLocal = Test-Path -LiteralPath $RepoUrl -PathType Container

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

# ---------- 받기 + 검증 ----------
if (-not $Version) { $Version = (Get-RepoText 'LATEST').Trim() }
$msiName = "$Tool-$Version-x86_64.msi"
$line = (Get-RepoText 'SHA256SUMS') -split "`n" | Where-Object { $_ -match "^[0-9a-f]{64}\s+$([regex]::Escape($msiName))\s*$" } | Select-Object -First 1
if (-not $line) { throw "SHA256SUMS 에 $msiName 이 없습니다." }
$expect = ($line.Trim() -split '\s+')[0]
$work = Join-Path $env:TEMP "dbtop-$PID"
New-Item -ItemType Directory -Force $work | Out-Null
try {
  Write-Step "다운로드: $RepoUrl/$msiName"
  $msi = Join-Path $work $msiName
  Save-RepoFile $msiName $msi
  $hash = (Get-FileHash $msi -Algorithm SHA256).Hash.ToLower()
  if ($hash -ne $expect) { throw "SHA256 이 다릅니다 (기대 $expect, 실제 $hash). 설치하지 않습니다." }
  Write-Ok "SHA256 일치"
  if ($DownloadOnly) { Copy-Item $msi (Join-Path (Get-Location) $msiName); Write-Ok "받기만 완료: $msiName"; return }

  # ---------- 설치 ----------
  $log = Join-Path $LogDir "$Tool-$Version-install.log"
  Write-Step "설치: msiexec /i $msiName /qn (로그 $log)"
  $p = Start-Process msiexec.exe -ArgumentList @('/i', "`"$msi`"", '/qn', '/norestart', '/l*v', "`"$log`"") -Wait -PassThru
  if ($p.ExitCode -notin 0, 3010) { throw "msiexec 실패 (종료 코드 $($p.ExitCode)). 로그: $log" }
  if (-not (Test-Path $Exe)) { throw "설치 후 실행 파일이 없습니다: $Exe" }
  $out = (& $Exe --version) -join ' '
  if ($out -ne "$Tool $Version") { throw "설치된 버전이 다릅니다: $out (기대 $Tool $Version)" }
  Write-Ok "$out ($Exe)"
} finally {
  Remove-Item -Recurse -Force $work -ErrorAction SilentlyContinue
}

# ---------- 예전 Python 판 정리 ----------
$oldCmd = Join-Path $PythonPrefix "bin\$Tool.cmd"
$oldDir = Join-Path $PythonPrefix $Tool
if ((Test-Path $oldCmd) -or (Test-Path $oldDir)) {
  if ($KeepPython) {
    Write-Host "    예전 Python 판이 남아 있습니다 (-KeepPython): $oldCmd" -ForegroundColor Yellow
    Write-Host "    PATH 에서 $PythonPrefix\bin 이 앞에 있으면 '$Tool' 명령이 예전 판을 실행합니다." -ForegroundColor Yellow
  } else {
    Write-Step "예전 Python 판 삭제: $oldCmd, $oldDir"
    Remove-Item -Force $oldCmd -ErrorAction SilentlyContinue
    Remove-Item -Recurse -Force $oldDir -ErrorAction SilentlyContinue
    Write-Ok "삭제 완료 (설정 파일 ~\.$Tool.ini 는 그대로)"
  }
}
Write-Host "    새 콘솔에서 '$Tool --version' 으로 확인하세요 (PATH 는 새 콘솔부터 적용)."
