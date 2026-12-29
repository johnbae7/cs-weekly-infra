# 부하 시험: 조회 API 한계와 DB 커넥션 풀 고갈 (2026-12-16)

k6 로 조회 API 에 부하를 주어 서비스가 어디까지 버티는지 측정한 기록입니다. 약 15 req/s 에서는 응답 시간 변화가 없었고, **약 90 req/s(초당 반복 약 30회)에서 DB 커넥션 풀이 고갈**되어 응답이 무너졌으며, 그 여파로 **backend Pod 2개가 liveness probe 실패로 강제 재시작**되었습니다.

## 요약

| 시험 | 부하 | 결과 |
|---|---|---|
| smoke | 1 VU, 30초 | 요청 80개 실패 0, 상세 p95 131ms |
| load | 초당 반복 5회(약 15 req/s), 3분 | 요청 2,705개 **실패 0**, API별 p95 117~154ms, 사용 VU 최대 2개 |
| stress | 초당 반복 5 → 40회(최대 약 120 req/s), 4분 30초 | 요청 8,546개 중 **1,022개(12%) 실패**, backend Pod 2개 재시작 |

| 항목 | 내용 |
|---|---|
| 한계 | 초당 반복 약 27회(약 80 req/s)까지 정상, **약 30회(약 90 req/s)에서 붕괴** |
| 원인 | backend 의 SQLAlchemy 커넥션 풀(Pod 당 최대 15개)이 고갈 → 요청이 30초 대기 후 500 → 스레드 풀이 막혀 `/health` 도 응답 못 함 → liveness 실패 → SIGKILL(exit 137) |
| CPU·메모리 | 포화 아님. 붕괴 구간 워커 노드 CPU 최고 58~68%(2 vCPU), backend 컨테이너 최고 0.52~0.59 코어, 메모리 최고 약 270MiB(limit 768Mi), OOMKilled 아님 |
| 서비스 영향 | 약 15:21 ~ 15:24 실제 사용자 요청도 지연·오류 가능 (팀 채널에 사전·사후 공지) |
| 알림 | Discord 알림 없음. 장애가 알림 규칙의 지속 시간(`for`)보다 짧았음 (아래 "알림" 절) |
| 복구 | 사람 개입 없음. 부하가 멈춘 뒤 재시작된 Pod 가 정상화 |

## 측정 조건

- 도구: k6 v2.4.0, 스크립트 [`loadtest/read-api.js`](../../loadtest/read-api.js)
- 실행 위치: 온프레미스 DB 장비(맥북)에서 `https://cs.1pk.kr` 로. **응답 시간에는 맥북 → 서울 리전 네트워크 왕복이 포함**됩니다.
- 대상 API(조회만): 보고서 목록 `GET /api/reports`, 상세 `GET /api/reports/{id}`(볼 수 있는 55개 중 무작위), 순위 추이 `GET /api/trends?weeks=4`. 반복 1회 = 세 요청을 동시에(`http.batch`).
- 제외한 API: 보고서 생성(LLM 호출 비용), 전달·재알림·비밀번호 찾기(메일 발송).
- 부하 모델: load·stress 는 열린 모델(`constant-arrival-rate`, `ramping-arrival-rate`). 서버가 느려져도 초당 반복 수를 유지하려고 VU 를 늘립니다.
- 구성: backend replicas 2 (CPU request 100m, CPU limit 없음, memory limit 768Mi), uvicorn 워커 1개, DB 는 맥북 PostgreSQL(Tailscale 경유, `max_connections` 100).
- 계정: 시험 전용 `k6-test`(수신자·cs 그룹). 로그인은 `setup()` 에서 1번만 합니다(로그인 속도 제한 회피). 아래 "시험 계정" 절 참고.

## 결과

### load (15:09:06 ~ 15:12:07 KST)

| API | avg | p95 | p99 | max |
|---|---|---|---|---|
| 보고서 목록 | 131ms | 142ms | 304ms | 520ms |
| 보고서 상세 | 106ms | 117ms | 275ms | 539ms |
| 순위 추이 | 140ms | 154ms | 230ms | 665ms |

- 초당 반복 4.98회(목표 5회), 사용 VU 최대 2개 → 여유 있게 처리.
- smoke(1 VU)와 p95 가 거의 같음 → 이 부하에서는 대기열이 생기지 않음.
- p99·max 가 p95 의 2~4배인 꼬리 지연(tail latency)이 있으나 원인(DB 왕복, 네트워크, GC 등)은 이 데이터로 구분하지 못했습니다.

### stress (15:18:37 ~ 15:23:29 KST)

단계: 0~1분 5→10회, 1~2분 10→20회, 2~3분 20→40회, 3~4분 40회 유지, 4~4분 30초 40→0회.

| 시각 (경과) | 초당 반복 목표 | 관찰 |
|---|---|---|
| ~15:20:58 (2:21) | 약 27회 | 정상. 사용 VU 10개 안팎 |
| **~15:21:07 (2:30)** | **약 30회** | 사용 VU 45 → 85 → 200 으로 급증 (응답이 느려져 k6 가 VU 를 더 씀) |
| 15:21:17 | 약 32회 | k6 경고 `Insufficient VUs, reached 200 active VUs` → 이후 보내지 못한 반복 3,302회 |
| 15:22:05~ | 40회 | 요청 60초 제한 초과(`request timeout`) 시작, 총 716건 |
| **15:22:32** | — | **backend `4rqg9`(worker-2) 종료 exit 137**, 곧바로 재시작 |
| **15:23:31** | — | **backend `5s2dc`(worker-1) 종료 exit 137**, 곧바로 재시작 |
| 15:23:29 | — | 시험 종료 (exit 99: 임계값 초과) |
| 15:23:42 | — | 두 Pod 모두 `1/1 Running`, `/health/ready` 200 |

| 지표 | 값 |
|---|---|
| 실패 | 1,022 / 8,546 (11.95%) — 60초 초과 716건, 나머지는 500 |
| 응답 시간 | 중앙값 152ms, p90 30.9초, p95 60초(k6 제한) |
| 성공한 요청만 | p95 963ms, p99 1.56초 |
| Traefik 5xx 비율(5분 rate) | 최고 12.1%, 5% 초과 약 3분 |
| 사용 가능 backend Pod | 최소 1개 (두 Pod 가 약 1분 간격으로 재시작) |

## 원인 분석

backend 이전 컨테이너 로그(`kubectl logs --previous`)에 다음 오류가 Pod 별로 257회, 281회 있었습니다.

```
TimeoutError: QueuePool limit of size 5 overflow 10 reached, connection timed out, timeout 30.00
```

1. **커넥션 풀 크기**: backend 는 `create_engine(url, pool_pre_ping=True, ...)` 으로 풀 설정을 지정하지 않아 SQLAlchemy 기본값을 씁니다. `pool_size` 5 + `max_overflow` 10 = **Pod 당 DB 연결 최대 15개**, 연결을 기다리는 시간 `pool_timeout` 30초.
2. **스레드 풀 > 커넥션 풀**: FastAPI 의 동기(`def`) 엔드포인트는 스레드 풀(AnyIO 기본 40개)에서 실행됩니다. 동시에 들어온 요청 중 15개만 DB 연결을 얻고, 나머지는 연결을 기다리다 30초 뒤 500 으로 끝납니다. stress 결과의 p90 30.9초가 이 대기 시간과 맞습니다.
3. **헬스 체크도 같은 스레드 풀**: liveness 가 부르는 `/health` 도 동기 함수(`def health()`)라 빈 스레드가 있어야 실행됩니다. 스레드가 모두 DB 연결을 기다리며 묶이자 `/health` 가 응답하지 못했습니다.
4. **liveness 실패 → 강제 종료**: liveness 설정은 `timeoutSeconds 3`, `periodSeconds 20`, `failureThreshold 3` 입니다. 실패가 3번 이어지자 kubelet 이 컨테이너를 종료했고, 유예 시간 안에 끝나지 않아 SIGKILL(exit 137, reason `Error`)로 끝났습니다. 이벤트에는 직전에 readiness 실패(`context deadline exceeded`)도 기록되어 있습니다. OOMKilled 가 아니므로 메모리 부족은 아닙니다.
5. **재시작은 부하를 줄이지 못함**: 재시작 동안 남은 Pod 1개에 요청이 몰립니다. 이번에는 두 Pod 가 약 1분 간격으로 재시작되어 사용 가능 Pod 가 0 이 되지는 않았습니다.

CPU 는 크게 올랐지만 포화되지는 않았습니다(아래 표). 오류 원인은 로그로 확인한 커넥션 풀 대기이므로, replicas 나 CPU 를 늘리기 전에 **DB 연결을 기다리는 구조**를 먼저 봐야 합니다. replicas 를 늘리면 처리량은 늘 수 있지만 DB 연결 수도 Pod 수 × 15 로 함께 늘어납니다(현재 2 × 15 = 30, DB `max_connections` 100).

### 자원 사용 (Prometheus, 15:18~15:25, 1분 rate)

| 대상 | 최고값 | 시각 |
|---|---|---|
| worker-1 노드 CPU (`10.0.1.141`, 2 vCPU) | 57.6% | 15:21:00 |
| worker-2 노드 CPU (`10.0.1.147`, 2 vCPU) | 68.3% | 15:21:30 |
| backend `5s2dc` CPU | 0.59 코어 | 15:21:00 |
| backend `4rqg9` CPU | 0.52 코어 | 15:23:30 |
| backend 메모리 (working set) | 252~269MiB | 15:22~15:23 |

- 최고점이 붕괴 시작(15:21)과 겹칩니다. 노드 CPU 에는 backend 외에 Traefik(TLS 종료)·Calico·모니터링 사용량이 함께 들어 있습니다.
- uvicorn 워커가 1개(Python 프로세스 1개)라 GIL 때문에 Python 코드 실행은 사실상 1코어까지만 쓸 수 있습니다. 측정값 0.6 코어는 그보다 낮지만, 풀 고갈을 고친 뒤에는 CPU 가 다음 한계가 될 수 있습니다.
- 참고: load(약 15 req/s) 동안 워커 노드 CPU 는 약 8~9% → 19~22% 로 올랐습니다(Grafana 캡처).

## 알림

Discord 알림은 오지 않았습니다. Prometheus `ALERTS` 로 확인한 결과입니다.

| 규칙 | 조건 | 이번 시험 | 결과 |
|---|---|---|---|
| `CsWeeklyIngress5xxHigh` | 5xx > 5% 가 5분 | 5% 초과 약 3분 (최고 12.1%) | 울리지 않음 |
| `CsWeeklyBackendUnavailable` | 사용 가능 backend 0개가 2분 | 최소 1개 | 울리지 않음 |
| `CsWeeklyBackendSlow` | 느린 응답 10분 | 약 3분 | 울리지 않음 |
| 차트 기본 `KubePodNotReady`, `KubeDeploymentReplicasMismatch`, `TargetDown` | 대부분 15분 | — | **pending** 까지만, firing 전에 해소 |

`for` 는 켠 직후 Traefik 재시작 같은 짧은 문제로 알림이 울리지 않게 하는 장치라, 3분짜리 장애에 알림이 없는 것은 규칙대로입니다. 다만 **liveness 실패로 backend 가 재시작되어도 바로 알려 주는 규칙이 없다**는 빈틈이 확인되었습니다.

## Grafana 대시보드를 볼 때 주의

- 대시보드 패널은 `rate(...[5m])` 를 씁니다. 5분 평균이라 **짧은 변화가 완만하게 보이고 최고값이 실제보다 낮게** 나옵니다. load 는 실제 약 15 req/s 였지만, 5분 창의 일부만 시험 구간이라 그래프에는 최고 약 10 req/s 로 보입니다.
- backend 응답 시간 패널(p50·p95·p99)은 히스토그램 버킷 사이를 선형 보간한 추정값(`histogram_quantile`)이라 k6 측정값과 다를 수 있습니다. k6 는 맥북에서 잰 전체 왕복, 대시보드는 backend 안에서 잰 처리 시간입니다.

- **장애 구간에 앱 지표가 비었습니다(관측 공백).** Grafana 의 "backend(앱이 만든 5xx)" 선은 stress 내내 0 이었고, Traefik 쪽에서만 5xx·499(클라이언트가 먼저 끊음)·503 이 보였습니다. Prometheus 의 backend 수집 대상이 `up=0` 이었기 때문입니다(`4rqg9` 15:21:15~15:22:30, `5s2dc` 15:22:30~15:23:45). backend 의 `/metrics` 도 동기 함수(`def metrics()`)라 `/health` 와 같은 이유로 응답하지 못했고, 그 사이 쌓인 카운터는 프로세스가 강제 종료되며 사라졌습니다. 그래서 **장애를 판단할 때는 앱 밖(Traefik)에서 잰 지표**를 봐야 하며, 개선 후보 1번을 `/metrics` 에도 적용하는 것이 좋습니다. (차트 기본 규칙 `TargetDown` 이 pending 이었던 것도 이 때문입니다.)
- 대시보드의 Pod 재시작 패널에서 `4rqg9` 가 15:22:30~15:23:00, `5s2dc` 가 15:23:30~15:24:00 에 1회씩 오른 것이 보이고, 준비된 backend 수가 그 사이 1 로 내려갔습니다.

## 대시보드 캡처 (Grafana `cs-weekly-ops`)

패널은 5분 평균(`rate[5m]`)이라 짧은 변화가 완만하게 보입니다(위 "Grafana 대시보드를 볼 때 주의").

**load (15:08 ~ 15:13)** — 요청률이 오르는 동안 5xx 0, 응답 시간 변화 없음, 워커 노드 CPU 약 8~9% → 19~22%

![load 서비스 상태](images/2026-12-16-loadtest/load-service.png)
![load 자원](images/2026-12-16-loadtest/load-resources.png)

**stress (15:18 ~ 15:25)** — 준비된 backend 가 1 로 내려감, Traefik 499·500·503 증가, 응답 시간 p99 상승

![stress 서비스 상태](images/2026-12-16-loadtest/stress-service.png)

5xx 비율: Traefik(노랑)만 오르고 backend(초록)는 0 — 앱 지표 수집 공백

![stress 5xx 비율](images/2026-12-16-loadtest/stress-5xx.png)

Pod 재시작: `4rqg9` 15:22:30 ~ 15:23:00, `5s2dc` 15:23:30 ~ 15:24:00 에 1회씩

![stress Pod 재시작](images/2026-12-16-loadtest/stress-pod-restart.png)

노드 CPU(5분 평균, 1분 rate 최고값은 위 자원 사용 표)와 노드 메모리(변화 거의 없음)

![stress 노드 CPU](images/2026-12-16-loadtest/stress-node-cpu.png)
![stress 노드 메모리](images/2026-12-16-loadtest/stress-node-memory.png)

## 개선 후보 (기능 동결 이후라 적용하지 않음)

| # | 내용 | 담당 | 기대 효과 |
|---|---|---|---|
| 1 | ✅ (johnbae7/cs-weekly#17, 아래 "수정 후 재확인") `/health`·`/metrics` 를 `async def` 로 변경 (DB 를 쓰지 않으므로 스레드 풀 밖에서 실행) | 풀스택 | 과부하가 liveness 실패·강제 재시작으로 번지는 연쇄 차단, 장애 중에도 앱 지표 수집 |
| 2 | `pool_timeout` 단축(빨리 실패), `pool_size`·`max_overflow` 를 DB `max_connections` 기준으로 지정 | 풀스택·인프라 | 30초 대기 대신 즉시 오류, 연결 수 예측 가능 |
| 3 | uvicorn `--limit-concurrency` 로 동시 처리 상한 | 풀스택·인프라 | 한계를 넘는 요청은 503 으로 즉시 거절 |
| 4 | 재시작 감지 알림 `increase(kube_pod_container_status_restarts_total{namespace="cs-weekly"}[10m]) > 0` 또는 5xx 규칙 `for` 단축 | 인프라 | 짧은 장애도 알림. 알림 빈도와 균형 필요 |
| 5 | ~~replicas 1 vs 2 에서 같은 부하 비교~~ 완료 (아래 절) | 인프라 | Replica 설정에 따른 성능 변화 분석 |

## replicas 1 vs 2 비교 (15:48 ~ 16:11)

같은 시나리오(`SCENARIO=ramp`: 1분마다 초당 반복 5회씩 증가, 각 단계 1분 유지)로 backend replicas 만 바꿔 측정했습니다. replicas 변경은 Argo CD selfHeal 때문에 PR 로 했습니다(#29 → 1, #30 → 2).

| | replicas 2 (15:48:59~) | replicas 1 (16:06:40~) |
|---|---|---|
| 포화 시작 (사용 VU 가 사전 할당 20개를 넘긴 시점) | **7:38, 초당 약 23회 (약 70 req/s)** | **3:40, 초당 약 13회 (약 40 req/s)** |
| 그 전 구간 | 초당 20회까지 사용 VU 1~9개, 실패 0 | 초당 10회까지 사용 VU 1~3개, 실패 0 |
| 끝 | 9:45 실패율 1% 로 중단 → **backend 2개 재시작** (15:58경) | 3:41 `dropped_iterations` 로 중단 → **재시작 없음** |
| 요청 / 실패 | 21,122 / 213 (1.0%) | 5,450 / 0 |

- **replicas 를 2배로 늘리자 포화 시점의 부하가 약 1.7배(13 → 23회/초)** 가 되었습니다. 2배가 안 되는 이유는 이 데이터로 확정하지 못했습니다. 후보는 같은 DB(맥북, Tailscale 경유)를 함께 쓰는 것과, 노드 CPU 를 Traefik 등과 나눠 쓰는 것입니다.
- 앞의 stress 시험(단계 1분, 유지 없이 상승)에서는 약 30회/초에서 무너졌습니다. ramp 는 단계마다 1분씩 유지해 대기열이 쌓일 시간이 있어 더 낮게 나온 것으로 보입니다(추정).
- replicas 1 동안(16:04:44 ~ 16:11:29, 약 6분 45초)은 backend 이중화가 없었습니다.

**시험 방법에서 배운 점**: 첫 시도(replicas 2)는 p95·실패율 임계값에 `abortOnFail` 을 걸었지만, k6 임계값은 시험 시작부터의 누적값이라 앞 8분의 정상 요청에 묻혀 포화 후 약 1분 30초 뒤에야 멈췄고, 그 사이 Pod 가 다시 재시작되었습니다. 그래서 replicas 1 시험부터는 누적에 묻히지 않는 `dropped_iterations`(보내지 못한 반복 1건)를 중단 조건으로 바꾸고 `maxVUs` 를 30 으로 낮췄습니다. 두 시험의 비교 기준은 같은 신호(사용 VU 가 사전 할당 20개를 넘긴 시점)를 로그에서 읽어 맞췄습니다.

## 수정 후 재확인: `/health`·`/metrics` async (16:29 ~ 16:36)

개선 후보 1번이 앱 PR johnbae7/cs-weekly#17 로 반영되어(이미지 `sha-6a7f965`, 인프라 PR #32, 16:27 배포) 처음과 같은 stress 시나리오로 다시 측정했습니다.

| 항목 | 수정 전 (15:18 ~) | 수정 후 (16:29:05 ~) |
|---|---|---|
| backend 재시작 | 2개 (liveness 실패, exit 137) | **0** ✅ |
| backend 지표 수집 (`up`) | Pod 마다 약 75초 끊김 | **끊김 없음** ✅ |
| 앱이 기록한 5xx (`cs_http_requests_total`) | 데이터 없음 | **기록됨** (최고 약 2.7건/초) ✅ |
| 준비된 backend 0개 | 없음 (최소 1개) | **16:33:00 ~ 16:35:15 (약 2분 15초)** ❌ |
| Traefik 응답 (시험 8분 합계) | 200 8,027 · 499 791 · 500 199 · 503 76 | 200 7,423 · 499 523 · 500 144 · **503 4,655** |
| k6 실패율 | 11.95% | **41.73%** |
| 시험 종료 후 회복 | 약 30초 (재시작된 Pod 가 곧 Ready) | 약 1분 40초 (16:35:15 1개, 16:36:18 2개 Ready) |
| 알림 | 없음 | `CsWeeklyBackendUnavailable` 16:35:30 ~ 16:35:45 firing, 30초(`group_wait`) 안에 해소되어 Discord 전송 0건 |

**수정의 목적(재시작 연쇄 차단, 장애 중 지표 수집)은 달성했지만, 다른 문제가 드러났습니다.** Pod 가 재시작되지 않는 대신 **readiness(`/health/ready`) 가 두 Pod 에서 동시에 실패**해 준비된 backend 가 0 이 되었고, 그동안 Traefik 이 모든 API 요청에 503 을 돌려주었습니다. `/health/ready` 는 DB 를 확인하므로 일부러 동기 함수로 남겨 두었고(PR #17), 그래서 스레드 풀이 막히면 함께 응답하지 못합니다.

시험 직후 DB 에서 **`idle in transaction` 세션 15개**가 1~2분 동안 남아 있었습니다(쿼리는 대부분 `SELECT users...`, 즉 인증 단계의 사용자 조회). 커넥션 풀 크기(15)와 같은 수입니다. 다음과 같은 **스레드 풀 고갈(threadpool starvation)** 으로 추정합니다(세션 상태로 확인한 것은 "연결을 쥐고 아무 쿼리도 보내지 않는 요청이 15개"까지이고, 아래 순서는 FastAPI 실행 방식에서 나온 추정입니다).

1. FastAPI 는 동기 의존성(DB 세션 생성·사용자 조회)과 동기 엔드포인트를 **각각 따로** 스레드 풀에 넣습니다.
2. 요청 15개가 의존성 단계에서 DB 연결을 얻어 사용자 조회까지 마친 뒤, 엔드포인트를 실행할 빈 스레드를 기다립니다(연결은 쥔 채, `idle in transaction`).
3. 나머지 스레드는 다른 요청들이 차지하고 DB 연결을 기다립니다(최대 30초). 연결은 2번의 요청들이 쥐고 있어 풀리지 않습니다.
4. 대기 시간이 끝나 스레드가 하나씩 풀릴 때까지 처리가 거의 멈추고, readiness 도 스레드를 얻지 못해 실패합니다. 부하가 끝난 뒤에도 쌓인 요청이 빠질 때까지(약 1~2분) 이어집니다.

수정 전에는 liveness 실패로 인한 **재시작이 우연히 이 막힘을 끊어 주는 역할**을 해서 회복이 더 빨랐던 것으로 보입니다.

### 다음 개선 후보 (발표 뒤 검토)

| # | 내용 | 담당 | 기대 효과 |
|---|---|---|---|
| 6 | DB 풀 크기를 스레드 수 이상으로(또는 스레드 수를 풀 크기 이하로) 맞추고 `pool_timeout` 단축 | 풀스택 | 연결을 쥔 채 스레드를 기다리는 막힘 해소, 빨리 실패 |
| 7 | 의존성·엔드포인트가 같은 스레드에서 실행되도록 구조 정리(예: 동기 엔드포인트 안에서 세션 생성) | 풀스택 | 2번 단계 자체 제거 |
| 8 | ✅ (PR #35·#36, 아래 "요청 수 제한 적용 뒤 재확인") Traefik 에서 `/api` 전체 요청 수 제한(rateLimit) | 인프라 | backend 가 감당할 수 있는 양(측정값 약 70 req/s)을 넘는 요청은 입구에서 429 로 거절해 backend 를 보호 |
| 9 | 준비된 backend 0개 알림의 `for` 와 `group_wait` 재검토 | 인프라 | 이번처럼 2분 남짓한 전체 중단도 알림 |

## 요청 수 제한 적용 뒤 재확인 (16:51 ~ 16:56)

개선 후보 8번을 팀 확인 후 적용했습니다(인프라 PR #35, #36). Traefik `rateLimit` 미들웨어를 `/api` 에 붙여 **초당 평균 50, 순간 허용량(burst) 50, 호스트 전체 합계**(`sourceCriterion.requestHost: true`)로 셉니다. 화면(`/`)은 제한하지 않습니다.

- burst 는 처음 100 이었으나 리뷰 의견에 따라 50 으로 낮췄습니다. 100 이면 Pod 당 동시 요청이 약 50개로 Pod 당 스레드(40개)를 넘을 수 있기 때문입니다(계산에 따른 판단).
- 한도를 넘은 요청은 즉시 `429` 와 `Retry-After: 1` 헤더를 받습니다(직접 확인. 공식 문서에는 응답 형식이 나와 있지 않음).

같은 stress 시나리오 세 번의 비교:

| 항목 | ① 처음 (15:18) | ② `/health` async 뒤 (16:29) | ③ 요청 제한 뒤 (16:51) |
|---|---|---|---|
| backend 재시작 | 2 | 0 | **0** |
| 준비된 backend 최소 | 1 | 0 (약 2분 15초) | **2** |
| Traefik 응답 (시험 구간 합계) | 200 8,027 · 499 791 · 500 199 · 503 76 | 200 7,423 · 499 523 · 500 144 · 503 4,655 | **200 12,077 · 429 7,491** (5xx · 499 0) |
| 통과한 요청 응답 시간 | p95 674ms, 최대 31초 | p95 675ms, 최대 31초 | **p95 278ms, 최대 0.7초** |
| 60초 시간 초과 | 716 | 490 | **0** |
| k6 가 보내지 못한 반복 | 3,302 | 2,171 | **0** |

- **정상 처리량이 늘었습니다**(200 응답 8,027 → 12,077). 한도를 넘는 요청을 입구에서 바로 거절하니 backend 가 막히지 않고 받은 요청을 계속 빠르게 처리했습니다. 200 응답 속도는 최고 약 51건/초로 설정값과 맞습니다.
- k6 실패율 39% 는 **모두 429** 입니다. 이 시험에서 429 는 보호 장치가 동작했다는 뜻입니다.
- 앱 화면은 429 를 받으면 안내 문구를 보여 주며, 로그인 화면으로 보내지 않습니다(풀스택 확인).
- 남은 한계: 제한값 50 은 이번 조회 API 기준 측정에서 정한 값입니다. 업로드·보고서 생성처럼 무거운 요청이 섞이면 실제 한계가 더 낮을 수 있습니다. 근본 개선(후보 6·7, 풀·스레드 구조)은 발표 뒤 검토합니다.

### 개선 전후 비교 캡처 (Grafana, 2026-12-28 캡처)

운영을 종료하기 전에 12/16 지표를 다시 조회해 찍었습니다. 5xx 비율과 요청량은 5분 평균(`rate[5m]`)이라 실제보다 완만하고 늦게 보입니다.

**준비된 backend Pod 수 (15:00 ~ 17:10)** — ① 15:18 시험에서 1개, ② 16:29 시험에서 0개까지 줄었고, ③ 요청 제한 뒤(16:51)에는 2개를 유지했습니다. 15:58경에 1개로 준 것은 replicas 2 ramp 시험 중 재시작이고, 16:05 ~ 16:11의 1개는 장애가 아니라 replicas 1 비교 시험입니다.

![준비된 backend Pod 수, 시험 전체](images/2026-12-16-loadtest/compare-ready-pods.png)

**5xx 비율 (15:00 ~ 17:10)** — 세로축은 비율입니다(0.8 = 80%). ③ 요청 제한 뒤에는 0입니다. 15:25경과 16:02경에 backend(초록) 선이 0인 것은 앱 지표를 수집하지 못한 관측 공백입니다. Traefik(노랑)이 실제 상황을 보여 줍니다.

![5xx 비율, 시험 전체](images/2026-12-16-loadtest/compare-5xx.png)

**③ 요청 제한 뒤 상태 코드별 요청량 (16:48 ~ 17:02)** — 두 선 모두 초록색입니다. 최고 약 40인 선이 200, 약 27인 선이 429입니다. 500·503은 0입니다.

![요청 제한 뒤 상태 코드별 요청량](images/2026-12-16-loadtest/ratelimit-requests.png)

## 시험 계정

- `k6-test`(id 6)를 회원가입 후 **DB 에서 직접 승인**했습니다 (2026-12-16 15:05 KST, `status=ACTIVE, role=recipient, recipient_group=cs`, `approved_by` 비움).
  - 앱 승인 기능을 쓰지 않았으므로 보안 이벤트에 `user_approve` 기록이 없습니다.
  - 수신자 목록(`recipients`)에 넣지 않았으므로 보고서 알림 메일을 받지 않습니다.
- 승인 전 시험 실행으로 보고서 목록 403 이 1건 보안 이벤트(BLOCKED)로 남았습니다 (15:04 KST, 사용자 `k6-test`).
- 계정은 발표 뒤 온프레미스 DB 를 정리할 때([운영 문서](../operations.md) 9절 7번) DB 와 함께 사라집니다. 그 전에 더 쓰지 않으면 앱의 사용자 관리에서 정지합니다. 로컬 `~/.config/cs-weekly/k6.env` 도 함께 지웁니다.

## 재현 방법

```bash
# 계정 정보는 저장소 밖 파일에 (chmod 600)
#   ~/.config/cs-weekly/k6.env
#   K6_EMAIL=...
#   K6_PASSWORD=...
set -a && source ~/.config/cs-weekly/k6.env && set +a
k6 run -e SCENARIO=smoke  loadtest/read-api.js   # 스크립트 확인
k6 run -e SCENARIO=load   loadtest/read-api.js   # 평균 부하
k6 run -e SCENARIO=stress loadtest/read-api.js   # 한계 찾기 (서비스 영향 있음, 팀 공지 후)
k6 run -e SCENARIO=ramp   loadtest/read-api.js   # 비교용, 포화가 시작되면 스스로 멈춤

# 시험 뒤 확인
export KUBECONFIG=~/.kube/cs-weekly.conf
kubectl -n cs-weekly get pods -o wide
kubectl -n cs-weekly logs <backend Pod> --previous | grep -c "QueuePool limit"
kubectl -n cs-weekly get events --sort-by=.lastTimestamp | tail -20
```

stress 는 운영 서비스를 실제로 멈추게 할 수 있습니다. 실행 전 팀 채널에 공지합니다.
