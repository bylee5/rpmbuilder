# test-inner.sh : dba-controller 설치 → 실행 → 업데이트 → 삭제 검사 (6~9단계)
#   test-rpm.sh 가 공통 부분(검사 함수, 저장소 설정 2~5단계) 뒤에 붙여 컨테이너에서 실행한다.
#   사용 가능: run, check, log / OLD_VER, NEW_VER, REPO_ID, REL, PKG, TARGET_OS
#   실행 검사: 메타데이터 DB 없이 메모리 저장소(개발용)로 설정해 서비스와 같은 사용자·그룹으로 띄우고,
#     dbactl (whoami, agent token, agent list) 과 같은 버전 dba-agent 의 등록까지 확인한다.
#   systemd 가 없는 컨테이너라 서비스 대신 바이너리를 직접 띄운다.
#   릴리스가 하나뿐이면 OLD_VER = NEW_VER 이고 업데이트 단계(8)는 생략한다.

# 검사 도구: tar(agent tarball), pkill, runuser
run "dnf -y -q install tar gzip procps-ng util-linux >/dev/null"

# ---------- 서비스처럼 기동 (User=dba-controller, SupplementaryGroups=dba-operators) ----------
start_controller() {
  install -d -o dba-controller -g dba-controller -m 0700 /etc/dba-controller/keys   # ExecStartPre
  install -d -o dba-controller -g dba-controller -m 0755 /run/dba-controller        # RuntimeDirectory
  install -d -o dba-controller -g dba-controller -m 0700 /var/lib/dba-controller    # StateDirectory
  (runuser -u dba-controller -g dba-controller -G dba-operators -- \
     /usr/local/bin/dba-controller --config /etc/dba-controller/controller.yaml >/tmp/ctl.log 2>&1 &)
  for _ in $(seq 1 30); do [ -S /run/dba-controller/api.sock ] && return 0; sleep 1; done
  tail -5 /tmp/ctl.log; return 1
}
stop_controller() { pkill -x dba-controller; sleep 1; }

# ---------- 6) 이전 버전 설치 ----------
log "6) 특정 버전 설치: dba-controller-$OLD_VER"
run "yum install -y --best 'dba-controller-$OLD_VER-${OLD_REL:-$REL}.*'"
run "yum list installed dba-controller 2>/dev/null | grep -E '^dba-controller\.' | sed 's/^/    /'"
check "설치 버전 $OLD_VER"                 "rpm -q --qf '%{VERSION}' dba-controller | grep -qx '$OLD_VER'"
check "설치 Release ${OLD_REL:-$REL}"      "rpm -q --qf '%{RELEASE}' dba-controller | grep -q '^${OLD_REL:-$REL}\.'"
check "설치 저장소 @$REPO_ID"              "yum list installed dba-controller 2>/dev/null | grep -q '@$REPO_ID'"
check "Epoch 2"                            "rpm -q --qf '%{EPOCH}' dba-controller | grep -qx 2"
AUTOSTART_UNITS="$(pkg_units | tr "\n" " ")"
check "서비스 유닛 있음 (dba-controller.service)" "[ \"$AUTOSTART_UNITS\" = 'dba-controller.service ' ]"
check_autostart enabled "설치 시 부팅 자동 기동 등록"
check "서비스 사용자 dba-controller (로그인 불가)" "getent passwd dba-controller | grep -q ':/sbin/nologin\$'"
check "그룹 dba-operators, dba-controller" "getent group dba-operators && getent group dba-controller"
for b in dba-controller dbactl; do
  check "/usr/local/bin/$b → /opt/dba-controller/$b" "[ \"\$(readlink -f /usr/local/bin/$b)\" = /opt/dba-controller/$b ]"
done
check "dba-controller -version = $OLD_VER" "dba-controller -version | grep -qx '$OLD_VER'"
check "dbactl --version = $OLD_VER"        "dbactl --version | grep -q ' $OLD_VER\$'"
check "설정 controller.yaml (noreplace, root:dba-controller 0640)" \
  "rpm -qc dba-controller | grep -qx /etc/dba-controller/controller.yaml && [ \"\$(stat -c '%a %U %G' /etc/dba-controller/controller.yaml)\" = '640 root dba-controller' ]"
check "비밀 폴더 secrets/ (dba-controller 0700)" "[ \"\$(stat -c '%a %U' /etc/dba-controller/secrets)\" = '700 dba-controller' ]"
check "키 폴더 keys/ (dba-controller 0700)"      "[ \"\$(stat -c '%a %U' /etc/dba-controller/keys)\" = '700 dba-controller' ]"
check "필요한 패키지 없음 (정적 실행 파일)" "rpm -qR dba-controller | grep -v '^config(dba-controller)' >/tmp/req.out; ! grep -qiE 'python|mysql|libssl|libcrypto' /tmp/req.out"

# ---------- 7) 실행 ----------
log "7) 실행 확인 ($OLD_VER, 메모리 저장소)"
cat > /etc/dba-controller/controller.yaml <<'EOF'
# rpmtest: 메타데이터 DB 없이 메모리 저장소로 기동 (개발 전용)
agent_listen: "127.0.0.1:8443"
server_names: [localhost]
controller_url: https://localhost:8443
operator_socket: /run/dba-controller/api.sock
operator_group: dba-operators
admins: [root]
state_dir: /var/lib/dba-controller
master_key_file: /etc/dba-controller/keys/master.key
store:
  type: memory
EOF
check "controller.yaml 수정 후에도 0640 root:dba-controller" "[ \"\$(stat -c '%a %U %G' /etc/dba-controller/controller.yaml)\" = '640 root dba-controller' ]"
check "서비스 사용자로 기동 (operator 소켓 생성)" "start_controller"
check "operator 소켓 dba-operators 그룹 0660" "[ \"\$(stat -c '%a %G' /run/dba-controller/api.sock)\" = '660 dba-operators' ]"
check "master key 생성 (dba-controller 0400)" "[ \"\$(stat -c '%a %U' /etc/dba-controller/keys/master.key)\" = '400 dba-controller' ]"
check "CA 생성 (state_dir)"                "[ -n \"\$(ls -A /var/lib/dba-controller)\" ]"
check "dbactl whoami (admins 의 root)"     "dbactl whoami"
check "dbactl agent token"                 "dbactl agent token --host rpmtest-h1 --env dev >/tmp/tok.out 2>&1; grep -q '^bootstrap_token:' /tmp/tok.out"
useradd -m rpmtester 2>/dev/null || :
check "dba-operators 가 아닌 사용자는 소켓 거부" "! runuser -u rpmtester -- dbactl whoami"

# 같은 버전 dba-agent 를 릴리스 tarball 에서 받아(sha256 확인) 등록
A=/root/agent; t="dba-agent-$OLD_VER.linux-amd64"; rm -rf "$A"; mkdir -p "$A/state"
get_agent() {
  curl -sfL --retry 3 -o "$A/$t.tar.gz" "https://github.com/bylee5/dbaagent/releases/download/v$OLD_VER/$t.tar.gz" \
    && curl -sfL --retry 3 -o "$A/$t.tar.gz.sha256" "https://github.com/bylee5/dbaagent/releases/download/v$OLD_VER/$t.tar.gz.sha256" \
    && (cd "$A" && sha256sum -c --quiet "$t.tar.gz.sha256") && tar xzf "$A/$t.tar.gz" -C "$A" && chmod 0755 "$A/$t/dba-agent"   # 릴리스 tarball 의 실행 파일이 0644
}
check "검사용 dba-agent 받기 (릴리스 tarball, sha256 확인)" "get_agent"
{ grep -vE '^(controller_url|env|hostname|ca_fingerprint|bootstrap_token|metrics_listen):' "$A/$t/agent.yaml.example"
  echo 'metrics_listen: ""'
  sed -n '/^controller_url:/,$p' /tmp/tok.out; } > "$A/agent.yaml"
(STATE_DIRECTORY="$A/state" "$A/$t/dba-agent" --config "$A/agent.yaml" >/tmp/agent.log 2>&1 &)
for _ in $(seq 1 30); do dbactl agent list 2>/dev/null | grep -qE '^rpmtest-h1 +dev +online' && break; sleep 1; done
check "agent 등록 후 dbactl agent list 에 online" "dbactl agent list >/tmp/list.out 2>&1; grep -E '^rpmtest-h1 +dev +online' /tmp/list.out || { tail -5 /tmp/agent.log; false; }"
run "sed 's/^/    /' /tmp/list.out"
pkill -x dba-agent; stop_controller

# ---------- 8) 업데이트 ----------
if [ "$OLD_VER" = "$NEW_VER" ]; then
  log "8) 업데이트 검사 생략: 저장소의 릴리스가 하나뿐 ($NEW_VER)"
else
  log "8) 업데이트: yum update dba-controller"
  run "systemctl disable -q $AUTOSTART_UNITS"
  run "yum check-update dba-controller; [ \$? -eq 100 ]"
  run "yum update -y --best dba-controller"
  check "설치 버전 $NEW_VER"               "rpm -q --qf '%{VERSION}' dba-controller | grep -qx '$NEW_VER'"
  check "패키지가 하나만 설치됨"           "[ \$(rpm -q dba-controller | wc -l) -eq 1 ]"
  check_autostart disabled "업데이트가 운영자가 끈 자동 기동을 다시 켜지 않음"
  check "dba-controller -version = $NEW_VER" "dba-controller -version | grep -qx '$NEW_VER'"
  check "수정한 controller.yaml 유지 (noreplace)" "grep -q '^# rpmtest' /etc/dba-controller/controller.yaml"
  check "master key 유지"                  "[ -f /etc/dba-controller/keys/master.key ]"
  check "업데이트 후 기동"                 "start_controller && dbactl whoami"
  stop_controller
  run "systemctl enable -q $AUTOSTART_UNITS"
fi

# ---------- 9) 삭제 ----------
log "9) 삭제: yum remove dba-controller"
run "yum remove -y dba-controller"
check "패키지 삭제됨"                      "! rpm -q dba-controller"
check "/opt/dba-controller 삭제됨"         "[ ! -e /opt/dba-controller ]"
for b in dba-controller dbactl; do
  check "/usr/local/bin/$b 링크 삭제됨"    "[ ! -e /usr/local/bin/$b ] && [ ! -L /usr/local/bin/$b ]"
done
check "수정한 controller.yaml 은 .rpmsave 로 보존" "[ -f /etc/dba-controller/controller.yaml.rpmsave ]"
check "master key 보존 (keys/ 는 삭제 안 함)" "[ -f /etc/dba-controller/keys/master.key ]"
check_no_autostart_link "삭제 후 자동 기동 링크 없음"
