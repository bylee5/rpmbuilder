# test-inner.sh : mysql 공통 설치 → 기동 → 업데이트 → 삭제 검사 (6~9단계)
#   test-rpm.sh 가 공통 부분(검사 함수, 저장소 설정 2~5단계) 뒤에 붙여 컨테이너에서 실행한다.
#   사용 가능: run, check, log, start_unit, wait_unit / OLD_VER, NEW_VER, REPO_ID, REL, PKG

UNIT=/usr/lib/systemd/system/mysqld.service
ERRLOG=/data/mysql/logs/error.log

# 긴급 수정 릴리스(예: 8.4.13.1)의 바이너리는 원래 버전(8.4.13)을 표시하므로 앞 세 자리로 비교
OLD_BIN="$(echo "$OLD_VER" | cut -d. -f1-3)"
NEW_BIN="$(echo "$NEW_VER" | cut -d. -f1-3)"

# 대기 900초: 여러 마이너 버전을 건너뛰는 업데이트(예: 8.4.7 → 8.4.13)는 첫 기동 때 데이터 사전 업그레이드에 수 분 걸림
start_mysqld() { start_unit "$UNIT" "mysqladmin -uroot ping" "$ERRLOG" 900; }
stop_mysqld()  { run "mysqladmin -uroot shutdown"; wait_unit; }

# ---------- 6) 이전 버전 설치 ----------
log "6) 특정 버전 설치: mysql-$OLD_VER"
run "yum install -y --best 'mysql-$OLD_VER-${OLD_REL:-$REL}.*'"
run "yum list installed mysql 2>/dev/null | grep -E '^mysql\.' | sed 's/^/    /'"
check "설치 버전 $OLD_VER"                 "rpm -q --qf '%{VERSION}' mysql | grep -qx '$OLD_VER'"
check "설치 Release ${OLD_REL:-$REL}"                  "rpm -q --qf '%{RELEASE}' mysql | grep -q '^${OLD_REL:-$REL}\.'"
AUTOSTART_UNITS="$(pkg_units | tr "\n" " ")"
check "서비스 유닛 있음"                       "[ -n \"$AUTOSTART_UNITS\" ]"
check_autostart enabled "설치 시 부팅 자동 기동 등록"
check "설치 저장소 @$REPO_ID"              "yum list installed mysql 2>/dev/null | grep -q '@$REPO_ID'"
check "Epoch 2"                            "rpm -q --qf '%{EPOCH}' mysql | grep -qx 2"
check "/opt/mysql/bin/mysqld"              "[ -x /opt/mysql/bin/mysqld ]"
check "mysqld --version = $OLD_BIN"        "/opt/mysql/bin/mysqld --version | grep -q ' $OLD_BIN '"
check "/usr/local/bin/mysql → /opt/mysql/bin/mysql" \
  "[ \"\$(readlink -f /usr/local/bin/mysql)\" = /opt/mysql/bin/mysql ]"
check "mysql 이 PATH 에서 실행됨"          "command -v mysql | grep -qx /usr/local/bin/mysql"
check "alternatives 사용 안 함"            "[ ! -e /etc/alternatives/mysql-client ]"
check "/etc/mysql/my.cnf 설치됨"           "[ -f /etc/mysql/my.cnf ]"
check "mysqld.service 설치됨"              "[ -f $UNIT ]"
check "mysql 계정 생성됨"                  "id mysql"
for d in data logs binlog tmp; do
  check "/data/mysql/$d (mysql 소유)"      "[ \"\$(stat -c %U /data/mysql/$d)\" = mysql ]"
done
check "mysqld 라이브러리 누락 없음 (ldd)"  "! ldd /opt/mysql/bin/mysqld | grep -q 'not found'"
check "mysql 라이브러리 누락 없음 (ldd)"   "! ldd /opt/mysql/bin/mysql  | grep -q 'not found'"

# 메모리 할당기 jemalloc (mysqld.service 의 LD_PRELOAD). 설정이 없는 이전 릴리스는 검사하지 않음
JEMALLOC_LIB=/usr/lib64/libjemalloc.so.2
jemalloc_set() { grep -q "^Environment=LD_PRELOAD=$JEMALLOC_LIB" $UNIT; }
check_jemalloc_pkg() {
  jemalloc_set || { echo "    (이 릴리스는 jemalloc 설정 없음: 검사 생략)"; return 0; }
  check "jemalloc 패키지 설치됨 (Requires)" "rpm -q jemalloc"
  check "$JEMALLOC_LIB 있음"               "[ -f $JEMALLOC_LIB ]"
}
# 실행 중인 mysqld 프로세스의 메모리 맵에 libjemalloc 이 있는지 (컨테이너에 pgrep 이 없을 수 있어 /proc 사용)
#   컨테이너의 root 는 CAP_SYS_PTRACE 가 없어 다른 사용자 프로세스의 maps 를 못 읽으므로 mysql 계정으로 읽는다.
mysqld_uses_jemalloc() {
  local p
  for p in /proc/[0-9]*; do
    [ "$(cat $p/comm 2>/dev/null)" = mysqld ] && runuser -u mysql -- grep -q libjemalloc "$p/maps" 2>/dev/null && return 0
  done
  return 1
}
check_jemalloc_run() {
  jemalloc_set || return 0
  check "mysqld 가 jemalloc 사용 (/proc/<pid>/maps)" "mysqld_uses_jemalloc"
}
check_jemalloc_pkg

# 감사 플러그인 server_audit (LTS 인 mysql84·mysql97 은 반드시 포함, 다른 메이저는 포함된 경우에만 검사)
AUDIT=0
rpm -q --provides mysql | grep -q '^mysql-server-audit ' && AUDIT=1
case "$REPO_ID" in mysql84|mysql97) check "감사 플러그인 포함 (Provides mysql-server-audit)" "[ $AUDIT = 1 ]" ;; esac
# my.cnf 의 감사 설정값 (검사 기대값)
audit_opt() { sed -n "s/^loose-server_audit_$1[[:space:]]*=[[:space:]]*//p" /etc/mysql/my.cnf | tail -1; }
if [ "$AUDIT" = 1 ]; then
  AUDIT_LOG="$(audit_opt file_path)"
  AUDIT_BUF="$(audit_opt buffer_size)"
  AUDIT_ON="$(audit_opt logging)"
  echo "    my.cnf: file_path=$AUDIT_LOG buffer_size=$AUDIT_BUF logging=$AUDIT_ON"
  check "my.cnf 감사 설정: audit.log, 4MB 버퍼, 기본 비활성화" \
    "[ '$AUDIT_LOG' = /data/mysql/logs/audit.log ] && [ '$AUDIT_BUF' = 4194304 ] && [ '$AUDIT_ON' = OFF ]"
  run "rpm -q --provides mysql | grep '^mysql-server-audit' | sed 's/^/    /'"
  check "server_audit.so 설치됨"           "[ -x /opt/mysql/lib/plugin/server_audit.so ]"
  check "server_audit.so 라이브러리 누락 없음 (ldd)" "! ldd /opt/mysql/lib/plugin/server_audit.so | grep -q 'not found'"
  check "my.cnf 에 plugin-load-add = server_audit.so" \
    "grep -Eq '^plugin-load-add[[:space:]]*=[[:space:]]*server_audit\.so' /etc/mysql/my.cnf"
fi
# 감사 플러그인 동작 검사 (서버 기동 후, root 비밀번호 설정 뒤 호출)
check_audit() {
  [ "$AUDIT" = 1 ] || return 0
  check "server_audit ACTIVE, FORCE_PLUS_PERMANENT" \
    "mysql -N -e \"SELECT PLUGIN_STATUS, LOAD_OPTION FROM information_schema.PLUGINS WHERE PLUGIN_NAME='server_audit'\" | grep -qx 'ACTIVE[[:space:]]*FORCE_PLUS_PERMANENT'"
  check "server_audit_file_path = $AUDIT_LOG (my.cnf 값)" \
    "mysql -N -e 'SELECT @@server_audit_file_path' | grep -qx '$AUDIT_LOG'"
  check "server_audit_buffer_size = $AUDIT_BUF (my.cnf 값)" \
    "mysql -N -e 'SELECT @@server_audit_buffer_size' | grep -qx '$AUDIT_BUF'"
  check "server_audit_logging = $AUDIT_ON (my.cnf 값)" \
    "mysql -N -e 'SELECT IF(@@server_audit_logging, \"ON\", \"OFF\")' | grep -qx '$AUDIT_ON'"
  # 비활성화 상태에서는 접속해도 기록하지 않음
  AUDIT_N0="$(cat $AUDIT_LOG 2>/dev/null | wc -l)"
  mysql -N -e 'SELECT 1' >/dev/null 2>&1; sleep 1
  check "비활성화 상태에서는 기록 안 함" \
    "[ \"\$(cat $AUDIT_LOG 2>/dev/null | wc -l)\" -eq $AUDIT_N0 ]"
  # 재기동 없이 켜기 (운영에서 필요할 때 쓰는 방법)
  run "mysql -e 'SET GLOBAL server_audit_logging = ON'"
  check "Server_audit_active = ON (SET GLOBAL 후)" \
    "mysql -N -e \"SHOW GLOBAL STATUS LIKE 'Server_audit_active'\" | grep -Eqi '[[:space:]]ON$'"
  mysql -N -e 'SELECT 1' >/dev/null 2>&1
  mysql -uroot -pwrong-password -N -e 'SELECT 1' >/dev/null 2>&1
  sleep 1   # ASYNC 기록: 파일에 나타나기까지 최대 10ms
  check "감사 로그 생성 (mysql 소유, 0640)" \
    "[ \"\$(stat -c '%U %a' $AUDIT_LOG)\" = 'mysql 640' ]"
  check "감사 로그에 CONNECT 기록"         "grep -q ',root,localhost,[0-9]*,0,CONNECT,' $AUDIT_LOG"
  check "감사 로그에 FAILED_CONNECT 기록 (1045)" "grep -q ',FAILED_CONNECT,.*,1045\$' $AUDIT_LOG"
  check "UNINSTALL PLUGIN 거부 (FORCE_PLUS_PERMANENT)" \
    "! mysql -e 'UNINSTALL PLUGIN server_audit' 2>/dev/null"
  run "tail -3 $AUDIT_LOG | sed 's/^/    /'"
  run "mysql -e 'SET GLOBAL server_audit_logging = $AUDIT_ON'"   # my.cnf 값으로 되돌림
}

# 버퍼 풀·redo 로그 자동 계산 (my.cnf 의 innodb_dedicated_server = ON). 설정이 없는 이전 릴리스는 검사하지 않음
#   컨테이너는 호스트(Docker VM)의 메모리·CPU 를 그대로 보므로 정확한 값 대신 범위로 확인
check_auto_sizing() {
  grep -qE '^innodb_dedicated_server[[:space:]]*=[[:space:]]*ON' /etc/mysql/my.cnf \
    || { echo "    (이 릴리스는 innodb_dedicated_server 설정 없음: 검사 생략)"; return 0; }
  local mem; mem=$(awk '/MemTotal/ {print $2*1024}' /proc/meminfo)
  check "innodb_dedicated_server = ON"     "mysql -N -e 'SELECT @@innodb_dedicated_server' | grep -qx 1"
  check "my.cnf 에 버퍼 풀·redo 직접 지정 없음" \
    "! grep -qE '^innodb_(buffer_pool_size|redo_log_capacity|log_file_size)[[:space:]]*=' /etc/mysql/my.cnf"
  check "버퍼 풀 자동 계산 (메모리의 40~80%)" \
    "mysql -N -e 'SELECT @@innodb_buffer_pool_size' | awk -v m=$mem '{exit !(\$1 >= m*0.4 && \$1 <= m*0.8)}'"
  check "redo 로그 자동 계산 (기본 100MB 아님, 1GB 이상)" \
    "mysql -N -e 'SELECT @@innodb_redo_log_capacity' | awk '{exit !(\$1 >= 1073741824)}'"
  check "자동 계산이 무시되지 않음 (에러 로그에 ignored 경고 없음)" "! grep -q 'innodb_dedicated_server is ignored' $ERRLOG"
  run "mysql -N -e \"SELECT CONCAT('    메모리 ', ROUND($mem/1024/1024/1024,1), 'G, CPU $(nproc) → 버퍼 풀 ', ROUND(@@innodb_buffer_pool_size/1024/1024/1024,2), 'G, redo ', @@innodb_redo_log_capacity DIV 1048576, 'M')\""
}

# ---------- 7) 초기화 / 기동 / 데이터 저장 ----------
log "7) 첫 기동: 자동 초기화 ($OLD_VER)"
check "기동 전 datadir 비어 있음" "[ -z \"\$(ls -A /data/mysql/data)\" ]"
if start_mysqld; then
  check "자동 초기화로 데이터 생성됨"      "[ -d /data/mysql/data/mysql ]"
  check "데이터 파일 mysql 소유"           "[ \"\$(stat -c %U /data/mysql/data/mysql.ibd)\" = mysql ]"
  TMP_PW="$(sed -n 's/.*temporary password is generated for root@localhost: //p' "$ERRLOG" | tail -1)"
  check "임시 root 비밀번호가 에러 로그에 기록됨" "[ -n \"\$TMP_PW\" ]"
  check "임시 비밀번호는 만료 상태 (변경 전 쿼리 거부)" \
    "! mysql -uroot -p\"\$TMP_PW\" -N -e 'SELECT 1' 2>/dev/null"
  run "mysql -uroot -p\"\$TMP_PW\" --connect-expired-password -e \"ALTER USER 'root'@'localhost' IDENTIFIED BY 'PkgTest#2026'\" 2>/dev/null"
  # 이후 접속은 ~/.my.cnf 의 비밀번호 사용 (옵션 파일에서 # 은 주석이므로 따옴표 필수)
  printf '[client]\nuser=root\npassword="PkgTest#2026"\n' > /root/.my.cnf; chmod 600 /root/.my.cnf
  check "서버 버전 $OLD_VER (클라이언트가 my.cnf 소켓으로 접속)" \
    "mysql -N -e 'SELECT VERSION()' | grep -q '^$OLD_BIN'"
  # my.cnf 에 설정한 값이 초기화에 반영됐는지 확인
  LCTN="$(sed -n 's/^lower_case_table_names[[:space:]]*=[[:space:]]*\([0-9]\).*/\1/p' /etc/mysql/my.cnf | tail -1)"
  check "lower_case_table_names = ${LCTN:-0} (my.cnf 값)" \
    "mysql -N -e 'SELECT @@lower_case_table_names' | grep -qx '${LCTN:-0}'"
  check "innodb_page_size = 16384"   "mysql -N -e 'SELECT @@innodb_page_size' | grep -qx 16384"
  check_jemalloc_run
  check_auto_sizing
  check_audit
  run "mysql -uroot -e \"CREATE DATABASE pkgtest; CREATE TABLE pkgtest.t (v VARCHAR(20)); INSERT INTO pkgtest.t VALUES ('$OLD_VER');\""
  stop_mysqld
else
  FAIL=$((FAIL+1)); FAILED+=("mysqld 기동 ($OLD_VER)")
fi

# ---------- 8) 업데이트 ----------
# 운영자가 끈 자동 기동이 업데이트 뒤에도 꺼진 채로 남는지 보려고 먼저 끔
[ -n "$AUTOSTART_UNITS" ] && run "systemctl disable -q $AUTOSTART_UNITS"
log "8) 업데이트: yum update mysql"
echo "# test-marker: 운영자가 수정한 설정" >> /etc/mysql/my.cnf
OLD_SUM="$(sha256sum /opt/mysql/bin/mysqld | cut -d' ' -f1)"
run "yum check-update mysql; [ \$? -eq 100 ]"
run "yum update -y --best mysql"   # --best: 의존성 문제로 건너뛰지 않고 실패로 처리
run "yum list installed mysql 2>/dev/null | grep -E '^mysql\.' | sed 's/^/    /'"
check "설치 버전 $NEW_VER"                 "rpm -q --qf '%{VERSION}' mysql | grep -qx '$NEW_VER'"
check "패키지가 하나만 설치됨"             "[ \$(rpm -q mysql | wc -l) -eq 1 ]"
check_autostart disabled "업데이트가 운영자가 끈 자동 기동을 다시 켜지 않음"
check "mysqld --version = $NEW_BIN"        "/opt/mysql/bin/mysqld --version | grep -q ' $NEW_BIN '"
if [ "$OLD_VER" = "$NEW_VER" ]; then
  # 같은 버전의 새 Release (예: 감사 플러그인만 새로 나와 다시 빌드): 서버 바이너리는 같고 Release 가 바뀜
  check "Release ${OLD_REL:-$REL} → $REL (같은 버전 재빌드)" "rpm -q --qf '%{RELEASE}' mysql | grep -q '^$REL\.'"
  run "rpm -q --provides mysql | grep '^mysql-server-audit' | sed 's/^/    /' || true"
else
  check "mysqld 바이너리 교체됨"           "[ \"\$(sha256sum /opt/mysql/bin/mysqld | cut -d' ' -f1)\" != \"\$OLD_SUM\" ]"
fi
check "수정한 my.cnf 보존됨"               "grep -q 'test-marker' /etc/mysql/my.cnf"
check "명령어 링크 유지"                   "[ \"\$(readlink -f /usr/local/bin/mysql)\" = /opt/mysql/bin/mysql ]"
check "mysqld 라이브러리 누락 없음 (ldd)"  "! ldd /opt/mysql/bin/mysqld | grep -q 'not found'"
check "mysqld.service 에 jemalloc 설정 (LD_PRELOAD)" "jemalloc_set"
check_jemalloc_pkg
if start_mysqld; then
  check "서버 버전 $NEW_BIN"               "mysql -uroot -N -e 'SELECT VERSION()' | grep -q '^$NEW_BIN'"
  check "업데이트 전 데이터 유지"          "mysql -uroot -N -e 'SELECT v FROM pkgtest.t' | grep -qx '$OLD_VER'"
  check "재기동 시 다시 초기화하지 않음"   "[ \$(grep -c 'temporary password' $ERRLOG) -eq 1 ]"
  check_jemalloc_run
  check_auto_sizing
  check_audit
  stop_mysqld
else
  FAIL=$((FAIL+1)); FAILED+=("mysqld 기동 ($NEW_VER)")
fi

# ---------- 9) 삭제 ----------
[ -n "$AUTOSTART_UNITS" ] && run "systemctl enable -q $AUTOSTART_UNITS"   # 삭제 때 링크가 지워지는지 보려고 다시 켬
log "9) 삭제: yum remove mysql"
run "yum remove -y mysql"
check "패키지 삭제됨"                      "! rpm -q mysql"
check_no_autostart_link "삭제 후 자동 기동 링크 없음"
check "/opt/mysql 삭제됨"                  "[ ! -e /opt/mysql/bin/mysqld ]"
check "/usr/local/bin/mysql 링크 삭제됨"   "[ ! -e /usr/local/bin/mysql ] && [ ! -L /usr/local/bin/mysql ]"
check "데이터 보존 (/data/mysql/data)"     "[ -d /data/mysql/data/pkgtest ]"
check "수정한 my.cnf 는 .rpmsave 로 보존"  "grep -q 'test-marker' /etc/mysql/my.cnf.rpmsave"
