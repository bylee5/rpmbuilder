#!/usr/bin/env bash
# =============================================================================
# auto/publish-s3.sh : RPM 서명 → S3 YUM 저장소(prod) 업로드
#
# 사용법:
#   auto/publish-s3.sh key                         공개키를 s3://<버킷>/keys/ 에 올림
#   auto/publish-s3.sh push <저장소 ID> <rpm>...    새 RPM 을 서명해서 올림 (S3 에 같은 파일이 있으면 중단)
#   auto/publish-s3.sh bootstrap <저장소 ID> [폴더] 폴더(기본 dist/<os>/<저장소 ID>)의 RPM 중
#                                                  S3 에 없는 것만 서명해서 올림 (처음 한 번 수동으로)
#   auto/publish-s3.sh repofile <저장소 ID>         .repo 파일만 다시 올림
#   TARGET_OS=<os> auto/publish-s3.sh oss <저장소 ID>...   S3 저장소를 Alibaba OSS 에 다시 올림 (OSS_OS 의 OS 만, 처음 한 번)
#   auto/publish-s3.sh release [저장소 ID...]       저장소 등록 패키지 dba-release 를 만들어 올림
#                                                  (기본: S3 에 있는 저장소 전부. 새 저장소를 올린 뒤 실행)
#   auto/publish-s3.sh windows <저장소 ID> [폴더]   Windows 배포물(dist/windows/<저장소 ID>: MSI 또는 zip)을
#                                                  s3://<버킷>/windows/<저장소 ID>/ 에 올림 (아래 참고)
#
# windows: SHA256SUMS 로 로컬 파일을 확인한 뒤 S3 에 없는 파일만 올리고(같은 이름의 다른 파일이면 중단),
#   SHA256SUMS → LATEST 순서로 올린다. 서버용 설치 스크립트(install-*.ps1)도 같은 폴더에 올린다 (항상 최신으로 교체).
#   서버: iwr <BASE_URL>/windows/<저장소 ID>/<설치 스크립트> -OutFile x.ps1; .\x.ps1 -RepoUrl <BASE_URL>/windows/<저장소 ID> ...
#
# 올리는 순서 (yum 이 반쯤 갱신된 저장소를 읽지 않도록):
#   1) RPM  2) repodata 의 데이터 파일  3) repomd.xml  4) repomd.xml.asc  5) repos/<저장소 ID>.repo
#   옛 repodata 파일은 2일이 지나면 지움 (메타데이터를 캐시한 클라이언트 보호). RPM 은 지우지 않음.
#
# S3 구조:  s3://<버킷>/yum/<os>/<arch>/<저장소 ID>/   RPM + repodata/
#           s3://<버킷>/repos/<os>/<저장소 ID>.repo, repos/<os>/dba-release.rpm   기본 OS(al2023) 밖의 OS
#           s3://<버킷>/keys/RPM-GPG-KEY-DBA
#           s3://<버킷>/repos/<저장소 ID>.repo
#           s3://<버킷>/repos/dba-release.rpm   최신 dba-release (서버: yum install <BASE_URL>/repos/dba-release.rpm)
# OSS:      OSS_OS(기본 alinux4) 의 저장소는 S3 에 올린 뒤 같은 경로로 oss://<OSS_BUCKET>/ 에도 올림
#           (yum/, keys/, repos/<os>/). 그 OS 의 .repo·dba-release 는 OSS 주소(OSS_BASE_URL)를 가리킴
# 설정: /etc/dba-repo/auto.conf (auto/auto.conf.example 참고)
# =============================================================================
set -euo pipefail
. "$(dirname "$0")/lib.sh"

need=(aws rpmsign createrepo_c gpg rpm)
[ "${1:-}" = windows ] && need=(aws sha256sum)     # Windows 배포물은 서명·repodata 가 없음
oss_enabled && [ "${1:-}" != windows ] && need+=("$OSSUTIL")   # OSS 사본 (lib.sh 의 OSS_*)
for c in "${need[@]}"; do
  command -v "$c" >/dev/null || die "$c 가 필요합니다 (README 의 서버 준비 참고)"
done

# ---------- S3 저장소를 로컬 사본으로 받기 (RPM 포함, 지우지 않음) ----------
pull() {  # pull <저장소 ID>
  mkdir -p "$MIRROR_DIR/$1"
  aws s3 sync "$S3_YUM/$1/" "$MIRROR_DIR/$1/" --only-show-errors
}

s3_exists() { aws s3api head-object --bucket "$BUCKET" --key "$1" >/dev/null 2>&1; }

# ---------- 서명 ----------
sign_rpms() {  # sign_rpms <rpm>...  (rpm --import 한 공개키로 서명 확인까지)
  rpmsign --addsign --define "_gpg_name $GPG_NAME" "$@" >/dev/null
  local f
  for f in "$@"; do
    rpm -K "$f" | grep -q 'signatures OK' || die "서명 확인 실패: $f ($(rpm -K "$f"))"
  done
}

# ---------- Alibaba Cloud OSS 사본 (OSS_OS 의 저장소만, lib.sh 참고) ----------
# ossutil 2.x 문법. 자격 증명은 $OSSUTIL_CONFIG (AccessKey, 0600)
oss() { "$OSSUTIL" -c "$OSSUTIL_CONFIG" -e "$OSS_ENDPOINT" --region "$OSS_REGION" "$@"; }
oss_put() {  # oss_put <로컬 파일> <OSS 키> [no-cache]
  local opt=(); [ "${3:-}" = no-cache ] && opt=(--cache-control no-cache)
  oss cp -f "$1" "oss://$OSS_BUCKET/$2" ${opt[@]+"${opt[@]}"} >/dev/null || die "OSS 업로드 실패: oss://$OSS_BUCKET/$2"
}
oss_put_key() {  # 서명 공개키 (.repo 의 gpgkey 가 OSS 주소를 가리킴)
  local t; t="$(mktemp)"; gpg --export --armor "$GPG_NAME" > "$t"
  [ -s "$t" ] || die "공개키 없음: $GPG_NAME"
  oss_put "$t" "keys/$GPG_KEY_FILE_NAME" no-cache; rm -f "$t"
}
# S3 에 올린 저장소 사본(MIRROR_DIR)을 OSS 에 같은 순서로 올림: RPM(없는 것만) → repodata 데이터 → repomd.xml → .asc
oss_sync_repo() {  # oss_sync_repo <저장소 ID>
  local repo="$1" pre="yum/$TARGET_OS/$ARCH/$1" f have n=0
  log "OSS 사본: oss://$OSS_BUCKET/$pre/"
  have="$(oss ls -s "oss://$OSS_BUCKET/$pre/" 2>/dev/null | sed -n 's|.*/||p')" || true
  for f in "$MIRROR_DIR/$repo"/*.rpm; do
    [ -f "$f" ] || continue
    grep -qxF "$(basename "$f")" <<<"$have" && continue
    oss_put "$f" "$pre/$(basename "$f")"; n=$((n+1))
  done
  for f in "$MIRROR_DIR/$repo/repodata/"*; do
    case "$(basename "$f")" in repomd.xml|repomd.xml.asc) continue ;; esac
    grep -qxF "$(basename "$f")" <<<"$have" && continue
    oss_put "$f" "$pre/repodata/$(basename "$f")"
  done
  oss_put "$MIRROR_DIR/$repo/repodata/repomd.xml"     "$pre/repodata/repomd.xml" no-cache
  oss_put "$MIRROR_DIR/$repo/repodata/repomd.xml.asc" "$pre/repodata/repomd.xml.asc" no-cache
  log "    RPM ${n}개 + repodata"
}

# ---------- .repo 파일 ----------
# 클라이언트 주소: OSS 를 쓰는 OS 는 OSS, 아니면 S3 (CLIENT_BASE_URL). 파일 위치: $REPOS_PREFIX/<저장소 ID>.repo
repo_file() {  # repo_file <저장소 ID>
  cat <<EOF
# $1 : 사내 DBA 패키지 저장소 ($TARGET_OS/$ARCH)
#   설치: curl -o /etc/yum.repos.d/$1.repo $CLIENT_BASE_URL/$REPOS_PREFIX/$1.repo
[$1]
name=DBA $1 ($TARGET_OS $ARCH)
baseurl=$CLIENT_BASE_URL/yum/$TARGET_OS/$ARCH/$1/
enabled=1
gpgcheck=1
gpgkey=$CLIENT_BASE_URL/keys/$GPG_KEY_FILE_NAME
metadata_expire=1h
EOF
}
upload_repofile() {
  local t; t="$(mktemp)"
  repo_file "$1" > "$t"
  aws s3 cp "$t" "s3://$BUCKET/$REPOS_PREFIX/$1.repo" --only-show-errors --content-type text/plain --cache-control no-cache
  oss_enabled && oss_put "$t" "$REPOS_PREFIX/$1.repo" no-cache
  rm -f "$t"
}

# ---------- 옛 repodata 정리: 현재 repomd.xml 이 가리키지 않고 2일 지난 파일 ----------
prune_repodata() {  # prune_repodata <저장소 ID>
  local keep cutoff key mod
  keep="$(ls "$MIRROR_DIR/$1/repodata/")"
  cutoff="$(date -u -d '2 days ago' +%Y-%m-%dT%H:%M:%S)"
  aws s3api list-objects-v2 --bucket "$BUCKET" --prefix "yum/$TARGET_OS/$ARCH/$1/repodata/" \
      --query 'Contents[].[Key,LastModified]' --output text 2>/dev/null \
    | while read -r key mod; do
        [ -n "$key" ] && [ "$key" != None ] || continue
        grep -qxF "$(basename "$key")" <<<"$keep" && continue
        [[ "${mod:0:19}" < "$cutoff" ]] || continue
        log "    옛 repodata 삭제: $key"
        aws s3 rm "s3://$BUCKET/$key" --only-show-errors
      done
}

# ---------- 업로드 ----------
publish() {  # publish <저장소 ID> <skip|fail: S3 에 이미 있을 때> <rpm>...
  local repo="$1" on_exist="$2"; shift 2
  local f name new=() stage
  pull "$repo"
  stage="$STATE_DIR/stage/$repo"; rm -rf "$stage"; mkdir -p "$stage"
  for f in "$@"; do
    name="$(basename "$f")"
    if s3_exists "yum/$TARGET_OS/$ARCH/$repo/$name"; then
      [ "$on_exist" = skip ] && { log "    이미 있음: $name"; continue; }
      die "S3 에 이미 있습니다 (덮어쓰지 않음): $name"
    fi
    cp "$f" "$stage/"; new+=("$stage/$name")
  done
  if [ "${#new[@]}" -eq 0 ]; then log "올릴 RPM 없음: $repo"; rm -rf "$stage"; return 0; fi

  log "서명: ${#new[@]}개"
  sign_rpms "${new[@]}"
  cp "${new[@]}" "$MIRROR_DIR/$repo/"

  log "저장소 목록 갱신: $repo"
  createrepo_c --update -q "$MIRROR_DIR/$repo"
  rm -f "$MIRROR_DIR/$repo/repodata/repomd.xml.asc"
  gpg --batch --yes --local-user "$GPG_NAME" --detach-sign --armor "$MIRROR_DIR/$repo/repodata/repomd.xml"

  log "업로드: $S3_YUM/$repo/"
  for f in "${new[@]}"; do
    aws s3 cp "$f" "$S3_YUM/$repo/$(basename "$f")" --only-show-errors
    log "    $(basename "$f")"
  done
  aws s3 sync "$MIRROR_DIR/$repo/repodata/" "$S3_YUM/$repo/repodata/" --only-show-errors \
    --exclude 'repomd.xml' --exclude 'repomd.xml.asc'
  aws s3 cp "$MIRROR_DIR/$repo/repodata/repomd.xml" "$S3_YUM/$repo/repodata/repomd.xml" \
    --only-show-errors --cache-control no-cache
  aws s3 cp "$MIRROR_DIR/$repo/repodata/repomd.xml.asc" "$S3_YUM/$repo/repodata/repomd.xml.asc" \
    --only-show-errors --cache-control no-cache
  if oss_enabled; then oss_put_key; oss_sync_repo "$repo"; fi
  upload_repofile "$repo"
  prune_repodata "$repo"
  rm -rf "$stage"
  log "완료: $repo (${#new[@]}개)"
}

# ---------- Windows 배포물 ----------
# 저장소별 서버 설치 스크립트 (S3 의 같은 폴더에 함께 올림)
win_installer() {
  case "$1" in
    datadog-agent7)                                     echo packages/datadog/windows/install-datadog-agent.ps1 ;;
    mongosh2|mongodb-tools100)                          echo packages/mongodb/windows/install-mongodb-msi.ps1 ;;
    mysqltop0|postgresqltop0|mongodbtop0|mssqltop0|oracletop0) echo windows/install-dbtop.ps1 ;;
    windows-exporter0)                                  echo packages/prometheus/windows/install-windows-exporter.ps1 ;;
    sql-exporter0)                                      echo packages/prometheus/windows/install-sql-exporter.ps1 ;;
  esac
}
publish_windows() {  # publish_windows <저장소 ID> <폴더>
  local repo="$1" dir="$2" prefix="windows/$1" name sum cur n=0 inst
  [ -f "$dir/SHA256SUMS" ] && [ -f "$dir/LATEST" ] || die "SHA256SUMS / LATEST 없음: $dir"
  log "로컬 파일 확인 (SHA256SUMS): $dir"
  (cd "$dir" && sha256sum -c --quiet SHA256SUMS) || die "SHA256SUMS 와 다른 파일이 있습니다: $dir"
  grep -qF -- "-$(cat "$dir/LATEST")" "$dir/SHA256SUMS" || die "LATEST($(cat "$dir/LATEST")) 가 SHA256SUMS 에 없습니다"
  while read -r sum name; do
    [ -n "$name" ] || continue
    # 올릴 때 sha256 을 메타데이터로 남겨 두고, 다음에 같은 이름이면 그 값으로 비교
    cur="$(aws s3api head-object --bucket "$BUCKET" --key "$prefix/$name" --query 'Metadata.sha256' --output text 2>/dev/null || true)"
    if [ -n "$cur" ]; then
      [ "$cur" = "$sum" ] && { log "    이미 있음: $name"; continue; }
      [ "$cur" = None ] && { log "    이미 있음 (sha256 기록 없음, 비교 생략): $name"; continue; }
      die "S3 에 같은 이름의 다른 파일이 있습니다 (덮어쓰지 않음): $prefix/$name"
    fi
    aws s3 cp "$dir/$name" "s3://$BUCKET/$prefix/$name" --only-show-errors --metadata "sha256=$sum"
    log "    업로드: $name"; n=$((n+1))
  done < "$dir/SHA256SUMS"
  aws s3 cp "$dir/SHA256SUMS" "s3://$BUCKET/$prefix/SHA256SUMS" --only-show-errors --content-type text/plain --cache-control no-cache
  aws s3 cp "$dir/LATEST"     "s3://$BUCKET/$prefix/LATEST"     --only-show-errors --content-type text/plain --cache-control no-cache
  inst="$(win_installer "$repo")"
  if [ -n "$inst" ]; then
    aws s3 cp "$ROOT_DIR/$inst" "s3://$BUCKET/$prefix/$(basename "$inst")" --only-show-errors \
      --content-type text/plain --cache-control no-cache
    log "    설치 스크립트: $(basename "$inst")"
  fi
  log "완료: s3://$BUCKET/$prefix/ (새 파일 ${n}개, LATEST = $(cat "$dir/LATEST"))"
}

cmd="${1:-}"; shift || true
case "$cmd" in
  key)
    t="$(mktemp)"; gpg --export --armor "$GPG_NAME" > "$t"
    [ -s "$t" ] || die "공개키 없음: $GPG_NAME (auto/gpg-init.sh 먼저 실행)"
    aws s3 cp "$t" "s3://$BUCKET/keys/$GPG_KEY_FILE_NAME" --only-show-errors --content-type text/plain
    [ -n "$OSS_BUCKET" ] && oss_put "$t" "keys/$GPG_KEY_FILE_NAME" no-cache
    rm -f "$t"; log "공개키 업로드: s3://$BUCKET/keys/$GPG_KEY_FILE_NAME" ;;
  push)
    [ $# -ge 2 ] || die "사용법: $0 push <저장소 ID> <rpm>..."
    repo="$1"; shift; publish "$repo" fail "$@" ;;
  bootstrap)
    [ $# -ge 1 ] || die "사용법: $0 bootstrap <저장소 ID> [폴더]"
    dir="${2:-$ROOT_DIR/dist/$TARGET_OS/$1}"
    shopt -s nullglob; rpms=("$dir"/*.rpm); shopt -u nullglob
    [ "${#rpms[@]}" -gt 0 ] || die "RPM 없음: $dir"
    publish "$1" skip "${rpms[@]}"
    [ "$1" = dba-release ] || log "새 저장소라면 dba-release 도 갱신: $0 release" ;;
  oss)
    # S3 저장소를 OSS 에 다시 올림 (처음 한 번, 또는 OSS 사본을 맞출 때). OSS_OS 의 OS 만
    [ $# -ge 1 ] || die "사용법: TARGET_OS=<os> $0 oss <저장소 ID>..."
    oss_enabled || die "OSS 대상이 아닙니다: TARGET_OS=$TARGET_OS (OSS_BUCKET, OSS_OS 확인)"
    oss_put_key
    for r in "$@"; do pull "$r"; oss_sync_repo "$r"; upload_repofile "$r"; done ;;
  repofile)
    [ $# -ge 1 ] || die "사용법: $0 repofile <저장소 ID>"
    upload_repofile "$1" ;;
  windows)
    [ $# -ge 1 ] || die "사용법: $0 windows <저장소 ID> [폴더]"
    publish_windows "$1" "${2:-$ROOT_DIR/dist/windows/$1}" ;;
  release)
    # 대상: 지정한 저장소, 없으면 S3 에서 repodata/repomd.xml 이 있는 저장소 전부
    if [ $# -gt 0 ]; then repos=("$@"); else
      repos=()
      for r in $(aws s3 ls "$S3_YUM/" | awk '$1=="PRE" {sub("/$","",$2); print $2}'); do
        [ "$r" = dba-release ] && continue
        s3_exists "yum/$TARGET_OS/$ARCH/$r/repodata/repomd.xml" && repos+=("$r")
      done
    fi
    [ "${#repos[@]}" -gt 0 ] || die "S3 에 저장소가 없습니다: $S3_YUM/"
    # 버전 = 오늘 날짜, 같은 날 다시 만들면 Release +1
    ver="$(date +%Y%m%d)"; rel=1
    while s3_exists "yum/$TARGET_OS/$ARCH/dba-release/dba-release-$ver-$rel.DBA.noarch.rpm"; do rel=$((rel+1)); done
    key="$(mktemp)"; gpg --export --armor "$GPG_NAME" > "$key"
    [ -s "$key" ] || die "공개키 없음: $GPG_NAME (auto/gpg-init.sh 먼저 실행)"
    log "dba-release $ver-$rel: 저장소 ${#repos[@]}개"
    rpm="$(KEY_FILE="$key" APP_VER="$ver" REL="$rel" OUT_DIR="$STATE_DIR/release-build"            bash "$AUTO_DIR/build-release.sh" "${repos[@]}" | tail -1)"
    rm -f "$key"
    [ -f "$rpm" ] || die "dba-release 빌드 실패"
    publish dba-release fail "$rpm"
    # 버전 없는 고정 주소 (처음 설치용)
    aws s3 cp "$MIRROR_DIR/dba-release/$(basename "$rpm")" "s3://$BUCKET/$REPOS_PREFIX/dba-release.rpm"       --only-show-errors --cache-control no-cache --content-type application/x-rpm
    oss_enabled && oss_put "$MIRROR_DIR/dba-release/$(basename "$rpm")" "$REPOS_PREFIX/dba-release.rpm" no-cache
    log "설치: yum install $CLIENT_BASE_URL/$REPOS_PREFIX/dba-release.rpm" ;;
  *) awk 'NR>=3 && /^# =+$/ {exit} NR>=3 {sub(/^# ?/, ""); print}' "$0"; exit 1 ;;
esac
