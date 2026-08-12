{{/*
Expand the chart name.
*/}}
{{- define "alloy-db-o11y.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Create a default fully qualified app name.
*/}}
{{- define "alloy-db-o11y.fullname" -}}
{{- if .Values.fullnameOverride }}
{{- .Values.fullnameOverride | trunc 63 | trimSuffix "-" }}
{{- else }}
{{- $name := default .Chart.Name .Values.nameOverride }}
{{- if contains $name .Release.Name }}
{{- .Release.Name | trunc 63 | trimSuffix "-" }}
{{- else }}
{{- printf "%s-%s" .Release.Name $name | trunc 63 | trimSuffix "-" }}
{{- end }}
{{- end }}
{{- end }}

{{/*
Common labels
*/}}
{{- define "alloy-db-o11y.labels" -}}
helm.sh/chart: {{ include "alloy-db-o11y.name" . }}-{{ .Chart.Version | replace "+" "_" }}
app.kubernetes.io/name: {{ include "alloy-db-o11y.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end }}

{{/*
Sanitize a database name for Alloy component identifiers (no hyphens).
*/}}
{{- define "alloy-db-o11y.componentName" -}}
{{- . | replace "-" "_" | replace "." "_" }}
{{- end }}

{{/*
Number of shards given databases and databasesPerAlloy.
*/}}
{{- define "alloy-db-o11y.shardCount" -}}
{{- $total := len .Values.databases }}
{{- $per := int .Values.databasesPerAlloy }}
{{- if le $per 0 }}
{{- fail "databasesPerAlloy must be >= 1" }}
{{- end }}
{{- if eq $total 0 }}
{{- 0 }}
{{- else }}
{{- div (add $total (sub $per 1)) $per }}
{{- end }}
{{- end }}
