# clickhouse: ClickHouse 26.8 LTS 공식 바이너리(tgz) → 사내 RPM (서버 + 클라이언트 한 패키지, Keeper 제외)
#
#   이름     : clickhouse
#   Epoch    : 2      → 사내 패키지 규칙 (mysql, mongodb 와 동일)
#   Release  : N.DBA  → build-rpm.sh 가 --define "dist .DBA" 로 지정
#   저장소   : LTS 줄별 저장소 ID (clickhouse268 = 26.8.x 만 따라감)
#              다음 LTS(3월·8월)가 나오면 새 폴더(예: clickhouse273)를 만들고 처음 한 번은 수동 업로드.
#   배포 간격: 패치가 거의 매일 나오므로 마지막 배포 후 30일이 지나야 새 패치를 배포 (test-env.sh 의 MIN_INTERVAL_DAYS)
#
# 구성
#   바이너리 : /opt/clickhouse/bin/clickhouse (실행 파일 하나, 이름별 링크로 서버/클라이언트/도구)
#   명령어   : /usr/local/bin/{clickhouse,clickhouse-client,clickhouse-local,ch,...}
#   설정     : /etc/clickhouse-server/config.xml, users.xml   벤더 기본값 (직접 고치지 말 것: 새 버전에서 바뀜)
#              /etc/clickhouse-server/config.d/dba-paths.xml  데이터·로그 경로를 /data/clickhouse 로
#              /etc/clickhouse-server/users.d/dba-users.xml   default 사용자를 로컬 접속으로만 제한
#              운영 설정은 config.d/, users.d/ 에 파일을 추가 (모두 noreplace, 업데이트 시 보존)
#              /etc/clickhouse-client/config.xml              클라이언트 기본값
#   데이터   : /data/clickhouse/{data,logs,tmp,access,user_files,format_schemas,user_scripts,caches}
#              최초 설치 시 생성, 패키지를 지워도 남음
#   서비스   : clickhouse-server.service (계정 clickhouse), 포트 9000(native) 8123(HTTP) 9004(MySQL) 9005(PostgreSQL)
#              벤더 기본값대로 localhost 에서만 받음
#
# 설치 후 사용 순서:
#   yum install clickhouse
#   default 사용자 비밀번호 설정 (패키지에는 넣지 않음):
#     PW='...'; H=$(echo -n "$PW" | sha256sum | cut -d' ' -f1)
#     printf '<clickhouse><users><default><password remove="1"/><password_sha256_hex>%s</password_sha256_hex></default></users></clickhouse>\n' "$H" \
#       > /etc/clickhouse-server/users.d/default-password.xml
#     chown root:clickhouse /etc/clickhouse-server/users.d/default-password.xml; chmod 640 /etc/clickhouse-server/users.d/default-password.xml
#   systemctl start clickhouse-server   (부팅 자동 기동은 설치 때 등록됨)
#   clickhouse-client --password
#   외부 접속: config.d/listen.xml 에 <clickhouse><listen_host>0.0.0.0</listen_host></clickhouse>,
#              users.d 에서 사용자별 <networks> 를 지정 (dba-users.xml 이 default 는 로컬로 막아 둠)
#
# 업데이트: 실행 중인 서버를 재시작하지 않는다 (DB 서버 규칙). yum update clickhouse 후 systemctl restart clickhouse-server
#
# 빌드:
#   sh build-rpm.sh packages/clickhouse/clickhouse268/clickhouse268.spec al2023                               → 26.8.60.11-1.DBA
#   sh build-rpm.sh packages/clickhouse/clickhouse268/clickhouse268.spec al2023 --define "app_ver 26.8.59.11"  → 26.8.59.11-1.DBA
#
# Release 규칙: 새 버전은 1부터, 같은 버전에서 패키지 내용이 바뀌면 1씩 증가

%{!?app_ver:%global app_ver 26.8.60.11}
%{!?rel:%global rel 1}
%global major      26.8
%global prefix_dir /opt/clickhouse
%global conf_dir   %{_sysconfdir}/clickhouse-server
%global data_dir   /data/clickhouse
%global svc        clickhouse-server
%global svc_user   clickhouse
# build-rpm.sh 가 tgz 3개를 벤더가 올린 <URL>.sha512 와 비교 (불일치면 빌드 중단)
%global source_checksum sha512
# 실행 파일 하나를 이 이름들로 링크 (Keeper 관련 이름은 제외)
%global tools      clickhouse-server clickhouse-client clickhouse-local clickhouse-format clickhouse-compressor clickhouse-benchmark clickhouse-obfuscator clickhouse-extract-from-config clickhouse-chdig ch chl chc chdig

%ifarch x86_64
%global ch_arch    amd64
%endif
%ifarch aarch64
%global ch_arch    arm64
%endif

# --- 미리 빌드된 바이너리 처리 (실행 파일 약 800MB: strip·debuginfo 하지 않음) ---
%global debug_package     %{nil}
%global __os_install_post %{nil}
%global _binary_payload   w3.zstdio
%global _build_id_links   none

Name:           clickhouse
Epoch:          2
Version:        %{app_ver}
Release:        %{rel}%{?dist}
Summary:        ClickHouse %{major} LTS server and client
License:        Apache-2.0
URL:            https://clickhouse.com/
Source0:        https://packages.clickhouse.com/tgz/lts/clickhouse-common-static-%{app_ver}-%{ch_arch}.tgz
Source1:        https://packages.clickhouse.com/tgz/lts/clickhouse-server-%{app_ver}-%{ch_arch}.tgz
Source2:        https://packages.clickhouse.com/tgz/lts/clickhouse-client-%{app_ver}-%{ch_arch}.tgz
Source3:        clickhouse-server.service
Source4:        dba-paths.xml
Source5:        dba-users.xml
ExclusiveArch:  x86_64 aarch64
Requires(pre):  shadow-utils
# 공식 저장소 패키지와 같은 파일(/etc/clickhouse-server 등)을 가짐
Conflicts:      clickhouse-server clickhouse-client clickhouse-common-static

%description
ClickHouse %{app_ver} (%{major} LTS), repackaged from the official
release tarballs: server and client in one package (Keeper not included).
Installed under %{prefix_dir}. Configuration: %{conf_dir}
(config.d/, users.d/), data: %{data_dir}, service: %{svc}.service

%prep
%setup -q -c -n clickhouse-%{app_ver} -a 1 -a 2

%build
# 미리 빌드된 바이너리이므로 빌드 단계 없음

%install
cs=clickhouse-common-static-%{app_ver}; sv=clickhouse-server-%{app_ver}; cl=clickhouse-client-%{app_ver}
install -D -m 0755 $cs/usr/bin/clickhouse %{buildroot}%{prefix_dir}/bin/clickhouse
install -m 0644 $cs/usr/share/doc/clickhouse-common-static/LICENSE %{buildroot}%{prefix_dir}/
install -d %{buildroot}/usr/local/bin
ln -s ../../..%{prefix_dir}/bin/clickhouse %{buildroot}/usr/local/bin/clickhouse
for n in %{tools}; do
  ln -s clickhouse %{buildroot}%{prefix_dir}/bin/$n
  ln -s ../../..%{prefix_dir}/bin/$n %{buildroot}/usr/local/bin/$n
done
# protobuf 기본 스키마: 벤더 설정(google_protos_path)이 가리키는 경로 그대로
install -d %{buildroot}%{_datadir}/clickhouse
cp -a $cs/usr/share/clickhouse/protos %{buildroot}%{_datadir}/clickhouse/
install -d %{buildroot}%{_datadir}/bash-completion/completions
install -m 0644 $cs/usr/share/bash-completion/completions/* %{buildroot}%{_datadir}/bash-completion/completions/
# 설정: 벤더 기본값 + DBA 덮어쓰기 파일
install -D -m 0640 $sv/etc/clickhouse-server/config.xml %{buildroot}%{conf_dir}/config.xml
install -D -m 0640 $sv/etc/clickhouse-server/users.xml  %{buildroot}%{conf_dir}/users.xml
install -D -m 0640 %{SOURCE4} %{buildroot}%{conf_dir}/config.d/dba-paths.xml
install -D -m 0640 %{SOURCE5} %{buildroot}%{conf_dir}/users.d/dba-users.xml
install -D -m 0644 $cl/etc/clickhouse-client/config.xml %{buildroot}%{_sysconfdir}/clickhouse-client/config.xml
install -D -m 0644 %{SOURCE3} %{buildroot}%{_unitdir}/%{svc}.service

%pre
getent group  %{svc_user} >/dev/null || groupadd -r %{svc_user}
getent passwd %{svc_user} >/dev/null || \
  useradd -r -g %{svc_user} -d %{data_dir} -M -s /sbin/nologin -c "ClickHouse server" %{svc_user}
exit 0

%post
# 최초 설치 시에만 데이터 디렉터리 생성 (업그레이드 때는 운영자가 바꾼 권한/경로를 건드리지 않음)
if [ $1 -eq 1 ]; then
  [ -d %{data_dir} ] || install -d -o %{svc_user} -g %{svc_user} -m 0750 %{data_dir}
  for d in data logs tmp; do
    [ -d %{data_dir}/$d ] || install -d -o %{svc_user} -g %{svc_user} -m 0750 %{data_dir}/$d
  done
fi
systemctl daemon-reload >/dev/null 2>&1 || :
# 최초 설치 때만 부팅 자동 기동 등록 (지금 기동하지는 않음). 업데이트 때는 운영자가 정한 enable/disable 을 그대로 둔다.
if [ $1 -eq 1 ]; then
  systemctl enable %{svc}.service >/dev/null 2>&1 || :
fi
# 주의: 실행 중인 서버를 재시작하지 않는다. 업그레이드 후 재시작은 운영 절차로 수행.

%preun
if [ $1 -eq 0 ]; then
  systemctl disable --now %{svc}.service >/dev/null 2>&1 || :
fi

%postun
systemctl daemon-reload >/dev/null 2>&1 || :

%files
%{prefix_dir}
/usr/local/bin/*
%{_datadir}/clickhouse
%{_datadir}/bash-completion/completions/*
%{_unitdir}/%{svc}.service
%dir %attr(0750,root,%{svc_user}) %{conf_dir}
%dir %attr(0750,root,%{svc_user}) %{conf_dir}/config.d
%dir %attr(0750,root,%{svc_user}) %{conf_dir}/users.d
%config(noreplace) %attr(0640,root,%{svc_user}) %{conf_dir}/config.xml
%config(noreplace) %attr(0640,root,%{svc_user}) %{conf_dir}/users.xml
%config(noreplace) %attr(0640,root,%{svc_user}) %{conf_dir}/config.d/dba-paths.xml
%config(noreplace) %attr(0640,root,%{svc_user}) %{conf_dir}/users.d/dba-users.xml
%dir %{_sysconfdir}/clickhouse-client
%config(noreplace) %{_sysconfdir}/clickhouse-client/config.xml
