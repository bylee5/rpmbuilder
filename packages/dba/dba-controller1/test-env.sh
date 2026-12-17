# test-env.sh : test-rpm.sh 가 읽는 dba-controller1 검사 설정 (호스트에서 source)
#   사용 가능한 변수: SPEC, TARGET_OS, ARCH

PKG=dba-controller             # RPM 패키지 이름
VER_MACRO=app_ver         # 버전을 지정하는 spec 매크로 (--define "app_ver X")
REPO_NAME="dba-controller 1"
VER_PREFIX="$(sed -n 's/^%global[[:space:]]\{1,\}major[[:space:]]\{1,\}//p' "$SPEC" | head -1)"
# 릴리스가 하나뿐일 때도 검사 (이전 = 새 버전, 업데이트 단계는 생략)
MIN_VERSIONS=1

# spec 의 Source0 과 같아야 함
version_url() { local a=amd64; [ "${ARCH:-}" = aarch64 ] && a=arm64; echo "https://github.com/bylee5/dbaagent/releases/download/v$1/dba-controller-$1.linux-$a.tar.gz"; }

# bylee5/dbaagent 의 릴리스 태그 (dba-agent, dba-controller 가 같은 버전으로 함께 릴리스)
#   정식 버전 vX.Y.Z 만, 메이저 VER_PREFIX, 낮은 버전 → 높은 버전 순서로 출력
#   GitHub API 는 비인증 호출 횟수 제한이 있어 쓰지 않는다: git 이 있으면 ls-remote, 없으면 릴리스 atom 피드
#   1.0.0 은 제외: 그 agent 는 옛 저장소 ID(dba-agent0)에서만 자체 업데이트를 찾으므로 1.0.1 부터 넣는다
list_versions() {
  { if command -v git >/dev/null 2>&1; then
      git ls-remote --tags --refs https://github.com/bylee5/dbaagent 2>/dev/null
    else
      curl -sf --max-time 60 https://github.com/bylee5/dbaagent/releases.atom
    fi; } \
    | grep -oE '(refs/tags|releases/tag)/v[0-9]+\.[0-9]+\.[0-9]+\b' \
    | grep -oE '[0-9]+\.[0-9]+\.[0-9]+$' \
    | grep "^$VER_PREFIX\." | grep -vx '1\.0\.0' | sort -uV
}
