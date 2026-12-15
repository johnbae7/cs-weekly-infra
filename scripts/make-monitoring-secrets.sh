#!/bin/bash
# 모니터링 Secret 만들기/갱신: alertmanager-discord (Alertmanager 가 Discord 웹훅 URL 을 파일로 읽음)
#
# 값의 출처: Parameter Store /cs-weekly/prod/DISCORD_WEBHOOK_URL (SecureString)
# 값은 화면·명령 기록·프로세스 목록에 남기지 않습니다(임시 파일 600, 끝나면 삭제). 출력은 키 이름뿐입니다.
# Alertmanager 는 Secret 파일이 바뀌면 다시 읽으므로 재시작은 필요 없습니다(반영까지 1~2분).
#
# 사용법 (aws login + 클러스터 터널 열린 상태):
#   KUBECONFIG=~/.kube/cs-weekly.conf bash scripts/make-monitoring-secrets.sh
set -euo pipefail

NS="${NS:-monitoring}"
PARAM="/cs-weekly/prod/DISCORD_WEBHOOK_URL"

aws sts get-caller-identity >/dev/null || { echo "aws login 이 필요합니다" >&2; exit 1; }
kubectl get ns "$NS" >/dev/null || { echo "클러스터에 접속할 수 없거나 $NS 네임스페이스가 없습니다" >&2; exit 1; }

TMP="$(mktemp -d)"; chmod 700 "$TMP"; trap 'rm -rf "$TMP"' EXIT
umask 077
aws ssm get-parameter --name "$PARAM" --with-decryption --query Parameter.Value --output text > "$TMP/webhook-url"
[ -s "$TMP/webhook-url" ] || { echo "Parameter Store $PARAM 가 비어 있습니다" >&2; exit 1; }
# 끝의 줄바꿈 제거(URL 에 섞이면 요청이 실패함)
printf '%s' "$(cat "$TMP/webhook-url")" > "$TMP/url" && mv "$TMP/url" "$TMP/webhook-url"
grep -qE '^https://(discord|discordapp)\.com/api/webhooks/' "$TMP/webhook-url" \
  || { echo "Discord 웹훅 URL 형식이 아닙니다(https://discord.com/api/webhooks/...)" >&2; exit 1; }

kubectl -n "$NS" create secret generic alertmanager-discord --from-file=webhook-url="$TMP/webhook-url" \
  --dry-run=client -o yaml | kubectl apply -f - >/dev/null
echo "Secret $NS/alertmanager-discord: webhook-url"
