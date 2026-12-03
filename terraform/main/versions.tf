# 클러스터 인프라(VPC, 보안 그룹, IAM, EC2)를 만드는 코드입니다.
# 상태 파일은 bootstrap 에서 만든 S3 버킷에 저장합니다 (backend.tf).

terraform {
  required_version = ">= 1.10"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }
}

provider "aws" {
  region = var.region

  # 이 코드로 만드는 모든 자원에 자동으로 붙는 태그
  default_tags {
    tags = {
      Project   = var.project
      ManagedBy = "terraform"
      Stack     = "main"
    }
  }
}
