# 장애 재현: backend Pod 강제 종료 (2026-12-15)

필수 구현 ③(장애 재현·Kubernetes 자동 복구) 보강 기록입니다. [DB 중단 재현](2026-12-15-db-outage-drill.md)은 readiness 로 Pod 가 요청 대상에서 빠졌다가 돌아오는 복구였고, 이 시험은 **사라진 Pod 를 Kubernetes 가 다시 만드는 복구**를 확인합니다.

## 요약

| 항목 | 결과 |
|---|---|
| 장애 | backend Pod 2개 중 1개 삭제 (`kubectl delete pod`, 15:26:58경) |
| 복구 | 삭제와 같은 초에 ReplicaSet 이 새 Pod 생성 → 같은 노드(worker-2) 배치 → 약 12초 뒤 Ready |
| 서비스 영향 | 측정 2분 동안 요청 199쌍(화면·API) 중 **실패 0회** |
| Argo CD | 동기화 상태 Synced 유지, 건강 상태만 15:26:59 Progressing → 15:27:10 Healthy |
| 알림 | 없음 (정상: `CsWeeklyBackendUnavailable` 은 준비 Pod 0개가 2분 지속될 때만 울림. 이번에는 최소 1개 유지) |
| 조치 | 없음 (사람 개입 없이 자동 복구) |

## 구성 (관련 부분)

```
Deployment backend (replicas 2, maxUnavailable 0)
  └─ ReplicaSet backend-6b4bd6b5dd ── Pod ×2 (topologySpreadConstraints: 워커 노드마다 1개, DoNotSchedule)
       startupProbe /health (2초 간격, 최대 30회 = 60초)
       readinessProbe /health/ready (10초 간격, 3회 실패 시 NotReady)
       preStop sleep 5초, terminationGracePeriodSeconds 30
```

## 타임라인 (KST)

측정: `KUBECONFIG=~/.kube/cs-weekly.conf bash scripts/measure-rollout.sh sha-b03cb92 120` (0.5초마다 화면 `/` 기대 200, API `/api/reports` 기대 401, 10초마다 Argo CD 상태)

| 시각 | 일 | 근거 |
|---|---|---|
| 15:26:49 | 측정 시작. Synced/Healthy, backend 2개(worker-1 `lmf5j`, worker-2 `82mmn`) | 측정 출력, `kubectl get pods -o wide` |
| **15:26:58경** | **`backend-6b4bd6b5dd-82mmn`(worker-2) 삭제** | 새 Pod 나이(15:29:03에 2m5s)로 역산 |
| 같은 초 | `Killing` 옛 Pod + `SuccessfulCreate` 새 Pod `4tpgx` + `Scheduled` → worker-2 | 이벤트 |
| +1초 | `Pulled`(이미지가 노드에 있어 다시 받지 않음) → `Created` → `Started` | 이벤트 |
| +4초 | `Unhealthy` startupProbe 실패 `connection refused` | 이벤트 (아래 설명) |
| 15:26:59 | Argo CD 건강 상태 Progressing (backend 사용 가능 Pod 1개) | 측정 출력 |
| 15:27:10 | Argo CD Healthy | 측정 출력 |
| 약 +12초 | 새 Pod `1/1` Ready (생성 14초 뒤 조회에서 Ready 확인) | `kubectl get pods` |
| 15:29:03 | 측정 종료. 199쌍 실패 0회, backend·frontend 모두 워커마다 1개 | 측정 출력 |

이벤트 시각은 초 단위 상대값이고, Ready 시각은 조회 시점 기준이라 대략적인 값입니다.

## 확인한 것

- **ReplicaSet 은 옛 Pod 종료를 기다리지 않습니다.** 삭제 요청으로 `deletionTimestamp` 가 찍히는 순간 그 Pod 를 개수에서 빼고 새 Pod 를 만듭니다. 그래서 옛 Pod 의 종료(preStop 5초 + 앱 종료)와 새 Pod 기동이 겹쳐 진행됩니다.
- **startupProbe 실패 1회는 정상입니다.** uvicorn 이 8000 포트를 열기 전의 요청입니다. startupProbe 가 통과하기 전에는 liveness·readiness 가 동작하지 않아 재시작되지 않습니다.
- **분산 규칙이 유지됩니다.** 새 Pod 는 backend 가 0개가 된 worker-2 로 배치되었습니다(`DoNotSchedule`).
- **Pod 삭제는 Git 과의 차이가 아닙니다.** Git 에는 Deployment(replicas 2)만 있으므로 Argo CD 는 Synced 를 유지하고, 복구는 ReplicaSet 컨트롤러가 합니다. Argo CD selfHeal 은 클러스터 설정이 Git 과 달라졌을 때 되돌리는 별개의 기능입니다.

## 한계

- `kubectl delete pod` 는 **정상 종료**(preStop → SIGTERM → 최대 30초 대기)입니다. 프로세스가 갑자기 죽는 경우(OOMKilled, 노드 장애)는 시험하지 않았습니다.
- **PodDisruptionBudget(`minAvailable: 1`)은 이 시험과 관계없습니다.** PDB 는 drain 같은 축출(eviction) API 요청에만 적용되고 직접 삭제는 막지 않습니다. 서비스가 유지된 것은 Pod 2개 구성과 readiness 덕분입니다.
- 남은 Pod 가 1개인 동안(약 12초)은 그 Pod 나 노드에 문제가 생기면 API 가 멈춥니다.

## 재현 방법

```bash
# 창 1: 측정 (태그는 현재 운영 태그, 최소 측정 120초)
KUBECONFIG=~/.kube/cs-weekly.conf bash scripts/measure-rollout.sh <현재 태그> 120

# 창 2: 측정이 시작되면
export KUBECONFIG=~/.kube/cs-weekly.conf
kubectl -n cs-weekly get pods -o wide
kubectl -n cs-weekly delete pod <backend Pod 이름>
kubectl -n cs-weekly get pods -o wide
kubectl -n cs-weekly get events --sort-by=.lastTimestamp | tail -15
```
