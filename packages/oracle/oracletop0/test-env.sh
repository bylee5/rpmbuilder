# test-env.sh : test-rpm.sh 가 읽는 oracletop0 검사 설정 (호스트에서 source)
#   사용 가능한 변수: SPEC, TARGET_OS, ARCH

PKG=oracletop             # RPM 패키지 이름
VER_MACRO=otop_ver        # 버전을 지정하는 spec 매크로 (--define "otop_ver X")
REPO_NAME="oracletop 0"
VER_PREFIX="$(sed -n 's/^%global[[:space:]]\{1,\}major[[:space:]]\{1,\}//p' "$SPEC" | head -1)"
# 릴리스가 하나뿐일 때도 검사 (이전 = 새 버전, 업데이트 단계는 생략)
MIN_VERSIONS=1

# spec 의 Source0 과 같아야 함
version_url() { echo "https://github.com/bylee5/dbtop/releases/download/v$1/dbtop-$1-linux-amd64.tar.gz"; }

# bylee5/dbtop 의 릴리스 태그 (다섯 도구가 같은 버전으로 함께 릴리스). oracletop 은 0.3.0 부터 있음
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
    | grep "^$VER_PREFIX\." | sort -uV \
    | awk -F. '$2 > 2 || $1 > 0'
}

# ---------- 접속 검사용 Oracle Database 23ai Free (검사 컨테이너와 같은 docker 네트워크의 보조 컨테이너) ----------
# 검사가 끝나면 지운다. 비밀번호는 검사마다 새로 만드는 일회용 값 (SYS, SYSTEM 공통).
# 메모리를 2GB 가까이 쓰고 처음 기동에 1~3분 걸린다. CDB 서비스 FREE, PDB 서비스 FREEPDB1.
ORACLE_IMAGE="${ORACLE_IMAGE:-gvenzl/oracle-free:23-slim-faststart}"
ORACLE_NET="rpmtest-net-$$"
ORACLE_NAME="rpmtest-oracle-$$"

test_setup() {
  local pw="RpmTest${RANDOM}${RANDOM}x"
  docker network create "$ORACLE_NET" >/dev/null || return 1
  echo "    Oracle 컨테이너 시작: $ORACLE_NAME ($ORACLE_IMAGE)"
  docker run -d --name "$ORACLE_NAME" --network "$ORACLE_NET" --network-alias oracle \
    -e ORACLE_PASSWORD="$pw" "$ORACLE_IMAGE" >/dev/null || return 1
  TEST_RUN_ARGS+=(--network "$ORACLE_NET" -e ORACLE_TEST_HOST=oracle -e ORACLE_TEST_PW="$pw")
}

test_cleanup() {
  docker rm -f "$ORACLE_NAME"
  docker network rm "$ORACLE_NET"
}
