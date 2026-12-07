#!/usr/bin/env bash
# =============================================================================
# auto/check-updates.sh : 대상 저장소마다 벤더 최신 버전과 S3 저장소의 최신 버전 비교
#
# 사용법: auto/check-updates.sh [저장소 ID...]     (기본: auto/targets.conf 의 전체)
#
# 출력 (stdout, 저장소마다 한 줄, 탭 구분):
#   update  <저장소 ID>  <PKG>  <S3 최신 버전>  <S3 Release>  <새 버전>
#   same    <저장소 ID>  <PKG>  <S3 최신 버전>  <S3 Release>  -
#   empty   <저장소 ID>  <PKG>  -  -  <벤더 최신>       S3 에 아직 없음 → publish-s3.sh bootstrap 필요
#   error   <저장소 ID>  -  -  -  <사유>
# 벤더 버전은 정식 버전만 (rc, beta 제외). 메이저가 바뀌는 새 버전은 대상이 아님 (VER_PREFIX 고정).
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
    [ -n "$up" ] || { printf 'error\t%s\t-\t-\t-\t벤더 버전 확인 실패\n' "$repo"; exit 0; }
    cur="$(latest_in_s3 "$repo" "$PKG")"
    if [ -z "$cur" ]; then
      printf 'empty\t%s\t%s\t-\t-\t%s\n' "$repo" "$PKG" "$up"; exit 0
    fi
    read -r cv cr <<<"$cur"
    if [ "$up" != "$cv" ] && [ "$(printf '%s\n%s\n' "$cv" "$up" | sort -V | tail -1)" = "$up" ]; then
      printf 'update\t%s\t%s\t%s\t%s\t%s\n' "$repo" "$PKG" "$cv" "$cr" "$up"
    else
      printf 'same\t%s\t%s\t%s\t%s\t-\n' "$repo" "$PKG" "$cv" "$cr"
    fi
  ) || printf 'error\t%s\t-\t-\t-\t확인 중 오류\n' "$repo"
done
