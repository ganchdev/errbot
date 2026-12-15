{{/*
_helpers.tpl: named snippets the other templates `include`.
Files starting with "_" never render into Kubernetes objects themselves.
*/}}

{{/*
Base name for every object. Installed as release "errbot", this is just
"errbot". Any other release name gets "<release>-errbot". Capped at 63
characters, the Kubernetes limit for names and label values.
*/}}
{{- define "errbot.fullname" -}}
{{- if contains .Chart.Name .Release.Name -}}
{{- .Release.Name | trunc 63 | trimSuffix "-" -}}
{{- else -}}
{{- printf "%s-%s" .Release.Name .Chart.Name | trunc 63 | trimSuffix "-" -}}
{{- end -}}
{{- end -}}

{{/*
Labels shared by every object (minus the component, see below).
*/}}
{{- define "errbot.labels" -}}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" }}
app.kubernetes.io/name: {{ .Chart.Name }}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/version: {{ include "errbot.imageTag" . | quote }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
app.kubernetes.io/part-of: errbot
ganch.dev/stack: rails
{{- end -}}

{{/*
Selector labels: what a Deployment and its Service match pods on.
A Deployment's selector can never change after creation, so this set is
small and stable (no version!). Call with a dict:
  include "errbot.selectorLabels" (dict "ctx" $ "component" "web")
*/}}
{{- define "errbot.selectorLabels" -}}
app.kubernetes.io/name: {{ .ctx.Chart.Name }}
app.kubernetes.io/instance: {{ .ctx.Release.Name }}
app.kubernetes.io/component: {{ .component }}
{{- end -}}

{{/*
Full label set for one component: standard labels + component.
  include "errbot.componentLabels" (dict "ctx" $ "component" "web")
*/}}
{{- define "errbot.componentLabels" -}}
{{ include "errbot.labels" .ctx }}
app.kubernetes.io/component: {{ .component }}
{{- end -}}

{{/*
Image tag: image.tag if set, otherwise the chart's appVersion.
*/}}
{{- define "errbot.imageTag" -}}
{{- .Values.image.tag | default .Chart.AppVersion -}}
{{- end -}}

{{- define "errbot.image" -}}
{{- printf "%s:%s" .Values.image.repository (include "errbot.imageTag" .) -}}
{{- end -}}

{{/*
The public hostname. There is deliberately no default (this repo is
public), so rendering stops here with a clear message if node01 forgot it.
*/}}
{{- define "errbot.host" -}}
{{- required "ingress.host must be set (node01 sets the real hostname; this public chart has no default)" .Values.ingress.host -}}
{{- end -}}

{{- define "errbot.appHost" -}}
{{- printf "https://%s" (include "errbot.host" .) -}}
{{- end -}}

{{/* Names shared between templates. */}}
{{- define "errbot.configMapName" -}}{{ include "errbot.fullname" . }}-env{{- end -}}
{{- define "errbot.pvcName" -}}{{ include "errbot.fullname" . }}-storage{{- end -}}

{{/*
Pod-level pieces shared by the Deployments and the migrate Job.
*/}}
{{- define "errbot.podSecurityContext" -}}
{{- with .Values.podSecurityContext -}}
securityContext:
  {{- toYaml . | nindent 2 }}
{{- end }}
{{- end -}}

{{- define "errbot.storageVolume" -}}
volumes:
  - name: storage
    persistentVolumeClaim:
      claimName: {{ include "errbot.pvcName" . }}
{{- end -}}

{{- define "errbot.storageMount" -}}
volumeMounts:
  - name: storage
    mountPath: {{ .Values.persistence.mountPath }}
{{- end -}}
