# test-env.sh : test-rpm.sh 가 읽는 mysql 공통 검사 설정 (mysql84, mysql97, mysql2610 ...)
#   버전 폴더에 같은 이름의 파일을 두면 그 파일을 대신 사용
#   사용 가능한 변수: SPEC, TARGET_OS, ARCH

PKG=mysql                 # RPM 패키지 이름
VER_MACRO=mysql_ver       # 버전을 지정하는 spec 매크로 (--define "mysql_ver X")
VER_PREFIX="$(sed -n 's/^%global[[:space:]]\{1,\}major[[:space:]]\{1,\}//p' "$SPEC" | head -1)"
REPO_NAME="MySQL $VER_PREFIX"   # 저장소 설명 (예: MySQL 8.4)
_glibc="$(sed -n 's/^%global[[:space:]]\{1,\}glibc[[:space:]]\{1,\}//p' "$SPEC" | head -1)"

# 버전 자동 선택 시 다운로드 가능 여부를 확인할 주소 (spec 의 Source0 과 같아야 함)
version_url() { echo "http://dev.mysql.com/get/mysql-$1-linux-glibc$_glibc-$ARCH.tar.xz"; }

# ---------- 함께 빌드하는 구성 요소: 감사 플러그인 server_audit (spec 에 %bcond_without server_audit 이 있는 LTS 만) ----------
# 항상 GitHub 의 최신 릴리스 플러그인으로 빌드한다 (spec 의 audit_ver 는 확인 실패 시의 기본값).
#   build_defines   : 빌드 때 추가로 넘길 spec 매크로 "<매크로> <값>" (test-rpm.sh 가 --define 으로 전달)
#   list_components : "<이름> <최신 릴리스> <RPM Provides 이름>"
#                     auto/check-updates.sh 가 S3 최신 RPM 의 Provides 와 비교해, 다르면 같은 MySQL 버전을
#                     Release 를 올려 다시 빌드·배포한다.
_audit_latest=""
audit_latest() {
  grep -q '^%bcond_without server_audit' "$SPEC" || return 0
  [ -n "$_audit_latest" ] || _audit_latest="$(curl -sf --max-time 60 \
      https://api.github.com/repos/bylee5/mysql-server-audit/releases/latest \
    | grep -oE '"tag_name": *"v?[0-9]+(\.[0-9]+)*"' | grep -oE '[0-9]+(\.[0-9]+)*' | head -1)" || true
  echo "$_audit_latest"
}
build_defines() {
  grep -q '^%bcond_without server_audit' "$SPEC" || return 0
  local v; v="$(audit_latest)"
  if [ -n "$v" ]; then echo "audit_ver $v"
  else echo "    [경고] 감사 플러그인 최신 릴리스 확인 실패 → spec 의 기본 audit_ver 로 빌드" >&2; fi
}
list_components() {
  grep -q '^%bcond_without server_audit' "$SPEC" || return 0
  echo "server_audit $(audit_latest) mysql-server-audit"
}
