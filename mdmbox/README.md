# mdmbox

Probabilistic record matching service by Health Samurai

![Version: 0.1.5](https://img.shields.io/badge/Version-0.1.5-informational?style=flat-square) ![Type: application](https://img.shields.io/badge/Type-application-informational?style=flat-square) ![AppVersion: latest](https://img.shields.io/badge/AppVersion-latest-informational?style=flat-square)

## Installation

The default image is `healthsamurai/mdmbox:latest`, which follows the newest published release. To stay on a selected monthly version, set `image.tag` to `YYMM`; to pin a release, use an exact published `YYMM.N` tag or set `image.digest`. The default `image.pullPolicy: Always` checks for an updated image whenever a pod starts; restart the deployment to pick up an updated image. `edge` is a development image and must be selected explicitly.

The `app.kubernetes.io/version` label shows the selected image tag, including `latest`. The chart omits this label for digest-pinned images and for tags that exceed Kubernetes label limits. To identify the image actually running in a pod, inspect its `status.containerStatuses[].imageID`.

MDMbox needs a PostgreSQL 14+ database shared with Aidbox. Supply `BOX_DB_*` directly through `config` and `extraEnvFromSecrets`, or reuse Aidbox's ConfigMap and Secret through `aidboxConfigMap` and `aidboxSecret`.

The chart itself does not provision PostgreSQL — bring your own (managed service, an in-cluster operator, or the [bitnami/postgresql](https://artifacthub.io/packages/helm/bitnami/postgresql) chart).

MDMbox requires an active license for API access. For production, obtain a license JWT from the Aidbox portal and supply `MDMBOX_LICENSE` through a Secret. For local development, open `/mdmbox` on your public Aidbox URL, sign in, and select **Sign in to activate**. The browser-issued license is stored in the database and reused after restarts. See [License configuration](https://www.health-samurai.io/docs/mdmbox/config-reference#license).

### MDMbox-specific configuration

Non-secret MDMbox environment variables go under `config:`. The chart renders them into its own `ConfigMap` and loads them through `envFrom`:

```yaml
config:
  JAVA_OPTS: "-XX:MaxRAMPercentage=75"
  MDMBOX_DB_MAX_POOL_SIZE: "10"
  MDMBOX_DB_MIN_IDLE: "1"
  MDMBOX_BULK_DB_MAX_POOL_SIZE: "12"
  MDMBOX_BULK_DB_MIN_IDLE: "0"
  MDMBOX_BULK_DB_IDLE_TIMEOUT_MS: "60000"
```

MDMbox reads Aidbox's public base URL from the same `BOX_WEB_BASE_URL` variable. Reusing `aidboxConfigMap` supplies it automatically when present there; no separate MDMbox URL variable is needed. If you supply settings directly, set `config.BOX_WEB_BASE_URL` to the same address used by Aidbox, for example `https://aidbox.example.com`. The deprecated `AIDBOX_BASE_URL` alias is also accepted; `BOX_WEB_BASE_URL` takes precedence when both are present.

The address is required at runtime and has no default; an unset, empty, or invalid value prevents MDMbox startup. Use an absolute HTTP(S) URL without a query or fragment; a deployment path is supported. MDMbox uses it for the **Activate Aidbox** link and `fullUrl` values in `$match` and `$referencing` results. It does not configure the database connection. Helm does not inspect the contents of externally managed ConfigMaps and Secrets. See [Aidbox URL configuration](https://www.health-samurai.io/docs/mdmbox/config-reference#aidbox-url).

Database connection settings can be shared with Aidbox, while MDMbox connection pools are sized independently. `MDMBOX_DB_*` settings control the main pool for API and admin traffic. `MDMBOX_BULK_DB_*` settings control a separate pool for matching workers; the idle timeout is in milliseconds. Include both pools when sizing PostgreSQL's connection limit.

For images that support `MDMBOX_LOG_LEVEL`, set the application log level without adding JVM options:

```yaml
config:
  MDMBOX_LOG_LEVEL: "debug"
```

Accepted levels are `trace`, `debug`, `info`, `warn`, `error`, and `off`, case-insensitively. An empty or unsupported value prevents startup. When unset, existing log settings remain effective (normally `info`). This setting requires an MDMbox image with support for the variable; updating the chart alone does not add it, and older images ignore it. Separate stdout streams configured through `BOX_OBSERVABILITY_STDOUT_LOG_LEVEL`, `BOX_OBSERVABILITY_STDOUT_PRETTY_LOG_LEVEL`, or `BOX_OBSERVABILITY_STDOUT_GOOGLE_LOG_LEVEL` remain independently controlled.

See the [Configuration reference](https://www.health-samurai.io/docs/mdmbox/config-reference) for the full environment variable list, defaults, and accepted values, including:

- Authentication: `MDMBOX_AUTH_ENABLED` (enabled by default), `MDMBOX_ADMIN_ID` / `MDMBOX_ADMIN_PASSWORD`, and `MDMBOX_API_CLIENT_ID` / `MDMBOX_API_CLIENT_SECRET`.
- Matching and FHIR: `MDMBOX_MATCH_DEFAULT_COUNT`, `MDMBOX_TEFCA_MODE`, and `MDMBOX_DEFAULT_FHIR_RELEASE`.
- Merge and unmerge algorithms: `MDMBOX_BUILT_IN_ALGORITHMS`, `MDMBOX_ALGORITHM_GIT_URL`, `MDMBOX_ALGORITHM_GIT_REF`, `MDMBOX_ALGORITHM_GIT_USERNAME`, `MDMBOX_ALGORITHM_GIT_TOKEN_FILE`, and `MDMBOX_ALGORITHM_GIT_CA_FILE`. Token and CA file paths must refer to files mounted through `volumes` and `volumeMounts`; `envFrom` does not mount files.
- HTTP: `MDMBOX_HTTP_HOST`; set the port through `service.port`, which supplies `MDMBOX_HTTP_PORT` for the container and keeps the Service and probes aligned.
- Monitoring: MDMbox `2610.0` and later serve Prometheus metrics on the `metrics` port of the application Service. The default `ClusterIP` keeps both ports in the cluster. Choosing `NodePort` or `LoadBalancer` also exposes the unauthenticated metrics port through that Service. Restrict its network access to trusted clients or set `metrics.enabled: false`. For Prometheus Operator, set `metrics.serviceMonitor.enabled: true` and supply labels matching your Prometheus selector.

### MDMbox secrets

Keep the license and credentials in a Secret, referenced through `extraEnvFromSecrets`. This Secret can be separate from the shared Aidbox database Secret:

```yaml
apiVersion: v1
kind: Secret
metadata:
  name: mdmbox-secrets
  namespace: aidbox
type: Opaque
stringData:
  MDMBOX_LICENSE: "<license JWT>"
  MDMBOX_ADMIN_ID: "mdmbox-admin"
  MDMBOX_ADMIN_PASSWORD: "<admin password>"
  MDMBOX_API_CLIENT_ID: "mdmbox-api"
  MDMBOX_API_CLIENT_SECRET: "<API client secret>"
```

Create the Secret before starting MDMbox, replacing the placeholders and using the Helm release's namespace. Reference its name in your Helm values:

```yaml
extraEnvFromSecrets:
  - mdmbox-secrets
```

The entries above are optional: omit `MDMBOX_LICENSE` for browser activation, and omit a credential pair when using an existing Aidbox User or Client. When bootstrapping credentials, supply both members of each pair. See [Authentication](https://www.health-samurai.io/docs/mdmbox/authentication). Do not put these secret values in `config`, which creates a plain ConfigMap.

### Environment variable precedence

The chart loads environment sources in this order, skipping optional references that are unset:

1. The MDMbox ConfigMap generated from `config`.
2. `aidboxConfigMap`.
3. `aidboxSecret`.
4. `extraEnvFromConfigMaps`, in list order.
5. `extraEnvFromSecrets`, in list order.

For duplicate variable names, the last source wins. For example, `JAVA_OPTS` in the shared Aidbox ConfigMap replaces `config.JAVA_OPTS`; an MDMbox-specific ConfigMap or Secret in the extra sources can supply the final override. See [Kubernetes environment sources](https://kubernetes.io/docs/reference/kubernetes-api/workload-resources/pod-v1/#environment-variables).

`MDMBOX_HTTP_PORT` is set explicitly from `service.port` and takes precedence over all `envFrom` sources. Changes to `config` trigger a pod rollout on Helm upgrade. After changing an externally managed ConfigMap or Secret, restart the deployment so containers read the new values.

### Explicit database configuration

Create a `Secret` with the database credentials (and optionally other `BOX_DB_*` values) and reference it via `extraEnvFromSecrets`. Non-secret `BOX_DB_*` values can live in `config`:

```yaml
config:
  BOX_WEB_BASE_URL: "https://aidbox.example.com"
  BOX_DB_HOST: postgres
  BOX_DB_PORT: "5432"
  BOX_DB_DATABASE: aidbox

extraEnvFromSecrets:
  - mdmbox-db   # contains BOX_DB_USER, BOX_DB_PASSWORD
  - mdmbox-secrets   # contains MDMBOX_LICENSE and optional authentication settings
```

### Alongside Aidbox

Reuse the `ConfigMap` and `Secret` your Aidbox already has — point the chart at them via `aidboxConfigMap` / `aidboxSecret`. Include the public `BOX_WEB_BASE_URL` along with the shared database settings in the ConfigMap. They are loaded into the pod via `envFrom`:

```yaml
aidboxConfigMap: <ConfigMap with BOX_DB_HOST, BOX_DB_PORT, BOX_DB_DATABASE, BOX_WEB_BASE_URL>
aidboxSecret: <Secret with BOX_DB_USER, BOX_DB_PASSWORD>

extraEnvFromSecrets:
  - mdmbox-secrets
```

MDMbox and Aidbox then share the same PostgreSQL instance and FHIR data.

Open the Admin UI at `/mdmbox` on the public Aidbox URL. Aidbox forwards requests to the MDMbox Service. The application's default endpoint, `http://mdmbox:3000/api/aidbox-app-proxy`, works for a Service named `mdmbox` on port `3000` in the same namespace as Aidbox. If the Service name, port or namespace differs, set `config.MDMBOX_AIDBOX_APP_ENDPOINT_URL` to its address as seen by Aidbox. For example, for release `matching` in namespace `records`:

```yaml
service:
  port: 8080
config:
  MDMBOX_AIDBOX_APP_ENDPOINT_URL: http://matching-mdmbox.records:8080/api/aidbox-app-proxy
```

### Install

```console
helm repo add healthsamurai https://healthsamurai.github.io/helm-charts

helm upgrade --install mdmbox healthsamurai/mdmbox \
  --namespace aidbox \
  --values /path/to/values.yaml
```

All referenced ConfigMaps and Secrets must exist in the release namespace. To reuse an existing Aidbox ConfigMap or Secret, set `--namespace` to the Aidbox namespace.

## Replicas

The chart defaults to one pod. For two pods, set `replicaCount: 2` and point both at the same PostgreSQL database. With autoscaling enabled, `autoscaling.minReplicas` and `autoscaling.maxReplicas` set the range.

On MDMbox `2610.0`, a [Bulk matching job](https://www.health-samurai.io/docs/mdmbox/bulk-match#resume-a-stopped-job) interrupted by the loss of its pod becomes `failed` and requires a new **Start**. This applies to both `RollingUpdate` and `Recreate`. Before rollout, let the job finish or use **Stop** and wait for `paused`. See [Updating MDMbox](https://www.health-samurai.io/docs/mdmbox/deployment/updating-mdmbox) for version-specific guidance on Bulk matching and Model builder jobs.

## Continuous matching upgrades

One pod owns each active Continuous matching process. During a rolling update, another pod resumes the process with its saved model version after the owner stops. Any running instance can handle Continuous matching API and Admin UI commands. With `Recreate`, matching waits until a replacement pod starts. PostgreSQL continues to capture source changes while the capture trigger is installed. If initial preparation was interrupted, the replacement restarts the build.

```yaml
updateStrategy:
  type: RollingUpdate
  rollingUpdate:
    maxSurge: 1
    maxUnavailable: 0
terminationGracePeriodSeconds: 60
```

Size PostgreSQL's connection budget for all pods, including additional pods during an update, and increase `terminationGracePeriodSeconds` if application shutdown needs longer. When scaling down, the remaining pods need enough bulk pool capacity to resume the processes whose owners stop. See [Continuous matching deployment requirements](https://www.health-samurai.io/docs/mdmbox/continuous-matching#deployment-and-upgrades).

## Values

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| affinity | object | `{}` |  |
| aidboxConfigMap | string | `""` | Name of an existing Aidbox ConfigMap with BOX_DB_* and BOX_WEB_BASE_URL env vars (e.g. BOX_DB_HOST, BOX_DB_PORT, BOX_DB_DATABASE). Optional — convenience hook when you already have an Aidbox ConfigMap. Otherwise, supply the shared settings through config and extraEnvFromSecrets. |
| aidboxSecret | string | `""` | Name of an existing Secret with BOX_DB_USER, BOX_DB_PASSWORD. Optional — same shared-Aidbox convenience as aidboxConfigMap. Otherwise, use extraEnvFromSecrets to load your database credentials. |
| autoscaling.enabled | bool | `false` |  |
| autoscaling.maxReplicas | int | `100` |  |
| autoscaling.minReplicas | int | `1` |  |
| autoscaling.targetCPUUtilizationPercentage | int | `80` |  |
| config | object | `{"JAVA_OPTS":"-XX:MaxRAMPercentage=75"}` | Non-secret MDMbox environment variables rendered into the chart's ConfigMap (for example JAVA_OPTS, MDMBOX_LOG_LEVEL, MDMBOX_DB_* and MDMBOX_BULK_DB_*). Non-secret BOX_DB_* values for the shared Aidbox database can also be supplied here. BOX_WEB_BASE_URL is required at runtime; reuse it from aidboxConfigMap or supply it here. Use extraEnvFromSecrets for the license and credentials. Aidbox and extra envFrom sources override duplicate keys from this ConfigMap. MDMBOX_HTTP_PORT is set explicitly from service.port and overrides envFrom. |
| extraEnvFromConfigMaps | list | `[]` | Names of additional ConfigMaps loaded via envFrom after config and the Aidbox sources. Later sources override earlier sources with the same key. |
| extraEnvFromSecrets | list | `[]` | Names of additional Secrets loaded last via envFrom, in list order. Use for MDMBOX_LICENSE, MDMBOX_ADMIN_PASSWORD, MDMBOX_API_CLIENT_SECRET, and database credentials when not supplied by aidboxSecret. |
| fullnameOverride | string | `""` |  |
| image.digest | string | `""` |  |
| image.pullPolicy | string | `"Always"` | Check the registry when a pod starts so latest and monthly tags pick up updates. |
| image.repository | string | `"healthsamurai/mdmbox"` |  |
| image.tag | string | `""` | Overrides appVersion (latest by default). Use YYMM for a monthly release or YYMM.N for an exact release. |
| imagePullSecrets | list | `[]` |  |
| ingress.annotations | object | `{}` |  |
| ingress.className | string | `""` |  |
| ingress.enabled | bool | `false` |  |
| ingress.hosts[0].host | string | `"mdmbox.local"` |  |
| ingress.hosts[0].paths[0].path | string | `"/"` |  |
| ingress.hosts[0].paths[0].pathType | string | `"ImplementationSpecific"` |  |
| ingress.tls | list | `[]` |  |
| livenessProbe.failureThreshold | int | `10` |  |
| livenessProbe.httpGet.path | string | `"/healthz"` |  |
| livenessProbe.httpGet.port | string | `"main"` |  |
| livenessProbe.periodSeconds | int | `10` |  |
| metrics | object | `{"enabled":true,"port":9464,"serviceMonitor":{"enabled":false,"interval":"30s","labels":{}}}` | Prometheus listener and port on the application Service (MDMbox 2610.0+). With NodePort or LoadBalancer, both HTTP and metrics use that Service type. Restrict metrics access to trusted monitoring clients. |
| nameOverride | string | `""` |  |
| nodeSelector | object | `{}` |  |
| podAnnotations | object | `{}` |  |
| podLabels | object | `{}` |  |
| podSecurityContext | object | `{}` |  |
| readinessProbe.failureThreshold | int | `5` |  |
| readinessProbe.httpGet.path | string | `"/readyz"` |  |
| readinessProbe.httpGet.port | string | `"main"` |  |
| readinessProbe.periodSeconds | int | `10` |  |
| readinessProbe.successThreshold | int | `1` |  |
| replicaCount | int | `1` | Number of MDMbox pods when autoscaling is disabled. |
| resources.requests.cpu | string | `"500m"` |  |
| resources.requests.memory | string | `"1Gi"` |  |
| securityContext | object | `{}` |  |
| service.port | int | `3000` |  |
| service.type | string | `"ClusterIP"` |  |
| serviceAccount.annotations | object | `{}` |  |
| serviceAccount.automount | bool | `true` |  |
| serviceAccount.create | bool | `false` |  |
| serviceAccount.name | string | `""` |  |
| startupProbe.failureThreshold | int | `90` |  |
| startupProbe.httpGet.path | string | `"/readyz"` |  |
| startupProbe.httpGet.port | string | `"main"` |  |
| startupProbe.initialDelaySeconds | int | `20` |  |
| startupProbe.periodSeconds | int | `5` |  |
| terminationGracePeriodSeconds | int | `60` | Time in seconds allowed for workers and other application components to stop before forced termination. |
| tolerations | list | `[]` |  |
| updateStrategy | object | `{"rollingUpdate":{"maxSurge":1,"maxUnavailable":0},"type":"RollingUpdate"}` | Use RollingUpdate for routine upgrades. Recreate stops all old pods before starting replacements. Even with multiple replicas, the MDMbox API and Admin UI are unavailable until the first replacement pod is ready. |
| volumeMounts | list | `[]` |  |
| volumes | list | `[]` |  |
