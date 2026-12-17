#!/usr/bin/env bash
# =============================================================================
# auto/build-release.sh : 저장소 등록 패키지 dba-release 빌드 (packages/release/dba-release)
#
# 사용법:
#   auto/build-release.sh <저장소 ID>...
#   보통은 auto/publish-s3.sh release 가 S3 에 있는 저장소 목록으로 호출한다.
#
# 환경변수 (기본값은 /etc/dba-repo/auto.conf, auto/lib.sh):
#   CLIENT_BASE_URL  클라이언트가 읽는 저장소 주소 (.repo 의 baseurl). lib.sh 가 정함: BASE_URL(S3), OSS_OS 의 OS 는 OSS_BASE_URL
#   TARGET_OS  al2023
#   ARCH       S3 저장소의 아키텍처 (기본 x86_64). 이 밖의 서버에는 dba-release 가 설치되지 않음
#   KEY_FILE   서명 공개키 파일. 없으면 gpg --export "$GPG_NAME" 으로 만든다.
#   APP_VER    패키지 버전 (기본: 오늘 날짜 YYYYMMDD)
#   REL        Release (기본 1)
#   OUT_DIR    결과 RPM 폴더 (기본: $STATE_DIR/release-build, 매번 비움)
#
# 켜짐/꺼짐: 각 저장소 spec 의 Name 을 읽어, 같은 이름을 주는 저장소가 둘 이상이면 모두 꺼짐(0).
#            dba-release 자신은 항상 켜짐 (yum update 로 새 저장소 목록을 받기 위해).
# =============================================================================
set -euo pipefail
. "$(dirname "$0")/lib.sh"

[ $# -ge 1 ] || { sed -n '3,19p' "$0" | sed 's/^# \{0,1\}//'; exit 1; }

APP_VER="${APP_VER:-$(date +%Y%m%d)}"
REL="${REL:-1}"
OUT_DIR="${OUT_DIR:-$STATE_DIR/release-build}"
SPEC="$ROOT_DIR/packages/release/dba-release/dba-release.spec"

# 빌드 재료 폴더: 컨테이너 빌드가 연결할 수 있게 STATE_DIR 아래에 만든다 (/tmp 는 개발 컨테이너에서 안 보임)
mkdir -p "$STATE_DIR"
work="$(mktemp -d "$(readlink -f "$STATE_DIR")/release-src.XXXXXX")"; trap 'rm -rf "$work"' EXIT

# ---------- 서명 공개키 ----------
if [ -n "${KEY_FILE:-}" ]; then
  [ -s "$KEY_FILE" ] || die "KEY_FILE 이 비어 있거나 없습니다: $KEY_FILE"
  cp "$KEY_FILE" "$work/RPM-GPG-KEY-DBA"
else
  gpg --export --armor "$GPG_NAME" > "$work/RPM-GPG-KEY-DBA"
  [ -s "$work/RPM-GPG-KEY-DBA" ] || die "공개키 없음: $GPG_NAME (auto/gpg-init.sh 먼저 실행)"
fi

# ---------- 저장소 목록 ----------
declare -A name_of count
repos=()
for r in "$@" dba-release; do
  [[ " ${repos[*]} " == *" $r "* ]] && continue
  repos+=("$r")
  d="$(pkg_dir "$r")" || die "패키지 폴더 없음: packages/*/$r"
  n="$(sed -n 's/^Name:[[:space:]]*//p' "$d/$r.spec" | head -1)"
  [ -n "$n" ] || die "spec 에서 Name 을 읽지 못함: $d/$r.spec"
  name_of[$r]="$n"; count[$n]=$(( ${count[$n]:-0} + 1 ))
done
{
  echo "# <저장소 ID> <enabled> <패키지 이름>  (auto/build-release.sh 가 생성)"
  for r in "${repos[@]}"; do
    n="${name_of[$r]}"
    if [ "${count[$n]}" -gt 1 ] && [ "$r" != dba-release ]; then en=0; else en=1; fi
    echo "$r $en $n"
  done
} > "$work/repos.list"
log "저장소 ${#repos[@]}개 (꺼짐: $(awk '$2==0{printf "%s ",$1}' "$work/repos.list"))"

# ---------- 빌드 ----------
rm -rf "$OUT_DIR"; mkdir -p "$OUT_DIR"
SRC_DIR="$work" OUT_DIR="$OUT_DIR" bash "$ROOT_DIR/build-rpm.sh" "$SPEC" "$TARGET_OS" \
  --define "app_ver $APP_VER" --define "rel $REL" --define "target_os $TARGET_OS" --define "base_url ${CLIENT_BASE_URL%/}" \
  --define "repo_arches $ARCH" >&2
ls "$OUT_DIR"/dba-release-*.noarch.rpm
