# prior-auth

Smartbox ePA Prior-Authorization service (Da Vinci PAS)

![Version: 0.4.0](https://img.shields.io/badge/Version-0.4.0-informational?style=flat-square) ![Type: application](https://img.shields.io/badge/Type-application-informational?style=flat-square) ![AppVersion: 2611](https://img.shields.io/badge/AppVersion-2611-informational?style=flat-square)

**prior-auth** is the Smartbox service behind the CMS-0057-F **electronic prior authorization**
APIs: Da Vinci **CRD** (Coverage Requirements Discovery, as CDS Hooks), **DTR** support and
**PAS** (Prior Authorization Support). It is an *Aidbox App*: at startup it registers its
operations with the admin [Aidbox](https://www.health-samurai.io/docs/aidbox), Aidbox publishes
them on its own endpoint and forwards every call to the service. The chart deploys one
`Deployment`, its `ConfigMap` and a `ClusterIP` `Service` — nothing public, because EHRs talk
to Aidbox, not to the service.

| Endpoint (on the Aidbox base URL) | Purpose |
|---|---|
| `POST /fhir/Claim/$submit`, `POST /fhir/Claim/$inquire` | PAS: submit a prior-authorization request, query its status |
| `GET /cds-services` | CDS Hooks discovery (readable without authentication — see prerequisites) |
| `POST /cds-services/{order-sign-crd \| order-select-crd \| order-dispatch-crd \| appointment-book-crd}` (also without the `-crd` suffix) | CRD hooks called by the EHR |
| `POST /fhir/$submit-attachment` (also `/$submit-attachment`) | CDex attachments for a prior-auth request |

## How it works

```
EHR ──HTTPS──▶ Aidbox (public URL) ──http://prior-auth:8092──▶ prior-auth ──http://aidbox-admin-api──▶ Aidbox
                                                                  └──▶ decision / UM service (optional, CDS_DECISION_SERVICE_URL)
```

1. **Registration.** On start the service authenticates to Aidbox with Basic auth as
   `Client/<AIDBOX_CLIENT_ID>` and `PUT`s an `App/<AIDBOX_APP_ID>` manifest: its endpoints, the
   callback URL `PRIOR_AUTH_APP_URL` and the `AIDBOX_APP_SECRET` Aidbox will use to call it. It
   retries for up to 10 minutes while Aidbox boots; the pod is not Ready until this succeeds (the
   startup probe covers the whole window). It then creates the few `StructureDefinition`s it needs.
2. **Calls.** Aidbox forwards each hook or operation to `PRIOR_AUTH_APP_URL`, i.e. this chart's
   in-cluster `Service` (`http://prior-auth:8092/`).
3. **Data.** Claims, ClaimResponses, Tasks and audit records are stored in Aidbox through
   `AIDBOX_URL`, as `Client/prior-auth-app` (`AccessPolicy/allow-prior-auth-app`). CRD hooks can
   consult an external decision / utilization-management service (`CDS_DECISION_SERVICE_*`).

Because `fullname` defaults to the chart name (not the release name), the Service is always
`prior-auth` and `PRIOR_AUTH_APP_URL` works out of the box. If you set `fullnameOverride` or
install into a different namespace than Aidbox, update it (`http://<fullname>.<namespace>.svc:8092/`).

## Prerequisites

The chart creates **no** Aidbox resources and **no** Secret. Before `helm install`:

**1. Admin Aidbox** reachable from the cluster (`config.AIDBOX_URL`), bootstrapped with:

| What | Why |
|---|---|
| `Client/prior-auth-app` (`grant_types: [basic]`, `secret` = the value you will put in `AIDBOX_CLIENT_SECRET`) and `AccessPolicy/allow-prior-auth-app` (`engine: allow`, linked to that Client) | lets the service register and read/write resources |
| `AccessPolicy/public-cds-discovery` (`matcho`: `GET /cds-services`) | EHRs discover the hooks without a token, as CDS Hooks requires |
| FHIR packages: Da Vinci CRD 2.1.0, DTR 2.1.0, PAS 2.1.0, CDex 2.1.0, HRex 1.2.0, US Core 6.1.0 (`BOX_BOOTSTRAP_FHIR_PACKAGES`) | profiles the hooks and PAS bundles validate against |

The [`payerbox`](../payerbox) umbrella chart ships all of this: the resources are in
`payerbox/files/aidbox-admin-init-bundle.json` (rendered with your `PRIOR_AUTH_APP_CLIENT_SECRET`)
and the packages in its `aidbox-admin.config.BOX_BOOTSTRAP_FHIR_PACKAGES`. For a standalone
install, copy those entries into your own Aidbox init bundle — the security resources are:

```json
{ "resourceType": "Client", "id": "prior-auth-app", "grant_types": ["basic"], "secret": "<AIDBOX_CLIENT_SECRET>" }
{ "resourceType": "AccessPolicy", "id": "allow-prior-auth-app", "engine": "allow", "link": [ { "reference": "Client/prior-auth-app" } ] }
{ "resourceType": "AccessPolicy", "id": "public-cds-discovery", "engine": "matcho", "matcho": { "uri": "/cds-services", "request-method": "get" } }
```

The service's own development stand additionally installs an X12 code-system package and PAS
terminology-fix packages from the prior-auth repository; the payerbox init bundle does not
include them.

**2. A Secret** in the release namespace, loaded into the pod with `envFrom`. Default name
`prior-auth-secrets` (override with `secrets.existingSecretName`). Keys:

| Key | Value |
|---|---|
| `AIDBOX_CLIENT_SECRET` | the secret of `Client/prior-auth-app` above |
| `AIDBOX_APP_SECRET` | any random string, dedicated to this service — stored on the `App` resource, presented by Aidbox when calling back |
| `CDS_DECISION_SERVICE_CLIENT_SECRET` / `CDS_DECISION_SERVICE_PASSWORD` | optional — credentials for the decision service, if it needs auth |

```bash
kubectl -n payerbox create secret generic prior-auth-secrets \
  --from-literal=AIDBOX_CLIENT_SECRET='<secret of Client/prior-auth-app>' \
  --from-literal=AIDBOX_APP_SECRET="$(openssl rand -hex 32)"
```

Create it with `kubectl`, SOPS / Sealed Secrets, External Secrets Operator or the Secrets Store
CSI driver — the chart only needs the resulting Secret object. See
[PREREQUISITES.md](./PREREQUISITES.md) and, for the whole stack, [payerbox PREREQUISITES §2](../payerbox/PREREQUISITES.md#2-secrets).

**3. Routing** — none required. See [Exposing the service](#exposing-the-service-optional) if
you need it reachable without going through Aidbox.

## Installation

`values.yaml` — the values that normally change per environment:

```yaml
config:
  AIDBOX_URL: http://aidbox-admin-api            # admin Aidbox Service, same namespace
  PRIOR_AUTH_APP_URL: http://prior-auth:8092/    # this chart's Service; change only with fullnameOverride / another namespace
  # CRD decision service (optional)
  CDS_DECISION_SERVICE_URL: https://um.example.com
  CDS_DECISION_SERVICE_HEALTH_URL: https://um.example.com/health
secrets:
  existingSecretName: prior-auth-secrets         # the default, shown for clarity
image:
  tag: "2611"                                    # optional: pin a release instead of the chart's appVersion
```

```console
helm repo add healthsamurai https://healthsamurai.github.io/helm-charts

helm upgrade --install prior-auth healthsamurai/prior-auth \
  --namespace payerbox \
  --values values.yaml
```

Installing the whole stack instead? Put the same keys under `prior-auth:` in the
[`payerbox`](../payerbox) values — the umbrella already wires `AIDBOX_URL` and the Secret name.

## Verify

```bash
kubectl -n payerbox get pods -l app=prior-auth                   # Running, READY 1/1
kubectl -n payerbox logs deploy/prior-auth | grep -i registered   # "App registered successfully with Aidbox"
curl -s https://aidbox.example.com/cds-services                   # hook discovery, no token needed
```

| Symptom | Likely cause |
|---|---|
| pod never Ready, logs repeat `App registration attempt n/60 failed` | Aidbox not reachable at `AIDBOX_URL`, still booting, or `Client/prior-auth-app` missing / wrong `AIDBOX_CLIENT_SECRET` (401) |
| pod crashes with `AIDBOX_APP_SECRET is required` | the Secret lacks the key, or `secrets.existingSecretName` points to the wrong Secret |
| pod crashes with `Custom decision service auth config is incomplete` or `Unsupported PAS_IG_VERSION` | inconsistent `CDS_DECISION_SERVICE_*` auth settings, or `PAS_IG_VERSION` not `2.0.1` / `2.1.0` |
| `CreateContainerConfigError` | the Secret does not exist in the release namespace |
| `/cds-services` answers 401/403 | `AccessPolicy/public-cds-discovery` missing in Aidbox |
| hooks or `$submit` return 5xx from Aidbox, Aidbox logs an unreachable app endpoint | `PRIOR_AUTH_APP_URL` does not resolve from the Aidbox pod — `fullnameOverride` or cross-namespace install without the `.<namespace>.svc` form |

## Configuration

Non-secret settings go under `config.*` (one `ConfigMap`, `envFrom`); secrets into the Secret.
Any variable below can be added to either place.

**Aidbox and server**

| Variable | Set by | Default | Meaning |
|---|---|---|---|
| `AIDBOX_URL` | `config` | `http://aidbox-admin-api` | admin Aidbox base URL, in-cluster |
| `AIDBOX_CLIENT_ID` | `config` | `prior-auth-app` | Aidbox `Client` the service authenticates as |
| `AIDBOX_CLIENT_SECRET` | Secret | — | its secret |
| `AIDBOX_APP_ID` | — | `prior-auth-app` | id of the `App` resource the service registers |
| `AIDBOX_APP_SECRET` | Secret | — | secret Aidbox uses to call the service back |
| `AIDBOX_APP_PORT` | `config` | `8092` | listening port — fixed by the Service, probes and route |
| `PRIOR_AUTH_APP_URL` | `config` | `http://prior-auth:8092/` | callback URL registered on the `App` |
| `AIDBOX_APP_HOST` | — | `0.0.0.0` | listening address |
| `AIDBOX_APP_OPERATION_TIMEOUT` | — | `35000` | per-operation timeout (ms) declared to Aidbox; keep it above `CDS_DECISION_SERVICE_TIMEOUT` |

**PAS and validation**

| Variable | Default | Meaning |
|---|---|---|
| `PAS_IG_VERSION` | `2.1.0` | PAS IG version the handlers target (`2.0.1` or `2.1.0`); must match the PAS package in Aidbox |
| `PAS_PERSIST_INQUIRIES` | `false` | record each successful `$inquire` as an `AuditEvent` (PAS metrics) |
| `FHIR_VALIDATION_LENIENT` | `false` | warn-and-proceed on terminology display mismatches and target-profile failures in hooks and `$submit` |
| `FHIR_VALIDATION_LENIENT_REFERENCES` | `false` | accept CRD hook references that cannot be resolved; since 2610 no longer implied by `FHIR_VALIDATION_LENIENT` |
| `SUBMIT_ATTACHMENT_ACCEPT_URL` | `false` | `$submit-attachment` accepts a `DocumentReference` with `attachment.url` and no inline data |
| `SUBMIT_ATTACHMENT_OFFLOAD_QUESTIONNAIRE_RESPONSE` | `false` | upload files found inside a `QuestionnaireResponse` to storage; needs `STORAGE_*` |

**CRD decision service** (the backend the hooks consult; all optional)

| Variable | Default | Meaning |
|---|---|---|
| `CDS_DECISION_SERVICE_URL` | — | base URL of a CDS-Hooks-speaking decision service (hook id appended), or the full endpoint when `…_CUSTOM_RESPONSE=true` |
| `CDS_DECISION_SERVICE_CUSTOM_RESPONSE` | — | `true` when the service answers in its own shape and the hooks map it to cards |
| `CDS_DECISION_SERVICE_HEALTH_URL` | — | health endpoint checked at startup |
| `CDS_DECISION_SERVICE_TIMEOUT` | `10000` | call timeout (ms) |
| `CDS_DECISION_SERVICE_TOKEN_URL`, `…_CLIENT_ID`, `…_CLIENT_SECRET`, `…_SCOPE` | — | OAuth2 client-credentials to the decision service (takes precedence) |
| `CDS_DECISION_SERVICE_USERNAME`, `…_PASSWORD` | — | Basic auth to the decision service (fallback) |
| `CDS_DECISION_SERVICE_CALLER_APP` | `Aidbox` | caller name sent to the decision service |
| `CDS_DECISION_SERVICE_SOURCE_LABEL` | `Payer CRD` | `source.label` on returned cards |
| `CDS_REQUIRED_HEADERS` | — | comma-separated headers that must be present on inbound hook requests (else 400) |
| `CDS_ENABLED_HOOKS` | all | comma-separated allow-list of hook ids exposed in discovery |

**UM delivery** (`UM_ENABLED` and `PAS_FORWARD_ENABLED` are mutually exclusive)

| Variable | Default | Meaning |
|---|---|---|
| `UM_ENABLED` | `false` | `$submit` creates delivery Tasks and a worker sends them to the UM connector |
| `UM_FOLLOW_UP_WAIT_DEADLINE_MS` | `86400000` | how long an update or cancel waits for delivery of the authorization it changes |
| `UM_NOTIFICATION_LISTENER` | `true` | own `POST /webhooks/pas-status`; `false` leaves the path to another App on the same Aidbox |
| `PAS_FORWARD_ENABLED` | `false` | `$submit` writes the routing decision as a `pas-forward` Task for an external pipeline; needs PAS 2.1.0 |
| `PAS_FORWARD_ROUTE_MAP_URL` | `https://health-samurai.io/fhir/gc-pas/ConceptMap/pas-route` | canonical URL of the routing `ConceptMap` |
| `PAS_FORWARD_ROUTE_MAP_TTL_MS` | `600000` | routing map cache lifetime |

**Other**

| Variable | Default | Meaning |
|---|---|---|
| `STORAGE_PROVIDER`, `STORAGE_ACCOUNT_ID`, `STORAGE_BUCKET` | — | Aidbox storage account and bucket for `$submit-attachment` payloads |
| `LOG_LEVEL`, `LOG_FORMAT`, `SEND_LOGS_TO_AIDBOX` | `info`, `json`, `false` | logging |
| `NREPL_PORT` | — | development only; leave unset |

## Exposing the service (optional)

Normally nothing is exposed — EHRs use the Aidbox public URL. To reach the service directly,
attach an `HTTPRoute` to an **existing** Gateway:

```yaml
route:
  main:
    enabled: true
    parentRefs: [ { name: main-gateway, namespace: gateway-system } ]
    hostnames: [ prior-auth.example.com ]
```

or render a classic `Ingress`:

```yaml
ingress:
  enabled: true
  className: nginx
  annotations: { cert-manager.io/cluster-issuer: letsencrypt }
  hosts: [ { host: prior-auth.example.com, path: /, pathType: Prefix, servicePortName: http } ]
  tls: [ { hosts: [ prior-auth.example.com ], secretName: prior-auth-tls } ]
```

Cluster requirements for either option are in [PREREQUISITES.md](./PREREQUISITES.md).

## Upgrading

- A new service release = a new image tag (`image.tag`, or `image.digest` to pin). The `App`
  manifest is re-registered on every pod start, so endpoint changes take effect with the rollout.
- `helm upgrade` keeps the Secret untouched (the chart never owns it).
- **Prior Auth 2610**: if you relied on `FHIR_VALIDATION_LENIENT` to accept unresolved CRD
  references, also set `FHIR_VALIDATION_LENIENT_REFERENCES: "true"`.
- **Chart 0.4.0**: longer startup probe, memory limit 512Mi → 1Gi.

## Values

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| config.AIDBOX_APP_PORT | string | `"8092"` | Port the service listens on. Fixed to 8092 by the Service, probes and route — do not change. |
| config.AIDBOX_CLIENT_ID | string | `"prior-auth-app"` | Id of the Aidbox `Client` the service authenticates with (Basic auth; the secret is `AIDBOX_CLIENT_SECRET` in the Secret). Also the id of the `App` it registers. |
| config.AIDBOX_URL | string | `"http://aidbox-admin-api"` | Admin Aidbox base URL as reached from inside the cluster — the service calls it and registers there. |
| config.PRIOR_AUTH_APP_URL | string | `"http://prior-auth:8092/"` | URL Aidbox calls the service back on: the in-cluster Service name (`fullname`) and port. |
| deploymentAnnotations | object | `{}` | Annotations on the Deployment resource. |
| fullnameOverride | string | `""` | Override the resource name. Defaults to the chart name (NOT release-prefixed), so the in-cluster Service stays `prior-auth` — the host that `config.PRIOR_AUTH_APP_URL` points Aidbox at. |
| image.digest | string | `""` | Pin the image by digest (`sha256:…`) instead of a tag; takes precedence over `tag`. |
| image.pullPolicy | string | `"Always"` | Image pull policy. |
| image.repository | string | `"healthsamurai/prior-auth"` | Image repository. |
| image.tag | string | `""` | Image tag; empty = the chart's `appVersion`. Published tags are release numbers (`2610`, `2611`, …) and `edge`. |
| imagePullSecrets | list | `[]` | Pull secrets for a private registry, e.g. `[{ name: regcred }]`. |
| ingress.annotations | object | `{}` | Ingress annotations, e.g. `cert-manager.io/cluster-issuer: letsencrypt`. |
| ingress.className | string | `"nginx"` | IngressClass name. |
| ingress.enabled | bool | `false` | Render an Ingress (requires an ingress controller). |
| ingress.hosts | list | `[]` | Ingress rules, e.g. `[{ host: prior-auth.example.com, path: /, pathType: Prefix, servicePortName: http }]`. |
| ingress.tls | list | `[]` | Ingress TLS, e.g. `[{ hosts: [prior-auth.example.com], secretName: prior-auth-tls }]`. |
| nameOverride | string | `""` | Override the chart name used in labels. |
| podAnnotations | object | `{}` | Extra pod annotations. |
| podLabels | object | `{}` | Extra pod labels (rendered with `tpl`). |
| probe.liveness | object | `{"failureThreshold":3,"initialDelaySeconds":30,"periodSeconds":10,"timeoutSeconds":5}` | Liveness probe. |
| probe.path | string | `"/health"` | HTTP path used by the startup, liveness and readiness probes (port 8092). |
| probe.readiness | object | `{"failureThreshold":3,"initialDelaySeconds":10,"periodSeconds":5,"timeoutSeconds":3}` | Readiness probe. |
| probe.scheme | string | `"HTTP"` | Probe scheme. |
| probe.startup | object | `{"failureThreshold":66,"initialDelaySeconds":5,"periodSeconds":10}` | Startup probe; gates liveness/readiness until the app has registered with Aidbox. Covers the app's own 10-minute retry window. |
| replicaCount | int | `1` | Number of pods. |
| resources | object | `{"limits":{"memory":"1Gi"},"requests":{"cpu":"10m","memory":"256Mi"}}` | CPU / memory requests and limits. |
| route.main.additionalRules | list | `[]` | Extra rules prepended to the route (rendered with `tpl`). |
| route.main.annotations | object | `{}` | Route annotations (rendered with `tpl`). |
| route.main.apiVersion | string | `"gateway.networking.k8s.io/v1"` | Route apiVersion. |
| route.main.backendPortName | string | `"http"` | Service port the route forwards to; only `http` (8092) exists. |
| route.main.enabled | bool | `false` | Render an HTTPRoute for this entry. |
| route.main.filters | list | `[]` | Filters of the main rule. |
| route.main.hostnames | list | `[]` | Hostnames served by the route, e.g. `[prior-auth.example.com]` (rendered with `tpl`). |
| route.main.httpsRedirect | bool | `false` | Replace the backend rule with a 301 redirect to https (for a plain-http listener). |
| route.main.kind | string | `"HTTPRoute"` | Route kind. |
| route.main.labels | object | `{}` | Extra route labels. |
| route.main.matches | list | `[{"path":{"type":"PathPrefix","value":"/"}}]` | Matches of the main rule. |
| route.main.parentRefs | list | `[]` | The EXISTING Gateway(s) to attach to, e.g. `[{ name: main-gateway, namespace: gateway-system, sectionName: https }]`. The chart does not create the Gateway; TLS lives on its listeners. |
| route.main.sessionPersistence | object | `{}` | Rule session persistence (GEP-1619). |
| route.main.timeouts | object | `{}` | Rule timeouts (`request`, `backendRequest`). |
| secrets.existingSecretName | string | `""` | Name of an EXISTING Secret loaded with envFrom — the chart never creates it. It must contain `AIDBOX_CLIENT_SECRET` and `AIDBOX_APP_SECRET` (dedicated values, not shared with other apps); optional keys such as `CDS_DECISION_SERVICE_CLIENT_SECRET` go here too. Empty = `<fullname>-secrets`, i.e. `prior-auth-secrets`. |
| securityContext | object | `{"allowPrivilegeEscalation":false,"capabilities":{"drop":["ALL"]},"privileged":false,"runAsNonRoot":true,"runAsUser":1000}` | Container security context (non-root, no privilege escalation, all capabilities dropped). |
| service.sessionAffinity | string | `nil` | Session affinity (`ClientIP`, or null for none). |
| service.type | string | `"ClusterIP"` | Service type. The Service always exposes port 8092 as `http`. |
| serviceAccount.annotations | object | `{}` | Annotations for the created ServiceAccount (e.g. Workload Identity). |
| serviceAccount.create | bool | `false` | Create a ServiceAccount for the pod. |
| serviceAccount.name | string | `""` | ServiceAccount name. With `create: false` it is used as-is (empty = the namespace default). |
| strategy | object | `{"maxSurge":1,"maxUnavailable":0}` | RollingUpdate strategy (`maxSurge` / `maxUnavailable`). |
| terminationGracePeriodSeconds | int | `30` | Seconds the pod gets to finish in-flight requests on shutdown. |
| volumeMounts | list | `[]` | Extra container volumeMounts, e.g. `[{ name: foo, mountPath: /etc/foo, readOnly: true }]`. |
| volumes | list | `[]` | Extra pod volumes, e.g. `[{ name: foo, secret: { secretName: mysecret } }]`. |
