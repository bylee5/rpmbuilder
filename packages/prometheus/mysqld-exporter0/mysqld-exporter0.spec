# mysqld-exporter: Prometheus MySQL Server Exporter 0.x 공식 바이너리 → 사내 RPM
#
#   이름     : mysqld-exporter
#   Epoch    : 2      → 사내 패키지 규칙 (mysql, mongodb 와 동일)
#   Release  : N.DBA  → build-rpm.sh 가 --define "dist .DBA" 로 지정
#   저장소   : 메이저 버전별 저장소 ID (mysqld-exporter0)
#
# 구성
#   바이너리 : /opt/mysqld-exporter/mysqld_exporter
#   명령어   : /usr/local/bin/mysqld_exporter
#   접속정보 : /etc/mysqld-exporter/my.cnf             (0640 root:mysqld_exporter, 비밀번호는 서버에서 직접 입력)
#   옵션     : /etc/mysqld-exporter/mysqld-exporter.env (OPTIONS)
#   서비스   : mysqld_exporter.service (계정 mysqld_exporter), 포트 9104
#   두 설정 파일 모두 수정해도 업데이트 시 보존.
#
# 설치 후 사용 순서:
#   yum install mysqld-exporter
#   (MySQL 에 모니터링 계정 생성 → /etc/mysqld-exporter/my.cnf 에 비밀번호 입력, 방법은 파일 안 설명)
#   systemctl start mysqld_exporter   (부팅 자동 기동은 설치 때 등록됨)
#   curl -s localhost:9104/metrics | grep '^mysql_up'      → mysql_up 1
#
# 업데이트: 실행 중이면 자동으로 재시작
#
# 빌드:
#   sh build-rpm.sh packages/prometheus/mysqld-exporter0/mysqld-exporter0.spec al2023                            → 0.21.0-1.DBA
#   sh build-rpm.sh packages/prometheus/mysqld-exporter0/mysqld-exporter0.spec al2023 --define "app_ver 0.20.0"   → 0.20.0-1.DBA
#
# Release 규칙: 새 버전은 1부터, 같은 버전에서 패키지 내용이 바뀌면 1씩 증가

%{!?app_ver:%global app_ver 0.21.0}
%{!?rel:%global rel 1}
%global major      0
%global repo_name  Prometheus MySQL Exporter 0
%global gh_repo    prometheus/mysqld_exporter
%global upstream   mysqld_exporter
%global tag_v      v
%global prefix_dir /opt/mysqld-exporter
%global conf_dir   %{_sysconfdir}/mysqld-exporter
%global svc        mysqld_exporter
%global svc_user   mysqld_exporter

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

Name:           mysqld-exporter
Epoch:          2
Version:        %{app_ver}
Release:        %{rel}%{?dist}
Summary:        Prometheus exporter for MySQL server metrics (mysqld_exporter)
License:        Apache-2.0
URL:            https://github.com/%{gh_repo}
Source0:        https://github.com/%{gh_repo}/releases/download/%{tag_v}%{app_ver}/%{tarname}.tar.gz
Source1:        mysqld_exporter.service
Source2:        mysqld-exporter.env
Source3:        my.cnf
ExclusiveArch:  x86_64 aarch64
Requires(pre):  shadow-utils

%description
Prometheus MySQL Server Exporter %{app_ver}, repackaged from the official
release binary (%{tarname}). Installed under %{prefix_dir}.
Connection: %{conf_dir}/my.cnf (no password included),
service: %{svc}.service (port 9104)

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
install -D -m 0644 %{SOURCE2} %{buildroot}%{conf_dir}/mysqld-exporter.env
install -D -m 0640 %{SOURCE3} %{buildroot}%{conf_dir}/my.cnf

%pre
getent group  %{svc_user} >/dev/null || groupadd -r %{svc_user}
getent passwd %{svc_user} >/dev/null || \
  useradd -r -g %{svc_user} -d / -M -s /sbin/nologin -c "Prometheus mysqld_exporter" %{svc_user}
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
if [ $1 -ge 1 ]; then
  systemctl try-restart %{svc}.service >/dev/null 2>&1 || :
fi

%files
%{prefix_dir}
/usr/local/bin/%{upstream}
%{_unitdir}/%{svc}.service
%dir %{conf_dir}
%config(noreplace) %{conf_dir}/mysqld-exporter.env
%attr(0640,root,%{svc_user}) %config(noreplace) %{conf_dir}/my.cnf
