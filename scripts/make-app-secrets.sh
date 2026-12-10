#!/bin/bash
# 앱 Secret 2개 만들기/갱신: cs-weekly-server(서버 Pod), cs-weekly-migration(마이그레이션 Job·CronJob)
#
# 값의 출처
#   - DB 비밀번호: DB 장비의 onprem-db/.env (CS_OWNER_PASSWORD, CS_APP_PASSWORD)
#   - Parameter Store(/cs-weekly/prod/...): SMTP_USER, SMTP_PASSWORD, ANTHROPIC_API_KEY, GEMINI_API_KEY
#   - JWT_SECRET, SESSION_SECRET: Parameter Store 에 없으면 무작위로 만들어 저장(다시 실행해도 같은 값 → 로그인 유지)
#
# 값은 화면·명령 기록·프로세스 목록에 남기지 않습니다(임시 파일 600, 끝나면 삭제). 출력은 키 이름뿐입니다.
#
# 사용법 (DB 장비에서, aws login + 클러스터 터널 열린 상태):
#   KUBECONFIG=~/.kube/cs-weekly.conf bash scripts/make-app-secrets.sh [DB tailnet 주소]
set -euo pipefail

DB_HOST="${1:-100.107.246.47}"
NS="${NS:-cs-weekly}"
PREFIX="/cs-weekly/prod"
ENV_FILE="$(cd "$(dirname "$0")/.." && pwd)/onprem-db/.env"

[ -f "$ENV_FILE" ] || { echo "없음: $ENV_FILE (DB 장비에서 실행하세요)" >&2; exit 1; }
aws sts get-caller-identity >/dev/null || { echo "aws login 이 필요합니다" >&2; exit 1; }
kubectl get ns >/dev/null || { echo "클러스터에 접속할 수 없습니다(SSM 터널·KUBECONFIG 확인)" >&2; exit 1; }

# Parameter Store 값 읽기(없으면 빈 값)
getp() { aws ssm get-parameter --name "$PREFIX/$1" --with-decryption --query Parameter.Value --output text 2>/dev/null || true; }

# 없으면 만들어 저장하고 그 값을 씀
ensure_random() {
  local v; v="$(getp "$1")"
  if [ -z "$v" ]; then
    v="$(openssl rand -hex 32)"
    aws ssm put-parameter --name "$PREFIX/$1" --type SecureString --value "$v" >/dev/null
    echo "  Parameter Store 에 $PREFIX/$1 새로 만듦" >&2
  fi
  printf '%s' "$v"
}

# DB 비밀번호 (.env 를 셸로 실행하지 않고 해당 줄만 읽음)
envval() { grep -E "^$1=" "$ENV_FILE" | head -1 | cut -d= -f2-; }
APP_PW="$(envval CS_APP_PASSWORD)"; OWNER_PW="$(envval CS_OWNER_PASSWORD)"
[ -n "$APP_PW" ] && [ -n "$OWNER_PW" ] || { echo "onprem-db/.env 에 DB 비밀번호가 없습니다" >&2; exit 1; }

SMTP_USER="$(getp SMTP_USER)"; SMTP_PASSWORD="$(getp SMTP_PASSWORD)"
ANTHROPIC_API_KEY="$(getp ANTHROPIC_API_KEY)"; GEMINI_API_KEY="$(getp GEMINI_API_KEY)"
JWT_SECRET="$(ensure_random JWT_SECRET)"; SESSION_SECRET="$(ensure_random SESSION_SECRET)"

TMP="$(mktemp -d)"; chmod 700 "$TMP"; trap 'rm -rf "$TMP"' EXIT
umask 077

# 서버 Pod용 (hex 비밀번호라 URL 인코딩 불필요)
cat > "$TMP/server.env" <<EOF
DATABASE_URL=postgresql+psycopg://cs_app:${APP_PW}@${DB_HOST}:5432/cs_weekly?sslmode=require
JWT_SECRET=${JWT_SECRET}
SESSION_SECRET=${SESSION_SECRET}
ANTHROPIC_API_KEY=${ANTHROPIC_API_KEY}
GEMINI_API_KEY=${GEMINI_API_KEY}
SMTP_USER=${SMTP_USER}
SMTP_PASSWORD=${SMTP_PASSWORD}
MAIL_FROM=${SMTP_USER}
EOF

# 마이그레이션 Job·CronJob 전용 (서버 Pod 에는 넣지 않음)
cat > "$TMP/migration.env" <<EOF
MIGRATION_DATABASE_URL=postgresql+psycopg://cs_owner:${OWNER_PW}@${DB_HOST}:5432/cs_weekly?sslmode=require
EOF

kubectl get ns "$NS" >/dev/null 2>&1 || kubectl create ns "$NS" >/dev/null
for name in server migration; do
  kubectl -n "$NS" create secret generic "cs-weekly-$name" --from-env-file="$TMP/$name.env" \
    --dry-run=client -o yaml | kubectl apply -f - >/dev/null
  echo "Secret $NS/cs-weekly-$name: $(cut -d= -f1 "$TMP/$name.env" | paste -sd, -)"
done

# 비어 있는 값 알림(값 자체는 출력하지 않음)
# GEMINI_API_KEY 는 쓰지 않음(앱 담당 12/8)이라 비어 있어도 알리지 않음
for k in SMTP_USER SMTP_PASSWORD ANTHROPIC_API_KEY; do
  [ -n "${!k}" ] || echo "  주의: $k 가 비어 있습니다(Parameter Store $PREFIX/$k 없음)" >&2
done
