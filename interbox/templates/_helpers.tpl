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

{{/* The `tcp` values as JSON, with every key still set under `mllp`, their name before 0.5.0, laid over them. `mllp` has no defaults, so whatever it holds was set by the deployment. */}}
{{- define "interbox.tcp" -}}
{{- mergeOverwrite (deepCopy .Values.tcp) (deepCopy (.Values.mllp | default dict)) | toJson -}}
{{- end -}}

{{/* The name of the TCP Service: `tcp.service.name`, or `<fullname>-mllp`, its name before 0.5.0, so that an upgrade leaves a running deployment's load balancer alone. */}}
{{- define "interbox.tcpServiceName" -}}
{{- $fullname := include "interbox.fullname" . -}}
{{- $name := (include "interbox.tcp" . | fromJson).service.name -}}
{{- if not $name -}}
{{- printf "%s-mllp" $fullname -}}
{{- else -}}
{{- $name = toString $name -}}
{{- if or (gt (len $name) 63) (not (regexMatch "^[a-z]([-a-z0-9]*[a-z0-9])?$" $name)) -}}
{{- fail (printf "tcp.service.name must be a DNS label: at most 63 lowercase letters, digits and hyphens, starting with a letter and not ending with a hyphen; got %q" $name) -}}
{{- end -}}
{{- if has $name (list $fullname (printf "%s-webhook" $fullname) (printf "%s-workspace" $fullname)) -}}
{{- fail (printf "tcp.service.name %q is the name of another Service of this chart" $name) -}}
{{- end -}}
{{- $name -}}
{{- end -}}
{{- end -}}

{{/* The TCP ports as a JSON list of `name`, `port` and `target`, one for each port of `tcp.ports`. Only the first is a named container port, `mllp`; the others are reached by number, so adding or removing one leaves the pod template alone and restarts no pod. The port names keep `mllp` because renaming a container port restarts the pods. `mllp.port`, the one port before 0.5.0, stands for a list of that port. */}}
{{- define "interbox.tcpPorts" -}}
{{- if hasKey .Values.tcp "port" -}}
{{- fail "tcp.port is not a value of this chart: list the port in tcp.ports" -}}
{{- end -}}
{{- $tcp := include "interbox.tcp" . | fromJson -}}
{{- $listed := $tcp.ports -}}
{{- if not (kindIs "slice" $listed) -}}
{{- fail (printf "tcp.ports must be a list of ports, got %s" (toJson $listed)) -}}
{{- end -}}
{{- $old := hasKey $tcp "port" -}}
{{- if $old -}}
{{- if gt (len $listed) 1 -}}
{{- fail (printf "mllp.port is set and tcp.ports lists %d ports: list every port in tcp.ports and remove mllp.port" (len $listed)) -}}
{{- end -}}
{{- $listed = list $tcp.port -}}
{{- end -}}
{{- if not $listed -}}
{{- fail "tcp.ports lists no port: list at least one, or set tcp.enabled to false" -}}
{{- end -}}
{{- $ports := list -}}
{{- $seen := dict -}}
{{- range $index, $raw := $listed -}}
{{- $port := int (include "interbox.port" (list ($old | ternary "mllp.port" (printf "tcp.ports[%d]" $index)) $raw)) -}}
{{- if hasKey $seen (toString $port) -}}
{{- fail (printf "tcp.ports lists port %d twice" $port) -}}
{{- end -}}
{{- $_ := set $seen (toString $port) true -}}
{{- $named := eq $index 0 -}}
{{- $ports = append $ports (dict "name" ($named | ternary "mllp" (printf "mllp-%d" $port)) "port" $port "target" ($named | ternary "mllp" (toString $port))) -}}
{{- end -}}
{{- toJson $ports -}}
{{- end -}}

{{/* Fails the render when a port is one of the TCP ports; takes a list of the root, the name of the port's value and the port. */}}
{{- define "interbox.refuseTcpPort" -}}
{{- $root := index . 0 -}}
{{- $port := int (index . 2) -}}
{{- if (include "interbox.tcp" $root | fromJson).enabled -}}
{{- range include "interbox.tcpPorts" $root | fromJsonArray -}}
{{- if eq (int .port) $port -}}
{{- fail (printf "%s %d is already taken by a TCP port (tcp.ports)" (index $ 1) $port) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{- define "interbox.apiPort" -}}
{{- $port := int (include "interbox.port" (list "apiPort" .Values.apiPort)) -}}
{{- include "interbox.refuseTcpPort" (list . "apiPort" $port) -}}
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

{{/* "true" when the workspace service pod should run the assistant container: assistant.enabled if set, otherwise whether the image tag is 2.9.0 or later. Older images have no `assistant` command, so the container would crash-loop the pod. */}}
{{- define "interbox.assistantContainer" -}}
{{- $on := .Values.assistant.enabled -}}
{{- if kindIs "invalid" $on -}}
{{- $tag := toString (.Values.image.tag | default .Chart.AppVersion) | trimPrefix "v" -}}
{{- $semver := and (regexMatch "^[0-9]+\\.[0-9]+\\.[0-9]+" $tag) (semverCompare ">=2.9.0-0" $tag) -}}
{{- $on = or $semver (and (eq $tag "edge") (not .Values.image.digest) (eq .Values.image.pullPolicy "Always")) -}}
{{- end -}}
{{- if $on }}true{{ end -}}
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
{{- include "interbox.refuseTcpPort" (list . "webhook.port" $port) -}}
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
