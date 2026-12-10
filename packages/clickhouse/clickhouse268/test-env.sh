# test-env.sh : test-rpm.sh 가 읽는 clickhouse 검사 설정 (호스트에서 source)
#   사용 가능한 변수: SPEC, TARGET_OS, ARCH

PKG=clickhouse
VER_MACRO=app_ver
VER_PREFIX="$(sed -n 's/^%global[[:space:]]\{1,\}major[[:space:]]\{1,\}//p' "$SPEC" | head -1)"   # 26.8
REPO_NAME="ClickHouse $VER_PREFIX LTS"
# 패치가 거의 매일 나오므로 S3 최신 RPM 을 올린 지 30일이 지나야 새 패치를 배포 (auto/check-updates.sh)
MIN_INTERVAL_DAYS=30

case "$ARCH" in
  x86_64)  _ch_arch=amd64 ;;
  aarch64) _ch_arch=arm64 ;;
esac
# spec 의 Source0 과 같아야 함
version_url() { echo "https://packages.clickhouse.com/tgz/lts/clickhouse-common-static-$1-$_ch_arch.tgz"; }

# GitHub 릴리스 중 LTS 태그(v26.8.60.11-lts)만, 낮은 → 높은 순
list_versions() {
  curl -sf --max-time 60 "https://api.github.com/repos/ClickHouse/ClickHouse/releases?per_page=100" \
    | grep -oE '"tag_name": *"v[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+-lts"' \
    | grep -oE '[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+' \
    | grep "^${VER_PREFIX//./\\.}\." | sort -uV
}
