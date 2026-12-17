# prometheus: Prometheus 3.13 LTS 공식 바이너리 → 사내 RPM
#
#   이름     : prometheus
#   Epoch    : 2      → 사내 패키지 규칙 (mysql, mongodb 와 동일)
#   Release  : N.DBA  → build-rpm.sh 가 --define "dist .DBA" 로 지정
#   저장소   : LTS 줄별 저장소 ID (prometheus313 = 3.13.x 만 따라감)
#              다음 LTS 가 나오면 새 폴더(예: prometheus321)를 만들고 처음 한 번은 수동 업로드.
#
# 구성
#   바이너리 : /opt/prometheus/{prometheus,promtool}   (경로에 버전 없음, 업그레이드 시 제자리 교체)
#   명령어   : /usr/local/bin/prometheus, promtool
#   설정     : /etc/prometheus/prometheus.yml   (수집 대상, 벤더 기본값으로 시작)
#              /etc/prometheus/prometheus.env   (옵션 OPTIONS: 보관 기간 등)
#              두 파일 모두 수정해도 업데이트 시 보존.
#   데이터   : /data/prometheus                 (최초 설치 시 생성, 삭제해도 남음)
#   서비스   : prometheus.service (계정 prometheus), 포트 9090
#
# 설치 후 사용 순서:
#   yum install prometheus
#   vi /etc/prometheus/prometheus.yml       (scrape_configs 에 익스포터 추가)
#   promtool check config /etc/prometheus/prometheus.yml
#   systemctl start prometheus   (부팅 자동 기동은 설치 때 등록됨)
#   설정 변경 반영: systemctl reload prometheus
#
# 업데이트: 실행 중인 서버를 재시작하지 않는다 (DB 서버와 같은 규칙).
#           yum update prometheus 후 systemctl restart prometheus
#
# 빌드:
#   sh build-rpm.sh packages/prometheus/prometheus313/prometheus313.spec al2023                            → 3.13.6-1.DBA
#   sh build-rpm.sh packages/prometheus/prometheus313/prometheus313.spec al2023 --define "app_ver 3.13.5"   → 3.13.5-1.DBA
#
# Release 규칙: 새 버전은 1부터, 같은 버전에서 패키지 내용이 바뀌면 1씩 증가

%{!?app_ver:%global app_ver 3.13.6}
%{!?rel:%global rel 1}
%global major      3.13
%global repo_name  Prometheus 3.13 LTS
%global gh_repo    prometheus/prometheus
%global upstream   prometheus
%global tag_v      v
%global prefix_dir /opt/prometheus
%global conf_dir   %{_sysconfdir}/prometheus
%global data_dir   /data/prometheus
%global svc        prometheus
%global svc_user   prometheus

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

Name:           prometheus
Epoch:          2
Version:        %{app_ver}
Release:        %{rel}%{?dist}
Summary:        Prometheus monitoring system and time series database
License:        Apache-2.0
URL:            https://prometheus.io/
Source0:        https://github.com/%{gh_repo}/releases/download/%{tag_v}%{app_ver}/%{tarname}.tar.gz
Source1:        prometheus.service
Source2:        prometheus.env
ExclusiveArch:  x86_64 aarch64
Requires(pre):  shadow-utils

%description
Prometheus %{app_ver} (3.13 LTS), repackaged from the official release
binary (%{tarname}). Installed under %{prefix_dir}.
Configuration: %{conf_dir}/prometheus.yml, data: %{data_dir},
service: %{svc}.service (port 9090)

%prep
%setup -q -n %{tarname}

%build
# 미리 빌드된 바이너리이므로 빌드 단계 없음

%install
install -d %{buildroot}%{prefix_dir}
install -m 0755 prometheus promtool %{buildroot}%{prefix_dir}/
for f in LICENSE NOTICE; do
  [ -f "$f" ] && install -m 0644 "$f" %{buildroot}%{prefix_dir}/ || :
done
install -d %{buildroot}/usr/local/bin
for n in prometheus promtool; do
  ln -s ../../..%{prefix_dir}/$n %{buildroot}/usr/local/bin/$n
done
install -D -m 0644 %{SOURCE1} %{buildroot}%{_unitdir}/%{svc}.service
install -D -m 0644 %{SOURCE2} %{buildroot}%{conf_dir}/prometheus.env
# 수집 대상: 벤더 기본 설정 (자기 자신만 수집)
install -D -m 0644 prometheus.yml %{buildroot}%{conf_dir}/prometheus.yml

%pre
getent group  %{svc_user} >/dev/null || groupadd -r %{svc_user}
getent passwd %{svc_user} >/dev/null || \
  useradd -r -g %{svc_user} -d %{data_dir} -M -s /sbin/nologin -c "Prometheus server" %{svc_user}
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
/usr/local/bin/prometheus
/usr/local/bin/promtool
%{_unitdir}/%{svc}.service
%dir %{conf_dir}
%config(noreplace) %{conf_dir}/prometheus.env
%config(noreplace) %{conf_dir}/prometheus.yml
