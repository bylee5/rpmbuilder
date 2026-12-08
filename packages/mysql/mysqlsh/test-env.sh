# test-env.sh : test-rpm.sh 가 읽는 mysqlsh 검사 설정 (호스트에서 source)
#   사용 가능한 변수: SPEC, TARGET_OS, ARCH

PKG=mysql-shell           # RPM 패키지 이름
VER_MACRO=mysqlsh_ver     # 버전을 지정하는 spec 매크로 (--define "mysqlsh_ver X")
REPO_NAME="MySQL Shell (latest)"
# 메이저를 고정하지 않음: 26.7 → 26.10 → 다음 버전 체계까지 항상 최신 (list_versions 가 전체 목록을 줌)
VER_PREFIX="*"
_glibc="$(sed -n 's/^%global[[:space:]]\{1,\}glibc[[:space:]]\{1,\}//p' "$SPEC" | head -1)"

case "$ARCH" in
  x86_64)  _msh_arch=x86-64bit ;;
  aarch64) _msh_arch=arm-64bit ;;
esac
# spec 의 Source0 과 같아야 함
version_url() { echo "https://dev.mysql.com/get/Downloads/MySQL-Shell/mysql-shell-$1-linux-glibc$_glibc-$_msh_arch.tar.gz"; }

# MySQL Shell 은 서버와 패치 번호가 달라(서버 8.4.13 / Shell 8.4.10) 차례로 확인할 수 없으므로
# GitHub 태그 목록 사용 (정식 버전 숫자만, 낮은 → 높은 순서). 실제 다운로드 가능 여부는 version_url 로 확인.
list_versions() {
  curl -sf --max-time 60 "https://api.github.com/repos/mysql/mysql-shell/tags?per_page=100" \
    | grep -oE '"name": *"[0-9]+(\.[0-9]+)+"' \
    | grep -oE '[0-9]+(\.[0-9]+)+' | sort -uV
}

# ---------- 접속 검사용 MySQL 8.4, 9.7 (검사 컨테이너와 같은 docker 네트워크의 보조 컨테이너) ----------
# 검사가 끝나면 지운다. 비밀번호는 검사마다 새로 만드는 일회용 값.
# 9.7 은 util.loadDump 대상이므로 local_infile 을 켠다.
MYSQL84_IMAGE="${MYSQL84_IMAGE:-mysql:8.4}"
MYSQL97_IMAGE="${MYSQL97_IMAGE:-mysql:9.7}"
MSH_NET="rpmtest-net-$$"
MSH_DB84="rpmtest-mysql84-$$"
MSH_DB97="rpmtest-mysql97-$$"

test_setup() {
  local pw="RpmTest${RANDOM}${RANDOM}x"
  docker network create "$MSH_NET" >/dev/null || return 1
  echo "    MySQL 컨테이너 시작: $MSH_DB84 ($MYSQL84_IMAGE), $MSH_DB97 ($MYSQL97_IMAGE)"
  docker run -d --name "$MSH_DB84" --network "$MSH_NET" --network-alias mysql84 \
    -e MYSQL_ROOT_PASSWORD="$pw" "$MYSQL84_IMAGE" >/dev/null || return 1
  docker run -d --name "$MSH_DB97" --network "$MSH_NET" --network-alias mysql97 \
    -e MYSQL_ROOT_PASSWORD="$pw" "$MYSQL97_IMAGE" --local-infile=1 >/dev/null || return 1
  TEST_RUN_ARGS+=(--network "$MSH_NET" -e MYSQL_TEST_PW="$pw")
}

test_cleanup() {
  docker rm -f "$MSH_DB84" "$MSH_DB97"
  docker network rm "$MSH_NET"
}
