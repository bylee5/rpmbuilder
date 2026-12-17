# alertmanager: Prometheus Alertmanager 0.x 공식 바이너리 → 사내 RPM
#
#   이름     : alertmanager
#   Epoch    : 2      → 사내 패키지 규칙 (mysql, mongodb 와 동일)
#   Release  : N.DBA  → build-rpm.sh 가 --define "dist .DBA" 로 지정
#   저장소   : 메이저 버전별 저장소 ID (alertmanager0)
#
# 구성
#   바이너리 : /opt/alertmanager/{alertmanager,amtool}   (경로에 버전 없음, 업그레이드 시 제자리 교체)
#   명령어   : /usr/local/bin/alertmanager, amtool
#   설정     : /etc/alertmanager/alertmanager.yml   (알림 경로·수신처, 벤더 기본값으로 시작)
#              /etc/alertmanager/alertmanager.env   (옵션 OPTIONS: 포트, HA 클러스터 등)
#              두 파일 모두 수정해도 업데이트 시 보존.
#              alertmanager.yml 에는 Slack 웹훅·SMTP 비밀번호가 들어가므로 0640 root:alertmanager.
#   데이터   : /data/alertmanager                   (silence·알림 기록, 최초 설치 시 생성, 삭제해도 남음)
#   서비스   : alertmanager.service (계정 alertmanager), 포트 9093
#              HA 클러스터(9094)는 기본 꺼짐 → 이중화할 때 alertmanager.env 에서 켬
#
# 설치 후 사용 순서:
#   yum install alertmanager
#   vi /etc/alertmanager/alertmanager.yml     (route, receivers 에 Slack/메일 등 수신처 입력)
#   amtool check-config /etc/alertmanager/alertmanager.yml
#   systemctl start alertmanager   (부팅 자동 기동은 설치 때 등록됨)
#   설정 변경 반영: systemctl reload alertmanager
#   Prometheus 연결: prometheus.yml 의 alerting.alertmanagers 에 localhost:9093 추가
#
# 업데이트: 실행 중인 서버를 재시작하지 않는다 (prometheus 와 같은 규칙).
#           yum update alertmanager 후 systemctl restart alertmanager
#
# 빌드:
#   sh build-rpm.sh packages/prometheus/alertmanager0/alertmanager0.spec al2023                            → 0.35.1-1.DBA
#   sh build-rpm.sh packages/prometheus/alertmanager0/alertmanager0.spec al2023 --define "app_ver 0.35.0"   → 0.35.0-1.DBA
#
# Release 규칙: 새 버전은 1부터, 같은 버전에서 패키지 내용이 바뀌면 1씩 증가

%{!?app_ver:%global app_ver 0.35.1}
%{!?rel:%global rel 1}
%global major      0
%global repo_name  Prometheus Alertmanager 0
%global gh_repo    prometheus/alertmanager
%global upstream   alertmanager
%global tag_v      v
%global prefix_dir /opt/alertmanager
%global conf_dir   %{_sysconfdir}/alertmanager
%global data_dir   /data/alertmanager
%global svc        alertmanager
%global svc_user   alertmanager

%ifarch x86_64
%global go_arch    amd64
%endif
%ifarch aarch64
%global go_arch    arm64
%endif
%global tarname    %{upstream}-%{app_ver}.linux-%{go_arch}

# --- 미리 빌드된 바이너리 처리 ---
%global debug_package     %{nil}
%global __os_install_post %{nil}
%global _binary_payload   w3.zstdio
%global _build_id_links   none

Name:           alertmanager
Epoch:          2
Version:        %{app_ver}
Release:        %{rel}%{?dist}
Summary:        Prometheus Alertmanager (alert routing and notification)
License:        Apache-2.0
URL:            https://prometheus.io/docs/alerting/latest/alertmanager/
Source0:        https://github.com/%{gh_repo}/releases/download/%{tag_v}%{app_ver}/%{tarname}.tar.gz
Source1:        alertmanager.service
Source2:        alertmanager.env
ExclusiveArch:  x86_64 aarch64
Requires(pre):  shadow-utils

%description
Prometheus Alertmanager %{app_ver}, repackaged from the official release
binary (%{tarname}). Installed under %{prefix_dir}.
Configuration: %{conf_dir}/alertmanager.yml, data: %{data_dir},
service: %{svc}.service (port 9093)

%prep
%setup -q -n %{tarname}

%build
# 미리 빌드된 바이너리이므로 빌드 단계 없음

%install
install -d %{buildroot}%{prefix_dir}
install -m 0755 alertmanager amtool %{buildroot}%{prefix_dir}/
for f in LICENSE NOTICE; do
  [ -f "$f" ] && install -m 0644 "$f" %{buildroot}%{prefix_dir}/ || :
done
install -d %{buildroot}/usr/local/bin
for n in alertmanager amtool; do
  ln -s ../../..%{prefix_dir}/$n %{buildroot}/usr/local/bin/$n
done
install -D -m 0644 %{SOURCE1} %{buildroot}%{_unitdir}/%{svc}.service
install -D -m 0644 %{SOURCE2} %{buildroot}%{conf_dir}/alertmanager.env
# 알림 경로: 벤더 기본 설정 (127.0.0.1:5001 웹훅으로 보냄, 실제 수신처는 운영자가 입력)
install -D -m 0640 alertmanager.yml %{buildroot}%{conf_dir}/alertmanager.yml

%pre
getent group  %{svc_user} >/dev/null || groupadd -r %{svc_user}
getent passwd %{svc_user} >/dev/null || \
  useradd -r -g %{svc_user} -d %{data_dir} -M -s /sbin/nologin -c "Prometheus Alertmanager" %{svc_user}
exit 0

%post
# 최초 설치 시에만 데이터 디렉터리 생성 (업그레이드 때는 운영자가 바꾼 권한/경로를 건드리지 않음)
if [ $1 -eq 1 ]; then
  [ -d %{data_dir} ] || install -d -o %{svc_user} -g %{svc_user} -m 0750 %{data_dir}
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
/usr/local/bin/alertmanager
/usr/local/bin/amtool
%{_unitdir}/%{svc}.service
%dir %{conf_dir}
%config(noreplace) %{conf_dir}/alertmanager.env
%config(noreplace) %attr(0640,root,%{svc_user}) %{conf_dir}/alertmanager.yml
