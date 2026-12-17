# dba-release: 사내 DBA YUM 저장소 등록 패키지 (.repo 파일 + GPG 공개키)
#
#   이름     : dba-release (noarch)
#   Epoch    : 2      → 사내 패키지 규칙
#   Version  : 만든 날짜 (YYYYMMDD), Release: 같은 날 다시 만들면 1씩 증가
#   저장소   : dba-release (자기 자신도 저장소로 등록 → yum update 로 새 저장소 목록을 받음)
#
# 구성
#   /etc/yum.repos.d/<저장소 ID>.repo        저장소마다 하나 (S3 에 있는 저장소 전부)
#   /etc/pki/rpm-gpg/RPM-GPG-KEY-DBA         패키지 서명 공개키 (gpgkey=file://...)
#   baseurl 은 $basearch 를 쓰므로 OS 아키텍처에 맞는 저장소를 봄
#   S3 에 저장소가 있는 아키텍처(repo_arches, 기본 x86_64)가 아닌 서버에는 설치하지 않음 (%pre 에서 중단):
#   없는 aarch64 저장소를 켜 두면 skip_if_unavailable=False(기본값) 때문에 그 서버의 yum 명령이 전부 실패한다.
#   ARM 저장소를 만들면 build-release.sh 가 넘기는 ARCH 에 aarch64 를 더한다.
#
# 켜짐/꺼짐 규칙
#   같은 패키지 이름을 주는 저장소가 여럿이면(mysql84·mysql97·mysql2610 → mysql,
#   mongodb83·mongodb90 → mongodb) 모두 꺼 둔다. 켜 두면 yum 이 가장 높은 메이저를 골라
#   의도하지 않은 메이저 업그레이드가 일어나기 때문. 서버에서 하나만 켠다:
#     yum config-manager --set-enabled mysql84
#   나머지(도구, 익스포터 등)는 켜짐.
#   .repo 파일은 %config(noreplace): 서버에서 켜고 끈 상태는 업데이트해도 유지.
#
# 이미 curl 로 받은 /etc/yum.repos.d/<저장소 ID>.repo 가 있던 서버:
#   %post 가 기존 파일을 .rpmorig 로 보관하고 새 파일로 바꾼다. 켜짐/꺼짐은 기존 파일 값을 이어받아
#   쓰던 저장소가 갑자기 꺼지지 않게 한다 (켜짐 규칙보다 기존 설정이 우선).
#
# 빌드 (서버에서, S3 에 있는 저장소 목록과 서명 공개키로):
#   auto/publish-s3.sh release
#   직접: auto/build-release.sh <저장소 ID>...   (BASE_URL, KEY_FILE 환경변수)
#   빌드 재료 repos.list, RPM-GPG-KEY-DBA 는 build-release.sh 가 만들어 넣는다 (git 에 없음).

%{!?app_ver:%global app_ver 1}
%{!?rel:%global rel 1}
%{!?target_os:%global target_os al2023}
# S3 에 저장소가 있는 아키텍처 (공백으로 구분). 이 밖의 서버에는 설치하지 않음
%{!?repo_arches:%global repo_arches x86_64}
%{!?base_url:%global base_url %{error:base_url 이 필요합니다: --define "base_url https://<버킷>.s3.<리전>.amazonaws.com"}}
%global repo_dir   %{_sysconfdir}/yum.repos.d
%global key_file   %{_sysconfdir}/pki/rpm-gpg/RPM-GPG-KEY-DBA

Name:           dba-release
Epoch:          2
Version:        %{app_ver}
Release:        %{rel}%{?dist}
Summary:        DBA package repository configuration (yum .repo files and GPG key)
License:        Proprietary
BuildArch:      noarch
# repos.list : "<저장소 ID> <enabled 0|1> <패키지 이름>" 한 줄에 하나
Source0:        RPM-GPG-KEY-DBA
Source1:        repos.list

%description
Registers the DBA YUM repositories (%{target_os}, base URL %{base_url})
and installs the package signing key %{key_file}.
Repositories that ship the same package name (e.g. mysql84 / mysql97)
are disabled; enable one with: yum config-manager --set-enabled <repo>

%prep
# 빌드 재료 확인: 공개키가 실제 PGP 공개키인지
grep -q 'BEGIN PGP PUBLIC KEY BLOCK' %{SOURCE0} || { echo "RPM-GPG-KEY-DBA 가 PGP 공개키가 아닙니다"; exit 1; }
grep -q 'PRIVATE KEY' %{SOURCE0} && { echo "RPM-GPG-KEY-DBA 에 비밀키가 들어 있습니다"; exit 1; } || :

%build

%install
install -D -m 0644 %{SOURCE0} %{buildroot}%{key_file}
install -d %{buildroot}%{repo_dir}
: > repofiles.list
while read -r id en pkg; do
  case "$id" in ''|\#*) continue ;; esac
  {
    echo "# $id : 사내 DBA 패키지 저장소 (dba-release 패키지가 설치)"
    if [ "$en" = 0 ]; then
      echo "#   기본 꺼짐: 같은 패키지($pkg)를 주는 저장소가 여럿이라 서버에서 하나만 켭니다."
      echo "#   켜기: yum config-manager --set-enabled $id"
    fi
    echo "[$id]"
    echo "name=DBA $id (%{target_os} \$basearch)"
    echo "baseurl=%{base_url}/yum/%{target_os}/\$basearch/$id/"
    echo "enabled=$en"
    echo "gpgcheck=1"
    echo "gpgkey=file://%{key_file}"
    echo "metadata_expire=1h"
  } > %{buildroot}%{repo_dir}/$id.repo
  echo "%config(noreplace) %{repo_dir}/$id.repo" >> repofiles.list
done < %{SOURCE1}
[ -s repofiles.list ] || { echo "repos.list 에 저장소가 없습니다"; exit 1; }

%pre
# 저장소가 없는 아키텍처(예: ARM)에 설치하면 켜진 .repo 가 없는 주소를 가리켜 yum 전체가 실패하므로 여기서 중단
arch="$(uname -m)"
case " %{repo_arches} " in
  *" $arch "*) ;;
  *) echo "dba-release: $arch 용 DBA 저장소가 없어 설치하지 않습니다 (지원: %{repo_arches})." >&2
     echo "            설치하면 이 서버의 yum 명령이 모두 실패합니다. DBA 팀에 문의하세요." >&2
     exit 1 ;;
esac

%post
# curl 로 받아 쓰던 같은 이름의 .repo 가 있으면 rpm 은 그 파일을 두고 새 파일을 .rpmnew 로 설치한다.
# dba-release 가 만든 파일이 아니면: 기존 파일 → .rpmorig, .rpmnew → 제자리, 켜짐/꺼짐은 기존 값을 이어받음.
# (dba-release 가 만든 파일을 서버에서 고친 경우의 .rpmnew 는 건드리지 않음: 일반 noreplace 동작)
for new in %{repo_dir}/*.repo.rpmnew; do
  [ -f "$new" ] || continue
  cur="${new%.rpmnew}"
  grep -q '^# .* : 사내 DBA 패키지 저장소 (dba-release' "$new" || continue
  [ -f "$cur" ] && grep -q '^# .* : 사내 DBA 패키지 저장소 (dba-release' "$cur" && continue
  en=1
  if [ -f "$cur" ]; then
    grep -qE '^enabled[[:space:]]*=[[:space:]]*(0|false|no)' "$cur" && en=0
    mv -f "$cur" "$cur.rpmorig"
  fi
  mv -f "$new" "$cur"
  sed -i "s/^enabled=.*/enabled=$en/" "$cur"
  echo "dba-release: 기존 $(basename "$cur") → $(basename "$cur").rpmorig 로 보관, 새 파일로 교체 (enabled=$en 유지)"
done
exit 0

%files -f repofiles.list
%{key_file}
