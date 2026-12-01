{{- define "interbox.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{/* Not release-prefixed: keeps the in-cluster address http://interbox:3001 stable. */}}
{{- define "interbox.fullname" -}}
{{- default .Chart.Name .Values.fullnameOverride | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{/* A port value as a whole number, from a list of the value's name and the value. */}}
{{- define "interbox.port" -}}
{{- $raw := toString (index . 1) -}}
{{- $port := 0 -}}
{{- if regexMatch "^[0-9]{1,5}$" $raw -}}
{{- $port = atoi $raw -}}
{{- end -}}
{{- if or (lt $port 1) (gt $port 65535) -}}
{{- fail (printf "%s must be a whole number from 1 to 65535, got %q" (index . 0) $raw) -}}
{{- end -}}
{{- $port -}}
{{- end -}}

{{/* The MLLP ports as a JSON list of `name`, `port` and `target`: `mllp.portCount` ports counted from `mllp.port`. Only the first is a named container port, `mllp`; the others are reached by number, so a change of `mllp.portCount` leaves the pod template alone and restarts no pod. */}}
{{- define "interbox.mllpPorts" -}}
{{- $first := int (include "interbox.port" (list "mllp.port" .Values.mllp.port)) -}}
{{- $raw := toString .Values.mllp.portCount -}}
{{- if not (regexMatch "^[1-9][0-9]{0,4}$" $raw) -}}
{{- fail (printf "mllp.portCount must be a whole number from 1 up, got %q" $raw) -}}
{{- end -}}
{{- $count := atoi $raw -}}
{{- $last := sub (add $first $count) 1 -}}
{{- if gt $last 65535 -}}
{{- fail (printf "mllp.port %d with mllp.portCount %d ends at port %d, past 65535" $first $count $last) -}}
{{- end -}}
{{- $ports := list -}}
{{- range $offset := until $count -}}
{{- $port := add $first $offset -}}
{{- $named := eq $offset 0 -}}
{{- $ports = append $ports (dict "name" ($named | ternary "mllp" (printf "mllp-%d" $port)) "port" $port "target" ($named | ternary "mllp" (toString $port))) -}}
{{- end -}}
{{- toJson $ports -}}
{{- end -}}

{{/* Fails the render when a port is one of the MLLP ports; takes a list of the root, the name of the port's value and the port. */}}
{{- define "interbox.refuseMllpPort" -}}
{{- $root := index . 0 -}}
{{- $port := int (index . 2) -}}
{{- if $root.Values.mllp.enabled -}}
{{- $ports := include "interbox.mllpPorts" $root | fromJsonArray -}}
{{- $first := int (first $ports).port -}}
{{- $last := int (last $ports).port -}}
{{- if and (ge $port $first) (le $port $last) -}}
{{- if eq $first $last -}}
{{- fail (printf "%s %d is already taken by the MLLP port (mllp.port)" (index . 1) $port) -}}
{{- end -}}
{{- fail (printf "%s %d is already taken by the MLLP ports %d to %d (mllp.port, mllp.portCount)" (index . 1) $port $first $last) -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{- define "interbox.apiPort" -}}
{{- $port := int (include "interbox.port" (list "apiPort" .Values.apiPort)) -}}
{{- include "interbox.refuseMllpPort" (list . "apiPort" $port) -}}
{{- $port -}}
{{- end -}}

{{- define "interbox.workspaceServiceUrl" -}}
http://{{ include "interbox.fullname" . }}-workspace:{{ include "interbox.apiPort" . }}
{{- end -}}

{{/* Both pods get the same environment: a 2.4.x engine identifies its configuration by its whole environment, so an older image in the workspace pod must see what the main pods see. */}}
{{- define "interbox.containerEnv" -}}
env:
  - name: INTERBOX_WEBHOOK_PORT
    value: {{ include "interbox.webhookPort" . | quote }}
  - name: API_PORT
    value: {{ include "interbox.apiPort" . | quote }}
  - name: INTERBOX_WORKSPACE_SERVICE_URL
    value: {{ include "interbox.workspaceServiceUrl" . }}
  {{- /* The assistant's CLI calls the API in its own pod, and defaults to port 3001. */}}
  - name: INTERBOX_API_URL
    value: http://localhost:{{ include "interbox.apiPort" . }}
envFrom:
  - configMapRef:
      name: {{ include "interbox.fullname" . }}-config
  - secretRef:
      name: {{ include "interbox.secretName" . }}
  {{- range .Values.extraEnvFromConfigMaps }}
  - configMapRef:
      name: {{ . }}
  {{- end }}
  {{- range .Values.extraEnvFromSecrets }}
  - secretRef:
      name: {{ . }}
  {{- end }}
{{- end -}}

{{- define "interbox.podChecksums" -}}
{{- /* Payload only: labels carry the chart version, so hashing them restarts pods on every chart bump. */}}
checksum/config: {{ (include (print .Template.BasePath "/configmap.yaml") . | fromYaml).data | toJson | sha256sum }}
{{- if not .Values.secrets.existingSecretName }}
checksum/secret: {{ (include (print .Template.BasePath "/secret.yaml") . | fromYaml).stringData | toJson | sha256sum }}
{{- end }}
{{- end -}}

{{- define "interbox.podBase" -}}
{{- /* Service variables differ between pods started at different times; see interbox.containerEnv. */}}
enableServiceLinks: false
{{- with .Values.imagePullSecrets }}
imagePullSecrets:
  {{- toYaml . | nindent 2 }}
{{- end }}
{{- if include "interbox.serviceAccountName" . }}
serviceAccountName: {{ include "interbox.serviceAccountName" . }}
{{- end }}
automountServiceAccountToken: {{ .Values.automountServiceAccountToken }}
{{- end -}}

{{/* /api/ready only on an image tagged 2.5.0 or later: an older engine's /api/ready turns unready while any pipeline is in backoff, and a tag such as edge says no version. */}}
{{- define "interbox.readinessPath" -}}
{{- $tag := toString (.Values.image.tag | default .Chart.AppVersion) | trimPrefix "v" -}}
{{- if and (eq (toString .Values.probe.path) "/api/health") (regexMatch "^[0-9]+\\.[0-9]+\\.[0-9]+" $tag) (semverCompare ">=2.5.0-0" $tag) -}}
/api/ready
{{- else -}}
{{ .Values.probe.path }}
{{- end -}}
{{- end -}}

{{/* The probes `probe` sets, from a dict of `root` and an optional `path` that every probe then uses. */}}
{{- define "interbox.probes" -}}
{{- $probe := .root.Values.probe -}}
{{- $fixed := .path -}}
{{- $root := .root -}}
{{- range $kind := list "startup" "liveness" "readiness" }}
{{- with index $probe $kind }}
{{- $default := eq $kind "readiness" | ternary (include "interbox.readinessPath" $root) $probe.path }}
{{ $kind }}Probe:
  httpGet:
    path: {{ $fixed | default .path | default $default }}
    port: http
    scheme: {{ $probe.scheme | default "HTTP" }}
  {{- omit . "path" | toYaml | nindent 2 }}
{{- end }}
{{- end }}
{{- end -}}

{{- define "interbox.scheduling" -}}
{{- with .Values.nodeSelector }}
nodeSelector:
  {{- toYaml . | nindent 2 }}
{{- end }}
{{- with .Values.affinity }}
affinity:
  {{- toYaml . | nindent 2 }}
{{- end }}
{{- with .Values.tolerations }}
tolerations:
  {{- toYaml . | nindent 2 }}
{{- end }}
{{- with .Values.priorityClassName }}
priorityClassName: {{ . }}
{{- end }}
{{- end -}}

{{- define "interbox.chart" -}}
{{- printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{- define "interbox.labels" -}}
{{ include "interbox.selectorLabels" . }}
{{ include "interbox.commonLabels" . }}
{{- end -}}

{{- define "interbox.workspaceServiceLabels" -}}
{{ include "interbox.workspaceServiceSelectorLabels" . }}
{{ include "interbox.commonLabels" . }}
{{- end -}}

{{- define "interbox.commonLabels" -}}
helm.sh/chart: {{ include "interbox.chart" . }}
app.kubernetes.io/name: {{ include "interbox.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- if .Chart.AppVersion }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
{{- end }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end -}}

{{- define "interbox.selectorLabels" -}}
app: {{ include "interbox.fullname" . }}
{{- end -}}

{{/* A name of its own: the main Service selects `app: <fullname>` and must never match a workspace service pod. */}}
{{- define "interbox.workspaceServiceSelectorLabels" -}}
app: {{ include "interbox.fullname" . }}-workspace
app.kubernetes.io/component: workspace
{{- end -}}

{{- define "interbox.secretName" -}}
{{- default (printf "%s-secrets" (include "interbox.fullname" .)) .Values.secrets.existingSecretName -}}
{{- end -}}

{{- define "interbox.serviceAccountName" -}}
{{- if .Values.serviceAccount.create -}}
{{- default (include "interbox.fullname" .) .Values.serviceAccount.name -}}
{{- else -}}
{{- .Values.serviceAccount.name -}}
{{- end -}}
{{- end -}}

{{- define "interbox.image" -}}
{{- if .Values.image.digest -}}
{{- printf "%s@%s" .Values.image.repository .Values.image.digest -}}
{{- else -}}
{{- printf "%s:%s" .Values.image.repository (.Values.image.tag | default .Chart.AppVersion) -}}
{{- end -}}
{{- end -}}

{{/* The webhook port as a whole number; fails the render on a value the engine or the pod's other ports reject. */}}
{{- define "interbox.webhookPort" -}}
{{- $port := int (include "interbox.port" (list "webhook.port" .Values.webhook.port)) -}}
{{- if eq $port (int (include "interbox.apiPort" .)) -}}
{{- fail (printf "webhook.port %d is already taken by the API port (apiPort)" $port) -}}
{{- end -}}
{{- include "interbox.refuseMllpPort" (list . "webhook.port" $port) -}}
{{- $port -}}
{{- end -}}

{{- define "interbox.checkConfig" -}}
{{- range $key, $value := .Values.config -}}
{{- if eq $key "DATABASE_URL" -}}
{{- fail "config.DATABASE_URL: a credential does not belong in a ConfigMap; put it in secrets" -}}
{{- end -}}
{{- if eq $key "INTERBOX_WEBHOOK_PORT" -}}
{{- fail "config.INTERBOX_WEBHOOK_PORT: set webhook.port instead; the chart sets this variable on the container from it, and a different value in a ConfigMap stops the engine at startup" -}}
{{- end -}}
{{- if eq $key "API_PORT" -}}
{{- fail "config.API_PORT: set apiPort instead; the chart sets this variable on both containers from it, and on their ports and Services" -}}
{{- end -}}
{{- if eq $key "INTERBOX_INSTANCE_ID" -}}
{{- fail "config.INTERBOX_INSTANCE_ID: remove it; every pod would share one instance id, which mixes up their heartbeats and the active lease. Each pod uses its own name" -}}
{{- end -}}
{{- if eq $key "INTERBOX_WORKSPACE_CACHE" -}}
{{- fail "config.INTERBOX_WORKSPACE_CACHE: remove it; the workspace service keeps its checkout on its volume at the engine's default path, and another path would leave the checkout off the volume" -}}
{{- end -}}
{{- end -}}
{{- end -}}
