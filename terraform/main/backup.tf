# 온프레미스 DB(PostgreSQL) 백업 보관용 S3 버킷
# - DB 장비(노트북)에서 pg_dump 한 파일을 올립니다(onprem-db/backup.sh). 장비 분실·고장 대비, 인계 때 새 장비가 여기서 받음
# - 업로드는 운영자의 aws login 자격 증명으로 합니다(장기 액세스 키 없음)
# - 30일이 지난 백업은 자동 삭제(개인정보 보관 기간 30일과 맞춤)
# - 객체가 남아 있으면 terraform destroy 가 버킷을 지우지 않습니다(force_destroy = false). 정리 순서는 operations.md 9절

resource "aws_s3_bucket" "db_backup" {
  bucket = "${var.project}-db-backup-${data.aws_caller_identity.current.account_id}"

  tags = { Name = "${var.project}-db-backup" }
}

data "aws_caller_identity" "current" {}

# 버전 관리: 실수로 덮어쓰거나 지운 백업을 되살릴 수 있게
resource "aws_s3_bucket_versioning" "db_backup" {
  bucket = aws_s3_bucket.db_backup.id

  versioning_configuration {
    status = "Enabled"
  }
}

# 저장 시 암호화 (S3 관리형 키, 추가 비용 없음)
resource "aws_s3_bucket_server_side_encryption_configuration" "db_backup" {
  bucket = aws_s3_bucket.db_backup.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

# 퍼블릭 접근 4가지 모두 차단
resource "aws_s3_bucket_public_access_block" "db_backup" {
  bucket = aws_s3_bucket.db_backup.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# 수명 주기: 30일 지난 백업 삭제, 덮어써진 이전 버전은 7일 뒤 삭제, 끊긴 업로드 조각은 1일 뒤 정리
resource "aws_s3_bucket_lifecycle_configuration" "db_backup" {
  bucket = aws_s3_bucket.db_backup.id

  rule {
    id     = "expire-db-backups"
    status = "Enabled"

    filter {}

    expiration {
      days = 30
    }

    noncurrent_version_expiration {
      noncurrent_days = 7
    }

    abort_incomplete_multipart_upload {
      days_after_initiation = 1
    }
  }

  depends_on = [aws_s3_bucket_versioning.db_backup]
}
