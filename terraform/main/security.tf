# 모든 노드(컨트롤 플레인, 워커)가 함께 쓰는 보안 그룹
#
# 인바운드
#   - 같은 보안 그룹끼리 전체 허용 (노드 간 통신)
#     단순화한 설정입니다. kubeadm 필요 포트(6443, 2379-2380, 10250, 10257, 10259 등)와
#     CNI 포트가 정해지면 포트 단위로 좁힐 예정 (4주차 보안 개선)
#   - 80: 인터넷 → Ingress (외부에 열린 포트는 이것 하나)
#   - 443: HTTPS 전환 전까지 닫아 둠 (아래 주석 참고)
#   - 22(SSH), 6443(API 서버)은 열지 않음: 노드 접속은 SSM Session Manager,
#     kubectl 은 SSM 포트 포워딩으로 접근
# 아웃바운드
#   - 전체 허용 (SSM, 이미지 레지스트리, 외부 LLM API 등)

resource "aws_security_group" "nodes" {
  name        = "${var.project}-nodes"
  description = "Kubernetes nodes (control plane and workers)"
  vpc_id      = aws_vpc.main.id

  tags = { Name = "${var.project}-nodes" }
}

resource "aws_vpc_security_group_ingress_rule" "nodes_self" {
  security_group_id            = aws_security_group.nodes.id
  description                  = "All traffic between cluster nodes"
  referenced_security_group_id = aws_security_group.nodes.id
  ip_protocol                  = "-1" # 모든 프로토콜·포트
}

resource "aws_vpc_security_group_ingress_rule" "http" {
  security_group_id = aws_security_group.nodes.id
  description       = "HTTP to Ingress"
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "tcp"
  from_port         = 80
  to_port           = 80
}

# 443(HTTPS)은 HTTPS 전환(도메인·인증서 준비) 때 아래 규칙을 다시 추가합니다.
# 그 전에는 쓰지 않는 포트라 닫아 둡니다(열려 있으면 Traefik 이 자체 서명 기본 인증서로 응답함).
#
# resource "aws_vpc_security_group_ingress_rule" "https" {
#   security_group_id = aws_security_group.nodes.id
#   description       = "HTTPS to Ingress"
#   cidr_ipv4         = "0.0.0.0/0"
#   ip_protocol       = "tcp"
#   from_port         = 443
#   to_port           = 443
# }

resource "aws_vpc_security_group_egress_rule" "all" {
  security_group_id = aws_security_group.nodes.id
  description       = "All outbound"
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "-1"
}
