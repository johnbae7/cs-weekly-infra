#!/bin/bash
# 클러스터와 온프레미스 DB 장비를 한 번에 켜고 끄기 (docs/operations.md 2절 순서를 그대로 자동화)
#
#   up      DB 컨테이너 → Tailscale → 잠자기 방지 → 인스턴스 시작 → SSM 터널 → 노드·앱 Ready 대기
#   down    인스턴스 중지 → port-forward·SSM 터널 종료 → 잠자기 방지 해제 → DB 컨테이너 중지 → Tailscale 끊기
#   status  위 항목들의 현재 상태만 출력 (아무것도 바꾸지 않음)
#   tunnel  SSM 터널만 다시 열기 (유휴 60분이 지나 끊겼을 때)
#
# 사용법 (DB 장비에서, aws login 상태):
#   bash scripts/cluster.sh up | down | status | tunnel
#
# - 여러 번 실행해도 됩니다. 이미 켜져(꺼져) 있는 것은 건너뜁니다.
# - 인스턴스는 ID 대신 태그(Project=cs-weekly)로 찾습니다. terraform 으로 다시 만들어도 고칠 필요가 없습니다.
# - 이 스크립트가 띄운 터널·caffeinate 는 PID 파일(STATE_DIR)로 기억했다가 down 에서 그것만 끕니다.
# - DB 컨테이너는 stop 만 합니다(데이터 볼륨은 그대로). `docker compose down -v` 는 하지 않습니다.
# - caffeinate -i 는 유휴 잠자기만 막습니다. 맥북 덮개를 닫으면 잠들어 DB가 끊깁니다(onprem-db/README.md).
set -u

REGION="${AWS_REGION:-ap-northeast-2}"
PROJECT="${PROJECT:-cs-weekly}"
NS="${NS:-cs-weekly}"
URL="${URL:-https://cs.1pk.kr}"
LOCAL_PORT="${LOCAL_PORT:-6443}"
export KUBECONFIG="${KUBECONFIG:-$HOME/.kube/cs-weekly.conf}"
STATE_DIR="${STATE_DIR:-$HOME/.cache/cs-weekly}"
DB_CONTAINER="${DB_CONTAINER:-cs-weekly-db}"
REPO="$(cd "$(dirname "$0")/.." && pwd)"
COMPOSE="$REPO/onprem-db/compose.yaml"

TUNNEL_PID="$STATE_DIR/tunnel.pid"
TUNNEL_LOG="$STATE_DIR/tunnel.log"
CAFF_PID="$STATE_DIR/caffeinate.pid"
mkdir -p "$STATE_DIR"

say()  { printf '\n== %s\n' "$*"; }
ok()   { printf '   ✅ %s\n' "$*"; }
warn() { printf '   ⚠️  %s\n' "$*"; }
die()  { printf '   ❌ %s\n' "$*" >&2; exit 1; }

# 기다리기: wait_for <최대 초> <설명> <명령...>  (5초 간격)
wait_for() {
  local max="$1" what="$2"; shift 2
  local t=0
  until "$@" >/dev/null 2>&1; do
    [ "$t" -ge "$max" ] && { warn "$what: ${max}초 안에 준비되지 않음"; return 1; }
    sleep 5; t=$((t + 5))
  done
  ok "$what (${t}초)"
}

alive() { [ -f "$1" ] && kill -0 "$(cat "$1")" 2>/dev/null; }

# ---------- AWS ----------
instance_ids() {  # instance_ids <상태,...> [Role]
  local filters="Name=tag:Project,Values=$PROJECT Name=instance-state-name,Values=$1"
  [ -n "${2:-}" ] && filters="$filters Name=tag:Role,Values=$2"
  # shellcheck disable=SC2086
  aws ec2 describe-instances --region "$REGION" --filters $filters \
    --query 'Reservations[].Instances[].InstanceId' --output text
}

show_instances() {
  aws ec2 describe-instances --region "$REGION" --filters "Name=tag:Project,Values=$PROJECT" \
    "Name=instance-state-name,Values=pending,running,stopping,stopped" \
    --query 'Reservations[].Instances[].[Tags[?Key==`Name`]|[0].Value,InstanceId,State.Name]' \
    --output text | sort | sed 's/^/   /'
}

check_aws() {
  aws sts get-caller-identity --query Arn --output text >/dev/null 2>&1 \
    || die "AWS 자격 증명이 없습니다. aws login 뒤 다시 실행하세요"
}

# ---------- DB 장비 ----------
db_health() { docker inspect -f '{{.State.Health.Status}}' "$DB_CONTAINER" 2>/dev/null; }
db_healthy() { [ "$(db_health)" = "healthy" ]; }

tailnet_running() {
  tailscale status --json 2>/dev/null | python3 -c 'import json,sys; sys.exit(0 if json.load(sys.stdin)["BackendState"]=="Running" else 1)'
}

# ---------- 터널 ----------
port_open() { nc -z 127.0.0.1 "$LOCAL_PORT" 2>/dev/null; }

open_tunnel() {
  if port_open; then ok "SSM 터널 이미 열려 있음 (127.0.0.1:$LOCAL_PORT)"; return 0; fi
  local cp; cp="$(instance_ids running control-plane)"
  [ -n "$cp" ] || { warn "실행 중인 컨트롤 플레인이 없어 터널을 열지 않음"; return 1; }
  nohup aws ssm start-session --region "$REGION" --target "$cp" \
    --document-name AWS-StartPortForwardingSession \
    --parameters "{\"portNumber\":[\"6443\"],\"localPortNumber\":[\"$LOCAL_PORT\"]}" \
    >"$TUNNEL_LOG" 2>&1 &
  echo $! >"$TUNNEL_PID"
  wait_for 60 "SSM 터널 ($cp → 127.0.0.1:$LOCAL_PORT, 로그 $TUNNEL_LOG)" port_open
}

close_tunnel() {
  if alive "$TUNNEL_PID"; then
    local pid; pid="$(cat "$TUNNEL_PID")"
    pkill -P "$pid" 2>/dev/null   # session-manager-plugin (aws CLI 의 자식)
    kill "$pid" 2>/dev/null
    ok "SSM 터널 종료 (PID $pid)"
  else
    port_open && warn "127.0.0.1:$LOCAL_PORT 는 이 스크립트가 열지 않은 터널입니다. 그 창에서 직접 닫으세요" \
              || ok "SSM 터널 없음"
  fi
  rm -f "$TUNNEL_PID"
}

# ---------- 명령 ----------
cmd_up() {
  check_aws

  say "1) DB 컨테이너"
  if ! docker info >/dev/null 2>&1; then
    open -a Docker 2>/dev/null || die "Docker 를 켤 수 없습니다"
    wait_for 120 "Docker 시작" docker info || die "Docker 가 시작되지 않았습니다"
  fi
  db_healthy && ok "$DB_CONTAINER 이미 healthy" || {
    docker compose -f "$COMPOSE" up -d >/dev/null || die "docker compose up 실패 (onprem-db/.env 확인)"
    wait_for 90 "$DB_CONTAINER healthy" db_healthy || die "DB 가 healthy 가 아닙니다. 인스턴스를 켜지 않습니다"
  }

  say "2) Tailscale"
  if tailnet_running; then ok "이미 연결됨"; else
    tailscale up >/dev/null 2>&1 || { open -a Tailscale 2>/dev/null; sleep 3; tailscale up >/dev/null 2>&1; }
    wait_for 60 "Tailscale 연결" tailnet_running || die "Tailscale 이 연결되지 않았습니다. 인스턴스를 켜지 않습니다"
  fi
  tailscale serve status 2>/dev/null | grep -q 5432 && ok "tailscale serve 5432 → 127.0.0.1:5432" \
    || warn "tailscale serve 5432 가 없습니다: tailscale serve --bg --tcp 5432 tcp://127.0.0.1:5432"

  say "3) 잠자기 방지 (caffeinate -i)"
  if alive "$CAFF_PID"; then ok "이미 켜짐 (PID $(cat "$CAFF_PID"))"; else
    nohup caffeinate -i >/dev/null 2>&1 &
    echo $! >"$CAFF_PID"; ok "켬 (PID $!). 덮개를 닫으면 잠듭니다"
  fi

  say "4) 인스턴스 시작"
  local stopped; stopped="$(instance_ids stopped)"
  if [ -n "$stopped" ]; then
    # shellcheck disable=SC2086
    aws ec2 start-instances --region "$REGION" --instance-ids $stopped >/dev/null || die "start-instances 실패"
  fi
  local all; all="$(instance_ids pending,running)"
  [ -n "$all" ] || die "켤 인스턴스가 없습니다 (태그 Project=$PROJECT)"
  # shellcheck disable=SC2086
  aws ec2 wait instance-running --region "$REGION" --instance-ids $all && ok "running"
  show_instances

  say "5) SSM 터널"
  open_tunnel || die "터널을 열지 못했습니다. bash $0 tunnel 로 다시 시도하세요"

  say "6) 노드·앱 Ready 대기 (켠 직후 Calico·Traefik 이 몇 번 재시작하는 것은 정상, 보통 2~3분)"
  wait_for 300 "노드 3대 Ready" kubectl wait --for=condition=Ready nodes --all --timeout=5s
  wait_for 300 "backend Ready"  kubectl -n "$NS" rollout status deploy/backend --timeout=5s
  wait_for 300 "frontend Ready" kubectl -n "$NS" rollout status deploy/frontend --timeout=5s
  wait_for 180 "외부 접속 $URL (200)" sh -c "[ \"\$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 $URL/)\" = 200 ]"

  say "끝. kubectl 은 KUBECONFIG=$KUBECONFIG 로 쓰세요. 터널은 60분 쓰지 않으면 끊깁니다(bash $0 tunnel)"
}

cmd_down() {
  check_aws

  say "1) 인스턴스 중지"
  local running; running="$(instance_ids pending,running)"
  if [ -n "$running" ]; then
    # shellcheck disable=SC2086
    aws ec2 stop-instances --region "$REGION" --instance-ids $running >/dev/null || die "stop-instances 실패"
    # shellcheck disable=SC2086
    aws ec2 wait instance-stopped --region "$REGION" --instance-ids $running && ok "stopped"
  else ok "이미 모두 중지됨"; fi
  show_instances

  say "2) port-forward·SSM 터널"
  pkill -f "kubectl.*port-forward" 2>/dev/null && ok "kubectl port-forward 종료" || ok "port-forward 없음"
  close_tunnel

  say "3) 잠자기 방지 해제"
  if alive "$CAFF_PID"; then kill "$(cat "$CAFF_PID")" && ok "caffeinate 종료"; else ok "이 스크립트가 켠 caffeinate 없음"; fi
  rm -f "$CAFF_PID"

  say "4) DB 컨테이너 중지 (데이터는 그대로)"
  if docker info >/dev/null 2>&1 && [ -n "$(docker ps -q -f name="^${DB_CONTAINER}$")" ]; then
    docker compose -f "$COMPOSE" stop >/dev/null && ok "$DB_CONTAINER 중지"
  else ok "실행 중인 DB 컨테이너 없음"; fi

  say "5) Tailscale 끊기"
  if tailnet_running; then tailscale down && ok "끊음 (다음 up 때 다시 연결)"; else ok "이미 끊김"; fi
}

cmd_status() {
  say "인스턴스";  check_aws; show_instances
  say "DB 컨테이너"; printf '   %s: %s\n' "$DB_CONTAINER" "$(db_health || echo '없음/꺼짐')"
  say "Tailscale"; tailnet_running && ok "연결됨" || warn "끊김"
  say "잠자기 방지"; alive "$CAFF_PID" && ok "caffeinate PID $(cat "$CAFF_PID")" || warn "이 스크립트가 켠 caffeinate 없음"
  say "SSM 터널"; port_open && ok "127.0.0.1:$LOCAL_PORT 열림" || warn "닫힘"
  if port_open; then
    say "노드"; kubectl get nodes 2>&1 | sed 's/^/   /'
  fi
}

usage() {
  cat <<EOF
사용법: bash $0 <명령>

  up      켜기: DB 컨테이너 → Tailscale → 잠자기 방지 → 인스턴스 시작 → SSM 터널 → 노드·앱 Ready 대기
  down    끄기: 인스턴스 중지 → port-forward·SSM 터널 종료 → 잠자기 방지 해제 → DB 컨테이너 중지 → Tailscale 끊기
  status  상태만 보기 (아무것도 바꾸지 않음)
  tunnel  SSM 터널만 다시 열기 (60분 쓰지 않아 끊겼을 때)

여러 번 실행해도 됩니다. 이미 켜져(꺼져) 있는 것은 건너뜁니다.
EOF
}

case "${1:-}" in
  up)     cmd_up ;;
  down)   cmd_down ;;
  status) cmd_status ;;
  tunnel) check_aws; say "SSM 터널"; close_tunnel; open_tunnel ;;
  ""|-h|--help|help) usage ;;
  *) echo "알 수 없는 명령: $1" >&2; echo >&2; usage >&2; exit 1 ;;
esac
