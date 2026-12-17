# test-inner.sh : dba-agent 설치 → 등록·실행 → 업데이트 → 삭제 검사 (6~9단계)
#   test-rpm.sh 가 공통 부분(검사 함수, 저장소 설정 2~5단계) 뒤에 붙여 컨테이너에서 실행한다.
#   사용 가능: run, check, log / OLD_VER, NEW_VER, REPO_ID, REL, PKG, TARGET_OS
#   등록 검사: 같은 버전의 dba-controller 를 릴리스 tarball 에서 받아(sha256 확인) 이 컨테이너에서
#     메모리 저장소(개발용)로 띄우고, 설치한 agent 를 토큰으로 등록해 online 이 되는지 본다.
#   systemd 가 없는 컨테이너라 서비스 대신 바이너리를 직접 띄운다.
#   릴리스가 하나뿐이면 OLD_VER = NEW_VER 이고 업데이트 단계(8)는 생략한다.

# 검사 도구: tar(controller tarball), pkill
run "dnf -y -q install tar gzip procps-ng >/dev/null"

CTL_DIR=/root/ctl   # /tmp 는 noexec 일 수 있음
# ---------- 검사용 controller (메모리 저장소) ----------
start_controller() {  # start_controller <버전>
  local v="$1" t="dba-controller-$1.linux-amd64"
  rm -rf "$CTL_DIR"; mkdir -p "$CTL_DIR/state" "$CTL_DIR/keys" /run/dba-controller
  curl -sfL --retry 3 -o "$CTL_DIR/$t.tar.gz" "https://github.com/bylee5/dbaagent/releases/download/v$v/$t.tar.gz" \
    && curl -sfL --retry 3 -o "$CTL_DIR/$t.tar.gz.sha256" "https://github.com/bylee5/dbaagent/releases/download/v$v/$t.tar.gz.sha256" \
    && (cd "$CTL_DIR" && sha256sum -c --quiet "$t.tar.gz.sha256") \
    && tar xzf "$CTL_DIR/$t.tar.gz" -C "$CTL_DIR" || return 1
  chmod 0755 "$CTL_DIR/$t/dba-controller" "$CTL_DIR/$t/dbactl"   # 릴리스 tarball 의 실행 파일이 0644
  cat > "$CTL_DIR/c.yaml" <<EOF
agent_listen: "127.0.0.1:8443"
server_names: [localhost]
controller_url: https://localhost:8443
operator_socket: /run/dba-controller/api.sock
operator_group: root
admins: [root]
state_dir: $CTL_DIR/state
master_key_file: $CTL_DIR/keys/master.key
store:
  type: memory
EOF
  ("$CTL_DIR/$t/dba-controller" --config "$CTL_DIR/c.yaml" >"$CTL_DIR/c.log" 2>&1 &)
  for _ in $(seq 1 30); do [ -S /run/dba-controller/api.sock ] && return 0; sleep 1; done
  return 1
}
dbactl() { "$CTL_DIR"/dba-controller-*/dbactl "$@"; }

# ---------- 6) 이전 버전 설치 ----------
log "6) 특정 버전 설치: dba-agent-$OLD_VER"
run "yum install -y --best 'dba-agent-$OLD_VER-${OLD_REL:-$REL}.*'"
run "yum list installed dba-agent 2>/dev/null | grep -E '^dba-agent\.' | sed 's/^/    /'"
check "설치 버전 $OLD_VER"                 "rpm -q --qf '%{VERSION}' dba-agent | grep -qx '$OLD_VER'"
check "설치 Release ${OLD_REL:-$REL}"      "rpm -q --qf '%{RELEASE}' dba-agent | grep -q '^${OLD_REL:-$REL}\.'"
check "설치 저장소 @$REPO_ID"              "yum list installed dba-agent 2>/dev/null | grep -q '@$REPO_ID'"
check "Epoch 2"                            "rpm -q --qf '%{EPOCH}' dba-agent | grep -qx 2"
AUTOSTART_UNITS="$(pkg_units | tr "\n" " ")"
check "서비스 유닛 있음 (dba-agent.service)" "[ \"$AUTOSTART_UNITS\" = 'dba-agent.service ' ]"
check_autostart enabled "설치 시 부팅 자동 기동 등록"
check "유닛: 종료 코드 78 은 재시작 안 함"  "grep -qx 'RestartPreventExitStatus=78' /usr/lib/systemd/system/dba-agent.service"
check "/usr/local/bin/dba-agent → /opt/dba-agent/dba-agent" \
  "[ \"\$(readlink -f /usr/local/bin/dba-agent)\" = /opt/dba-agent/dba-agent ]"
check "dba-agent -version = $OLD_VER"      "dba-agent -version | grep -qx '$OLD_VER'"
check "설정 /etc/dba-agent/agent.yaml (noreplace, root 0600)" \
  "rpm -qc dba-agent | grep -qx /etc/dba-agent/agent.yaml && [ \"\$(stat -c '%a %U' /etc/dba-agent/agent.yaml)\" = '600 root' ]"
check "비밀 폴더 /etc/dba-agent/secrets (root 0700)" "[ \"\$(stat -c '%a %U' /etc/dba-agent/secrets)\" = '700 root' ]"
check "필요한 패키지 없음 (정적 실행 파일)" "rpm -qR dba-agent | grep -v '^config(dba-agent)' >/tmp/req.out; ! grep -qiE 'python|libssl|libcrypto' /tmp/req.out"

# ---------- 7) 등록·실행 ----------
log "7) 등록·실행 확인 ($OLD_VER, 같은 버전 controller 를 메모리 저장소로 띄움)"
check "검사용 controller 기동 (릴리스 tarball, sha256 확인)" "start_controller $OLD_VER"
check "토큰 발급 (dbactl agent token)"     "dbactl agent token --host rpmtest-h1 --env dev >/tmp/tok.out 2>&1; grep -q '^bootstrap_token:' /tmp/tok.out"
# agent.yaml 의 필수 5줄을 토큰 출력으로 바꾼다 (설치 후 사용 순서와 같음)
grep -vE '^(controller_url|env|hostname|ca_fingerprint|bootstrap_token):' /etc/dba-agent/agent.yaml > /tmp/agent.yaml
sed -n '/^controller_url:/,$p' /tmp/tok.out >> /tmp/agent.yaml
sed -i 's/^metrics_listen:.*/metrics_listen: "127.0.0.1:9900"/' /tmp/agent.yaml
cat /tmp/agent.yaml > /etc/dba-agent/agent.yaml
check "agent.yaml 수정 후에도 0600 유지"   "[ \"\$(stat -c '%a' /etc/dba-agent/agent.yaml)\" = 600 ]"
install -d -m 0700 /var/lib/dba-agent
# 서비스와 같은 명령 (ExecStart, StateDirectory)
(STATE_DIRECTORY=/var/lib/dba-agent /usr/local/bin/dba-agent --config /etc/dba-agent/agent.yaml >/tmp/agent.log 2>&1 &)
for _ in $(seq 1 30); do dbactl agent list 2>/dev/null | grep -qE '^rpmtest-h1 +dev +online' && break; sleep 1; done
check "agent 등록 후 controller 목록에 online" "dbactl agent list >/tmp/list.out 2>&1; grep -E '^rpmtest-h1 +dev +online' /tmp/list.out || { tail -5 /tmp/agent.log; false; }"
run "sed 's/^/    /' /tmp/list.out"
check "agent 상태 폴더에 인증서 저장 (0700)" "[ \"\$(stat -c '%a' /var/lib/dba-agent)\" = 700 ] && [ -n \"\$(ls -A /var/lib/dba-agent)\" ]"
check "/metrics 응답"                      "curl -sf http://127.0.0.1:9900/metrics >/tmp/metrics.out; grep -q '^# HELP' /tmp/metrics.out"
pkill -x dba-agent; sleep 1

# ---------- 8) 업데이트 ----------
if [ "$OLD_VER" = "$NEW_VER" ]; then
  log "8) 업데이트 검사 생략: 저장소의 릴리스가 하나뿐 ($NEW_VER)"
else
  log "8) 업데이트: yum update dba-agent"
  run "systemctl disable -q $AUTOSTART_UNITS"
  run "yum check-update dba-agent; [ \$? -eq 100 ]"
  run "yum update -y --best dba-agent"
  check "설치 버전 $NEW_VER"               "rpm -q --qf '%{VERSION}' dba-agent | grep -qx '$NEW_VER'"
  check "패키지가 하나만 설치됨"           "[ \$(rpm -q dba-agent | wc -l) -eq 1 ]"
  check_autostart disabled "업데이트가 운영자가 끈 자동 기동을 다시 켜지 않음"
  check "dba-agent -version = $NEW_VER"    "dba-agent -version | grep -qx '$NEW_VER'"
  check "수정한 agent.yaml 유지 (noreplace)" "grep -q 'rpmtest-h1' /etc/dba-agent/agent.yaml"
  check "등록 상태 유지 (상태 폴더)"       "[ -n \"\$(ls -A /var/lib/dba-agent)\" ]"
  run "systemctl enable -q $AUTOSTART_UNITS"
fi

# ---------- 9) 삭제 ----------
log "9) 삭제: yum remove dba-agent"
run "yum remove -y dba-agent"
check "패키지 삭제됨"                      "! rpm -q dba-agent"
check "/opt/dba-agent 삭제됨"              "[ ! -e /opt/dba-agent ]"
check "/usr/local/bin/dba-agent 링크 삭제됨" "[ ! -e /usr/local/bin/dba-agent ] && [ ! -L /usr/local/bin/dba-agent ]"
check "수정한 agent.yaml 은 .rpmsave 로 보존" "[ -f /etc/dba-agent/agent.yaml.rpmsave ]"
check_no_autostart_link "삭제 후 자동 기동 링크 없음"
pkill -f "$CTL_DIR" 2>/dev/null || :
