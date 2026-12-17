# payerbox — cluster prerequisites

The `payerbox` umbrella (and the standalone `fhir-app-portal` / `interop` / `prior-auth`
charts) deploy **the applications and the two Aidbox instances**. Everything around them is
yours to choose, because it differs per cloud and per customer:

| | What the chart does | What you bring |
|---|---|---|
| **PostgreSQL** | Nothing. | A reachable PostgreSQL with two databases — a managed service or an operator you already run. [§3](#3-postgresql) |
| **Secrets** | Nothing. The pods read pre-existing Secrets by name (`envFrom`). | 5 Secrets with 21 keys, created with whatever you use — `kubectl`, SOPS / Sealed Secrets in Git, External Secrets Operator, Secrets Store CSI driver. [§2](#2-secrets) |
| **Exposure / TLS** | `HTTPRoute`s (default) or `Ingress` objects for the portal and both Aidboxes. | A Gateway API implementation and a `Gateway` with TLS listeners — or an ingress controller. [§1](#1-cluster-requirements) |

**No specific operator is required.** CloudNativePG and External Secrets Operator appear below
as *examples* of satisfying §3 and §2, not as prerequisites.

Order of work: [§1 cluster](#1-cluster-requirements) → [§2 Secrets](#2-secrets) →
[§3 PostgreSQL](#3-postgresql) → `helm install` ([README](./README.md)).

---

## 1. Cluster requirements

### Exposure — Gateway API (default)

The portal (`fhir-app-portal`) and both Aidboxes publish `HTTPRoute`s. They attach to a
`Gateway` **that already exists** — the chart does not create it, and TLS terminates on the
Gateway's listeners, not in the chart.

| You need | Notes |
|---|---|
| **Gateway API CRDs** | GKE installs them when its Gateway API is enabled; check with `kubectl get crd httproutes.gateway.networking.k8s.io`. Otherwise `kubectl apply -f https://github.com/kubernetes-sigs/gateway-api/releases/download/v1.2.0/standard-install.yaml` — pin a version you have validated. |
| **A Gateway controller** | Cloud: GKE Gateway controller, Azure Application Gateway for Containers, AWS Load Balancer Controller. Self-managed: Envoy Gateway, Istio, Cilium, NGINX Gateway Fabric, Traefik. |
| **A `Gateway`** with an HTTPS listener covering the four hostnames (`aidbox.…`, `aidbox-sandbox.…`, `portal.…`, `portal-sandbox.…`) | Certificates: cloud-managed certificates, or cert-manager's Gateway API integration (`cert-manager.io/cluster-issuer` annotation on the `Gateway`). If the Gateway lives in another namespace, its listener must admit routes from the release namespace (`allowedRoutes.namespaces`). |

Point the routes at it in `values.yaml` — all four routes share the same placeholder parent:

```yaml
aidbox-admin:
  route: { main: { parentRefs: [ { name: main-gateway, namespace: gateway-system } ] } }
aidbox-sandbox:
  route: { main: { parentRefs: [ { name: main-gateway, namespace: gateway-system } ] } }
fhir-app-portal:
  route:
    portal:     { parentRefs: [ { name: main-gateway, namespace: gateway-system } ] }
    dev-portal: { parentRefs: [ { name: main-gateway, namespace: gateway-system } ] }
```

Hostnames come from `aidbox-*.host` and `fhir-app-portal.portalHost` / `.sandboxHost`.
`interop` and `prior-auth` are ClusterIP-internal by default; each has its own `route.main` /
`ingress` if you need to expose it.

### Exposure — Ingress (alternative)

Any ingress controller works (ingress-nginx, a cloud ingress, …). Switch each component:

```yaml
aidbox-admin:
  route: { main: { enabled: false } }
  ingress:
    enabled: true
    className: nginx
    annotations: { cert-manager.io/cluster-issuer: letsencrypt }
aidbox-sandbox:
  route: { main: { enabled: false } }
  ingress:
    enabled: true
    className: nginx
    annotations: { cert-manager.io/cluster-issuer: letsencrypt }
fhir-app-portal:
  route: { portal: { enabled: false }, dev-portal: { enabled: false } }
  ingress: { enabled: true, className: nginx }
  tlsSecretName: fhir-portal-tls
```

TLS for Ingress comes from cert-manager + a `ClusterIssuer` (as above) or from TLS Secrets you
create yourself (`aidbox-admin-tls`, `aidbox-sandbox-tls`, and `fhir-app-portal.tlsSecretName`).

### Egress

| Host | Used for |
|---|---|
| `fs.get-ig.org` | FHIR packages, on the first boot against an empty database |
| `storage.googleapis.com` | five FHIR fix packages in the admin init bundle, at every start of the admin Aidbox |
| `tx.health-samurai.io` | code validation by both Aidboxes, also during start-up; replace with your own server in `aidbox-*.config.BOX_FHIR_TERMINOLOGY_*` |

### Optional

| Component | Why | Chart hook |
|-----------|-----|------------|
| Prometheus / kube-prometheus-stack | Aidbox metrics | `aidbox-*.serviceMonitor.enabled` |
| A second Aidbox replica | Availability | `aidbox-*.replicaCount: 2`, plus `BOX_SECURITY_AUTH_KEYS_SECRET`, `BOX_SECURITY_AUTH_KEYS_PRIVATE` and `BOX_SECURITY_AUTH_KEYS_PUBLIC` (RSA key pair) in `aidbox-*-env`, so every replica signs and accepts the same tokens |

---

## 2. Secrets

### What the charts need

A Kubernetes **Secret** is a named object that holds several **keys**. The charts load every key
of a Secret into the pod as an environment variable (`envFrom`). So you need to create **5
Secrets**, and **each one must contain every key listed for it — 21 keys in total**. A Secret
with the right name but missing keys is not enough.

```
prior-auth-secrets            ← Secret: a Kubernetes object, its name is what the chart references
├── AIDBOX_CLIENT_SECRET      ← key: becomes an env var in the prior-auth pod — required
└── AIDBOX_APP_SECRET         ← key: becomes an env var in the prior-auth pod — required
```

One more Secret, `payerbox-db-credentials`, is needed **only** if your PostgreSQL operator reads
it (the CloudNativePG example in [§3](#3-postgresql) does). A managed service gets its
credentials on the server side and needs no extra Secret.

All Secrets live in the **release namespace** (e.g. `payerbox`) and must exist **before**
`helm install`. If something is missing:

- **Secret missing** → the pod never starts (`CreateContainerConfigError`).
- **Key missing** → the Aidbox pods also stop at `CreateContainerConfigError` (the init-bundle
  keys), but most other keys only fail later at runtime: Aidbox refuses to boot without a
  license, the portal login returns 401, interop/prior-auth can't register with Aidbox. These are
  harder to trace back to a missing key, so run the check in
  [README → Step 2](./README.md#step-2--create-the-secrets) before installing.

The steps: **[2.1](#21-generate-the-values)** prepare the 15 values →
**[2.2](#22-secret-reference-all-21-keys)** know where each one goes →
**[2.3](#23-create-the-secrets--pick-one-way)** create the Secrets with the tool you prefer →
**[2.4](#24-verify)** verify.

### 2.1 Generate the values

There are **15 distinct values**. Some of them go into more than one Secret and **must be
identical** everywhere they appear — that's how the apps authenticate to Aidbox and Aidbox to
PostgreSQL. If you use a secret manager, store each value once (the "Remote key" column is the
name the External Secrets examples use) and let every Secret read it from there.

| # | Value | How to get it | Remote key | Goes into (`Secret` → key) |
|---|-------|---------------|------------|----------------------------|
| 1 | DB username | the literal string `aidbox` | `payerbox-db-username` | `aidbox-admin-env` → `BOX_DB_USER`<br>`aidbox-sandbox-env` → `BOX_DB_USER`<br>*(CloudNativePG only)* `payerbox-db-credentials` → `username` |
| 2 | DB password | generate | `payerbox-db-password` | `aidbox-admin-env` → `BOX_DB_PASSWORD`<br>`aidbox-sandbox-env` → `BOX_DB_PASSWORD`<br>*(CloudNativePG only)* `payerbox-db-credentials` → `password` |
| 3 | Admin Aidbox license | issued by Health Samurai | `aidbox-admin-license` | `aidbox-admin-env` → `BOX_LICENSE` |
| 4 | Sandbox Aidbox license | issued by Health Samurai | `aidbox-sandbox-license` | `aidbox-sandbox-env` → `BOX_LICENSE` |
| 5 | Admin Aidbox `admin` user password | generate | `aidbox-admin-admin-password` | `aidbox-admin-env` → `BOX_ADMIN_PASSWORD` |
| 6 | Sandbox Aidbox `admin` user password | generate | `aidbox-sandbox-admin-password` | `aidbox-sandbox-env` → `BOX_ADMIN_PASSWORD` |
| 7 | Admin Aidbox root client secret | generate | `aidbox-admin-root-client-secret` | `aidbox-admin-env` → `BOX_ROOT_CLIENT_SECRET` |
| 8 | Sandbox Aidbox root client secret | generate | `aidbox-sandbox-root-client-secret` | `aidbox-sandbox-env` → `BOX_ROOT_CLIENT_SECRET` |
| 9 | Admin API client secret (portal → admin Aidbox) | generate | `admin-api-client-secret` | `aidbox-admin-env` → `ADMIN_API_CLIENT_SECRET`<br>`fhir-app-portal-secrets` → `ADMIN_API_CLIENT_SECRET` |
| 10 | Developer API client secret (portal → sandbox Aidbox) | generate | `developer-api-client-secret` | `aidbox-sandbox-env` → `DEVELOPER_API_CLIENT_SECRET`<br>`fhir-app-portal-secrets` → `DEVELOPER_API_CLIENT_SECRET` |
| 11 | Portal session secret | generate | `portal-session-secret` | `fhir-app-portal-secrets` → `SESSION_SECRET` |
| 12 | Interop client secret (interop → admin Aidbox) | generate | `interop-client-secret` | `aidbox-admin-env` → `INTEROP_APP_CLIENT_SECRET`<br>`interop-secrets` → `AIDBOX_CLIENT_SECRET` |
| 13 | Interop app secret | generate | `interop-app-secret` | `interop-secrets` → `AIDBOX_APP_SECRET` |
| 14 | Prior-auth client secret (prior-auth → admin Aidbox) | generate | `prior-auth-client-secret` | `aidbox-admin-env` → `PRIOR_AUTH_APP_CLIENT_SECRET`<br>`prior-auth-secrets` → `AIDBOX_CLIENT_SECRET` |
| 15 | Prior-auth app secret | generate | `prior-auth-app-secret` | `prior-auth-secrets` → `AIDBOX_APP_SECRET` |

"Generate" means any long random string, e.g. `openssl rand -hex 32`. The two app secrets (13,
15) are dedicated to each app — don't reuse the portal's or each other's. With a managed
PostgreSQL, #1/#2 are the role you create on the server ([§3, option A](#option-a--managed-service)).

The remote key names use only lowercase letters, digits and hyphens, so the same names are valid
in GCP Secret Manager, Azure Key Vault and AWS Secrets Manager.

### 2.2 Secret reference: all 21 keys

Every row is required. The "Value" column points back to the table above.

| Secret | Key | Value | Consumed by |
|--------|-----|-------|-------------|
| `aidbox-admin-env` | `BOX_LICENSE` | #3 | admin Aidbox |
| | `BOX_ADMIN_PASSWORD` | #5 | |
| | `BOX_ROOT_CLIENT_SECRET` | #7 | |
| | `BOX_DB_USER` | #1 | |
| | `BOX_DB_PASSWORD` | #2 | |
| | `ADMIN_API_CLIENT_SECRET` | #9 | |
| | `INTEROP_APP_CLIENT_SECRET` | #12 | |
| | `PRIOR_AUTH_APP_CLIENT_SECRET` | #14 | |
| `aidbox-sandbox-env` | `BOX_LICENSE` | #4 | sandbox Aidbox |
| | `BOX_ADMIN_PASSWORD` | #6 | |
| | `BOX_ROOT_CLIENT_SECRET` | #8 | |
| | `BOX_DB_USER` | #1 | |
| | `BOX_DB_PASSWORD` | #2 | |
| | `DEVELOPER_API_CLIENT_SECRET` | #10 | |
| `fhir-app-portal-secrets` | `SESSION_SECRET` | #11 | fhir-app-portal |
| | `ADMIN_API_CLIENT_SECRET` | #9 | |
| | `DEVELOPER_API_CLIENT_SECRET` | #10 | |
| `interop-secrets` | `AIDBOX_CLIENT_SECRET` | #12 | interop |
| | `AIDBOX_APP_SECRET` | #13 | |
| `prior-auth-secrets` | `AIDBOX_CLIENT_SECRET` | #14 | prior-auth |
| | `AIDBOX_APP_SECRET` | #15 | |

**Database Secret — only if your §3 option reads it:**

| Database option | Secret | Keys |
|---|---|---|
| CloudNativePG example | `payerbox-db-credentials` (type `kubernetes.io/basic-auth`) | `username` = #1, `password` = #2 |
| Managed service / other operator | none — the role is created on the server with #1/#2 | |

The Secret names are the chart defaults. To use other names, override
`aidbox-admin.extraEnvFromSecrets`, `aidbox-sandbox.extraEnvFromSecrets` and
`<app>.secrets.existingSecretName` in `values.yaml`.

### 2.3 Create the Secrets — pick one way

The charts only see the resulting `Secret` objects, so any tool that produces them is fine.

#### Option A — `kubectl`, or encrypted manifests in Git

Create the Secrets directly. The shared values are generated once into shell variables, so the
"must be identical" pairs from §2.1 line up automatically.

```bash
NS=payerbox
gen() { openssl rand -hex 32; }
DB_PASSWORD=$(gen); ADMIN_API=$(gen); DEVELOPER_API=$(gen); INTEROP_CLIENT=$(gen); PRIOR_AUTH_CLIENT=$(gen)

kubectl create namespace "$NS"
kubectl -n "$NS" create secret generic aidbox-admin-env \
  --from-literal=BOX_LICENSE='<admin Aidbox license>' \
  --from-literal=BOX_ADMIN_PASSWORD="$(gen)" --from-literal=BOX_ROOT_CLIENT_SECRET="$(gen)" \
  --from-literal=BOX_DB_USER=aidbox --from-literal=BOX_DB_PASSWORD="$DB_PASSWORD" \
  --from-literal=ADMIN_API_CLIENT_SECRET="$ADMIN_API" \
  --from-literal=INTEROP_APP_CLIENT_SECRET="$INTEROP_CLIENT" \
  --from-literal=PRIOR_AUTH_APP_CLIENT_SECRET="$PRIOR_AUTH_CLIENT"
kubectl -n "$NS" create secret generic aidbox-sandbox-env \
  --from-literal=BOX_LICENSE='<sandbox Aidbox license>' \
  --from-literal=BOX_ADMIN_PASSWORD="$(gen)" --from-literal=BOX_ROOT_CLIENT_SECRET="$(gen)" \
  --from-literal=BOX_DB_USER=aidbox --from-literal=BOX_DB_PASSWORD="$DB_PASSWORD" \
  --from-literal=DEVELOPER_API_CLIENT_SECRET="$DEVELOPER_API"
kubectl -n "$NS" create secret generic fhir-app-portal-secrets \
  --from-literal=SESSION_SECRET="$(gen)" \
  --from-literal=ADMIN_API_CLIENT_SECRET="$ADMIN_API" \
  --from-literal=DEVELOPER_API_CLIENT_SECRET="$DEVELOPER_API"
kubectl -n "$NS" create secret generic interop-secrets \
  --from-literal=AIDBOX_CLIENT_SECRET="$INTEROP_CLIENT" --from-literal=AIDBOX_APP_SECRET="$(gen)"
kubectl -n "$NS" create secret generic prior-auth-secrets \
  --from-literal=AIDBOX_CLIENT_SECRET="$PRIOR_AUTH_CLIENT" --from-literal=AIDBOX_APP_SECRET="$(gen)"

# Only with the CloudNativePG example from §3:
kubectl -n "$NS" create secret generic payerbox-db-credentials --type=kubernetes.io/basic-auth \
  --from-literal=username=aidbox --from-literal=password="$DB_PASSWORD"
```

For GitOps, keep the same Secret manifests in the repository **encrypted**: with
[SOPS](https://github.com/getsops/sops) (Flux `spec.decryption`, Argo CD KSOPS) or with
[Sealed Secrets](https://github.com/bitnami-labs/sealed-secrets) (`kubeseal`). Both produce
exactly the Secret objects above; nothing in the charts changes.

#### Option B — External Secrets Operator (GCP / Azure / AWS)

Store the 15 values in your cloud secret manager, let the
[External Secrets Operator](https://external-secrets.io/) read it through a `ClusterSecretStore`,
and apply one `ExternalSecret` per Secret.

**1. Store the values.** Define `put` for your cloud, then run the shared list.

GCP Secret Manager:

```bash
PROJECT=<gcp-project-id>
put() { printf '%s' "$2" | gcloud secrets create "$1" --project "$PROJECT" --replication-policy automatic --data-file=- ; }
```

Azure Key Vault:

```bash
VAULT=<key-vault-name>
put() { az keyvault secret set --vault-name "$VAULT" --name "$1" --value "$2" --output none ; }
```

AWS Secrets Manager:

```bash
put() { aws secretsmanager create-secret --name "$1" --secret-string "$2" --output text >/dev/null ; }
```

Shared list (values 3–4 are the Aidbox licenses you received; everything else is generated):

```bash
put payerbox-db-username              aidbox
put payerbox-db-password              "$(openssl rand -hex 32)"
put aidbox-admin-license              '<admin Aidbox license>'
put aidbox-sandbox-license            '<sandbox Aidbox license>'
put aidbox-admin-admin-password       "$(openssl rand -hex 32)"
put aidbox-sandbox-admin-password     "$(openssl rand -hex 32)"
put aidbox-admin-root-client-secret   "$(openssl rand -hex 32)"
put aidbox-sandbox-root-client-secret "$(openssl rand -hex 32)"
put admin-api-client-secret           "$(openssl rand -hex 32)"
put developer-api-client-secret       "$(openssl rand -hex 32)"
put portal-session-secret             "$(openssl rand -hex 32)"
put interop-client-secret             "$(openssl rand -hex 32)"
put interop-app-secret                "$(openssl rand -hex 32)"
put prior-auth-client-secret          "$(openssl rand -hex 32)"
put prior-auth-app-secret             "$(openssl rand -hex 32)"
```

**2. Create the `ClusterSecretStore`.**

GCP — the ESO service account needs GKE Workload Identity bound to a Google service account with
`roles/secretmanager.secretAccessor` on the project:

```yaml
apiVersion: external-secrets.io/v1
kind: ClusterSecretStore
metadata:
  name: payerbox-secret-store
spec:
  provider:
    gcpsm:
      projectID: <gcp-project-id>
```

Azure — a managed identity with the `Key Vault Secrets User` role on the vault (RBAC-mode
vault), federated to the ESO service account via AKS Workload Identity:

```bash
RG=<resource-group>; AKS=<aks-cluster>
ESO_NS=external-secrets; ESO_SA=external-secrets    # namespace + service account of your ESO install

az aks update -g "$RG" -n "$AKS" --enable-oidc-issuer --enable-workload-identity
az identity create -g "$RG" -n payerbox-eso
CLIENT_ID=$(az identity show -g "$RG" -n payerbox-eso --query clientId -o tsv)
PRINCIPAL_ID=$(az identity show -g "$RG" -n payerbox-eso --query principalId -o tsv)
VAULT_ID=$(az keyvault show -n "$VAULT" --query id -o tsv)

az role assignment create --role "Key Vault Secrets User" \
  --assignee-object-id "$PRINCIPAL_ID" --assignee-principal-type ServicePrincipal --scope "$VAULT_ID"
az identity federated-credential create -g "$RG" --identity-name payerbox-eso --name eso \
  --issuer "$(az aks show -g "$RG" -n "$AKS" --query oidcIssuerProfile.issuerUrl -o tsv)" \
  --subject "system:serviceaccount:${ESO_NS}:${ESO_SA}" \
  --audiences api://AzureADTokenExchange
```

Annotate the ESO service account with `azure.workload.identity/client-id: <CLIENT_ID>` (via the
ESO Helm chart's `serviceAccount.annotations`), then:

```yaml
apiVersion: external-secrets.io/v1
kind: ClusterSecretStore
metadata:
  name: payerbox-secret-store
spec:
  provider:
    azurekv:
      authType: WorkloadIdentity
      vaultUrl: https://<key-vault-name>.vault.azure.net
      tenantId: <azure-tenant-id>
      serviceAccountRef:
        name: external-secrets        # ESO_SA from above
        namespace: external-secrets   # ESO_NS from above
```

AWS — same pattern with the `aws` provider (`service: SecretsManager`, IRSA or Pod Identity for
auth).

**3. Apply the ExternalSecrets** in the release namespace. Only the `ClusterSecretStore` differs
per cloud; these manifests don't change. Each one produces one Secret from §2.2 with **all** its
keys.

```yaml
apiVersion: external-secrets.io/v1
kind: ExternalSecret
metadata:
  name: aidbox-admin-env
spec:
  refreshInterval: 1h
  secretStoreRef: { kind: ClusterSecretStore, name: payerbox-secret-store }
  target: { name: aidbox-admin-env, creationPolicy: Owner }
  data:
    - { secretKey: BOX_LICENSE,                  remoteRef: { key: aidbox-admin-license } }
    - { secretKey: BOX_ADMIN_PASSWORD,           remoteRef: { key: aidbox-admin-admin-password } }
    - { secretKey: BOX_ROOT_CLIENT_SECRET,       remoteRef: { key: aidbox-admin-root-client-secret } }
    - { secretKey: BOX_DB_USER,                  remoteRef: { key: payerbox-db-username } }
    - { secretKey: BOX_DB_PASSWORD,              remoteRef: { key: payerbox-db-password } }
    - { secretKey: ADMIN_API_CLIENT_SECRET,      remoteRef: { key: admin-api-client-secret } }
    - { secretKey: INTEROP_APP_CLIENT_SECRET,    remoteRef: { key: interop-client-secret } }
    - { secretKey: PRIOR_AUTH_APP_CLIENT_SECRET, remoteRef: { key: prior-auth-client-secret } }
---
apiVersion: external-secrets.io/v1
kind: ExternalSecret
metadata:
  name: aidbox-sandbox-env
spec:
  refreshInterval: 1h
  secretStoreRef: { kind: ClusterSecretStore, name: payerbox-secret-store }
  target: { name: aidbox-sandbox-env, creationPolicy: Owner }
  data:
    - { secretKey: BOX_LICENSE,                 remoteRef: { key: aidbox-sandbox-license } }
    - { secretKey: BOX_ADMIN_PASSWORD,          remoteRef: { key: aidbox-sandbox-admin-password } }
    - { secretKey: BOX_ROOT_CLIENT_SECRET,      remoteRef: { key: aidbox-sandbox-root-client-secret } }
    - { secretKey: BOX_DB_USER,                 remoteRef: { key: payerbox-db-username } }
    - { secretKey: BOX_DB_PASSWORD,             remoteRef: { key: payerbox-db-password } }
    - { secretKey: DEVELOPER_API_CLIENT_SECRET, remoteRef: { key: developer-api-client-secret } }
---
apiVersion: external-secrets.io/v1
kind: ExternalSecret
metadata:
  name: fhir-app-portal-secrets
spec:
  refreshInterval: 1h
  secretStoreRef: { kind: ClusterSecretStore, name: payerbox-secret-store }
  target: { name: fhir-app-portal-secrets, creationPolicy: Owner }
  data:
    - { secretKey: SESSION_SECRET,              remoteRef: { key: portal-session-secret } }
    - { secretKey: ADMIN_API_CLIENT_SECRET,     remoteRef: { key: admin-api-client-secret } }
    - { secretKey: DEVELOPER_API_CLIENT_SECRET, remoteRef: { key: developer-api-client-secret } }
---
apiVersion: external-secrets.io/v1
kind: ExternalSecret
metadata:
  name: interop-secrets
spec:
  refreshInterval: 1h
  secretStoreRef: { kind: ClusterSecretStore, name: payerbox-secret-store }
  target: { name: interop-secrets, creationPolicy: Owner }
  data:
    - { secretKey: AIDBOX_CLIENT_SECRET, remoteRef: { key: interop-client-secret } }
    - { secretKey: AIDBOX_APP_SECRET,    remoteRef: { key: interop-app-secret } }
---
apiVersion: external-secrets.io/v1
kind: ExternalSecret
metadata:
  name: prior-auth-secrets
spec:
  refreshInterval: 1h
  secretStoreRef: { kind: ClusterSecretStore, name: payerbox-secret-store }
  target: { name: prior-auth-secrets, creationPolicy: Owner }
  data:
    - { secretKey: AIDBOX_CLIENT_SECRET, remoteRef: { key: prior-auth-client-secret } }
    - { secretKey: AIDBOX_APP_SECRET,    remoteRef: { key: prior-auth-app-secret } }
---
# Only with the CloudNativePG example from §3 (the Cluster reads this basic-auth Secret).
apiVersion: external-secrets.io/v1
kind: ExternalSecret
metadata:
  name: payerbox-db-credentials
spec:
  refreshInterval: 1h
  secretStoreRef: { kind: ClusterSecretStore, name: payerbox-secret-store }
  target:
    name: payerbox-db-credentials
    creationPolicy: Owner
    template: { type: kubernetes.io/basic-auth }
  data:
    - { secretKey: username, remoteRef: { key: payerbox-db-username } }   # value must be "aidbox"
    - { secretKey: password, remoteRef: { key: payerbox-db-password } }
```

Then confirm they synced — every row must show `SecretSynced` / `True`:

```bash
kubectl -n payerbox get externalsecret
```

A row stuck in `SecretSyncedError` usually means a remote key is missing or misspelled, or the
store can't authenticate — `kubectl -n payerbox describe externalsecret <name>` shows which.

#### Option C — Secrets Store CSI driver

The [Secrets Store CSI driver](https://secrets-store-csi-driver.sigs.k8s.io/) (with the GCP,
Azure, AWS or Vault provider) also works, in its **sync-as-Kubernetes-Secret** mode: list the
five Secrets and their keys under `secretObjects` in one `SecretProviderClass`. The charts read
Secrets through `envFrom`, so the plain volume mount alone is not enough, and the driver only
creates the Secret objects while a pod mounts the volume — mount it on the Aidbox pods via
`aidbox-*.volumes` / `aidbox-*.volumeMounts`. Expect one `CreateContainerConfigError` restart on
the very first start while the driver materialises the Secrets.

### 2.4 Verify

Run the key check in [README → Step 2](./README.md#step-2--create-the-secrets): all 21 lines
must print `ok`.

---

## 3. PostgreSQL

### What the charts need

- A PostgreSQL the pods can reach at `aidbox-*.config.BOX_DB_HOST`:`BOX_DB_PORT` (the default
  `payerbox-db` is a placeholder — always set it). Plain PostgreSQL is fine: no custom image or
  extension pack, any currently supported major version.
- **Two databases** — `portal` (admin Aidbox) and `sandbox` (sandbox Aidbox); the names are
  `aidbox-*.config.BOX_DB_DATABASE`.
- **One role that owns both**, whose credentials are in the Aidbox Secrets
  (`BOX_DB_USER` / `BOX_DB_PASSWORD`, §2.1 values #1 and #2). Aidbox creates its schema and
  installs the extensions it uses (`pgcrypto`, `unaccent`, `pg_trgm`) on startup. All three are
  *trusted* extensions in PostgreSQL 13+, so the database owner can create them without superuser
  rights — which is exactly what managed services allow.
- Backups, high availability, monitoring and sizing are yours — the chart has no opinion.

Pick one of the two options below and set `BOX_DB_HOST` accordingly.

### Option A — managed service

Cloud SQL / AlloyDB, RDS / Aurora, Azure Database for PostgreSQL (Flexible Server), or any other
PostgreSQL you operate outside the cluster. Give it private connectivity to the cluster (private
IP / VPC peering / Private Service Connect, in-VPC RDS, VNet integration), then create the role
and databases once:

```sql
CREATE ROLE aidbox LOGIN PASSWORD '<value #2>';
CREATE DATABASE portal  OWNER aidbox;
CREATE DATABASE sandbox OWNER aidbox;
```

```yaml
aidbox-admin:
  config: { BOX_DB_HOST: 10.20.0.5 }          # private IP or DNS name of the instance
aidbox-sandbox:
  config: { BOX_DB_HOST: 10.20.0.5 }
```

No `payerbox-db-credentials` Secret is needed. If you prefer a proxy (e.g. the Cloud SQL Auth
Proxy), run it as a sidecar via `aidbox-*.extraContainers` and keep `BOX_DB_HOST: 127.0.0.1`.

### Option B — an operator in your cluster

Any PostgreSQL operator works — CloudNativePG, Zalando, Crunchy, Percona, … — as long as the
result satisfies the contract above. Set `BOX_DB_HOST` to the read-write Service it exposes.

CloudNativePG example (`BOX_DB_HOST: payerbox-db-rw`). The role password **must equal** value #2;
the example reads it from the `payerbox-db-credentials` Secret (`kubernetes.io/basic-auth`,
keys `username` / `password` — §2.2), so create that Secret first. Adapt storage, backups and
sizing per environment.

```yaml
---
apiVersion: barmancloud.cnpg.io/v1
kind: ObjectStore
metadata:
  name: payerbox-db-store
spec:
  configuration:
    destinationPath: gs://<your-bucket>/payerbox-postgres-backup   # or s3:// / azure blob
    googleCredentials: { gkeEnvironment: true }
    data: { compression: snappy }
    wal: { compression: snappy }
  retentionPolicy: 84m
---
apiVersion: postgresql.cnpg.io/v1
kind: Cluster
metadata:
  name: payerbox-db            # -> Service payerbox-db-rw  (== BOX_DB_HOST)
spec:
  instances: 3
  imageCatalogRef:
    apiGroup: postgresql.cnpg.io
    kind: ClusterImageCatalog
    name: postgresql-standard-trixie
    major: 18
  bootstrap:
    initdb:
      database: portal          # admin Aidbox DB
      owner: aidbox             # role whose password == Aidbox BOX_DB_PASSWORD
      secret:
        name: payerbox-db-credentials   # basic-auth secret (§2)
      postInitSQL:
        - CREATE DATABASE sandbox OWNER aidbox;   # sandbox Aidbox DB
  enablePDB: true
  plugins:
    - name: barman-cloud.cloudnative-pg.io
      isWALArchiver: true
      parameters: { barmanObjectName: payerbox-db-store }
  postgresql:
    parameters:
      shared_buffers: "1GB"
      max_slot_wal_keep_size: "10GB"
    synchronous: { method: any, number: 1, dataDurability: required, failoverQuorum: true }
  backup:
    volumeSnapshot: { className: csi-gce-pd-snapshot }
  resources:
    requests: { cpu: 200m, memory: 4Gi }
  serviceAccountTemplate:
    metadata: { name: payerbox-db }     # Workload Identity for the bucket, if used
  storage:
    pvcTemplate:
      accessModes: [ReadWriteOnce]
      resources: { requests: { storage: 500Gi } }
      storageClassName: hyperdisk-balanced
      volumeMode: Filesystem
---
apiVersion: postgresql.cnpg.io/v1
kind: ScheduledBackup
metadata:
  name: payerbox-db
spec:
  cluster: { name: payerbox-db }
  method: volumeSnapshot
  schedule: "0 0 0 * * *"
  backupOwnerReference: cluster
```

```yaml
aidbox-admin:
  config: { BOX_DB_HOST: payerbox-db-rw }
aidbox-sandbox:
  config: { BOX_DB_HOST: payerbox-db-rw }
```

---

## 4. Init-bundle substitution (handled by the chart)

The Aidbox **init-bundles** (`files/aidbox-*-init-bundle.json`) ship as `${VAR}` templates. Aidbox
does **not** substitute env vars in a mounted bundle, so each Aidbox pod runs a small `sed`
initContainer (`busybox`) that fills the placeholders — hostnames from `aidbox-*.config` and
client secrets from the `aidbox-*-env` Secret — before Aidbox loads the bundle. It re-renders on
every pod start, so it survives `helm upgrade`. No action needed beyond creating the Secrets in §2
and setting the host config. See `README.md`.
