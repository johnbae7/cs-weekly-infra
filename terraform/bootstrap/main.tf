# 현재 자격 증명의 계정 ID 조회 (버킷 이름을 전 세계에서 고유하게 만들기 위해)
data "aws_caller_identity" "current" {}

# 상태 저장용 버킷. 이름 예: cs-weekly-tfstate-123456789012
resource "aws_s3_bucket" "tfstate" {
  bucket = "cs-weekly-tfstate-${data.aws_caller_identity.current.account_id}"
}

# 버전 관리: 상태 파일이 깨지거나 잘못 덮어써지면 이전 버전으로 복구
resource "aws_s3_bucket_versioning" "tfstate" {
  bucket = aws_s3_bucket.tfstate.id

  versioning_configuration {
    status = "Enabled"
  }
}

# 저장 시 암호화 (S3 관리형 키, SSE-S3)
resource "aws_s3_bucket_server_side_encryption_configuration" "tfstate" {
  bucket = aws_s3_bucket.tfstate.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

# 퍼블릭 접근 4가지 모두 차단
resource "aws_s3_bucket_public_access_block" "tfstate" {
  bucket = aws_s3_bucket.tfstate.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

output "tfstate_bucket" {
  description = "terraform/main 의 backend 설정에 넣을 버킷 이름"
  value       = aws_s3_bucket.tfstate.bucket
}
