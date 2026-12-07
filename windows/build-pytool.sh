#!/usr/bin/env bash
# =============================================================================
# windows/build-pytool.sh : Python 으로 만든 *top 도구의 Windows 설치 묶음(zip) 만들기
#
# 사용법: sh windows/build-pytool.sh <저장소 ID> [버전]
#   저장소 ID: mysqltop0 | postgresqltop0 | mongodbtop0 | mssqltop0
#   버전 생략 시 최신 버전 (test-env.sh 의 list_versions, RPM 과 같은 방법)
#
# 결과 (S3 의 windows/<저장소 ID> 에 그대로 올림):
#   dist/windows/<저장소 ID>/<패키지>-<버전>-windows-x86_64.zip
#   dist/windows/<저장소 ID>/SHA256SUMS, LATEST
#
# zip 내용 (install-pytool.ps1 이 서버의 Python 으로 venv 를 만들고 인터넷 없이 설치):
#   wheels/          도구 + 의존성의 Windows(win_amd64) 휠. Python 3.9 ~ 3.14 용을 모두 담는다
#                    (psycopg-binary, pyodbc, windows-curses 처럼 Python 버전별로 다른 휠이 있음)
#   PACKAGE          name / version / command / pythons(휠이 모두 있는 Python 버전)
#   <패키지>.ini.example   설정 예시 (소스에 있으면)
#
# 소스는 RPM 과 같은 Git 태그 tarball (sources/ 에 받아 둠). 의존성은 빌드 시점의 PyPI 최신 호환 버전.
# 이미 있는 버전의 zip 은 다시 만들지 않는다 (배포된 파일을 바꾸지 않음). 다시 만들려면 직접 지우고 실행.
# 빌드는 python 컨테이너에서 한다 (PY_IMAGE, 기본 python:3.13-slim). docker 또는 podman 필요.
#
# 환경변수: PY_IMAGE, PY_VERSIONS (기본 "3.9 3.10 3.11 3.12 3.13 3.14"), CONTAINER_RUNTIME
# =============================================================================
set -euo pipefail
if [ -z "${BASH_VERSION:-}" ]; then exec bash "$0" "$@"; fi

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"
REPO_ID="${1:?사용법: sh windows/build-pytool.sh <저장소 ID> [버전]}"
WANT_VER="${2:-}"
PY_IMAGE="${PY_IMAGE:-python:3.13-slim}"
PY_VERSIONS="${PY_VERSIONS:-3.9 3.10 3.11 3.12 3.13 3.14}"

log() { printf '\033[1;36m==> %s\033[0m\n' "$*"; }
die() { printf '\033[1;31mERROR: %s\033[0m\n' "$*" >&2; exit 1; }

case "$REPO_ID" in mysqltop0|postgresqltop0|mongodbtop0|mssqltop0) ;; *) die "대상이 아닙니다: $REPO_ID (mysqltop0, postgresqltop0, mongodbtop0, mssqltop0)" ;; esac
SPEC="$(ls packages/*/"$REPO_ID"/"$REPO_ID".spec 2>/dev/null | head -1)"
[ -n "$SPEC" ] || die "spec 이 없습니다: packages/*/$REPO_ID/$REPO_ID.spec"
TARGET_OS=al2023; ARCH=x86_64
# shellcheck disable=SC1090
. "$(dirname "$SPEC")/test-env.sh"           # PKG, VER_PREFIX, version_url, list_versions
. lib/versions.sh
RUNTIME="${CONTAINER_RUNTIME:-$(command -v docker >/dev/null && echo docker || echo podman)}"
command -v "$RUNTIME" >/dev/null || die "docker 또는 podman 이 필요합니다."

VER="$WANT_VER"
[ -n "$VER" ] || VER="$(available_versions 1 | tail -1)"
[ -n "$VER" ] || die "버전을 확인하지 못했습니다."
OUT_DIR="$ROOT_DIR/dist/windows/$REPO_ID"
ZIP="$PKG-$VER-windows-x86_64.zip"
TAR="$PKG-$VER.tar.gz"
mkdir -p "$OUT_DIR" sources

log "$REPO_ID: $PKG $VER → dist/windows/$REPO_ID/$ZIP"
if [ -f "$OUT_DIR/$ZIP" ]; then
  echo "    이미 있음 (다시 만들지 않음)"
else
  if [ ! -s "sources/$TAR" ]; then
    echo "    소스 받기: $(version_url "$VER")"
    curl -fsSL --retry 3 -o "sources/$TAR.part" "$(version_url "$VER")" && mv "sources/$TAR.part" "sources/$TAR"
  fi
  WORK="$(mktemp -d "$ROOT_DIR/_build/pytool-$REPO_ID.XXXX" 2>/dev/null || { mkdir -p _build; mktemp -d "$ROOT_DIR/_build/pytool-$REPO_ID.XXXX"; })"
  trap 'rm -rf "$WORK"' EXIT
  log "휠 받기 (컨테이너 $PY_IMAGE, Python $PY_VERSIONS)"
  "$RUNTIME" run --rm -e HOME=/tmp -e PIP_DISABLE_PIP_VERSION_CHECK=1 -e PIP_ROOT_USER_ACTION=ignore \
    -e PKG="$PKG" -e VER="$VER" -e TAR="$TAR" -e ZIP="$ZIP" -e PY_VERSIONS="$PY_VERSIONS" \
    -v "$ROOT_DIR/sources/$TAR":/src/"$TAR":ro,z -v "$WORK":/w:z \
    "$PY_IMAGE" bash -euo pipefail -c '
      d=/w/$PKG-$VER-windows-x86_64; mkdir -p $d/wheels
      # 도구 휠 (순수 Python)
      pip wheel -q --no-deps -w $d/wheels /src/$TAR
      tool=$(ls $d/wheels/*.whl | head -1)
      # pip 은 sys_platform 조건(windows-curses, psycopg 의 tzdata 등)을 빌드 컨테이너(linux) 기준으로 평가하므로
      # 의존성은 uv 로 Windows 기준으로 풀고(버전 확정), pip 으로 그 휠만 받는다.
      pip install -q uv
      ok=""
      for pv in $PY_VERSIONS; do
        if echo "$PKG @ file://$tool" | uv pip compile -q --python-platform windows --python-version $pv \
             --no-header --no-annotate --only-binary :all: - -o /tmp/req-$pv.txt >/tmp/dl.log 2>&1 \
           && grep -v "^$PKG @" /tmp/req-$pv.txt > /tmp/deps-$pv.txt \
           && pip download -q --no-deps --only-binary=:all: --platform win_amd64 --implementation cp --python-version $pv \
             -d $d/wheels -r /tmp/deps-$pv.txt >>/tmp/dl.log 2>&1; then
          ok="$ok $pv"; echo "    Python $pv: OK"
        else
          echo "    Python $pv: 휠 없음 (제외)"; tail -2 /tmp/dl.log | sed "s/^/      /"
        fi
      done
      [ -n "$ok" ] || { echo "ERROR: 모든 Python 버전에서 휠을 받지 못했습니다" >&2; exit 1; }
      tar xzf /src/$TAR -C /tmp
      ex=$(ls /tmp/$PKG-$VER/*.ini.example 2>/dev/null | head -1 || true)
      [ -n "$ex" ] && cp "$ex" $d/$PKG.ini.example
      printf "name=%s\nversion=%s\ncommand=%s\npythons=%s\n" "$PKG" "$VER" "$PKG" "${ok# }" > $d/PACKAGE
      echo "    휠 목록:"; ls $d/wheels | sed "s/^/      /"
      cd /w && python3 -c "import shutil,sys; shutil.make_archive(sys.argv[1][:-4], \"zip\", \".\", sys.argv[2])" "$ZIP" "$PKG-$VER-windows-x86_64"
    '
  mv "$WORK/$ZIP" "$OUT_DIR/$ZIP"
  echo "    저장: dist/windows/$REPO_ID/$ZIP ($(du -h "$OUT_DIR/$ZIP" | cut -f1))"
fi

# ---------- SHA256SUMS / LATEST ----------
cd "$OUT_DIR"
ls "$PKG"-*-windows-x86_64.zip | sort -V | xargs sha256sum > SHA256SUMS
ls "$PKG"-*-windows-x86_64.zip | sed "s/^$PKG-//; s/-windows-x86_64\.zip\$//" | sort -V | tail -1 > LATEST
log "SHA256SUMS ($(wc -l < SHA256SUMS) 개), LATEST = $(cat LATEST)"
sed 's/^/    /' SHA256SUMS
