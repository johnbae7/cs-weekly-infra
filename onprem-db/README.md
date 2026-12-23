# 온프레미스 DB (PostgreSQL 18)

앱 DB를 AWS(RDS) 대신 **온프레미스 장비**(인프라 담당 맥북)에 둡니다. 발표(12/28)까지 운영하고 발표 뒤 삭제합니다(장비 이전·인계 없음).
클러스터 노드와는 **Tailscale**(WireGuard 기반 메시 VPN)로 연결합니다. 결정 이유는 [ADR 0001](../docs/adr/0001-onprem-db.md)·[0002](../docs/adr/0002-tailscale.md), 운영 요약은 `docs/operations.md` 10절.

```
backend Pod → 워커 노드(tag:k8s) ══ Tailscale ══▶ DB 장비(tag:db) 100.x:5432
                                                  └ tailscale serve → 127.0.0.1:5432 → Docker(postgres:18)
```

| 항목 | 값 |
|---|---|
| 이미지 | `postgres:18` (2026-12-07 기준 18.7) |
| DB / 인코딩 / 정렬 | `cs_weekly` / UTF-8 / PostgreSQL 내장 `C.UTF-8` (장비를 옮겨도 정렬 결과가 같음) |
| 계정 | `postgres`(슈퍼유저, **컨테이너 안에서만**), `cs_owner`(소유자, CREATEROLE, 슈퍼유저 아님), `cs_app`(앱, 앱 저장소 `apply_roles`가 생성) |
| 접속 허용 | `pg_hba.conf`(저장소 파일을 그대로 사용): 네트워크로는 **TLS 접속(`hostssl`)**만, `cs_weekly`에 `cs_owner`·`cs_app`만 SCRAM 비밀번호, 나머지(평문 접속, 슈퍼유저) 거부 |
| 노출 | 포트는 `127.0.0.1:5432`에만. tailnet에는 `tailscale serve`로만(같은 와이파이의 다른 기기에서는 안 보임) |
| 접근 정책 | `tailscale/policy.hujson`: `tag:k8s` → `tag:db` 5432만 |
| TLS | **켬**(자체 서명 인증서, TLS 1.2 이상). 앱은 `sslmode=require`. Tailscale 구간 암호화에 더해 DB 연결 자체도 암호화(보안 담당 의견, 2026-12-08). `require`는 서버 인증서를 검증하지 않음 → `verify-full`은 4주차 검토 |

## 1. 처음 구축

준비: Docker, Tailscale(관리 콘솔에서 이 장비에 `tag:db` 태그, 키 만료 끄기), 디스크 암호화(macOS FileVault / Linux LUKS), 방화벽 켜기.

```bash
cd onprem-db

# 비밀번호 3개 생성 (값은 화면에 나오지 않음, 파일 권한 600)
umask 077 && printf 'POSTGRES_PASSWORD=%s\nCS_OWNER_PASSWORD=%s\nCS_APP_PASSWORD=%s\n' \
  "$(openssl rand -hex 32)" "$(openssl rand -hex 32)" "$(openssl rand -hex 32)" > .env

# 서버 인증서·키 (1년, 저장소 밖 certs/ 에 생성, .gitignore 대상)
mkdir -p certs && (cd certs && umask 077 && openssl req -new -x509 -days 365 -nodes \
  -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -keyout server.key -out server.crt \
  -subj "/CN=cs-weekly-db" -addext "subjectAltName=DNS:cs-weekly-db,DNS:localhost,IP:<tailnet 주소>,IP:127.0.0.1")

docker compose up -d
docker compose ps                                   # (healthy)
tailscale serve --bg --tcp 5432 tcp://127.0.0.1:5432
tailscale serve status                              # tcp://<tailnet 주소>:5432 (tailnet only)
```

`init/01-cs-weekly.sh`는 **데이터 볼륨이 비어 있을 때 한 번만** 실행됩니다(cs_owner, cs_weekly). 접속 규칙은 `compose.yaml`의 `hba_file`로 저장소의 `pg_hba.conf`를 직접 쓰므로, 규칙을 바꾸면 `docker compose restart`만 하면 됩니다.

**인증서 갱신**: 만료(1년) 전에 같은 명령으로 다시 만들고 `docker compose restart`. `require` 방식이라 앱 쪽 변경은 없습니다. 장비 이전 때는 새 장비에서 새로 만들면 됩니다(백업 대상 아님).

## 2. 확인 (2026-12-07 결과)

```bash
# 설정
docker exec cs-weekly-db psql -U postgres \
  -c "SELECT rolname, rolsuper, rolcreaterole FROM pg_roles WHERE rolname LIKE 'cs_%';" \
  -c "SELECT datname, pg_encoding_to_char(encoding), datlocprovider, datlocale FROM pg_database WHERE datname='cs_weekly';"

# 슈퍼유저 네트워크 접속은 거부돼야 함 → "pg_hba.conf rejects connection"
docker exec cs-weekly-db psql -h 127.0.0.1 -U postgres -d postgres -c "select 1"

# 소유자 TLS 접속은 돼야 함 (ssl = t)
docker exec cs-weekly-db sh -c 'PGPASSWORD="$CS_OWNER_PASSWORD" psql "host=127.0.0.1 dbname=cs_weekly user=cs_owner sslmode=require" -Atc "select current_user, ssl, version from pg_stat_ssl where pid = pg_backend_pid()"'

# 평문 접속은 거부돼야 함 → "no encryption"
docker exec cs-weekly-db sh -c 'PGPASSWORD="$CS_OWNER_PASSWORD" psql "host=127.0.0.1 dbname=cs_weekly user=cs_owner sslmode=disable" -c "select 1"'
```

2026-12-08 TLS 적용 뒤: `cs_app`·`cs_owner` + `sslmode=require` 접속(TLS 1.3), 평문 접속 거부, 슈퍼유저 거부 확인.

클러스터에서 확인(워커마다 Pod 하나씩, 비밀번호는 임시 Secret): `docs/operations.md` 10절.

### 재검증 기록 (2026-12-23, 보안 점검 V-06)

12/8 시험은 DB 컨테이너 안 `127.0.0.1`에서 한 것이라, 운영 경로(클러스터 Pod → Tailscale → DB)의 평문 거부와 저장된 비밀번호 형식은 기록이 없었습니다. 운영 중인 클러스터·DB에서 다시 확인했습니다. 비밀번호·해시 전체는 출력하지 않았습니다.

| # | 확인 | 방법 | 결과 |
|---|---|---|---|
| ① | 운영 backend 세션이 모두 TLS | `pg_stat_activity` + `pg_stat_ssl` (네트워크 접속만) | `cs_app` 2개 모두 `ssl = t`, `TLSv1.3`, `TLS_AES_256_GCM_SHA384` |
| | 서버 설정 | `SHOW` | `ssl = on`, `ssl_min_protocol_version = TLSv1.2`, `password_encryption = scram-sha-256` |
| | 적용 중인 `pg_hba.conf` | `pg_hba_file_rules` | 10줄 `local all all trust` / 14줄 `hostssl cs_weekly cs_owner,cs_app scram-sha-256` / 17줄 `host all all reject` |
| ② | 저장된 비밀번호 형식 | `left(pg_authid.rolpassword, 14)` | `cs_owner`·`cs_app` 모두 `SCRAM-SHA-256$` |
| 대조 | 경로·TLS 정상 | 클러스터 임시 Pod, `cs_app` + `require`, 비밀번호 없음 | `fe_sendauth: no password supplied` (허용 규칙 통과, 비밀번호 단계까지 감) |
| ③ | 클러스터에서 평문 접속 거부 | 같은 Pod, `cs_app` + `disable` | `pg_hba.conf rejects connection for host "172.20.0.1", user "cs_app", database "cs_weekly", no encryption` |
| ④ | 슈퍼유저 네트워크 접속 거부 | 같은 Pod, `postgres` + `require` | `pg_hba.conf rejects connection for host "172.20.0.1", user "postgres", database "cs_weekly", SSL encryption` |
| 추가 | API 문서 비공개 | 클러스터 안에서 `http://backend:8000/…` 직접 호출 | `/docs`·`/redoc`·`/openapi.json` 모두 404 (`API_DOCS_ENABLED=false`) |

```bash
# ③·④ + 대조: 비밀번호를 넘기지 않음 (pg_hba.conf 거부는 인증 전에 일어남)
kubectl run v06-check --rm -i --restart=Never --image=postgres:18 --env=PGCONNECT_TIMEOUT=5 -- sh -c '
H=<DB 장비 tailnet 주소>
psql "host=$H dbname=cs_weekly user=cs_app sslmode=require"   -c "select 1" 2>&1   # 대조
psql "host=$H dbname=cs_weekly user=cs_app sslmode=disable"   -c "select 1" 2>&1   # ③
psql "host=$H dbname=cs_weekly user=postgres sslmode=require" -c "select 1" 2>&1   # ④'
```

- 대조 줄이 시간 초과(`timeout expired`)면 거부가 아니라 경로 문제(Tailscale·Calico)이므로 ③·④를 증거로 쓰지 않습니다.
- `client_addr`·거부 메시지의 주소가 Pod IP가 아니라 `172.20.0.1`인 것은 Docker Desktop이 컨테이너 앞에서 출발지 주소를 바꾸기 때문입니다. 그래서 출발지 제한은 `pg_hba.conf`가 아니라 Tailscale 정책(`tag:k8s` → `tag:db` tcp 5432)이 맡습니다.
- 남은 한계: `sslmode=require`는 서버 인증서를 검증하지 않습니다(`verify-full` 미적용).

## 3. 켜는 순서·끄는 순서

- **켤 때**: DB 장비에서 Docker 실행 확인 → **Tailscale Connect** → 클러스터 인스턴스 시작
- **끌 때**: 클러스터 중지 → (선택) Tailscale Disconnect. 컨테이너는 `restart: unless-stopped`라 그대로 둬도 됨
- DB 장비가 꺼지거나 잠자기·덮개 닫힘이면 backend `/health/ready`가 실패해 Pod가 NotReady(화면 503). 장비가 돌아오면 자동 복구(앱 `pool_pre_ping`)
- macOS는 덮개를 닫으면 무조건 잠자기(외부 모니터 없을 때). 작업 중에는 덮개를 열고 `caffeinate -i`. Linux는 `/etc/systemd/logind.conf`의 `HandleLidSwitch=ignore`로 덮개를 닫아도 계속 동작 가능

## 4. 백업

```bash
aws login                       # 백업 버킷 업로드용 자격 증명
bash onprem-db/backup.sh
```

| 위치 | 보관 | 보호 |
|---|---|---|
| 장비 `~/cs-weekly-db-backups/` | 7일(스크립트가 정리) | 파일 권한 600, 디스크 암호화 |
| S3 `cs-weekly-db-backup-<계정ID>` (`terraform/main/backup.tf`) | **30일 뒤 자동 삭제**(이전 버전 7일) | SSE-S3 암호화, 퍼블릭 차단, 버전 관리 |

- 되돌릴 수 없는 작업(`purge_pii` 첫 실행, 마이그레이션, 장비 이전) **전에는 반드시** 백업합니다.
- `globals-*.sql`에는 계정 비밀번호 **해시**가 들어 있습니다. 메신저·공유 드라이브에 올리지 않습니다.

## 5. 복원

```bash
# 새(빈) 컨테이너에 계정 → 데이터 순서로
docker exec -i cs-weekly-db psql -U postgres -v ON_ERROR_STOP=0 < globals-<시각>.sql   # 이미 있는 계정은 오류(무시)
docker exec -i cs-weekly-db pg_restore -U postgres -d cs_weekly --clean --if-exists --no-owner --role=cs_owner < cs_weekly-<시각>.dump
```

복원 뒤 앱 저장소에서 `python -m scripts.apply_roles`로 cs_app 권한을 다시 맞춥니다.

### 복원 시험 기록 (2026-12-16)

운영 DB 를 건드리지 않고, 같은 컨테이너의 **시험용 DB** 에 복원해 운영 DB 와 비교한 뒤 지웠습니다. 장비의 로컬 파일이 없어진 상황을 가정해 **S3 사본**으로 복원했습니다.

```bash
bash onprem-db/backup.sh                                   # 16:42 KST, cs_weekly-20261216T074224Z.dump (1.8MB)
aws s3 cp s3://cs-weekly-db-backup-<계정ID>/cs_weekly-20261216T074224Z.dump ./   # cmp 로 로컬 파일과 같음 확인
docker exec cs-weekly-db psql -U postgres -c "create database cs_weekly_restore_test"
docker exec -i cs-weekly-db pg_restore -U postgres -d cs_weekly_restore_test --no-owner --no-acl --exit-on-error < cs_weekly-20261216T074224Z.dump
# 비교 뒤
docker exec cs-weekly-db psql -U postgres -c "drop database cs_weekly_restore_test"
```

| 확인 | 결과 |
|---|---|
| 백업 (덤프 + S3 업로드) | 약 2초 |
| S3 사본 | 로컬 파일과 바이트 단위로 같음 (`cmp`) |
| 복원 시간 | **0.45초** (오류 없음, `--exit-on-error`) |
| 테이블 11개 행 수 | 모두 같음 (consults 73,212 · security_events 2,040 · uploads 97 · reports 64 · users 6 · issues 4 · alembic_version 1, 나머지 0) |
| 내용 | reports · users · uploads · consults 전체 행의 MD5 가 운영 DB 와 같음 |
| 스키마 | 마이그레이션 버전 `0009`, 인덱스 28개, 외래 키 21개 모두 같음 |
| 정리 | 시험용 DB 삭제, 내려받은 파일 삭제 |

- 시험용 DB 에는 `--no-owner --no-acl` 로 복원해 계정·권한은 확인하지 않았습니다. 실제 장애 복원은 위 순서(계정 `globals` → `--role=cs_owner` → `apply_roles`)를 따릅니다.
- **RPO(복구 시점 목표)**: 백업을 사람이 스크립트로 실행하므로, 마지막 백업 이후의 변경은 잃습니다. 되돌릴 수 없는 작업 전에는 반드시 백업합니다.
- **RTO(복구 시간 목표)**: 이 데이터 양(덤프 약 1.8MB)에서는 복원 자체가 1초 미만이고, 실제 복구 시간은 장비 준비·Tailscale 연결·계정 복원 같은 절차 시간이 대부분입니다(6절).

## 6. 장비 이전 (인계)

> 2026-12-22 결정으로 이번 과정에서는 장비를 옮기지 않습니다. 장비를 바꿔야 할 때를 위한 절차로 남겨 둡니다.

1. 공지 → backend를 0개로(`kubectl scale deploy backend --replicas=0`) — 덤프 중 새 쓰기 방지
2. 기존 장비에서 `backup.sh`
3. 새 장비: 1절 구축(**`.env`는 기존 값을 안전하게 옮겨 같은 비밀번호 사용** → Secret 변경 불필요) → S3에서 받은 파일로 5절 복원
4. 새 장비에 Tailscale `tag:db`, 이름 `cs-weekly-db`(기존 장비 이름은 먼저 바꾸거나 기기 삭제)
5. 검증: 테이블별 행 수, `alembic current`, `apply_roles`
6. 클러스터 Secret의 DB 주소를 새 장비의 tailnet 주소로 바꾸고 backend를 다시 2개로
7. 기존 장비는 며칠 롤백용으로 둔 뒤 7절로 정리

## 7. 삭제 (교육 종료 뒤 또는 장비 이전 뒤)

```bash
tailscale serve --tcp 5432 off
docker compose down -v                  # -v: 데이터 볼륨 cs-weekly-db-data 까지 삭제
rm -f onprem-db/.env
rm -rf ~/cs-weekly-db-backups
```

그다음 Tailscale 관리 콘솔에서 기기 삭제. S3 백업 버킷은 `terraform destroy` 정리 순서에 따릅니다(`docs/operations.md` 9절).
