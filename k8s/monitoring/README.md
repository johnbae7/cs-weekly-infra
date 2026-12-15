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

## 4. Discord 알림 (예정)

웹훅 URL 은 Parameter Store `/cs-weekly/prod/DISCORD_WEBHOOK_URL`(SecureString)에 두고 Secret 으로 만들어 Alertmanager 에 연결합니다.
