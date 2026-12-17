# grafana: Grafana OSS 13.x 공식 tarball → 사내 RPM
#
#   이름     : grafana          (공식 RPM 과 같은 이름. Epoch 2 라 공식 패키지(Epoch 없음)보다 항상 우선)
#   Epoch    : 2      → 사내 패키지 규칙 (mysql, mongodb 와 동일)
#   Release  : N.DBA  → build-rpm.sh 가 --define "dist .DBA" 로 지정
#   저장소   : 메이저 버전별 저장소 ID (grafana13)
#
# 구성 (공식 RPM 의 /usr/share/grafana, /var/lib/grafana 대신 사내 경로 규칙을 따름)
#   프로그램 : /opt/grafana   (bin, conf/defaults.ini, public, 번들 플러그인 data/plugins-bundled)
#   명령어   : /usr/local/bin/grafana   (grafana cli ...)
#   설정     : /etc/grafana/grafana.ini        (0640 root:grafana, 수정해도 업데이트 시 보존)
#              /etc/grafana/provisioning/       (데이터 소스·대시보드 자동 등록, 비어 있음)
#   데이터   : /data/grafana/{data,logs,plugins} (최초 설치 시 생성, 삭제해도 남음. 기본 DB 는 data/grafana.db)
#              /data/grafana/plugins-bundled      (번들 플러그인: 설치·업데이트 때마다 패키지 것으로 다시 복사.
#                                                  Grafana 가 스스로 갱신하므로 쓰기 가능한 곳에 둠, 공식 RPM 과 같은 방식)
#   서비스   : grafana-server.service (계정 grafana), 포트 3000
#   사용 통계 전송·업데이트 확인은 꺼 둠 (grafana.ini [analytics])
#
# 설치 후 사용 순서:
#   yum install grafana
#   vi /etc/grafana/grafana.ini      (필요하면 포트, 외부 주소 root_url, DB 등)
#   systemctl start grafana-server   (부팅 자동 기동은 설치 때 등록됨)
#   http://<서버>:3000  → admin / admin 으로 첫 로그인 후 비밀번호 변경
#
# 업데이트: 실행 중인 서버를 재시작하지 않는다 (DB 서버와 같은 규칙).
#           yum update grafana 후 systemctl restart grafana-server (재시작 때 DB 스키마 자동 변환)
#
# 빌드:
#   sh build-rpm.sh packages/grafana/grafana13/grafana13.spec al2023                             → 13.3.2-1.DBA
#   sh build-rpm.sh packages/grafana/grafana13/grafana13.spec al2023 --define "app_ver 13.3.1"    → 13.3.1-1.DBA
#
# Release 규칙: 새 버전은 1부터, 같은 버전에서 패키지 내용이 바뀌면 1씩 증가

%{!?app_ver:%global app_ver 13.3.2}
%{!?rel:%global rel 1}
%global major      13
%global prefix_dir /opt/grafana
%global conf_dir   %{_sysconfdir}/grafana
%global data_dir   /data/grafana
%global svc        grafana-server
%global svc_user   grafana

%ifarch x86_64
%global go_arch    amd64
%endif
%ifarch aarch64
%global go_arch    arm64
%endif

# --- 미리 빌드된 바이너리 처리 ---
%global debug_package     %{nil}
%global __os_install_post %{nil}
%global _binary_payload   w3.zstdio
%global _build_id_links   none
# 번들 플러그인의 실행 파일·라이브러리를 시스템 전체 의존성/Provides 로 다루지 않음
%global __provides_exclude_from ^%{prefix_dir}/.*$
%global __requires_exclude_from ^%{prefix_dir}/(data|plugins-bundled|public)/.*$

Name:           grafana
Epoch:          2
Version:        %{app_ver}
Release:        %{rel}%{?dist}
Summary:        Grafana OSS: metrics dashboards and visualization
License:        AGPL-3.0-only
URL:            https://grafana.com/oss/grafana/
Source0:        https://dl.grafana.com/oss/release/grafana-%{app_ver}.linux-%{go_arch}.tar.gz
Source1:        grafana-server.service
Source2:        grafana.ini
ExclusiveArch:  x86_64 aarch64
Requires(pre):  shadow-utils

%description
Grafana OSS %{app_ver}, repackaged from the official tarball. Installed under
%{prefix_dir}. Configuration: %{conf_dir}/grafana.ini, data: %{data_dir},
service: %{svc}.service (port 3000)

%prep
%setup -q -n grafana-%{app_ver}

%build
# 미리 빌드된 바이너리이므로 빌드 단계 없음

%install
install -d %{buildroot}%{prefix_dir}
# 도커·패키지 제작용 파일과 문서 원본은 제외
cp -a bin conf public %{buildroot}%{prefix_dir}/
[ -d data ] && cp -a data %{buildroot}%{prefix_dir}/ || :
[ -d plugins-bundled ] && cp -a plugins-bundled %{buildroot}%{prefix_dir}/ || :
for f in LICENSE NOTICE.md README.md VERSION; do
  [ -f "$f" ] && install -m 0644 "$f" %{buildroot}%{prefix_dir}/ || :
done
install -d %{buildroot}/usr/local/bin
ln -s ../../..%{prefix_dir}/bin/grafana %{buildroot}/usr/local/bin/grafana

install -D -m 0644 %{SOURCE1} %{buildroot}%{_unitdir}/%{svc}.service
install -D -m 0640 %{SOURCE2} %{buildroot}%{conf_dir}/grafana.ini
for d in datasources dashboards plugins alerting access-control; do
  install -d %{buildroot}%{conf_dir}/provisioning/$d
done

%pre
getent group  %{svc_user} >/dev/null || groupadd -r %{svc_user}
getent passwd %{svc_user} >/dev/null || \
  useradd -r -g %{svc_user} -d %{data_dir} -M -s /sbin/nologin -c "Grafana server" %{svc_user}
exit 0

%post
# 최초 설치 시에만 데이터 디렉터리 생성 (업그레이드 때는 운영자가 바꾼 권한/경로를 건드리지 않음)
if [ $1 -eq 1 ]; then
  [ -d %{data_dir} ] || install -d -o %{svc_user} -g %{svc_user} -m 0750 %{data_dir}
  for d in data logs plugins; do
    [ -d %{data_dir}/$d ] || install -d -o %{svc_user} -g %{svc_user} -m 0750 %{data_dir}/$d
  done
fi
systemctl daemon-reload >/dev/null 2>&1 || :
# 최초 설치 때만 부팅 자동 기동 등록 (지금 기동하지는 않음). 업데이트 때는 운영자가 정한 enable/disable 을 그대로 둔다.
if [ $1 -eq 1 ]; then
  systemctl enable %{svc}.service >/dev/null 2>&1 || :
fi
# 주의: 실행 중인 서버를 재시작하지 않는다. 업그레이드 후 재시작은 운영 절차로 수행.

%posttrans
# 번들 플러그인을 데이터 폴더로 복사 (패키지 파일은 그대로 두어 rpm -V 가 깨끗하게 유지됨)
# 운영자가 바꾼 grafana.ini 의 bundled_plugins 경로는 따르지 않음: 기본 경로일 때만 사용됨
if [ -d %{prefix_dir}/data/plugins-bundled ] && [ -d %{data_dir} ]; then
  rm -rf %{data_dir}/plugins-bundled
  cp -a %{prefix_dir}/data/plugins-bundled %{data_dir}/plugins-bundled
  chown -R %{svc_user}:%{svc_user} %{data_dir}/plugins-bundled
fi
exit 0

%preun
if [ $1 -eq 0 ]; then
  systemctl disable --now %{svc}.service >/dev/null 2>&1 || :
fi

%postun
systemctl daemon-reload >/dev/null 2>&1 || :

%files
%{prefix_dir}
/usr/local/bin/grafana
%{_unitdir}/%{svc}.service
%attr(0750,root,%{svc_user}) %dir %{conf_dir}
%attr(0640,root,%{svc_user}) %config(noreplace) %{conf_dir}/grafana.ini
%attr(0750,root,%{svc_user}) %dir %{conf_dir}/provisioning
%attr(0750,root,%{svc_user}) %dir %{conf_dir}/provisioning/*
