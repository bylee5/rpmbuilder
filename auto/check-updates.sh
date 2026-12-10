#!/usr/bin/env bash
# =============================================================================
# auto/check-updates.sh : 대상 저장소마다 벤더 최신 버전과 S3 저장소의 최신 버전 비교
#
# 사용법: auto/check-updates.sh [저장소 ID...]     (기본: auto/targets.conf 의 전체)
#
# 출력 (stdout, 저장소마다 한 줄, 탭 구분):
#   update  <저장소 ID>  <PKG>  <S3 최신 버전>  <S3 Release>  <새 버전>  -
#   rebuild <저장소 ID>  <PKG>  <S3 최신 버전>  <S3 Release>  <새 Release>  <사유>
#           MySQL 버전은 그대로인데 함께 빌드하는 구성 요소(test-env.sh 의 list_components,
#           예: 감사 플러그인)의 최신 릴리스가 S3 최신 RPM 에 든 것(Provides)과 다름 → 같은 버전을 Release+1 로
#   wait    <저장소 ID>  <PKG>  <S3 최신 버전>  <S3 Release>  <새 버전>  <배포 가능 날짜>
#           새 버전이 있지만 test-env.sh 의 MIN_INTERVAL_DAYS 일이 지나지 않음 (S3 최신 RPM 업로드 시각 기준)
#           예: clickhouse268 (패치가 거의 매일 나와 30일 간격으로만 배포)
#   same    <저장소 ID>  <PKG>  <S3 최신 버전>  <S3 Release>  -  -
#   empty   <저장소 ID>  <PKG>  -  -  <벤더 최신>  -       S3 에 아직 없음 → publish-s3.sh bootstrap 필요
#   error   <저장소 ID>  -  -  -  <사유>  -# 벤더 버전은 정식 버전만 (rc, beta 제외). 메이저가 바뀌는 새 버전은 대상이 아님 (VER_PREFIX 고정).
# =============================================================================
set -uo pipefail
. "$(dirname "$0")/lib.sh"
. "$ROOT_DIR/lib/versions.sh"

command -v aws >/dev/null || die "aws CLI 가 필요합니다."

repos=("$@"); [ "${#repos[@]}" -gt 0 ] || mapfile -t repos < <(targets)
for repo in "${repos[@]}"; do
  (
    set -e
    load_pkg_env "$repo"
    up="$(available_versions 1 | tail -1)" || true
    [ -n "$up" ] || { printf 'error\t%s\t-\t-\t-\t벤더 버전 확인 실패\t-\n' "$repo"; exit 0; }
    cur="$(latest_in_s3 "$repo" "$PKG")"
    if [ -z "$cur" ]; then
      printf 'empty\t%s\t%s\t-\t-\t%s\t-\n' "$repo" "$PKG" "$up"; exit 0
    fi
    read -r cv cr <<<"$cur"
    if [ "$up" != "$cv" ] && [ "$(printf '%s\n%s\n' "$cv" "$up" | sort -V | tail -1)" = "$up" ]; then
      # 배포 간격: S3 최신 RPM 을 올린 지 MIN_INTERVAL_DAYS 일이 지나지 않았으면 기다림
      if [ -n "${MIN_INTERVAL_DAYS:-}" ]; then
        last="$(s3_uploaded "$repo" "$PKG" "$cv" "$cr")"
        if [ -n "$last" ] && [ "$(date +%s)" -lt $(( last + MIN_INTERVAL_DAYS * 86400 )) ]; then
          printf 'wait\t%s\t%s\t%s\t%s\t%s\t%s\n' "$repo" "$PKG" "$cv" "$cr" "$up" \
            "$(date -d "@$(( last + MIN_INTERVAL_DAYS * 86400 ))" '+%F %H:%M')"; exit 0
        fi
      fi
      # 새 버전: 빌드할 때 구성 요소도 최신 릴리스로 들어감 (test-env.sh 의 build_defines)
      printf 'update\t%s\t%s\t%s\t%s\t%s\t-\n' "$repo" "$PKG" "$cv" "$cr" "$up"; exit 0
    fi
    # 같은 버전: 함께 빌드하는 구성 요소가 새로 나왔으면 Release 를 올려 다시 빌드
    reasons=()
    if declare -F list_components >/dev/null; then
      while read -r name latest cap; do
        [ -n "$name" ] || continue
        [ -n "$latest" ] && [ -n "$cap" ] || { printf 'error\t%s\t-\t-\t-\t%s 최신 릴리스 확인 실패\t-\n' "$repo" "$name"; continue; }
        built="$(s3_provides "$repo" "$PKG" "$cv" "$cr" "$cap")"
        if [ "$built" != "$latest" ] && [ "$(printf '%s\n%s\n' "${built:-0}" "$latest" | sort -V | tail -1)" = "$latest" ]; then
          reasons+=("$name ${built:-없음} → $latest")
        fi
      done < <(list_components)
    fi
    if [ "${#reasons[@]}" -gt 0 ]; then
      printf 'rebuild\t%s\t%s\t%s\t%s\t%s\t%s\n' "$repo" "$PKG" "$cv" "$cr" "$((cr + 1))" "$(IFS=,; echo "${reasons[*]}")"
    else
      printf 'same\t%s\t%s\t%s\t%s\t-\t-\n' "$repo" "$PKG" "$cv" "$cr"
    fi
  ) || printf 'error\t%s\t-\t-\t-\t확인 중 오류\t-\n' "$repo"
done