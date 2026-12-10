{{/* 공통 레이블 */}}
{{- define "cs-weekly.labels" -}}
app.kubernetes.io/part-of: cs-weekly
app.kubernetes.io/managed-by: {{ .Release.Service }}
app.kubernetes.io/version: {{ .Values.image.tag | quote }}
{{- end -}}

{{/* 비루트·권한 최소 컨테이너 보안 설정 (uid 는 이미지마다 다름) */}}
{{- define "cs-weekly.containerSecurity" -}}
allowPrivilegeEscalation: false
capabilities:
  drop: ["ALL"]
{{- end -}}

{{- define "cs-weekly.podSecurity" -}}
runAsNonRoot: true
seccompProfile:
  type: RuntimeDefault
{{- end -}}

{{/* backend 이미지로 스크립트를 돌리는 Job·CronJob 의 공통 컨테이너 설정 */}}
{{- define "cs-weekly.adminContainer" -}}
image: "{{ .Values.image.registry }}/cs-weekly-backend:{{ .Values.image.tag }}"
imagePullPolicy: {{ .Values.image.pullPolicy }}
envFrom:
  - configMapRef:
      name: cs-weekly-config
  - secretRef:
      name: {{ .Values.secrets.migration }}
securityContext:
  {{- include "cs-weekly.containerSecurity" . | nindent 2 }}
resources:
  requests: { cpu: 50m, memory: 128Mi }
  limits: { memory: 512Mi }
{{- end -}}
