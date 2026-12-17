# mongodb-exporter: Percona MongoDB Exporter 0.x 공식 바이너리 → 사내 RPM
#
#   이름     : mongodb-exporter
#   Epoch    : 2      → 사내 패키지 규칙 (mysql, mongodb 와 동일)
#   Release  : N.DBA  → build-rpm.sh 가 --define "dist .DBA" 로 지정
#   저장소   : 메이저 버전별 저장소 ID (mongodb-exporter0)
#
# 구성
#   바이너리 : /opt/mongodb-exporter/mongodb_exporter   (경로에 버전 없음, 업그레이드 시 제자리 교체)
#   명령어   : /usr/local/bin/mongodb_exporter
#   설정     : /etc/mongodb-exporter/mongodb-exporter.env  (접속 주소 MONGODB_URI + 옵션 OPTIONS,
#              0640 root:mongodb_exporter, 비밀번호는 서버에서 직접 입력, 수정해도 업데이트 시 보존)
#   서비스   : mongodb_exporter.service (계정 mongodb_exporter), 포트 9216
#
# 설치 후 사용 순서:
#   yum install mongodb-exporter
#   (MongoDB 에 모니터링 계정 생성 → mongodb-exporter.env 의 MONGODB_URI 수정, 방법은 파일 안 설명)
#   systemctl start mongodb_exporter   (부팅 자동 기동은 설치 때 등록됨)
#   curl -s localhost:9216/metrics | grep '^mongodb_up'      → mongodb_up 1
#
# 업데이트: 실행 중이면 자동으로 재시작
#
# 빌드:
#   sh build-rpm.sh packages/prometheus/mongodb-exporter0/mongodb-exporter0.spec al2023                            → 0.55.0-1.DBA
#   sh build-rpm.sh packages/prometheus/mongodb-exporter0/mongodb-exporter0.spec al2023 --define "app_ver 0.54.0"   → 0.54.0-1.DBA
#
# Release 규칙: 새 버전은 1부터, 같은 버전에서 패키지 내용이 바뀌면 1씩 증가

%{!?app_ver:%global app_ver 0.55.0}
%{!?rel:%global rel 1}
%global major      0
%global repo_name  Percona MongoDB Exporter 0
%global gh_repo    percona/mongodb_exporter
%global upstream   mongodb_exporter
%global tag_v      v
%global prefix_dir /opt/mongodb-exporter
%global conf_dir   %{_sysconfdir}/mongodb-exporter
%global svc        mongodb_exporter
%global svc_user   mongodb_exporter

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

Name:           mongodb-exporter
Epoch:          2
Version:        %{app_ver}
Release:        %{rel}%{?dist}
Summary:        Prometheus exporter for MongoDB metrics (Percona mongodb_exporter)
License:        Apache-2.0
URL:            https://github.com/%{gh_repo}
Source0:        https://github.com/%{gh_repo}/releases/download/%{tag_v}%{app_ver}/%{tarname}.tar.gz
Source1:        mongodb_exporter.service
Source2:        mongodb-exporter.env
ExclusiveArch:  x86_64 aarch64
Requires(pre):  shadow-utils

%description
Percona MongoDB Exporter 0 %{app_ver}, repackaged from the official release
binary (%{tarname}). Installed under %{prefix_dir}.
Connection and options: %{conf_dir}/mongodb-exporter.env (no password included), service: %{svc}.service (port 9216)

%prep
%setup -q -n %{tarname}

%build
# 미리 빌드된 바이너리이므로 빌드 단계 없음

%install
install -D -m 0755 %{upstream} %{buildroot}%{prefix_dir}/%{upstream}
for f in LICENSE NOTICE README.md CHANGELOG; do
  [ -f "$f" ] && install -m 0644 "$f" %{buildroot}%{prefix_dir}/ || :
done
install -d %{buildroot}/usr/local/bin
ln -s ../../..%{prefix_dir}/%{upstream} %{buildroot}/usr/local/bin/%{upstream}
install -D -m 0644 %{SOURCE1} %{buildroot}%{_unitdir}/%{svc}.service
install -D -m 0640 %{SOURCE2} %{buildroot}%{conf_dir}/mongodb-exporter.env

%pre
getent group  %{svc_user} >/dev/null || groupadd -r %{svc_user}
getent passwd %{svc_user} >/dev/null || \
  useradd -r -g %{svc_user} -d / -M -s /sbin/nologin -c "Percona mongodb_exporter" %{svc_user}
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
%attr(0640,root,%{svc_user}) %config(noreplace) %{conf_dir}/mongodb-exporter.env
