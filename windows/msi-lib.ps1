<#
  msi-lib.ps1 : Windows 공식 MSI 를 받아 검증하고 사내 저장소 폴더(dist/windows/<저장소>)에 넣는 공용 함수
  (fetch-msi.ps1 들이 dot-source 해서 사용. Windows PowerShell 5.1 / PowerShell 7 모두 동작)

  Save-VerifiedMsi  : 다운로드 → Authenticode 서명(회사 이름) → MSI 제품 이름/버전 확인 → 저장
                      MSI 파일은 바꾸지 않는다 (서명 유지). 같은 이름의 다른 파일은 덮어쓰지 않는다.
  Update-RepoIndex  : SHA256SUMS, LATEST 다시 만들기 (설치 스크립트가 이 값으로 검증)
#>
$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

function Write-Step($m) { Write-Host "==> $m" -ForegroundColor Cyan }
function Write-Ok($m)   { Write-Host "    [OK] $m" -ForegroundColor Green }

function Get-MsiProperty($path, $name) {
  $installer = New-Object -ComObject WindowsInstaller.Installer
  try {
    $db = $installer.GetType().InvokeMember('OpenDatabase', 'InvokeMethod', $null, $installer, @($path, 0))
    $view = $db.GetType().InvokeMember('OpenView', 'InvokeMethod', $null, $db, @("SELECT Value FROM Property WHERE Property='$name'"))
    $view.GetType().InvokeMember('Execute', 'InvokeMethod', $null, $view, $null) | Out-Null
    $rec = $view.GetType().InvokeMember('Fetch', 'InvokeMethod', $null, $view, $null)
    $val = if ($rec) { $rec.GetType().InvokeMember('StringData', 'GetProperty', $null, $rec, 1) } else { '' }
    $view.GetType().InvokeMember('Close', 'InvokeMethod', $null, $view, $null) | Out-Null
    [Runtime.InteropServices.Marshal]::ReleaseComObject($view) | Out-Null
    [Runtime.InteropServices.Marshal]::ReleaseComObject($db) | Out-Null
    return $val
  } finally {
    [Runtime.InteropServices.Marshal]::ReleaseComObject($installer) | Out-Null
  }
}

# URL 에 파일이 있는지 (HEAD). 태그는 있어도 MSI 가 아직 안 올라온 버전을 거르는 데 사용
function Test-Url($url) {
  try { Invoke-WebRequest -Uri $url -Method Head -UseBasicParsing -TimeoutSec 60 | Out-Null; return $true } catch { return $false }
}

<#
  Save-VerifiedMsi -Url <주소> -Dest <저장 경로> -Version <버전> -SignerRe <서명자 정규식> -ProductRe <제품 이름 정규식>
#>
function Save-VerifiedMsi {
  param([string]$Url, [string]$Dest, [string]$Version, [string]$SignerRe, [string]$ProductRe)
  $tmp = "$Dest.part"
  Write-Step (Split-Path $Dest -Leaf)
  Write-Host "    다운로드: $Url"
  Invoke-WebRequest -Uri $Url -OutFile $tmp -UseBasicParsing

  # 1) 코드 서명: 유효하고 기대한 회사가 서명했는지
  $sig = Get-AuthenticodeSignature -FilePath $tmp
  if ($sig.Status -ne 'Valid') { Remove-Item $tmp; throw "서명이 유효하지 않습니다 ($($sig.Status)): $Url" }
  if ($sig.SignerCertificate.Subject -notmatch $SignerRe) {
    Remove-Item $tmp; throw "서명자가 다릅니다: $($sig.SignerCertificate.Subject)"
  }
  Write-Ok "서명 유효: $($sig.SignerCertificate.GetNameInfo('SimpleName', $false)) (만료 $($sig.SignerCertificate.NotAfter.ToString('yyyy-MM-dd')))"

  # 2) MSI 제품 정보: 이름과 버전이 맞는지
  $prod = Get-MsiProperty $tmp 'ProductName'
  $pver = Get-MsiProperty $tmp 'ProductVersion'
  if ($prod -notmatch $ProductRe) { Remove-Item $tmp; throw "MSI 제품 이름이 다릅니다: $prod" }
  if ($pver -notlike "$Version*") { Remove-Item $tmp; throw "MSI 버전이 다릅니다: $pver (기대: $Version)" }
  Write-Ok "MSI 제품: $prod $pver"

  # 3) 이미 있으면 같은 파일인지 확인 (배포된 파일을 다른 내용으로 덮어쓰지 않음)
  $hash = (Get-FileHash $tmp -Algorithm SHA256).Hash.ToLower()
  if (Test-Path $Dest) {
    $old = (Get-FileHash $Dest -Algorithm SHA256).Hash.ToLower()
    Remove-Item $tmp
    if ($old -ne $hash) { throw "같은 이름의 다른 파일이 이미 있습니다: $Dest (확인 후 직접 지우고 다시 실행)" }
    Write-Ok '이미 있음 (같은 파일)'
  } else {
    Move-Item $tmp $Dest
    Write-Ok "저장: $Dest ($([math]::Round((Get-Item $Dest).Length / 1MB)) MB)"
  }
}

<#
  Update-RepoIndex -Dir <폴더> -Prefix <파일 이름 앞부분> -Suffix <뒷부분>
    예) -Prefix 'mongosh-' -Suffix '-x86_64.msi'  →  mongosh-2.14.3-x86_64.msi 의 버전 = 2.14.3
#>
function Update-RepoIndex {
  param([string]$Dir, [string]$Prefix, [string]$Suffix)
  $re = '^' + [regex]::Escape($Prefix) + '|' + [regex]::Escape($Suffix) + '$'
  $files = @(Get-ChildItem $Dir -Filter "$Prefix*$Suffix" | Sort-Object { [version]($_.Name -replace $re, '') })
  if ($files.Count -eq 0) { throw "파일이 없습니다: $Dir\$Prefix*$Suffix" }
  $lines = $files | ForEach-Object { "{0}  {1}" -f (Get-FileHash $_.FullName -Algorithm SHA256).Hash.ToLower(), $_.Name }
  [IO.File]::WriteAllText((Join-Path $Dir 'SHA256SUMS'), (($lines -join "`n") + "`n"))
  $latest = $files[-1].Name -replace $re, ''
  [IO.File]::WriteAllText((Join-Path $Dir 'LATEST'), "$latest`n")
  Write-Step "SHA256SUMS ($($files.Count) 개), LATEST = $latest"
  $lines | ForEach-Object { Write-Host "    $_" }
}
