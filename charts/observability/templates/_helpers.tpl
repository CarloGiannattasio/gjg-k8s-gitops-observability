{{/* Labels that identify the alert receiver's pod. */}}
{{- define "alert-receiver.selectorLabels" -}}
app.kubernetes.io/name: alert-receiver
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end }}

{{/* Labels for each of the alert receiver's resources. */}}
{{- define "alert-receiver.labels" -}}
{{ include "alert-receiver.selectorLabels" . }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end }}
