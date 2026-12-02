# 노드(EC2)가 맡는 IAM 역할. 장기 액세스 키 대신 인스턴스 프로파일로 임시 자격 증명을 받음
#
# 주의: kubeadm 에는 EKS Pod Identity 가 없어서, 이 역할의 권한은 노드 위 모든 Pod 가
# IMDS 를 통해 쓸 수 있습니다. 권한은 기능을 설치할 때 필요한 만큼만 추가합니다.
#   지금: SSM Session Manager 접속
#   나중: EBS CSI 드라이버, Parameter Store 읽기(External Secrets), S3 버킷 접근

data "aws_iam_policy_document" "node_assume_role" {
  statement {
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "node" {
  name               = "${var.project}-node"
  description        = "Role for Kubernetes nodes (kubeadm on EC2)"
  assume_role_policy = data.aws_iam_policy_document.node_assume_role.json
}

# SSM Agent 가 Systems Manager 에 등록되고 Session Manager 접속을 받는 데 필요한 관리형 정책
resource "aws_iam_role_policy_attachment" "node_ssm" {
  role       = aws_iam_role.node.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

# EC2 에 역할을 붙이기 위한 그릇
resource "aws_iam_instance_profile" "node" {
  name = "${var.project}-node"
  role = aws_iam_role.node.name
}
