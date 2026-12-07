# lib/versions.sh : 벤더에서 다운로드 가능한 버전 확인 (test-rpm.sh, auto/ 가 source 해서 사용)
#
# 사용 전에 패키지의 test-env.sh 를 source 해 둘 것:
#   VER_PREFIX, version_url() 필수 / list_versions() 있으면 사용
#
# available_versions [개수]
#   다운로드 가능한 버전 중 최신 [개수](기본 2)개를 낮은 → 높은 순으로 한 줄에 하나씩 출력.
#   - list_versions() 가 있으면 그 목록에서 높은 버전부터 tarball 주소를 확인
#   - 없으면 <VER_PREFIX>.0 부터 차례로 확인. 회수된 릴리스처럼 중간이 비어 있을 수 있어
#     연속 MISS_LIMIT(기본 3)개가 없을 때 멈춤. 긴급 수정 릴리스(예: 8.4.13.1)도 확인
#   - 정식 버전만 (숫자와 점): rc, beta 등은 제외
#   진행 상황은 stderr 로 출력.

available_versions() {
  local want="${1:-2}" n=0 miss=0 v found=()
  command -v curl >/dev/null 2>&1 || { echo "버전 확인에 curl 이 필요합니다." >&2; return 1; }
  if declare -F list_versions >/dev/null; then
    echo "    $VER_PREFIX.x 버전 목록 확인 중 (test-env.sh 의 list_versions) ..." >&2
    while read -r v; do
      [[ "$v" =~ ^[0-9]+(\.[0-9]+)*$ ]] || continue
      if curl -sfIL --max-time 60 -o /dev/null "$(version_url "$v")"; then
        found=("$v" ${found[@]+"${found[@]}"})
        [ "${#found[@]}" -ge "$want" ] && break
      fi
    done < <(list_versions | sort -rV)
  else
    echo "    $VER_PREFIX.x 다운로드 가능 버전 확인 중 ($(version_url "$VER_PREFIX.0" | cut -d/ -f3)) ..." >&2
    while [ "$miss" -lt "${MISS_LIMIT:-3}" ]; do
      if curl -sfIL --max-time 60 -o /dev/null "$(version_url "$VER_PREFIX.$n")"; then
        found+=("$VER_PREFIX.$n"); miss=0
        local h=1
        while curl -sfIL --max-time 60 -o /dev/null "$(version_url "$VER_PREFIX.$n.$h")"; do
          found+=("$VER_PREFIX.$n.$h"); h=$((h+1))
        done
      else
        miss=$((miss+1))
      fi
      n=$((n+1))
    done
    [ "${#found[@]}" -gt "$want" ] && found=("${found[@]: -$want}")
  fi
  [ "${#found[@]}" -gt 0 ] && printf '%s\n' "${found[@]}"
  return 0
}
