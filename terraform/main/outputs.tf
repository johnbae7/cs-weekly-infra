output "node_instance_ids" {
  description = "노드 인스턴스 ID. SSM 접속: aws ssm start-session --target <ID>"
  value       = { for k, v in aws_instance.node : k => v.id }
}

output "node_private_ips" {
  description = "노드 사설 IP. kubeadm init/join 에서 사용 (중지했다 켜도 유지)"
  value       = { for k, v in aws_instance.node : k => v.private_ip }
}

output "ingress_public_ip" {
  description = "Ingress 진입점 고정 IP (EIP, worker-1)"
  value       = aws_eip.ingress.public_ip
}

output "ami_id" {
  description = "노드에 쓴 Ubuntu 24.04 arm64 AMI"
  value       = data.aws_ami.ubuntu.id
}

output "db_subnet_ids" {
  description = "RDS DB 서브넷 그룹에 넣을 서브넷 ID"
  value       = [for s in aws_subnet.db : s.id]
}

output "db_backup_bucket" {
  description = "온프레미스 DB 백업 버킷 이름 (onprem-db/backup.sh 의 업로드 대상)"
  value       = aws_s3_bucket.db_backup.bucket
}
