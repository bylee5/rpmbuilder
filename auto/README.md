# auto/ : 새 버전 자동 빌드 · S3 배포

매일 03:00(KST), 빌드 서버(`/root/rpm_test`, EL9)에서 `targets.conf`의 저장소마다 다음을 진행합니다.

1. 벤더의 최신 버전과 S3 저장소의 최신 버전을 비교합니다 (`check-updates.sh`).
   함께 빌드하는 구성 요소(mysql 감사 플러그인 `server_audit`)는 항상 GitHub 최신 릴리스로 빌드합니다.
   MySQL 버전이 그대로여도, S3 최신 RPM 에 든 플러그인(Provides `mysql-server-audit`)이 최신 릴리스보다 낮으면
   같은 버전을 Release+1 로 다시 빌드·검사·배포합니다.
   패치가 매우 잦은 저장소는 test-env.sh 의 `MIN_INTERVAL_DAYS` 로 배포 간격을 둡니다 (clickhouse268: 30일).
   S3 최신 RPM 을 올린 지 그 일수가 지나지 않았으면 `wait` 로 기록만 하고(Slack 알림 없음), 지난 뒤 그날의 최신 패치를 배포합니다.
2. 새 버전이 있으면 Release 1로 빌드한 뒤, S3에 있는 이전 버전을 설치하고 새 버전으로 업데이트하는 검사를 합니다 (`release.sh` → `test-rpm.sh`).
3. 검사를 통과하면 RPM에 서명하고 S3(prod)에 올립니다 (`publish-s3.sh`).
4. 결과를 Slack으로 알립니다.

검사에 실패하면 S3는 바뀌지 않습니다. 옛 버전 RPM은 기본으로 지우지 않으므로, 문제가 생기면 `yum downgrade`로 되돌릴 수 있습니다
(정리는 [보관 정책](#보관-정책-prune)을 켰을 때만).

```
s3://dba-repo/
├── yum/al2023/x86_64/<저장소 ID>/   *.rpm + repodata/ (repomd.xml.asc 포함)
├── yum/alinux4/x86_64/<저장소 ID>/  Alibaba Cloud Linux 4 용 (targets-alinux4.conf, OSS 에도 같은 내용)
├── keys/RPM-GPG-KEY-DBA            공개키
├── repos/<저장소 ID>.repo           클라이언트용 .repo
├── repos/dba-release.rpm           저장소 등록 패키지 (모든 .repo + 공개키, 최신본)
├── repos/alinux4/                  Alibaba Cloud Linux 4 용 .repo·dba-release.rpm (OSS 주소를 가리킴)
├── status/index.html               현황 페이지 (매일 갱신, 읽기 전용)
└── windows/<저장소 ID>/              Windows 배포물: MSI 또는 zip + SHA256SUMS + LATEST + 설치 스크립트
```

| 파일 | 역할 |
|---|---|
| `targets.conf` | 자동 배포 대상 저장소 ID (git) |
| `targets-alinux4.conf` | Alibaba Cloud Linux 4 대상 (auto.conf 의 `EXTRA_OS=alinux4` 일 때, [알리바바 클라우드](#알리바바-클라우드-alibaba-cloud-linux-4--oss)) |
| `auto.conf.example` | 서버 설정 예시 → `/etc/dba-repo/auto.conf` |
| `run-daily.sh` | 타이머가 실행: 보류 확인 → git pull → OS 마다 확인 → (publish) 배포 → 알림 |
| `check-updates.sh` | 벤더 최신 vs S3 최신 비교 (`lib/versions.sh` 사용) |
| `release.sh <저장소> <버전>` | 빌드 · 검사 · 배포 하나 |
| `publish-s3.sh` | 서명 · 업로드 (`key`, `push`, `bootstrap`, `repofile`, `release`, `windows`, `oss`) |
| `build-release.sh <저장소>...` | 저장소 등록 패키지 dba-release 빌드 (`publish-s3.sh release` 가 호출) |
| `gpg-init.sh` | 서명 키 생성 (처음 한 번) |
| `status-page.sh` | 현황 페이지 데이터 수집 → `status-render.py` 로 HTML → S3 `status/index.html` |
| `dba-repo-auto.{service,timer}` | systemd 유닛 |

## 서버 준비 (처음 한 번, root)

```bash
# 1) 도구: docker, rpm-sign, createrepo_c, gnupg2, python3, git, aws CLI v2
yum install -y rpm-sign createrepo_c gnupg2 python3 git unzip
curl -sSLo /tmp/awscliv2.zip https://awscli.amazonaws.com/awscli-exe-linux-x86_64.zip \
  && unzip -q /tmp/awscliv2.zip -d /tmp && /tmp/aws/install
aws sts get-caller-identity          # EC2 인스턴스 역할 확인

# 2) 코드
cd /root/rpm_test && git clone https://github.com/bylee5/rpmbuilder.git && cd rpmbuilder

# 3) 설정 (비밀값은 git 에 넣지 않음)
install -d -m 700 /etc/dba-repo
install -m 600 auto/auto.conf.example /etc/dba-repo/auto.conf      # 필요한 값 수정
(umask 077; echo 'https://hooks.slack.com/services/...' > /etc/dba-repo/slack-webhook)

# 4) 서명 키 → 개인키 백업 파일은 서버 밖으로 옮기고 지울 것
bash auto/gpg-init.sh
bash auto/publish-s3.sh key

# 5) 첫 업로드: 지금 RPM 을 한 번 수동으로 (저장소마다)
#    (dist/ 를 이 서버로 옮겼거나 여기서 빌드한 경우)
bash auto/publish-s3.sh bootstrap mysql84
#    저장소를 다 올린 뒤 저장소 등록 패키지(dba-release) 생성·업로드
bash auto/publish-s3.sh release

# 6) 타이머 (처음 며칠은 MODE=notify 로 감지만 확인한 뒤 MODE=publish 로 변경)
cp auto/dba-repo-auto.service auto/dba-repo-auto.timer /etc/systemd/system/
systemctl daemon-reload && systemctl enable --now dba-repo-auto.timer
systemctl start dba-repo-auto        # 바로 한 번 실행
```

**IAM 역할 권한** (버킷 `dba-repo`):
- `s3:ListBucket`
- `s3:GetObject`, `s3:PutObject`: `yum/*`, `keys/*`, `repos/*`, `windows/*`, `status/*`
- `s3:DeleteObject`: `yum/*/repodata/*` (옛 메타데이터 정리용). 보관 정책으로 RPM 을 정리하려면(`PRUNE_DELETE=1`) `yum/*` 전체

## 운영

| 할 일 | 명령 |
|---|---|
| 전체 일시 정지 | `touch /etc/dba-repo/hold` (해제: `rm`) |
| 한 저장소만 정지 | `touch /etc/dba-repo/hold-mysql84` |
| 수동 실행 | `systemctl start dba-repo-auto` / 로그 `journalctl -u dba-repo-auto`, `/var/log/dba-repo/<날짜>/` |
| 확인만 | `bash auto/check-updates.sh [저장소 ID]` |
| 특정 버전 배포 | `bash auto/release.sh mysql84 8.4.14` (같은 버전 재빌드: `... 8.4.13.1 5`, Release 지정) |
| Windows 배포물 올리기 | `bash auto/publish-s3.sh windows <저장소 ID>` (`dist/windows/<저장소 ID>`, 설치 스크립트 포함) |
| 보관 정책 확인 (지우지 않음) | `bash auto/publish-s3.sh prune [저장소 ID...]` (정리: `--delete`, [보관 정책](#보관-정책-prune)) |
| 새 저장소를 올린 뒤 dba-release 갱신 | `bash auto/publish-s3.sh release` (S3 의 저장소 전부, 버전 = 날짜) |
| spec·설정 수정 후 재배포 (Release 올림) | 수동: `REL=N bash build-rpm.sh ...` → `publish-s3.sh push <저장소> <rpm>` |

## 보관 정책 (prune)

옛 RPM 이 쌓이지 않도록 저장소마다 남길 버전을 정합니다. **기본은 확인만 하고 아무것도 지우지 않습니다.**

- 남기는 RPM (패키지 이름마다): 최근 버전 `KEEP_VERSIONS`(기본 5)개, 버전마다 가장 높은 Release 하나.
  최신 버전은 직전 Release 도 하나 더 남깁니다 (재빌드가 잘못됐을 때 되돌리기용).
  - 예) mysql 8.4.13-1·2·4·8 → 8.4.13-8 만, 최신 8.4.14-1·2·3 → 8.4.14-2·3
  - 저장소별로 다르게: `KEEP_VERSIONS_mysql84=8` (저장소 ID 의 `-` 는 `_`)
- 매일 실행에 포함: 정리 대상을 `$LOG_DIR/<날짜>/prune.tsv` 에 남기고, **대상이 전날과 달라졌을 때만** Slack 으로 알립니다.
- 정리를 켜려면 auto.conf 에 `PRUNE_DELETE=1` (그리고 `MODE=publish`). 권한도 필요합니다: IAM `s3:DeleteObject`(`yum/*`), OSS RAM 사용자 DeleteObject.
- 정리 순서 (yum 이 캐시한 메타데이터가 가리키는 파일을 바로 지우지 않도록):
  1. 지울 RPM 을 뺀 repodata 를 올리고 지울 예정 목록(`$STATE_DIR/prune-pending/`)에 기록
  2. `PRUNE_DELAY_HOURS`(기본 24) 가 지난 뒤 다음 실행 때 S3 (OSS 사본) 의 파일 삭제. 그때 현재 repodata 에 있는 파일은 지우지 않음
- 보류(`hold`, `hold-<저장소 ID>`) 중인 저장소는 건너뜁니다. 이미 설치된 서버에는 영향이 없고, 내려갈 수 있는 버전 범위만 줄어듭니다.

```bash
bash auto/publish-s3.sh prune                     # 모든 저장소 확인 (지우지 않음)
bash auto/publish-s3.sh prune mysql84             # 한 저장소만
bash auto/publish-s3.sh prune --delete mysql84    # 손으로 정리 (설정과 관계없이)
TARGET_OS=alinux4 bash auto/publish-s3.sh prune   # 알리바바용 (S3 + OSS 사본)
```

## 클라이언트

저장소 등록 패키지 하나로 모든 저장소와 공개키를 등록합니다 (권장).

```bash
yum install -y https://dba-repo.s3.<리전>.amazonaws.com/repos/dba-release.rpm
yum install node-exporter                      # 도구·익스포터 저장소는 켜져 있음
yum config-manager --set-enabled mysql84       # 같은 패키지를 주는 저장소는 꺼져 있어 하나만 켬
yum install mysql
```

- 꺼져 있는 저장소: 같은 패키지 이름을 주는 저장소가 여럿인 경우 (mysql84·mysql97·mysql2610 → `mysql`,
  mongodb83·mongodb90 → `mongodb`). 모두 켜 두면 yum 이 가장 높은 메이저를 골라 의도하지 않은 업그레이드가 일어나기 때문입니다.
- `.repo` 는 noreplace 설정 파일이라 켜고 끈 상태는 `yum update dba-release` 후에도 유지됩니다.
  새 저장소가 생기면 `yum update dba-release` 로 받습니다.
- 이미 curl 로 받은 `<저장소 ID>.repo` 가 있으면 `.rpmorig` 로 보관하고 새 파일로 바꾸며, 켜짐/꺼짐은 기존 값을 따릅니다.
- `yum config-manager` 는 `dnf-plugins-core` 패키지에 있습니다.
- 서비스가 있는 패키지(mysql, mongodb, postgresql, clickhouse, grafana, prometheus, alertmanager, 익스포터)는
  처음 설치할 때 `systemctl enable` 이 되어 재부팅하면 자동으로 기동합니다. 설치 직후 기동은 하지 않으므로
  설정을 확인한 뒤 `systemctl start <서비스>` 로 시작합니다. 업데이트는 운영자가 바꾼 enable/disable 을 건드리지 않습니다.
  (datadog-agent 는 벤더 설치 스크립트를 그대로 쓰므로 해당 없음)
- 저장소는 x86_64 만 있으므로 ARM(aarch64, Graviton) 서버에는 dba-release 가 설치되지 않고 중단됩니다.
  설치되면 켜진 `.repo` 가 없는 `aarch64` 주소를 가리켜 그 서버의 yum 명령이 모두 실패하기 때문입니다.

저장소 하나만 쓸 때는 `.repo` 파일만 받아도 됩니다.

```bash
curl -o /etc/yum.repos.d/mysql84.repo https://dba-repo.s3.<리전>.amazonaws.com/repos/mysql84.repo
yum install mysql            # 처음 설치 시 공개키 확인 후 가져옴 (gpgcheck=1)
```

### S3 에 접속할 수 없는 서버

인터넷(NAT)도 S3 VPC 엔드포인트도 없는 서버는 S3 에 있는 AL2023 공식 저장소와 이 저장소 모두에 접속하지 못합니다.
이때 나타나는 증상은 다음과 같습니다.

- `yum install`/`update` 가 `Curl error (28): Timeout was reached ... s3...amazonaws.com` 으로 실패합니다.
- 설치가 끝난 뒤(`Verifying` 다음)에도 30초쯤 멈췄다가 아래 메시지를 냅니다. 설치는 이미 끝난 상태입니다.
  ```
  Error encountered while trying to retrieve release update information: ... releasemd.xml
  ```

**근본 해결**: VPC 에 S3 게이트웨이 엔드포인트를 붙입니다 (같은 리전 S3 만 열림, 추가 비용 없음).
버킷 정책은 그 엔드포인트(`aws:SourceVpce`)에서 오는 요청을 허용해야 합니다.

**당장 설치해야 할 때**: 접속되는 곳에서 RPM 과 공개키를 받아 서버로 복사한 뒤 `localinstall` 합니다.
업데이트도 새 RPM 으로 같은 명령을 실행하면 됩니다. 설정 파일 처리(noreplace)는 저장소로 설치할 때와 같습니다.

```bash
# 접속되는 곳에서 받기 (파일 이름은 S3 의 yum/al2023/x86_64/<저장소 ID>/ 에서 확인)
curl -O https://dba-repo.s3.<리전>.amazonaws.com/keys/RPM-GPG-KEY-DBA
curl -O https://dba-repo.s3.<리전>.amazonaws.com/yum/al2023/x86_64/mysql84/mysql-8.4.13.1-7.DBA.x86_64.rpm

# 서버에서: 서명 확인 → 저장소 접속 없이 설치
rpm --import RPM-GPG-KEY-DBA
rpm -K mysql-*.rpm                         # "digests signatures OK" 가 아니면 설치하지 말 것
yum --disablerepo='*' --disableplugin=release-notification localinstall ./mysql-*.rpm
```

- `yum localinstall` 은 기본 설정(`localpkg_gpgcheck=0`)에서 로컬 RPM 서명을 확인하지 않으므로 `rpm -K` 를 먼저 실행합니다.
- `--disablerepo='*'` 상태에서는 서버에 없는 OS 패키지가 필요하면 의존성 오류가 납니다. 그 RPM 도 함께 복사해 같은 명령에 넣습니다.
- 릴리스 확인 플러그인을 계속 끄려면 `/etc/dnf/plugins/release-notification.conf` 의 `[Main]` 아래에 `enabled=0` 을 넣습니다.
  `yum -v check-update 2>&1 | grep -i 'Loaded plugins'` 목록에 `release-notification` 이 없으면 꺼진 것입니다.
- 처음 설치할 때 아래 메시지가 나올 수 있습니다. `useradd` 가 SSSD 캐시를 비우지 못했다는 OS 쪽 경고이고, 서비스 계정(mysql 등)은 정상적으로 만들어집니다 (`id mysql` 로 확인).
  ```
  [sss_cache] [sysdb_domain_cache_connect] (0x0010): DB version too old [0.22], expected [0.23] ...
  ```

## 현황 페이지

`run-daily.sh` 가 매일 마지막에 `status-page.sh` 를 실행해 `<BASE_URL>/status/index.html` 을 갱신합니다 (전체 보류 중에도 보류 표시로 갱신).

- 내용: 저장소별 S3 최신 버전·올린 날짜·벤더 최신·상태(최신 / 새 버전 / 대기 / 보류 / 오류 / 수동), 보관 버전 수와 용량,
  dba-release 기본 켜짐/꺼짐, Windows 배포물, 최근 배포 기록(`$STATE_DIR/history.tsv`), 설치 방법
- 데이터: 그날의 `check.tsv`, S3 목록, hold 파일, 배포 기록. 서버 이름·로그 내용·비밀값은 넣지 않습니다 (저장소와 같은 범위로 공개되므로)
- 외부 CSS·JS·글꼴을 쓰지 않아 사내망·VPC 엔드포인트로만 열어도 그대로 보입니다
- 손으로 갱신: `bash auto/status-page.sh` (벤더 확인은 다시 하지 않고 가장 최근 결과 사용), 올리지 않고 만들기만: `NO_UPLOAD=1`
- 화면만 고칠 때: `python3 -I auto/status-render.py <데이터 폴더> out.html` (데이터 형식은 파일 머리 주석)

**관리 사이트를 따로 두지 않는 이유** (2026-12 결정)

웹에서 빌드·배포·보류를 조작하는 관리 사이트 대신, 읽기 전용 현황 페이지만 둡니다.

- 웹에서 배포하려면 사이트가 서명 키와 S3 쓰기 권한을 써야 합니다. 서명 키가 있는 서버에 로그인·권한·감사 기록이 필요한
  웹 서비스를 붙이면, 그것이 뚫렸을 때 모든 서버에 임의 패키지를 배포할 수 있게 됩니다.
- 사람이 하는 조작(새 메이저 추가, `bootstrap`/`release`, hold)은 드물고 대부분 코드 작업입니다. 일상 배포는 타이머가 합니다.
- 부족했던 것은 조작이 아니라 한눈에 보기(어느 저장소가 뒤처졌는지, 대기·보류 중인지, 다른 팀이 볼 설치 방법)였습니다.
- 다시 검토할 때: 여러 팀이 패키지 추가·배포를 요청하고 승인하는 절차가 필요하거나, DBA 가 아닌 사람이 보류·되돌리기를 해야 할 때.
  그때도 먼저 GitHub PR + Actions 수동 실행(승인자 지정)으로 요청·승인을 대신하는 방법을 검토합니다
  (이력이 git 에 남고 서명 키는 빌드 서버에만 있음).

## 알리바바 클라우드 (Alibaba Cloud Linux 4 + OSS)

알리바바 서버는 AWS S3 대신 같은 리전(cn-hangzhou)의 **Alibaba OSS 내부 엔드포인트**에서 받습니다
(인터넷 출구·S3 공개 불필요, 같은 리전 내부 트래픽 무료).

- 대상: `targets-alinux4.conf` (지금은 postgresql19 만). AL2023 용 PostgreSQL RPM 은 OpenSSL 3.4·ICU 67 을
  요구해 Alibaba Cloud Linux 4(OpenSSL 3.0, ICU 72)에 설치되지 않으므로 그 OS 이미지에서 따로 빌드합니다.
- 흐름: 빌드·검사(Alibaba Cloud Linux 4 이미지) → 서명 → S3 `yum/alinux4/` 업로드 → **같은 내용을 OSS 에 복사**.
  S3 가 원본이고 OSS 는 사본이라 서명 키·repodata 가 같습니다.
- 클라이언트용 `.repo`·dba-release 는 `repos/alinux4/` 에 따로 두고 OSS 주소를 가리킵니다 (기존 `repos/<저장소 ID>.repo` 는 그대로).

서버 준비 (빌드 서버, 처음 한 번):

```bash
# 1) ossutil 2.x 설치, AccessKey 설정 파일 (RAM 사용자: 이 버킷의 PutObject·GetObject·ListObjects 만)
ossutil config -c /etc/dba-repo/ossutil.conf && chmod 600 /etc/dba-repo/ossutil.conf
# 2) /etc/dba-repo/auto.conf 에 추가 (auto.conf.example 참고)
#    EXTRA_OS=alinux4  OSS_BUCKET=<버킷>  OSS_REGION=cn-hangzhou
# 3) 첫 업로드 (Alibaba Cloud Linux 4 용으로 빌드한 RPM)
TARGET_OS=alinux4 bash auto/publish-s3.sh bootstrap postgresql19 <RPM 폴더>
TARGET_OS=alinux4 bash auto/publish-s3.sh release
# 이미 S3 에 있는 저장소를 OSS 에 다시 맞출 때
TARGET_OS=alinux4 bash auto/publish-s3.sh oss postgresql19
```

OSS 버킷: 비공개로 두고, 버킷 정책으로 알리바바 서버의 VPC(`acs:SourceVpc`)에서 오는 읽기만 허용합니다.

알리바바 서버:

```bash
yum install -y https://<버킷>.oss-cn-hangzhou-internal.aliyuncs.com/repos/alinux4/dba-release.rpm
yum install postgresql
```

- OSS 에서는 옛 repodata 파일을 지우지 않습니다 (S3 와 달리 정리 단계 없음, 크기가 작아 영향 적음).
- 현황 페이지는 기본 OS(al2023)만 보여 줍니다. alinux4 배포 기록은 `$STATE_DIR/history-alinux4.tsv`.
- ossutil 명령 문법(`cp -f`, `ls -s`, `--cache-control`)은 2.x 기준이며 가짜 ossutil 로만 시험했습니다. 실제 버킷에서 처음 한 번 확인하세요.

## 자동으로 하지 않는 것

- **새 메이저** (예: 다음 MySQL LTS)
  - spec 폴더를 만들고 검사합니다.
  - `bootstrap`으로 첫 업로드를 합니다.
  - `targets.conf`에 추가합니다.
- **ClickHouse 다음 LTS**: clickhouse268 은 26.8.x 만 따라갑니다. 다음 LTS(3월·8월 출시, 예: 27.3)가 나오면 `clickhouse273` 폴더를 만들고 위 절차를 따릅니다.
- **Prometheus 다음 LTS**: prometheus313 은 3.13.x 만 따라갑니다. 다음 LTS(예: 3.21)가 나오면 새 메이저처럼 `prometheus321` 폴더를 만들고 위 절차를 따릅니다.
- **같은 버전의 재빌드** (spec·my.cnf 수정): Release 번호를 올리는 것은 사람이 판단합니다.
- **Windows 배포물** (`dist/windows/`): 수동으로 만들고 `publish-s3.sh windows <저장소 ID>`로 S3 `windows/<저장소 ID>/`에 올립니다.
  - MSI(datadog-agent7, mongosh2, mongodb-tools100): `fetch-msi.ps1`가 Authenticode 서명 검증을 쓰므로 Windows PC에서 실행합니다.
  - windows-exporter0(MSI), sql-exporter0(zip): `packages/prometheus/windows/fetch-windows.ps1`. 릴리스의 sha256sums.txt 로 검증하고 MSI 제품 정보를 Windows COM 으로 읽으므로 역시 Windows PC에서 실행합니다.
  - *top 도구 MSI(mysqltop0, postgresqltop0, mongodbtop0, mssqltop0, oracletop0): `windows/fetch-dbtop.ps1`. 코드 서명이 없어 릴리스의 SHA256SUMS 로 검증하고 MSI 제품 정보를 Windows COM 으로 읽으므로 Windows PC에서 실행합니다.
