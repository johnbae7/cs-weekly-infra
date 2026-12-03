# Terraform 상태(state)를 저장할 S3 버킷을 만드는 코드입니다.
# 이 폴더는 처음 한 번만 실행합니다. 나머지 인프라는 terraform/main 에서 관리합니다.

terraform {
  # 1.10 이상: S3 backend 의 네이티브 잠금(use_lockfile) 지원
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
      Project   = "cs-weekly"
      ManagedBy = "terraform"
      Stack     = "bootstrap"
    }
  }
}

variable "region" {
  description = "AWS 리전"
  type        = string
  default     = "ap-northeast-2"
}
