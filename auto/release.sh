#!/usr/bin/env bash
# =============================================================================
# auto/release.sh : 새 버전 하나를 빌드 → 검사 → 서명 → S3 업로드
#
# 사용법: auto/release.sh <저장소 ID> <새 버전>
#
#   1) S3 의 최신 RPM(이전 버전)을 검사 저장소로 받음
#   2) test-rpm.sh: 새 버전을 Release 1 로 빌드하고, 이전 버전 설치 → 새 버전 업데이트까지 검사
#      (OLD_REL = S3 에 있는 이전 버전의 Release)
#   3) 검사 통과 시에만 publish-s3.sh push 로 서명·업로드
# 종료 코드 0 = 배포 완료. 실패하면 S3 는 바뀌지 않음.
# =============================================================================
set -euo pipefail
. "$(dirname "$0")/lib.sh"

[ $# -eq 2 ] || die "사용법: $0 <저장소 ID> <새 버전>"
REPO="$1"; NEW="$2"
load_pkg_env "$REPO"

cur="$(latest_in_s3 "$REPO" "$PKG")"
[ -n "$cur" ] || die "S3 에 $REPO 의 기존 RPM 이 없습니다 → 처음은 publish-s3.sh bootstrap 으로 수동 업로드"
read -r OLD OLD_REL <<<"$cur"
if s3_list "$REPO" | rpm_versions "$PKG" | awk '{print $1}' | grep -qxF "$NEW"; then
  die "$PKG $NEW 은 이미 S3 에 있습니다"
fi

TEST_REPO="$STATE_DIR/test/$REPO"
rm -rf "$TEST_REPO"; mkdir -p "$TEST_REPO"
log "이전 버전 받기: $PKG $OLD-$OLD_REL"
aws s3 cp "$S3_YUM/$REPO/" "$TEST_REPO/" --recursive --only-show-errors \
  --exclude '*' --include "$PKG-$OLD-$OLD_REL.*.rpm"
ls "$TEST_REPO/$PKG-$OLD-$OLD_REL".*.rpm >/dev/null 2>&1 || die "이전 버전 RPM 을 받지 못했습니다"

log "빌드·검사: $PKG $OLD-$OLD_REL → $NEW-1"
cd "$ROOT_DIR"
OUT_DIR="$TEST_REPO" REL=1 OLD_REL="$OLD_REL" TARGET_OS="$TARGET_OS" BUILD_MODE=container \
  bash "$ROOT_DIR/test-rpm.sh" "$REPO" "$OLD" "$NEW"

shopt -s nullglob; rpms=("$TEST_REPO/$PKG-$NEW-1".*.rpm); shopt -u nullglob
[ "${#rpms[@]}" -gt 0 ] || die "빌드된 RPM 이 없습니다: $TEST_REPO/$PKG-$NEW-1.*.rpm"

log "배포: ${rpms[*]##*/}"
bash "$AUTO_DIR/publish-s3.sh" push "$REPO" "${rpms[@]}"
rm -rf "$TEST_REPO"
log "완료: $REPO $PKG $NEW-1"
