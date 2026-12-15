# 장애 재현: 온프레미스 DB 중단 (2026-12-15)

필수 구현 ③(장애 재현·자동 복구 1건 이상) 기록입니다. 시험 전 팀에 공지했습니다.

## 요약

| 항목 | 결과 (2차) |
|---|---|
| 장애 | DB 장비(맥북)의 PostgreSQL 컨테이너 중지 (`docker stop cs-weekly-db`) |
| 영향 | API 약 3분 35초 응답 불가(500 → 503). **화면(frontend)은 영향 없음**(계속 200) |
| 감지 | 약 30초 (backend readiness 3회 실패 → 준비 Pod 0/2) |
| 알림 | 장애 후 3분 22초에 Discord `[발생] CsWeeklyBackendUnavailable`(critical) |
| 조치 | DB 컨테이너 재시작 |
| 복구 | 조치 후 **12초**. backend Pod 재시작·재배포 없이 readiness 회복만으로 돌아옴 |
| 함께 울린 알림 | `CsWeeklyIngress5xxHigh`(warning): 입구(Traefik) 5xx 비율이 5분 넘게 5% 초과 |

## 구성 (관련 부분)

```
backend Pod ×2 ── readinessProbe /health/ready (DB 연결 확인, 10초 간격, 3회 실패 시 NotReady)
   └─ Tailscale ── 맥북 PostgreSQL(Docker)
Prometheus: kube_deployment_status_replicas_available{deployment="backend"} == 0 이 2분 → CsWeeklyBackendUnavailable(critical)
            입구 5xx 비율 > 5% 가 5분 → CsWeeklyIngress5xxHigh(warning)
Alertmanager: 30초 모아 전송(group_wait), 같은 묶음 재전송 5분(group_interval) → Discord
```

## 타임라인 (2차, KST)

`scripts/record-incident.sh` 로 10초마다 기록(화면 `/` 기대 200, API `/api/reports` 기대 401).

| 시각 | 화면 | API | backend 준비 | 알림 | 일 |
|---|---|---|---|---|---|
| 14:35:02 | 200 | 401 | 2/2 | inactive | 정상 |
| **14:35:04** | | | | | **DB 컨테이너 중지** |
| 14:35:13 | 200 | 500 | 2/2 | inactive | Pod 는 아직 준비 상태, 앱이 DB 연결 실패를 500 으로 응답 |
| 14:35:33 | 200 | 503 | 0/2 | inactive | readiness 실패 → 라우팅에서 빠짐, 입구가 503 |
| 14:36:04 | 200 | 503 | 0/2 | pending | 알림 조건 충족(2분 대기 시작) |
| 14:37:58 | 200 | 503 | 0/2 | firing | 알림 발생 |
| **14:38:26** | | | | | **Discord `[발생]` 전송 확인**(Alertmanager 전송 수 3 → 4) |
| **14:38:27** | | | | | **DB 컨테이너 재시작**(14:38:38 healthy) |
| 14:38:39 | 200 | 401 | 2/2 | firing | **복구** |
| 14:39:00 | 200 | 401 | 2/2 | inactive | 알림 해제 |
| 14:43:25 | | | | | Discord `[해결]` 전송(묶음 재전송 간격 5분) |

`CsWeeklyIngress5xxHigh` 는 1차 시험(14:28~14:32)의 503 으로 14:29:52 조건 충족 → 14:34:52 발생 → 14:35:27 Discord 전송, 2차 복구 뒤 해제.

## 1차 시험에서 배운 것

1차(14:28:30 중지)는 알림이 firing 된 지 **10초 뒤** DB 를 다시 켰고, **Discord 로 아무것도 가지 않았습니다.**
Alertmanager 가 30초(`group_wait`) 모아 보내기 전에 알림이 해결되어, 발생을 보낸 적 없는 알림의 해결도 보내지 않았기 때문입니다
(전송 실패 0회, Prometheus → Alertmanager 전달은 정상).
실제 운영에서는 알림을 받은 뒤 조치하므로 문제가 아니지만, **알림 시험은 Discord 전송(Alertmanager `alertmanager_notifications_total`)을 확인한 뒤 복구**합니다.

| | 1차 | 2차 |
|---|---|---|
| DB 중지 → 준비 Pod 0 | 35초 | 29초 |
| 알림 firing | 2분 59초 | 2분 54초 |
| 조치 → 복구 | 11초 | 12초 |
| Discord | 전송 없음(위 이유) | 발생·해결 모두 수신 |

## 판단과 개선 후보

- **감지 30초**: readiness 10초 × 3회. 줄이면 DB 순간 끊김에도 Pod 가 빠짐 → 지금 값 유지
- **알림 대기 2분**: 순간적인 끊김에 울리지 않게 함. 그 대가로 사람이 알기까지 약 3분 → 서비스 중요도에 따라 조정할 값
- **DB 가 노트북 한 대**: 장비가 꺼지면 API 전체가 멈추는 단일 장애 지점(ADR 0001 에서 감수). 이 시험이 그 영향 범위(API 만, 화면은 유지)와 복구 시간을 확인함
- critical 알림을 더 빨리 받으려면 critical 경로만 `group_wait` 를 10초 정도로 줄이는 방법이 있음(미적용)

## 재현 방법

```bash
KUBECONFIG=~/.kube/cs-weekly.conf bash scripts/record-incident.sh 900 > incident.log &   # 기록 시작
docker stop cs-weekly-db                                                                  # DB 장비에서
# Discord [발생] 도착 확인(또는 Alertmanager 전송 수 증가 확인) 뒤
docker start cs-weekly-db
```
