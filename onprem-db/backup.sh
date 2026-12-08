#!/bin/bash
# 온프레미스 DB 백업: 장비 안에 저장 → S3 백업 버킷에 업로드 → 오래된 로컬 파일 정리
#
# 만드는 파일 (둘 다 있어야 다른 장비에서 그대로 복원 가능)
#   cs_weekly-<시각>.dump  : pg_dump 사용자 지정 형식(-Fc). 테이블·데이터 (논리 백업이라 CPU·OS가 달라도 복원 가능)
#   globals-<시각>.sql     : pg_dumpall --globals-only. 계정(cs_owner, cs_app)과 비밀번호 해시
#
# 사용법 (DB 장비에서, aws login 상태):  bash onprem-db/backup.sh
# 바꿀 수 있는 값(환경 변수): CONTAINER, DB, BACKUP_DIR, KEEP_DAYS, BUCKET
set -euo pipefail

CONTAINER="${CONTAINER:-cs-weekly-db}"
DB="${DB:-cs_weekly}"
BACKUP_DIR="${BACKUP_DIR:-$HOME/cs-weekly-db-backups}"   # 저장소 밖. 디스크 암호화(FileVault 등)된 위치
KEEP_DAYS="${KEEP_DAYS:-7}"                              # 로컬 보관 일수 (S3는 30일 뒤 자동 삭제)
TS="$(date -u +%Y%m%dT%H%M%SZ)"

umask 077                                                # 만든 파일은 본인만 읽기·쓰기
mkdir -p "$BACKUP_DIR"
DUMP="$BACKUP_DIR/${DB}-${TS}.dump"
GLOBALS="$BACKUP_DIR/globals-${TS}.sql"

echo "1) 덤프: $DB, 계정"
docker exec "$CONTAINER" pg_dump -U postgres -Fc "$DB" > "$DUMP"
docker exec "$CONTAINER" pg_dumpall -U postgres --globals-only > "$GLOBALS"

echo "2) 검증: 덤프 목록을 읽을 수 있는지"
docker exec -i "$CONTAINER" pg_restore --list < "$DUMP" > /dev/null

echo "3) S3 업로드"
ACCOUNT="$(aws sts get-caller-identity --query Account --output text)"
BUCKET="${BUCKET:-cs-weekly-db-backup-${ACCOUNT}}"
aws s3 cp "$DUMP"    "s3://${BUCKET}/$(basename "$DUMP")"    --only-show-errors
aws s3 cp "$GLOBALS" "s3://${BUCKET}/$(basename "$GLOBALS")" --only-show-errors

echo "4) 로컬 정리: ${KEEP_DAYS}일 지난 파일 삭제"
find "$BACKUP_DIR" -type f \( -name '*.dump' -o -name 'globals-*.sql' \) -mtime +"$KEEP_DAYS" -delete

ls -l "$DUMP" "$GLOBALS"
echo "백업 완료: s3://${BUCKET}/ 에 $(basename "$DUMP"), $(basename "$GLOBALS")"
