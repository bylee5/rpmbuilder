# rpmbuilder 개요

> 대상: DBA 팀 · 기준일: 2026-12-24

## 1. 한 줄 요약

DB·DBA 도구·모니터링 도구를 **사내 규칙에 맞춘 RPM** 으로 만들어 **S3 YUM 저장소**에 올리고, 서버에서는 `yum install` / `yum update` 로 설치·업데이트한다.
새 버전은 매일 자동으로 확인하고, 빌드 → 설치·기동·업데이트·삭제 검사 → 서명 → 배포까지 사람 손 없이 진행한다.

## 2. 왜 만들었나

- 서버마다 tarball 을 손으로 풀고 링크·계정·디렉터리를 만들던 방식 → 서버마다 경로·권한·설정이 달라짐
- 공식 RPM 은 제품마다 경로·서비스 이름·설정 위치가 제각각이고, 메이저 업그레이드가 의도치 않게 일어날 수 있음
- 패치가 나올 때마다 수동 검증·배포가 필요 → 반영이 늦고 누락 발생

## 3. 사내 패키지 규칙

| 항목 | 규칙 | 예 |
| --- | --- | --- |
| 패키지 이름 | 제품 이름 그대로 | `mysql`, `mongodb`, `postgresql` |
| 버전 표기 | `Epoch 2`, Release `N.DBA` | `mysql-2:8.4.13.1-10.DBA` |
| 설치 위치 | `/opt/<제품>` (경로에 버전 없음) + `/usr/local/bin` 링크 | `/opt/mysql/bin/mysqld` |
| 설정 | `/etc/<제품>/` (업데이트 시 수정한 설정은 보존) | `/etc/mysql/my.cnf` |
| 데이터·로그 | `/data/<제품>/` | `/data/mysql/{data,logs,binlog,tmp}` |
| 저장소 | 메이저별로 분리 | `mysql84`, `mysql97` |

- 같은 패키지를 주는 저장소(mysql84·mysql97·mysql2610, mongodb83·mongodb90)는 **서버에서 하나만 켠다** → 메이저가 바뀌는 업그레이드는 일어나지 않음
- 메이저 간 업그레이드는 패키지 업데이트로 하지 않음 (설치 단계에서 차단, 별도 마이그레이션 절차)

## 4. 관리 대상

### Linux (Amazon Linux 2023, x86_64)

| 구분 | 저장소 | 자동 배포 |
| --- | --- | --- |
| MySQL | mysql84 (8.4 LTS), mysql97 (9.7 LTS) — 감사 플러그인 server_audit 포함 | O |
| MySQL | mysql2610 (26.10) | 수동 |
| MongoDB | mongodb83, mongodb90 | O |
| PostgreSQL | postgresql19 | O |
| ClickHouse | clickhouse268 (26.8 LTS, 서버+클라이언트 한 패키지, Keeper 제외) | O (마지막 배포 후 30일 지나야) |
| 클라이언트·도구 | mysqlsh, mongosh2, mongodb-tools100, mysqltop0, postgresqltop0, mongodbtop0, mssqltop0, oracletop0, datadog-agent7 | O |
| DBA 운영 자동화 | dba-agent1 (DB 서버마다 설치), dba-controller1 (관리 서버: dba-controller + dbactl) | O |
| 모니터링 | prometheus313, alertmanager0, grafana13, node-exporter1, mysqld-exporter0, postgres-exporter0, mongodb-exporter0, sql-exporter0 | O |
| 저장소 등록 | dba-release (모든 .repo + 서명 공개키) | 저장소 추가 시 |

전체 목록과 원본 정보는 [catalog.yaml](../catalog.yaml).

### Windows (MSI·zip)

datadog-agent7, mongosh2, mongodb-tools100, mysqltop0, postgresqltop0, mongodbtop0, mssqltop0, oracletop0, windows-exporter0, sql-exporter0
→ S3 `windows/<저장소 ID>/` 에서 SHA256(·벤더 코드 서명) 확인 후 설치 스크립트로 설치

### DBA 도구 메모

- **\*top 도구 (dbtop, Go)**: mysqltop, postgresqltop, mongodbtop, mssqltop, oracletop. 실행 파일 하나라 Python·DB 클라이언트 라이브러리가 필요 없다. oracletop 은 Oracle 19c 이상(CDB/PDB), Oracle Client 불필요.
- **dbaagent**: DB 서버의 agent 가 관리 서버의 controller 에 mTLS 로 등록하고 작업을 받아 실행한다. 소스: <https://github.com/bylee5/dbaagent>
- **MySQL 감사 플러그인 server_audit**: 사내 개발 플러그인(<https://github.com/bylee5/mysql-server-audit>, 현재 0.7.0). mysql84·mysql97 에 포함, 적재만 하고 기록은 OFF.

설치·설정 방법은 [운영자 매뉴얼](operator-manual.md) 참고.

## 5. MySQL my.cnf 주요 결정

| 항목 | 값 | 비고 |
| --- | --- | --- |
| 버퍼 풀·redo 로그 | `innodb_dedicated_server = ON` (자동 계산) | 메모리 4GB 초과 시 75%, redo = CPU/2 GB (최대 16GB). my.cnf 에 직접 적으면 그 값이 우선 |
| buffer_pool_instances / page_cleaners | 8 / 8 | 작은 서버(4~8GB)는 1GB 단위 올림으로 비율이 75% 를 넘을 수 있음 (유지하기로 결정) |
| tmpdir | `/data/mysql/tmp` | AL2023 의 `/tmp` 는 tmpfs(메모리) |
| binlog | 기본 꺼짐 |  |
| 메모리 할당자 | jemalloc |  |
| 감사 플러그인 | server_audit 적재, 로깅은 OFF | 사내 개발 플러그인 |

## 6. 참고

- 코드·상세 문서: [README.md](../README.md), [auto/README.md](../auto/README.md)
- 문의: DBA 팀
