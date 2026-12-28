# cs-weekly-infra

쇼핑몰 고객 CS 주간 리포트 서비스([cs-weekly](https://github.com/johnbae7/cs-weekly))를 AWS 위의 Kubernetes에 배포·운영하기 위한 인프라 저장소입니다.

> **운영 종료 (2026-12-28)**: 최종 발표 뒤 AWS 자원과 도메인 레코드를 삭제했습니다. 이 저장소는 코드와 운영 기록 보관용이며, 아래 구성은 종료 시점 기준입니다. 삭제 순서와 기록은 [`docs/operations.md`](docs/operations.md) 9절에 있습니다.

## 담는 것

| 구분 | 내용 |
|---|---|
| Terraform | VPC, EC2(Kubernetes 노드), IAM, S3 등 AWS 자원 |
| Kubernetes | 배포 설정(Helm), Ingress, Secret 연동 |
| GitOps | Argo CD 애플리케이션 정의 |
| 모니터링 | Prometheus·Grafana 대시보드, Alertmanager 알림 규칙(Discord) |
| 문서 | 아키텍처, 배포·롤백·장애 대응 절차, 운영 기록 |

앱 코드·Dockerfile·이미지 빌드 워크플로는 앱 저장소에 있습니다. 앱과 인프라가 맞춘 값(포트, 헬스체크 경로, 환경 변수, 지표)은 앱 저장소의 [`docs/contract.md`](https://github.com/johnbae7/cs-weekly/blob/main/docs/contract.md)를 따릅니다.

## 구성 (운영 종료 시점)

AWS 서울 리전에 kubeadm 클러스터(컨트롤 플레인 1 + 워커 2)를 구축해(2026-12-03) 2026-12-28까지 운영했습니다.

| 항목 | 값 |
|---|---|
| 노드 | Ubuntu 24.04 arm64, 컨트롤 플레인 t4g.medium 1대, 워커 t4g.large 2대 (모두 ap-northeast-2a) |
| Kubernetes | v1.37 (kubeadm), containerd 2.x, Calico(VXLAN, Pod 대역 `192.168.0.0/16`) |
| 네트워크 | VPC `10.0.0.0/16`, 퍼블릭 서브넷(NAT 없음), RDS용 DB 서브넷 2개, Ingress용 고정 IP(EIP). 외부에 열린 포트는 80·443 둘(80은 인증서 확인과 https 이동용) |
| 노드 접속 | SSM Session Manager (22·6443 포트 열지 않음, 키 페어 없음) |
| DB | **온프레미스** PostgreSQL 18(DB 장비: 인프라 담당 맥북). 클러스터와는 Tailscale로 연결, 백업은 S3. RDS는 만들지 않음(DB 서브넷은 전환 대비용) |
| 배포 | GitHub Actions 이미지 빌드 → 태그 변경 PR → Argo CD 자동 Sync, 롤백은 `git revert` |
| HTTPS | cert-manager + Let's Encrypt, Traefik에서 TLS 종료 |
| 모니터링 | Prometheus·Grafana(외부 비공개), Alertmanager → Discord |

## 폴더

| 폴더 | 내용 |
|---|---|
| `terraform/bootstrap/` | Terraform 상태 저장용 S3 버킷. 처음 한 번만 실행 |
| `terraform/main/` | VPC, 서브넷, 보안 그룹, IAM 역할, EC2, EIP |
| `scripts/node-prep.sh` | 노드 준비 스크립트(커널 설정 → containerd → kubeadm·kubelet·kubectl) |
| `k8s/traefik/values.yaml` | Ingress Controller(Traefik) Helm values. worker-1(EIP)에 hostPort 80·443 |
| `k8s/cs-weekly/` | 앱 Helm 차트(backend, frontend, Ingress, 마이그레이션, 개인정보 정리, 알림 규칙, 대시보드) |
| `k8s/argocd/` | Argo CD 설치 값과 Application, 배포·롤백 측정 결과 |
| `k8s/monitoring/` | kube-prometheus-stack 설치 값, 알림 전송 설정 |
| `k8s/cert-manager/` | 인증서 발급(ClusterIssuer) |
| `k8s/local-path/` | Prometheus 등의 볼륨용 StorageClass |
| `loadtest/` | k6 부하 시험 스크립트 |
| `docs/incidents/` | 장애 재현, 부하 시험 기록 |
| `docs/adr/` | 아키텍처 결정 기록(온프레미스 DB, Tailscale 등) |
| `docs/operations.md` | 운영 문서: 켜기·끄기·접속, CSR 승인 기준, 실제 IP 확인 기록, 배포 방식, HTTPS 전환, 정리 순서와 삭제 기록 |
| `k8s/calico/README.md` | Calico 설치와 기본값에서 바꾼 설정 3가지(VXLAN, 노드 주소 감지, 패킷 표식) |
| `onprem-db/` | 온프레미스 DB(PostgreSQL 18, Docker): 구성·백업·복원·삭제 |
| `tailscale/policy.hujson` | Tailscale 접근 정책(클러스터 노드 → DB 5432만) |

## 사용법

> 상태 저장용 버킷도 삭제했으므로, 다시 만들려면 `terraform/bootstrap`의 `backend.tf`를 잠시 빼고 버킷부터 만든 뒤 상태를 옮기고, `terraform/main`을 적용합니다. 버킷 이름에는 AWS 계정 ID가 들어 있습니다.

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
