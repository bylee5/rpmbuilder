<#
.SYNOPSIS
  dbtop(postgresqltop·mssqltop·mysqltop·mongodbtop·oracletop)의 Windows MSI 를 GitHub 릴리스에서 받아 검증하고 사내 저장소 디렉터리에 넣는다.

.DESCRIPTION
  - 원본: https://github.com/bylee5/dbtop 릴리스의 <도구>-<버전>-x64.msi (다섯 도구가 같은 버전으로 함께 릴리스)
  - 버전을 지정하지 않으면 최신 릴리스 하나를 받는다.
  - MSI 에 코드 서명이 없으므로 릴리스의 SHA256SUMS 로 검증하고, MSI 제품 정보(이름·버전·제조사)를 확인한 뒤에만 넣는다.
  - MSI 파일은 바꾸지 않는다. 파일 이름만 사내 규칙으로 정리: mysqltop-0.2.0-x64.msi → mysqltop-0.2.0-x86_64.msi
  - SHA256SUMS, LATEST 를 다시 만든다 (install-dbtop.ps1 이 이 값으로 검증).
  - 공용 함수: windows/msi-lib.ps1

  결과 (S3 의 windows/<저장소> 에 그대로 올림):
    dist/windows/mysqltop0/       mysqltop-<버전>-x86_64.msi, SHA256SUMS, LATEST
    dist/windows/postgresqltop0/  postgresqltop-<버전>-x86_64.msi, ...
    dist/windows/mongodbtop0/     mongodbtop-<버전>-x86_64.msi, ...
    dist/windows/mssqltop0/       mssqltop-<버전>-x86_64.msi, ...
    dist/windows/oracletop0/      oracletop-<버전>-x86_64.msi, ...

.EXAMPLE
  .\windows\fetch-dbtop.ps1                     # 다섯 저장소 모두 최신 릴리스
  .\windows\fetch-dbtop.ps1 mysqltop0           # mysqltop0 만
  .\windows\fetch-dbtop.ps1 all 0.2.0           # 버전 지정
#>
param(
  [ValidateSet('all', 'mysqltop0', 'postgresqltop0', 'mongodbtop0', 'mssqltop0', 'oracletop0')][string]$Repo = 'all',
  [Parameter(ValueFromRemainingArguments = $true)][string[]]$Versions
)
$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$Root = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
. (Join-Path $Root 'windows\msi-lib.ps1')

$Base   = 'https://github.com/bylee5/dbtop/releases/download'
$Major  = '0'
$Suffix = '-x86_64.msi'
$targets = if ($Repo -eq 'all') { @('mysqltop0', 'postgresqltop0', 'mongodbtop0', 'mssqltop0', 'oracletop0') } else { @($Repo) }

$want = @($Versions | Where-Object { $_ })
if ($want.Count -eq 0) {
  Write-Step '최신 릴리스 확인'
  # releases/latest 페이지가 최신 태그 주소로 넘겨 주는 것을 이용 (API 호출 횟수 제한을 받지 않음)
  $resp = Invoke-WebRequest -Uri 'https://github.com/bylee5/dbtop/releases/latest' -UseBasicParsing -Method Head
  $uri = if ($resp.BaseResponse.RequestMessage) { $resp.BaseResponse.RequestMessage.RequestUri } else { $resp.BaseResponse.ResponseUri }
  $v = ([string]$uri) -replace '^.*/tag/v', ''
  if ($v -notmatch "^$Major\.\d+\.\d+$") { throw "최신 릴리스 버전이 메이저 $Major 가 아닙니다: $v" }
  $want = @($v)
  Write-Ok "최신 릴리스: $v"
}

$tmp = Join-Path $env:TEMP "fetch-dbtop-$PID"
New-Item -ItemType Directory -Force $tmp | Out-Null
try {
  foreach ($v in $want) {
    Write-Step "[$v] SHA256SUMS 받기"
    $sumsFile = Join-Path $tmp "SHA256SUMS-$v"
    Invoke-WebRequest "$Base/v$v/SHA256SUMS" -OutFile $sumsFile -UseBasicParsing
    $sums = @{}
    foreach ($l in (Get-Content $sumsFile)) { if ($l -match '^([0-9a-f]{64})\s+\*?(\S+)$') { $sums[$Matches[2]] = $Matches[1] } }

    foreach ($r in $targets) {
      $tool = $r -replace "$Major$", ''
      $src  = "$tool-$v-x64.msi"
      $out  = Join-Path $Root "dist\windows\$r"
      $dest = Join-Path $out "$tool-$v$Suffix"
      New-Item -ItemType Directory -Force $out | Out-Null
      if (-not $sums.ContainsKey($src)) { throw "[$r] SHA256SUMS 에 $src 가 없습니다." }
      if (Test-Path $dest) {
        if ((Get-FileHash $dest -Algorithm SHA256).Hash.ToLower() -eq $sums[$src]) { Write-Ok "[$r] 이미 있음: $(Split-Path $dest -Leaf)"; continue }
        throw "[$r] 같은 이름의 다른 파일이 있습니다 (덮어쓰지 않음): $dest"
      }
      Write-Step "[$r] 다운로드: $src"
      $f = [string](Join-Path $tmp $src)   # COM(MSI) 호출에는 순수 문자열이 필요
      Invoke-WebRequest "$Base/v$v/$src" -OutFile $f -UseBasicParsing
      $hash = (Get-FileHash $f -Algorithm SHA256).Hash.ToLower()
      if ($hash -ne $sums[$src]) { throw "[$r] SHA256 이 다릅니다: $src (기대 $($sums[$src]), 실제 $hash)" }
      Write-Ok "SHA256 일치"
      $name = Get-MsiProperty $f 'ProductName'; $pv = Get-MsiProperty $f 'ProductVersion'; $mf = Get-MsiProperty $f 'Manufacturer'
      if ($name -ne $tool) { throw "[$r] MSI 제품 이름이 다릅니다: $name" }
      if ($pv -ne $v)      { throw "[$r] MSI 제품 버전이 다릅니다: $pv (기대 $v)" }
      if ($mf -ne 'bylee5') { throw "[$r] MSI 제조사가 다릅니다: $mf" }
      Write-Ok "MSI 정보: $name $pv ($mf)"
      Move-Item $f $dest
      Write-Ok "저장: $dest"
    }
  }
} finally {
  Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
}

foreach ($r in $targets) {
  $tool = $r -replace "$Major$", ''
  Update-RepoIndex -Dir (Join-Path $Root "dist\windows\$r") -Prefix "$tool-" -Suffix $Suffix
}
