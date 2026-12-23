# rpmbuilder: 사내 YUM 저장소용 RPM 빌드·검사

벤더 tarball(또는 소스, 공식 RPM)을 사내 규칙으로 RPM 으로 만들고, 깨끗한 컨테이너에서
설치 → 기동 → 업데이트 → 삭제까지 검사한 뒤 S3 YUM 저장소에 올린다.

사내 패키지 규칙: 제품 이름 그대로(`mysql`, `mongodb` ...), `Epoch: 2`, `Release: N.DBA`,
`/opt/<제품>` 설치 + `/usr/local/bin` 링크, 설정은 `/etc/<제품>/` (noreplace), 데이터는 `/data/<제품>/`.

## 문서

- [개요](docs/overview.md) · [구조와 자동 배포](docs/architecture.md) · [운영자 매뉴얼](docs/operator-manual.md) (서버 설치·설정·업데이트·트러블슈팅)
  · [알리바바 클라우드](docs/alibaba-cloud.md) · [남은 일](docs/todo.md) — 목차 [docs/README.md](docs/README.md)

## 현황 페이지

매일 자동 확인이 끝나면 저장소 현황을 HTML 한 장으로 만들어 S3 에 올린다 → `<BASE_URL>/status/index.html`
(읽기 전용, 저장소와 같은 접근 범위. 만드는 법은 [auto/README.md](auto/README.md#현황-페이지)).

![현황 페이지 (예시 데이터)](docs/images/status-page.png)

## 폴더 구조

```
rpmbuilder/
├─ build-rpm.sh            spec 하나 → RPM (대상 OS 컨테이너에서 빌드, 저장소 갱신)
├─ test-rpm.sh             빌드 → 저장소 → 설치/기동/업데이트/삭제 검사
├─ auto/                   매일 새 버전 확인 → 빌드·검사 → 서명 → S3 배포 (auto/README.md)
├─ lib/versions.sh         벤더에서 받을 수 있는 버전 확인 (test-rpm.sh, auto/ 공용)
├─ windows/                Windows 서버용 배포물 공용 스크립트
│  ├─ msi-lib.ps1          공식 MSI 받기·서명 검증·SHA256SUMS/LATEST (fetch-msi.ps1 들이 사용)
│  ├─ fetch-dbtop.ps1      *top 도구(dbtop) MSI 받기·SHA256SUMS 검증 (GitHub 릴리스)
│  └─ install-dbtop.ps1    Windows 서버에서 *top 도구 MSI 설치/업데이트 (예전 Python 판 정리)
├─ dev.ps1                 Windows(Docker Desktop)에서 위 스크립트 실행
├─ dev/Dockerfile          dev.ps1 이 쓰는 개발 환경 이미지
├─ catalog.yaml            대상 제품 목록과 원본 정보
├─ docs/                   개요·구조·운영자 매뉴얼 등 안내 문서 (docs/README.md 목차)
│  └─ images/              README 그림 (현황 페이지 화면)
├─ packages/
│  ├─ <제품>/
│  │  ├─ common/           같은 제품의 공통 파일 (서비스, 설정, 검사 스크립트)
│  │  └─ <저장소 ID>/      <저장소 ID>.spec  (+ 이 버전에만 필요한 파일)
│  ├─ mysql/      common/  mysql84/  mysql97/  mysql2610/  mysqltop0/
│  ├─ mongodb/    common/  mongodb83/  mongodb90/  mongosh2/  mongodb-tools100/  mongodbtop0/  windows/ (mongosh·tools MSI)
│  ├─ mssql/      mssqltop0/
│  ├─ oracle/     oracletop0/
│  ├─ dba/        dba-agent1/  dba-controller1/ (dbaagent: DB 서버 에이전트, 관리 서버 controller·dbactl)
│  ├─ postgresql/ postgresql19/  postgresqltop0/
│  ├─ clickhouse/ clickhouse268/ (26.8 LTS, 서버+클라이언트 한 패키지)
│  ├─ prometheus/ common/  node-exporter1/  mysqld-exporter0/  postgres-exporter0/  mongodb-exporter0/
│  │              sql-exporter0/  prometheus313/  alertmanager0/  windows/ (windows_exporter MSI, sql_exporter zip)
│  ├─ grafana/    grafana13/
│  ├─ release/    dba-release/ (저장소 등록 패키지: .repo 전부 + 공개키, auto/build-release.sh 로 빌드)
│  └─ datadog/    datadog-agent7/  windows/ (Windows MSI 미러/설치 스크립트)
├─ sources/                내려받은 원본 (자동, 커밋하지 않음)
├─ dist/                   결과 = S3 에 올릴 내용
│  ├─ al2023/<저장소 ID>/  RPM + repodata
│  └─ windows/<저장소 ID>/ MSI 또는 zip + SHA256SUMS + LATEST (S3 의 windows/<저장소 ID>)
└─ _build/                 작업 공간 (자동, 지워도 됨)
   └─ testrepo/            배포하지 않을 RPM(출시 후보 등) 검사용 저장소
```

- 저장소 ID = spec 이 있는 폴더 이름 = 서버의 `/etc/yum.repos.d/<저장소 ID>.repo`
- 빌드 재료 = spec 폴더의 파일 + `../common` 의 파일 (같은 이름이면 spec 폴더 우선)
- 검사 파일(`test-env.sh`, `test-inner.sh`)도 spec 폴더 → `../common` 순서로 찾음

## 자주 쓰는 명령 (Windows)

```powershell
.\dev.ps1 sh test-rpm.sh mysql84                 # 최신 2개 버전 자동 선택 → 빌드 → 검사
.\dev.ps1 sh test-rpm.sh mongodb90 9.0.7 9.0.8   # 버전 지정
$env:SKIP_BUILD='1'; .\dev.ps1 sh test-rpm.sh mysql84   # 빌드 생략, 저장소의 RPM 으로 검사
.\dev.ps1 sh build-rpm.sh packages/mysql/mysql84/mysql84.spec al2023 --define "mysql_ver 8.4.13.1"
.\packages\datadog\windows\fetch-msi.ps1         # Windows MSI 최신 2개 받기 + 서명 검증 (datadog-agent7)
.\packages\mongodb\windows\fetch-msi.ps1         # mongosh2, mongodb-tools100 MSI
.\packages\prometheus\windows\fetch-windows.ps1  # windows-exporter0 MSI, sql-exporter0 zip (릴리스 sha256sums.txt 로 검증)
.\windows\fetch-dbtop.ps1                         # *top 도구 5개 MSI (mysqltop0, postgresqltop0, mongodbtop0, mssqltop0, oracletop0)
```

검사 진행 상황은 `_build/logs/latest.progress` (단계·실패 항목·결과, 한국 시간)를 열어 보면 된다.
화면 출력 전체는 `_build/logs/<저장소 ID>-<시각>.log`.

리눅스 빌드 서버에서는 `dev.ps1` 없이 `sh test-rpm.sh ...`, `sh build-rpm.sh ...` 로 실행한다.

## 새 버전/제품 추가

- 같은 제품의 새 메이저 (예: mysql 27.4): `packages/mysql/mysql2704/mysql2704.spec` 만 만들고
  `major`, 기본 버전 값을 바꾼다. 서비스/설정/검사는 `common/` 을 그대로 쓴다.
- 새 제품: `packages/<제품>/<저장소 ID>/` 에 spec, `test-env.sh`, `test-inner.sh` 를 만든다.
  (기존 제품 폴더를 참고)
- 같은 버전을 다시 빌드할 때는 Release 를 올린다: `REL=2` / `--define "rel 2"`.
  이미 저장소에 있는 버전-릴리스는 build-rpm.sh 가 덮어쓰지 않는다.

## 리눅스 서버 설치/업데이트

저장소 등록 패키지(dba-release)로 등록한 뒤 `yum install` / `yum update` 한다 → [auto/README.md](auto/README.md#클라이언트).
제품별 첫 기동·설정·롤백·트러블슈팅은 [운영자 매뉴얼](docs/operator-manual.md).
S3 에 접속할 수 없는 서버(인터넷·S3 VPC 엔드포인트 없음)는 RPM 을 복사해 `localinstall` 한다
→ [S3 에 접속할 수 없는 서버](auto/README.md#s3-에-접속할-수-없는-서버).

## Windows 서버 설치/업데이트

S3 의 `windows/<저장소 ID>/` 에서 받아 SHA256(와 datadog·MongoDB MSI 는 벤더 코드 서명)을 확인한 뒤 설치한다. 업데이트는 같은 명령을 다시 실행.

| 저장소 | 형태 | 설치 스크립트 |
|---|---|---|
| datadog-agent7 | 공식 MSI | `packages/datadog/windows/install-datadog-agent.ps1 -RepoUrl <주소>` (최초 설치는 API 키 필요) |
| mongosh2, mongodb-tools100 | 공식 MSI | `packages/mongodb/windows/install-mongodb-msi.ps1 -Repo <저장소 ID> -RepoUrl <주소>` |
| mysqltop0, postgresqltop0, mongodbtop0, mssqltop0, oracletop0 | dbtop MSI (서명 없음, SHA256 검증) | `windows/install-dbtop.ps1 -Repo <저장소 ID> -RepoUrl <주소>` (예전 Python 판이 있으면 지움) |
| windows-exporter0 | 공식 MSI | `packages/prometheus/windows/install-windows-exporter.ps1 -RepoUrl <주소> [-Collectors ...] [-Firewall]` (서비스 windows_exporter, 포트 9182) |
| sql-exporter0 | 공식 zip | `packages/prometheus/windows/install-sql-exporter.ps1 -RepoUrl <주소>` (서비스 sql_exporter, 포트 9399, 설정 `C:\ProgramData\DBA\sql_exporter`) |

`<주소>` = `https://<버킷>.s3.<리전>.amazonaws.com/windows/<저장소 ID>` (로컬/공유 폴더도 가능)
