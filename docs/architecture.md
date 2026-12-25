# rpmbuilder 구조와 자동 배포

> 대상: DBA 팀 · 기준일: 2026-12-24 · 상세: [auto/README.md](../auto/README.md)

## 1. 구조

![AWS 구성도](images/architecture-aws.png)

![Alibaba Cloud 구성도](images/architecture-alibaba.png)

*구성도 원본: [architecture-aws.drawio](images/architecture-aws.drawio), [architecture-alibaba.drawio](images/architecture-alibaba.drawio) (draw.io 로 편집)*

```
벤더 tarball ─▶ build-rpm.sh ─▶ test-rpm.sh ─────────────▶ publish-s3.sh ─▶ S3 YUM 저장소
              (대상 OS 컨테이너   (깨끗한 컨테이너에서            (GPG 서명,
               에서 빌드)          설치→기동→업데이트→삭제 검사)    repodata 갱신)
```

- **빌드**: spec 하나 → RPM. 대상 OS 컨테이너에서 빌드하므로 빌드 서버 OS 와 무관
- **원본 검증**: 벤더가 체크섬을 주는 제품은 내려받은 파일을 비교 (ClickHouse sha512)
- **검사**: 이전 버전 설치 → 기동·접속 → 새 버전으로 업데이트 → 설정·데이터 보존 확인 → 삭제. 제품마다 30~90개 항목
- **배포 순서**: RPM → repodata → repomd.xml → 서명 (yum 이 반쯤 갱신된 저장소를 읽지 않도록). 옛 RPM 은 기본으로 지우지 않음 → 문제 시 `yum downgrade` (보관 정책: 최근 5개 버전만 남기는 정리 기능이 있으나 기본은 확인만, [auto/README.md — 보관 정책](../auto/README.md#보관-정책-prune))

## 2. 자동 배포

- 빌드 서버(EC2)의 systemd 타이머가 매일 03:00(KST) 실행
- 새 버전 확인 → 빌드 → 검사 → **검사 통과 시에만** 서명·업로드 → Slack 알림
- 검사 실패 시 S3 는 바뀌지 않음
- ClickHouse 처럼 패치가 잦은 제품은 **마지막 배포 후 N일(30일)** 이 지나야 배포
- MySQL 감사 플러그인은 항상 GitHub 최신 릴리스로 빌드. MySQL 버전이 그대로여도 플러그인 새 릴리스가 나오면 같은 버전을 Release+1 로 다시 빌드·배포
- 보류: `/etc/dba-repo/hold` (전체), `/etc/dba-repo/hold-<저장소 ID>` (그 저장소만)
- 새 메이저(예: 다음 MySQL LTS)는 자동으로 만들지 않음 → spec 추가 후 첫 업로드는 수동

## 3. 현황 페이지

웹 관리 사이트 대신 **읽기 전용 HTML 한 장**(`<저장소 주소>/status/index.html`)을 매일 갱신한다.
저장소별 최신 버전·벤더 최신·상태(최신/새 버전/대기/보류/오류/수동)·최근 배포 기록을 보여 준다.
(관리 사이트를 따로 두지 않은 이유: 로그인·권한·운영 부담 대비 얻는 것이 적고, 변경은 git·설정 파일로 충분.
자세한 이유는 [auto/README.md — 현황 페이지](../auto/README.md#현황-페이지))
