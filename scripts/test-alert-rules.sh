#!/bin/bash
# 앱 알림 규칙 검사·단위 시험 (클러스터 불필요, Docker 필요)
# 1) cs-weekly 차트를 렌더링해 PrometheusRule 의 규칙만 뽑음
# 2) promtool check rules: 문법·PromQL 검사
# 3) promtool test rules: k8s/cs-weekly/tests/alert-rules-test.yaml 의 가짜 시계열로 언제 울리는지 확인
#
# 사용법: bash scripts/test-alert-rules.sh
set -euo pipefail
cd "$(dirname "$0")/.."
PROMTOOL_IMAGE="${PROMTOOL_IMAGE:-quay.io/prometheus/prometheus:v3.0.0}"
W="$(mktemp -d)"; trap 'rm -rf "$W"' EXIT

helm template cs-weekly k8s/cs-weekly -n cs-weekly -s templates/monitoring.yaml > "$W/render.yaml"
ruby -ryaml -e '
  docs = YAML.load_stream(File.read(ARGV[0])).compact
  r = docs.find { |d| d["kind"] == "PrometheusRule" } or abort "PrometheusRule 이 없습니다"
  File.write(ARGV[1], { "groups" => r["spec"]["groups"] }.to_yaml)' "$W/render.yaml" "$W/rules.yaml"
cp k8s/cs-weekly/tests/alert-rules-test.yaml "$W/"

docker run --rm -v "$W:/w:ro" -w /w --entrypoint promtool "$PROMTOOL_IMAGE" check rules rules.yaml
docker run --rm -v "$W:/w:ro" -w /w --entrypoint promtool "$PROMTOOL_IMAGE" test rules alert-rules-test.yaml
