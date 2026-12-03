# VPC 10.0.0.0/16
# ├─ 퍼블릭 서브넷 (0.0.0.0/0 → IGW): 노드가 있는 곳. NAT 가 없으므로 노드는 공인 IP로 직접 나감
# └─ DB 서브넷 (인터넷 경로 없음): RDS 용. RDS 는 서로 다른 AZ 서브넷 2개 이상이 필요

locals {
  public_subnets = {
    a = { cidr = "10.0.1.0/24", az = var.node_az }
    c = { cidr = "10.0.2.0/24", az = var.secondary_az }
  }

  db_subnets = {
    a = { cidr = "10.0.11.0/24", az = var.node_az }
    c = { cidr = "10.0.12.0/24", az = var.secondary_az }
  }
}

resource "aws_vpc" "main" {
  cidr_block = var.vpc_cidr

  # VPC 안 DNS 확인과 인스턴스 DNS 이름. SSM 등 AWS 서비스 연결에 필요
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = { Name = "${var.project}-vpc" }
}

# 기본 보안 그룹의 규칙을 모두 비워 둠 (실수로 기본 보안 그룹을 붙여도 통신이 열리지 않게)
resource "aws_default_security_group" "default" {
  vpc_id = aws_vpc.main.id

  tags = { Name = "${var.project}-default-unused" }
}

# ── 인터넷 연결 ──

resource "aws_internet_gateway" "main" {
  vpc_id = aws_vpc.main.id

  tags = { Name = "${var.project}-igw" }
}

# ── 퍼블릭 서브넷 ──

resource "aws_subnet" "public" {
  for_each = local.public_subnets

  vpc_id            = aws_vpc.main.id
  cidr_block        = each.value.cidr
  availability_zone = each.value.az

  # 이 서브넷에 만든 인스턴스에 공인 IP 자동 할당 (NAT 없이 인터넷으로 나가기 위해)
  map_public_ip_on_launch = true

  tags = { Name = "${var.project}-public-${each.key}" }
}

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.main.id

  # VPC 밖(인터넷)으로 가는 트래픽은 IGW 로. VPC 안(10.0.0.0/16)은 local 경로가 자동으로 있음
  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.main.id
  }

  tags = { Name = "${var.project}-public-rt" }
}

resource "aws_route_table_association" "public" {
  for_each = aws_subnet.public

  subnet_id      = each.value.id
  route_table_id = aws_route_table.public.id
}

# ── DB 서브넷 (프라이빗) ──

resource "aws_subnet" "db" {
  for_each = local.db_subnets

  vpc_id            = aws_vpc.main.id
  cidr_block        = each.value.cidr
  availability_zone = each.value.az

  tags = { Name = "${var.project}-db-${each.key}" }
}

# 경로를 하나도 적지 않은 라우팅 테이블 = VPC 안(local)만 통신 가능
resource "aws_route_table" "db" {
  vpc_id = aws_vpc.main.id

  tags = { Name = "${var.project}-db-rt" }
}

resource "aws_route_table_association" "db" {
  for_each = aws_subnet.db

  subnet_id      = each.value.id
  route_table_id = aws_route_table.db.id
}
