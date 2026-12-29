# 운영 문서

클러스터를 켜고 끄는 방법, 접속, 보안 관련 승인 기준, 확인 기록, 배포·HTTPS 전환, 삭제 기록을 모았습니다.
구성 요약은 [README](../README.md), 앱과 맞춘 값은 앱 저장소 [`docs/contract.md`](https://github.com/johnbae7/cs-weekly/blob/main/docs/contract.md)를 봅니다.

> 마지막 갱신: 2026-12-28 · 작성: 인프라 담당
>
> **운영 종료 (2026-12-28)**: AWS 자원을 모두 삭제했습니다(9절). 1~8절과 10절은 운영하던 때의 절차와 기록입니다.

## 1. 외부 노출 범위 (2026-12-10 HTTPS 전환 뒤 기준)

노드 3대는 보안 그룹 `cs-weekly-nodes` 하나만 씁니다(`terraform/main/security.tf`).

| 방향 | 프로토콜·포트 | 출처·대상 | 용도 |
|---|---|---|---|
| 인바운드 | 전체 | **같은 보안 그룹(자기 참조)** | 노드끼리만 통신. 포트 단위로 좁히는 것은 적용하지 않음(8절) |
| 인바운드 | TCP 80 | 0.0.0.0/0 | 인터넷 → Ingress(Traefik). Let's Encrypt HTTP-01 확인, http → https 이동 |
| 인바운드 | TCP 443 | 0.0.0.0/0 | 인터넷 → Ingress(Traefik), TLS 종료. **외부에 열린 포트는 80·443 둘** |
| 아웃바운드 | 전체 | 0.0.0.0/0 | SSM, 이미지 레지스트리, 외부 LLM API 등 |

- 22(SSH), 6443(API 서버), 10250(kubelet)은 외부에 열지 않습니다. 노드 접속은 SSM Session Manager, `kubectl`은 SSM 포트 포워딩을 씁니다.
- 443은 HTTPS 전환 때(2026-12-10) 열었습니다(7절). 그 전에는 닫아 두었습니다.
- 워커 노드와 온프레미스 DB는 Tailscale로 연결합니다(10절). Tailscale은 노드가 **밖으로** 연결하는 방식이라 보안 그룹에 포트를 새로 열지 않았습니다. tailnet 안에서는 정책상 `tag:k8s` → `tag:db` 5432만 허용합니다.

확인 명령:

```bash
aws ec2 describe-security-group-rules \
  --filters Name=group-id,Values=<노드 보안 그룹 ID> \
  --query 'SecurityGroupRules[].[IsEgress,IpProtocol,FromPort,ToPort,CidrIpv4,ReferencedGroupInfo.GroupId]' \
  --output table
```

## 2. 켜기·끄기와 접속

평일 09~18시만 켜고 나머지 시간은 중지합니다. 중지 중에도 EBS 볼륨과 EIP 요금은 나갑니다(하루 약 $0.4).

**스크립트로 켜고 끄기 (권장)**: 아래 수동 절차를 순서대로 자동화한 `scripts/cluster.sh`를 DB 장비에서 실행합니다(`aws login` 상태).

```bash
bash scripts/cluster.sh up      # DB 컨테이너 → Tailscale → 잠자기 방지 → 인스턴스 시작 → SSM 터널 → 노드·앱 Ready·외부 접속 200 대기
bash scripts/cluster.sh down    # 인스턴스 중지 → port-forward·SSM 터널 종료 → 잠자기 방지 해제 → DB 컨테이너 중지 → Tailscale 끊기
bash scripts/cluster.sh status  # 현재 상태만 출력 (아무것도 바꾸지 않음)
bash scripts/cluster.sh tunnel  # 유휴 60분이 지나 끊긴 SSM 터널만 다시 열기
```

- 여러 번 실행해도 됩니다. 이미 켜져(꺼져) 있는 것은 건너뜁니다(`down` 2026-12-15, `up` 2026-12-16 확인).
- DB가 healthy가 아니거나 Tailscale이 연결되지 않으면 인스턴스를 켜지 않고 멈춥니다.
- 인스턴스는 태그 `Project=cs-weekly`로 찾으므로 ID를 적지 않아도 됩니다.
- 스크립트 안에서 정한 `KUBECONFIG`는 실행한 터미널에 남지 않습니다. 새 터미널에서 kubectl을 쓰기 전에 `export KUBECONFIG=~/.kube/cs-weekly.conf`를 실행합니다(안 하면 `localhost:8080 ... refused`).

아래는 스크립트가 하는 일을 손으로 할 때의 절차입니다.

```bash
# 켜기 (컨트롤 플레인 → 워커 순서 권장. 한 번에 켜도 1~2분 뒤 복구됨)
aws ec2 start-instances --instance-ids <control-plane ID> <worker-1 ID> <worker-2 ID>

# 끄기
aws ec2 stop-instances --instance-ids <worker-1 ID> <worker-2 ID> <control-plane ID>
```

인스턴스 ID는 `cd terraform/main && terraform output node_instance_ids`로 봅니다.
사설 IP와 EIP는 중지했다 켜도 바뀌지 않아서 클러스터는 그대로 돌아옵니다.

**켜는 순서 (온프레미스 DB를 쓰므로)**: DB 장비에서 Docker 실행 확인 → **Tailscale Connect** → 인스턴스 시작. DB 장비가 tailnet에 없으면 backend가 NotReady(화면 503)가 됩니다(10절).

**켠 직후 2~3분은 기다립니다.** 노드의 컨테이너가 모두 다시 시작되면서 `calico-node`가 잠시 `Unknown`·`0/1`로 보이다가 스스로 Ready가 됩니다(2026-12-10 확인, 약 2분). 그 전에 배포·점검을 시작하지 않습니다. 몇 분이 지나도 Ready가 안 되면 `kubectl get pods -n calico-system -o wide`에서 calico-node의 IP가 VPC 사설 IP(`10.0.1.x`)인지 봅니다(Tailscale 주소 `100.x`면 노드 주소 감지 문제, 10절).

**SSM 터널은 60분 동안 쓰지 않으면 끊깁니다**(유휴 세션 타임아웃. 기본 20분에서 2026-12-15 60분으로 변경, Session Manager Preferences). `127.0.0.1:6443 ... refused`가 나오면 터널을 다시 엽니다. 앱 접속에는 영향이 없습니다. 작업이 끝나면 터널을 닫습니다.

켠 직후에는 Traefik·kube-state-metrics 처럼 API 서버에 붙는 Pod 가 Calico 보다 먼저 떠서 몇 번 재시작(CrashLoopBackOff)했다가 스스로 정상이 됩니다(2026-12-15 확인). 이것도 2~3분 기다리면 됩니다.

**노드 셸 접속**

```bash
aws ssm start-session --target <인스턴스 ID>
# 세션은 /usr/bin 같은 곳에서 시작하므로 파일 작업 전에 cd ~
```

**노트북에서 kubectl** (6443을 열지 않고 SSM 터널로 접속)

```bash
# 터널 열기 (이 창은 켜 둔 채로)
aws ssm start-session --target <control-plane ID> \
  --document-name AWS-StartPortForwardingSession \
  --parameters '{"portNumber":["6443"],"localPortNumber":["6443"]}'

# 다른 창에서
export KUBECONFIG=~/.kube/cs-weekly.conf
kubectl get nodes
```

`~/.kube/cs-weekly.conf`는 컨트롤 플레인의 `/etc/kubernetes/admin.conf`를 복사해 `server:`를 `https://127.0.0.1:6443`으로 바꾼 파일입니다.
클러스터 관리자 자격 증명이므로 `chmod 600`으로 두고, 저장소·메신저에 올리지 않습니다.
API 서버 인증서에 `127.0.0.1`·`localhost`가 들어 있어서(`kubeadm init --apiserver-cert-extra-sans`) 이 주소로 검증이 통과합니다.

## 3. kubelet 서버 인증서(CSR) 승인 기준

metrics-server가 kubelet 인증서를 검증하도록(`--kubelet-insecure-tls`를 쓰지 않음) kubelet이 `serverTLSBootstrap: true`로 클러스터 CA에 서버 인증서를 요청합니다.
이 요청(CSR)은 **자동 승인되지 않습니다.** 노드가 다른 노드의 이름·IP로 인증서를 받으면 그 노드를 사칭할 수 있기 때문입니다.

**승인이 필요한 때**: 노드를 새로 붙였을 때, 인증서를 갱신할 때(기본 약 1년), kubelet 설정을 다시 만들었을 때

**승인 기준 (모두 맞아야 승인)**

1. `signerName`이 `kubernetes.io/kubelet-serving`이다
2. 요청자(`REQUESTOR`, `spec.username`)가 `system:node:<노드명>`이다
3. 인증서 주체가 `CN=system:node:<2번과 같은 노드명>`, `O=system:nodes`이다
4. SAN에 **그 노드 자신의** 호스트 이름과 사설 IP만 있다(`kubectl get nodes -o wide`의 NAME·INTERNAL-IP와 대조)
5. 하나라도 다르면 승인하지 않고 거부한다: `kubectl certificate deny <CSR 이름>`

**확인 명령**

```bash
# 대기 중인 kubelet-serving CSR
kubectl get csr --field-selector=spec.signerName=kubernetes.io/kubelet-serving

# CSR 내용 열기 (주체와 SAN)
kubectl get csr <CSR 이름> -o jsonpath='{.spec.request}' | base64 -d \
  | openssl req -noout -subject -text | grep -E 'subject=|DNS:|IP Address'

# 노드 이름·사설 IP와 대조
kubectl get nodes -o wide

# 기준을 모두 만족하면 승인
kubectl certificate approve <CSR 이름>
```

**2026-12-03 승인 기록**

| CSR | 요청자 | 주체 | SAN | 판단 |
|---|---|---|---|---|
| csr-8tntr | `system:node:ip-10-0-1-34` | `CN=system:node:ip-10-0-1-34`, `O=system:nodes` | `DNS:ip-10-0-1-34`, `IP:10.0.1.34` | 승인 (컨트롤 플레인) |
| csr-c9p84 | `system:node:ip-10-0-1-147` | `CN=system:node:ip-10-0-1-147`, `O=system:nodes` | `DNS:ip-10-0-1-147`, `IP:10.0.1.147` | 승인 (worker-1) |
| csr-wn7fc | `system:node:ip-10-0-1-141` | `CN=system:node:ip-10-0-1-141`, `O=system:nodes` | `DNS:ip-10-0-1-141`, `IP:10.0.1.141` | 승인 (worker-2) |

## 4. 노드 추가

1. Terraform에서 `worker_count`를 늘리고 apply
2. 새 노드에 SSM으로 접속해 `sudo bash node-prep.sh` (저장소 `scripts/node-prep.sh`)
3. 컨트롤 플레인에서 join 명령 만들기: `sudo kubeadm token create --print-join-command` (토큰은 24시간 유효, 저장소·메신저에 남기지 않음)
4. 새 노드에서 `sudo` + 3번 명령
5. 새 노드의 kubelet 설정에 `serverTLSBootstrap: true`가 들어갔는지 확인(`kubelet-config` ConfigMap에 넣어 두어 join 때 자동으로 들어감) → 3절 기준으로 CSR 승인
6. 워커라면 Tailscale 가입: Tailscale 관리 콘솔에서 인증 키 생성(**Reusable 끔**(1회용), **Ephemeral 끔**, Tags `tag:k8s`, 짧은 만료) → 노드에서 `curl -fsSL https://tailscale.com/install.sh | sh` → `read -rs TS_KEY` 로 키 입력(명령 기록에 남지 않게) → `sudo tailscale up --auth-key="$TS_KEY" --hostname=cs-weekly-worker-N --accept-dns=false` → `unset TS_KEY` → 등록 뒤 키 Revoke. `--accept-dns=false`는 노드 DNS 설정(CoreDNS의 상위 DNS)을 바꾸지 않기 위함
7. `kubectl get nodes`에서 Ready, `calico-node`가 그 노드에 Running인지, **Calico 노드 주소가 10.0.1.x인지**(100.x면 `k8s/calico/README.md` 설정 ② 확인)

## 5. 실제 접속 IP 전달 확인 (보안 검증 증거)

앱은 `X-Forwarded-For`의 **마지막 값**을 접속 IP로 씁니다(로그인·가입 횟수 제한, `security_events.ip`).
Traefik이 SNAT 없이 실제 접속 주소를 받는지, 클라이언트가 보낸 가짜 `X-Forwarded-For`를 그대로 넘기지 않는지 확인했습니다.

**구성**: Traefik을 worker-1(EIP)에 hostPort 80으로 노출(`k8s/traefik/values.yaml`). kube-proxy·NodePort를 거치지 않아 출발지 주소가 바뀌지 않습니다.

**방법 (2026-12-03)**: 받은 요청 정보를 그대로 돌려주는 시험 앱 `traefik/whoami`를 Ingress로 열고 노트북에서 요청

```bash
kubectl create deployment whoami --image=traefik/whoami
kubectl expose deployment whoami --port=80
kubectl create ingress whoami --rule="/*=whoami:80"

curl -s https://checkip.amazonaws.com                    # 노트북의 공인 IP
curl -s http://<EIP>/ | grep -E 'X-Forwarded-For|X-Real-Ip'
curl -s -H "X-Forwarded-For: 1.2.3.4" http://<EIP>/ | grep -E 'X-Forwarded-For|X-Real-Ip'

kubectl delete ingress,service,deployment whoami          # 시험 뒤 삭제
```

**결과** (공개 저장소라 노트북 공인 IP는 `58.235.x.x`로 가림)

| 요청 | 앱에 도착한 `X-Forwarded-For` | `X-Real-Ip` | 판단 |
|---|---|---|---|
| 노트북에서 그냥 요청 | `58.235.x.x` (노트북 공인 IP와 같음) | `58.235.x.x` | 실제 접속 IP 전달됨, SNAT 없음 |
| 가짜 헤더 `X-Forwarded-For: 1.2.3.4`를 넣은 요청 | `58.235.x.x` (`1.2.3.4` 없음) | `58.235.x.x` | Traefik이 신뢰하지 않는 출처의 헤더를 버리고 자기가 본 주소로 새로 씀 |

**앱 배포 뒤 확인 (2026-12-10, 1차 배포)**

```bash
# DB 장비에서
docker exec cs-weekly-db psql -U cs_owner -d cs_weekly -c \
  "SELECT action, result, reason, ip, created_at FROM security_events ORDER BY id DESC LIMIT 15;"
```

| 확인 | 결과 | 판단 |
|---|---|---|
| 팀원 로그인·2단계 인증(`login`, `mfa_challenge`, `mfa_verify`) | `ip` = `58.235.x.x` (접속한 곳의 공인 IP) | 앱까지 실제 접속 IP가 전달됨 |
| 운영자 DB 직접 수정 기록(`admin_sql`) | `ip` 비어 있음 | 앱을 거치지 않은 기록이라 정상 |

- 같은 장소(같은 공유기)에서 접속한 사람은 모두 같은 IP로 남습니다. IP별 요청 제한(Traefik 분당 평균 20·순간 10, 앱 제한)을 함께 쓰므로 **시연장에서 여러 명이 동시에 로그인하면 429가 날 수 있습니다.** 시연 전에 확인하고 필요하면 `values.yaml`의 제한 값을 올립니다.
- 남은 확인: 가짜 `X-Forwarded-For`를 넣고 로그인했을 때도 실제 IP가 남는지.

## 6. 배포 방식

6443(API 서버)을 외부에 열지 않았으므로 GitHub Actions가 클러스터에 직접 `kubectl`로 배포할 수 없습니다.
클러스터가 Git의 변경을 **끌어오는(pull) GitOps** 방식으로 갑니다.

```
앱 저장소 push → Actions: linux/arm64 이미지 빌드 → GHCR 업로드 (태그 = 커밋 SHA)
              → 인프라 저장소의 이미지 태그를 새 SHA로 바꾸는 커밋(또는 PR)
클러스터 안 Argo CD → 인프라 저장소 변경 감지 → 롤링 업데이트
```

- 클러스터로 들어오는 포트가 필요 없고, Actions에 AWS 권한·kubeconfig를 주지 않습니다.
- 배포 기록이 인프라 저장소 커밋으로 남고, 롤백은 그 커밋을 되돌리는 것입니다.
- **적용 (2026-12-15)**: Argo CD v3.6.6 설치, Application `cs-weekly` 자동 Sync(selfHeal 켬, prune 끔). helm으로 설치했던 리소스를 재시작 없이 넘겨받고 Helm 설치 기록은 삭제. 설치·운영은 [`k8s/argocd/README.md`](../k8s/argocd/README.md). 머지 뒤 3분이 지나도 반영되지 않으면 `kubectl -n argocd annotate application cs-weekly argocd.argoproj.io/refresh=normal --overwrite` 로 바로 Git 을 다시 확인하게 합니다(Argo CD 화면의 Refresh).
- **브랜치 보호 (2026-12-15)**: 자동 Sync를 켜면 main이 곧 운영 상태가 되므로, 그 전에 Ruleset "main 보호"(삭제 금지, force push 금지, PR 필수·필요 승인 0명, 우회 허용 없음)를 적용.
- **태그 변경 PR 자동화**: GitHub App으로 함(권한을 인프라 저장소 contents·pull requests로 한정, 개인 계정과 무관). deploy key는 브랜치 push까지만 되고 PR 생성(API)은 안 됨. App은 PR까지만 만들고 머지는 사람이 함(브랜치 보호로 main 직접 push 불가).
- 1차 배포(12/10)는 인프라 담당이 SSM 터널로 `helm`으로 직접 배포했습니다.

## 7. HTTPS 전환 (2026-12-10 완료)

| 단계 | 시한 |
|---|---|
| 도메인 결정(팀원 보유 도메인 사용 여부, 하위 도메인 위임 가능 여부) | 12/8(월) → `cs.1pk.kr` |
| cert-manager + Let's Encrypt, Traefik TLS, 보안 그룹 443 열기 | 12/10(수) → **완료** |
| 12/11 중간 발표는 https로 | 12/11(목) |

**적용 결과 (2026-12-10)**: cert-manager v1.21.3(`k8s/cert-manager/`), Let's Encrypt 스테이징으로 발급 시험 → 운영 인증서(90일, 자동 갱신), 보안 그룹 443, `APP_BASE_URL=https://cs.1pk.kr`, http → https 302 이동, HSTS `max-age=300`. `GOOGLE_*`는 아직 비워 둠(Google 로그인을 켤지는 앱 담당 확인 후).
차트 값은 `k8s/cs-weekly/values.yaml`의 `ingress.tls`(issuer → enabled → redirect·hstsMaxAge 순서로 켬).

**원칙**: https 전에는 실제 데이터를 넣지 않습니다(지금은 가상 데이터). http 기간에는 테스트 계정만 쓰고 다른 곳에서 쓰는 비밀번호를 쓰지 않습니다.

**전환 순서**

1. DNS: 도메인 A 레코드 → EIP
2. cert-manager 설치, Let's Encrypt ClusterIssuer(HTTP-01)
3. `security.tf`의 443 규칙 주석을 풀고 apply
4. Ingress에 TLS 설정. **첫날은 http 경로도 살려 둠**(리디렉션은 확인 뒤)
5. 앱 `APP_BASE_URL=https://<도메인>`, `GOOGLE_*` 설정 → backend 재시작
6. 확인 뒤 http → https 리디렉션, HSTS 추가

**HSTS 주의**: HSTS(`Strict-Transport-Security`)는 브라우저가 정한 기간 동안 "이 사이트는 https로만"을 기억합니다.
처음부터 길게 두면 http로 되돌릴 수 없으므로 **`max-age=300`(5분)으로 시작**해 안정화 뒤 늘립니다. `preload`는 쓰지 않습니다.

**되돌리는 절차** (인증서 발급 실패, https 접속 장애 때)

1. 차트 `ingress.tls.redirect=false`, `hstsMaxAge=0`(필요하면 `enabled=false`)으로 `helm upgrade`. HSTS를 보낸 뒤라면 브라우저는 `max-age`(300초) 동안 https만 쓰므로 그 시간이 지나야 http로 접속됨
2. 앱 `APP_BASE_URL=http://<도메인>`(포트·끝 `/` 없이)으로 되돌리고 backend 재시작. **접속 주소와 글자까지 같아야** 새로고침 때 로그인이 유지됩니다(다르면 `/api/auth/session`의 Origin 검사에서 403, `security_events`에 `bad_origin`)
3. `GOOGLE_*`를 비움(Google 로그인은 도메인·https 필요)
4. 쿠키 `Secure` 속성이 바뀌므로 사용자는 다시 로그인
5. 443 규칙은 원인을 고칠 때까지 두거나 다시 닫음

## 8. 보안 그룹 축소 때 참고 (적용하지 않음)

운영 종료까지 노드 간 전체 허용을 유지했습니다. 남은 개선점으로 기록합니다.

노드 간 전체 허용을 포트 단위로 좁힐 때 이 클러스터에서 실제로 쓰는 것:

| 포트·프로토콜 | 용도 | 비고 |
|---|---|---|
| 6443/TCP | API 서버 | 워커 → 컨트롤 플레인 |
| 10250/TCP | kubelet | 컨트롤 플레인·metrics-server → 각 노드 |
| 2379–2380/TCP | etcd | 컨트롤 플레인 안(노드 1대라 노드 간 불필요할 수 있음, 확인) |
| **4789/UDP** | Calico VXLAN | 이 클러스터는 **VXLAN**(IP-in-IP 아님). AWS source/dest check 때문에 항상 캡슐화로 설정 |
| **5473/TCP** | Calico Typha | 설치되어 있음(calico-typha) |
| 179/TCP | Calico BGP | VXLAN 모드에서 쓰는지 확인 필요: `kubectl get installation default -o jsonpath='{.spec.calicoNetwork.bgp}'` |
| 80/TCP (외부) | Ingress | hostPort, worker-1 |

축소 전 규칙을 기록해 두고, 축소 직후 노드 Ready·노드 간 Pod 통신·DNS·`kubectl top`·외부 접속을 확인합니다(앱 저장소 `docs/memo-infra.md` 12번 시험 순서).

## 9. 정리(삭제) 순서와 기록 (2026-12-28)

1. **남길 기록 확인**: Grafana 지표와 Argo CD 화면은 노드 EBS와 함께 사라지므로 필요한 화면을 먼저 캡처
2. **도메인 레코드 삭제 → 확인**: EIP를 반납하기 **전에** A 레코드를 지움. 레코드가 남은 채 반납하면 그 IP를 새로 받은 사람의 서버로 도메인이 연결될 수 있음(dangling DNS). 도메인 네임서버에 직접 물어 `NXDOMAIN`인지 확인
3. DB 백업 버킷 비우기(버전 관리를 켜 두어서 **모든 버전과 삭제 표시**까지). 비우지 않으면 다음 단계에서 버킷이 삭제되지 않음
4. `cd terraform/main && terraform plan -destroy -out=destroy.tfplan` → 목록 확인 → `terraform apply destroy.tfplan`(저장한 계획은 확인을 묻지 않고 바로 적용)
5. Parameter Store `/cs-weekly/prod/*` 삭제(Terraform 밖에서 만든 값). 키 자체는 각 서비스(LLM, 메일, Discord)에서 따로 폐기
6. 상태 버킷을 비우고(모든 버전) **AWS CLI로 버킷 삭제**
7. 온프레미스 DB 장비 정리(`onprem-db/README.md` 6절), Tailscale 기기 삭제와 tailnet 정리
8. 남은 자원 확인(서비스별 조회, Billing). 태그 검색에는 삭제한 자원이 한동안 남아 보일 수 있으므로 서비스별 조회로 확인

**상태 버킷을 `terraform destroy`로 지우지 않는 이유**: `terraform/bootstrap`의 상태 파일도 그 버킷 안에 있습니다. 버킷을 비우면 Terraform이 지울 대상을 알 수 없고, 비우지 않으면 버킷이 삭제되지 않습니다. 그래서 `terraform/main`의 자원이 0개인 것을 확인한 뒤 마지막에 CLI로 지웁니다.

**삭제 기록 (2026-12-28)**

| 단계 | 결과 |
|---|---|
| 도메인 레코드 | 네임서버 3곳 `NXDOMAIN` 확인 |
| DB 백업 버킷 | 객체 18개 삭제 |
| `terraform/main` | 30개 삭제(`0 added, 0 changed, 30 destroyed`), 상태에 남은 자원 0개 |
| Parameter Store | 6개 삭제 |
| 상태 버킷 | 객체 버전·삭제 표시 35개 삭제 뒤 버킷 삭제 |
| 남은 자원 조회 | EC2 `terminated`, EBS·EIP·프로젝트 VPC·S3·노드 IAM 역할 없음. 계정에서 조회한 17개 리전에 EC2·EBS·EIP·NAT·ELB·RDS·EKS·ElastiCache 없음 |
| Discord 웹훅, Tailscale 워커 2대 | 삭제 |
| 온프레미스 DB (2026-12-29) | 데이터가 더 필요 없는 것을 확인한 뒤 컨테이너·볼륨, 로컬 백업, `.env`, 서버 인증서·키 삭제 |
| Tailscale DB 장비 (2026-12-29) | `serve` 설정 삭제, 로그아웃, 콘솔에서 기기 삭제 |

## 10. 온프레미스 DB (Tailscale 연결)

배포 DB는 RDS 대신 온프레미스 장비의 PostgreSQL 18입니다(앱 담당 동의, 앱 저장소 PR #5). 구축·백업·복원·삭제 절차는 [`onprem-db/README.md`](../onprem-db/README.md).

```
backend Pod → 워커 노드(tag:k8s) ══ Tailscale(WireGuard) ══▶ DB 장비(tag:db) 100.x:5432
                                                           └ tailscale serve → 127.0.0.1:5432 → Docker postgres:18
```

| 항목 | 값 |
|---|---|
| DB 장비 | 인프라 담당 맥북. 2026-12-27에 다른 맥북으로 옮김(백업에서 복원, tailnet 주소 변경, 평문·슈퍼유저 거부 재확인). 발표(12/28)까지 운영 |
| 디스크 암호화 | macOS **FileVault 켜짐**(2026-12-07 확인) |
| 방화벽 | macOS 방화벽 켜짐. DB 포트는 `127.0.0.1`에만 바인딩, tailnet은 `tailscale serve`로만 노출 |
| 접근 정책 | [`tailscale/policy.hujson`](../tailscale/policy.hujson): `tag:k8s` → `tag:db` tcp 5432만, 저장할 때 자동 시험 |
| 앱 연결 | `DATABASE_URL`·`MIGRATION_DATABASE_URL` 호스트 = DB 장비 tailnet 주소, **`sslmode=require`** |
| DB TLS (2026-12-08) | PostgreSQL `ssl=on`(자체 서명, TLS 1.2 이상), `pg_hba.conf`는 `hostssl`만 허용 → **평문 접속 거부**. Tailscale 구간 암호화에 더해 DB 연결 자체도 암호화(보안 담당 의견). `tailscale serve --tcp`는 TCP를 그대로 넘기므로 Pod ↔ PostgreSQL 끝까지 TLS. `require`는 인증서를 검증하지 않음 → `verify-full`은 적용하지 않음. **클러스터 경로 재검증 2026-12-23**(평문·슈퍼유저 거부, SCRAM 저장 확인, `onprem-db/README.md` 2절) |
| 백업 | `onprem-db/backup.sh`: `pg_dump -Fc` + `pg_dumpall --globals-only` → 장비 `~/cs-weekly-db-backups`(7일) + **S3 `cs-weekly-db-backup-<계정ID>`**(SSE-S3, 퍼블릭 차단, **30일 뒤 자동 삭제**) |
| 교육 종료 뒤 삭제 | 장비: `onprem-db/README.md` 6절, S3: 9절 3번 |

**개인정보 보관 기간과 백업**

`purge_pii`는 **접수일시(`received_at`)** 가 보관 기간 `PII_RETENTION_DAYS`(30일)보다 오래된 상담 행을 정리합니다(업로드 날짜 기준이 아님). 고객명·전화·이메일·주소·주문번호 5칸을 비우고, 문의내용·처리내용·상품명 안의 개인정보를 가리며, 같은 기간이 지난 `security_events`의 접속 IP도 비웁니다. 민감정보 판정 기록(`pii_kinds`)은 남아 보고서를 다시 만들어도 R1 판정이 유지됩니다. 이 작업은 **운영 DB만** 바꿉니다. 그 전에 만든 백업에는 가리기 전 원문이 남습니다.

| 위치 | 원문이 남는 기간 | 근거 |
|---|---|---|
| 운영 DB | 접수 후 30일(다음 `purge-pii` 실행 때 가림) | `PII_RETENTION_DAYS`, CronJob 평일 10시. 10시를 놓쳐도 1시간 안에 클러스터가 켜지면 바로 실행(`startingDeadlineSeconds: 3600`), 그보다 늦으면 다음 평일 10시 |
| 백업: DB 장비 | 백업 후 7일 | `backup.sh` `KEEP_DAYS` |
| 백업: S3 | 백업 후 약 37일 | 30일 뒤 만료(삭제 표시) → 버전 관리 때문에 이전 버전으로 7일 더 보관 후 삭제. 수명 주기 처리는 하루 정도 늦을 수 있음 |

- 따라서 한 행의 원문은 **접수 후 최대 약 67일**(운영 DB 보관 30일 + 가리기 직전에 만든 백업의 S3 보관 약 37일)까지 백업에 남을 수 있습니다. 클러스터가 꺼져 실행이 밀리면 그만큼 늘어납니다.
- **백업에서 복원하면 가렸던 원문이 되살아납니다.** 복원 뒤에는 서비스를 열기 전에 `purge_pii`를 먼저 실행합니다(대상 건수 확인: `--apply` 없이 실행).
- 보관 기간을 줄여야 하면 S3 수명 주기(`terraform/main/backup.tf`)의 만료일과 이전 버전 보관일을 함께 줄입니다.

**Calico와 함께 쓰기 위한 설정 2가지** (`k8s/calico/README.md`): 노드 주소 자동 감지를 `NodeInternalIP`로(Tailscale 주소를 잡지 않게), Calico 패킷 표식을 `0xff000000`으로(Tailscale의 우회 표식 `0x80000`과 겹치지 않게).

**Pod → DB 접속 시험 (2026-12-07)**

워커마다 Pod를 하나씩 띄워(`postgres:18` 이미지, `nodeName` 지정) 소유자 계정으로 로그인했습니다(12/7 시험은 TLS 적용 전. 12/8부터는 `sslmode=require`로 시험). 비밀번호는 임시 Secret으로만 넘기고 시험 뒤 삭제했습니다.

```bash
kubectl create secret generic db-conn-test --from-literal=PGPASSWORD="<onprem-db/.env 의 CS_OWNER_PASSWORD>"
kubectl run dbtest --rm -i --restart=Never --image=postgres:18 \
  --overrides='{"spec":{"nodeName":"<노드>","containers":[{"name":"dbtest","image":"postgres:18",
    "envFrom":[{"secretRef":{"name":"db-conn-test"}}],
    "command":["sh","-c","pg_isready -h <DB tailnet 주소> -p 5432 -d cs_weekly; psql \"host=<DB tailnet 주소> port=5432 dbname=cs_weekly user=cs_owner sslmode=require\" -Atc \"select current_user, current_database(), current_setting('server_version'), (select ssl from pg_stat_ssl where pid = pg_backend_pid())\""]}]}}'
kubectl delete secret db-conn-test
```

| 출발 | 결과 |
|---|---|
| worker-1(`ip-10-0-1-147`) Pod `192.168.55.74` | `accepting connections`, `cs_owner|cs_weekly|18.7` |
| worker-2(`ip-10-0-1-141`) Pod `192.168.189.203` | `accepting connections`, `cs_owner|cs_weekly|18.7` |
| 워커 노드 → DB (`nc -zv`) | 성공. Tailscale 경로 `direct`(학원 공유기 공인 IP 경유), 왕복 6~7ms |
| DB 컨테이너 안 슈퍼유저 네트워크 접속 | `pg_hba.conf rejects connection` (의도대로 거부) |

처음 시험에서는 노드는 성공하고 Pod만 시간 초과였습니다. 원인은 위 Calico 설정 2가지였고, 적용 뒤 노드 간 Pod 통신(서로 다른 워커의 Pod IP 직접 접속, Service DNS 조회)과 Pod → DB 접속을 다시 확인했습니다.
