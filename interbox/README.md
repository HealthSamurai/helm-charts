# interbox

Integration Engine for Modern Healthcare Solutions. This chart deploys the all-in-one
interbox, which ingests HL7v2 over MLLP and runs the pipelines from your workspace, for
example to deliver FHIR to Aidbox. The API and dashboard run in the same pod as the engine.

![Version: 0.6.0](https://img.shields.io/badge/Version-0.6.0-informational?style=flat-square) ![Type: application](https://img.shields.io/badge/Type-application-informational?style=flat-square) ![AppVersion: edge](https://img.shields.io/badge/AppVersion-edge-informational?style=flat-square)

## Installation

interbox needs a **Postgres** database. **Aidbox** is optional: you need one only when your
pipelines deliver to it. The chart bundles neither, so see [PREREQUISITES.md](./PREREQUISITES.md)
or install the sibling [`postgres`](../postgres) and [`aidbox`](../aidbox) charts if you want
them in-cluster.

```console
helm repo add healthsamurai https://healthsamurai.github.io/helm-charts

helm upgrade --install interbox healthsamurai/interbox \
  --namespace interbox --create-namespace \
  --values /path/to/values.yaml
```

Minimal `values.yaml`:

```yaml
config:
  INTERBOX_WORKSPACE_GIT_URL: https://github.com/<you>/<your-workspace>
  INTERBOX_PUBLIC_URL: https://interbox.internal.example
secrets:
  DATABASE_URL: postgres://interbox:pass@pg:5432/interbox?sslmode=require   # user needs CREATEDB
  INTERBOX_AUTH_ADMIN_PASSWORD: <20 characters or more>
```

The workspace repository holds your pipelines. The dashboard needs its public URL and a way
to sign in, and [PREREQUISITES.md](./PREREQUISITES.md) covers both.

`secrets` takes env var names as keys, the same as `config`. The 0.1 shape
`secrets.data.<KEY>` still works but is deprecated, and when a key is set both ways the flat
value wins.

The dashboard and API listen on `apiPort` (`3001`), and MLLP (HL7v2) gets TCP `2575` on a
LoadBalancer of its own. List in `tcp.ports` the port your workspace's MLLP source listens on.
A workspace with more than one MLLP source needs a port for each: see
[Several MLLP sources](#several-mllp-sources). The `tcp` values were named `mllp` before chart
0.5.0, and the old names still work: see [Upgrading from chart 0.4.x](#upgrading-from-chart-04x).
Webhooks are off by default. Set `webhook.enabled: true` when the workspace declares a
`webhookSource` or a `pullSender`: the engine serves both on one port, `3002`, and tells them
apart by their `path`. The chart then gives that port a Service of its own, `interbox-webhook`,
so in-cluster callers reach a route at `http://interbox-webhook.<namespace>.svc:3002/<path>`:
Aidbox posting to a webhook source, or the Aidbox App that polls a pull sender. That Service is
always ClusterIP, whatever `service.type` is, so nothing outside the cluster reaches the port
through it. The chart always sets `INTERBOX_WEBHOOK_PORT` on the container from `webhook.port`,
so change the port there. `config.INTERBOX_WEBHOOK_PORT` fails the render, a different value
in an extra ConfigMap rejects startup, and one in `secrets` is ignored. Engine images up to
`v2.3.0` ignore the variable. There, each webhook source names its own port, and only a
source on `webhook.port` is reachable.

## OpenTelemetry

To send metrics and traces using OTLP/HTTP, set the collector's base URL in `config`.
Put authentication headers in `secrets` or in the Secret named by `secrets.existingSecretName`.

```yaml
config:
  OTEL_EXPORTER_OTLP_ENDPOINT: https://collector.example.com:4318
  OTEL_SERVICE_NAME: interbox-production
secrets:
  OTEL_EXPORTER_OTLP_HEADERS: Authorization=Bearer%20<token>
```

The engine appends `/v1/metrics` and `/v1/traces` to the base URL. Set
`config.OTEL_EXPORTER_OTLP_METRICS_ENDPOINT` and `config.OTEL_EXPORTER_OTLP_TRACES_ENDPOINT`
to full URLs to override the base per signal. With no base URL, each signal needs its own
endpoint. Empty settings use the engine defaults.

`config.OTEL_METRIC_EXPORT_INTERVAL` defaults to 60000 milliseconds, and
`config.OTEL_TRACES_SAMPLER_ARG` defaults to a 0.05 probability for root spans.
Set `config.OTEL_SDK_DISABLED: "true"` to disable telemetry, including workspace log events.

## Setup scenarios

Each snippet adds to the minimal values above, and on AKS you add `-f values-aks.yaml` as
well. Aidbox and Postgres are external unless you install the sibling charts, whose service
names depend on their release names, so check their `helm install` output.

### 1. Existing Aidbox and managed Postgres (typical prod)

interbox creates its own `interbox` database on your managed Postgres and delivers to your
existing Aidbox.

```yaml
config:
  AIDBOX_URL: https://aidbox.internal
secrets:
  DATABASE_URL: postgres://interbox:pass@pg.internal:5432/interbox?sslmode=require
  AIDBOX_CLIENT_SECRET: <aidbox client secret>
```

### 2. Existing Aidbox, reusing its Postgres cluster

There's no separate database server: interbox gets its own `interbox` database on the
cluster Aidbox already uses, next to Aidbox's own database.

```yaml
config:
  AIDBOX_URL: https://aidbox.internal
secrets:
  DATABASE_URL: postgres://interbox:pass@aidbox-pg:5432/interbox?sslmode=require
  AIDBOX_CLIENT_SECRET: <aidbox client secret>
```

### 3. No Aidbox or Postgres yet: install the sibling charts (dev/stage)

```console
helm install pg       healthsamurai/postgres -n interbox --create-namespace
helm install aidbox   healthsamurai/aidbox   -n interbox
helm install interbox healthsamurai/interbox -n interbox -f dev-values.yaml
```

`dev-values.yaml`, pointing at the sibling charts' service names:

```yaml
config:
  AIDBOX_URL: http://aidbox:8080
secrets:
  DATABASE_URL: postgres://interbox:pass@pg-postgres:5432/interbox   # user needs CREATEDB
  AIDBOX_CLIENT_SECRET: secret
```

### 4. Locked-down managed Postgres (no admin grant)

Pre-create the database and its extensions yourself as [PREREQUISITES.md](./PREREQUISITES.md)
describes. `createDatabase: false` sets `INTERBOX_SKIP_ENSURE_DB` so the engine skips its
bootstrap.

```yaml
database:
  createDatabase: false
config:
  AIDBOX_URL: https://aidbox.internal
secrets:
  DATABASE_URL: postgres://interbox:pass@pg.internal:5432/interbox?sslmode=require
  AIDBOX_CLIENT_SECRET: <aidbox client secret>
```

## Several MLLP sources

Each MLLP source of a workspace listens on a TCP port of its own. `tcp.ports` lists every port
the chart exposes:

```yaml
tcp:
  ports:
    - 2575
    - 2576
    - 2577
```

The `interbox-mllp` Service then carries those three ports on its one LoadBalancer address, and
the NetworkPolicy admits `tcpFrom` to each. The workspace gives every source a listed port:

```ts
pipeline("adt").source(mllpSource({ port: 2575 }))
pipeline("labs").source(mllpSource({ port: 2576 }))
```

- A listed port that no source listens on refuses connections. A new source on such a port needs
  a workspace commit and no change here, so the list can hold ports for sources still to come.
- A source on a port that is not listed listens in the pod, and no sending system reaches it.
- The ports need not be consecutive. A port listed twice fails the render, and so does `apiPort`
  or `webhook.port` in the list.
- The first port of the list is the pod's named container port, so changing it restarts the
  pods. Adding or removing any other port restarts no pod: the Service reaches those by number.
  It does change the Service, so the cloud updates the load balancer the sending systems connect
  to. Try a change to the list on a test deployment first.
- A cloud caps the ports of one LoadBalancer Service. An AWS Network Load Balancer takes 50
  listeners, and a GKE internal passthrough load balancer takes 100 ports. Past five ports GKE
  opens the forwarding rule to all ports and limits them in the firewall rule it creates.

## AKS

[`values-aks.yaml`](./values-aks.yaml) makes the MLLP LoadBalancer internal and raises its TCP
idle timeout. Add on top, as needed:

```yaml
tcp:
  service:
    annotations:
      service.beta.kubernetes.io/azure-load-balancer-ipv4: 10.20.0.5
    loadBalancerSourceRanges:
      - 10.10.0.0/16
ingress:
  enabled: true
  className: nginx-internal
  host: interbox.internal.example.com
```

- `azure-load-balancer-ipv4` pins the LB to a free IP in its subnet, so the VPN or firewall
  target survives a reinstall. Use it instead of `tcp.service.loadBalancerIP`: Kubernetes
  deprecated `spec.loadBalancerIP` in 1.24.
- `loadBalancerSourceRanges` limits the LB to the sender subnets.
- The dashboard stays private only behind an internal ingress class, one whose controller sits
  behind an internal LB. Annotations on the Ingress itself don't make it internal.

## Secrets from a vault

`secrets.existingSecretName` takes any Secret you provision yourself, with External Secrets
Operator, sealed-secrets or the [Secrets Store CSI Driver](https://secrets-store-csi-driver.sigs.k8s.io/).
The CSI driver creates the Secret that a `SecretProviderClass` syncs (`secretObjects`) only
while a pod mounts its volume, so mount it:

```yaml
secrets:
  existingSecretName: interbox-secrets
volumes:
  - name: kv-secrets
    csi:
      driver: secrets-store.csi.k8s.io
      readOnly: true
      volumeAttributes:
        secretProviderClass: interbox-kv
volumeMounts:
  - name: kv-secrets
    mountPath: /mnt/secrets
    readOnly: true
```

The `checksum/*` pod annotations restart the pod when the chart's own ConfigMap or Secret
changes. A Secret the chart doesn't render is invisible to it, so a rotated value only
reaches the env after a restart, which [Reloader](https://github.com/stakater/Reloader) can
do:

```yaml
deploymentAnnotations:
  secret.reloader.stakater.com/reload: interbox-secrets
```

## NetworkPolicy

`apiPort` (`3001`) serves the dashboard and its API, so close it to everything that has no
reason to call it. `networkPolicy.enabled: true` adds an ingress-only NetworkPolicy:

```yaml
networkPolicy:
  enabled: true
  dashboardFrom:
    - namespaceSelector:
        matchLabels:
          kubernetes.io/metadata.name: ingress-nginx
  tcpFrom:
    - ipBlock:
        cidr: 10.10.0.0/16
  webhookFrom:
    - namespaceSelector:
        matchLabels:
          kubernetes.io/metadata.name: aidbox
```

The dashboard port accepts only the `dashboardFrom` peers, none by default, and
`kubectl port-forward` keeps working. The TCP ports accept the `tcpFrom` peers, or any
source when the list is empty, which leaves the filtering to `loadBalancerSourceRanges`. With
`externalTrafficPolicy: Local` the pod sees the senders' own IPs, so `ipBlock` peers match
them. With `webhook.enabled`, the webhook port accepts the `webhookFrom` peers, or any source
when the list is empty. A webhook source without a `secret` accepts every caller that reaches
the port, so give it one or narrow `webhookFrom`. Egress stays open: the workspace service clones
the workspace, and the main pods reach Postgres and Aidbox.

## Vertical Pod Autoscaler

Off by default. `verticalPodAutoscaler.enabled: true` adds a `VerticalPodAutoscaler` for the
main Deployment, and the cluster needs the [VPA](https://github.com/kubernetes/autoscaler/tree/master/vertical-pod-autoscaler)
CRDs, recommender and admission controller.

The default `updatePolicy.updateMode: Initial` applies a recommendation only when a pod is
created and never evicts it. An eviction restarts a pod, and with one replica that is downtime.
A new recommendation therefore reaches only the next pod, and
`kubectl rollout restart deployment/interbox` applies it now. Until VPA has a first
recommendation, pods keep plain `resources`.

Every setting is a map key, so a per-environment overlay can change one, say
`maxAllowed.memory`, without restating the rest.

```yaml
verticalPodAutoscaler:
  enabled: true
  controlledValues: RequestsOnly
  minAllowed: {cpu: 100m, memory: 512Mi}
  maxAllowed: {cpu: "1", memory: 4Gi}
```

`workspaceService.verticalPodAutoscaler.enabled: true` adds one for the workspace service pod,
with a policy for each container under `containers.workspace` and `containers.assistant`. The
workspace container peaks during `bun install` and builds; the assistant container grows with
every open conversation. Keep `updateMode: Initial` there too: an eviction drops open
conversations, and on an `emptyDir` it loses edits nobody pushed. `mode: "Off"` leaves a
container out.

```yaml
workspaceService:
  verticalPodAutoscaler:
    enabled: true
    containers:
      workspace: {maxAllowed: {memory: 4Gi}}
      assistant: {controlledValues: RequestsOnly, maxAllowed: {memory: 2Gi}}
```

## Replicas and rollouts

Every ready replica gets traffic through the Services. With `replicaCount` above 1, a lease
in Postgres picks one replica to process. The others stand by and take over when it stops.
Replicas add availability, not throughput.

The default `RollingUpdate` strategy (`maxSurge: 1`, `maxUnavailable: 0`) starts a new pod
and waits for it to be ready before it stops an old one. `strategy: {type: Recreate}` still
works: the chart drops `rollingUpdate` from it.

With an image tagged 2.5.0 or later, the main pods' readiness probe uses `/api/ready`, so
during a rolling deploy only pods with bound listeners get traffic. Any other tag keeps
`/api/health`. An older engine's `/api/ready` also turns unready without a license or while a
pipeline is in backoff, and Kubernetes then takes the pod out of the dashboard, MLLP and
webhook Services at once. A tag such as `edge` names no version, so on `edge` from 2.5.0 on,
set the path yourself:

```yaml
probe:
  readiness:
    path: /api/ready
```

## Workspace service

The `interbox-workspace` Deployment runs one pod, the workspace service. It owns the editable
workspace checkout, runs the dashboard assistant and the workspace actions, builds the
workspace once per revision and publishes the build to Postgres. The main pods load that
build and never clone or build. They reach the workspace service through
`INTERBOX_WORKSPACE_SERVICE_URL`, set to the Service `interbox-workspace` on `apiPort` (`3001`).

The pod runs the same image with the `workspace` argument, one replica (none with
`replicaCount: 0`) and the `Recreate` strategy. It gets the same env and secrets as the main
pods: the `INTERBOX_WORKSPACE_*` settings and credentials, `DATABASE_URL` and auth. Neither pod gets
Kubernetes Service variables (`enableServiceLinks: false`), so workspace code that reads
`<NAME>_SERVICE_HOST` has to use the Service's DNS name instead.

On an image tagged 2.9.0 or later the pod also runs the dashboard assistant's agent in a second
container, `assistant`, from the same image. The agent can read that container's whole
environment, so the container gets only what the agent's traffic needs:

- the model credential: the keys of the chart's Secret that `assistant.secretKeys` lists
  (`CLAUDE_CODE_OAUTH_TOKEN`, `ANTHROPIC_API_KEY`, `ANTHROPIC_AUTH_TOKEN`)
- `assistant.env`: model routing, proxy and CA settings, and the traffic switches
- `assistant.extraEnvFromSecrets`
- `INTERBOX_API_URL`, set by the chart to the workspace service on the pod's loopback

Nothing from `config`, `extraEnvFromConfigMaps` or `extraEnvFromSecrets` reaches it, and
neither do the database, git and Aidbox credentials. The checkout is mounted read-only unless
`config.INTERBOX_WORKSPACE_ACCESS` is `apply`. If you set that variable some other way, the
chart can't see it and the agent can't edit. The container is on for 2.9.0 or later and plain
`edge`. For `edge` pinned to a digest (`edge@sha256:…` or `image.digest`), set
`assistant.enabled: true` once the image has the `assistant` command. On an image without it
the container crash-loops and takes the pod out of the Service.

Its checkout lives on an `emptyDir` by default, so a restart clones the branch again and loses
edits nobody pushed. `workspaceService.persistence.enabled: true` keeps it on a ReadWriteOnce
PersistentVolumeClaim instead. The claim needs a default StorageClass or
`workspaceService.persistence.storageClass`, or it stays Pending and no build is ever
published. With the claim, the pod sets `fsGroup` from `workspaceService.podSecurityContext`,
so the non-root user can write a disk that starts root-owned. On OpenShift, set the group the
project allows, or `null`. While the workspace service is down, the main pods keep running and
restart from the last published build.

`volumes` and `volumeMounts` go on the main pods only: the workspace service builds the
workspace and reads no data. A ReadWriteOnce volume there needs `strategy: {type: Recreate}`,
since during a rolling update the new pod cannot attach it while the old one runs.

With `networkPolicy.enabled`, the workspace pod accepts `apiPort` only from the main pods.
It carries the label `app: interbox-workspace`, not `app: interbox`, so a NetworkPolicy of
your own that selects the main pods does not cover it.

## Upgrading from chart 0.4.x

Chart 0.5.0 renames the `mllp` values, and the one port becomes a list. The ports they expose
are raw TCP, whatever protocol a source speaks on them.

| Before 0.5.0 | From 0.5.0 |
|---|---|
| `mllp.port`, one port | `tcp.ports`, a list |
| every other key of `mllp` | the same key of `tcp` |
| `networkPolicy.mllpFrom` | `networkPolicy.tcpFrom` |

The old names still work. An upgrade needs no change to your values, and with unchanged
values 0.5.0 renders what 0.4.0 rendered. A key set under an old name overrides the same key
under the new one, so remove a key from `mllp` when you move it to `tcp`. The install notes
say when a release still uses an old name.

`mllp.port` stands for a `tcp.ports` of that one port. To expose more ports, list every one
in `tcp.ports` and remove `mllp.port`: the render fails while `mllp.port` is set beside a list
of several. `tcp.port` is not a value, and setting it fails the render too.

The Service keeps its name, `interbox-mllp`, and its port names. `tcp.service.name` gives a
new install another name:

```yaml
tcp:
  service:
    name: interbox-tcp
```

On a running deployment a new name is a new Service. Helm creates it before it removes the
old one, so for a moment both ask for a pinned address. The cloud replaces the load balancer,
open connections drop, and an address that is not pinned changes. Whatever reaches the
Service by its in-cluster name needs the new one.

## Upgrading from chart 0.3.x

Chart 0.4.0 needs engine 2.5.0 or later, and engine 2.5.0 needs chart 0.4.0. Move the image
and the chart in the same upgrade:

- Engine 2.5.0 under chart 0.3.x has no workspace service. Its pods find no published build
  and stay unready.
- An older image under chart 0.4.0 ignores the `workspace` argument, so the workspace pod runs
  a second full engine and API alongside the main pods. With engine 2.1.x or older, a custom
  polling source (`defineSource` with `kind: pull`) can then ingest a record twice. A 2.4.x
  engine runs as a second replica.

A deployment whose chart version floats, with a `>=` range or none, takes 0.4.0 as soon as it
is released, whatever its image. With an older image, its workspace pod runs that second engine
until the image moves to 2.5.0.

## Pod lifecycle

- `resources` requests 1Gi of `ephemeral-storage` for the builds a main pod unpacks,
  the container filesystem and the logs together. There is no limit by default. With
  `resources.limits.ephemeral-storage` set, Kubernetes evicts a pod that outgrows it.
  A limit below the 1Gi request makes Kubernetes reject the pod, so lower
  `resources.requests.ephemeral-storage` with it.
- The startup and liveness probes use `/api/health`, which answers while the API process
  runs. For readiness, which depends on the image tag, see
  [Replicas and rollouts](#replicas-and-rollouts). An unready pod loses Service traffic
  without a restart.
- Each probe can set its own `path`, and otherwise inherits `probe.path`. The workspace
  service ignores both and uses `/api/health` for every probe, so an older image's
  `/api/ready` cannot hold back its rollout. It takes the other probe settings from `probe`.
- `preStopDelaySeconds` lets routing drain before shutdown. It defaults to 5s, and `0`
  turns it off. It counts toward `terminationGracePeriodSeconds`, so the chart refuses a
  delay that is not below it. The wait uses the kubelet's built-in `preStop.sleep` action,
  so the image needs no `sleep` binary, but the cluster needs Kubernetes 1.30 or
  later. On an older cluster set it to `0`.

## Configuration

The chart refuses a `config` key that would break the engine:

- `DATABASE_URL`: put it in `secrets`.
- `API_PORT`: set `apiPort`.
- `INTERBOX_INSTANCE_ID`: each pod uses its own name.
- `INTERBOX_WEBHOOK_PORT`: set `webhook.port`.
- `INTERBOX_WORKSPACE_CACHE`: the workspace service keeps its checkout on its volume at the
  engine's default path.

It cannot see keys in extra ConfigMaps. Changes to the chart's own ConfigMap and Secret restart
the pods. External ConfigMap and Secret updates need a rollout.

## Gateway API

Requires Gateway API CRDs/controller and a Gateway permitting this namespace.
Configure TLS/auth on the Gateway; Ingress auth annotations do not transfer.

```yaml
ingress:
  enabled: false
route:
  main:
    enabled: true
    parentRefs:
      - name: internal-gateway
        namespace: gateway-system
        sectionName: https
    hostnames: [interbox.internal.example]
```

## Values

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| affinity | object | `{}` | Affinity rules for scheduling. |
| apiPort | int | `3001` | Port the API and dashboard listen on, in the main pods and the workspace service. The chart sets `API_PORT` from it. |
| assistant.enabled | bool | `nil` | Run the dashboard assistant in an `assistant` container of the workspace service pod. Empty turns it on for images tagged 2.9.0 or later or plain `edge`, and off for older tags and for `edge` pinned to a digest, because an image without the `assistant` command would crash-loop the pod. Set `true` for a pinned `edge` build that has the command. When it is off, a 2.9.0 or later image reports that the assistant container is not running. |
| assistant.env | object | `{}` | Env for the assistant container only: model routing (`ANTHROPIC_BASE_URL`, or `CLAUDE_CODE_USE_BEDROCK` with `AWS_REGION`, or `CLAUDE_CODE_USE_VERTEX` with `CLOUD_ML_REGION` and `ANTHROPIC_VERTEX_PROJECT_ID`), proxy and CA settings, traffic switches. `config` does not reach this container. |
| assistant.extraEnvFromSecrets | list | `[]` | Extra Secrets loaded into the assistant container (envFrom). The agent can read every key in them. |
| assistant.resources | object | `{"requests":{"cpu":"50m","ephemeral-storage":"256Mi","memory":"512Mi"}}` | Resources of the assistant container, which runs one agent per open conversation. Your keys merge with these; set one to `null` to drop it. |
| assistant.secretKeys | list | `["CLAUDE_CODE_OAUTH_TOKEN","ANTHROPIC_API_KEY","ANTHROPIC_AUTH_TOKEN"]` | Keys of the chart's Secret (or `secrets.existingSecretName`) that the assistant container gets as its model credential. Missing keys are skipped, and the container gets no other key from that Secret. |
| automountServiceAccountToken | bool | `false` | Don't mount the ServiceAccount token; interbox never calls the Kubernetes API. |
| config | object | `{"AIDBOX_URL":"http://aidbox:8080","INTERBOX_WORKSPACE_POLL_MS":"5000","MLLP_HOST":"0.0.0.0","MLLP_PORT":"2575"}` | Non-secret env → ConfigMap (envFrom). Keys are env var names; `DATABASE_URL`, `API_PORT`, `INTERBOX_INSTANCE_ID`, `INTERBOX_WEBHOOK_PORT` and `INTERBOX_WORKSPACE_CACHE` fail the render. `INTERBOX_WORKSPACE_GIT_URL` and `INTERBOX_PUBLIC_URL` are required. `MLLP_HOST` and `MLLP_PORT` feed the workspace's MLLP source. |
| database.createDatabase | bool | `true` | The engine creates the `interbox` db on boot (`DATABASE_URL` user needs `CREATEDB`). `false` sets `INTERBOX_SKIP_ENSURE_DB`: pre-create the db yourself. |
| deploymentAnnotations | object | `{}` | Deployment annotations. |
| extraEnvFromConfigMaps | list | `[]` | Extra ConfigMaps to load env from (envFrom). |
| extraEnvFromSecrets | list | `[]` | Extra Secrets to load env from (envFrom). |
| fullnameOverride | string | `""` | Override the full resource name (default: the chart name). |
| image.digest | string | `""` | Image digest; wins over `tag`. |
| image.pullPolicy | string | `"Always"` | Image pull policy. `Always` refreshes the moving `edge` tag; use `IfNotPresent` once pinned. |
| image.repository | string | `"healthsamurai/interbox"` | Image repository. |
| image.tag | string | `""` | Image tag (default: `.Chart.AppVersion`). Pin a release for prod. |
| imagePullSecrets | list | `[]` | Image pull secrets for a private registry. |
| ingress.annotations | object | `{}` | Ingress annotations. |
| ingress.className | string | `""` | Ingress class name. |
| ingress.enabled | bool | `false` | Dashboard/API Ingress. Use an internal ingress class only; never expose it publicly. |
| ingress.host | string | `"interbox.example.com"` | Ingress host. |
| ingress.path | string | `"/"` | Ingress path. AWS ALB and GKE gce want `/*` with `pathType: ImplementationSpecific`. |
| ingress.pathType | string | `"Prefix"` | Ingress pathType (Prefix | ImplementationSpecific | Exact). |
| ingress.tls | list | `[]` | Ingress TLS blocks. |
| mllp | object | `{}` | Deprecated: the name of `tcp` before chart 0.5.0, kept so that a deployment's values go on working. A key set here overrides the same key under `tcp`, and `mllp.port` stands for a `tcp.ports` of that one port. Move each key to `tcp` and remove it here. |
| nameOverride | string | `""` | Override the chart name used in resource names. |
| networkPolicy.dashboardFrom | list | `[]` | NetworkPolicyPeers allowed to reach the dashboard/API port. Empty = none; `kubectl port-forward` still works. |
| networkPolicy.enabled | bool | `false` | Render an ingress-only NetworkPolicy for the pod. Egress stays open. |
| networkPolicy.tcpFrom | list | `[]` | NetworkPolicyPeers allowed to reach the TCP ports. Empty = any source. |
| networkPolicy.webhookFrom | list | `[]` | NetworkPolicyPeers allowed to reach the webhook port, e.g. the Aidbox pods. Empty = any source. |
| nodeSelector | object | `{}` | Node selector for scheduling. |
| podAnnotations | object | `{}` | Pod annotations. |
| preStopDelaySeconds | int | `5` | Seconds the kubelet waits in `preStop` (the built-in `sleep` action, Kubernetes 1.30+), so Service routing drains before shutdown. Counts toward `terminationGracePeriodSeconds` and must stay below it; `0` turns it off. |
| priorityClassName | string | `""` | Pod priority class, so the scheduler doesn't preempt the interbox pods for less important work. |
| probe.liveness | object | `{"failureThreshold":3,"periodSeconds":20,"timeoutSeconds":5}` | Liveness probe. |
| probe.path | string | `"/api/health"` | Default HTTP path for every probe of the main pods. A probe's own `path` wins. The workspace service uses `/api/health` for every probe and takes the other probe settings. |
| probe.readiness | object | `{"failureThreshold":3,"periodSeconds":10,"timeoutSeconds":3}` | Readiness probe. With an image tagged 2.5.0 or later it uses `/api/ready`, so only pods with bound listeners get traffic; otherwise it inherits `probe.path`. A `path` here wins. See the README. |
| probe.scheme | string | `"HTTP"` | Probe scheme (HTTP / HTTPS). |
| probe.startup | object | `{"failureThreshold":60,"initialDelaySeconds":10,"periodSeconds":10}` | Startup probe, for the main pods and the workspace service. Generous: the workspace service clones, installs and builds the workspace on its first start. |
| replicaCount | int | `1` | Pod replicas. Every ready replica gets traffic, and a lease in Postgres picks the one that processes. Add replicas for availability, not throughput. `0` also stops the workspace service. |
| resources | object | `{"requests":{"ephemeral-storage":"1Gi"}}` | Resources of each main pod. The main pods load published builds; `workspaceService.resources` covers the workspace build. `ephemeral-storage` covers the unpacked builds, the container filesystem and the logs: the request keeps the pod off a node with less free disk. Add `limits.ephemeral-storage` for a cap; Kubernetes evicts a pod that outgrows it, and rejects the pod when the limit is below the request, so lower `requests.ephemeral-storage` with it. Your keys merge with these; set one to `null` to drop it. |
| route.main.additionalRules | list | `[]` | Rules rendered ahead of the rule to the Service. Templated. |
| route.main.annotations | object | `{}` | Route annotations. Templated. |
| route.main.enabled | bool | `false` | Render a Gateway API HTTPRoute to the dashboard/API Service. Each key under `route` is one route; `main` takes the release's full name, others add `-<key>`. Needs the Gateway API CRDs and a Gateway. |
| route.main.filters | list | `[]` | Filters of the rule that sends traffic to the Service. |
| route.main.hostnames | list | `[]` | Hostnames the route matches. Templated. |
| route.main.httpsRedirect | bool | `false` | Replace the rule to the Service with a 301 redirect to HTTPS, for a route on an HTTP listener. |
| route.main.labels | object | `{}` | Extra route labels. |
| route.main.matches | list | `[{"path":{"type":"PathPrefix","value":"/"}}]` | Request matches of the rule that sends traffic to the Service. |
| route.main.parentRefs | list | `[]` | Gateways the route attaches to. Required when `enabled`. |
| route.main.timeouts | object | `{}` | Timeouts of the rule that sends traffic to the Service, e.g. `request: 10s`. |
| secrets | object | `{"AIDBOX_CLIENT_SECRET":"","ANTHROPIC_API_KEY":"","CLAUDE_CODE_OAUTH_TOKEN":"","DATABASE_URL":"","INTERBOX_AUTH_ADMIN_PASSWORD":"","INTERBOX_AUTH_CLIENT_SECRET":"","INTERBOX_DB_DATABRICKS_CLIENT_SECRET":"","INTERBOX_LICENSE":"","INTERBOX_WORKSPACE_GIT_KEY":"","existingSecretName":""}` | Secret env → Secret (envFrom). Keys are env var names; empty ones are skipped. `DATABASE_URL` is required. The dashboard also needs `INTERBOX_AUTH_ADMIN_PASSWORD` unless `INTERBOX_AUTH_ADMIN_ENABLED` is `false` (OIDC only; see PREREQUISITES.md). `secrets.data.<KEY>` is deprecated; a flat key wins. |
| secrets.existingSecretName | string | `""` | Pre-provisioned Secret to use instead of rendering one (External Secrets Operator, sealed-secrets, …). |
| securityContext | object | `{"allowPrivilegeEscalation":false,"capabilities":{"drop":["ALL"]},"runAsGroup":1000,"runAsNonRoot":true,"runAsUser":1000,"seccompProfile":{"type":"RuntimeDefault"}}` | Container securityContext. The image runs as non-root `bun` (uid 1000) and writes to HOME and `/tmp`. |
| service.annotations | object | `{}` | Dashboard/API Service annotations. |
| service.port | int | `3001` | Port of the dashboard/API Service. It forwards to `apiPort`. |
| service.type | string | `"ClusterIP"` | Dashboard/API Service type. |
| serviceAccount.annotations | object | `{}` | ServiceAccount annotations. |
| serviceAccount.create | bool | `false` | Create a ServiceAccount for the pod. |
| serviceAccount.name | string | `""` | ServiceAccount name (default: the fullname when `create` is true). |
| strategy | object | `{"rollingUpdate":{"maxSurge":1,"maxUnavailable":0},"type":"RollingUpdate"}` | Deployment strategy. The default starts a new pod and waits for it to be ready before it stops an old one. `type: Recreate` drops `rollingUpdate` and stops every old pod first. |
| tcp.enabled | bool | `true` | Expose raw TCP ports for the workspace's sources that listen on a port of their own: `mllpSource`, HL7v2 over MLLP. |
| tcp.ports | list | `[2575]` | TCP ports the Service carries, each one listed. A source in the workspace is reachable when it listens on a listed port, and a listed port no source listens on refuses connections. The Service and the NetworkPolicy carry every one. The first is the pod's named container port, so changing it restarts the pods; adding or removing another restarts no pod and edits the load balancer. See "Several MLLP sources" in the README. |
| tcp.service.annotations | object | `{}` | Service annotations. Without the cloud's internal-LB annotation (see values-aks.yaml), most clouds give the LoadBalancer a public IP. |
| tcp.service.externalTrafficPolicy | string | `"Local"` | `Local` keeps the sender's source IP. Empty = `Cluster`. |
| tcp.service.loadBalancerIP | string | `""` | Static LB IP, a stable VPN/firewall target. Empty = dynamic. Kubernetes deprecated the field; prefer a cloud annotation. |
| tcp.service.loadBalancerSourceRanges | list | `[]` | Sender CIDRs allowed to reach the LB. |
| tcp.service.name | string | `""` | Name of the Service. Empty keeps `<fullname>-mllp`, its name before chart 0.5.0. Another name makes a new Service and removes the old one: on a running deployment the cloud replaces the load balancer, open connections drop, and an address that is not pinned changes. Set it at the first install, or see "Upgrading from chart 0.4.x" in the README. |
| tcp.service.type | string | `"LoadBalancer"` | Service type. Raw TCP, so not an Ingress. |
| terminationGracePeriodSeconds | int | `30` | Grace period for in-flight messages to persist and ACK before SIGKILL. |
| tolerations | list | `[]` | Tolerations for scheduling. |
| verticalPodAutoscaler.controlledResources | list | `[]` |  |
| verticalPodAutoscaler.controlledValues | string | `""` |  |
| verticalPodAutoscaler.enabled | bool | `false` |  |
| verticalPodAutoscaler.maxAllowed | object | `{}` |  |
| verticalPodAutoscaler.minAllowed | object | `{}` |  |
| verticalPodAutoscaler.updatePolicy.minReplicas | int | `1` | Lets the updater act on the single pod; by default it skips workloads with fewer than 2 replicas. `null` keeps that default. |
| verticalPodAutoscaler.updatePolicy.updateMode | string | `"Initial"` |  |
| volumeMounts | list | `[]` | Extra container volume mounts for the main pods. |
| volumes | list | `[]` | Extra volumes for the main pods. A ReadWriteOnce volume needs `strategy: {type: Recreate}`. |
| webhook.enabled | bool | `false` | Expose the webhook port: a container port, `INTERBOX_WEBHOOK_PORT`, and the `interbox-webhook` Service, always ClusterIP whatever `service.type` is. One port serves every `webhookSource` and every `pullSender`; the engine routes each request to its pipeline by `path`. Turn it on when the workspace declares either: while it is off, the engine still listens on `webhook.port` for them, but no Service carries the port. |
| webhook.port | int | `3002` | Webhook port. The chart always sets `INTERBOX_WEBHOOK_PORT` on the container from it, whether `enabled` is on or off. Set the port here only: `config.INTERBOX_WEBHOOK_PORT` fails the render, a different value in an extra ConfigMap rejects startup, and one in a Secret is ignored. |
| workspaceService.persistence.enabled | bool | `false` | Keep the workspace service's checkout on a ReadWriteOnce PersistentVolumeClaim, so edits nobody pushed survive a restart. It needs a default StorageClass or `storageClass`; a claim that stays Pending means no build is ever published. `false` keeps the checkout on an `emptyDir`, and a restart clones the branch again. |
| workspaceService.persistence.size | string | `"5Gi"` | PVC size. |
| workspaceService.persistence.storageClass | string | `""` | PVC `storageClassName`. Empty = the cluster default. |
| workspaceService.podSecurityContext | object | `{"fsGroup":1000,"fsGroupChangePolicy":"OnRootMismatch"}` | Pod securityContext of the workspace service, set only with `persistence.enabled`: a cloud volume starts root-owned, and `fsGroup` lets the non-root user write it. On OpenShift set the group the project allows, or `null` to drop it. |
| workspaceService.resources | object | `{"requests":{"cpu":"100m","ephemeral-storage":"1Gi","memory":"768Mi"}}` | Resources of the workspace service pod, which runs `bun install` and the workspace build. Your keys merge with these; set one to `null` to drop it. |
| workspaceService.verticalPodAutoscaler.containers | object | `{"assistant":{},"workspace":{}}` | Policy per container, keyed `workspace` and `assistant`: `mode`, `controlledResources`, `controlledValues`, `minAllowed`, `maxAllowed`. `mode: "Off"` leaves a container out. |
| workspaceService.verticalPodAutoscaler.enabled | bool | `false` | Add a `VerticalPodAutoscaler` for the workspace service pod. The cluster needs VPA installed. |
| workspaceService.verticalPodAutoscaler.updatePolicy.minReplicas | int | `1` | Lets the updater act on the single pod; by default it skips workloads with fewer than 2 replicas. `null` keeps that default. |
| workspaceService.verticalPodAutoscaler.updatePolicy.updateMode | string | `"Initial"` | `Initial` sizes a pod only when it starts. An eviction (`Recreate`, `InPlaceOrRecreate`) restarts the pod: it drops open assistant conversations, and on an `emptyDir` it loses edits nobody pushed. |
