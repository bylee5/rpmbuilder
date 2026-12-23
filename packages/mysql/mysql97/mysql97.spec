# mysql: Oracle MySQL 9.7 generic tarball → 사내 RPM
#
#   이름     : mysql
#   Epoch    : 2      → OS(AppStream)의 mysql 패키지보다 항상 우선
#   Release  : N.DBA  → build-rpm.sh 가 --define "dist .DBA" 로 지정
#   저장소   : 메이저 버전별 저장소 ID (mysql56, mysql84, mysql97 ...)
#
# 구성 (서버당 MySQL 하나, 버전 하나)
#   바이너리 : /opt/mysql                  (경로에 버전 없음, 업그레이드 시 제자리 교체)
#   명령어   : /usr/local/bin/mysql 등      (패키지가 링크를 직접 소유)
#   설정     : /etc/mysql/my.cnf            (수정해도 업데이트 시 보존)
#   데이터   : /data/mysql/{data,logs,binlog,tmp}   (최초 설치 시 생성)
#   서비스   : mysqld.service
#
# 설치 후 사용 순서:
#   yum install mysql
#   vi /etc/mysql/my.cnf      (초기화 전에 확정해야 하는 값 확인)
#   systemctl start mysqld   (부팅 자동 기동은 설치 때 등록됨)          (최초 기동 시 자동 초기화)
#   grep 'temporary password' /data/mysql/logs/error.log
#
# 업그레이드:
#   같은 메이저(9.7.4 → 9.7.4.1): yum update mysql 후 systemctl restart mysqld
#   다른 메이저(8.4 → 9.7 등)   : %pre 에서 차단, 별도 마이그레이션 절차로 진행
#
# 빌드 재료: mysql97.spec, mysqld.service, my.cnf  (spec 폴더 + ../common 폴더)
#            server_audit.cnf + MySQL 소스 tarball + 플러그인 소스 (감사 플러그인, 아래 참고)
# 빌드:
#   sh build-rpm.sh packages/mysql/mysql97/mysql97.spec al2023                                  → 9.7.4.1-1.DBA
#   sh build-rpm.sh packages/mysql/mysql97/mysql97.spec al2023 --define "mysql_ver 9.7.4"       → 9.7.4-1.DBA
#   같은 버전을 다시 빌드할 때(spec/설정 변경)는 Release 를 올린다:
#   sh build-rpm.sh packages/mysql/mysql97/mysql97.spec al2023 --define "mysql_ver 9.7.4" --define "rel 2"
#
# Release 규칙: 새 버전은 1부터, 같은 버전에서 패키지 내용이 바뀌면 1씩 증가

%{!?mysql_ver:%global mysql_ver 9.7.4.1}
%{!?rel:%global rel 1}
%global major      9.7
%global glibc      2.28
%global prefix_dir /opt/mysql
%global tarname    mysql-%{mysql_ver}-linux-glibc%{glibc}-%{_arch}

# 감사 로그 플러그인 server_audit (https://github.com/bylee5/mysql-server-audit)
#   MySQL 플러그인은 서버와 같은 버전의 소스로 빌드해야 하므로, 같은 버전의 MySQL 소스
#   tarball 에 플러그인 소스를 넣고 플러그인만 컴파일해서 /opt/mysql/lib/plugin 에 넣는다.
#   my.cnf 에 server_audit.cnf(../common) 내용을 덧붙여 적재한다 (기록은 기본 OFF).
#   MySQL LTS(8.4, 9.7) spec 에 같은 내용이 있으므로 함께 고칠 것.
#   플러그인 버전: test-rpm.sh / 자동 배포는 GitHub 최신 릴리스를 --define "audit_ver X.Y.Z" 로 넘긴다
#   (../common/test-env.sh 의 build_defines). 아래 값은 직접 build-rpm.sh 를 쓰거나 확인에 실패했을 때의 기본값.
#   빼고 빌드: --without server_audit
%bcond_without server_audit
%{!?audit_ver:%global audit_ver 0.6.0}

# --- 미리 빌드된 바이너리 처리 ---
# debuginfo 패키지 생성 안 함
%global debug_package     %{nil}
# strip, bytecompile 등 후처리 안 함 (벤더 바이너리 그대로 유지)
%global __os_install_post %{nil}
# 빠른 압축 (기본값은 대용량 tarball에서 매우 느림)
%global _binary_payload   w3.zstdio
# /usr/lib/.build-id 링크가 다른 패키지와 충돌하지 않게 함
%global _build_id_links   none
# /opt/mysql 아래 라이브러리를 시스템 전체에 Provides로 노출하지 않음
%global __provides_exclude_from ^/opt/mysql/.*$
# 번들 라이브러리 자체의 의존성은 자동 생성하지 않음
%global __requires_exclude_from ^%{prefix_dir}/lib/private/.*$
# tarball에 번들되어 있어 OS 패키지가 필요 없는 라이브러리
#   libsasl2 의 버전 심볼(SASL2_4.0): MySQL 8.4.13 부터 lib/private 에 번들된 libsasl2 에만 있음.
#   AL2023 의 cyrus-sasl-lib 은 제공하지 않아 설치가 막히므로 버전 붙은 요구만 제외한다.
#   libicu*: MySQL 26.10 부터 lib/private 에 번들 (ICU 77), OS 패키지 불필요.
%global __requires_exclude ^(lib(crypto|ssl|protobuf|protobuf-lite|fido2|absl_.*|mysqlclient|com_err|icui18n|icuuc|icudata|icustubdata|icuio)\\.so.*|libsasl2\\.so\\.3\\(SASL2_.*)$

Name:           mysql
Epoch:          2
Version:        %{mysql_ver}
Release:        %{rel}%{?dist}
Summary:        Oracle MySQL server and clients
License:        GPL-2.0-only
URL:            https://dev.mysql.com/downloads/mysql/
Source0:        http://dev.mysql.com/get/%{tarname}.tar.xz
Source1:        mysqld.service
Source2:        my.cnf
%if %{with server_audit}
Source3:        https://dev.mysql.com/get/Downloads/MySQL-%{major}/mysql-%{mysql_ver}.tar.gz
Source4:        https://github.com/bylee5/mysql-server-audit/archive/refs/tags/v%{audit_ver}.tar.gz#/mysql-server-audit-%{audit_ver}.tar.gz
Source5:        server_audit.cnf
BuildRequires:  gcc gcc-c++ make cmake bison
BuildRequires:  ncurses-devel openssl-devel libtirpc-devel rpcgen
Provides:       mysql-server-audit = %{audit_ver}
%endif
ExclusiveArch:  x86_64 aarch64

Requires(pre):  shadow-utils
# mysqld.service 가 LD_PRELOAD 로 적재하는 메모리 할당기 (/usr/lib64/libjemalloc.so.2)
Requires:       jemalloc

%description
Oracle MySQL %{mysql_ver}, repackaged from the generic Linux tarball
(%{tarname}). Installed under %{prefix_dir}.
Configuration: /etc/mysql/my.cnf, service: mysqld.service (jemalloc allocator)

%if %{with server_audit}
Includes the server_audit audit log plugin %{audit_ver}
(%{prefix_dir}/lib/plugin/server_audit.so), loaded via my.cnf (logging off by default).
%endif

%prep
%setup -q -n %{tarname}
%if %{with server_audit}
# MySQL 소스 + 플러그인 소스 (plugin/server_audit 에 넣음)
(
  cd %{_builddir}
  rm -rf mysql-%{mysql_ver} mysql-server-audit-%{audit_ver} server_audit-build
  tar xzf %{SOURCE3}
  tar xzf %{SOURCE4}
  rm -rf mysql-%{mysql_ver}/plugin/server_audit
  cp -a mysql-server-audit-%{audit_ver}/src/server_audit mysql-%{mysql_ver}/plugin/server_audit
  grep -q 'MYSQL_ADD_PLUGIN(server_audit' mysql-%{mysql_ver}/plugin/server_audit/CMakeLists.txt
)
%endif

%build
# 서버는 미리 빌드된 바이너리를 그대로 쓴다. 감사 플러그인만 같은 버전 소스로 컴파일.
%if %{with server_audit}
mkdir -p %{_builddir}/server_audit-build
cd %{_builddir}/server_audit-build
cmake %{_builddir}/mysql-%{mysql_ver} \
  -DCMAKE_BUILD_TYPE=RelWithDebInfo \
  -DWITH_SSL=system \
  -DWITH_UNIT_TESTS=OFF \
  -DWITH_ROUTER=OFF \
  -DWITH_NDB=OFF \
  -DWITH_NDBCLUSTER=OFF \
  -DWITH_EXAMPLE_STORAGE_ENGINE=OFF \
  -DWITH_CURL=none \
  -DWITH_AUTHENTICATION_WEBAUTHN=OFF \
  > cmake.log 2>&1 || { tail -50 cmake.log; exit 1; }
make %{?_smp_mflags} GenError server_audit
%endif

%check
%if %{with server_audit}
# 플러그인 단위 테스트 (서버 의존성 없는 포맷/버퍼/로테이션 부분)
cd %{_builddir}
# 서버 버전에만 있는 SQL 명령(9.x 의 LIBRARY, MASKING POLICY): 플러그인 CMakeLists.txt 와 같은 판단
defs=""
grep -q SQLCOM_CREATE_LIBRARY        mysql-%{mysql_ver}/include/my_sqlcommand.h && defs="$defs -DSERVER_AUDIT_HAVE_SQLCOM_LIBRARY"
grep -q SQLCOM_CREATE_MASKING_POLICY mysql-%{mysql_ver}/include/my_sqlcommand.h && defs="$defs -DSERVER_AUDIT_HAVE_SQLCOM_MASKING_POLICY"
g++ -std=c++17 -O1 -g -Wall -pthread $defs \
  -Imysql-%{mysql_ver}/plugin/server_audit -Imysql-%{mysql_ver}/include \
  mysql-server-audit-%{audit_ver}/tests/unit/test_main.cc \
  mysql-%{mysql_ver}/plugin/server_audit/audit_format.cc \
  mysql-%{mysql_ver}/plugin/server_audit/audit_log_writer.cc \
  -o server_audit-build/unit_tests
server_audit-build/unit_tests
%endif

%install
# 운영에 불필요한 디버그 서버와 플러그인 제외
rm -f  bin/mysqld-debug
rm -rf lib/plugin/debug

install -d %{buildroot}%{prefix_dir}
cp -a bin lib share %{buildroot}%{prefix_dir}/
[ -d man ] && cp -a man %{buildroot}%{prefix_dir}/ || :
for f in LICENSE README; do
  [ -f "$f" ] && install -m 0644 "$f" %{buildroot}%{prefix_dir}/ || :
done

# 명령어 링크: /usr/local/bin/<명령> → /opt/mysql/bin/<명령>
# MySQL 관련 이름만 연결 (lz4_decompress 같은 일반적인 이름은 제외해 다른 도구와 충돌 방지)
install -d %{buildroot}/usr/local/bin
rm -f bin-links.list
for f in %{buildroot}%{prefix_dir}/bin/*; do
  n="$(basename "$f")"
  [ -f "$f" ] && [ -x "$f" ] || continue
  case "$n" in
    my*|ibd2sdi|innochecksum|perror)
      # 상대 경로 링크 (/usr/local/bin → ../../../opt/mysql/bin): rpm 권장 방식
      ln -s ../../..%{prefix_dir}/bin/$n %{buildroot}/usr/local/bin/$n
      echo "/usr/local/bin/$n" >> bin-links.list ;;
  esac
done

install -D -m 0644 %{SOURCE1} %{buildroot}%{_unitdir}/mysqld.service
install -D -m 0644 %{SOURCE2} %{buildroot}%{_sysconfdir}/mysql/my.cnf

%if %{with server_audit}
so="$(find %{_builddir}/server_audit-build -name server_audit.so -type f | head -1)"
[ -n "$so" ] || { echo "server_audit.so 가 빌드되지 않았습니다" >&2; exit 1; }
install -m 0755 "$so" %{buildroot}%{prefix_dir}/lib/plugin/server_audit.so
strip --strip-debug %{buildroot}%{prefix_dir}/lib/plugin/server_audit.so
# my.cnf 에 감사 로그 설정 추가 ([mysqld] 구역을 다시 열어 덧붙임)
{ echo; cat %{SOURCE5}; } >> %{buildroot}%{_sysconfdir}/mysql/my.cnf
%endif

%pre
if [ $1 -gt 1 ]; then
  # 메이저 간 업그레이드 차단 (예: 8.4 → 9.7)
  # MySQL은 메이저를 건너뛰는 업그레이드를 지원하지 않으므로 여기서 설치를 중단시킨다.
  for cur in $(rpm -q --qf '%%{VERSION}\n' mysql 2>/dev/null); do
    case "$cur" in
      %{major}.*) ;;
      *)
        echo "ERROR: 설치된 mysql $cur 을(를) %{mysql_ver} 로 업그레이드할 수 없습니다." >&2
        echo "       메이저 버전 변경은 패키지 업데이트가 아닌 별도 마이그레이션 절차로 진행하세요." >&2
        exit 1 ;;
    esac
  done

  # 이전 릴리스가 만든 alternatives 링크 정리 (이번 릴리스부터 패키지가 링크를 직접 소유)
  if [ -e /var/lib/alternatives/mysql-client ] && command -v alternatives >/dev/null 2>&1; then
    alternatives --remove-all mysql-client >/dev/null 2>&1 || :
  fi
fi

getent group  mysql >/dev/null || groupadd -r mysql
getent passwd mysql >/dev/null || \
  useradd -r -g mysql -d /var/lib/mysql -M -s /sbin/nologin mysql
exit 0

%post
# 최초 설치 시에만 데이터 디렉터리 생성 (my.cnf 기본값 기준)
# 업그레이드 때는 운영자가 바꾼 권한/경로를 건드리지 않는다.
if [ $1 -eq 1 ]; then
  # 상위 폴더는 755, 하위 폴더는 750 (소켓은 /tmp/mysql.sock 이라 일반 사용자도 접근 가능)
  [ -d /data/mysql ] || install -d -o mysql -g mysql -m 0755 /data/mysql
  for d in data logs binlog tmp; do
    [ -d /data/mysql/$d ] || install -d -o mysql -g mysql -m 0750 /data/mysql/$d
  done
fi
systemctl daemon-reload >/dev/null 2>&1 || :
# 최초 설치 때만 부팅 자동 기동 등록 (지금 기동하지는 않음). 업데이트 때는 운영자가 정한 enable/disable 을 그대로 둔다.
if [ $1 -eq 1 ]; then
  systemctl enable mysqld.service >/dev/null 2>&1 || :
fi
# 주의: 실행 중인 서버를 재시작하지 않는다. 업그레이드 후 재시작은 운영 절차로 수행.

%preun
# 패키지 완전 삭제 시: 서버를 정상 종료하고 자동 기동 해제 (업그레이드 시에는 아무것도 하지 않음)
if [ $1 -eq 0 ]; then
  systemctl disable --now mysqld.service >/dev/null 2>&1 || :
fi

%postun
systemctl daemon-reload >/dev/null 2>&1 || :

%files -f bin-links.list
%{prefix_dir}
%{_unitdir}/mysqld.service
%dir %{_sysconfdir}/mysql
%config(noreplace) %{_sysconfdir}/mysql/my.cnf
