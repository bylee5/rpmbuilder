# oracletop: Oracle Database 실시간 모니터 (innotop 스타일 TUI, Go 단일 실행 파일) → 사내 RPM
#
#   이름     : oracletop
#   Epoch    : 2      → 사내 패키지 규칙 (mysql, mongodb, postgresql 과 동일)
#   Release  : N.DBA  → build-rpm.sh 가 --define "dist .DBA" 로 지정
#   저장소   : 메이저 버전별 저장소 ID (oracletop0)
#   원본     : https://github.com/bylee5/dbtop  릴리스의 dbtop-<버전>-linux-<CPU>.tar.gz
#              (다섯 도구 postgresqltop·mssqltop·mysqltop·mongodbtop·oracletop 이 한 묶음. 이 RPM 은 oracletop 만 담음)
#              릴리스의 SHA256SUMS 로 검증한다.
#   이력     : dbtop 0.3.0 에서 추가 (Python 판 없음). Oracle Client 불필요
#
# 구성
#   실행 파일 : /opt/oracletop/libexec/oracletop  (정적 링크, 필요한 패키지 없음)
#   시작 스크립트 : /opt/oracletop/bin/oracletop
#               ~/.oracletop.ini 가 없으면 /etc/oracletop/oracletop.ini 를 쓰도록 ORACLETOP_CONFIG 를 지정한 뒤 실행 파일을 실행
#   명령어   : /usr/local/bin/oracletop  (패키지가 링크를 직접 소유)
#   설정     : /etc/oracletop/oracletop.ini  (noreplace, 서버 목록. 비밀번호는 넣지 않음)
#              우선순위: --config > ORACLETOP_CONFIG > ~/.oracletop.ini > /etc/oracletop/oracletop.ini
#   데이터   : 없음
#
# 빌드:
#   sh build-rpm.sh packages/oracle/oracletop0/oracletop0.spec al2023                                → 0.3.0-1.DBA
#   sh build-rpm.sh packages/oracle/oracletop0/oracletop0.spec al2023 --define "otop_ver 0.3.0"     → 0.3.0-1.DBA
#
# Release 규칙: 새 버전은 1부터, 같은 버전에서 패키지 내용이 바뀌면 1씩 증가

%{!?otop_ver:%global otop_ver 0.3.0}
%{!?rel:%global rel 1}
%global major      0
%global tool       oracletop
%global prefix_dir /opt/oracletop
%global conf_dir   /etc/oracletop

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

Name:           oracletop
Epoch:          2
Version:        %{otop_ver}
Release:        %{rel}%{?dist}
Summary:        innotop-style real-time TUI monitor for Oracle Database
# oracletop: MIT, 함께 컴파일된 Go 라이브러리 라이선스는 licenses/oracletop-THIRD_PARTY_LICENSES
License:        MIT
URL:            https://github.com/bylee5/dbtop
Source0:        https://github.com/bylee5/dbtop/releases/download/v%{otop_ver}/dbtop-%{otop_ver}-linux-%{goarch}.tar.gz
Source1:        https://github.com/bylee5/dbtop/releases/download/v%{otop_ver}/SHA256SUMS#/dbtop-%{otop_ver}-SHA256SUMS
Source2:        oracletop.ini
ExclusiveArch:  x86_64 aarch64

%description
oracletop %{otop_ver}: innotop-style real-time monitoring TUI for Oracle Database (19c or later, CDB / PDB)
with a batch (TSV) mode. Single static binary (Go), no runtime or client libraries needed.
Installed under %{prefix_dir}, command: /usr/local/bin/oracletop

%prep
# 원본 무결성 확인 (릴리스의 SHA256SUMS)
(cd %{_sourcedir} && grep ' dbtop-%{otop_ver}-linux-%{goarch}\.tar\.gz$' dbtop-%{otop_ver}-SHA256SUMS | sha256sum -c -)
%setup -q -n dbtop-%{otop_ver}

%build
# 미리 빌드된 실행 파일. 버전이 맞는지만 확인 (빌드 아키텍처와 같을 때)
if [ "$(uname -m)" = %{_target_cpu} ]; then
  ./oracletop --version | grep -qx 'oracletop %{otop_ver}' \
    || { echo "oracletop --version 이 %{otop_ver} 이 아닙니다: $(./oracletop --version)"; exit 1; }
fi

%install
install -D -m 0755 oracletop %{buildroot}%{prefix_dir}/libexec/oracletop

# 시작 스크립트: 사용자 설정이 없으면 /etc 의 공용 설정을 쓰게 한다
install -d %{buildroot}%{prefix_dir}/bin
cat > %{buildroot}%{prefix_dir}/bin/oracletop <<'SH'
#!/bin/sh
# oracletop 시작 스크립트 (oracletop RPM)
# 설정 파일: --config > ORACLETOP_CONFIG > ~/.oracletop.ini > /etc/oracletop/oracletop.ini
if [ -z "${ORACLETOP_CONFIG:-}" ] && [ ! -e "${HOME:-/nonexistent}/.oracletop.ini" ] \
   && [ -e /etc/oracletop/oracletop.ini ]; then
  ORACLETOP_CONFIG=/etc/oracletop/oracletop.ini
  export ORACLETOP_CONFIG
fi
exec /opt/oracletop/libexec/oracletop "$@"
SH
chmod 0755 %{buildroot}%{prefix_dir}/bin/oracletop

# 명령어 링크: /usr/local/bin/oracletop → /opt/oracletop/bin/oracletop (상대 경로)
install -d %{buildroot}/usr/local/bin
ln -s ../../..%{prefix_dir}/bin/oracletop %{buildroot}/usr/local/bin/oracletop

install -D -m 0644 %{SOURCE2} %{buildroot}%{conf_dir}/oracletop.ini
install -m 0644 README.md LICENSE oracletop.ini.example %{buildroot}%{prefix_dir}/
install -D -m 0644 licenses/oracletop-THIRD_PARTY_LICENSES %{buildroot}%{prefix_dir}/licenses/oracletop-THIRD_PARTY_LICENSES

%files
%dir %{prefix_dir}
%{prefix_dir}/bin
%{prefix_dir}/libexec
%doc %{prefix_dir}/README.md
%doc %{prefix_dir}/oracletop.ini.example
%license %{prefix_dir}/LICENSE
%license %{prefix_dir}/licenses
/usr/local/bin/oracletop
%dir %{conf_dir}
%config(noreplace) %{conf_dir}/oracletop.ini
