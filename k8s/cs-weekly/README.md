# CS 위클리 앱 배포 (Helm 차트)

backend·frontend를 클러스터에 배포하는 차트입니다. 앱과 맞춘 값은 앱 저장소 `docs/contract.md`가 기준입니다.
12/16 전에 Argo CD로 옮기면 이 차트를 그대로 씁니다(`docs/operations.md` 6절).

## 1. 무엇이 만들어지나

| 리소스 | 내용 |
|---|---|
| ConfigMap `cs-weekly-config` | 비밀값이 아닌 설정(`values.yaml`의 `config`). 운영 필수값 `API_DOCS_ENABLED=false`, `MAIL_PROVIDER=smtp`, `SHOW_PII_IN_RAW_ROWS=false` 포함 |
| Deployment `backend` ×2 | 포트 8000, 비루트(10001), 서로 다른 워커에 분산. 시작·생존 확인 `/health`, 준비 확인 `/health/ready`(DB 연결). 종료 대기 30초(preStop 5초 + uvicorn 20초) |
| Deployment `frontend` ×2 | 포트 8080, 비루트(101) |
| Service ×2 | ClusterIP. backend의 `/metrics`는 이 Service로 클러스터 안에서만 |
| PodDisruptionBudget ×2 | 노드 점검(drain) 때 최소 1개 유지 |
| Ingress `cs-weekly` | `/api` → backend, `/` → frontend. 업로드 최대 10MB(Traefik buffering). 호스트 `cs.1pk.kr`만 받음(IP 접속은 404). `tls.redirect`가 켜지면 80에서는 https로 이동만 함 |
| Ingress `cs-weekly-tls`, `cs-weekly-auth-tls` | 443(websecure). 같은 경로를 인증서 Secret `cs-weekly-tls`로 TLS 종료. HSTS 헤더(`tls.hstsMaxAge`) |
| Certificate `cs-weekly` | cert-manager가 Let's Encrypt(HTTP-01)에서 `cs.1pk.kr` 인증서를 받아 Secret `cs-weekly-tls`에 저장·자동 갱신(`k8s/cert-manager/README.md`) |
| Ingress `cs-weekly-auth` | `/api/auth/login`(2단계 인증 코드 포함), `/signup`, `/password/forgot`에 **IP별 요청 제한**을 추가(분당 평균 20, 순간 10). 앱 제한과 이중 |
| NetworkPolicy `block-imds` | 이 네임스페이스 Pod는 노드 메타데이터(169.254.169.254)에 접근 불가 → 노드 IAM 권한을 얻지 못함 |
| Job `db-migrate` (Helm hook) | 설치·업그레이드 **전에** `alembic upgrade head` → `apply_roles`. 실패하면 배포 중단 |
| CronJob `purge-pii` | 평일 10시(Asia/Seoul) `purge_pii --apply`. 접수일시 30일이 지난 상담 행의 개인정보 정리(되돌릴 수 없음). 2026-12-15 켬(백업 → `--apply` 없이 건수 확인 → 첫 실행은 `kubectl create job --from=cronjob/purge-pii`로 지켜보며) |

비밀값은 차트에 없습니다. 미리 만든 Secret 2개를 이름으로 씁니다.

| Secret | 키 | 쓰는 곳 |
|---|---|---|
| `cs-weekly-server` | `DATABASE_URL`(cs_app, `sslmode=require`), `JWT_SECRET`, `SESSION_SECRET`, `ANTHROPIC_API_KEY`, `GEMINI_API_KEY`, `SMTP_USER`, `SMTP_PASSWORD`, `MAIL_FROM` | backend 서버 |
| `cs-weekly-migration` | `MIGRATION_DATABASE_URL`(cs_owner, `sslmode=require`) | 마이그레이션 Job, purge-pii CronJob만 |

## 2. 처음 배포

**2026-12-15부터 이 차트는 Argo CD가 배포합니다**(`k8s/argocd/README.md`). 아래 `helm` 명령은 클러스터를 새로 만들 때의 기록이며, 지금 클러스터의 cs-weekly에는 `helm upgrade`·`helm rollback`을 쓰지 않습니다.
새 클러스터라면 1) Secret을 만든 뒤 Argo CD Application을 등록하면 됩니다.

준비: 클러스터 켜짐(DB 장비 Tailscale 먼저), SSM 터널, `aws login`, Parameter Store에 SMTP·LLM 값

```bash
export KUBECONFIG=~/.kube/cs-weekly.conf

# 1) Secret 2개 (값은 출력되지 않음, 키 이름만 나옴)
bash scripts/make-app-secrets.sh

# 2) 클러스터 API로 미리 검사
helm template cs-weekly k8s/cs-weekly -n cs-weekly | kubectl apply -n cs-weekly --dry-run=server -f -

# 3) 설치 (마이그레이션 Job → 나머지 순서)
helm upgrade --install cs-weekly k8s/cs-weekly -n cs-weekly --wait --timeout 5m
kubectl -n cs-weekly get pods -o wide
```

## 3. 배포 뒤 확인

```bash
URL=https://cs.1pk.kr
# http 는 https 로 이동: 302 -> https://cs.1pk.kr/
curl -s -o /dev/null -w "%{http_code} -> %{redirect_url}\n" http://cs.1pk.kr/
# 화면: 200 (-k 없이 200 이면 신뢰되는 인증서)
curl -s -o /dev/null -w "%{http_code}\n" $URL/
# API: 로그인 없이 부르면 401 → backend 까지 연결됨
curl -s -o /dev/null -w "%{http_code}\n" $URL/api/reports
# HSTS 헤더
curl -sI $URL/ | grep -i strict-transport
# /metrics·/docs·/health: 외부에서는 backend 로 가지 않고 frontend 화면(HTML)이 와야 함
for p in metrics docs health; do echo "$p: $(curl -s $URL/$p | head -c 40)"; done

# 클러스터 안에서 backend 직접: /docs 는 404(API_DOCS_ENABLED=false), /metrics 는 지표가 나와야 함
kubectl -n cs-weekly run curl --rm -i --restart=Never --image=curlimages/curl -- \
  sh -c 'curl -s -o /dev/null -w "docs %{http_code}\n" http://backend:8000/docs; curl -s http://backend:8000/metrics | head -3'
```

그다음 로그인·가입을 해 보고 `security_events.ip`에 실제 접속 IP가 찍히는지 확인합니다(`docs/operations.md` 5절에 결과 추가).

## 4. 새 버전 배포·롤백

**배포 전 확인: 진행 중인 보고서가 없을 때 배포합니다.** 보고서 생성과 메일 발송(게시·재전달)은 backend Pod 안의 백그라운드 작업이라, 롤링 업데이트로 Pod가 내려가면 끊깁니다.

```bash
# DB 장비에서 (컨테이너 안 로컬 접속)
docker exec cs-weekly-db psql -U cs_owner -d cs_weekly -c \
  "SELECT status, count(*) FROM reports WHERE status IN ('GENERATING','APPROVED','AUTO_APPROVED') GROUP BY status;"
```

- 결과가 0행이면 배포합니다. 행이 있으면 끝날 때까지 기다립니다(생성은 최대 180초, 발송은 수신자 수에 비례).
- 그래도 끊겼다면: 끊긴 순간 보내던 수신자는 '보내는 중'으로 남고, `REDELIVER_STALE_MINUTES`(기본 10분)가 지나면 팀장이 재전달(API-10)로 남은 수신자에게 이어서 보낼 수 있습니다. 이미 보낸 수신자는 건너뜁니다.

**배포 (Argo CD, 2026-12-15부터)**: `values.yaml`의 `image.tag`를 앱 저장소 main 커밋 SHA(`sha-<커밋>`)로 바꾸는 PR을 머지합니다. Argo CD가 최대 약 3분 안에 감지해 PreSync 훅(ConfigMap, `db-migrate` Job) → 롤링 업데이트 순서로 반영합니다.

```bash
# 반영 확인
kubectl -n argocd get application cs-weekly          # Synced / Healthy
kubectl -n cs-weekly get deploy backend -o jsonpath='{.spec.template.spec.containers[0].image}'
```

**롤백**: 태그를 바꾼 머지 커밋을 되돌리는 PR(`git revert -m 1 <머지 커밋>`)을 만들어 머지합니다. 배포와 같은 경로로 이전 태그가 반영되고, 롤백도 PR로 기록이 남습니다.

- 새 마이그레이션(예: 0010)이 있으면 배포 전에 `onprem-db/backup.sh`로 백업합니다. 마이그레이션은 `db-migrate` Job이 배포 전에 적용합니다.
- 마이그레이션은 되돌리지 않습니다(태그를 되돌려도 앱만 되돌아감). 되돌려야 하면 백업에서 복원합니다.

## 5. 정할 것

- (해결 12/8) `CLAUDE_MODEL=claude-opus-5-5`, Gemini 는 쓰지 않음(`GEMINI_MODEL` 비움 → 건너뜀).
- 요청 제한 값(분당 20)은 시연 중 막히지 않는지 보고 조정합니다.
