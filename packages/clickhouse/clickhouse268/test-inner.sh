# test-inner.sh : clickhouse 설치 → 기동 → 업데이트 → 삭제 검사 (6~9단계)
#   test-rpm.sh 가 공통 부분(검사 함수, 저장소 설정 2~5단계) 뒤에 붙여 컨테이너에서 실행한다.
#   사용 가능: run, check, log, start_unit, wait_unit / OLD_VER, NEW_VER, REPO_ID, REL, OLD_REL, PKG

UNIT=/usr/lib/systemd/system/clickhouse-server.service
CONF=/etc/clickhouse-server
DATA=/data/clickhouse
ERRLOG=$DATA/logs/clickhouse-server.err.log
CH="clickhouse-client -q"

run "dnf -y -q install procps-ng >/dev/null"
start_ch() {
  # systemd 의 RuntimeDirectory 대신 직접 생성
  install -d -o clickhouse -g clickhouse /run/clickhouse-server
  start_unit "$UNIT" "$CH 'SELECT 1'" "$ERRLOG" 300
}
# 감시 프로세스가 신호를 전달하지 않으므로(CLICKHOUSE_WATCHDOG_NO_FORWARD) clickhouse 계정 프로세스 전체를 종료
stop_ch() {
  pkill -TERM -u clickhouse 2>/dev/null
  for _ in $(seq 1 120); do pgrep -u clickhouse >/dev/null || break; sleep 1; done
  wait_unit
}
check_running() {  # check_running <버전>
  local v="$1"
  check "실행 버전 $v (SELECT version())"        "[ \"\$($CH 'SELECT version()')\" = '$v' ]"
  check "서비스 계정 clickhouse 로 실행"          "pgrep -u clickhouse -f clickhouse-server >/dev/null"
  check "데이터 경로 $DATA/data/ (system.disks)" "[ \"\$($CH \"SELECT path FROM system.disks WHERE name='default'\")\" = '$DATA/data/' ]"
  check "로그 $DATA/logs 에 기록"                 "[ -s $DATA/logs/clickhouse-server.log ]"
  check "HTTP 포트 8123 (/ping)"                  "curl -sf http://127.0.0.1:8123/ping | grep -q Ok"
  check "벤더 기본 경로 사용 안 함 (/var/lib/clickhouse, /var/log/clickhouse-server 없음)" \
    "[ ! -e /var/lib/clickhouse ] && [ ! -e /var/log/clickhouse-server ]"
}

# ---------- 6) 이전 버전 설치 ----------
log "6) 특정 버전 설치: $PKG-$OLD_VER"
run "yum install -y --best '$PKG-$OLD_VER-${OLD_REL:-$REL}.*' 2>&1 | tail -6"
run "yum list installed $PKG 2>/dev/null | grep -E '^$PKG\.' | sed 's/^/    /'"
check "설치 버전 $OLD_VER"                      "rpm -q --qf '%{VERSION}' $PKG | grep -qx '$OLD_VER'"
check "설치 Release ${OLD_REL:-$REL}"           "rpm -q --qf '%{RELEASE}' $PKG | grep -q '^${OLD_REL:-$REL}\.'"
AUTOSTART_UNITS="$(pkg_units | tr "\n" " ")"
check "서비스 유닛 있음"                       "[ -n \"$AUTOSTART_UNITS\" ]"
check_autostart enabled "설치 시 부팅 자동 기동 등록"
check "설치 저장소 @$REPO_ID"                   "yum list installed $PKG 2>/dev/null | grep -q '@$REPO_ID'"
check "Epoch 2"                                 "rpm -q --qf '%{EPOCH}' $PKG | grep -qx 2"
check "/opt/clickhouse/bin/clickhouse"          "[ -x /opt/clickhouse/bin/clickhouse ]"
check "clickhouse --version = $OLD_VER"         "clickhouse --version | grep -q 'version $OLD_VER'"
for n in clickhouse-client clickhouse-local clickhouse-server ch; do
  check "$n 명령이 PATH 에 있음"                "[ \"\$(command -v $n)\" = /usr/local/bin/$n ]"
done
check "Keeper 제외 (clickhouse-keeper 링크·설정 없음)" \
  "[ ! -e /usr/local/bin/clickhouse-keeper ] && [ ! -e /etc/clickhouse-keeper ] && [ ! -e /usr/lib/systemd/system/clickhouse-keeper.service ]"
check "clickhouse-local 실행"                   "[ \"\$(clickhouse-local -q 'SELECT 1+1')\" = 2 ]"
check "서비스 계정 clickhouse (로그인 불가)"     "getent passwd clickhouse | grep -q ':/sbin/nologin\$'"
check "systemd 유닛 clickhouse-server.service"   "[ -f $UNIT ]"
check "설정 폴더 0750 root:clickhouse"           "[ \"\$(stat -c '%a %U %G' $CONF)\" = '750 root clickhouse' ]"
for f in config.xml users.xml config.d/dba-paths.xml users.d/dba-users.xml; do
  check "설정 $f (0640 root:clickhouse)"         "[ \"\$(stat -c '%a %U %G' $CONF/$f)\" = '640 root clickhouse' ]"
done
check "클라이언트 설정 /etc/clickhouse-client/config.xml" "[ -f /etc/clickhouse-client/config.xml ]"
# 주석의 예시 값은 제외하고, users.d 까지 합친 실제 설정에서 확인
check "default 사용자 비밀번호가 패키지에 없음 (빈 값)" \
  "[ -z \"\$(runuser -u clickhouse -- clickhouse-extract-from-config --config-file=$CONF/users.xml --key=users.default.password)\" ] && ! grep -rq 'password_sha256_hex>[0-9a-f]' $CONF/users.d/"
for d in data logs tmp; do
  check "$DATA/$d (0750 clickhouse)"             "[ \"\$(stat -c '%a %U' $DATA/$d)\" = '750 clickhouse' ]"
done
check "라이브러리 누락 없음 (ldd)"              "! ldd /opt/clickhouse/bin/clickhouse 2>&1 | grep -q 'not found'"
check "설정 문법 (clickhouse-extract-from-config)" \
  "[ \"\$(runuser -u clickhouse -- clickhouse-extract-from-config --config-file=$CONF/config.xml --key=path)\" = '$DATA/data/' ]"

# ---------- 7) 실행 확인 ----------
log "7) 실행 확인 ($OLD_VER)"
if start_ch; then
  check_running "$OLD_VER"
  # ::1, 127.0.0.1 은 system.users 에서 host_names=['localhost'] 로 합쳐 보임 (벤더 기본 ::/0 이면 host_ip=['::/0'])
  check "default 사용자 접속 = 로컬만 (host_names ['localhost'], ::/0 아님)" \
    "[ \"\$($CH \"SELECT empty(host_ip) AND host_names = ['localhost'] FROM system.users WHERE name='default'\")\" = 1 ]"
  run "$CH 'CREATE DATABASE pkgtest'"
  run "$CH 'CREATE TABLE pkgtest.t (id UInt64, s String) ENGINE = MergeTree ORDER BY id'"
  run "$CH \"INSERT INTO pkgtest.t SELECT number, toString(number) FROM numbers(100000)\""
  check "MergeTree 테이블에 100000행 저장"      "[ \"\$($CH 'SELECT count() FROM pkgtest.t')\" = 100000 ]"
  run "$CH \"CREATE USER pkguser IDENTIFIED WITH sha256_password BY 'x' HOST LOCAL\""
  check "SQL 로 만든 사용자 저장 ($DATA/access)" "ls $DATA/access | grep -q ."
  stop_ch
else
  FAIL=$((FAIL+1)); FAILED+=("서버 기동 ($OLD_VER)")
fi
# 운영자가 추가·수정한 설정 (업데이트 후 보존되는지 확인)
echo '<!-- test-marker: 운영자가 수정 -->' >> $CONF/config.d/dba-paths.xml
printf '<clickhouse><max_concurrent_queries>123</max_concurrent_queries></clickhouse>\n' > $CONF/config.d/zz-test.xml
chown root:clickhouse $CONF/config.d/zz-test.xml; chmod 640 $CONF/config.d/zz-test.xml

# ---------- 8) 업데이트 ----------
# 운영자가 끈 자동 기동이 업데이트 뒤에도 꺼진 채로 남는지 보려고 먼저 끔
[ -n "$AUTOSTART_UNITS" ] && run "systemctl disable -q $AUTOSTART_UNITS"
log "8) 업데이트: yum update $PKG"
run "yum check-update $PKG; [ \$? -eq 100 ]"
run "yum update -y --best $PKG 2>&1 | tail -6"
run "yum list installed $PKG 2>/dev/null | grep -E '^$PKG\.' | sed 's/^/    /'"
check "설치 버전 $NEW_VER"                      "rpm -q --qf '%{VERSION}' $PKG | grep -qx '$NEW_VER'"
check "설치 Release $REL"                       "rpm -q --qf '%{RELEASE}' $PKG | grep -q '^$REL\.'"
check "패키지가 하나만 설치됨"                  "[ \$(rpm -q $PKG | wc -l) -eq 1 ]"
check_autostart disabled "업데이트가 운영자가 끈 자동 기동을 다시 켜지 않음"
check "clickhouse --version = $NEW_VER"         "clickhouse --version | grep -q 'version $NEW_VER'"
check "수정한 설정 보존됨 (dba-paths.xml)"       "grep -q 'test-marker' $CONF/config.d/dba-paths.xml"
check "추가한 설정 보존됨 (config.d/zz-test.xml)" "[ -f $CONF/config.d/zz-test.xml ]"
check "rpm -V: 패키지 파일 변경 없음 (설정 제외)" "! rpm -V --nomtime $PKG | grep -v ' c /'"
if start_ch; then
  check_running "$NEW_VER"
  check "업데이트 전 데이터 유지 (100000행)"     "[ \"\$($CH 'SELECT count() FROM pkgtest.t')\" = 100000 ]"
  check "업데이트 전 SQL 사용자 유지"            "[ \"\$($CH \"SELECT count() FROM system.users WHERE name='pkguser'\")\" = 1 ]"
  check "추가 설정 적용 (max_concurrent_queries=123)" \
    "[ \"\$($CH \"SELECT value FROM system.server_settings WHERE name='max_concurrent_queries'\")\" = 123 ]"
  stop_ch
else
  FAIL=$((FAIL+1)); FAILED+=("서버 기동 ($NEW_VER)")
fi

# ---------- 9) 삭제 ----------
[ -n "$AUTOSTART_UNITS" ] && run "systemctl enable -q $AUTOSTART_UNITS"   # 삭제 때 링크가 지워지는지 보려고 다시 켬
log "9) 삭제: yum remove $PKG"
run "yum remove -y $PKG 2>&1 | tail -5"
check "패키지 삭제됨"                           "! rpm -q $PKG"
check_no_autostart_link "삭제 후 자동 기동 링크 없음"
check "/opt/clickhouse 삭제됨"                  "[ ! -e /opt/clickhouse/bin/clickhouse ]"
check "명령어 링크 삭제됨"                      "[ ! -e /usr/local/bin/clickhouse-client ]"
check "systemd 유닛 삭제됨"                     "[ ! -f $UNIT ]"
check "수정한 설정은 .rpmsave 로 보존됨"        "grep -q 'test-marker' $CONF/config.d/dba-paths.xml.rpmsave"
check "데이터 폴더 보존됨 ($DATA/data)"          "[ -d $DATA/data ] && [ -n \"\$(ls -A $DATA/data)\" ]"
