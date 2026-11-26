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

초기 설계 단계입니다. 구성이 확정되는 대로 이 문서를 갱신합니다.

## 규칙

- 비밀값(API 키, DB 비밀번호, kubeconfig, `.tfstate`, `.tfvars`)은 커밋하지 않습니다.
- Terraform 상태는 S3 backend에만 저장합니다.
- `main`에는 PR로만 반영합니다.

## 담당

인프라: 박준우 ([@Junu-Park](https://github.com/Junu-Park))
