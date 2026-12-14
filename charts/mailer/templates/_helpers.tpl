{{- define "mailer.secretName" -}}
{{- if .Values.existingSecret }}{{ .Values.existingSecret }}{{ else }}{{ .Release.Name }}-api{{ end -}}
{{- end -}}
{{- define "mailer.labels" -}}
app.kubernetes.io/name: mailer
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end -}}
