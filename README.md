# cs-weekly-infra

쇼핑몰 고객 CS 주간 리포트 서비스([cs-weekly](https://github.com/johnbae7/cs-weekly))를 AWS 위의 Kubernetes에 배포·운영하기 위한 인프라 저장소입니다.

## 담는 것

| 구분 | 내용 |
|---|---|
| Terraform | VPC, EC2(Kubernetes 노드), IAM, S3, RDS 등 AWS 자원 |
| Kubernetes | 배포 설정(Helm), Ingress, Secret 연동 |
| GitOps | Argo CD 애플리케이션 정의 |
| 모니터링 | Prometheus·Grafana 대시보드, Alertmanager 알림 규칙(Discord) |
| 문서 | 아키텍처, 배포·롤백·장애 대응 절차, 운영 기록 |

앱 코드·Dockerfile·이미지 빌드 워크플로는 앱 저장소에 있습니다. 앱과 인프라가 맞춘 값(포트, 헬스체크 경로, 환경 변수, 지표)은 앱 저장소의 [`docs/contract.md`](https://github.com/johnbae7/cs-weekly/blob/main/docs/contract.md)를 따릅니다.

## 현재 상태

AWS 서울 리전에 kubeadm 클러스터(컨트롤 플레인 1 + 워커 2)를 구축했습니다(2026-12-03). 배포 설정·모니터링은 이어서 추가합니다.

| 항목 | 값 |
|---|---|
| 노드 | Ubuntu 24.04 arm64, 컨트롤 플레인 t4g.medium 1대, 워커 t4g.large 2대 (모두 ap-northeast-2a) |
| Kubernetes | v1.37 (kubeadm), containerd 2.x, Calico(VXLAN, Pod 대역 `192.168.0.0/16`) |
| 네트워크 | VPC `10.0.0.0/16`, 퍼블릭 서브넷(NAT 없음), RDS용 DB 서브넷 2개, Ingress용 고정 IP(EIP). 외부에 열린 포트는 80 하나(443은 HTTPS 전환 때) |
| 노드 접속 | SSM Session Manager (22·6443 포트 열지 않음, 키 페어 없음) |
| DB | **온프레미스** PostgreSQL 18(DB 장비: 인프라 담당 맥북, 발표까지 운영하고 발표 뒤 삭제). 클러스터와는 Tailscale로 연결, 백업은 S3 |

## 폴더

| 폴더 | 내용 |
|---|---|
| `terraform/bootstrap/` | Terraform 상태 저장용 S3 버킷. 처음 한 번만 실행 |
| `terraform/main/` | VPC, 서브넷, 보안 그룹, IAM 역할, EC2, EIP |
| `scripts/node-prep.sh` | 노드 준비 스크립트(커널 설정 → containerd → kubeadm·kubelet·kubectl) |
| `k8s/traefik/values.yaml` | Ingress Controller(Traefik) Helm values. worker-1(EIP)에 hostPort 80·443 |
| `docs/adr/` | 아키텍처 결정 기록(온프레미스 DB, Tailscale 등) |
| `docs/operations.md` | 운영 문서(인계용): 켜기·끄기·접속, CSR 승인 기준, 실제 IP 확인 기록, 배포 방식, HTTPS 계획, 정리 순서 |
| `k8s/calico/README.md` | Calico 설치와 기본값에서 바꾼 설정 3가지(VXLAN, 노드 주소 감지, 패킷 표식) |
| `onprem-db/` | 온프레미스 DB(PostgreSQL 18, Docker): 구성·백업·복원·이전·삭제 |
| `tailscale/policy.hujson` | Tailscale 접근 정책(클러스터 노드 → DB 5432만) |

## 사용법

```bash
# 인프라 생성 (AWS 자격 증명: aws login)
cd terraform/main
terraform init
terraform plan -out=tfplan
terraform apply tfplan

# 노드 접속
aws ssm start-session --target <인스턴스 ID>   # ID는 terraform output node_instance_ids

# 각 노드에서 준비 → 컨트롤 플레인 kubeadm init → Calico → 워커 kubeadm join
sudo bash node-prep.sh
```

## 규칙

- 비밀값(API 키, DB 비밀번호, kubeconfig, `.tfstate`, `.tfvars`)은 커밋하지 않습니다.
- Terraform 상태는 S3 backend에만 저장합니다.
- `main`에는 PR로만 반영합니다.

## 담당

인프라: 박준우 ([@Junu-Park](https://github.com/Junu-Park))
