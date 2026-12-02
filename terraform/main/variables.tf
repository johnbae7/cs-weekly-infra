variable "region" {
  description = "AWS 리전"
  type        = string
  default     = "ap-northeast-2"
}

variable "project" {
  description = "자원 이름 앞에 붙이는 프로젝트 이름. Project 태그 값으로도 씀"
  type        = string
  default     = "cs-weekly"
}

# ── 네트워크 ──

variable "vpc_cidr" {
  description = "VPC 주소 범위"
  type        = string
  default     = "10.0.0.0/16"
}

variable "node_az" {
  description = "노드를 모두 두는 AZ. EBS 볼륨이 AZ 하나에 묶이므로 노드를 한 AZ에 모음"
  type        = string
  default     = "ap-northeast-2a"
}

variable "secondary_az" {
  description = "두 번째 AZ. RDS DB 서브넷 그룹 조건(서로 다른 AZ 2개 이상)용"
  type        = string
  default     = "ap-northeast-2c"
}

# ── 노드 ──

variable "control_plane_instance_type" {
  description = "컨트롤 플레인 인스턴스 타입 (ARM, Graviton)"
  type        = string
  default     = "t4g.medium"
}

variable "worker_instance_type" {
  description = "워커 인스턴스 타입 (ARM, Graviton)"
  type        = string
  default     = "t4g.large"
}

variable "worker_count" {
  description = "워커 노드 수"
  type        = number
  default     = 2
}

variable "root_volume_size" {
  description = "노드 루트 볼륨 크기(GiB). OS와 컨테이너 이미지가 들어감"
  type        = number
  default     = 30
}
