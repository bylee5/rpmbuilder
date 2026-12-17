# test-inner.sh : grafana13 설치 → 실행 → 업데이트 → 삭제 검사 (6~9단계)
#   test-rpm.sh 가 공통 부분(검사 함수, 저장소 설정 2~5단계) 뒤에 붙여 컨테이너에서 실행한다.
#   사용 가능: run, check, log / OLD_VER, NEW_VER, REPO_ID, REL, OLD_REL, PKG
#
# - 컨테이너에는 systemd 가 없으므로 유닛의 User / Environment / ExecStart 로 직접 실행하고,
#   RuntimeDirectory(/run/grafana)는 미리 만들어 둔다.
# - 업데이트 전에 API 로 폴더를 하나 만들어 두고, 업데이트 후에도 남아 있는지(DB 보존·스키마 변환) 확인.

UNIT=/usr/lib/systemd/system/grafana-server.service
INI=/etc/grafana/grafana.ini
DATA=/data/grafana
API=http://127.0.0.1:3000
AUTH="-u admin:admin"

SVC_PID=""
start_grafana() {
  local cmd envs
  cmd="$(sed -n 's/^ExecStart=//p' $UNIT)"
  envs="$(sed -n 's/^Environment=//p' $UNIT | tr '\n' ' ')"
  install -d -o grafana -g grafana -m 0750 /run/grafana
  printf '\033[0;36m    $ runuser -u grafana -- %s &\033[0m\n' "$cmd"
  # shellcheck disable=SC2086
  (cd /opt/grafana && runuser -u grafana -- env $envs $cmd >/tmp/grafana.out 2>&1) &
  SVC_PID=$!
  # 첫 기동은 DB 스키마 생성(수백 단계)으로 오래 걸림 (컨테이너의 sqlite 는 특히 느림)
  for _ in $(seq 1 900); do
    curl -sf $API/api/health 2>/dev/null | grep -q '"database": *"ok"' && return 0
    kill -0 "$SVC_PID" 2>/dev/null || break
    sleep 1
  done
  echo "    grafana 기동 실패:"; tail -20 /tmp/grafana.out | sed 's/^/      /'
  return 1
}
stop_grafana() {
  pkill -f '^/opt/grafana/bin/grafana server' 2>/dev/null
  [ -n "$SVC_PID" ] && wait "$SVC_PID" 2>/dev/null; SVC_PID=""
}
# HTTP 응답 받기: 기동 직후 백그라운드 작업이 sqlite 를 잠그는 동안(SQLITE_BUSY) 잠깐 실패할 수 있어 몇 번 다시 시도
get() {  # get <파일> <curl 인수...>
  local out="$1" i; shift
  for i in $(seq 1 20); do curl -sf -m 30 "$@" > "$out" 2>/dev/null && return 0; sleep 3; done
  return 1
}
check_running() {  # check_running <버전>
  local v="$1"
  if start_grafana; then
    get /tmp/health.out $API/api/health
    get /tmp/org.out    $AUTH $API/api/org
    get /tmp/login.out  $API/login
    get /tmp/plugin.out $AUTH $API/api/plugins/prometheus/settings
    get /tmp/metrics.out $API/metrics
    check "실행 버전 $v (/api/health)"            "grep -q '\"version\": *\"$v\"' /tmp/health.out"
    check "DB 정상 (/api/health database ok)"    "grep -q '\"database\": *\"ok\"' /tmp/health.out"
    check "관리자 로그인 (admin / admin, API)"   "grep -q '\"name\"' /tmp/org.out"
    check "웹 화면 응답 (/login)"                "grep -qi '<html' /tmp/login.out"
    check "번들 플러그인 로드 (prometheus 데이터 소스)" "grep -q '\"id\": *\"prometheus\"' /tmp/plugin.out"
    check "서비스 계정 grafana 로 실행"          "[ \"\$(ps -o user= -p \$(pgrep -f '^/opt/grafana/bin/grafana server' | head -1))\" = grafana ]"
    check "메트릭 (/metrics grafana_build_info $v)" "grep -qE '^grafana_build_info\{.*version=\"$v\"' /tmp/metrics.out"
    check "번들 플러그인 복사됨 (/data/grafana/plugins-bundled, grafana 소유)" \
      "[ -d /data/grafana/plugins-bundled/prometheus ] && [ \"\$(stat -c %U /data/grafana/plugins-bundled/prometheus)\" = grafana ]"
    check "번들 플러그인 권한 오류 없음 (로그)"  "! grep -q 'plugins-bundled.*permission denied' $DATA/logs/grafana.log"
    return 0
  fi
  FAIL=$((FAIL+1)); FAILED+=("grafana 실행 ($v)")
  return 1
}

log "검사 준비: 도구 설치"
run "dnf -y -q install procps-ng >/dev/null"

# ---------- 6) 이전 버전 설치 ----------
log "6) 특정 버전 설치: grafana-$OLD_VER"
run "yum install -y --best 'grafana-$OLD_VER-${OLD_REL:-$REL}.*' 2>&1 | tail -8"
run "yum list installed grafana 2>/dev/null | grep -E '^grafana\.' | sed 's/^/    /'"
check "설치 버전 $OLD_VER"                       "rpm -q --qf '%{VERSION}' grafana | grep -qx '$OLD_VER'"
check "설치 Release ${OLD_REL:-$REL}"            "rpm -q --qf '%{RELEASE}' grafana | grep -q '^${OLD_REL:-$REL}\.'"
AUTOSTART_UNITS="$(pkg_units | tr "\n" " ")"
check "서비스 유닛 있음"                       "[ -n \"$AUTOSTART_UNITS\" ]"
check_autostart enabled "설치 시 부팅 자동 기동 등록"
check "설치 저장소 @$REPO_ID"                    "yum list installed grafana 2>/dev/null | grep -q '@$REPO_ID'"
check "Epoch 2"                                  "rpm -q --qf '%{EPOCH}' grafana | grep -qx 2"
check "grafana --version = $OLD_VER"             "/opt/grafana/bin/grafana --version | grep -q 'version $OLD_VER'"
check "grafana 명령이 PATH 에 있음"              "[ \"\$(command -v grafana)\" = /usr/local/bin/grafana ]"
check "서비스 계정 grafana (로그인 불가)"        "getent passwd grafana | grep -q ':/sbin/nologin\$'"
check "systemd 유닛 grafana-server.service"      "[ -f $UNIT ]"
check "grafana.ini 권한 0640 root:grafana"       "[ \"\$(stat -c '%a %U %G' $INI)\" = '640 root grafana' ]"
check "provisioning 폴더"                        "[ -d /etc/grafana/provisioning/datasources ] && [ -d /etc/grafana/provisioning/dashboards ]"
check "데이터 폴더 $DATA/{data,logs,plugins} (grafana)" \
  "for d in $DATA $DATA/data $DATA/logs $DATA/plugins; do [ \"\$(stat -c '%a %U' \$d)\" = '750 grafana' ] || exit 1; done"
check "기본 설정 /opt/grafana/conf/defaults.ini" "[ -f /opt/grafana/conf/defaults.ini ]"
check "번들 플러그인 포함"                       "[ -d /opt/grafana/data/plugins-bundled/prometheus ]"
check "grafana 라이브러리 누락 없음 (ldd)"       "! ldd /opt/grafana/bin/grafana 2>&1 | grep -q 'not found'"

# ---------- 7) 실행 확인 ----------
log "7) 실행 확인 ($OLD_VER)"
if check_running "$OLD_VER"; then
  check "DB 파일 생성 ($DATA/data/grafana.db)"   "[ -s $DATA/data/grafana.db ]"
  check "로그 파일 생성 ($DATA/logs/grafana.log)" "[ -s $DATA/logs/grafana.log ]"
  check "폴더 만들기 (업데이트 후 보존 확인용)" \
    "curl -sf $AUTH -H 'Content-Type: application/json' -d '{\"uid\":\"pkgtest\",\"title\":\"pkgtest\"}' $API/api/folders | grep -q pkgtest"
  stop_grafana
fi
echo '; test-marker: 운영자가 수정' >> $INI

# ---------- 8) 업데이트 ----------
# 운영자가 끈 자동 기동이 업데이트 뒤에도 꺼진 채로 남는지 보려고 먼저 끔
[ -n "$AUTOSTART_UNITS" ] && run "systemctl disable -q $AUTOSTART_UNITS"
log "8) 업데이트: yum update grafana"
run "yum check-update grafana; [ \$? -eq 100 ]"
run "yum update -y --best grafana 2>&1 | tail -8"
run "yum list installed grafana 2>/dev/null | grep -E '^grafana\.' | sed 's/^/    /'"
check "설치 버전 $NEW_VER"                       "rpm -q --qf '%{VERSION}' grafana | grep -qx '$NEW_VER'"
check "설치 Release $REL"                        "rpm -q --qf '%{RELEASE}' grafana | grep -q '^$REL\.'"
check "패키지가 하나만 설치됨"                   "[ \$(rpm -q grafana | wc -l) -eq 1 ]"
check_autostart disabled "업데이트가 운영자가 끈 자동 기동을 다시 켜지 않음"
check "grafana --version = $NEW_VER"             "/opt/grafana/bin/grafana --version | grep -q 'version $NEW_VER'"
check "grafana.ini 보존됨 (권한 포함)"           "grep -q 'test-marker' $INI && [ \"\$(stat -c '%a %U %G' $INI)\" = '640 root grafana' ]"
check "rpm -V: 패키지 파일 변경 없음 (설정 제외)" "! rpm -V --nomtime grafana | grep -v ' c /'"
if check_running "$NEW_VER"; then
  check "업데이트 전에 만든 폴더 보존됨 (DB 유지)" "curl -sf $AUTH $API/api/folders/pkgtest | grep -q '\"title\": *\"pkgtest\"'"
  stop_grafana
fi

# ---------- 9) 삭제 ----------
[ -n "$AUTOSTART_UNITS" ] && run "systemctl enable -q $AUTOSTART_UNITS"   # 삭제 때 링크가 지워지는지 보려고 다시 켬
log "9) 삭제: yum remove grafana"
run "yum remove -y grafana 2>&1 | tail -5"
check "패키지 삭제됨"                            "! rpm -q grafana"
check_no_autostart_link "삭제 후 자동 기동 링크 없음"
check "/opt/grafana 삭제됨"                      "[ ! -e /opt/grafana/bin/grafana ]"
check "명령어 링크 삭제됨"                       "[ ! -e /usr/local/bin/grafana ]"
check "systemd 유닛 삭제됨"                      "[ ! -f $UNIT ]"
check "수정한 grafana.ini 는 .rpmsave 로 보존됨" "grep -q 'test-marker' $INI.rpmsave"
check "데이터 보존됨 ($DATA/data/grafana.db)"    "[ -s $DATA/data/grafana.db ]"
