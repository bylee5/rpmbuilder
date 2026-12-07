#!/usr/bin/env bash
# =============================================================================
# auto/gpg-init.sh : RPM 서명 키 만들기 (서버에서 처음 한 번, root 로 실행)
#
#   - RSA 4096, 만료 없음, 암호 없음 (매일 무인 서명). 개인키는 /root/.gnupg 에만 있음
#   - 공개키를 rpm 에 등록 (publish-s3.sh 의 서명 확인용)
#   - 개인키 백업 파일을 만들어 안내: 사내 금고/USB 로 옮긴 뒤 서버에서는 지울 것
#     (S3 나 git 에 올리지 말 것)
# =============================================================================
set -euo pipefail
. "$(dirname "$0")/lib.sh"

[ "$(id -u)" = 0 ] || die "root 로 실행하세요."
if gpg --list-secret-keys "$GPG_NAME" >/dev/null 2>&1; then
  die "이미 키가 있습니다: $GPG_NAME  (gpg --list-secret-keys 로 확인)"
fi

log "키 생성: $GPG_NAME"
gpg --batch --gen-key <<EOF
Key-Type: RSA
Key-Length: 4096
Key-Usage: sign
Name-Real: $GPG_NAME
Expire-Date: 0
%no-protection
%commit
EOF

pub="$STATE_DIR/keys/$GPG_KEY_FILE_NAME"
mkdir -p "$(dirname "$pub")"
gpg --export --armor "$GPG_NAME" > "$pub"
rpm --import "$pub"

backup="/root/dba-repo-signing-key.SECRET.asc"
(umask 077; gpg --export-secret-keys --armor "$GPG_NAME" > "$backup")

gpg --fingerprint "$GPG_NAME"
cat <<EOF

공개키 : $pub  (다음: auto/publish-s3.sh key 로 S3 에 올림)
개인키 백업 : $backup
  → 사내 금고/USB 등 서버 밖 안전한 곳으로 옮긴 뒤 서버에서 지우세요: shred -u $backup
  → 복구: gpg --import <백업 파일>
EOF
