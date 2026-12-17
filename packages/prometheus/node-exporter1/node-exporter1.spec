# node-exporter: Prometheus Node Exporter 1.x 공식 바이너리 → 사내 RPM
#
#   이름     : node-exporter
#   Epoch    : 2      → 사내 패키지 규칙 (mysql, mongodb 와 동일)
#   Release  : N.DBA  → build-rpm.sh 가 --define "dist .DBA" 로 지정
#   저장소   : 메이저 버전별 저장소 ID (node-exporter1)
#
# 구성
#   바이너리 : /opt/node-exporter/node_exporter   (경로에 버전 없음, 업그레이드 시 제자리 교체)
#   명령어   : /usr/local/bin/node_exporter
#   설정     : /etc/node-exporter/node-exporter.env  (실행 옵션 OPTIONS, 수정해도 업데이트 시 보존)
#   서비스   : node_exporter.service (계정 node_exporter), 포트 9100
#
# 설치 후 사용 순서:
#   yum install node-exporter
#   systemctl start node_exporter   (부팅 자동 기동은 설치 때 등록됨)
#   curl -s localhost:9100/metrics | head
#
# 업데이트: 실행 중이면 자동으로 재시작 (익스포터는 상태가 없어 바로 재시작해도 됨)
#
# 빌드:
#   sh build-rpm.sh packages/prometheus/node-exporter1/node-exporter1.spec al2023                            → 1.13.1-1.DBA
#   sh build-rpm.sh packages/prometheus/node-exporter1/node-exporter1.spec al2023 --define "app_ver 1.13.0"   → 1.13.0-1.DBA
#
# Release 규칙: 새 버전은 1부터, 같은 버전에서 패키지 내용이 바뀌면 1씩 증가

%{!?app_ver:%global app_ver 1.13.1}
%{!?rel:%global rel 1}
%global major      1
%global repo_name  Prometheus Node Exporter 1
%global gh_repo    prometheus/node_exporter
%global upstream   node_exporter
%global tag_v      v
%global prefix_dir /opt/node-exporter
%global conf_dir   %{_sysconfdir}/node-exporter
%global svc        node_exporter
%global svc_user   node_exporter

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

Name:           node-exporter
Epoch:          2
Version:        %{app_ver}
Release:        %{rel}%{?dist}
Summary:        Prometheus exporter for hardware and OS metrics (node_exporter)
License:        Apache-2.0
URL:            https://github.com/%{gh_repo}
Source0:        https://github.com/%{gh_repo}/releases/download/%{tag_v}%{app_ver}/%{tarname}.tar.gz
Source1:        node_exporter.service
Source2:        node-exporter.env
ExclusiveArch:  x86_64 aarch64
Requires(pre):  shadow-utils

%description
Prometheus Node Exporter %{app_ver}, repackaged from the official release
binary (%{tarname}). Installed under %{prefix_dir}.
Options: %{conf_dir}/node-exporter.env, service: %{svc}.service (port 9100)

%prep
%setup -q -n %{tarname}

%build
# 미리 빌드된 바이너리이므로 빌드 단계 없음

%install
install -D -m 0755 %{upstream} %{buildroot}%{prefix_dir}/%{upstream}
for f in LICENSE NOTICE; do
  [ -f "$f" ] && install -m 0644 "$f" %{buildroot}%{prefix_dir}/ || :
done
install -d %{buildroot}/usr/local/bin
ln -s ../../..%{prefix_dir}/%{upstream} %{buildroot}/usr/local/bin/%{upstream}
install -D -m 0644 %{SOURCE1} %{buildroot}%{_unitdir}/%{svc}.service
install -D -m 0644 %{SOURCE2} %{buildroot}%{conf_dir}/node-exporter.env

%pre
getent group  %{svc_user} >/dev/null || groupadd -r %{svc_user}
getent passwd %{svc_user} >/dev/null || \
  useradd -r -g %{svc_user} -d / -M -s /sbin/nologin -c "Prometheus node_exporter" %{svc_user}
exit 0

%post
systemctl daemon-reload >/dev/null 2>&1 || :
# 최초 설치 때만 부팅 자동 기동 등록 (지금 기동하지는 않음). 업데이트 때는 운영자가 정한 enable/disable 을 그대로 둔다.
if [ $1 -eq 1 ]; then
  systemctl enable %{svc}.service >/dev/null 2>&1 || :
fi

%preun
if [ $1 -eq 0 ]; then
  systemctl disable --now %{svc}.service >/dev/null 2>&1 || :
fi

%postun
systemctl daemon-reload >/dev/null 2>&1 || :
# 업데이트: 실행 중일 때만 재시작
if [ $1 -ge 1 ]; then
  systemctl try-restart %{svc}.service >/dev/null 2>&1 || :
fi

%files
%{prefix_dir}
/usr/local/bin/%{upstream}
%{_unitdir}/%{svc}.service
%dir %{conf_dir}
%config(noreplace) %{conf_dir}/node-exporter.env
