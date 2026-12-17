# test-inner.sh : Prometheus 계열(익스포터, prometheus, alertmanager) 설치 → 실행 → 업데이트 → 삭제 검사 (6~9단계)
#   test-rpm.sh 가 공통 부분(검사 함수, 저장소 설정 2~5단계) 뒤에 붙여 컨테이너에서 실행한다.
#   사용 가능: run, check, log / OLD_VER, NEW_VER, REPO_ID, REL, OLD_REL, PKG
#
# - 패키지마다 다른 값(바이너리, 서비스, 포트, 설정 파일, 확인할 메트릭)은 아래 case 에서 정한다.
# - 컨테이너에는 systemd 가 없으므로 서비스 유닛의 User / EnvironmentFile / ExecStart 를 읽어
#   systemd 와 같은 방식($OPTIONS 를 공백으로 나눔)으로 직접 실행한다.
# - DB 익스포터는 DB 없이 실행: 접속 실패를 나타내는 메트릭(mysql_up 0 등)이 나오는지만 확인.

SECRET=""; EXTRA_BIN=""; DATA_DIR=""; CONFIGS=(); MPATH=/metrics; BUILD_INFO=1
case "$PKG" in
  node-exporter)     BIN=node_exporter;     PORT=9100; CONF=/etc/node-exporter/node-exporter.env
                     METRIC='^node_cpu_seconds_total' ;;
  mysqld-exporter)   BIN=mysqld_exporter;   PORT=9104; CONF=/etc/mysqld-exporter/mysqld-exporter.env
                     SECRET=/etc/mysqld-exporter/my.cnf;                     METRIC='^mysql_up 0' ;;
  postgres-exporter) BIN=postgres_exporter; PORT=9187; CONF=/etc/postgres-exporter/postgres-exporter.env
                     SECRET=$CONF;                                           METRIC='^pg_up 0' ;;
  mongodb-exporter)  BIN=mongodb_exporter;  PORT=9216; CONF=/etc/mongodb-exporter/mongodb-exporter.env
                     SECRET=$CONF;                                           METRIC='^mongodb_up\{.*\} 0'
                     BUILD_INFO=0 ;;   # Percona 익스포터는 *_build_info 메트릭이 없음 (버전은 --version 으로 확인)
  sql-exporter)      BIN=sql_exporter;      PORT=9399; CONF=/etc/sql-exporter/sql-exporter.env
                     SECRET=/etc/sql-exporter/sql_exporter.yml;              METRIC='^go_goroutines'
                     CONFIGS=(/etc/sql-exporter/mssql_standard.collector.yml)
                     # /metrics 는 대상 DB 에 접속해야 응답하므로 익스포터 자체 메트릭 경로로 확인
                     MPATH=/sql_exporter_metrics ;;
  prometheus)        BIN=prometheus;        PORT=9090; CONF=/etc/prometheus/prometheus.env
                     EXTRA_BIN=promtool; DATA_DIR=/data/prometheus;          METRIC='^prometheus_tsdb_head_series'
                     CONFIGS=(/etc/prometheus/prometheus.yml) ;;
  alertmanager)      BIN=alertmanager;      PORT=9093; CONF=/etc/alertmanager/alertmanager.env
                     EXTRA_BIN=amtool; DATA_DIR=/data/alertmanager;          METRIC='^alertmanager_cluster_enabled 0'
                     CONFIGS=(/etc/alertmanager/alertmanager.yml) ;;
  *) echo "test-inner.sh: 모르는 패키지 $PKG"; exit 1 ;;
esac
PREFIX=/opt/$PKG
UNIT=/usr/lib/systemd/system/$BIN.service
SVC_USER=$BIN
URL="http://127.0.0.1:$PORT$MPATH"
# 버전 출력 형식: "node_exporter, version 1.13.1 (...)" / mongodb_exporter 는 "Version: v0.55.0"
ver_ok() { $PREFIX/$BIN --version 2>&1 | grep -qE "(version|Version:) v?$1( |\$)"; }

SVC_PID=""
start_svc() {
  local user envf cmd
  user="$(sed -n 's/^User=//p' $UNIT)"
  envf="$(sed -n 's/^EnvironmentFile=-\{0,1\}//p' $UNIT)"
  cmd="$(sed -n 's/^ExecStart=//p' $UNIT)"
  printf '\033[0;36m    $ runuser -u %s -- %s &\033[0m\n' "$user" "$cmd"
  # systemd 처럼: EnvironmentFile 을 읽고 $OPTIONS 를 공백으로 나눠 실행
  runuser -u "$user" -- bash -c "set -a; [ -f '$envf' ] && . '$envf'; set +a; cd /; exec $cmd" >/tmp/svc.log 2>&1 &
  SVC_PID=$!
  for _ in $(seq 1 60); do
    curl -sf -o /dev/null "$URL" && return 0
    kill -0 "$SVC_PID" 2>/dev/null || break
    sleep 1
  done
  echo "    서비스 기동 실패:"; tail -20 /tmp/svc.log | sed 's/^/      /'
  return 1
}
stop_svc() {
  [ -n "$SVC_PID" ] || return 0
  kill "$SVC_PID" 2>/dev/null; wait "$SVC_PID" 2>/dev/null; SVC_PID=""
}
# 실행 확인: 버전 메트릭(<이름>_build_info{version=...})과 패키지별 메트릭
check_running() {  # check_running <버전>
  local v="$1"
  if start_svc; then
    curl -sf "$URL" > /tmp/metrics.out
    check "실행: $MPATH 응답 (포트 $PORT)"         "[ -s /tmp/metrics.out ]"
    [ "$BUILD_INFO" = 1 ] && check "실행 버전 $v (build_info 메트릭)" "grep -qE '_build_info\{.*version=\"v?$v\"' /tmp/metrics.out"
    check "메트릭 $METRIC"                          "grep -qE '$METRIC' /tmp/metrics.out"
    check "서비스 계정 $SVC_USER 로 실행"            "[ \"\$(ps -o user= -p \$(pgrep -f '^$PREFIX/$BIN' | head -1))\" = '$SVC_USER' ]"
    if [ "$PKG" = prometheus ]; then
      check "준비 완료 (/-/ready)"                  "curl -sf http://127.0.0.1:$PORT/-/ready"
      check "쿼리 API (up)"                         "curl -sf 'http://127.0.0.1:$PORT/api/v1/query?query=up' | grep -q '\"status\":\"success\"'"
      check "데이터 기록됨 ($DATA_DIR)"              "ls $DATA_DIR | grep -qE '^(wal|chunks_head)$'"
    fi
    if [ "$PKG" = alertmanager ]; then
      local AMT="amtool --alertmanager.url=http://127.0.0.1:$PORT"
      check "준비 완료 (/-/ready)"                  "curl -sf http://127.0.0.1:$PORT/-/ready"
      check "HA 클러스터 꺼짐 (/api/v2/status)"     "curl -sf http://127.0.0.1:$PORT/api/v2/status | grep -q '\"status\":\"disabled\"'"
      if [ -f /tmp/am-silence ]; then
        check "업데이트 전 만든 silence 유지됨"     "$AMT silence query -q alertname=pkgtest | grep -qx \"\$(cat /tmp/am-silence)\""
      else
        run "$AMT silence add alertname=pkgtest --author=pkgtest --comment=pkgtest --duration=1000h > /tmp/am-silence"
        check "amtool 로 silence 생성"              "[ -s /tmp/am-silence ]"
      fi
    fi
    stop_svc
    # alertmanager 는 종료할 때 silence·알림 기록을 파일로 씀
    [ "$PKG" = alertmanager ] && check "데이터 기록됨 ($DATA_DIR/silences)" "[ -s $DATA_DIR/silences ]"
  else
    FAIL=$((FAIL+1)); FAILED+=("서비스 실행 ($v)")
  fi
}

log "검사 준비: 도구 설치"
run "dnf -y -q install procps-ng >/dev/null"

# ---------- 6) 이전 버전 설치 ----------
log "6) 특정 버전 설치: $PKG-$OLD_VER"
run "yum install -y --best '$PKG-$OLD_VER-${OLD_REL:-$REL}.*' 2>&1 | tail -8"
run "yum list installed $PKG 2>/dev/null | grep -E '^$PKG\.' | sed 's/^/    /'"
check "설치 버전 $OLD_VER"                      "rpm -q --qf '%{VERSION}' $PKG | grep -qx '$OLD_VER'"
check "설치 Release ${OLD_REL:-$REL}"           "rpm -q --qf '%{RELEASE}' $PKG | grep -q '^${OLD_REL:-$REL}\.'"
AUTOSTART_UNITS="$(pkg_units | tr "\n" " ")"
check "서비스 유닛 있음"                       "[ -n \"$AUTOSTART_UNITS\" ]"
check_autostart enabled "설치 시 부팅 자동 기동 등록"
check "설치 저장소 @$REPO_ID"                   "yum list installed $PKG 2>/dev/null | grep -q '@$REPO_ID'"
check "Epoch 2"                                 "rpm -q --qf '%{EPOCH}' $PKG | grep -qx 2"
check "바이너리 $PREFIX/$BIN"                   "[ -x $PREFIX/$BIN ]"
check "$BIN --version = $OLD_VER"               "ver_ok $OLD_VER"
check "$BIN 명령이 PATH 에 있음"                "[ \"\$(command -v $BIN)\" = /usr/local/bin/$BIN ]"
[ -n "$EXTRA_BIN" ] && check "$EXTRA_BIN 명령이 PATH 에 있음" "[ \"\$(command -v $EXTRA_BIN)\" = /usr/local/bin/$EXTRA_BIN ]"
check "서비스 계정 $SVC_USER (로그인 불가)"     "getent passwd $SVC_USER | grep -q ':/sbin/nologin\$'"
check "systemd 유닛 $BIN.service"               "[ -f $UNIT ]"
check "옵션 파일 $CONF"                         "[ -f $CONF ] && grep -q '^OPTIONS=' $CONF"
for c in ${CONFIGS[@]+"${CONFIGS[@]}"}; do check "설정 파일 $c" "[ -f $c ]"; done
if [ -n "$SECRET" ]; then
  check "접속 정보 파일 권한 0640 root:$SVC_USER ($SECRET)" "[ \"\$(stat -c '%a %U %G' $SECRET)\" = '640 root $SVC_USER' ]"
  check "접속 정보에 실제 비밀번호 없음 (예시 값만)" "grep -qE 'CHANGE_ME|prom_password' $SECRET"
fi
[ -n "$DATA_DIR" ] && check "데이터 폴더 $DATA_DIR (0750 $SVC_USER)" "[ \"\$(stat -c '%a %U' $DATA_DIR)\" = '750 $SVC_USER' ]"
[ "$PKG" = prometheus ] && check "promtool check config" "promtool check config /etc/prometheus/prometheus.yml"
if [ "$PKG" = alertmanager ]; then
  check "amtool check-config"                   "amtool check-config /etc/alertmanager/alertmanager.yml"
  # Slack 웹훅·SMTP 비밀번호가 들어가는 파일
  check "alertmanager.yml 권한 0640 root:$SVC_USER" "[ \"\$(stat -c '%a %U %G' /etc/alertmanager/alertmanager.yml)\" = '640 root $SVC_USER' ]"
fi
[ "$PKG" = sql-exporter ] && check "sql_exporter -config.check" \
  "cd /etc/sql-exporter && runuser -u $SVC_USER -- $PREFIX/$BIN -config.file=/etc/sql-exporter/sql_exporter.yml -config.check"
check "라이브러리 누락 없음 (ldd)"              "! ldd $PREFIX/$BIN 2>&1 | grep -q 'not found'"

# ---------- 7) 실행 확인 ----------
log "7) 실행 확인 ($OLD_VER)"
check_running "$OLD_VER"
# 운영자가 고친 설정 (업데이트 후 보존되는지 확인)
echo '# test-marker: 운영자가 수정' >> $CONF
[ -n "$SECRET" ] && [ "$SECRET" != "$CONF" ] && echo '# test-marker: 운영자가 수정' >> $SECRET

# ---------- 8) 업데이트 ----------
# 운영자가 끈 자동 기동이 업데이트 뒤에도 꺼진 채로 남는지 보려고 먼저 끔
[ -n "$AUTOSTART_UNITS" ] && run "systemctl disable -q $AUTOSTART_UNITS"
log "8) 업데이트: yum update $PKG"
run "yum check-update $PKG; [ \$? -eq 100 ]"
run "yum update -y --best $PKG 2>&1 | tail -8"
run "yum list installed $PKG 2>/dev/null | grep -E '^$PKG\.' | sed 's/^/    /'"
check "설치 버전 $NEW_VER"                      "rpm -q --qf '%{VERSION}' $PKG | grep -qx '$NEW_VER'"
check "설치 Release $REL"                       "rpm -q --qf '%{RELEASE}' $PKG | grep -q '^$REL\.'"
check "패키지가 하나만 설치됨"                  "[ \$(rpm -q $PKG | wc -l) -eq 1 ]"
check_autostart disabled "업데이트가 운영자가 끈 자동 기동을 다시 켜지 않음"
check "$BIN --version = $NEW_VER"               "ver_ok $NEW_VER"
check "옵션 파일 보존됨"                        "grep -q 'test-marker' $CONF"
[ -n "$SECRET" ] && check "접속 정보 파일 보존됨 (권한 포함)" \
  "grep -q 'test-marker' $SECRET && [ \"\$(stat -c '%a %U %G' $SECRET)\" = '640 root $SVC_USER' ]"
check "rpm -V: 패키지 파일 변경 없음 (설정 제외)" "! rpm -V --nomtime $PKG | grep -v ' c /'"
check_running "$NEW_VER"

# ---------- 9) 삭제 ----------
[ -n "$AUTOSTART_UNITS" ] && run "systemctl enable -q $AUTOSTART_UNITS"   # 삭제 때 링크가 지워지는지 보려고 다시 켬
log "9) 삭제: yum remove $PKG"
run "yum remove -y $PKG 2>&1 | tail -5"
check "패키지 삭제됨"                           "! rpm -q $PKG"
check_no_autostart_link "삭제 후 자동 기동 링크 없음"
check "$PREFIX 삭제됨"                          "[ ! -e $PREFIX/$BIN ]"
check "명령어 링크 삭제됨"                      "[ ! -e /usr/local/bin/$BIN ]"
check "systemd 유닛 삭제됨"                     "[ ! -f $UNIT ]"
check "수정한 설정은 .rpmsave 로 보존됨"        "grep -q 'test-marker' $CONF.rpmsave"
[ -n "$DATA_DIR" ] && check "데이터 폴더 보존됨 ($DATA_DIR)" "[ -d $DATA_DIR ] && [ -n \"\$(ls -A $DATA_DIR)\" ]"
