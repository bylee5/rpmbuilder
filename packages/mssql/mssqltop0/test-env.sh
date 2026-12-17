# test-env.sh : test-rpm.sh 가 읽는 mssqltop0 검사 설정 (호스트에서 source)
#   사용 가능한 변수: SPEC, TARGET_OS, ARCH

PKG=mssqltop              # RPM 패키지 이름
VER_MACRO=mstop_ver       # 버전을 지정하는 spec 매크로 (--define "mstop_ver X")
REPO_NAME="mssqltop 0"
VER_PREFIX="$(sed -n 's/^%global[[:space:]]\{1,\}major[[:space:]]\{1,\}//p' "$SPEC" | head -1)"
# 릴리스가 하나뿐일 때도 검사 (이전 = 새 버전, 업데이트 단계는 생략)
MIN_VERSIONS=1

# spec 의 Source0 과 같아야 함
version_url() { echo "https://github.com/bylee5/dbtop/releases/download/v$1/dbtop-$1-linux-amd64.tar.gz"; }

# bylee5/dbtop 의 릴리스 태그 (네 도구가 같은 버전으로 함께 릴리스)
#   정식 버전 vX.Y.Z 만, 메이저 VER_PREFIX, 낮은 버전 → 높은 버전 순서로 출력
#   GitHub API 는 비인증 호출 횟수 제한이 있어 쓰지 않는다: git 이 있으면 ls-remote, 없으면 릴리스 atom 피드
list_versions() {
  { if command -v git >/dev/null 2>&1; then
      git ls-remote --tags --refs https://github.com/bylee5/dbtop 2>/dev/null
    else
      curl -sf --max-time 60 https://github.com/bylee5/dbtop/releases.atom
    fi; } \
    | grep -oE '(refs/tags|releases/tag)/v[0-9]+\.[0-9]+\.[0-9]+\b' \
    | grep -oE '[0-9]+\.[0-9]+\.[0-9]+$' \
    | grep "^$VER_PREFIX\." | sort -uV
}

# ---------- 접속 검사용 SQL Server (검사 컨테이너와 같은 docker 네트워크의 보조 컨테이너) ----------
# 검사가 끝나면 지운다. 비밀번호는 검사마다 새로 만드는 일회용 값.
# 2022-latest / 2025-latest 는 일부 Docker 버전에서 레이어 풀기 실패(invalid tar header) → 고정 태그 사용
MSSQL_IMAGE="${MSSQL_IMAGE:-mcr.microsoft.com/mssql/server:2022-CU20-ubuntu-22.04}"
MSSQL_NET="rpmtest-net-$$"
MSSQL_NAME="rpmtest-mssql-$$"

test_setup() {
  local pw="Rpm#Test${RANDOM}${RANDOM}x"
  docker network create "$MSSQL_NET" >/dev/null || return 1
  echo "    SQL Server 컨테이너 시작: $MSSQL_NAME ($MSSQL_IMAGE)"
  docker run -d --name "$MSSQL_NAME" --network "$MSSQL_NET" --network-alias mssql \
    -e ACCEPT_EULA=Y -e MSSQL_SA_PASSWORD="$pw" -e MSSQL_PID=Developer \
    "$MSSQL_IMAGE" >/dev/null || return 1
  TEST_RUN_ARGS+=(--network "$MSSQL_NET" -e MSSQL_TEST_HOST=mssql -e MSSQL_TEST_PW="$pw")
}

test_cleanup() {
  docker rm -f "$MSSQL_NAME"
  docker network rm "$MSSQL_NET"
}
