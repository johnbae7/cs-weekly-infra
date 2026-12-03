# 이 폴더의 상태 파일을 S3 버킷에 저장합니다.
# 처음 apply 때는 버킷이 없어서 로컬에 저장했고, 버킷을 만든 뒤 이 설정을 추가해
# `terraform init -migrate-state` 로 상태를 버킷으로 옮겼습니다.
# backend 블록에는 변수를 쓸 수 없어서 값을 직접 적습니다.

terraform {
  backend "s3" {
    bucket       = "cs-weekly-tfstate-932651885077"
    key          = "bootstrap/terraform.tfstate"
    region       = "ap-northeast-2"
    encrypt      = true
    use_lockfile = true # S3 네이티브 잠금 (Terraform 1.10+)
  }
}
