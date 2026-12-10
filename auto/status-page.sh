#!/usr/bin/env bash
# =============================================================================
# auto/status-page.sh : 현황 페이지를 만들어 S3 에 올림 → <BASE_URL>/status/index.html
#
# 사용법: auto/status-page.sh [check.tsv]
#   check.tsv : auto/check-updates.sh 출력 (기본: $LOG_DIR 의 가장 최근 실행 결과)
#   run-daily.sh 가 매일 마지막에 호출한다. 손으로 실행해도 됨 (벤더 확인은 다시 하지 않음).
#   NO_UPLOAD=1 이면 S3 에 올리지 않고 $STATE_DIR/status/index.html 만 만든다.
#
# 읽기 전용 페이지: 배포·보류 같은 조작은 하지 않는다. 서버 이름·로그 내용·비밀값은 넣지 않는다
# (저장소와 같은 접근 범위로 공개되므로). 화면은 auto/status-render.py 가 그린다.
# =============================================================================
set -uo pipefail
. "$(dirname "$0")/lib.sh"
export TZ=UTC   # aws s3 ls 의 시각을 UTC 로 받음 (status-render.py 가 KST 로 바꿔 표시)

command -v aws >/dev/null || die "aws CLI 가 필요합니다."
command -v python3 >/dev/null || die "python3 가 필요합니다."

check="${1:-}"
if [ -z "$check" ]; then
  check="$(ls -1d "$LOG_DIR"/*/check.tsv 2>/dev/null | sort | tail -1)"
fi
out="$STATE_DIR/status"; data="$out/data"
rm -rf "$data"; mkdir -p "$data"

# ---------- 기본 정보 ----------
{
  echo "GENERATED=$(date +%s)"
  echo "MODE=$MODE"
  echo "TARGET_OS=$TARGET_OS"
  echo "ARCH=$ARCH"
  echo "BASE_URL=$BASE_URL"
  echo "CHECK_DATE=$( [ -n "$check" ] && basename "$(dirname "$check")" || echo -)"
  echo "HOLD_ALL=$( [ -e "$HOLD_FILE" ] && echo 1 || echo 0)"
} > "$data/meta.env"
[ -n "$check" ] && [ -f "$check" ] && cp "$check" "$data/check.tsv"

# ---------- 보류 ----------
for f in "$(dirname "$HOLD_FILE")"/hold-*; do
  [ -e "$f" ] && basename "$f" | sed 's/^hold-//'
done > "$data/holds.txt"

# ---------- 저장소: S3 에 있는 것 + 자동 대상 ----------
mapfile -t targets_list < <(targets)
mapfile -t s3_repos < <(aws s3 ls "$S3_YUM/" 2>/dev/null | awk '$1=="PRE" {sub("/$","",$2); print $2}')
for repo in $(printf '%s\n' "${s3_repos[@]}" "${targets_list[@]}" | grep -v '^$' | sort -u); do
  d="$(pkg_dir "$repo")" || { log "    spec 없음, 건너뜀: $repo"; continue; }
  pkg="$(sed -n 's/^Name:[[:space:]]*//p' "$d/$repo.spec" | head -1)"
  t=0; printf '%s\n' "${targets_list[@]}" | grep -qx "$repo" && t=1
  printf '%s\t%s\t%s\n' "$repo" "$pkg" "$t" >> "$data/repos.tsv"
  aws s3 ls "$S3_YUM/$repo/" 2>/dev/null \
    | awk '$4 ~ /\.rpm$/ {printf "%s %s\t%s\t%s\n", $1, $2, $3, $4}' > "$data/rpms-$repo.tsv"
done

# ---------- Windows 배포물 ----------
for repo in $(aws s3 ls "s3://$BUCKET/windows/" 2>/dev/null | awk '$1=="PRE" {sub("/$","",$2); print $2}'); do
  latest="$(aws s3 cp "s3://$BUCKET/windows/$repo/LATEST" - 2>/dev/null | head -1 | tr -d '\r')"
  t="$(aws s3 ls "s3://$BUCKET/windows/$repo/LATEST" 2>/dev/null | awk '{print $1" "$2}' | head -1)"
  printf '%s\t%s\t%s\n' "$repo" "$latest" "$t" >> "$data/windows.tsv"
done

# ---------- 배포 기록 (run-daily.sh 가 쌓음) ----------
[ -f "$STATE_DIR/history.tsv" ] && tail -200 "$STATE_DIR/history.tsv" > "$data/history.tsv"

# ---------- 그리기 · 올리기 ----------
python3 -I "$AUTO_DIR/status-render.py" "$data" "$out/index.html" >/dev/null || die "현황 페이지 만들기 실패"
if [ "${NO_UPLOAD:-0}" = 1 ]; then
  log "현황 페이지: $out/index.html (업로드 안 함)"
else
  aws s3 cp "$out/index.html" "s3://$BUCKET/status/index.html" --only-show-errors \
    --content-type 'text/html; charset=utf-8' --cache-control no-cache
  log "현황 페이지: $BASE_URL/status/index.html"
fi
