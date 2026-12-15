# Argo CD (GitOps 배포)

인프라 저장소 main 의 `k8s/cs-weekly`(앱 Helm 차트)를 클러스터 안의 Argo CD 가 읽어 와 `cs-weekly` 네임스페이스에 적용합니다.
클러스터가 Git 을 **끌어오는(pull)** 방식이라 6443(API 서버)을 외부에 열지 않고, GitHub Actions 에 클러스터 자격 증명을 주지 않습니다.

```
앱 저장소 main 머지 → Actions: arm64 이미지 → GHCR (sha-<커밋>)
  → 인프라 저장소에 image.tag 변경 PR → 사람이 머지 (배포 승인 지점)
  → Argo CD 가 main 변경 감지(최대 약 3분) → PreSync 훅(ConfigMap, db-migrate Job) → 롤링 업데이트
롤백: 그 머지 커밋을 git revert 하는 PR → 머지 → Argo CD 가 이전 태그로 되돌림
```

## 1. 설치 (2026-12-15)

```bash
helm repo add argo https://argoproj.github.io/argo-helm
helm upgrade --install argocd argo/argo-cd --version 10.20.12 \
  -n argocd --create-namespace -f k8s/argocd/values.yaml --wait
kubectl apply -f k8s/argocd/applications/cs-weekly.yaml
kubectl -n argocd get application cs-weekly    # Synced / Healthy
```

- 관리 화면은 외부에 열지 않습니다(Ingress 없음). Dex(SSO)·Notifications 는 끔.
- 인프라 저장소가 공개라 저장소 자격 증명을 등록하지 않습니다.
- 저장소 확인 주기 120초(+최대 60초). 웹훅은 클러스터로 들어오는 경로가 필요해 쓰지 않습니다.

**처음 넘겨받을 때 한 일** (helm 으로 설치돼 있던 리소스를 Argo CD 가 관리하게):
1. Application 을 자동 Sync 없이 등록 → `argocd app diff` 로 차이가 `argocd.argoproj.io/tracking-id` 어노테이션뿐인지 확인(Pod 템플릿 차이 없음 = 재시작 없음)
2. 수동 Sync → `Synced` 확인(Pod 재시작 없음)
3. Helm 설치 기록만 삭제: `kubectl -n cs-weekly delete secret -l owner=helm,name=cs-weekly` (리소스는 그대로. `helm uninstall` 은 리소스까지 지우므로 쓰지 않음)
4. 자동 Sync 켬

**앞으로 cs-weekly 에 `helm upgrade`·`helm rollback` 을 쓰지 않습니다.** Argo CD 와 같은 리소스를 서로 고치게 됩니다.
(Traefik·cert-manager 는 아직 helm 으로 관리합니다.)

## 2. 동기화 정책

| 설정 | 값 | 이유 |
|---|---|---|
| 자동 Sync | 켬 | main 이 바뀌면 자동 반영. **그래서 main 은 브랜치 보호(Ruleset "main 보호")로 PR 로만 바뀜** |
| selfHeal | 켬 | `kubectl edit` 같은 직접 변경을 Git 상태로 되돌림 |
| prune | 끔 | Git 에서 파일을 실수로 지워도 운영 리소스가 바로 사라지지 않게. 지울 때는 확인 후 수동 |

브랜치 보호(2026-12-15): main 삭제 금지, force push 금지, PR 필수(필요 승인 0명), 우회 허용 없음.

## 3. 상태 보기 (CLI, core 모드)

argocd CLI 의 core 모드는 Argo CD 서버에 로그인하지 않고 kubeconfig 권한으로 직접 읽습니다.
core 모드는 kubeconfig 의 **기본 네임스페이스**를 Argo CD 설치 위치로 보므로, 원본을 바꾸지 않게 사본을 씁니다.

```bash
cp ~/.kube/cs-weekly.conf /tmp/argocd-core.conf && chmod 600 /tmp/argocd-core.conf
KUBECONFIG=/tmp/argocd-core.conf kubectl config set-context --current --namespace=argocd
export KUBECONFIG=/tmp/argocd-core.conf
argocd app get cs-weekly --core
argocd app diff cs-weekly --core
argocd app history cs-weekly --core
rm /tmp/argocd-core.conf   # 관리자 자격 증명이 들어 있으므로 끝나면 삭제
```

## 4. 관리 화면 (필요할 때만)

```bash
kubectl -n argocd port-forward svc/argocd-server 8080:443   # https://localhost:8080 (자체 서명 경고)
kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d
```

처음 로그인 뒤 비밀번호를 바꾸고 `argocd-initial-admin-secret` 은 지웁니다.

## 5. Ingress 상태와 Health

Argo CD 는 Ingress 의 `status.loadBalancer.ingress` 에 주소가 있어야 Healthy 로 봅니다.
Traefik Service 가 ClusterIP 라 기본값으로는 비어 있어 앱이 계속 Progressing 이었습니다.
`k8s/traefik/values.yaml` 에 `ingressEndpoint.ip`(EIP)를 넣어 해결했습니다. **EIP 가 바뀌면 이 값도 바꿉니다.**

## 6. 배포 중 무중단 측정

`scripts/measure-rollout.sh`: 0.5초마다 화면(200)·API(401)를 요청하며 교체 중 실패 횟수를 셉니다.

```bash
KUBECONFIG=~/.kube/cs-weekly.conf bash scripts/measure-rollout.sh sha-<새 커밋>        # 태그 변경 PR 머지 직후
KUBECONFIG=~/.kube/cs-weekly.conf bash scripts/measure-rollout.sh sha-<현재 태그> 240  # 설정만 바뀐 배포
```

**측정 결과 (2026-12-15, 롤백 검증)**

| PR | 내용 | 머지 → 감지 → 완료 | 내려간 Pod | 결과 |
|---|---|---|---|---|
| #11 | 태그 `sha-4ddad0b`로 배포 | 09:48:18 → 09:49:45 → 09:50:16 | frontend preStop 없음 | 10초 간격 측정에서 https 502 1회 |
| #12 | frontend preStop 추가 | 09:54:02 → 09:57:10 → 09:57:41 | frontend preStop 없음(옛 Pod) | 0.5초 간격 384회 중 화면 응답 없음 1회, API 0회 |
| #13 | **롤백** (`git revert -m 1`, `sha-517b2a3`) | 10:00:21 → 10:01:16 → 10:01:47 | preStop 있음 | 140회 중 **0회** |
| #14 | Pod 분산 규칙 수정 | 10:05:04 → 10:05:49 → 10:06:19 | preStop 있음 | 388회 중 **0회**, backend·frontend 모두 워커 2대에 1개씩 |

- 머지부터 반영까지 1~3분(저장소 확인 주기 120초 + 최대 60초 지연)
- 롤링 업데이트 중 실패 원인: frontend에 preStop이 없어 Endpoint·Traefik 라우팅에서 빠지기 전에 nginx가 종료됨 → `lifecycle.preStop.sleep` 5초(PR #12)
- Pod 몰림 원인: 분산 규칙이 롤링 업데이트 중 옛 ReplicaSet Pod까지 셈 + 권고(ScheduleAnyway) → `matchLabelKeys: [pod-template-hash]`, `DoNotSchedule`, `nodeTaintsPolicy: Honor`(PR #14)
