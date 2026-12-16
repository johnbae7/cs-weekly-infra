# 모니터링 (kube-prometheus-stack)

Prometheus(지표 수집·저장) + Alertmanager(알림 묶기·전달) + Grafana(대시보드) + node-exporter + kube-state-metrics.
본체는 Helm 으로 설치하고, 우리 앱 전용 ServiceMonitor·알림 규칙·대시보드는 cs-weekly 차트(Argo CD)에서 관리합니다.

## 1. 설치 (2026-12-15)

선행: StorageClass `local-path` (`k8s/local-path/README.md`)

```bash
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts
helm upgrade --install monitoring prometheus-community/kube-prometheus-stack --version 96.2.1 \
  -n monitoring --create-namespace -f k8s/monitoring/values.yaml --wait --timeout 10m
kubectl -n monitoring get pods,pvc
```

## 2. 기본값과 다르게 둔 것

| 설정 | 값 | 이유 |
|---|---|---|
| scheduler·controller-manager·etcd·kube-proxy 스크레이프와 관련 기본 규칙 | 끔 | kubeadm 은 이 지표 포트를 127.0.0.1 에만 엶 → 스크레이프 실패로 가짜 "Down" 알림 |
| `*SelectorNilUsesHelmValues` | false | cs-weekly 네임스페이스의 ServiceMonitor·PrometheusRule(Argo CD 관리)도 읽게 함 |
| 보존 | 15일, 6GB 상한 | 12/28 발표 뒤 삭제. 노드 루트 디스크 30GiB 를 나눠 씀 |
| 저장소 | `local-path` 8Gi(Prometheus), 1Gi(Alertmanager) | 인스턴스를 중지했다 켜도 데이터 유지 |
| Grafana | 외부 비공개, 관리자 비밀번호 차트가 무작위 생성 | 공개 방식(최종 산출물 URL)은 대시보드 완성 뒤 보안 담당과 결정 |

## 3. 화면 접속 (SSM 터널 열린 상태)

```bash
# Grafana: http://localhost:3000 (admin / 아래 비밀번호)
kubectl -n monitoring port-forward svc/monitoring-grafana 3000:80
kubectl -n monitoring get secret monitoring-grafana -o jsonpath='{.data.admin-password}' | base64 -d; echo

# Prometheus: http://localhost:9090 (Status → Targets 에서 스크레이프 대상 상태)
kubectl -n monitoring port-forward svc/monitoring-kube-prometheus-prometheus 9090:9090
```

## 4. 알림 → Discord

```
PrometheusRule(앱 규칙은 cs-weekly 차트, 기본 규칙은 kube-prometheus-stack)
  → Prometheus 평가 → Alertmanager(묶기·중복 제거·억제) → Discord 채널(warning·critical 만)
```

### 4-1. 연결 (처음 한 번, 그리고 웹훅 URL 을 바꿀 때)

웹훅 URL 은 Parameter Store `/cs-weekly/prod/DISCORD_WEBHOOK_URL`(SecureString)에 두고, 설정·Git 에는 쓰지 않습니다.
Alertmanager 는 Secret 을 파일(`webhook_url_file`)로 읽습니다.

```bash
# 1) Secret 먼저 (없으면 Alertmanager Pod 가 볼륨을 못 붙여 뜨지 않음)
KUBECONFIG=~/.kube/cs-weekly.conf bash scripts/make-monitoring-secrets.sh
# 2) Alertmanager 설정 반영
helm upgrade monitoring prometheus-community/kube-prometheus-stack --version 96.2.1 \
  -n monitoring -f k8s/monitoring/values.yaml --wait --timeout 10m
```

### 4-2. 경로 (values.yaml `alertmanager.config`)

| 알림 | 보내는 곳 |
|---|---|
| severity `critical`·`warning` | Discord (해결되면 한 번 더) |
| Watchdog·InfoInhibitor(항상 울리는 확인용), `info`, 그 밖 | 보내지 않음(`null`) |

- 묶음: `alertname`·`namespace` 별, 처음 30초 모은 뒤 전송, 해결 안 되면 4시간마다 다시
- 같은 대상에 critical 이 울리면 warning·info 는 억제(차트 기본 inhibit_rules 그대로)
- 시각은 UTC 로 표시(Alertmanager 템플릿 기본)

### 4-3. 앱 알림 규칙 (`k8s/cs-weekly/templates/monitoring.yaml`)

| 알림 | 조건 | 심각도 |
|---|---|---|
| CsWeeklyBackendUnavailable | backend 준비된 Pod 0개, 2분 | critical |
| CsWeeklyFrontendUnavailable | frontend 준비된 Pod 0개, 2분 | critical |
| CsWeeklyIngress5xxHigh | 입구(https) 5xx 비율 5% 초과, 5분 (요청이 초당 0.05 이상일 때만) | warning |
| CsWeeklyLLMFailures | 최근 30분 LLM 호출 실패 3회 이상 | warning |
| CsWeeklyBackendSlow | backend p95 응답 2초 초과, 10분 | warning |

backend readiness 가 DB 연결을 확인하므로 DB 장비(맥북)·Tailscale 이 끊기면 CsWeeklyBackendUnavailable 이 울립니다.

### 4-4. 검사

```bash
bash scripts/test-alert-rules.sh   # promtool check + 단위 시험(k8s/cs-weekly/tests/alert-rules-test.yaml). 클러스터 불필요, Docker 필요
# Alertmanager 설정 검사·경로 시험 (렌더링한 alertmanager.yaml 로)
docker run --rm -v "$PWD/am.yaml:/am.yaml:ro" --entrypoint amtool quay.io/prometheus/alertmanager:v0.35.1 check-config /am.yaml
docker run --rm -v "$PWD/am.yaml:/am.yaml:ro" --entrypoint amtool quay.io/prometheus/alertmanager:v0.35.1 \
  config routes test --config.file=/am.yaml severity=critical alertname=CsWeeklyBackendUnavailable   # → discord
```

Discord 까지 실제로 가는지는 시험 알림을 Alertmanager 에 직접 넣어 확인합니다(규칙과 무관하게 경로만 시험).

```bash
cat > /tmp/test-alert.json <<'JSON'
[{"labels":{"alertname":"CsWeeklyTestAlert","severity":"warning","namespace":"cs-weekly"},
  "annotations":{"summary":"알림 경로 시험입니다. 무시하세요."}}]
JSON
kubectl create --raw /api/v1/namespaces/monitoring/services/monitoring-kube-prometheus-alertmanager:9093/proxy/api/v2/alerts -f /tmp/test-alert.json
# 약 30초 뒤 Discord 에 [발생] 메시지. 5분(resolve_timeout) 뒤 [해결] 메시지
```

## 5. 장애 재현 기록

- 2026-12-15 온프레미스 DB 중단: [`docs/incidents/2026-12-15-db-outage-drill.md`](../../docs/incidents/2026-12-15-db-outage-drill.md) — 감지 약 30초, Discord 알림 3분 22초, 조치 후 12초 만에 Pod 재시작 없이 복구
- 2026-12-15 backend Pod 강제 종료: [`docs/incidents/2026-12-15-pod-delete-drill.md`](../../docs/incidents/2026-12-15-pod-delete-drill.md) — ReplicaSet 이 같은 초에 새 Pod 생성, 약 12초 뒤 Ready, 측정 199쌍 실패 0회
- 2026-12-16 부하 시험(k6): [`docs/incidents/2026-12-16-loadtest-pool-exhaustion.md`](../../docs/incidents/2026-12-16-loadtest-pool-exhaustion.md) — 약 15 req/s 실패 0, 약 90 req/s 에서 DB 커넥션 풀 고갈 → liveness 실패로 backend 2개 재시작, 장애 약 3분이라 알림 없음. replicas 1 vs 2 포화 시점 약 13 vs 23회/초(약 1.7배). /health·/metrics async 뒤 재시작 0·지표 유지, 대신 readiness 동시 실패로 약 2분 15초 전체 503. /api 요청 제한(50/초) 뒤 5xx 0·backend 2개 Ready 유지
- 기록 도구: `scripts/record-incident.sh` (10초마다 화면·API 응답, backend 준비 Pod, 알림 상태)
- 알림 시험은 Discord 전송(Alertmanager `alertmanager_notifications_total{integration="discord"}`)을 확인한 뒤 복구합니다. firing 직후 30초(`group_wait`) 안에 해결되면 아무것도 보내지 않습니다
