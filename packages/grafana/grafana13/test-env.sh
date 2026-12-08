# test-env.sh : test-rpm.sh 가 읽는 grafana13 검사 설정 (호스트에서 source)
#   사용 가능한 변수: SPEC, TARGET_OS, ARCH

PKG=grafana               # RPM 패키지 이름
VER_MACRO=app_ver         # --define "app_ver X"
REPO_NAME="Grafana OSS 13"
VER_PREFIX="$(sed -n 's/^%global[[:space:]]\{1,\}major[[:space:]]\{1,\}//p' "$SPEC" | head -1)"

case "$ARCH" in
  x86_64)  _go_arch=amd64 ;;
  aarch64) _go_arch=arm64 ;;
esac
# spec 의 Source0 과 같아야 함
version_url() { echo "https://dl.grafana.com/oss/release/grafana-$1.linux-$_go_arch.tar.gz"; }

# GitHub 릴리스 목록 (정식 릴리스만: v13.3.2+security-01 같은 보안 빌드는 제외, 낮은 → 높은 순)
#   13.0 / 13.1 / 13.2 / 13.3 이 동시에 패치되므로 메이저 안에서 가장 높은 버전들을 고름
list_versions() {
  curl -sf --max-time 60 "https://api.github.com/repos/grafana/grafana/releases?per_page=100" \
    | grep -oE '"tag_name": *"v[0-9]+\.[0-9]+\.[0-9]+"' \
    | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' \
    | grep "^$VER_PREFIX\." | sort -uV
}
