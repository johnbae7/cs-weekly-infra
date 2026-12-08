#!/bin/bash
# 데이터 폴더가 비어 있을 때 한 번만 실행됩니다(postgres 공식 이미지의 /docker-entrypoint-initdb.d).
# 1) 소유자 계정 cs_owner 생성: 로그인, CREATEROLE(apply_roles 가 cs_app 을 만들기 위해), 슈퍼유저 아님
# 2) 앱 DB cs_weekly 생성: 소유자 cs_owner, UTF-8 (정렬 규칙은 initdb 의 내장 C.UTF-8 을 따름)
# 3) 접속 허용 규칙을 데이터 폴더에도 복사 (실제 서버는 compose.yaml 의 hba_file 로 저장소 파일을 직접 씀)
# 앱 계정 cs_app 은 여기서 만들지 않습니다. 마이그레이션 뒤 앱 저장소의 `python -m scripts.apply_roles` 가 만듭니다.
set -euo pipefail

: "${CS_OWNER_PASSWORD:?CS_OWNER_PASSWORD 가 비어 있습니다}"

psql -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" --dbname "$POSTGRES_DB" \
  --set=owner_pw="$CS_OWNER_PASSWORD" <<'SQL'
CREATE ROLE cs_owner LOGIN CREATEROLE NOSUPERUSER NOCREATEDB PASSWORD :'owner_pw';
CREATE DATABASE cs_weekly OWNER cs_owner ENCODING 'UTF8' TEMPLATE template0;
SQL

cp /etc/cs-weekly/pg_hba.conf "$PGDATA/pg_hba.conf"
echo "cs-weekly 초기화 완료: cs_owner, cs_weekly, pg_hba.conf"
