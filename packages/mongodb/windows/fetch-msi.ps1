<#
.SYNOPSIS
  mongosh / MongoDB Database Tools 의 Windows 공식 MSI 를 받아 서명을 검증하고 사내 저장소 디렉터리에 넣는다.

.DESCRIPTION
  - 버전을 지정하지 않으면 최신 2개를 받는다 (GitHub 태그 중 MSI 가 실제로 올라온 버전).
  - MongoDB 코드 서명(Authenticode, O="MongoDB, Inc.")과 MSI 제품 정보(이름/버전)를 확인한 뒤에만 넣는다.
  - MSI 파일은 바꾸지 않는다 (서명 유지). 파일 이름만 사내 규칙(RPM 패키지 이름)으로 정리:
      mongosh-2.14.3-x64.msi                              → mongosh-2.14.3-x86_64.msi
      mongodb-database-tools-windows-x86_64-100.20.1.msi  → mongodb-tools-100.20.1-x86_64.msi
  - SHA256SUMS, LATEST 를 다시 만든다 (install-mongodb-msi.ps1 이 이 값으로 검증).
  - 공용 함수: windows/msi-lib.ps1

  결과 (S3 의 windows/<저장소> 에 그대로 올림):
    dist/windows/mongosh2/          mongosh-<버전>-x86_64.msi, SHA256SUMS, LATEST
    dist/windows/mongodb-tools100/  mongodb-tools-<버전>-x86_64.msi, SHA256SUMS, LATEST

.EXAMPLE
  .\packages\mongodb\windows\fetch-msi.ps1                              # 두 저장소 모두 최신 2개
  .\packages\mongodb\windows\fetch-msi.ps1 mongosh2                     # mongosh2 만
  .\packages\mongodb\windows\fetch-msi.ps1 mongodb-tools100 100.20.1    # 버전 지정
#>
param(
  [ValidateSet('all', 'mongosh2', 'mongodb-tools100')][string]$Repo = 'all',
  [Parameter(ValueFromRemainingArguments = $true)][string[]]$Versions
)
$Root = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..')).Path
. (Join-Path $Root 'windows\msi-lib.ps1')

$SignerRe = '(^|, )O="?MongoDB, Inc\.?"?(,|$)'   # 코드 서명 인증서의 회사 이름 (O=)
$Repos = [ordered]@{
  'mongosh2' = @{
    Major     = '2'
    Tags      = 'https://api.github.com/repos/mongodb-js/mongosh/releases?per_page=50'
    TagField  = 'tag_name'
    Url       = { param($v) "https://downloads.mongodb.com/compass/mongosh-$v-x64.msi" }
    Prefix    = 'mongosh-'
    ProductRe = '^MongoDB Shell$'
  }
  'mongodb-tools100' = @{
    Major     = '100'
    Tags      = 'https://api.github.com/repos/mongodb/mongo-tools/git/matching-refs/tags/100.'
    TagField  = 'ref'
    Url       = { param($v) "https://fastdl.mongodb.org/tools/db/mongodb-database-tools-windows-x86_64-$v.msi" }
    Prefix    = 'mongodb-tools-'
    ProductRe = '^MongoDB Tools 100$'
  }
}
$Suffix = '-x86_64.msi'

# 정식 버전 목록 (rc, beta 제외), 낮은 버전 → 높은 버전
function Get-Versions($cfg) {
  $items = Invoke-RestMethod -Uri $cfg.Tags -UseBasicParsing -Headers @{ 'User-Agent' = 'rpmbuilder' }
  @($items | ForEach-Object { $_.($cfg.TagField) -replace '^(refs/tags/)?v?', '' } |
    Where-Object { $_ -match "^$($cfg.Major)\.\d+\.\d+$" } | Sort-Object -Unique { [version]$_ })
}

$targets = if ($Repo -eq 'all') { @($Repos.Keys) } else { @($Repo) }
if (@($Versions | Where-Object { $_ }).Count -and $targets.Count -gt 1) { throw '버전을 지정할 때는 저장소도 지정하세요 (mongosh2 또는 mongodb-tools100).' }

foreach ($r in $targets) {
  $cfg = $Repos[$r]
  $out = Join-Path $Root "dist\windows\$r"
  New-Item -ItemType Directory -Force $out | Out-Null
  Write-Step "[$r] 받을 버전 확인"
  $want = @($Versions | Where-Object { $_ })
  if ($want.Count -eq 0) {
    # 태그가 먼저 생기고 MSI 는 나중에 올라오므로, 실제로 받을 수 있는 최신 2개를 고른다
    $want = @()
    foreach ($v in ([array](Get-Versions $cfg))[-1..-10]) {
      if (-not $v) { continue }
      if (Test-Url (& $cfg.Url $v)) { $want = @($v) + $want } else { Write-Host "    $v : MSI 없음 (건너뜀)" }
      if ($want.Count -eq 2) { break }
    }
    if ($want.Count -eq 0) { throw "[$r] 받을 수 있는 버전이 없습니다." }
    Write-Ok "최신 $($want.Count)개 자동 선택: $($want -join ', ')"
  }
  foreach ($v in $want) {
    Save-VerifiedMsi -Url (& $cfg.Url $v) -Dest (Join-Path $out "$($cfg.Prefix)$v$Suffix") `
      -Version $v -SignerRe $SignerRe -ProductRe $cfg.ProductRe
  }
  Update-RepoIndex -Dir $out -Prefix $cfg.Prefix -Suffix $Suffix
}
