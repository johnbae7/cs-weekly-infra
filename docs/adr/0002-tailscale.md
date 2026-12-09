# ADR 0002. 클러스터와 온프레미스 DB를 Tailscale로 연결한다

- 상태: 채택
- 날짜: 2026-12-07
- 관련: [ADR 0001](0001-onprem-db.md), [`tailscale/policy.hujson`](../../tailscale/policy.hujson), [`k8s/calico/README.md`](../../k8s/calico/README.md), [`docs/operations.md`](../operations.md) 10절

## 배경

- 클러스터 워커 노드는 AWS 퍼블릭 서브넷의 EC2이고, DB 장비([ADR 0001](0001-onprem-db.md))는 공유기 뒤의 노트북입니다.
- DB 장비에는 **공인 IP가 없고**, 장비가 연결되는 네트워크(학원, 집)도 바뀝니다.
- DB 포트를 인터넷에 열지 않고, 워커 노드에서 DB 5432번으로 가는 **사설 경로**가 필요합니다.

## 결정

- **Tailscale**(WireGuard 기반 메시 VPN)을 씁니다.
- 워커 노드 2대는 `tag:k8s`, DB 장비는 `tag:db`로 가입합니다. 컨트롤 플레인은 DB에 접속하지 않으므로 가입하지 않습니다.
- 접근 정책은 기본 전체 허용을 지우고 **`tag:k8s` → `tag:db` tcp 5432 하나만** 허용합니다. 정책 파일의 `tests`가 저장할 때마다 허용·거부를 자동으로 확인합니다.
- DB는 `tailscale serve`로만 tailnet에 노출합니다(DB 포트 자체는 `127.0.0.1`에만 바인딩).

## 검토한 대안

| 대안 | 고르지 않은 이유 |
|---|---|
| **AWS Site-to-Site VPN** | 온프레미스 쪽에 고정 공인 IP가 있는 VPN 장비(고객 게이트웨이)가 필요함. 노트북과 공유기로는 구성할 수 없고, 연결 시간당 요금이 붙음 |
| **AWS Client VPN** | 사람(클라이언트)이 VPC에 접속하는 용도라 서버 간 상시 연결에 맞지 않음. 엔드포인트·연결 시간당 요금이 붙음 |
| **WireGuard 직접 구성** (EC2 하나를 허브로) | 학습 가치는 크지만 키 배포, 라우팅, NAT 유지(keepalive), 재연결을 직접 관리해야 함. 허브 EC2가 단일 장애 지점이 됨. 일정상 부담 |
| **DB 포트를 인터넷에 공개** (공유기 포트 포워딩 + IP 허용 목록) | 노트북에 고정 공인 IP가 없고, DB가 인터넷에 노출됨. 기각 |

## 결과

**얻은 것**
- 공인 IP나 공유기 설정 없이 NAT를 통과해 연결됩니다. 시험 결과 워커 ↔ DB 장비가 중계 없이 직접 연결(`direct`)됐고 왕복 6~7ms였습니다. 직접 연결이 안 되면 Tailscale 중계 서버(DERP)를 거칩니다.
- 태그 기반 정책으로 필요한 경로(노드 → DB 5432) 하나만 열려 있습니다.
- 무료 플랜 범위 안입니다.

**감수한 것과 대응**

| 감수한 점 | 대응 |
|---|---|
| **Calico와 충돌**(2건): ① Calico가 Pod 패킷에 붙이는 표식(`0x80000`)을 Tailscale이 자기 우회 표식으로 오인해 Pod → DB 패킷이 엉뚱한 인터페이스로 나감 ② Calico 노드 주소 자동 감지가 Tailscale 주소(100.x)를 잡아 노드 간 Pod 통신이 끊김 | Calico 패킷 표식 범위를 `0xff000000`으로, 노드 주소 감지를 `NodeInternalIP`로 변경(`k8s/calico/README.md`) |
| **외부 서비스 의존**: 연결 조정(키 교환, 정책 배포)을 Tailscale 서버가 맡음 | 이미 맺은 연결은 조정 서버가 잠시 멈춰도 유지됨. 발표 뒤 tailnet 정리 |
| **계정·키 관리**: tailnet이 인프라 담당 개인 계정에 있음 | 인계 때 보안 담당을 tailnet에 초대. 장비 가입용 인증 키는 가입 직후 폐기(2026-12-09 확인), 새 장비는 1회용·짧은 만료 키로 가입 |
| **노드마다 추가 설치**: 새 워커 노드는 Tailscale 설치·가입이 필요함 | 노드 추가 절차(`docs/operations.md` 4절)에 포함 |
| Tailscale 구간 밖(앱 ↔ PostgreSQL)도 보호해야 함 | DB 연결 자체에도 TLS 적용(`sslmode=require`, `hostssl`). 두 겹으로 암호화 |

**실무라면**: 사내망과 VPC 사이는 Site-to-Site VPN이나 Direct Connect로 연결합니다. 이 프로젝트는 공인 IP가 없는 노트북이라는 조건 때문에 메시 VPN으로 대체했습니다.
