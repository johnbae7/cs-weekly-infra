#!/bin/bash
# 장애 재현 기록: 10초마다 서비스 응답·backend 준비 Pod·알림 상태를 한 줄씩 기록 (보고서용 타임라인)
#
# 화면(/) 기대 200, API(/api/reports) 기대 401(로그인 없음). DB 가 끊기면 API 는 503 이 됨
# 알림 상태: Prometheus 의 CsWeeklyBackendUnavailable (inactive → pending → firing)
#
# 사용법 (SSM 터널 열린 상태): KUBECONFIG=~/.kube/cs-weekly.conf bash scripts/record-incident.sh [기록 초, 기본 600]
set -u
DUR="${1:-600}"
URL="${URL:-https://cs.1pk.kr}"
ALERT="${ALERT:-CsWeeklyBackendUnavailable}"
P="/api/v1/namespaces/monitoring/services/monitoring-kube-prometheus-prometheus:9090/proxy"
end=$(( $(date +%s) + DUR ))

echo "시각      화면 API  backend준비  알림($ALERT)"
while [ "$(date +%s)" -lt "$end" ]; do
  a=$(curl -s -o /dev/null -m 5 -w '%{http_code}' "$URL/")
  b=$(curl -s -o /dev/null -m 5 -w '%{http_code}' "$URL/api/reports")
  r=$(kubectl -n cs-weekly get deploy backend -o jsonpath='{.status.readyReplicas}' 2>/dev/null); r=${r:-0}
  s=$(kubectl get --raw "$P/api/v1/rules?type=alert" 2>/dev/null | python3 -I -c "
import json,sys
for g in json.load(sys.stdin)['data']['groups']:
    for x in g['rules']:
        if x['name']=='$ALERT': print(x['state'])" 2>/dev/null)
  printf "%s  %s  %s  %s/2         %s\n" "$(date +%H:%M:%S)" "$a" "$b" "$r" "${s:-?}"
  sleep 10
done
