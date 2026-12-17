# auto/lib.sh : 자동 배포 스크립트 공통 함수 (source 해서 사용)

AUTO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$AUTO_DIR/.." && pwd)"

# ---------- 설정 ----------
# 서버 설정 파일 (git 에 없음). 예시는 auto/auto.conf.example
AUTO_CONF="${AUTO_CONF:-/etc/dba-repo/auto.conf}"
# 환경변수로 준 TARGET_OS 가 설정 파일보다 우선 (run-daily.sh 가 OS 마다 TARGET_OS=<os> 로 실행)
_TARGET_OS_ENV="${TARGET_OS:-}"
[ -f "$AUTO_CONF" ] && . "$AUTO_CONF"
BUCKET="${BUCKET:-dba-repo}"
REGION="${REGION:-ap-northeast-2}"
TARGET_OS="${_TARGET_OS_ENV:-${TARGET_OS:-al2023}}"
EXTRA_OS="${EXTRA_OS:-}"     # 기본 OS 다음에 함께 처리할 OS (공백 구분, 예: alinux4 → targets-alinux4.conf)
ARCH="${ARCH:-x86_64}"
BASE_URL="${BASE_URL:-https://$BUCKET.s3.$REGION.amazonaws.com}"
STATE_DIR="${STATE_DIR:-/var/lib/dba-repo}"          # S3 저장소 사본, 작업 공간
LOG_DIR="${LOG_DIR:-/var/log/dba-repo}"
GPG_NAME="${GPG_NAME:-DBA Package Signing}"         # 서명 키 (gpg 의 이름 또는 키 ID)
GPG_KEY_FILE_NAME="${GPG_KEY_FILE_NAME:-RPM-GPG-KEY-DBA}"
SLACK_WEBHOOK_FILE="${SLACK_WEBHOOK_FILE:-/etc/dba-repo/slack-webhook}"
# 대상 목록: 기본 OS(al2023)는 targets.conf, 다른 OS 는 targets-<os>.conf (예: targets-alinux4.conf)
if [ "$TARGET_OS" = al2023 ]; then TARGETS_FILE="${TARGETS_FILE:-$AUTO_DIR/targets.conf}"
else TARGETS_FILE="${TARGETS_FILE:-$AUTO_DIR/targets-$TARGET_OS.conf}"; fi
HOLD_FILE="${HOLD_FILE:-/etc/dba-repo/hold}"         # 있으면 전체 보류, hold-<저장소 ID> 는 그 저장소만
MODE="${MODE:-notify}"                               # notify: 확인·알림만 / publish: 빌드·검사·S3 배포까지

S3_YUM="s3://$BUCKET/yum/$TARGET_OS/$ARCH"
MIRROR_DIR="$STATE_DIR/yum/$TARGET_OS/$ARCH"

# ---------- Alibaba Cloud OSS 사본 (선택) ----------
# OSS_OS 에 있는 OS 의 저장소는 S3 에 올린 뒤 같은 내용을 OSS 에도 올린다 (알리바바 서버가 S3 대신 OSS 를 읽음).
# 업로드는 ossutil (자격 증명은 ossutil 설정 파일, git 에 넣지 않음). OSS_BUCKET 이 비어 있으면 사용 안 함.
OSS_BUCKET="${OSS_BUCKET:-}"
OSS_REGION="${OSS_REGION:-cn-hangzhou}"
OSS_OS="${OSS_OS:-alinux4}"                                         # 공백으로 구분
OSS_ENDPOINT="${OSS_ENDPOINT:-https://oss-$OSS_REGION.aliyuncs.com}"  # 업로드용 (빌드 서버 → OSS, 공개 엔드포인트)
OSS_BASE_URL="${OSS_BASE_URL:-https://$OSS_BUCKET.oss-$OSS_REGION-internal.aliyuncs.com}"  # 클라이언트용 (같은 리전 내부 엔드포인트)
OSSUTIL="${OSSUTIL:-ossutil}"
OSSUTIL_CONFIG="${OSSUTIL_CONFIG:-/etc/dba-repo/ossutil.conf}"     # AccessKey 가 든 ossutil 설정 파일 (0600)
oss_enabled() { [ -n "$OSS_BUCKET" ] && [[ " $OSS_OS " == *" $TARGET_OS "* ]]; }

# 이 OS 의 클라이언트가 읽는 주소 (.repo 의 baseurl·gpgkey, dba-release)
if oss_enabled; then CLIENT_BASE_URL="${OSS_BASE_URL%/}"; else CLIENT_BASE_URL="${BASE_URL%/}"; fi
# .repo·dba-release.rpm 고정 주소: 기본 OS 는 repos/, 다른 OS 는 repos/<os>/ (같은 저장소 ID 가 OS 마다 있으므로)
if [ "$TARGET_OS" = al2023 ]; then REPOS_PREFIX="repos"; else REPOS_PREFIX="repos/$TARGET_OS"; fi

# ---------- 출력 ----------
log()  { printf '[%s] %s\n' "$(date '+%F %T')" "$*" >&2; }
die()  { log "[오류] $*"; exit 1; }

# ---------- Slack 알림 (웹훅 파일이 없으면 로그만) ----------
notify() {
  local text="$1"
  log "알림: ${text%%$'\n'*}"
  [ -s "$SLACK_WEBHOOK_FILE" ] || { log "    (Slack 웹훅 파일 없음: $SLACK_WEBHOOK_FILE)"; return 0; }
  python3 -c 'import json,sys; print(json.dumps({"text": sys.argv[1]}))' "$text" \
    | curl -sf --max-time 30 -H 'Content-Type: application/json' -d @- "$(cat "$SLACK_WEBHOOK_FILE")" >/dev/null \
    || log "    Slack 전송 실패"
}

# ---------- 대상 저장소 목록 ----------
targets() { sed -e 's/#.*//' -e 's/[[:space:]]//g' "$TARGETS_FILE" | grep -v '^$'; }

held() {  # held <저장소 ID>
  [ -e "$HOLD_FILE" ] || [ -e "$(dirname "$HOLD_FILE")/hold-$1" ]
}

# ---------- 패키지 정보 ----------
pkg_dir() {  # pkg_dir <저장소 ID>
  local d
  for d in "$ROOT_DIR"/packages/*/"$1"; do [ -f "$d/$1.spec" ] && { echo "$d"; return; }; done
  return 1
}

# 패키지의 test-env.sh 를 읽어 PKG, VER_MACRO, VER_PREFIX, version_url, list_versions 를 정의
load_pkg_env() {  # load_pkg_env <저장소 ID>
  PKG_DIR="$(pkg_dir "$1")" || die "패키지 폴더 없음: packages/*/$1"
  SPEC="$PKG_DIR/$1.spec"
  local env="$PKG_DIR/test-env.sh"
  [ -f "$env" ] || env="$PKG_DIR/../common/test-env.sh"
  unset -f list_versions version_url test_setup test_cleanup build_defines list_components 2>/dev/null || true
  # shellcheck source=/dev/null
  . "$env"
}

# ---------- 저장소 안의 버전 ----------
# 파일 이름 <PKG>-<버전>-<Release>.<태그>.<arch>.rpm 에서 "버전 Release번호" 를 뽑음
rpm_versions() {  # rpm_versions <PKG>  (stdin: 파일 이름 목록)
  local pkg="$1"
  sed -n "s/^$(printf '%s' "$pkg" | sed 's/[.]/\\./g')-\([0-9][0-9.]*\)-\([0-9]\{1,\}\)\..*\.rpm$/\1 \2/p" \
    | sort -t' ' -k1,1V -k2,2n
}
s3_list() {  # s3_list <저장소 ID> : S3 저장소의 RPM 파일 이름
  aws s3 ls "$S3_YUM/$1/" 2>/dev/null | awk '{print $4}' | grep '\.rpm$' || true
}
latest_in_s3() {  # latest_in_s3 <저장소 ID> <PKG> → "버전 Release번호" (없으면 빈 값)
  s3_list "$1" | rpm_versions "$2" | tail -1
}
# S3 에 RPM 을 올린 시각 (epoch 초, 여러 아키텍처면 가장 늦은 것). 없으면 빈 값
s3_uploaded() {  # s3_uploaded <저장소 ID> <PKG> <버전> <Release번호>
  local d t f last=""
  while read -r d t _ f; do
    [[ "$f" == "$2-$3-$4."*.rpm ]] || continue
    t="$(date -d "$d $t" +%s 2>/dev/null)" || continue
    [ -z "$last" ] || [ "$t" -gt "$last" ] && last="$t"
  done < <(aws s3 ls "$S3_YUM/$1/" 2>/dev/null)
  echo "$last"
}

# S3 저장소의 RPM 이 제공(Provides)하는 기능의 버전. RPM 을 받지 않고 repodata 의 primary.xml 에서 읽음
#   s3_provides <저장소 ID> <PKG> <버전> <Release번호> <Provides 이름>  → 버전 (없으면 빈 값)
#   예) s3_provides mysql84 mysql 8.4.13.1 4 mysql-server-audit → 0.4.1
s3_provides() {
  local base="$S3_YUM/$1/repodata" primary
  primary="$(aws s3 cp "$base/repomd.xml" - 2>/dev/null \
    | grep -oE 'href="repodata/[^"]*-primary\.xml\.gz"' | head -1 | sed 's/^href="repodata\///; s/"$//')"
  [ -n "$primary" ] || return 0
  aws s3 cp "$base/$primary" - 2>/dev/null | gzip -dc 2>/dev/null | python3 -c '
import sys, xml.etree.ElementTree as ET
pkg, ver, rel, cap = sys.argv[1:5]
ns = {"c": "http://linux.duke.edu/metadata/common", "rpm": "http://linux.duke.edu/metadata/rpm"}
for p in ET.parse(sys.stdin).getroot().findall("c:package", ns):
    v = p.find("c:version", ns)
    if p.findtext("c:name", namespaces=ns) != pkg or v.get("ver") != ver or v.get("rel").split(".")[0] != rel:
        continue
    for e in p.findall("c:format/rpm:provides/rpm:entry", ns):
        if e.get("name") == cap:
            print(e.get("ver") or ""); sys.exit(0)
' "$2" "$3" "$4" "$5" || true
}
