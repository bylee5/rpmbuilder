# test-env.sh : test-rpm.sh 가 읽는 Prometheus 계열(익스포터, prometheus, alertmanager) 공용 검사 설정 (호스트에서 source)
#   사용 가능한 변수: SPEC, TARGET_OS, ARCH
#   spec 의 %global 값(major, repo_name, gh_repo, upstream, tag_v)을 읽어 저장소마다 따로 적지 않는다.
#     major     : 저장소가 따라가는 버전 앞부분 (node-exporter1 → 1, prometheus313 → 3.13, alertmanager0 → 0)
#     gh_repo   : GitHub 저장소 (prometheus/node_exporter)
#     upstream  : tarball·바이너리 이름 (node_exporter)
#     tag_v     : 릴리스 태그 앞 글자 (v1.13.1 → v, sql_exporter 처럼 없으면 %{nil})

_spec_global() { sed -n "s/^%global[[:space:]]\{1,\}$1[[:space:]]\{1,\}//p" "$SPEC" | head -1 | sed 's/[[:space:]]*$//'; }

PKG="$(sed -n 's/^Name:[[:space:]]*//p' "$SPEC" | head -1)"   # RPM 패키지 이름
VER_MACRO=app_ver                                             # --define "app_ver X"
VER_PREFIX="$(_spec_global major)"
REPO_NAME="$(_spec_global repo_name)"
_gh_repo="$(_spec_global gh_repo)"
_upstream="$(_spec_global upstream)"
_tag_v="$(_spec_global tag_v)"; [ "$_tag_v" = "%{nil}" ] && _tag_v=""

case "$ARCH" in
  x86_64)  _go_arch=amd64 ;;
  aarch64) _go_arch=arm64 ;;
esac
# spec 의 Source0 과 같아야 함
version_url() { echo "https://github.com/$_gh_repo/releases/download/$_tag_v$1/$_upstream-$1.linux-$_go_arch.tar.gz"; }

# GitHub 릴리스 목록 (정식 릴리스만, VER_PREFIX 로 시작, 낮은 → 높은 순)
list_versions() {
  curl -sf --max-time 60 "https://api.github.com/repos/$_gh_repo/releases?per_page=100" \
    | grep -oE '"tag_name": *"v?[0-9]+\.[0-9]+\.[0-9]+"' \
    | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' \
    | grep "^${VER_PREFIX//./\\.}\." | sort -uV
}
