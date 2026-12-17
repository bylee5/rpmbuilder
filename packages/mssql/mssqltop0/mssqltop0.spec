# mssqltop: Microsoft SQL Server 실시간 모니터 (innotop 스타일 TUI, Go 단일 실행 파일) → 사내 RPM
#
#   이름     : mssqltop
#   Epoch    : 2      → 사내 패키지 규칙 (mysql, mongodb, postgresql 과 동일)
#   Release  : N.DBA  → build-rpm.sh 가 --define "dist .DBA" 로 지정
#   저장소   : 메이저 버전별 저장소 ID (mssqltop0)
#   원본     : https://github.com/bylee5/dbtop  릴리스의 dbtop-<버전>-linux-<CPU>.tar.gz
#              (다섯 도구 postgresqltop·mssqltop·mysqltop·mongodbtop·oracletop 이 한 묶음. 이 RPM 은 mssqltop 만 담음)
#              릴리스의 SHA256SUMS 로 검증한다.
#   이력     : 0.1.x 는 Python 판(별도 저장소 bylee5/mssqltop). 0.2.0 부터 Go 판 → yum update 로 그대로 교체됨
#
# 구성
#   실행 파일 : /opt/mssqltop/libexec/mssqltop  (정적 링크, 필요한 패키지 없음)
#   시작 스크립트 : /opt/mssqltop/bin/mssqltop
#               ~/.mssqltop.ini 가 없으면 /etc/mssqltop/mssqltop.ini 를 쓰도록 MSSQLTOP_CONFIG 를 지정한 뒤 실행 파일을 실행
#   명령어   : /usr/local/bin/mssqltop  (패키지가 링크를 직접 소유)
#   설정     : /etc/mssqltop/mssqltop.ini  (noreplace, 서버 목록. 비밀번호는 넣지 않음)
#              우선순위: --config > MSSQLTOP_CONFIG > ~/.mssqltop.ini > /etc/mssqltop/mssqltop.ini
#   데이터   : 없음
#
# 빌드:
#   sh build-rpm.sh packages/mssql/mssqltop0/mssqltop0.spec al2023                                → 0.3.0-1.DBA
#   sh build-rpm.sh packages/mssql/mssqltop0/mssqltop0.spec al2023 --define "mstop_ver 0.3.0"     → 0.3.0-1.DBA
#
# Release 규칙: 새 버전은 1부터, 같은 버전에서 패키지 내용이 바뀌면 1씩 증가

%{!?mstop_ver:%global mstop_ver 0.3.0}
%{!?rel:%global rel 1}
%global major      0
%global tool       mssqltop
%global prefix_dir /opt/mssqltop
%global conf_dir   /etc/mssqltop

%ifarch x86_64
%global goarch amd64
%endif
%ifarch aarch64
%global goarch arm64
%endif

%global debug_package     %{nil}
%global _build_id_links   none
# 벤더가 만든 실행 파일을 그대로 담는다 (strip 등 후처리 생략)
%global __os_install_post %{nil}
%global __provides_exclude_from ^%{prefix_dir}/.*$

Name:           mssqltop
Epoch:          2
Version:        %{mstop_ver}
Release:        %{rel}%{?dist}
Summary:        innotop-style real-time TUI monitor for Microsoft SQL Server
# mssqltop: MIT, 함께 컴파일된 Go 라이브러리 라이선스는 licenses/mssqltop-THIRD_PARTY_LICENSES
License:        MIT
URL:            https://github.com/bylee5/dbtop
Source0:        https://github.com/bylee5/dbtop/releases/download/v%{mstop_ver}/dbtop-%{mstop_ver}-linux-%{goarch}.tar.gz
Source1:        https://github.com/bylee5/dbtop/releases/download/v%{mstop_ver}/SHA256SUMS#/dbtop-%{mstop_ver}-SHA256SUMS
Source2:        mssqltop.ini
ExclusiveArch:  x86_64 aarch64

%description
mssqltop %{mstop_ver}: innotop-style real-time monitoring TUI for Microsoft SQL Server
with a batch (TSV) mode. Single static binary (Go), no runtime or client libraries needed.
Installed under %{prefix_dir}, command: /usr/local/bin/mssqltop

%prep
# 원본 무결성 확인 (릴리스의 SHA256SUMS)
(cd %{_sourcedir} && grep ' dbtop-%{mstop_ver}-linux-%{goarch}\.tar\.gz$' dbtop-%{mstop_ver}-SHA256SUMS | sha256sum -c -)
%setup -q -n dbtop-%{mstop_ver}

%build
# 미리 빌드된 실행 파일. 버전이 맞는지만 확인 (빌드 아키텍처와 같을 때)
if [ "$(uname -m)" = %{_target_cpu} ]; then
  ./mssqltop --version | grep -qx 'mssqltop %{mstop_ver}' \
    || { echo "mssqltop --version 이 %{mstop_ver} 이 아닙니다: $(./mssqltop --version)"; exit 1; }
fi

%install
install -D -m 0755 mssqltop %{buildroot}%{prefix_dir}/libexec/mssqltop

# 시작 스크립트: 사용자 설정이 없으면 /etc 의 공용 설정을 쓰게 한다
install -d %{buildroot}%{prefix_dir}/bin
cat > %{buildroot}%{prefix_dir}/bin/mssqltop <<'SH'
#!/bin/sh
# mssqltop 시작 스크립트 (mssqltop RPM)
# 설정 파일: --config > MSSQLTOP_CONFIG > ~/.mssqltop.ini > /etc/mssqltop/mssqltop.ini
if [ -z "${MSSQLTOP_CONFIG:-}" ] && [ ! -e "${HOME:-/nonexistent}/.mssqltop.ini" ] \
   && [ -e /etc/mssqltop/mssqltop.ini ]; then
  MSSQLTOP_CONFIG=/etc/mssqltop/mssqltop.ini
  export MSSQLTOP_CONFIG
fi
exec /opt/mssqltop/libexec/mssqltop "$@"
SH
chmod 0755 %{buildroot}%{prefix_dir}/bin/mssqltop

# 명령어 링크: /usr/local/bin/mssqltop → /opt/mssqltop/bin/mssqltop (상대 경로)
install -d %{buildroot}/usr/local/bin
ln -s ../../..%{prefix_dir}/bin/mssqltop %{buildroot}/usr/local/bin/mssqltop

install -D -m 0644 %{SOURCE2} %{buildroot}%{conf_dir}/mssqltop.ini
install -m 0644 README.md LICENSE mssqltop.ini.example %{buildroot}%{prefix_dir}/
install -D -m 0644 licenses/mssqltop-THIRD_PARTY_LICENSES %{buildroot}%{prefix_dir}/licenses/mssqltop-THIRD_PARTY_LICENSES

%files
%dir %{prefix_dir}
%{prefix_dir}/bin
%{prefix_dir}/libexec
%doc %{prefix_dir}/README.md
%doc %{prefix_dir}/mssqltop.ini.example
%license %{prefix_dir}/LICENSE
%license %{prefix_dir}/licenses
/usr/local/bin/mssqltop
%dir %{conf_dir}
%config(noreplace) %{conf_dir}/mssqltop.ini
