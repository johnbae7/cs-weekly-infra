# 노드: 컨트롤 플레인 1 + 워커 var.worker_count 대. 모두 같은 AZ(var.node_az)의 퍼블릭 서브넷
# 쿠버네티스 설치(containerd, kubeadm)는 처음 한 번은 SSM 으로 접속해 직접 실행합니다.

# Canonical 공식 Ubuntu 24.04 LTS (arm64) 중 최신 AMI
data "aws_ami" "ubuntu" {
  most_recent = true
  owners      = ["099720109477"] # Canonical

  filter {
    name   = "name"
    values = ["ubuntu/images/hvm-ssd-gp3/ubuntu-noble-24.04-arm64-server-*"]
  }

  filter {
    name   = "architecture"
    values = ["arm64"]
  }
}

locals {
  nodes = merge(
    {
      "control-plane" = {
        role          = "control-plane"
        instance_type = var.control_plane_instance_type
      }
    },
    {
      for i in range(1, var.worker_count + 1) : "worker-${i}" => {
        role          = "worker"
        instance_type = var.worker_instance_type
      }
    }
  )
}

resource "aws_instance" "node" {
  for_each = local.nodes

  ami                    = data.aws_ami.ubuntu.id
  instance_type          = each.value.instance_type
  subnet_id              = aws_subnet.public["a"].id
  vpc_security_group_ids = [aws_security_group.nodes.id]
  iam_instance_profile   = aws_iam_instance_profile.node.name
  # 키 페어 없음: 접속은 SSM Session Manager

  # 버스터블(t4g) CPU 크레딧: 크레딧이 떨어져도 성능 제한 없이 추가 요금으로 처리
  credit_specification {
    cpu_credits = "unlimited"
  }

  # IMDSv2 강제. hop limit 2 = 컨테이너 안에서도 IMDS 에 닿을 수 있게 (EBS CSI 등)
  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 2
  }

  root_block_device {
    volume_type           = "gp3"
    volume_size           = var.root_volume_size
    encrypted             = true
    delete_on_termination = true

    tags = { Name = "${var.project}-${each.key}-root" }
  }

  tags = {
    Name = "${var.project}-${each.key}"
    Role = each.value.role
  }

  lifecycle {
    # 새 AMI 가 나와도 노드를 교체하지 않음 (교체되면 클러스터를 다시 구성해야 함)
    ignore_changes = [ami]
  }
}

# Ingress 진입점 고정 IP. 인스턴스를 중지했다 켜도 바뀌지 않음
resource "aws_eip" "ingress" {
  domain   = "vpc"
  instance = aws_instance.node["worker-1"].id

  tags = { Name = "${var.project}-ingress" }

  depends_on = [aws_internet_gateway.main]
}
