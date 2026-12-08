# test-inner.sh : mysql-shell 설치 → 실행 → 업데이트 → 삭제 검사 (6~9단계)
#   test-rpm.sh 가 공통 부분(검사 함수, 저장소 설정 2~5단계) 뒤에 붙여 컨테이너에서 실행한다.
#   사용 가능: run, check, log / OLD_VER, NEW_VER, REPO_ID, REL, PKG, TARGET_OS
#   접속 대상: test-env.sh 의 test_setup 이 띄운 MySQL 8.4 (mysql84), 9.7 (mysql97) 보조 컨테이너
#   릴리스가 하나뿐이면 OLD_VER = NEW_VER 이고 업데이트 단계(8)는 생략한다.

P=/opt/mysql-shell
PW="$MYSQL_TEST_PW"
# 접속 실행 (비밀번호 경고 줄은 stderr 라 결과 비교에 영향 없음)
# mysqlsh --version 이 보여 주는 버전: 긴급 수정 릴리스(26.10.0.1)는 앞 세 자리(26.10.0)만 표시됨
shown_ver() { echo "$1" | cut -d. -f1-3; }
msh_sql() { local h="$1"; shift; mysqlsh --sql -h "$h" -u root --password="$PW" "$@"; }

# 검사 도구: find (ldd 전체 검사, /opt 에 새 파일이 생기는지 확인). 없으면 검사가 거짓으로 통과하므로 설치
run "dnf -y -q install findutils >/dev/null"
check "find 사용 가능" "command -v find"

# 일반 사용자 (홈 디렉터리의 ~/.mysqlsh 사용 확인용)
id tester >/dev/null 2>&1 || useradd -m tester

# ---------- 6) 이전 버전 설치 ----------
log "6) 특정 버전 설치: mysql-shell-$OLD_VER"
run "yum install -y --best 'mysql-shell-$OLD_VER-${OLD_REL:-$REL}.*'"
touch /tmp/after-install   # 이후 /opt 에 새로 생기는 파일 확인 기준 (설치된 파일은 tarball 시각이라 더 오래됨)
run "yum list installed mysql-shell 2>/dev/null | grep -E '^mysql-shell\.' | sed 's/^/    /'"
check "설치 버전 $OLD_VER"                 "rpm -q --qf '%{VERSION}' mysql-shell | grep -qx '$OLD_VER'"
check "설치 Release ${OLD_REL:-$REL}"      "rpm -q --qf '%{RELEASE}' mysql-shell | grep -q '^${OLD_REL:-$REL}\.'"
check "설치 저장소 @$REPO_ID"              "yum list installed mysql-shell 2>/dev/null | grep -q '@$REPO_ID'"
check "Epoch 2"                            "rpm -q --qf '%{EPOCH}' mysql-shell | grep -qx 2"
check "$P/bin/mysqlsh"                     "[ -x $P/bin/mysqlsh ]"
check "/usr/local/bin/mysqlsh → $P/bin/mysqlsh" \
  "[ \"\$(readlink -f /usr/local/bin/mysqlsh)\" = $P/bin/mysqlsh ]"
check "mysqlsh 이 PATH 에서 실행됨"        "command -v mysqlsh | grep -qx /usr/local/bin/mysqlsh"
check "mysqlsh --version = $OLD_VER"       "mysqlsh --version | grep -q \"Ver \$(shown_ver $OLD_VER) \""
check "mysqlbinlog 등은 PATH 에 노출 안 됨" "[ ! -e /usr/local/bin/mysqlbinlog ] && [ -x $P/libexec/mysqlsh/mysqlbinlog ]"
check "Provides 에 번들 라이브러리 노출 안 됨" "! rpm -q --provides mysql-shell | grep -q '\\.so'"
check "Requires 에 번들 라이브러리 없음"    "! rpm -q --requires mysql-shell | grep -Eq 'lib(python3|ssl|crypto|ssh|krb5)'"
# 실행 파일과 번들 .so 전체: 번들 안에서도 찾을 수 없는 라이브러리가 없어야 함 (AutoReq 필터 확인)
check "라이브러리 누락 없음 (ldd, 번들 포함 전체)" \
  "find $P -type f \\( -name '*.so*' -o -perm -u+x \\) -exec sh -c '[ \"\$(head -c 4 \"\$1\" | tail -c 3)\" = ELF ] && ldd \"\$1\"' _ {} \\; 2>/dev/null \
     | awk '/not found/ {print \$1}' | sort -u | while read -r l; do [ -n \"\$(find $P -name \"\$l\" -print -quit)\" ] || echo \"\$l\"; done >/tmp/ldd-missing; \
   [ ! -s /tmp/ldd-missing ] || { sed 's/^/      없음: /' /tmp/ldd-missing; false; }"

# ---------- 7) 실행 ----------
log "7) 실행 확인 ($OLD_VER)"
check "JS 모드 (서버 없이)"                "mysqlsh --js -e 'print(1 + 1)' | grep -qx 2"
check "Python 모드 (번들 Python 3)"        "mysqlsh --py -e 'import sys; print(\"%d.%d\" % sys.version_info[:2])' | grep -Eqx '3\\.[0-9]+'"
check "번들 Python 표준 모듈 (ssl, sqlite3, zlib, bz2, ctypes)" \
  "mysqlsh --py -e 'import ssl, sqlite3, zlib, bz2, ctypes, json; print(\"ok\")' | grep -qx ok"

printf '    MySQL 기동 대기 (mysql84, mysql97)'
for _ in $(seq 1 90); do
  msh_sql mysql84 -e 'select 1' >/dev/null 2>&1 && msh_sql mysql97 -e 'select 1' >/dev/null 2>&1 && break
  printf '.'; sleep 2
done
echo
check "MySQL 8.4 접속 (TLS)"               "msh_sql mysql84 -e 'select version()' 2>/dev/null | grep -q '^8\\.4\\.'"
check "MySQL 9.7 접속 (TLS)"               "msh_sql mysql97 -e 'select version()' 2>/dev/null | grep -q '^9\\.7\\.'"
check "TLS 사용 확인 (8.4)"                "msh_sql mysql84 -e \"show status like 'Ssl_version'\" 2>/dev/null | grep -q TLS"
check "X 프로토콜 접속 (9.7, 33060)"       "mysqlsh --js --mysqlx -h mysql97 -u root --password=\"\$PW\" -e 'print(session.sql(\"select 42\").execute().fetchOne()[0])' 2>/dev/null | grep -qx 42"
# 8.4 → 9.7 데이터 이전 (util.dumpSchemas → util.loadDump): Shell 이 두 서버 모두 지원하는지 확인
run "msh_sql mysql84 -e \"create database pkgtest; create table pkgtest.t (id int primary key, v varchar(20)); insert into pkgtest.t values (1,'a'),(2,'b'),(3,'c')\" 2>/dev/null"
check "util.dumpSchemas (8.4)" \
  "rm -rf /tmp/dump; mysqlsh --js -h mysql84 -u root --password=\"\$PW\" -e 'util.dumpSchemas([\"pkgtest\"], \"/tmp/dump\", {threads: 2, showProgress: false})' >/tmp/dump.out 2>&1 || { tail -5 /tmp/dump.out; false; }"
check "util.loadDump (→ 9.7)" \
  "mysqlsh --js -h mysql97 -u root --password=\"\$PW\" -e 'util.loadDump(\"/tmp/dump\", {threads: 2, showProgress: false})' >/tmp/load.out 2>&1 || { tail -5 /tmp/load.out; false; }"
check "9.7 에 이전된 데이터 3건"           "msh_sql mysql97 -e 'select count(*) from pkgtest.t' 2>/dev/null | grep -qx 3"
check "잘못된 비밀번호는 접근 거부"        "! mysqlsh --sql -h mysql84 -u root --password=wrong -e 'select 1' >/tmp/bad.out 2>&1; grep -qi 'access denied' /tmp/bad.out"
check "일반 사용자도 실행 가능"            "runuser -u tester -- env HOME=/home/tester PW=\"\$PW\" sh -c 'mysqlsh --sql -h mysql84 -u root --password=\"\$PW\" -e \"select 1\"' 2>/dev/null | grep -qx 1"
check "사용자 설정은 ~/.mysqlsh 에 생성"   "[ -d /home/tester/.mysqlsh ]"
check "root 실행 시에도 /opt 에 새 파일 없음 (.pyc 미리 생성)" "[ -z \"\$(find $P -newer /tmp/after-install -type f | head -1)\" ]"
check "일반 사용자 실행 시 /opt 에 쓰지 않음" "[ -z \"\$(find $P -user tester)\" ]"

# ---------- 8) 업데이트 ----------
if [ "$OLD_VER" = "$NEW_VER" ] && [ "${OLD_REL:-$REL}" = "$REL" ]; then
  log "8) 업데이트 검사 생략: 저장소의 릴리스가 하나뿐 ($NEW_VER)"
else
  log "8) 업데이트: yum update mysql-shell"
  run "yum check-update mysql-shell; [ \$? -eq 100 ]"
  run "yum update -y --best mysql-shell"   # --best: 의존성 문제로 건너뛰지 않고 실패로 처리
  run "yum list installed mysql-shell 2>/dev/null | grep -E '^mysql-shell\.' | sed 's/^/    /'"
  check "설치 버전 $NEW_VER"               "rpm -q --qf '%{VERSION}' mysql-shell | grep -qx '$NEW_VER'"
  check "패키지가 하나만 설치됨"           "[ \$(rpm -q mysql-shell | wc -l) -eq 1 ]"
  check "mysqlsh --version = $NEW_VER"     "mysqlsh --version | grep -q \"Ver \$(shown_ver $NEW_VER) \""
  check "명령어 링크 유지"                 "[ \"\$(readlink -f /usr/local/bin/mysqlsh)\" = $P/bin/mysqlsh ]"
  check "MySQL 8.4 접속"                   "msh_sql mysql84 -e 'select 1' 2>/dev/null | grep -qx 1"
  check "MySQL 9.7 접속"                   "msh_sql mysql97 -e 'select 1' 2>/dev/null | grep -qx 1"
  check "Python 모드"                      "mysqlsh --py -e 'print(6 * 7)' | grep -qx 42"
fi

# ---------- 9) 삭제 ----------
log "9) 삭제: yum remove mysql-shell"
run "yum remove -y mysql-shell"
check "패키지 삭제됨"                      "! rpm -q mysql-shell"
check "$P 삭제됨 (실행 중 생긴 파일 없음)" "[ ! -e $P ] || { find $P | head -5 | sed 's/^/      남음: /'; false; }"
check "/usr/local/bin/mysqlsh 링크 삭제됨" "[ ! -e /usr/local/bin/mysqlsh ] && [ ! -L /usr/local/bin/mysqlsh ]"
check "사용자 설정 ~/.mysqlsh 유지"        "[ -d /home/tester/.mysqlsh ]"
