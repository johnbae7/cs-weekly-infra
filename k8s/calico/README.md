# Calico 설치와 설정

CNI는 Calico **v3.33.1**(Tigera Operator)입니다. 이 클러스터에서 기본값과 다르게 둔 설정 3가지와 그 이유를 적습니다.
클러스터를 다시 만들 때는 아래 순서대로 적용합니다.

## 1. 설치 (2026-12-03)

```bash
CALICO_VERSION=v3.33.1
kubectl create -f https://raw.githubusercontent.com/projectcalico/calico/${CALICO_VERSION}/manifests/operator-crds.yaml
kubectl create -f https://raw.githubusercontent.com/projectcalico/calico/${CALICO_VERSION}/manifests/tigera-operator.yaml

curl -fLO https://raw.githubusercontent.com/projectcalico/calico/${CALICO_VERSION}/manifests/custom-resources.yaml
sed -i 's/encapsulation: VXLANCrossSubnet/encapsulation: VXLAN/' custom-resources.yaml   # 설정 ①
kubectl create -f custom-resources.yaml
```

Pod 대역은 `192.168.0.0/16`(`kubeadm init --pod-network-cidr`와 같아야 함). `kubectl create`를 쓰는 이유: CRD가 커서 `apply`가 남기는 annotation 크기 제한에 걸림.

## 2. 기본값과 다르게 둔 설정

| # | 리소스 | 설정 | 기본값 | 이유 |
|---|---|---|---|---|
| ① | `Installation default` | `calicoNetwork.ipPools[0].encapsulation: VXLAN` | `VXLANCrossSubnet` | 같은 서브넷 노드끼리 캡슐화 없이 Pod IP를 보내면 **AWS source/destination check**가 버림. 항상 VXLAN으로 캡슐화 |
| ② | `Installation default` | `calicoNetwork.nodeAddressAutodetectionV4: {kubernetes: NodeInternalIP}` | `{firstFound: true}` | 노드에 Tailscale을 설치하면 `firstFound`가 **`tailscale0`(100.x) 주소를 노드 주소로 잡아** 노드 간 VXLAN·BGP가 깨짐(calico-node NotReady, 워커 간 Pod 통신 단절). 쿠버네티스 노드 InternalIP(10.0.1.x)로 고정 |
| ③ | `FelixConfiguration default` | `iptablesMarkMask: 0xff000000` (4278190080) | `0xffff0000` | Calico가 Pod 패킷에 붙이는 표식 `0x80000`을 Tailscale이 "Tailscale 우회"로 해석(ip rule `fwmark 0x80000/0xff0000 lookup main`) → **Pod → tailnet 패킷이 일반 경로로 나가 버려짐**. Calico 표식을 Tailscale이 쓰지 않는 비트로 옮김 |

②·③은 2026-12-07 온프레미스 DB(Tailscale) 연결 작업 중 발견해 적용했습니다(`docs/operations.md` 10절).

## 3. ②·③ 적용 명령

```bash
# ② 노드 주소 자동 감지를 쿠버네티스 노드 InternalIP로
kubectl patch installation default --type merge \
  -p '{"spec":{"calicoNetwork":{"nodeAddressAutodetectionV4":{"firstFound":null,"kubernetes":"NodeInternalIP"}}}}'

# ③ Calico 패킷 표식 영역을 0xff000000 으로 (Tailscale 0xff0000, kube-proxy 0x4000·0x8000, CNI 포트맵 0x2000 과 겹치지 않음)
kubectl patch felixconfiguration default --type merge -p '{"spec":{"iptablesMarkMask":4278190080}}'

kubectl rollout status ds/calico-node -n calico-system
```

## 4. 확인

```bash
# 노드 주소가 10.0.1.x 인지 (100.x 면 ② 문제)
for n in $(kubectl get nodes -o name); do
  echo "$n $(kubectl get $n -o jsonpath='{.metadata.annotations.projectcalico\.org/IPv4Address}')"
done

kubectl get felixconfiguration default -o jsonpath='{.spec.iptablesMarkMask}'   # 4278190080
kubectl get installation default -o jsonpath='{.spec.calicoNetwork}'
```

노드에서 `iptables-save | grep 'cali-PREROUTING -i cali'`의 표식이 `0x8000000/0x8000000`이면 ③이 적용된 것입니다(옛 값 `0x80000`).
