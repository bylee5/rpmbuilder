# mysql-shell: Oracle MySQL Shell generic tarball → 사내 RPM
#
#   이름     : mysql-shell
#   Epoch    : 2      → 사내 패키지 규칙 (mysql 과 동일), MySQL 공식 저장소의 mysql-shell 보다 우선
#   Release  : N.DBA  → build-rpm.sh 가 --define "dist .DBA" 로 지정
#   저장소   : mysqlsh  (메이저 없이 항상 최신 버전)
#              MySQL Shell 은 최신 버전이 이전 서버(8.0 이상)를 모두 지원하므로
#              서버 메이저(8.4, 9.7 ...)와 관계없이 최신 Shell 하나만 배포한다.
#              버전 체계가 26.7, 26.10 처럼 자주 바뀌어도 yum update 로 그대로 올라간다.
#
# 구성
#   바이너리 : /opt/mysql-shell              (경로에 버전 없음, 업그레이드 시 제자리 교체)
#              bin/      mysqlsh, mysql-secret-store-*
#              lib/      번들 라이브러리 (OpenSSL 3, Python 3.x, krb5, sasl2 ...) + 클라이언트 인증 플러그인
#              libexec/  mysqlbinlog, mysql_config_editor (mysqlsh 내부용, PATH 에 넣지 않음)
#              share/    문서, 메타데이터
#   명령어   : /usr/local/bin/mysqlsh        (패키지가 링크를 직접 소유)
#   실행 파일은 RPATH($ORIGIN/../lib/mysqlsh)로 번들 라이브러리를 찾으므로 시스템 OpenSSL·Python 과 무관.
#   mysql 서버 패키지와 같은 서버에 함께 설치 가능 (파일 겹침 없음).
#
# 빌드:
#   sh build-rpm.sh packages/mysql/mysqlsh/mysqlsh.spec al2023                                    → 26.10.0.1-1.DBA
#   sh build-rpm.sh packages/mysql/mysqlsh/mysqlsh.spec al2023 --define "mysqlsh_ver 26.10.0"     → 26.10.0-1.DBA
#
# Release 규칙: 새 버전은 1부터, 같은 버전에서 패키지 내용이 바뀌면 1씩 증가

%{!?mysqlsh_ver:%global mysqlsh_ver 26.10.0.1}
%{!?rel:%global rel 1}
%global glibc      2.28
%global prefix_dir /opt/mysql-shell

%ifarch x86_64
%global msh_arch   x86-64bit
%endif
%ifarch aarch64
%global msh_arch   arm-64bit
%endif
%global tarname    mysql-shell-%{mysqlsh_ver}-linux-glibc%{glibc}-%{msh_arch}

# --- 미리 빌드된 바이너리 처리 ---
# debuginfo 패키지 생성 안 함
%global debug_package     %{nil}
# strip, bytecompile, shebang 변경 등 후처리 안 함 (벤더 파일 그대로 유지)
%global __os_install_post %{nil}
# 빠른 압축
%global _binary_payload   w3.zstdio
# /usr/lib/.build-id 링크가 다른 패키지와 충돌하지 않게 함
%global _build_id_links   none
# /opt/mysql-shell 아래 라이브러리를 시스템 전체에 Provides로 노출하지 않음
%global __provides_exclude_from ^%{prefix_dir}/.*$
# 자동 의존성(AutoReq)에서 뺄 것:
#   - tarball 에 번들된 라이브러리 (RPATH 로 번들 것을 씀, OS 패키지 불필요)
#     libmysql_deps, SASL 플러그인(lib/mysqlsh/sasl2: plain, scram, gssapiv2 ...) 포함
#   - 번들 Python 의 스크립트 shebang (/usr/bin/python3, 빌드 머신 경로 /var/lib/pb2/...)
#   번들 라이브러리가 쓰는 시스템 라이브러리(zlib, keyutils, libudev, ncurses, gdbm, libyaml ...)는
#   자동 의존성으로 그대로 요구한다. 새 버전에서 번들 라이브러리가 늘면 설치 검사(ldd)에서 드러남.
%global __requires_exclude ^(lib(absl_[^.]*|antlr4-runtime|com_err|crypto|ssl|fido2|gssapi_krb5|jitexecutor|k5crypto|krb5|krb5support|mysql_deps|protobuf-lite|python3\\.[0-9]+|sasl2|ssh|anonymous|crammd5|digestmd5|gs2|gssapiv2|login|ntlm|otp|plain|scram)\\.so.*|/usr/bin/python3|/var/lib/pb2/.*)$

Name:           mysql-shell
Epoch:          2
Version:        %{mysqlsh_ver}
Release:        %{rel}%{?dist}
Summary:        Oracle MySQL Shell (mysqlsh)
License:        GPL-2.0-only
URL:            https://dev.mysql.com/downloads/shell/
Source0:        https://dev.mysql.com/get/Downloads/MySQL-Shell/%{tarname}.tar.gz
ExclusiveArch:  x86_64 aarch64

%description
Oracle MySQL Shell %{mysqlsh_ver}, repackaged from the generic Linux tarball
(%{tarname}). Installed under %{prefix_dir}, command: /usr/local/bin/mysqlsh
Bundles its own OpenSSL and Python runtime. Supports MySQL Server 8.0 and later.

%prep
%setup -q -n %{tarname}

%build
# 미리 빌드된 바이너리이므로 빌드 단계 없음

%install
install -d %{buildroot}%{prefix_dir}
cp -a bin lib libexec share %{buildroot}%{prefix_dir}/
# tarball 권한 정리: 누구나 읽기·실행 가능, 쓰기는 소유자만
chmod -R u+rwX,go+rX,go-w %{buildroot}%{prefix_dir}

# 번들 Python 바이트코드(.pyc) 미리 생성: 없으면 root 로 처음 실행할 때 /opt 아래에 수백 개가
# 새로 생겨 패키지 소유가 아닌 파일로 남는다 (삭제 후에도 남음). 번들 인터프리터로 같은 버전 .pyc 를 만든다.
# (-s/-p: .pyc 안의 원본 경로를 설치 경로로 기록, 문법 오류인 예제·템플릿 파일은 건너뜀)
pybin="$(ls %{buildroot}%{prefix_dir}/lib/mysqlsh/bin/python3.[0-9]* | grep -E '/python3\.[0-9]+$' | head -1)"
[ -x "$pybin" ] || { echo "번들 Python 인터프리터를 찾지 못했습니다" >&2; exit 1; }
"$pybin" -m compileall -q -j 0 -s %{buildroot} -p / %{buildroot}%{prefix_dir}/lib/mysqlsh >/dev/null || :
find %{buildroot}%{prefix_dir} -name '*.pyc' -exec chmod 0644 {} +

# 명령어 링크: /usr/local/bin/mysqlsh → /opt/mysql-shell/bin/mysqlsh (상대 경로)
install -d %{buildroot}/usr/local/bin
ln -s ../../..%{prefix_dir}/bin/mysqlsh %{buildroot}/usr/local/bin/mysqlsh

%files
%{prefix_dir}
/usr/local/bin/mysqlsh
