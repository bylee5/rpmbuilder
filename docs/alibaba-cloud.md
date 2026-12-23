# rpmbuilder 알리바바 클라우드

> 대상: DBA 팀 · 기준일: 2026-12-24 · 상태: 진행 중 · 빌드 서버 설정: [auto/README.md — 알리바바 클라우드](../auto/README.md#알리바바-클라우드-alibaba-cloud-linux-4--oss)

## 1. 개요

- 대상 OS: Alibaba Cloud Linux 4
- AL2023 용 RPM 은 대부분 동작하지만 **PostgreSQL 은 설치 불가** (OpenSSL 3.4·ICU 67 필요, 이 OS 는 OpenSSL 3.0·ICU 72) → 이 OS 용으로 따로 빌드
- 배포: S3 `yum/alinux4/` 에 올린 뒤 같은 내용을 **Alibaba OSS(cn-hangzhou)** 에 복사. 알리바바 서버는 같은 리전 OSS 내부 엔드포인트에서 받음 (인터넷·S3 공개 불필요)
- 알리바바 서버용 `.repo`·dba-release 는 OSS 주소를 가리킴 (`repos/alinux4/`)

```bash
yum install -y https://<버킷>.oss-cn-hangzhou-internal.aliyuncs.com/repos/alinux4/dba-release.rpm
yum install postgresql
```

## 2. 현재 상태

| 항목 | 상태 |
| --- | --- |
| 빌드·배포 코드 (Alibaba Cloud Linux 4 빌드 이미지, OSS 업로드, OSS 용 .repo·dba-release) | 완료 |
| postgresql19 빌드·검사 | 완료: 19.0-2 통과 (`log_line_prefix` 반영) |
| 매일 자동 배포 대상 | postgresql19 (빌드 서버 설정 `EXTRA_OS=alinux4`) |
| OSS 업로드 | 코드는 가짜 ossutil 로만 시험 → 실제 버킷에서 첫 업로드 때 확인 필요 |
| OSS 버킷·RAM 키(이 버킷 PutObject·GetObject·ListObjects 만), 버킷 정책(알리바바 VPC 읽기만 허용) | 준비 필요 |
| 첫 업로드 | 빌드 서버 구성 후 |
