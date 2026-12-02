# 상태 파일 저장 위치: bootstrap 에서 만든 버킷의 main/ 경로
# backend 블록에는 변수를 쓸 수 없어서 값을 직접 적습니다.

terraform {
  backend "s3" {
    bucket       = "cs-weekly-tfstate-932651885077"
    key          = "main/terraform.tfstate"
    region       = "ap-northeast-2"
    encrypt      = true
    use_lockfile = true # S3 네이티브 잠금 (Terraform 1.10+)
  }
}
