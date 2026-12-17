# test-inner.sh : oracletop 설치 → 실행 → 업데이트 → 삭제 검사 (6~9단계)
#   test-rpm.sh 가 공통 부분(검사 함수, 저장소 설정 2~5단계) 뒤에 붙여 컨테이너에서 실행한다.
#   사용 가능: run, check, log / OLD_VER, NEW_VER, REPO_ID, REL, PKG, TARGET_OS
#   접속 대상: test-env.sh 의 test_setup 이 띄운 Oracle Database Free (ORACLE_TEST_HOST, ORACLE_TEST_PW)
#     CDB 루트(서비스 FREE)와 PDB(FREEPDB1)에 SYSTEM 으로 접속한다.
#   릴리스가 하나뿐이면 OLD_VER = NEW_VER 이고 업데이트 단계(8)는 생략한다.

check_layout() {  # Go 정적 실행 파일 구성
  check "실행 파일 /opt/oracletop/libexec/oracletop" "[ -x /opt/oracletop/libexec/oracletop ]"
  check "필요한 패키지 없음 (Oracle Client 등)" "rpm -qR oracletop | grep -v '^config(oracletop)' >/tmp/req.out; ! grep -qiE 'oracle|libclntsh|instantclient|python' /tmp/req.out"
  check "서드파티 라이선스 포함"             "[ -s /opt/oracletop/licenses/oracletop-THIRD_PARTY_LICENSES ]"
}

# ---------- 6) 이전 버전 설치 ----------
log "6) 특정 버전 설치: oracletop-$OLD_VER"
run "yum install -y --best 'oracletop-$OLD_VER-${OLD_REL:-$REL}.*'"
run "yum list installed oracletop 2>/dev/null | grep -E '^oracletop\.' | sed 's/^/    /'"
check "설치 버전 $OLD_VER"                 "rpm -q --qf '%{VERSION}' oracletop | grep -qx '$OLD_VER'"
check "설치 Release ${OLD_REL:-$REL}"      "rpm -q --qf '%{RELEASE}' oracletop | grep -q '^${OLD_REL:-$REL}\.'"
check "설치 저장소 @$REPO_ID"              "yum list installed oracletop 2>/dev/null | grep -q '@$REPO_ID'"
check "Epoch 2"                            "rpm -q --qf '%{EPOCH}' oracletop | grep -qx 2"
check_layout
check "/opt/oracletop/bin/oracletop"       "[ -x /opt/oracletop/bin/oracletop ]"
check "/usr/local/bin/oracletop → /opt/oracletop/bin/oracletop" \
  "[ \"\$(readlink -f /usr/local/bin/oracletop)\" = /opt/oracletop/bin/oracletop ]"
check "oracletop 이 PATH 에서 실행됨"      "command -v oracletop | grep -qx /usr/local/bin/oracletop"
check "oracletop --version = $OLD_VER"     "oracletop --version | grep -qx 'oracletop $OLD_VER'"
check "설정 파일 /etc/oracletop/oracletop.ini (noreplace)" \
  "rpm -qc oracletop | grep -qx /etc/oracletop/oracletop.ini && [ -f /etc/oracletop/oracletop.ini ]"
check "모니터링 계정 예시 포함 (ini.example)" "grep -q 'CREATE USER c##monitor' /opt/oracletop/oracletop.ini.example"

# ---------- 7) 실행 ----------
log "7) 실행 확인 ($OLD_VER)"
export ORACLE_PASSWORD="$ORACLE_TEST_PW"
CDB="system@$ORACLE_TEST_HOST:1521/FREE"
PDB="system@$ORACLE_TEST_HOST:1521/FREEPDB1"
printf '    Oracle 기동 대기 (%s, 최대 6분)' "$ORACLE_TEST_HOST"
for _ in $(seq 1 120); do
  timeout 20 oracletop -b -m S -c 1 "$CDB" >/dev/null 2>&1 && break
  printf '.'; sleep 3
done
echo
check "batch 접속 (CDB 루트, S 모드)"      "timeout 60 oracletop -b -m S -c 1 -i 1 $CDB >/tmp/b1.out 2>&1; grep -q . /tmp/b1.out"
run "sed 's/^/    /' /tmp/b1.out | head -5"
check "batch 접속 (CDB, 세션 Q 모드)"      "timeout 60 oracletop -b -m Q -c 1 --idle $CDB >/tmp/bq.out 2>&1"
check "batch 접속 (테이블스페이스 D 모드)" "timeout 60 oracletop -b -m D -c 1 $CDB >/tmp/bd.out 2>&1; grep -qi 'SYSTEM' /tmp/bd.out"
check "batch 접속 (PDB FREEPDB1)"          "timeout 60 oracletop -b -m S -c 1 $PDB >/tmp/bp.out 2>&1; grep -q . /tmp/bp.out"
check "설정 파일 없이 --list (빈 목록)"    "oracletop --list >/tmp/list.out 2>&1"
cat >> /etc/oracletop/oracletop.ini <<EOF

[server:local-test]
server = $ORACLE_TEST_HOST:1521/FREE
user = system
groups = test

[server:local-pdb]
server = $ORACLE_TEST_HOST/FREEPDB1
user = system
groups = test
EOF
check "/etc 설정의 서버가 --list 에 보임"  "oracletop --list >/tmp/list.out 2>&1; grep -q 'local-test' /tmp/list.out"
check "batch 접속 (설정 파일의 서버 이름)" "timeout 60 oracletop -b -m Q -c 1 -i 1 local-test >/tmp/b2.out 2>&1"
check "batch 접속 (그룹, A 모드 2회)"      "timeout 90 oracletop -b -m A -c 2 -i 1 -g test >/tmp/b3.out 2>&1; grep -q local-test /tmp/b3.out && grep -q local-pdb /tmp/b3.out"
check "ORACLETOP_PASSWORD_<NAME> 으로 비밀번호 전달" \
  "env -u ORACLE_PASSWORD ORACLETOP_PASSWORD_LOCAL_TEST=\"\$ORACLE_TEST_PW\" timeout 60 oracletop -b -m S -c 1 local-test >/dev/null 2>&1"
check "잘못된 비밀번호는 로그인 실패 안내" "! ORACLE_PASSWORD=wrong timeout 60 oracletop -b -c 1 $CDB </dev/null >/tmp/bad.out 2>&1; grep -qiE 'ORA-01017|invalid' /tmp/bad.out"
id tester >/dev/null 2>&1 || useradd -m tester
check "일반 사용자도 실행 가능"            "runuser -u tester -- env ORACLE_PASSWORD=\"\$ORACLE_PASSWORD\" timeout 60 /usr/local/bin/oracletop -b -m S -c 1 $CDB >/dev/null 2>&1"
check "일반 사용자 실행 시 /opt 에 쓰지 않음" "[ -z \"\$(find /opt/oracletop -newer /tmp/b1.out -user tester)\" ]"
check "~/.oracletop.ini 가 /etc 보다 우선" \
  "runuser -u tester -- sh -c 'printf \"[server:mine]\nserver = $ORACLE_TEST_HOST/FREE\n\" > ~/.oracletop.ini; oracletop --list' 2>&1 | grep -q mine"
check "설정 파일의 password 키는 거부"     "! ORACLETOP_CONFIG=/tmp/bad.ini sh -c 'printf \"[server:x]\nserver = h/s\npassword = x\n\" > /tmp/bad.ini; oracletop --list' >/dev/null 2>&1"

# ---------- 8) 업데이트 ----------
if [ "$OLD_VER" = "$NEW_VER" ]; then
  log "8) 업데이트 검사 생략: 저장소의 릴리스가 하나뿐 ($NEW_VER)"
else
  log "8) 업데이트: yum update oracletop"
  run "yum check-update oracletop; [ \$? -eq 100 ]"
  run "yum update -y --best oracletop"   # --best: 의존성 문제로 건너뛰지 않고 실패로 처리
  run "yum list installed oracletop 2>/dev/null | grep -E '^oracletop\.' | sed 's/^/    /'"
  check "설치 버전 $NEW_VER"               "rpm -q --qf '%{VERSION}' oracletop | grep -qx '$NEW_VER'"
  check "패키지가 하나만 설치됨"           "[ \$(rpm -q oracletop | wc -l) -eq 1 ]"
  check_layout
  check "oracletop --version = $NEW_VER"   "oracletop --version | grep -qx 'oracletop $NEW_VER'"
  check "수정한 설정 파일 유지 (noreplace)" "grep -q 'local-test' /etc/oracletop/oracletop.ini"
  check "명령어 링크 유지"                 "[ \"\$(readlink -f /usr/local/bin/oracletop)\" = /opt/oracletop/bin/oracletop ]"
  check "batch 접속"                       "timeout 60 oracletop -b -m S -c 1 $CDB >/dev/null 2>&1"
fi

# ---------- 9) 삭제 ----------
log "9) 삭제: yum remove oracletop"
run "yum remove -y oracletop"
check "패키지 삭제됨"                      "! rpm -q oracletop"
check "/opt/oracletop 삭제됨"              "[ ! -e /opt/oracletop ]"
check "/usr/local/bin/oracletop 링크 삭제됨" "[ ! -e /usr/local/bin/oracletop ] && [ ! -L /usr/local/bin/oracletop ]"
check "수정한 설정 파일은 .rpmsave 로 보존" "[ -f /etc/oracletop/oracletop.ini.rpmsave ]"
check "사용자 설정 ~/.oracletop.ini 유지"  "[ -f /home/tester/.oracletop.ini ]"
