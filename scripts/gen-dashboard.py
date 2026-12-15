# -*- coding: utf-8 -*-
# 사용: python3 scripts/gen-dashboard.py k8s/cs-weekly/files/dashboards/cs-weekly-ops.json  (JSON 을 직접 고치지 말고 이 파일을 고쳐 다시 생성)"""CS 위클리 운영 대시보드(Grafana JSON) 생성. 과제의 4영역: 서비스 상태 / 자원 / AI 서비스 / 장애·알림"""
import json, sys

DS = {"type": "prometheus", "uid": "prometheus"}
NS = 'namespace="cs-weekly"'
panels, pid, y = [], 1, 0


def row(title):
    global pid, y
    panels.append({"type": "row", "title": title, "id": pid, "collapsed": False,
                   "gridPos": {"h": 1, "w": 24, "x": 0, "y": y}, "panels": []})
    pid += 1
    y += 1


def panel(kind, title, targets, x, w, h=8, unit=None, desc="", extra=None):
    global pid
    p = {"type": kind, "title": title, "id": pid, "datasource": DS, "description": desc,
         "gridPos": {"h": h, "w": w, "x": x, "y": y},
         "targets": [dict(t, refId=chr(65 + i), datasource=DS) for i, t in enumerate(targets)],
         "fieldConfig": {"defaults": {}, "overrides": []}, "options": {}}
    if unit:
        p["fieldConfig"]["defaults"]["unit"] = unit
    if kind == "timeseries":
        p["options"] = {"legend": {"displayMode": "list", "placement": "bottom"}, "tooltip": {"mode": "multi"}}
    if extra:
        for k, v in extra.items():
            p[k] = v
    panels.append(p)
    pid += 1


def t(expr, legend=""):
    return {"expr": expr, "legendFormat": legend}


def next_line(h=8):
    global y
    y += h


# ── 1. 서비스 상태 (RED) ──
row("1. 서비스 상태 — 요청 수·오류·응답 시간")
panel("stat", "준비된 Pod", [t(f'kube_deployment_status_replicas_available{{{NS}}}', "{{deployment}}")],
      0, 4, desc="Deployment 별로 요청을 받을 수 있는 Pod 수(목표 2)",
      extra={"fieldConfig": {"defaults": {"thresholds": {"mode": "absolute", "steps": [
          {"color": "red", "value": None}, {"color": "orange", "value": 1}, {"color": "green", "value": 2}]}},
          "overrides": []}})
panel("timeseries", "backend 요청률 (응답 코드별)",
      [t('sum by (code) (label_replace(rate(cs_http_requests_total[5m]), "code", "${1}xx", "status", "(\\\\d).*"))', "{{code}}")],
      4, 10, unit="reqps", desc="앱이 처리한 요청(초당). 401 은 로그인 없는 요청")
panel("timeseries", "5xx 비율 — 앱 vs 입구(Traefik)",
      [t('(sum(rate(cs_http_errors_total[5m])) or vector(0)) / clamp_min(sum(rate(cs_http_requests_total[5m])), 1e-9)', "backend(앱이 만든 5xx)"),
       t('(sum(rate(traefik_entrypoint_requests_total{entrypoint="websecure",code=~"5.."}[5m])) or vector(0)) / '
         'clamp_min(sum(rate(traefik_entrypoint_requests_total{entrypoint="websecure"}[5m])), 1e-9)', "Traefik(입구에서 본 5xx, 502 포함)")],
      14, 10, unit="percentunit",
      desc="입구 5xx 에는 앱까지 가지 못한 요청(예: 롤링 업데이트 중 꺼진 Pod 로 보내 생긴 502)이 포함됨")
next_line()
panel("timeseries", "backend 응답 시간",
      [t('histogram_quantile(0.5, sum by (le) (rate(cs_http_request_duration_seconds_bucket[5m])))', "p50"),
       t('histogram_quantile(0.95, sum by (le) (rate(cs_http_request_duration_seconds_bucket[5m])))', "p95"),
       t('histogram_quantile(0.99, sum by (le) (rate(cs_http_request_duration_seconds_bucket[5m])))', "p99")],
      0, 12, unit="s", desc="히스토그램 구간으로 추정한 값(정확한 값이 아님)")
panel("timeseries", "입구(Traefik) 요청률 (응답 코드별, https)",
      [t('sum by (code) (rate(traefik_entrypoint_requests_total{entrypoint="websecure"}[5m]))', "{{code}}")],
      12, 12, unit="reqps", desc="화면(frontend)·API(backend) 요청 모두")
next_line()

# ── 2. 자원 ──
row("2. 자원 — 노드·Pod CPU, 메모리, 디스크")
panel("timeseries", "노드 CPU 사용률",
      [t('100 * (1 - avg by (instance) (rate(node_cpu_seconds_total{mode="idle"}[5m])))', "{{instance}}")],
      0, 8, unit="percent")
panel("timeseries", "노드 메모리 사용률",
      [t('100 * (1 - node_memory_MemAvailable_bytes / node_memory_MemTotal_bytes)', "{{instance}}")],
      8, 8, unit="percent", desc="컨트롤 플레인(t4g.medium, 4GiB)이 가장 높음")
panel("timeseries", "노드 루트 디스크 사용률",
      [t('100 * (1 - node_filesystem_avail_bytes{mountpoint="/"} / node_filesystem_size_bytes{mountpoint="/"})', "{{instance}}")],
      16, 8, unit="percent", desc="Prometheus 데이터(local-path)도 이 디스크에 있음")
next_line()
panel("timeseries", "cs-weekly Pod CPU",
      [t(f'sum by (pod) (rate(container_cpu_usage_seconds_total{{{NS}, container!=""}}[5m]))', "{{pod}}")],
      0, 12, unit="cores")
panel("timeseries", "cs-weekly Pod 메모리 (점선: 제한)",
      [t(f'sum by (pod) (container_memory_working_set_bytes{{{NS}, container!=""}})', "{{pod}}"),
       t(f'max by (container) (kube_pod_container_resource_limits{{{NS}, resource="memory"}})', "제한 {{container}}")],
      12, 12, unit="bytes", desc="제한을 넘으면 OOMKilled",
      extra={"fieldConfig": {"defaults": {"unit": "bytes"}, "overrides": [{
          "matcher": {"id": "byRegexp", "options": "제한.*"},
          "properties": [{"id": "custom.lineStyle", "value": {"fill": "dash", "dash": [10, 10]}}]}]}})
next_line()

# ── 3. AI 서비스 ──
row("3. AI 서비스 — LLM 응답 시간·성공·실패")
panel("timeseries", "LLM 응답 시간 (업체별)",
      [t('histogram_quantile(0.5, sum by (le, provider) (rate(cs_llm_request_duration_seconds_bucket[30m])))', "p50 {{provider}}"),
       t('histogram_quantile(0.95, sum by (le, provider) (rate(cs_llm_request_duration_seconds_bucket[30m])))', "p95 {{provider}}")],
      0, 12, unit="s", desc="보고서 생성 때만 호출되어 드묾 → 30분 구간. 구간 1·2·5·10·20·30·60·120초")
panel("timeseries", "LLM 호출 결과 (1시간 누적)",
      [t('sum by (provider, result) (increase(cs_llm_requests_total[1h]))', "{{provider}} {{result}}")],
      12, 6, desc="success / failure")
panel("stat", "다음 업체로 넘어간 횟수 (24시간)",
      [t('sum(increase(cs_llm_fallbacks_total[24h])) or vector(0)', "")],
      18, 6, desc="첫 업체 실패로 다음 업체(또는 mock)로 넘어감")
next_line()

# ── 4. 장애·알림 ──
row("4. 장애·알림 — 울리는 알림, 재시작, 준비 안 된 Pod, 보안 이벤트")
panel("stat", "울리는 알림 수",
      [t('count(ALERTS{alertstate="firing", alertname!~"Watchdog|InfoInhibitor"}) or vector(0)', "")],
      0, 4, desc="Watchdog(항상 울리는 경로 확인용) 제외",
      extra={"fieldConfig": {"defaults": {"thresholds": {"mode": "absolute", "steps": [
          {"color": "green", "value": None}, {"color": "red", "value": 1}]}}, "overrides": []}})
panel("table", "울리는 알림 목록",
      [{"expr": 'ALERTS{alertstate="firing", alertname!~"Watchdog|InfoInhibitor"}', "format": "table", "instant": True, "legendFormat": ""}],
      4, 10, desc="Alertmanager 로 Discord 에 가는 알림과 같음")
panel("timeseries", "Pod 재시작 (1시간 누적)",
      [t('sum by (namespace, pod) (increase(kube_pod_container_status_restarts_total{namespace=~"cs-weekly|traefik|argocd|monitoring"}[1h]))', "{{namespace}}/{{pod}}")],
      14, 10, desc="OOMKilled·probe 실패 등")
next_line()
panel("timeseries", "준비 안 된 Pod",
      [t('sum by (namespace) (kube_pod_status_ready{condition="false", namespace=~"cs-weekly|traefik|argocd|monitoring|cert-manager"})', "{{namespace}}")],
      0, 12, desc="DB 장비가 꺼지면 backend 가 NotReady(readiness 가 DB 연결 확인)")
panel("timeseries", "보안 이벤트 — 차단 (5분 비율)",
      [t('sum by (action) (rate(cs_security_events_total{result="blocked"}[5m]))', "{{action}}")],
      12, 12, unit="reqps", desc="로그인 실패, 권한 없는 요청 등")
next_line()

dash = {
    "title": "CS 위클리 운영",
    "uid": "cs-weekly-ops",
    "tags": ["cs-weekly"],
    "timezone": "browser",
    "schemaVersion": 39,
    "version": 1,
    "editable": True,
    "refresh": "30s",
    "time": {"from": "now-6h", "to": "now"},
    "panels": panels,
    "templating": {"list": []},
    "annotations": {"list": []},
}
json.dump(dash, open(sys.argv[1], "w", encoding="utf-8"), ensure_ascii=False, indent=2)
print(len(panels), "panels")
