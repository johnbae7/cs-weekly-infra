# local-path-provisioner (노드 디스크에 PersistentVolume)

Prometheus·Alertmanager 데이터를 저장할 StorageClass `local-path` 입니다. 클러스터에는 원래 StorageClass 가 없었습니다(2026-12-15).

```bash
kubectl apply -f k8s/local-path/local-path-storage.yaml   # rancher/local-path-provisioner v0.0.39 공식 매니페스트
kubectl get storageclass                                  # local-path
```

## 왜 이 방식인가

| 방법 | 노드 중지·시작 뒤 데이터 | 비고 |
|---|---|---|
| emptyDir(저장소 없음) | 사라짐 | 매일 밤 인스턴스를 중지하므로 그래프가 매일 비게 됨 |
| **local-path (선택)** | **유지** | PVC 마다 노드 루트 EBS 의 `/opt/local-path-provisioner/` 아래 폴더를 씀. 루트 EBS 는 중지해도 남음 |
| EBS CSI 드라이버 | 유지, 노드가 바뀌어도 옮길 수 있음 | 노드 IAM 역할에 EBS 권한 추가 필요(지금은 SSM 권한만). kubeadm 에는 Pod 단위 IAM(IRSA·Pod Identity)이 없어 노드의 모든 Pod 가 그 권한을 쓸 수 있게 됨 |

**감수한 점**
- PV 가 처음 만들어진 노드에 묶입니다(`volumeBindingMode: WaitForFirstConsumer`). 그 노드가 멈추면 Prometheus 도 멈추고, 노드를 새로 만들면 데이터를 잃습니다.
- 용량 제한을 강제하지 않습니다(PVC 의 요청 크기는 표시용). Prometheus 쪽에서 `retentionSize` 로 제한합니다.
- `reclaimPolicy: Delete`: PVC 를 지우면 데이터 폴더도 지워집니다.
- 매니페스트의 helper Pod 이미지(`busybox`)는 태그가 고정돼 있지 않습니다(공식 매니페스트 그대로).
