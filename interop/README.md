# interop

Smartbox ePA Interop service (CMS-0057 patient- & provider-access FHIR APIs)

![Version: 0.2.0](https://img.shields.io/badge/Version-0.2.0-informational?style=flat-square) ![Type: application](https://img.shields.io/badge/Type-application-informational?style=flat-square) ![AppVersion: 2611](https://img.shields.io/badge/AppVersion-2611-informational?style=flat-square)

**interop** is the Smartbox service behind the CMS-0057-F **Payer-to-Payer** and **Provider
Access** APIs (Da Vinci PDex / HRex). It is an *Aidbox App*: at startup it registers its
operations with the admin [Aidbox](https://www.health-samurai.io/docs/aidbox), Aidbox publishes
them on its own FHIR endpoint and forwards every call to the service. The chart deploys one
`Deployment`, its `ConfigMap` and a `ClusterIP` `Service` — nothing public, because API callers
talk to Aidbox, not to the service.

| Operation (on the Aidbox base URL) | Purpose |
|---|---|
| `POST /fhir/Group/$bulk-member-match`, `GET …/$bulk-member-match-status/{task-id}`, `DELETE …/$bulk-member-match-cancel/{task-id}` | Payer-to-Payer bulk member match (asynchronous, Task-based) |
| `POST /fhir/Group/$provider-member-match`, `GET …/$provider-member-match-status/{task-id}`, `DELETE …/$provider-member-match-cancel/{task-id}` | Provider Access member match |
| `POST /fhir/Group/{id}/$davinci-data-export` | Export of a matched member Group |
| `GET /output/{filename}` | Download of the export output (NDJSON) |

## How it works

```
other payer / provider ──HTTPS──▶ Aidbox (public URL) ──http://interop:8088──▶ interop ──http://aidbox-admin-api──▶ Aidbox
```

1. **Registration.** On start the service authenticates to Aidbox with Basic auth as
   `Client/<AIDBOX_CLIENT_ID>` and `PUT`s an `App/<AIDBOX_APP_ID>` manifest: its operations,
   the callback endpoint `INTEROP_APP_URL` and the `AIDBOX_APP_SECRET` Aidbox will use to call it.
   It retries for up to 10 minutes while Aidbox boots; the pod is not Ready until this succeeds
   (the startup probe covers the whole window).
2. **Calls.** Aidbox forwards each operation to `INTEROP_APP_URL`, i.e. this chart's in-cluster
   `Service` (`http://interop:8088/`).
3. **Data.** The service reads and writes Patient, Coverage, Consent, Group, Task and Binary
   resources in Aidbox through `AIDBOX_URL`, as `Client/interop-app` — the `AccessPolicy`
   `allow-interop-app` grants it access.

Because `fullname` defaults to the chart name (not the release name), the Service is always
`interop` and `INTEROP_APP_URL` works out of the box. If you set `fullnameOverride` or install
into a different namespace than Aidbox, update `INTEROP_APP_URL` accordingly
(`http://<fullname>.<namespace>.svc:8088/`).

## Prerequisites

The chart creates **no** Aidbox resources and **no** Secret. Before `helm install`:

**1. Admin Aidbox** reachable from the cluster (`config.AIDBOX_URL`), bootstrapped with:

| What | Why |
|---|---|
| `Client/interop-app` (`grant_types: [basic]`, `secret` = the value you will put in `AIDBOX_CLIENT_SECRET`) and `AccessPolicy/allow-interop-app` (`engine: allow`, linked to that Client) | lets the service register and read/write resources |
| `SearchParameter`s `Group-active`, `Coverage-subscriber-id`, `Consent-provision-type`, `Group-period-end`, `Patient-birthsex` | used by the match algorithm and the Task cleanup |
| `BOX_FHIR_VALIDATION_SKIP_REFERENCE: true` | match inputs reference the *requesting* payer's resources, which do not exist in this box |
| FHIR packages: US Core 6.1.0, CARIN BB 2.1.0, PDex 2.1.0, HRex 1.2.0, Plan-Net 1.2.0 (`BOX_BOOTSTRAP_FHIR_PACKAGES`) | profiles the operations validate against |
| Packages [`hrex-fixes`](https://storage.googleapis.com/payerbox-public/hrex-fixes-package.tar.gz) and [`pdex-provider-member-match-profiles`](https://storage.googleapis.com/payerbox-public/pdex-provider-member-match-profiles-package.tar.gz), installed with `$fhir-package-install` | without them `$provider-member-match` does not validate its input |

The [`payerbox`](../payerbox) umbrella chart ships all of this: the resources are in
`payerbox/files/aidbox-admin-init-bundle.json` (rendered with your `INTEROP_APP_CLIENT_SECRET`)
and the Aidbox settings in its `aidbox-admin.config`. For a standalone install, copy those
entries into your own Aidbox init bundle — the two security resources are:

```json
{ "resourceType": "Client", "id": "interop-app", "grant_types": ["basic"], "secret": "<AIDBOX_CLIENT_SECRET>" }
{ "resourceType": "AccessPolicy", "id": "allow-interop-app", "engine": "allow", "link": [ { "reference": "Client/interop-app" } ] }
```

**2. A Secret** in the release namespace, loaded into the pod with `envFrom`. Default name
`interop-secrets` (override with `secrets.existingSecretName`). Keys:

| Key | Value |
|---|---|
| `AIDBOX_CLIENT_SECRET` | the secret of `Client/interop-app` above |
| `AIDBOX_APP_SECRET` | any random string, dedicated to this service — the service stores it on the `App` resource and Aidbox presents it when calling back |

```bash
kubectl -n payerbox create secret generic interop-secrets \
  --from-literal=AIDBOX_CLIENT_SECRET='<secret of Client/interop-app>' \
  --from-literal=AIDBOX_APP_SECRET="$(openssl rand -hex 32)"
```

Create it with `kubectl`, SOPS / Sealed Secrets, External Secrets Operator or the Secrets Store
CSI driver — the chart only needs the resulting Secret object. See
[PREREQUISITES.md](./PREREQUISITES.md) and, for the whole stack, [payerbox PREREQUISITES §2](../payerbox/PREREQUISITES.md#2-secrets).

**3. Routing** — none required. See [Exposing the service](#exposing-the-service-optional) if
you need it reachable without going through Aidbox.

## Installation

`values.yaml` — the only values that normally change per environment:

```yaml
config:
  AIDBOX_URL: http://aidbox-admin-api            # admin Aidbox Service, same namespace
  AIDBOX_PUBLIC_URL: https://aidbox.example.com  # what API callers see in returned links
  INTEROP_APP_URL: http://interop:8088/          # this chart's Service; change only with fullnameOverride / another namespace
secrets:
  existingSecretName: interop-secrets            # the default, shown for clarity
image:
  tag: "2611"                                    # optional: pin a release instead of the chart's appVersion
```

```console
helm repo add healthsamurai https://healthsamurai.github.io/helm-charts

helm upgrade --install interop healthsamurai/interop \
  --namespace payerbox \
  --values values.yaml
```

Installing the whole stack instead? Put the same keys under `interop:` in the
[`payerbox`](../payerbox) values — the umbrella already wires `AIDBOX_URL` and the Secret name.

## Verify

```bash
kubectl -n payerbox get pods -l app=interop                      # Running, READY 1/1
kubectl -n payerbox logs deploy/interop | grep aidbox-app         # ":aidbox-app/registered"
```

In Aidbox, `GET /App/interop-app` (as root or any admin client) returns the manifest with the
service's endpoint and operations, and `GET /fhir/Group/$bulk-member-match-status/x` now reaches
the service (a `404` *OperationOutcome from the app* rather than an Aidbox "operation not found").

| Symptom | Likely cause |
|---|---|
| pod never Ready, logs repeat `:aidbox-app/retry` | Aidbox not reachable at `AIDBOX_URL`, still booting, or `Client/interop-app` missing / wrong `AIDBOX_CLIENT_SECRET` (401) |
| pod crashes with `AIDBOX_APP_SECRET is required` | the Secret lacks the key, or `secrets.existingSecretName` points to the wrong Secret |
| `CreateContainerConfigError` | the Secret does not exist in the release namespace |
| operations return 5xx from Aidbox, Aidbox logs an unreachable app endpoint | `INTEROP_APP_URL` does not resolve from the Aidbox pod — `fullnameOverride` or cross-namespace install without the `.<namespace>.svc` form |
| match requests fail validation with reference errors (422) | `BOX_FHIR_VALIDATION_SKIP_REFERENCE` not set on Aidbox |

## Configuration

Non-secret settings go under `config.*` (one `ConfigMap`, `envFrom`); secrets into the Secret.
Any variable the service supports can be added to either place.

| Variable | Set by | Default | Meaning |
|---|---|---|---|
| `AIDBOX_URL` | `config` | `http://aidbox-admin-api` | admin Aidbox base URL, in-cluster |
| `AIDBOX_PUBLIC_URL` | `config` | `https://aidbox.example.com` | public URL of that Aidbox, used in links returned to callers |
| `AIDBOX_CLIENT_ID` | `config` | `interop-app` | Aidbox `Client` the service authenticates as |
| `AIDBOX_CLIENT_SECRET` | Secret | — | its secret |
| `AIDBOX_APP_ID` | `config` | `interop-app` | id of the `App` resource the service registers |
| `AIDBOX_APP_SECRET` | Secret | — | secret Aidbox uses to call the service back |
| `AIDBOX_APP_PORT` | `config` | `8088` | listening port — fixed by the Service, probes and route |
| `INTEROP_APP_URL` | `config` | `http://interop:8088/` | callback URL registered on the `App` |
| `AIDBOX_APP_HOST` | — | `0.0.0.0` | listening address |
| `AIDBOX_APP_OPERATION_TIMEOUT` | — | `35000` | per-operation timeout (ms) declared to Aidbox |
| `INTEROP_ADMIN_CLIENT_IDS` | — | `box-ui` | comma-separated Aidbox client ids allowed to read any match Task and its export output, and to run a provider `$davinci-data-export` on any Group, not only their own |

## Exposing the service (optional)

Normally nothing is exposed — callers use the Aidbox public URL. If you need the service
reachable directly (e.g. for the `/output` downloads behind your own gateway), attach an
`HTTPRoute` to an **existing** Gateway:

```yaml
route:
  main:
    enabled: true
    parentRefs: [ { name: main-gateway, namespace: gateway-system } ]
    hostnames: [ interop.example.com ]
```

or render a classic `Ingress`:

```yaml
ingress:
  enabled: true
  className: nginx
  annotations: { cert-manager.io/cluster-issuer: letsencrypt }
  hosts: [ { host: interop.example.com, path: /, pathType: Prefix, servicePortName: http } ]
  tls: [ { hosts: [ interop.example.com ], secretName: interop-tls } ]
```

Cluster requirements for either option are in [PREREQUISITES.md](./PREREQUISITES.md).

## Upgrading

- A new service release = a new image tag (`image.tag`, or `image.digest` to pin). The `App`
  manifest is re-registered on every pod start, so operation changes take effect with the rollout.
- `helm upgrade` keeps the Secret untouched (the chart never owns it).
- **Interop 2611**: delete any `AccessPolicy` you created for a B2B client; the app now grants B2B
  clients the access they need.
- **Chart 0.2.0**: longer startup probe, memory limit 512Mi → 1Gi; new `deploymentAnnotations`,
  `podLabels`, `volumes`, `volumeMounts`.

## Values

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| config.AIDBOX_APP_ID | string | `"interop-app"` | Id of the Aidbox `App` resource the service registers at startup. |
| config.AIDBOX_APP_PORT | string | `"8088"` | Port the service listens on. Fixed to 8088 by the Service, probes and route — do not change. |
| config.AIDBOX_CLIENT_ID | string | `"interop-app"` | Id of the Aidbox `Client` the service authenticates with (Basic auth; the secret is `AIDBOX_CLIENT_SECRET` in the Secret). |
| config.AIDBOX_PUBLIC_URL | string | `"https://aidbox.example.com"` | Public URL of the same Aidbox; used in URLs handed back to API callers (status and export links). |
| config.AIDBOX_URL | string | `"http://aidbox-admin-api"` | Admin Aidbox base URL as reached from inside the cluster — the service calls it and registers there. |
| config.INTEROP_APP_URL | string | `"http://interop:8088/"` | URL Aidbox calls the service back on: the in-cluster Service name (`fullname`) and port. |
| deploymentAnnotations | object | `{}` | Annotations on the Deployment resource. |
| fullnameOverride | string | `""` | Override the resource name. Defaults to the chart name (NOT release-prefixed), so the in-cluster Service stays `interop` — the host that `config.INTEROP_APP_URL` points Aidbox at. |
| image.digest | string | `""` | Pin the image by digest (`sha256:…`) instead of a tag; takes precedence over `tag`. |
| image.pullPolicy | string | `"Always"` | Image pull policy. |
| image.repository | string | `"healthsamurai/interop"` | Image repository. |
| image.tag | string | `""` | Image tag; empty = the chart's `appVersion`. Published tags are release numbers (`2610`, `2611`, …) and `edge`. |
| imagePullSecrets | list | `[]` | Pull secrets for a private registry, e.g. `[{ name: regcred }]`. |
| ingress.annotations | object | `{}` | Ingress annotations, e.g. `cert-manager.io/cluster-issuer: letsencrypt`. |
| ingress.className | string | `"nginx"` | IngressClass name. |
| ingress.enabled | bool | `false` | Render an Ingress (requires an ingress controller). |
| ingress.hosts | list | `[]` | Ingress rules, e.g. `[{ host: interop.example.com, path: /, pathType: Prefix, servicePortName: http }]`. |
| ingress.tls | list | `[]` | Ingress TLS, e.g. `[{ hosts: [interop.example.com], secretName: interop-tls }]`. |
| nameOverride | string | `""` | Override the chart name used in labels. |
| podAnnotations | object | `{}` | Extra pod annotations. |
| podLabels | object | `{}` | Extra pod labels (rendered with `tpl`). |
| probe.liveness | object | `{"failureThreshold":3,"initialDelaySeconds":30,"periodSeconds":10,"timeoutSeconds":5}` | Liveness probe. |
| probe.path | string | `"/health"` | HTTP path used by the startup, liveness and readiness probes (port 8088). |
| probe.readiness | object | `{"failureThreshold":3,"initialDelaySeconds":10,"periodSeconds":5,"timeoutSeconds":3}` | Readiness probe. |
| probe.scheme | string | `"HTTP"` | Probe scheme. |
| probe.startup | object | `{"failureThreshold":66,"initialDelaySeconds":5,"periodSeconds":10}` | Startup probe; gates liveness/readiness until the app has registered with Aidbox. Covers the app's own 10-minute retry window. |
| replicaCount | int | `1` | Number of pods. |
| resources | object | `{"limits":{"memory":"1Gi"},"requests":{"cpu":"10m","memory":"256Mi"}}` | CPU / memory requests and limits. |
| route.main.additionalRules | list | `[]` | Extra rules prepended to the route (rendered with `tpl`). |
| route.main.annotations | object | `{}` | Route annotations (rendered with `tpl`). |
| route.main.apiVersion | string | `"gateway.networking.k8s.io/v1"` | Route apiVersion. |
| route.main.backendPortName | string | `"http"` | Service port the route forwards to; only `http` (8088) exists. |
| route.main.enabled | bool | `false` | Render an HTTPRoute for this entry. |
| route.main.filters | list | `[]` | Filters of the main rule. |
| route.main.hostnames | list | `[]` | Hostnames served by the route, e.g. `[interop.example.com]` (rendered with `tpl`). |
| route.main.httpsRedirect | bool | `false` | Replace the backend rule with a 301 redirect to https (for a plain-http listener). |
| route.main.kind | string | `"HTTPRoute"` | Route kind. |
| route.main.labels | object | `{}` | Extra route labels. |
| route.main.matches | list | `[{"path":{"type":"PathPrefix","value":"/"}}]` | Matches of the main rule. |
| route.main.parentRefs | list | `[]` | The EXISTING Gateway(s) to attach to, e.g. `[{ name: main-gateway, namespace: gateway-system, sectionName: https }]`. The chart does not create the Gateway; TLS lives on its listeners. |
| route.main.sessionPersistence | object | `{}` | Rule session persistence (GEP-1619). |
| route.main.timeouts | object | `{}` | Rule timeouts (`request`, `backendRequest`). |
| secrets.existingSecretName | string | `""` | Name of an EXISTING Secret loaded with envFrom — the chart never creates it. It must contain `AIDBOX_CLIENT_SECRET` and `AIDBOX_APP_SECRET` (dedicated values, not shared with other apps). Empty = `<fullname>-secrets`, i.e. `interop-secrets`. |
| securityContext | object | `{"allowPrivilegeEscalation":false,"capabilities":{"drop":["ALL"]},"privileged":false,"runAsNonRoot":true,"runAsUser":1000}` | Container security context (non-root, no privilege escalation, all capabilities dropped). |
| service.sessionAffinity | string | `nil` | Session affinity (`ClientIP`, or null for none). |
| service.type | string | `"ClusterIP"` | Service type. The Service always exposes port 8088 as `http`. |
| serviceAccount.annotations | object | `{}` | Annotations for the created ServiceAccount (e.g. Workload Identity). |
| serviceAccount.create | bool | `false` | Create a ServiceAccount for the pod. |
| serviceAccount.name | string | `""` | ServiceAccount name. With `create: false` it is used as-is (empty = the namespace default). |
| strategy | object | `{"maxSurge":1,"maxUnavailable":0}` | RollingUpdate strategy (`maxSurge` / `maxUnavailable`). |
| terminationGracePeriodSeconds | int | `30` | Seconds the pod gets to finish in-flight requests on shutdown. |
| volumeMounts | list | `[]` | Extra container volumeMounts, e.g. `[{ name: foo, mountPath: /etc/foo, readOnly: true }]`. |
| volumes | list | `[]` | Extra pod volumes, e.g. `[{ name: foo, secret: { secretName: mysecret } }]`. |
