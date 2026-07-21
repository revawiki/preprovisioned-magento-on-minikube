{{- define "magento.labels" -}}
app.kubernetes.io/part-of: {{ .Values.namespace.partOf }}
{{- end -}}
