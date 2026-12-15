#!/bin/bash
# 배포(롤링 업데이트) 중 무중단 측정 (k8s/argocd/README.md 6절)
#
# - 0.5초마다 화면(/, 기대 200)과 API(/api/reports, 로그인 없이 기대 401)를 요청해 기대와 다른 응답을 기록
# - 동시에 10초마다 Argo CD 상태와 backend·frontend 이미지 태그를 찍고,
#   기대 태그로 교체가 끝나 Synced/Healthy 가 되면 10초 더 잰 뒤 멈춤 (최대 6분)
# - 끝나면 요청 수, 기대와 다른 응답 수·시각, Pod 배치(노드)를 출력
#
# 사용법 (SSM 터널 열린 상태):
#   KUBECONFIG=~/.kube/cs-weekly.conf bash scripts/measure-rollout.sh <기대 태그> [최소 측정 초]
#   예) 태그 변경 PR 머지 직후:        bash scripts/measure-rollout.sh sha-517b2a3
#   예) 태그는 그대로, 설정만 바뀐 배포: bash scripts/measure-rollout.sh sha-517b2a3 240
#       (Argo CD 가 변경을 감지하는 데 최대 약 3분 걸리므로 최소 측정 시간을 줌)
set -u

want="${1:-}"; min="${2:-0}"
[ -n "$want" ] || { echo "사용법: bash $0 <기대 태그> [최소 측정 초]" >&2; exit 1; }
URL="${URL:-https://cs.1pk.kr}"
NS="${NS:-cs-weekly}"
APP="${APP:-cs-weekly}"

# 시작 전 확인: 클러스터(SSM 터널·KUBECONFIG)와 Argo CD Application 에 접속되는지.
# 안 되면 상태를 못 읽은 채 최대 6분을 기다리게 되므로 바로 멈춤
if ! kubectl -n argocd get application "$APP" >/dev/null 2>&1; then
  echo "클러스터에 접속할 수 없거나 Application $APP 이 없습니다(SSM 터널·KUBECONFIG 확인). 측정을 시작하지 않습니다." >&2
  exit 1
fi

start=$(date +%s)
log=$(mktemp)

probe() {
  while :; do
    t=$(date +%H:%M:%S)
    a=$(curl -s -o /dev/null -m 3 -w '%{http_code}' "$URL/")
    b=$(curl -s -o /dev/null -m 3 -w '%{http_code}' "$URL/api/reports")
    echo "$t $a $b" >> "$log"
    sleep 0.5
  done
}
probe & pid=$!
trap 'kill $pid 2>/dev/null; rm -f "$log"' EXIT

echo "시작 $(date +%H:%M:%S)  기대 태그=$want  최소 측정=${min}초"
for i in $(seq 1 36); do
  if ! app=$(kubectl -n argocd get application "$APP" \
        -o jsonpath='{.status.sync.status}/{.status.health.status} rev={.status.sync.revision}' 2>/dev/null); then
    echo "$(date +%H:%M:%S)  클러스터 접속 끊김(SSM 터널 확인). 요청 측정은 계속합니다"
    sleep 10; continue
  fi
  app=$(echo "$app" | cut -c1-36)
  be=$(kubectl -n "$NS" get deploy backend  -o jsonpath='{.spec.template.spec.containers[0].image}' | sed 's/.*://')
  fe=$(kubectl -n "$NS" get deploy frontend -o jsonpath='{.spec.template.spec.containers[0].image}' | sed 's/.*://')
  printf "%s  %-36s  backend=%s frontend=%s\n" "$(date +%H:%M:%S)" "$app" "$be" "$fe"
  if [ $(( $(date +%s) - start )) -ge "$min" ] && [ "$be" = "$want" ] && [ "$fe" = "$want" ] \
     && echo "$app" | grep -q "Synced/Healthy" \
     && kubectl -n "$NS" rollout status deploy/backend  --timeout=5s >/dev/null 2>&1 \
     && kubectl -n "$NS" rollout status deploy/frontend --timeout=5s >/dev/null 2>&1; then
    echo "교체 완료 $(date +%H:%M:%S) → 10초 더 측정"
    sleep 10
    break
  fi
  sleep 10
done

kill $pid 2>/dev/null; wait $pid 2>/dev/null
total=$(wc -l < "$log" | tr -d ' ')
bad=$(awk '$2!="200" || $3!="401"' "$log")
nbad=$(printf "%s" "$bad" | grep -c .)
echo
echo "== 측정 결과: 요청 쌍 ${total}회, 기대와 다른 응답 ${nbad}회 (화면 기대 200, API 기대 401) =="
[ "$nbad" -gt 0 ] && { echo "시각     화면 API"; echo "$bad"; }
kubectl -n "$NS" get pods -o wide 2>/dev/null || echo "(Pod 목록: 클러스터 접속 끊김)"
