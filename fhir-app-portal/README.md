# fhir-app-portal

Smartbox FHIR App Portal — serves the Admin and Developer portals from a single image (two ports)

![Version: 0.2.0](https://img.shields.io/badge/Version-0.2.0-informational?style=flat-square) ![Type: application](https://img.shields.io/badge/Type-application-informational?style=flat-square) ![AppVersion: 2611](https://img.shields.io/badge/AppVersion-2611-informational?style=flat-square)

**fhir-app-portal** is the Smartbox web front door for a payer's CMS-0057-F APIs: the **Admin
portal** (plan staff: app gallery and approvals, members, consent, settings, branding, MPF
provider-directory publishing) and the **Developer portal** (third-party developers: register
apps, sandbox access, documentation). One image runs both: nginx serves the admin SPA on
port 8095 and the developer SPA on 8096 and proxies `/api` to a Node backend on 8081. The backend
talks to two [Aidbox](https://www.health-samurai.io/docs/aidbox) instances — **admin**
(production data) and **sandbox** (developer/test data) — and users log in through Aidbox
(OAuth 2.0 authorization code + PKCE).

The chart deploys one `Deployment`, its `ConfigMap`, a `ClusterIP` `Service` with the two portal
ports, and either two Gateway API `HTTPRoute`s (default) or one `Ingress`.

## How it works

```
browser ──HTTPS──▶ Gateway / Ingress ──▶ fhir-app-portal:8095 (admin)  ──/api──▶ backend:8081 ──▶ aidbox-admin-api
                                     └─▶ fhir-app-portal:8096 (dev)                              └─▶ aidbox-sandbox-api
browser ──HTTPS──▶ aidbox.example.com / aidbox-sandbox.example.com   (login pages, OAuth redirects)
```

- The container writes the `config.*` URLs into each SPA's runtime config at startup (no
  rebuild per environment) and the backend reads the same variables.
- The backend authenticates users against Aidbox with the OAuth clients
  `AIDBOX_ADMIN_CLIENT_ID` / `AIDBOX_DEV_CLIENT_ID`, and performs system calls with the
  client-credentials clients `ADMIN_API_CLIENT_ID` / `DEVELOPER_API_CLIENT_ID` (secrets in the
  Secret). The sandbox Aidbox trusts admin-portal tokens through a `TokenIntrospector`, which is
  why it needs the admin Aidbox's public URL and in-cluster URL.
- Because `fullname` defaults to the chart name, the Service is always `fhir-app-portal`.

## Prerequisites

The chart creates **no** Aidbox resources, **no** Secret and **no** Gateway. Before `helm install`:

**1. Two Aidbox instances** reachable from the cluster (`AIDBOX_ADMIN_URL`, `AIDBOX_DEV_URL`),
each bootstrapped with the Smartbox init bundle: the OAuth clients, the system clients and their
access policies, the cross-instance `TokenIntrospector`, search parameters and settings
documents. The [`payerbox`](../payerbox) umbrella chart ships both bundles
(`payerbox/files/aidbox-admin-init-bundle.json`, `aidbox-sandbox-init-bundle.json`) and renders
their `${VAR}` placeholders (portal URLs, the admin Aidbox URLs, client secrets) on every Aidbox
pod start. For a standalone install, take those two files, substitute the placeholders yourself
and load them with `BOX_INIT_BUNDLE`. The clients the portal expects:

| Aidbox | Client | Used for | Secret |
|---|---|---|---|
| admin | `smartbox-admin-portal` | user login on the admin portal | — (public client, PKCE) |
| admin | `admin-api` | backend system calls (`client_credentials`) | `ADMIN_API_CLIENT_SECRET` |
| sandbox | `smartbox-developer-portal` | user login on the developer portal | — |
| sandbox | `developer-api` | backend system calls (`client_credentials`) | `DEVELOPER_API_CLIENT_SECRET` |

**2. A Secret** in the release namespace, loaded into the pod with `envFrom`. Default name
`fhir-app-portal-secrets` (override with `secrets.existingSecretName`). Keys:

| Key | Value |
|---|---|
| `SESSION_SECRET` | random string signing the session cookies |
| `ADMIN_API_CLIENT_SECRET` | secret of `Client/admin-api` on the admin Aidbox — the same value as in the admin Aidbox's own Secret |
| `DEVELOPER_API_CLIENT_SECRET` | secret of `Client/developer-api` on the sandbox Aidbox — the same value as in the sandbox Aidbox's own Secret |

```bash
kubectl -n payerbox create secret generic fhir-app-portal-secrets \
  --from-literal=SESSION_SECRET="$(openssl rand -hex 32)" \
  --from-literal=ADMIN_API_CLIENT_SECRET='<secret of Client/admin-api>' \
  --from-literal=DEVELOPER_API_CLIENT_SECRET='<secret of Client/developer-api>'
```

Create it with `kubectl`, SOPS / Sealed Secrets, External Secrets Operator or the Secrets Store
CSI driver — the chart only needs the resulting Secret object. For the whole stack see
[payerbox PREREQUISITES §2](../payerbox/PREREQUISITES.md#2-secrets).

**3. Exposure** — a Gateway API `Gateway` with HTTPS listeners for `portalHost` and
`sandboxHost` (default), or an ingress controller plus cert-manager / a TLS Secret
(alternative). Details: [PREREQUISITES.md](./PREREQUISITES.md).

## Installation

`values.yaml` — hostnames, the URLs the portal advertises, the Gateway, optional branding:

```yaml
portalHost: portal.example.com
sandboxHost: portal-sandbox.example.com
route:
  portal:     { parentRefs: [ { name: main-gateway, namespace: gateway-system } ] }
  dev-portal: { parentRefs: [ { name: main-gateway, namespace: gateway-system } ] }
config:
  CORS_ORIGINS: "https://portal.example.com,https://portal-sandbox.example.com"
  ADMIN_FRONTEND_URL: "https://portal.example.com"
  DEVELOPER_FRONTEND_URL: "https://portal-sandbox.example.com"
  AIDBOX_ADMIN_URL: "http://aidbox-admin-api"              # in-cluster
  AIDBOX_DEV_URL: "http://aidbox-sandbox-api"              # in-cluster
  AIDBOX_ADMIN_PUBLIC_URL: "https://aidbox.example.com"    # both admin keys: same value
  ADMIN_AIDBOX_PUBLIC_URL: "https://aidbox.example.com"
  AIDBOX_DEV_PUBLIC_URL: "https://aidbox-sandbox.example.com"       # both sandbox keys: same value
  DEVELOPER_AIDBOX_PUBLIC_URL: "https://aidbox-sandbox.example.com"
  # Optional branding (locks the matching Admin UI setting when set):
  # APP_NAME: "Plan Central"
  # APP_LOGO: "https://www.example.com/logo.png"
  # APP_FAVICON: "https://www.example.com/favicon.ico"
image:
  tag: "2611"                                    # optional: pin a release instead of the chart's appVersion
```

```console
helm repo add healthsamurai https://healthsamurai.github.io/helm-charts

helm upgrade --install fhir-app-portal healthsamurai/fhir-app-portal \
  --namespace payerbox \
  --values values.yaml
```

Installing the whole stack instead? Put the same keys under `fhir-app-portal:` in the
[`payerbox`](../payerbox) values.

## Verify

```bash
kubectl -n payerbox get pods -l app=fhir-app-portal          # Running, READY 1/1
kubectl -n payerbox get httproute                            # both routes Accepted on the Gateway
curl -sI https://portal.example.com/health                   # 200 from nginx
```

Open `https://portal.example.com`, click **Sign in** — you should land on the admin Aidbox login
page and come back signed in.

| Symptom | Likely cause |
|---|---|
| `CreateContainerConfigError` | the Secret does not exist in the release namespace |
| backend exits with `SESSION_SECRET environment variable is required in production` / `AIDBOX_DEV_URL and AIDBOX_ADMIN_URL … required` | the key is missing from the Secret / `config` |
| login redirects to `localhost` or a wrong host | `ADMIN_FRONTEND_URL` / `*_AIDBOX_PUBLIC_URL` don't match the real hostnames, or the admin/sandbox public-URL pairs differ |
| login page shows, but returning yields 401 | `ADMIN_API_CLIENT_SECRET` / `DEVELOPER_API_CLIENT_SECRET` differ from the Aidbox `Client` secrets |
| browser console shows CORS errors on `/api` | `CORS_ORIGINS` doesn't list the portal origin |
| developer-portal sign-in fails although the admin portal works | the sandbox `TokenIntrospector` points at the wrong admin Aidbox URL (payerbox: `aidbox-sandbox.config.ADMIN_AIDBOX_PUBLIC_URL` / `AIDBOX_ADMIN_URL`) |
| `HTTPRoute` shows `Accepted: False` | `parentRefs` doesn't match the Gateway, or its listener doesn't admit routes from this namespace |

## Configuration

Non-secret settings go under `config.*` (one `ConfigMap`, `envFrom`); secrets into the Secret.

| Variable | Set by | Meaning |
|---|---|---|
| `ADMIN_FRONTEND_URL`, `DEVELOPER_FRONTEND_URL` | `config` | public URLs of the two portals (redirects, links, SPA base URL) |
| `CORS_ORIGINS` | `config` | comma-separated origins the backend accepts — the two portal URLs |
| `AIDBOX_ADMIN_URL`, `AIDBOX_DEV_URL` | `config` | admin / sandbox Aidbox as reached by the backend, in-cluster |
| `AIDBOX_ADMIN_PUBLIC_URL` + `ADMIN_AIDBOX_PUBLIC_URL` | `config` | public URL of the admin Aidbox — backend and admin SPA respectively; set both to the same value |
| `AIDBOX_DEV_PUBLIC_URL` + `DEVELOPER_AIDBOX_PUBLIC_URL` | `config` | public URL of the sandbox Aidbox — backend and developer SPA; set both to the same value |
| `AIDBOX_ADMIN_CLIENT_ID`, `AIDBOX_DEV_CLIENT_ID` | `config` | OAuth clients users log in with (`smartbox-admin-portal`, `smartbox-developer-portal`) |
| `ADMIN_API_CLIENT_ID`, `DEVELOPER_API_CLIENT_ID` | `config` | client-credentials clients for backend system calls (`admin-api`, `developer-api`) |
| `ADMIN_API_CLIENT_SECRET`, `DEVELOPER_API_CLIENT_SECRET` | Secret | their secrets |
| `SESSION_SECRET` | Secret | signs the session cookies |
| `APP_NAME`, `APP_LOGO`, `APP_FAVICON` | `config` | branding; when set they override and lock the matching Settings fields in the Admin UI |
| `MEMBER_CONSENT_REPRESENTATIVES_ENABLED` | `config` | `true` lets authorized representatives complete the member consent forms. Off by default since 2610 |
| `SERVICE_BASE_URLS_FILE` | `config` | path to a FHIR Bundle served as-is on `/service-base-urls`; mount it with `volumes` / `volumeMounts` |
| `NODE_ENV`, `DEPLOYMENT_MODE`, `PORTAL_BACKEND_PORT` | `config` | keep the defaults (`production`, `prod`, `8081`). Since 2610 `DEPLOYMENT_MODE` must be `prod`, or sign-in redirects to `localhost` |

### MPF provider directory

Off by default. `MPF_*` variables are described in
[MPF Pipeline](https://www.health-samurai.io/docs/payerbox/run-payerbox/provider-directory-pipeline).
In the chart it also needs a staging volume and, for a sync CronJob, the backend port:

```yaml
config:
  MPF_ENABLED: "true"
  MPF_OUTPUT_DIR: /mpf-output
service:
  exposeBackend: true        # http://fhir-app-portal:8081/admin/mpf/sync
volumes:
  - { name: mpf-output, emptyDir: {} }
volumeMounts:
  - { name: mpf-output, mountPath: /mpf-output }
resources:
  requests: { cpu: 10m, memory: 256Mi, ephemeral-storage: 4Gi }
  limits: { memory: 2Gi, ephemeral-storage: 10Gi }
```

`MPF_EXPORT_CLIENT_SECRET` goes into the Secret.

## Routing & TLS

**Gateway API (default).** `route.portal` and `route.dev-portal` render two `HTTPRoute`s
(hostnames `portalHost` / `sandboxHost`, backends `portal` 8095 / `dev-portal` 8096) attached to
the Gateway named in `parentRefs`. The chart does not create the Gateway; certificates come from
its listeners (cloud-managed, or cert-manager's Gateway integration).

**Ingress (alternative).** Disable the routes and enable the Ingress; hosts and TLS come from
`portalHost`, `sandboxHost` and `tlsSecretName`:

```yaml
route:
  portal: { enabled: false }
  dev-portal: { enabled: false }
ingress:
  enabled: true
  className: nginx
  # annotations default to ingress-nginx + cert-manager (cert-manager.io/cluster-issuer: letsencrypt)
tlsSecretName: fhir-portal-tls
```

Cluster requirements for either option are in [PREREQUISITES.md](./PREREQUISITES.md).

## Upgrading

- A new portal release = a new image tag (`image.tag`, or `image.digest` to pin). New releases may
  need new init-bundle entries on the Aidboxes — the payerbox chart carries them; standalone
  installs re-apply the bundles.
- `helm upgrade` keeps the Secret untouched (the chart never owns it).
- **Chart 0.2.0**: new `deploymentAnnotations`, `podLabels`, `volumes`, `volumeMounts` and
  `service.exposeBackend`.

## Values

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| config.ADMIN_AIDBOX_PUBLIC_URL | string | `"https://aidbox.example.com"` | Public URL of the admin Aidbox, written into the admin SPA's runtime config. Set to the same value as `AIDBOX_ADMIN_PUBLIC_URL`. |
| config.ADMIN_API_CLIENT_ID | string | `"admin-api"` | System `Client` (client_credentials) the backend uses on the admin Aidbox; its secret is `ADMIN_API_CLIENT_SECRET` in the Secret. |
| config.ADMIN_FRONTEND_URL | string | `"https://portal.example.com"` | Public URL of the admin portal (OAuth redirects, links, frontend base URL). |
| config.AIDBOX_ADMIN_CLIENT_ID | string | `"smartbox-admin-portal"` | Aidbox OAuth `Client` users log in with on the admin portal (authorization-code + PKCE); defined in the admin init bundle. |
| config.AIDBOX_ADMIN_PUBLIC_URL | string | `"https://aidbox.example.com"` | Public URL of the admin Aidbox, used by the backend for browser-facing OAuth URLs. Set to the same value as `ADMIN_AIDBOX_PUBLIC_URL`. |
| config.AIDBOX_ADMIN_URL | string | `"http://aidbox-admin-api"` | Admin Aidbox base URL as reached by the backend, in-cluster. |
| config.AIDBOX_DEV_CLIENT_ID | string | `"smartbox-developer-portal"` | Aidbox OAuth `Client` users log in with on the developer portal; defined in the sandbox init bundle. |
| config.AIDBOX_DEV_PUBLIC_URL | string | `"https://aidbox-sandbox.example.com"` | Public URL of the sandbox Aidbox for the backend. Set to the same value as `DEVELOPER_AIDBOX_PUBLIC_URL`. |
| config.AIDBOX_DEV_URL | string | `"http://aidbox-sandbox-api"` | Sandbox Aidbox base URL as reached by the backend, in-cluster. |
| config.APP_FAVICON | string | `""` | Favicon URL; empty = the image default. |
| config.APP_LOGO | string | `""` | Header logo image URL; empty = managed from Settings in the Admin UI. |
| config.APP_NAME | string | `"FHIR Access Portal"` | Portal title shown in the header and browser tab. |
| config.CORS_ORIGINS | string | `"https://portal.example.com,https://portal-sandbox.example.com"` | Comma-separated browser origins allowed by the backend — the two portal URLs. |
| config.DEPLOYMENT_MODE | string | `"prod"` | `prod` or `dev`; keep `prod` outside local development. |
| config.DEVELOPER_AIDBOX_PUBLIC_URL | string | `"https://aidbox-sandbox.example.com"` | Public URL of the sandbox Aidbox, written into the developer SPA's runtime config. Set to the same value as `AIDBOX_DEV_PUBLIC_URL`. |
| config.DEVELOPER_API_CLIENT_ID | string | `"developer-api"` | System `Client` (client_credentials) the backend uses on the sandbox Aidbox; its secret is `DEVELOPER_API_CLIENT_SECRET` in the Secret. |
| config.DEVELOPER_FRONTEND_URL | string | `"https://portal-sandbox.example.com"` | Public URL of the developer portal (sandbox). |
| config.NODE_ENV | string | `"production"` | Node environment; keep `production`. |
| config.PORTAL_BACKEND_PORT | string | `"8081"` | Backend port inside the pod (nginx proxies /api to it); keep `8081`. |
| deploymentAnnotations | object | `{}` | Annotations on the Deployment resource. |
| fullnameOverride | string | `""` | Override the resource name. Defaults to the chart name (NOT release-prefixed), so the Service is `fhir-app-portal`. |
| image.digest | string | `""` | Pin the image by digest (`sha256:…`) instead of a tag; takes precedence over `tag`. |
| image.pullPolicy | string | `"Always"` | Image pull policy. |
| image.repository | string | `"healthsamurai/fhir-app-portal"` | Image repository. |
| image.tag | string | `""` | Image tag; empty = the chart's `appVersion`. Published tags are release numbers (`2610`, `2611`, …) and `edge`. |
| imagePullSecrets | list | `[]` | Pull secrets for a private registry, e.g. `[{ name: artifact-registry-creds }]`. |
| ingress.annotations | object | `{"cert-manager.io/cluster-issuer":"letsencrypt","nginx.ingress.kubernetes.io/cors-allow-methods":"GET, POST, PUT, DELETE, OPTIONS","nginx.ingress.kubernetes.io/cors-allow-origin":"*","nginx.ingress.kubernetes.io/enable-cors":"true","nginx.ingress.kubernetes.io/enable-gzip":"true","nginx.ingress.kubernetes.io/force-ssl-redirect":"true","nginx.ingress.kubernetes.io/limit-rps":"100","nginx.ingress.kubernetes.io/preserve-host":"true","nginx.ingress.kubernetes.io/proxy-body-size":"20m","nginx.ingress.kubernetes.io/proxy-connect-timeout":"300","nginx.ingress.kubernetes.io/proxy-read-timeout":"300","nginx.ingress.kubernetes.io/proxy-send-timeout":"300","nginx.ingress.kubernetes.io/ssl-redirect":"true","nginx.ingress.kubernetes.io/upstream-vhost":"$host"}` | Ingress annotations; the defaults assume ingress-nginx and cert-manager. |
| ingress.className | string | `"nginx"` | IngressClass name. |
| ingress.enabled | bool | `false` | Render an Ingress for both hosts instead of the routes (disable the routes too). |
| nameOverride | string | `""` | Override the chart name used in labels. |
| podAnnotations | object | `{}` | Extra pod annotations. |
| podLabels | object | `{}` | Extra pod labels (rendered with `tpl`). |
| portalHost | string | `"portal.example.com"` | Admin portal hostname — used by the `portal` route and the Ingress. |
| probe.liveness | object | `{"failureThreshold":3,"initialDelaySeconds":30,"periodSeconds":10,"timeoutSeconds":5}` | Liveness probe. |
| probe.path | string | `"/health"` | HTTP path used by the startup, liveness and readiness probes (admin portal port 8095). |
| probe.readiness | object | `{"failureThreshold":3,"initialDelaySeconds":10,"periodSeconds":5,"timeoutSeconds":3}` | Readiness probe. |
| probe.scheme | string | `"HTTP"` | Probe scheme. |
| probe.startup | object | `{"failureThreshold":30,"initialDelaySeconds":5,"periodSeconds":10}` | Startup probe; gates liveness/readiness until nginx and the backend are up (up to ~5 min). |
| replicaCount | int | `1` | Number of pods. Sessions are cookie-based and stateless, so more than one is fine. |
| resources | object | `{"limits":{"memory":"512Mi"},"requests":{"cpu":"10m","memory":"256Mi"}}` | CPU / memory requests and limits. |
| route.dev-portal.backendPortName | string | `"dev-portal"` | Service port the route forwards to. |
| route.dev-portal.enabled | bool | `true` | Render the developer-portal HTTPRoute. |
| route.dev-portal.hostnames | list | `["{{ .Values.sandboxHost }}"]` | Hostnames served by the route; defaults to `sandboxHost`. |
| route.dev-portal.matches | list | `[{"path":{"type":"PathPrefix","value":"/"}}]` | Matches of the main rule. |
| route.dev-portal.parentRefs | list | `[{"name":"main-gateway"}]` | The EXISTING Gateway(s) to attach to — normally the same as for `portal`. |
| route.portal.additionalRules | list | `[]` | Extra rules prepended to the route (rendered with `tpl`). |
| route.portal.annotations | object | `{}` | Route annotations (rendered with `tpl`). |
| route.portal.apiVersion | string | `"gateway.networking.k8s.io/v1"` | Route apiVersion. |
| route.portal.backendPortName | string | `"portal"` | Service port the route forwards to: `portal` (8095) or `dev-portal` (8096). |
| route.portal.enabled | bool | `true` | Render the admin-portal HTTPRoute. |
| route.portal.filters | list | `[]` | Filters of the main rule. |
| route.portal.hostnames | list | `["{{ .Values.portalHost }}"]` | Hostnames served by the route (rendered with `tpl`); defaults to `portalHost`. |
| route.portal.httpsRedirect | bool | `false` | Replace the backend rule with a 301 redirect to https (for a plain-http listener). |
| route.portal.kind | string | `"HTTPRoute"` | Route kind. |
| route.portal.labels | object | `{}` | Extra route labels. |
| route.portal.matches | list | `[{"path":{"type":"PathPrefix","value":"/"}}]` | Matches of the main rule. |
| route.portal.parentRefs | list | `[{"name":"main-gateway"}]` | The EXISTING Gateway(s) to attach to; override `name` (and `namespace`, `sectionName`) per environment. The chart does not create the Gateway; TLS lives on its listeners. |
| route.portal.sessionPersistence | object | `{}` | Rule session persistence (GEP-1619). |
| route.portal.timeouts | object | `{}` | Rule timeouts (`request`, `backendRequest`). |
| sandboxHost | string | `"portal-sandbox.example.com"` | Developer portal hostname — used by the `dev-portal` route and the Ingress. |
| secrets.existingSecretName | string | `""` | Name of an EXISTING Secret loaded with envFrom — the chart never creates it. It must contain `SESSION_SECRET`, `ADMIN_API_CLIENT_SECRET` and `DEVELOPER_API_CLIENT_SECRET`. Empty = `<fullname>-secrets`, i.e. `fhir-app-portal-secrets`. |
| securityContext | object | `{"allowPrivilegeEscalation":false,"capabilities":{"drop":["ALL"]},"privileged":false,"runAsNonRoot":true,"runAsUser":1000}` | Container security context (non-root, no privilege escalation, all capabilities dropped). |
| service.exposeBackend | bool | `false` | Also expose the backend port 8081, for in-cluster callers such as an MPF sync CronJob (`POST /admin/mpf/sync`). |
| service.sessionAffinity | string | `"ClientIP"` | Session affinity. |
| service.sessionAffinityConfig | object | `{"clientIP":{"timeoutSeconds":10800}}` | Session affinity settings. |
| service.type | string | `"ClusterIP"` | Service type. The Service exposes `portal` (8095) and `dev-portal` (8096). |
| serviceAccount.annotations | object | `{}` | Annotations for the created ServiceAccount (e.g. Workload Identity for the MPF export bucket). |
| serviceAccount.create | bool | `false` | Create a ServiceAccount for the pod. |
| serviceAccount.name | string | `""` | ServiceAccount name. With `create: false` it is used as-is (empty = the namespace default). |
| strategy | object | `{"maxSurge":1,"maxUnavailable":0}` | RollingUpdate strategy (`maxSurge` / `maxUnavailable`). |
| terminationGracePeriodSeconds | int | `30` | Seconds the pod gets to finish in-flight requests on shutdown. |
| tlsSecretName | string | `"fhir-portal-tls"` | TLS Secret for both hosts; used by the nginx Ingress only (Gateway listeners carry their own TLS). |
| volumeMounts | list | `[]` | Extra container volumeMounts, e.g. `[{ name: foo, mountPath: /etc/foo, readOnly: true }]`. |
| volumes | list | `[]` | Extra pod volumes, e.g. `[{ name: foo, secret: { secretName: mysecret } }]`. |
