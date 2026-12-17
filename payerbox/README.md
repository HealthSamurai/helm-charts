# payerbox

Umbrella Helm chart for the **Smartbox payor + ePA stack**. One release deploys the whole stack
into a single namespace:

- **FHIR App Portal** — admin + developer portals (`fhir-app-portal`)
- **Interop APIs** — Patient / Provider / Payer-to-Payer / Provider Directory (`interop`)
- **Prior Auth** — CRD / DTR / PAS (`prior-auth`)
- **Two Aidbox FHIR servers** — `aidbox-admin` (production data) and `aidbox-sandbox` (developer/test data)

![Version: 0.2.0](https://img.shields.io/badge/Version-0.2.0-informational?style=flat-square) ![Type: application](https://img.shields.io/badge/Type-application-informational?style=flat-square) ![AppVersion: 2611](https://img.shields.io/badge/AppVersion-2611-informational?style=flat-square)

The chart bundles the [`aidbox`](https://healthsamurai.github.io/helm-charts) chart (used twice,
unchanged) plus the three Smartbox app charts. Installing the published chart is self-contained —
all subcharts are vendored into the package.

## Installation — step by step

The chart deploys **the applications and the two Aidbox instances**. Three things are yours to
provide, because they differ per cloud and per customer — the chart works with any of the
listed options and requires no particular operator:

| You provide | Options | Details |
|---|---|---|
| **PostgreSQL** with two databases | a managed service (Cloud SQL, RDS / Aurora, Azure Database for PostgreSQL) or an operator you already run (CloudNativePG, …) | [PREREQUISITES §3](./PREREQUISITES.md#3-postgresql) |
| **Secrets** — 5 Secrets, 21 keys | `kubectl`, SOPS / Sealed Secrets in Git, External Secrets Operator, Secrets Store CSI driver | [PREREQUISITES §2](./PREREQUISITES.md#2-secrets) |
| **Exposure** | a Gateway API `Gateway` (default — the chart attaches `HTTPRoute`s to it), or an ingress controller | [PREREQUISITES §1](./PREREQUISITES.md#1-cluster-requirements) |

Do the steps in order: **if you skip step 2, the pods will not start.**

| Step | What you do | Details |
|---|---|---|
| **1** | Have a `Gateway` (or an ingress controller) in the cluster and decide where PostgreSQL will run | [PREREQUISITES §1](./PREREQUISITES.md#1-cluster-requirements), [§3](./PREREQUISITES.md#3-postgresql) |
| **2** | **Create 5 Secrets containing 21 keys — every key is required** (+ 1 Secret if your PostgreSQL operator reads it) | [below](#step-2--create-the-secrets) + [PREREQUISITES §2](./PREREQUISITES.md#2-secrets) |
| **3** | Create the two databases, `portal` and `sandbox` | [below](#step-3--postgresql) |
| **4** | Write your `values.yaml` (hostnames, public URLs, Gateway, database host) | [below](#step-4--write-valuesyaml) |
| **5** | `helm upgrade --install` | [below](#step-5--install) |
| **6** | Check that every pod is `Running` | [below](#step-6--verify) |

You also need **two Aidbox licenses** (admin + sandbox) from Health Samurai — they go into the
Secrets in step 2.

### Step 1 — Prepare the cluster

The portal and both Aidboxes are exposed as Gateway API `HTTPRoute`s attached to an **existing**
`Gateway` with HTTPS listeners (cloud Gateway controllers, Envoy Gateway, Istio, Cilium, NGINX
Gateway Fabric, …). The chart does not create the Gateway, and TLS terminates on it. Prefer
classic `Ingress`? See [Routing & TLS](#routing--tls). Details and the per-cloud notes:
[PREREQUISITES §1](./PREREQUISITES.md#1-cluster-requirements).

Nothing else is mandatory. CloudNativePG, External Secrets Operator, cert-manager and the like
are *options* for steps 2–3, not requirements.

### Step 2 — Create the Secrets

> **The chart does not create any Secret.** Each Secret below must exist in the release
> namespace **with all of its keys** before you install. The left column is the Secret's name;
> the right column lists the keys that must be **inside** it — you set all of them, not just the
> Secret name.

| Secret (in namespace `payerbox`) | Keys it must contain — **all required** |
|---|---|
| `aidbox-admin-env` | `BOX_LICENSE`, `BOX_ADMIN_PASSWORD`, `BOX_ROOT_CLIENT_SECRET`, `BOX_DB_USER`, `BOX_DB_PASSWORD`, `ADMIN_API_CLIENT_SECRET`, `INTEROP_APP_CLIENT_SECRET`, `PRIOR_AUTH_APP_CLIENT_SECRET` |
| `aidbox-sandbox-env` | `BOX_LICENSE`, `BOX_ADMIN_PASSWORD`, `BOX_ROOT_CLIENT_SECRET`, `BOX_DB_USER`, `BOX_DB_PASSWORD`, `DEVELOPER_API_CLIENT_SECRET` |
| `fhir-app-portal-secrets` | `SESSION_SECRET`, `ADMIN_API_CLIENT_SECRET`, `DEVELOPER_API_CLIENT_SECRET` |
| `interop-secrets` | `AIDBOX_CLIENT_SECRET`, `AIDBOX_APP_SECRET` |
| `prior-auth-secrets` | `AIDBOX_CLIENT_SECRET`, `AIDBOX_APP_SECRET` |
| `payerbox-db-credentials` — **only** with the CloudNativePG example | `username`, `password` |

Several values are shared between Secrets and **must be identical** (e.g. the DB password, or
`ADMIN_API_CLIENT_SECRET` in both `aidbox-admin-env` and `fhir-app-portal-secrets`).
[PREREQUISITES §2](./PREREQUISITES.md#2-secrets) explains what goes into each key and shows how
to create them with `kubectl` (or SOPS / Sealed Secrets), with **External Secrets Operator**
(GCP Secret Manager, Azure Key Vault, AWS Secrets Manager) or with the Secrets Store CSI driver.

**Check before you continue.** This prints `MISSING` for any Secret or key that isn't there:

```bash
NS=payerbox
check() {
  secret=$1; shift
  for key in "$@"; do
    if [ -n "$(kubectl -n "$NS" get secret "$secret" -o "jsonpath={.data.$key}" 2>/dev/null)" ]; then
      echo "ok       $secret/$key"
    else
      echo "MISSING  $secret/$key"
    fi
  done
}
check aidbox-admin-env BOX_LICENSE BOX_ADMIN_PASSWORD BOX_ROOT_CLIENT_SECRET BOX_DB_USER BOX_DB_PASSWORD \
  ADMIN_API_CLIENT_SECRET INTEROP_APP_CLIENT_SECRET PRIOR_AUTH_APP_CLIENT_SECRET
check aidbox-sandbox-env BOX_LICENSE BOX_ADMIN_PASSWORD BOX_ROOT_CLIENT_SECRET BOX_DB_USER BOX_DB_PASSWORD \
  DEVELOPER_API_CLIENT_SECRET
check fhir-app-portal-secrets SESSION_SECRET ADMIN_API_CLIENT_SECRET DEVELOPER_API_CLIENT_SECRET
check interop-secrets AIDBOX_CLIENT_SECRET AIDBOX_APP_SECRET
check prior-auth-secrets AIDBOX_CLIENT_SECRET AIDBOX_APP_SECRET
```

All 21 lines must say `ok`.

### Step 3 — PostgreSQL

Two databases, `portal` (admin Aidbox) and `sandbox` (sandbox Aidbox), owned by the role whose
credentials are in the Aidbox Secrets (`BOX_DB_USER` / `BOX_DB_PASSWORD`). Plain PostgreSQL —
no custom image. Pick one:

| Option | What to do | `values.yaml` |
|---|---|---|
| **Managed service** (Cloud SQL, RDS / Aurora, Azure Database for PostgreSQL, …) | create the role and the two databases on the instance; private connectivity to the cluster | `aidbox-*.config.BOX_DB_HOST: <instance host>` |
| **Operator in your cluster** (CloudNativePG, Zalando, Crunchy, …) | create a cluster with the two databases | `aidbox-*.config.BOX_DB_HOST: <read-write Service>` (e.g. `payerbox-db-rw`) |

The default `BOX_DB_HOST` (`payerbox-db`) is a placeholder — always set it. SQL and a
CloudNativePG `Cluster` example: [PREREQUISITES §3](./PREREQUISITES.md#3-postgresql).

### Step 4 — Write `values.yaml`

A minimal `values.yaml` overriding the per-environment hosts, URLs, Gateway and database host:

```yaml
# --- Gateway: the existing Gateway all four HTTPRoutes attach to (TLS lives on its listeners) ---
aidbox-admin:
  host: aidbox.example.com                                 # drives BOX_WEB_BASE_URL + OAuth token issuer
  route: { main: { parentRefs: [ { name: main-gateway, namespace: gateway-system } ] } }
  config:
    BOX_DB_HOST: 10.20.0.5                                 # your PostgreSQL host (managed instance or operator Service)
    ADMIN_FRONTEND_URL: https://portal.example.com         # substituted into the admin init-bundle
aidbox-sandbox:
  host: aidbox-sandbox.example.com
  route: { main: { parentRefs: [ { name: main-gateway, namespace: gateway-system } ] } }
  config:
    BOX_DB_HOST: 10.20.0.5
    DEVELOPER_FRONTEND_URL: https://portal-sandbox.example.com   # substituted into the sandbox init-bundle
    ADMIN_AIDBOX_PUBLIC_URL: https://aidbox.example.com          # admin token issuer (introspector iss)
    # AIDBOX_ADMIN_URL defaults to http://aidbox-admin-api (in-cluster JWKS) — usually no override

# --- Portal: hostnames + the URLs it advertises to the browser ---
fhir-app-portal:
  portalHost: portal.example.com
  sandboxHost: portal-sandbox.example.com
  route:
    portal:     { parentRefs: [ { name: main-gateway, namespace: gateway-system } ] }
    dev-portal: { parentRefs: [ { name: main-gateway, namespace: gateway-system } ] }
  config:
    CORS_ORIGINS: "https://portal.example.com,https://portal-sandbox.example.com"
    ADMIN_FRONTEND_URL: "https://portal.example.com"
    DEVELOPER_FRONTEND_URL: "https://portal-sandbox.example.com"
    AIDBOX_ADMIN_PUBLIC_URL: "https://aidbox.example.com"
    ADMIN_AIDBOX_PUBLIC_URL: "https://aidbox.example.com"
    AIDBOX_DEV_PUBLIC_URL: "https://aidbox-sandbox.example.com"
    DEVELOPER_AIDBOX_PUBLIC_URL: "https://aidbox-sandbox.example.com"
    # Optional branding (locks the matching Admin UI setting when set):
    # APP_NAME: "Plan Central"
    # APP_LOGO: "https://www.example.com/logo.png"
    # APP_FAVICON: "https://www.example.com/favicon.ico"
```

For Ingress instead of Gateway API, see [Routing & TLS](#routing--tls); for all keys, see
[Values](#values).

### Step 5 — Install

```console
helm repo add healthsamurai https://healthsamurai.github.io/helm-charts

helm upgrade --install payerbox healthsamurai/payerbox \
  --namespace payerbox \
  --values /path/to/values.yaml
```

Use the same namespace as the Secrets from step 2 (add `--create-namespace` only if it doesn't
exist yet).

### Step 6 — Verify

```bash
kubectl -n payerbox get pods
kubectl -n payerbox get httproute      # every route: Accepted=True on its parent Gateway
```

All pods should reach `Running`. The first Aidbox boot loads the FHIR packages and can take
several minutes. Common failures:

| Symptom | Likely cause |
|---|---|
| `CreateContainerConfigError` | a Secret or a key from step 2 is missing — rerun the check; `kubectl -n payerbox describe pod <pod>` names it |
| Aidbox `CrashLoopBackOff` | invalid/missing `BOX_LICENSE`, or the DB is unreachable / `BOX_DB_PASSWORD` doesn't match the Postgres role |
| Portal login fails with 401 | `ADMIN_API_CLIENT_SECRET` / `DEVELOPER_API_CLIENT_SECRET` differ between the Aidbox and portal Secrets |
| interop / prior-auth keep restarting | `AIDBOX_CLIENT_SECRET` / `AIDBOX_APP_SECRET` missing, or the admin Aidbox isn't up yet |
| `HTTPRoute` shows `Accepted: False` / hosts don't resolve | `parentRefs` doesn't match the Gateway's name/namespace, or the Gateway listener doesn't admit routes from the `payerbox` namespace |

> A complete, end-to-end walkthrough (PostgreSQL, Secrets, DNS/TLS, verification) is in the
> Payerbox documentation under **Run Payerbox → Deploy**.

## Routing & TLS

**Gateway API is the default** for every externally reachable component. The chart creates only
`HTTPRoute`s; the `Gateway`, its listeners and TLS belong to the cluster:

- **Aidbox admin / sandbox** — `aidbox-*.route.main` (hostname = `aidbox-*.host`).
- **FHIR App Portal** — `fhir-app-portal.route.portal` / `.dev-portal` (hostnames =
  `portalHost` / `sandboxHost`).
- **interop / prior-auth** are **ClusterIP-internal** by default; each has a `route.main` /
  `ingress` if you need to expose it.

Set `parentRefs` on all four routes to your Gateway ([Step 4](#step-4--write-valuesyaml)).
Certificates come from cloud-managed certificates or cert-manager's Gateway integration on the
Gateway listeners — never from this chart.

**Classic `Ingress`** is the alternative, per component — disable the route and enable ingress:

```yaml
aidbox-admin:
  route: { main: { enabled: false } }
  ingress: { enabled: true, className: nginx, annotations: { cert-manager.io/cluster-issuer: letsencrypt } }
aidbox-sandbox:
  route: { main: { enabled: false } }
  ingress: { enabled: true, className: nginx, annotations: { cert-manager.io/cluster-issuer: letsencrypt } }
fhir-app-portal:
  route: { portal: { enabled: false }, dev-portal: { enabled: false } }
  ingress: { enabled: true, className: nginx }
  tlsSecretName: fhir-portal-tls
```

Any ingress controller works; with cert-manager annotations you need cert-manager and the
referenced `ClusterIssuer`, otherwise create the TLS Secrets yourself.

## Aidbox init bundles & environment substitution

Each Aidbox instance loads a starter **init bundle** (`files/aidbox-*-init-bundle.json`) that
registers the OAuth clients, the cross-instance `TokenIntrospector`, search parameters, and
access policies. Aidbox loads init bundles **as-is** (no native env substitution), so the chart
ships them as `${VAR}` templates and renders them with a small **`sed` initContainer** (`busybox`)
on each Aidbox pod:

- **Non-secret values** (hostnames, the in-cluster admin URL) come from `aidbox-*.config`
  (i.e. your `values.yaml`).
- **Secret values** (client secrets) come from the `aidbox-*-env` Secret via `secretKeyRef` —
  they are never written into a ConfigMap.
- `sed` replaces only the exact `${VAR}` placeholders, so Aidbox matcho operators (`$one-of`,
  `$sql`, …) inside the bundle are left untouched.

Aidbox re-applies the bundle at every start: `PUT` entries overwrite edits made in the box;
the Terms of Service and Privacy Policy (`ifNoneExist`) are created once and then left alone.

The admin bundle also installs five FHIR packages with fixes for the Da Vinci IGs from
`https://storage.googleapis.com/payerbox-public`.

Sign in to the Admin Portal as `admin` with `BOX_ADMIN_PASSWORD`. Until a member
makes a choice, Provider Access sharing is on (opt-out) and Payer-to-Payer exchange is off (opt-in).
The two member consent forms are reference copies that name a fictional "Example Health Plan"; replace them with your own
`Questionnaire`s under the same canonical URLs before members use them.

Because rendering happens at every pod start, config changes take effect on the next rollout and
**survive `helm upgrade`** — no manual patching.

## Upgrading from 0.1.x

Defaults changed in 0.2.0; existing installs keep working if you pin the old behaviour in
`values.yaml`:

| What changed | Keep the old behaviour with |
|---|---|
| Aidbox admin / sandbox expose an `HTTPRoute` (Gateway API) instead of an nginx `Ingress` | `aidbox-*.route.main.enabled: false` + `aidbox-*.ingress.enabled: true` (and your `className` / annotations) — or set `route.main.parentRefs` to your Gateway |
| `aidbox-*.config.BOX_DB_HOST` defaults to the placeholder `payerbox-db` instead of the CloudNativePG `payerbox-db-rw` | `aidbox-*.config.BOX_DB_HOST: payerbox-db-rw` |
| `payerbox-db-credentials` is no longer part of the chart contract | nothing — keep it if your CloudNativePG `Cluster` reads it |
| `aidbox` subchart 0.2.11 → 0.3.2 (Gateway routes, PDB, VPA, topology spread, image digest, lifecycle hooks) | — |
| Aidbox `2605` → `2611`, apps `2605` → `2611` | `<component>.image.tag: "2605"` |
| Both Aidboxes validate codes with the hybrid terminology engine and need egress to `https://tx.health-samurai.io` | point `aidbox-*.config.BOX_FHIR_TERMINOLOGY_*` at your own server |
| Both Aidboxes set the search, SDC and date-time settings of the Payerbox quickstart; the sandbox also writes an audit log and loads US Core 6.1.0 on an empty database | override the key in `aidbox-*.config` |

| `BOX_SECURITY_SMART_PATIENT_COMPARTMENT` is set: `patient/` scopes no longer read `Account`, `AuditEvent`, `Group`, `List`, `Person`. Needs Aidbox 2611 or newer | remove it with `aidbox-*.config.BOX_SECURITY_SMART_PATIENT_COMPARTMENT: null` before pinning an older Aidbox |
| Sandbox backend services may only run Bulk Data export, not read or search | — |

**Security: delete `portal-admin`.** Charts up to 0.1.9 created this administrator of the admin Aidbox
with a publicly known password and reset it on every start. 0.2.0 no longer creates it but does not
delete it. Make sure you can sign in as `admin` first:

```bash
curl -u "root:$BOX_ROOT_CLIENT_SECRET" -X DELETE https://aidbox.example.com/User/portal-admin
```

The bundles still create two test users with a public password: `test-e2e-smartbox-patient` (a member
with a synthetic `Patient`, admin Aidbox) and `test-e2e-smartbox-dev` (a developer, sandbox).

After the upgrade, delete any `AccessPolicy` you created for a B2B client: since 2611 the Interop
app grants that access itself.

## Values

| Key | Description | Default |
|---|---|---|
| `aidbox-admin.host` / `aidbox-sandbox.host` | Public hostname of each Aidbox (drives `BOX_WEB_BASE_URL`, the OAuth token `iss` and the route hostname) | `aidbox.example.com` / `aidbox-sandbox.example.com` |
| `aidbox-*.route.main.enabled` / `.parentRefs` | Gateway API `HTTPRoute` for each Aidbox and the Gateway it attaches to | `true` / `[{ name: main-gateway }]` |
| `aidbox-*.ingress.enabled` | Classic `Ingress` instead of the route | `false` |
| `aidbox-*.config.BOX_DB_HOST` / `BOX_DB_PORT` | PostgreSQL endpoint of your managed / operator-run instance (`payerbox-db` is a placeholder) | `payerbox-db` / `5432` |
| `aidbox-*.config.BOX_DB_DATABASE` | Database name | `portal` / `sandbox` |
| `aidbox-*.extraEnvFromSecrets` | Secret(s) with `BOX_LICENSE`, DB creds, client secrets | `[aidbox-admin-env]` / `[aidbox-sandbox-env]` |
| `aidbox-admin.config.BOX_BOOTSTRAP_FHIR_PACKAGES` | FHIR packages loaded on the **first** boot against an empty database — R4 core, HL7 Terminology, US Core, CARIN BB and the Da Vinci IGs (HRex / CRD / DTR / PAS / CDex / PDex / Plan-Net / Drug Formulary). Replaced wholesale when overridden | see `values.yaml` |
| `aidbox-*.config.BOX_FHIR_TERMINOLOGY_ENGINE*`, `BOX_FHIR_TERMINOLOGY_SERVICE_BASE_URL` | Terminology: packages in the box first, then the external server | `hybrid`, `https://tx.health-samurai.io/fhir` |
| `aidbox-admin.config.BOX_FHIR_VALIDATION_SKIP_REFERENCE` | Skip reference resolution during validation — required by the interop `$bulk-member-match`, whose match inputs reference resources that are not stored in the box | `true` |
| `aidbox-admin.config.ADMIN_FRONTEND_URL` | Admin portal URL, substituted into the admin init-bundle | `https://portal.example.com` |
| `aidbox-sandbox.config.DEVELOPER_FRONTEND_URL` | Developer portal URL, substituted into the sandbox init-bundle | `https://portal-sandbox.example.com` |
| `aidbox-sandbox.config.ADMIN_AIDBOX_PUBLIC_URL` | Admin Aidbox token issuer (introspector `iss`) | `https://aidbox.example.com` |
| `aidbox-sandbox.config.AIDBOX_ADMIN_URL` | In-cluster admin Aidbox (JWKS fetch) | `http://aidbox-admin-api` |
| `fhir-app-portal.portalHost` / `.sandboxHost` | Admin / developer portal hostnames | `portal.example.com` / `portal-sandbox.example.com` |
| `fhir-app-portal.route.portal` / `.dev-portal` | Portal `HTTPRoute`s (`parentRefs` → your Gateway) | enabled, `main-gateway` |
| `fhir-app-portal.config.*` | Portal runtime URLs (CORS, frontend, Aidbox public) and optional branding (`APP_NAME`, `APP_LOGO`, `APP_FAVICON`) | `*.example.com` placeholders |
| `<component>.enabled` | Toggle each subchart | `true` |
| `<component>.resources` | CPU/memory requests & limits | see `values.yaml` |

See [`values.yaml`](./values.yaml) for the full set, and each app chart's `PREREQUISITES.md`
(`fhir-app-portal`, `interop`, `prior-auth`) for its Secret keys and routing options.
