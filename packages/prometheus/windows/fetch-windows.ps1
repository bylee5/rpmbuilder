<#
.SYNOPSIS
  windows_exporter MSI / sql_exporter Windows zip 을 GitHub 릴리스에서 받아 검증하고 사내 저장소 디렉터리에 넣는다.

.DESCRIPTION
  - 버전을 지정하지 않으면 최신 2개를 받는다 (GitHub 정식 릴리스 중 파일이 실제로 올라온 버전).
  - 검증: 같은 릴리스의 sha256sums.txt 와 SHA256 이 같아야 한다.
      windows_exporter MSI 는 자체 인증서(CN=windows_exporter Code Signing)로 서명되어 있어
      Windows 가 신뢰하는 서명이 아니므로, Authenticode 대신 체크섬 + MSI 제품 정보(이름/버전)로 확인.
      sql_exporter zip 은 sql_exporter.exe 와 기본 설정 파일이 들어 있는지도 확인.
  - 파일은 바꾸지 않는다. 이름만 사내 규칙(RPM 패키지 이름)으로 정리:
      windows_exporter-0.32.2-amd64.msi       → windows-exporter-0.32.2-x86_64.msi
      sql_exporter-0.25.0.windows-amd64.zip   → sql-exporter-0.25.0-x86_64.zip
  - SHA256SUMS, LATEST 를 다시 만든다 (설치 스크립트가 이 값으로 검증).
  - 공용 함수: windows/msi-lib.ps1

  결과 (S3 의 windows/<저장소> 에 그대로 올림: auto/publish-s3.sh windows <저장소>):
    dist/windows/windows-exporter0/  windows-exporter-<버전>-x86_64.msi, SHA256SUMS, LATEST
    dist/windows/sql-exporter0/      sql-exporter-<버전>-x86_64.zip,     SHA256SUMS, LATEST

.EXAMPLE
  .\packages\prometheus\windows\fetch-windows.ps1                              # 두 저장소 모두 최신 2개
  .\packages\prometheus\windows\fetch-windows.ps1 windows-exporter0            # windows_exporter 만
  .\packages\prometheus\windows\fetch-windows.ps1 sql-exporter0 0.25.0         # 버전 지정
#>
param(
  [ValidateSet('all', 'windows-exporter0', 'sql-exporter0')][string]$Repo = 'all',
  [Parameter(ValueFromRemainingArguments = $true)][string[]]$Versions
)
$Root = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..')).Path
. (Join-Path $Root 'windows\msi-lib.ps1')

$Repos = [ordered]@{
  'windows-exporter0' = @{
    GhRepo = 'prometheus-community/windows_exporter'; Major = '0'; TagV = 'v'
    Asset  = { param($v) "windows_exporter-$v-amd64.msi" }
    Prefix = 'windows-exporter-'; Suffix = '-x86_64.msi'
    ProductRe = '^windows_exporter$'
  }
  'sql-exporter0' = @{
    GhRepo = 'burningalchemist/sql_exporter'; Major = '0'; TagV = ''
    Asset  = { param($v) "sql_exporter-$v.windows-amd64.zip" }
    Prefix = 'sql-exporter-'; Suffix = '-x86_64.zip'
  }
}
$Headers = @{ 'User-Agent' = 'rpmbuilder' }

# 정식 릴리스 버전 목록 (rc 등 제외), 낮은 → 높은
function Get-Versions($cfg) {
  $items = Invoke-RestMethod -Uri "https://api.github.com/repos/$($cfg.GhRepo)/releases?per_page=100" -UseBasicParsing -Headers $Headers
  @($items | Where-Object { -not $_.prerelease -and -not $_.draft } | ForEach-Object { $_.tag_name -replace '^v', '' } |
    Where-Object { $_ -match "^$($cfg.Major)\.\d+\.\d+$" } | Sort-Object -Unique { [version]$_ })
}
function Get-AssetUrl($cfg, $v, $name) { "https://github.com/$($cfg.GhRepo)/releases/download/$($cfg.TagV)$v/$name" }

# zip 안에 필요한 파일이 있는지
function Test-SqlExporterZip($path, $v) {
  Add-Type -AssemblyName System.IO.Compression.FileSystem
  $z = [IO.Compression.ZipFile]::OpenRead($path)
  try { $names = @($z.Entries | ForEach-Object { $_.FullName -replace '^[^/]+/', '' }) } finally { $z.Dispose() }
  foreach ($n in 'sql_exporter.exe', 'sql_exporter.yml', 'mssql_standard.collector.yml') {
    if ($names -notcontains $n) { throw "zip 에 $n 이 없습니다: $path" }
  }
  Write-Ok "zip 내용 확인: sql_exporter.exe, sql_exporter.yml, mssql_standard.collector.yml"
}

function Save-Verified($r, $cfg, $v, $out) {
  $asset = & $cfg.Asset $v
  $dest = Join-Path $out "$($cfg.Prefix)$v$($cfg.Suffix)"
  $tmp = "$dest.part"
  Write-Step (Split-Path $dest -Leaf)
  $url = Get-AssetUrl $cfg $v $asset
  Write-Host "    다운로드: $url"
  Invoke-WebRequest -Uri $url -OutFile $tmp -UseBasicParsing
  try {
    # 1) 벤더 체크섬
    $sums = Invoke-WebRequest -Uri (Get-AssetUrl $cfg $v 'sha256sums.txt') -UseBasicParsing
    $text = if ($sums.Content -is [byte[]]) { [Text.Encoding]::UTF8.GetString($sums.Content) } else { $sums.Content }
    $expect = $text -split "`n" | Where-Object { $_ -match "^\s*([0-9a-fA-F]{64})\s+\*?$([regex]::Escape($asset))\s*$" } |
      ForEach-Object { ($_.Trim() -split '\s+')[0].ToLower() } | Select-Object -First 1
    if (-not $expect) { throw "sha256sums.txt 에 $asset 이 없습니다" }
    $hash = (Get-FileHash $tmp -Algorithm SHA256).Hash.ToLower()
    if ($hash -ne $expect) { throw "SHA256 이 다릅니다: 기대 $expect, 실제 $hash" }
    Write-Ok "SHA256 일치 (릴리스 sha256sums.txt)"

    # 2) 내용 확인
    if ($cfg.ProductRe) {
      $prod = Get-MsiProperty $tmp 'ProductName'; $pver = Get-MsiProperty $tmp 'ProductVersion'
      if ($prod -notmatch $cfg.ProductRe) { throw "MSI 제품 이름이 다릅니다: $prod" }
      if ($pver -notlike "$v.*" -and $pver -ne $v) { throw "MSI 버전이 다릅니다: $pver (기대: $v)" }
      Write-Ok "MSI 제품: $prod $pver"
    } else {
      Test-SqlExporterZip $tmp $v
    }

    # 3) 이미 있으면 같은 파일인지 확인 (배포된 파일을 다른 내용으로 덮어쓰지 않음)
    if (Test-Path $dest) {
      $old = (Get-FileHash $dest -Algorithm SHA256).Hash.ToLower()
      if ($old -ne $hash) { throw "같은 이름의 다른 파일이 이미 있습니다: $dest (확인 후 직접 지우고 다시 실행)" }
      Write-Ok '이미 있음 (같은 파일)'
    } else {
      Move-Item $tmp $dest
      Write-Ok "저장: $dest ($([math]::Round((Get-Item $dest).Length / 1MB)) MB)"
    }
  } finally {
    Remove-Item $tmp -ErrorAction SilentlyContinue
  }
}

$targets = if ($Repo -eq 'all') { @($Repos.Keys) } else { @($Repo) }
if (@($Versions | Where-Object { $_ }).Count -and $targets.Count -gt 1) { throw '버전을 지정할 때는 저장소도 지정하세요 (windows-exporter0 또는 sql-exporter0).' }

foreach ($r in $targets) {
  $cfg = $Repos[$r]
  $out = Join-Path $Root "dist\windows\$r"
  New-Item -ItemType Directory -Force $out | Out-Null
  Write-Step "[$r] 받을 버전 확인"
  $want = @($Versions | Where-Object { $_ })
  if ($want.Count -eq 0) {
    foreach ($v in ([array](Get-Versions $cfg))[-1..-10]) {
      if (-not $v) { continue }
      if (Test-Url (Get-AssetUrl $cfg $v (& $cfg.Asset $v))) { $want = @($v) + $want } else { Write-Host "    $v : 파일 없음 (건너뜀)" }
      if ($want.Count -eq 2) { break }
    }
    if ($want.Count -eq 0) { throw "[$r] 받을 수 있는 버전이 없습니다." }
    Write-Ok "최신 $($want.Count)개 자동 선택: $($want -join ', ')"
  }
  foreach ($v in $want) { Save-Verified $r $cfg $v $out }
  Update-RepoIndex -Dir $out -Prefix $cfg.Prefix -Suffix $cfg.Suffix
}
