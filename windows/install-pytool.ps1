<#
.SYNOPSIS
  사내 저장소(S3)에서 *top 도구(mysqltop, postgresqltop, mongodbtop, mssqltop) Windows 묶음(zip)을 받아
  설치/업데이트한다. (Windows 서버에서 관리자 권한으로 실행, Python 3.9 이상 필요)

.DESCRIPTION
  1) <RepoUrl>/SHA256SUMS 와 zip 을 받는다 (버전 미지정 시 <RepoUrl>/LATEST). SHA256 이 다르면 설치하지 않는다.
  2) 서버의 Python 으로 버전별 venv 를 만들고, zip 안의 휠로만 설치한다 (인터넷 불필요).
       <Prefix>\<도구>\<버전>\         venv (예: C:\Program Files\DBA\mysqltop\0.1.0)
  3) 명령어: <Prefix>\bin\<도구>.cmd 가 현재 버전의 venv 를 실행한다. <Prefix>\bin 을 시스템 PATH 에 한 번 추가.
     (venv 의 Scripts 를 PATH 에 넣지 않음: 그 안의 python.exe/pip.exe 가 시스템 Python 을 가리게 되므로)
  4) 업데이트: 같은 명령으로 새 버전 venv 를 만들고 설치·실행 확인 후 .cmd 를 바꾼다.
     직전 버전 하나는 되돌리기용으로 남기고 그보다 오래된 버전은 지운다. 실패하면 기존 버전을 그대로 쓴다.
  5) 설정 예시: <Prefix>\<도구>\<도구>.ini.example  →  %USERPROFILE%\.<도구>.ini 로 복사해 사용

  Python 찾는 순서: -Python 인자 → py 런처(py -3) → PATH 의 python.exe
  mssqltop 은 Microsoft ODBC Driver for SQL Server 가 서버에 있어야 접속된다.

.EXAMPLE
  .\install-pytool.ps1 -RepoUrl https://<버킷>.s3.<리전>.amazonaws.com/windows/mysqltop0
  .\install-pytool.ps1 -RepoUrl https://<버킷>.s3.<리전>.amazonaws.com/windows/mssqltop0 -Version 0.1.0
  .\install-pytool.ps1 -RepoUrl \\fileserver\repo\windows\postgresqltop0 -Python 'C:\Python312\python.exe'
#>
param(
  [Parameter(Mandatory = $true)][string]$RepoUrl,        # https 주소 또는 로컬/공유 폴더
  [string]$Version,
  [string]$Prefix = (Join-Path $env:ProgramFiles 'DBA'),
  [string]$Python,
  [switch]$NoPath                                         # 시스템 PATH 를 건드리지 않음
)
$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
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
# 외부 명령 실행: 실패하면 출력과 함께 중단
function Invoke-Native([string]$exe, [string[]]$argv) {
  $out = & $exe @argv 2>&1
  if ($LASTEXITCODE -ne 0) { $out | ForEach-Object { Write-Host "      $_" }; throw "실패 ($LASTEXITCODE): $exe $($argv -join ' ')" }
  return $out
}

if (-not $NoPath -or $Prefix.StartsWith($env:ProgramFiles, [StringComparison]::OrdinalIgnoreCase)) {
  $admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
  if (-not $admin) { throw '관리자 권한으로 실행하세요. (또는 -Prefix 를 쓰기 가능한 폴더로, -NoPath 지정)' }
}

# ---------- Python ----------
if (-not $Python) {
  if (Get-Command py.exe -ErrorAction SilentlyContinue) {
    $Python = (& py.exe -3 -c 'import sys; print(sys.executable)' 2>$null)
  }
  if (-not $Python) {
    $c = Get-Command python.exe -ErrorAction SilentlyContinue | Where-Object { $_.Source -notlike '*\WindowsApps\*' } | Select-Object -First 1
    if ($c) { $Python = $c.Source }
  }
}
if (-not $Python -or -not (Test-Path $Python)) { throw 'Python 3.9 이상을 찾지 못했습니다. 설치하거나 -Python 으로 지정하세요.' }
$pyVer = (Invoke-Native $Python @('-c', 'import sys; print("%d.%d" % sys.version_info[:2])')).Trim()

# ---------- 받기 + 검증 ----------
if (-not $Version) { $Version = (Get-RepoText 'LATEST').Trim() }
$sums = Get-RepoText 'SHA256SUMS'
$line = $sums -split "`n" | Where-Object { $_ -match "^[0-9a-f]{64}\s+\S+-$([regex]::Escape($Version))-windows-x86_64\.zip\s*$" } | Select-Object -First 1
if (-not $line) { throw "SHA256SUMS 에 버전 $Version 의 zip 이 없습니다." }
$expect, $zipName = ($line.Trim() -split '\s+')
$work = Join-Path $env:TEMP "pytool-$PID"
New-Item -ItemType Directory -Force $work | Out-Null
try {
  Write-Step "다운로드: $RepoUrl/$zipName"
  $zip = Join-Path $work $zipName
  Save-RepoFile $zipName $zip
  $hash = (Get-FileHash $zip -Algorithm SHA256).Hash.ToLower()
  if ($hash -ne $expect.ToLower()) { throw "SHA256 이 다릅니다. 기대 $expect, 실제 $hash" }
  Write-Ok 'SHA256 일치'
  Expand-Archive -LiteralPath $zip -DestinationPath $work -Force
  $pkgDir = Get-ChildItem $work -Directory | Where-Object { Test-Path (Join-Path $_.FullName 'PACKAGE') } | Select-Object -First 1
  if (-not $pkgDir) { throw 'zip 에 PACKAGE 파일이 없습니다.' }
  $meta = @{}
  Get-Content (Join-Path $pkgDir.FullName 'PACKAGE') | ForEach-Object { $k, $v = $_ -split '=', 2; if ($k) { $meta[$k.Trim()] = "$v".Trim() } }
  $name = $meta.name; $cmd = $meta.command
  if ($meta.version -ne $Version) { throw "zip 의 버전이 다릅니다: $($meta.version) (기대: $Version)" }
  if (($meta.pythons -split '\s+') -notcontains $pyVer) {
    throw "Python $pyVer 용 휠이 없습니다 ($Python). 지원: $($meta.pythons). -Python 으로 다른 버전을 지정하세요."
  }

  $home_ = Join-Path $Prefix $name
  $dest  = Join-Path $home_ $Version
  $bin   = Join-Path $Prefix 'bin'
  $shim  = Join-Path $bin "$cmd.cmd"
  $cur   = if (Test-Path $shim) { (Select-String -Path $shim -Pattern "\\$([regex]::Escape($name))\\([^\\]+)\\Scripts" | ForEach-Object { $_.Matches[0].Groups[1].Value } | Select-Object -First 1) } else { '' }
  Write-Step "$name : 설치 대상 $Version (현재: $(if ($cur) { $cur } else { '없음' }), Python $pyVer)"
  if ($cur -eq $Version -and (Test-Path (Join-Path $dest "Scripts\$cmd.exe"))) { Write-Host '    이미 같은 버전이 설치되어 있습니다.'; return }

  # ---------- venv + 설치 (새 폴더에 만든 뒤 확인되면 전환) ----------
  if (Test-Path $dest) { Remove-Item -Recurse -Force $dest }     # 이전에 실패한 같은 버전 잔여물
  New-Item -ItemType Directory -Force $home_, $bin | Out-Null
  try {
    Invoke-Native $Python @('-m', 'venv', $dest) | Out-Null
    $vpy = Join-Path $dest 'Scripts\python.exe'
    Invoke-Native $vpy @('-m', 'pip', 'install', '-q', '--disable-pip-version-check', '--no-index',
      '--find-links', (Join-Path $pkgDir.FullName 'wheels'), "$name==$Version", 'windows-curses') | Out-Null
    $exe = Join-Path $dest "Scripts\$cmd.exe"
    $got = (Invoke-Native $exe @('--version') | Out-String).Trim()
    if ($got -notmatch [regex]::Escape($Version)) { throw "설치 후 버전이 다릅니다: $got" }
    Invoke-Native $vpy @('-c', 'import curses') | Out-Null
    Write-Ok "설치: $dest ($got)"
  } catch {
    Remove-Item -Recurse -Force $dest -ErrorAction SilentlyContinue
    throw
  }

  # ---------- 명령어 전환 ----------
  $tmp = "$shim.new"
  [IO.File]::WriteAllText($tmp, "@echo off`r`n`"%~dp0..\$name\$Version\Scripts\$cmd.exe`" %*`r`n", (New-Object Text.ASCIIEncoding))
  Move-Item -Force $tmp $shim
  Write-Ok "명령어: $shim → $name $Version"
  $ex = Join-Path $pkgDir.FullName "$name.ini.example"
  if (Test-Path $ex) { Copy-Item -Force $ex (Join-Path $home_ "$name.ini.example") }

  # 직전 버전 하나만 남기고 정리
  $keep = @($Version) + @($cur | Where-Object { $_ })
  Get-ChildItem $home_ -Directory | Where-Object { $keep -notcontains $_.Name } | ForEach-Object {
    Remove-Item -Recurse -Force $_.FullName -ErrorAction SilentlyContinue
    Write-Host "    이전 버전 정리: $($_.Name)"
  }

  # ---------- 시스템 PATH ----------
  if (-not $NoPath) {
    $mp = [Environment]::GetEnvironmentVariable('Path', 'Machine')
    if (($mp -split ';' | ForEach-Object { $_.TrimEnd('\') }) -notcontains $bin.TrimEnd('\')) {
      [Environment]::SetEnvironmentVariable('Path', ($mp.TrimEnd(';') + ';' + $bin), 'Machine')
      Write-Host "    시스템 PATH 에 추가: $bin (새 콘솔부터 적용)"
    }
  }
  Write-Step "완료: $cmd $Version$(if ($cur) { " (되돌리기: $home_\$cur 가 남아 있음)" })"
  Write-Host "    설정: $home_\$name.ini.example 을 %USERPROFILE%\.$name.ini 로 복사해 서버 목록 작성"
} finally {
  Remove-Item -Recurse -Force $work -ErrorAction SilentlyContinue
}
