# Declarative GitOps & Progressive Delivery Platform

Production-grade local Kubernetes GitOps, Multi-Tenant Security, and Progressive Delivery framework built with **Terraform**, **kind + Calico**, **ArgoCD + KSOPS (SOPS/age)**, **Istio + Kubernetes Gateway API**, **Argo Rollouts**, and **Prometheus**.

## Key Features

- **Layered IaC + GitOps Separation**:
  - **Layer 0 (`terraform/`)**: Modular Terraform (`modules/{kubernetes,cni,argocd}`, `stacks/platform`, `envs/local/terraform.tfvars`) provisions `kind`, Calico CNI, `sops-age` secret, ArgoCD + KSOPS (first install only; ArgoCD then manages itself from `infra/argocd/values.yaml`), and the root `Application` in a locked-down `bootstrap` AppProject (both via the official `argocd-apps` Helm chart).
  - **Layer 1 (`infra/`)**: ArgoCD App-of-Apps manages Gateway API CRDs, Istio, shared Gateway, Argo Rollouts (+ Gateway API plugin & RBAC), Prometheus, and tenant namespace guardrails.
  - **Layer 2 (`workloads/`)**: One shared Helm chart (`workloads/charts/app`) deployed per app × env by a matrix `ApplicationSet` (app list × env/region list). Each Application combines three sources: the chart, per-env values (`workloads/apps/<app>/values-<env>.yaml`), and the KSOPS-decrypted secret (`workloads/apps/<app>/secrets/<env>/`).
- **Zero-Trust Multi-Tenancy**:
  - ArgoCD `AppProject` isolation (`bootstrap` for the root app only, `platform` for add-ons, `workloads` for apps) with `clusterResourceWhitelist: []` and a `namespaceResourceWhitelist` limited to the kinds the chart renders (no RBAC, ServiceAccounts, quotas).
  - Tenant namespaces (`dev`, `prod`) enforce **Pod Security Standards `restricted`**, `ResourceQuota`, `LimitRange`, and a platform-owned `default-deny-ingress`; only `tenant: workloads` namespaces can attach `HTTPRoute`s to the shared gateway.
  - Calico CNI enforces the deny; each app's chart adds an allow from `istio-system` and `monitoring` only. Pods don't mount a ServiceAccount token.
  - Hardened pods: non-root UID `10001`, `readOnlyRootFilesystem: true`, `allowPrivilegeEscalation: false`, `capabilities.drop: [ALL]`, `seccompProfile: RuntimeDefault`, explicit `requests`/`limits`, and prod `PodDisruptionBudget` + `HorizontalPodAutoscaler` (2–6 replicas; the Rollout omits `replicas` so ArgoCD self-heal doesn't fight the HPA).
- **Per-App, Per-Environment Secret Management**:
  - Zero plaintext Kubernetes `Secret`s in Git — every `workloads/apps/<app>/secrets/<env>/` holds its own `.sops.yaml`, `ksops-generator.yaml`, `kustomization.yaml`, and `secret.enc.yaml` (`AES256_GCM` + `age`).
  - ArgoCD `repo-server` decrypts secrets in memory using distroless KSOPS (`v4.5.1`) and applies `<app>-secret`.
  - **Hot reload, no restart**: the Secret is mounted read-only at `/etc/secrets` (tmpfs, not env vars). The kubelet refreshes the files in running pods (~1 min) and the app re-reads them per request.
- **Progressive Delivery & Metrics-Driven Rollback**:
  - Centralized Istio Gateway API (`Gateway` in `istio-system`, `HTTPRoute`s in `dev`/`prod`).
  - Automated canary traffic splitting via Argo Rollouts (`20% -> 30s -> Analysis -> 50% -> 30s -> 100%` in `prod`, `50% -> 10s -> 100%` in `dev`). Steps live in each env's values file.
  - Prometheus `AnalysisTemplate` (`<app>-error-rate`, prod canary step) uses idle-safe PromQL (`or vector(0)`) and automatically aborts/reverts if 5xx error ratio exceeds 5%.
- **Fast Declarative Reconciliation & Unified Control Plane**:
  - ArgoCD `timeout.reconciliation: "15s"`, `selfHeal: true`, `prune: true`, `SkipDryRunOnMissingResource=true`, and retry backoff.
  - Single-command `scripts/bootstrap.sh` wrapper + categorized `Makefile` covering lifecycle, releases, fault injection, secrets, and debugging.

## High-Level Architecture

```mermaid
flowchart LR
  subgraph L0["Layer 0: IaC & Source"]
    TF["Terraform (modules/stacks/envs)"]
    Git["GitHub Repo (main)\ncharts + values + SOPS secrets"]
  end

  subgraph Cluster["kind Cluster (1 CP + 2 Workers · Calico CNI)"]
    subgraph L1["Layer 1: Platform Add-ons (project: platform)"]
      Argo["ArgoCD v3.6 + KSOPS v4.5\n(15s poll · selfHeal)"]
      GW["Istio Gateway (NodePort 30080)\nallowedRoutes: tenant=workloads"]
      Rollouts["Argo Rollouts v1.11\n(Gateway API plugin)"]
      Prom["Prometheus\n(scrapes /metrics)"]
      MS["metrics-server\n(CPU for HPA)"]
    end

    subgraph L2["Layer 2: Tenant Namespace (PSS restricted · default-deny)"]
      Stable["py-app-stable\n(Secret @ /etc/secrets)"]
      Canary["py-app-canary\n(Secret @ /etc/secrets)"]
    end
  end

  Client["Client / curl localhost:80"] --> GW
  TF -->|"Provisions cluster + CNI + ArgoCD"| Cluster
  Git -->|"Pulls manifests + decrypts SOPS"| Argo
  Argo -->|"App-of-Apps"| L1
  Argo -->|"Matrix ApplicationSet (apps x envs)"| L2

  GW -->|"HTTPRoute weighted split"| Stable
  GW -->|"HTTPRoute weighted split"| Canary
  Prom -->|"Scrapes /metrics"| Canary
  Prom -->|"AnalysisTemplate (5xx <= 5%)"| Rollouts
  Rollouts -->|"Adjusts weights / auto-aborts"| GW
  MS -->|"CPU metrics (HPA 2-6)"| Stable
```

## Secret Decryption & Progressive Delivery Flow

```mermaid
sequenceDiagram
  participant Dev as Operator / CI
  participant Git as GitHub (main)
  participant Argo as ArgoCD + KSOPS
  participant Rollout as Argo Rollouts
  participant Istio as Istio HTTPRoute
  participant Prom as Prometheus

  Dev->>Git: make promote / make secret-set + git push
  Argo->>Git: Poll (15s) & fetch manifests
  Argo->>Argo: KSOPS decrypts secret.enc.yaml in memory
  Note over Argo: Secret-only change: Secret updated in place,<br/>kubelet refreshes /etc/secrets in running pods (no new revision)
  Argo->>Rollout: Apply new Rollout revision
  Rollout->>Istio: Shift 20% traffic to canary
  Prom->>Rollout: Scrape /metrics -> evaluate error-rate (5xx <= 5%)
  alt Healthy (<= 5% 5xx)
    Rollout->>Istio: Shift 50% -> 100% traffic to new version
  else Anomalous (> 5% 5xx)
    Rollout->>Istio: Abort & revert 100% traffic to stable
  end
```

## Repository Layout

```text
.
├── app/                          # Python 3.15 stdlib demo server + tests + non-root Dockerfile
├── scripts/bootstrap.sh          # Single-command bootstrap wrapper (CLIs, Terraform, images)
├── Makefile                      # Unified operator control plane (make help)
├── .github/workflows/ci.yml      # Tests, Terraform validate, Kustomize lint, secret scan
├── terraform/                    # Layer 0 IaC (mKart/mStudio style)
│   ├── envs/local/terraform.tfvars
│   ├── modules/{kubernetes,cni,argocd}/
│   └── stacks/platform/
├── infra/                        # Layer 1 platform add-ons (ArgoCD-managed)
│   ├── argocd/                   # ArgoCD's own Helm values (used by Terraform once, then by ArgoCD itself)
│   ├── argocd-apps/              # AppProjects, infra Applications (incl. ArgoCD itself), workloads ApplicationSet
│   ├── argo-rollouts/            # Controller + Gateway API plugin + RBAC
│   ├── gateway-api/              # Kubernetes Gateway API CRDs
│   ├── istio/                    # Shared Gateway (NodePort 30080)
│   ├── metrics-server/           # CPU/memory metrics for HPA and kubectl top (pinned v0.9.2)
│   ├── monitoring/               # Lightweight Prometheus
│   └── tenants/                  # dev/prod Namespaces (PSS restricted, Quota, LimitRange, default-deny)
└── workloads/                    # Layer 2 multi-app workloads
    ├── charts/app/               # Shared chart: Rollout, Services, HTTPRoute, NetworkPolicy, AnalysisTemplate, PDB, HPA
    └── apps/py-app/
        ├── values-dev.yaml       # tag, replicas, canary steps, secretRev, fault rate
        ├── values-prod.yaml      # same, plus analysis step, PDB + HPA
        └── secrets/{dev,prod}/   # .sops.yaml, ksops-generator, secret.enc.yaml, kustomization.yaml
```

## Pinned Versions

| Component | Version / Source |
|---|---|
| Terraform Providers | `tehcyx/kind ~> 0.13.0`, `hashicorp/helm ~> 3.3.0`, `hashicorp/kubernetes ~> 3.6.0` |
| `kind` / `sops` / `age` | `v0.33.0` / `v3.13.3` / `v1.4.0` |
| Calico (`tigera-operator`) | `v3.33.1` (`https://docs.tigera.io/calico/charts`, CRDs via Server-Side Apply) |
| ArgoCD Helm chart | `10.20.12` (ArgoCD `v3.6.6`, `https://argoproj.github.io/argo-helm`) |
| KSOPS | `viaductoss/ksops:v4.5.1` (distroless `install --with-kustomize`) |
| Istio (`base` + `istiod`) | `1.32.2` (`https://blob.istio.io/istio-release/charts`) |
| Gateway API CRDs | `v1.7.0` |
| Argo Rollouts / Gateway API Plugin | `v1.11.0` / `v0.18.0` |
| `argocd-apps` Helm chart (bootstrap seed) | `2.0.10` (`https://argoproj.github.io/argo-helm`) |
| metrics-server / Prometheus | `v0.9.2` / `v2.55.1` |

## Why We Built It This Way

| Decision | Choice | Rationale |
|---|---|---|
| **Layer-0 vs Layer-1+ Split** | Terraform (cluster + ArgoCD) + ArgoCD (add-ons + apps) | Keeps cluster state clean while ArgoCD continuously self-heals everything inside. |
| **CNI** | Calico (`disable_default_cni = true`) | Production-grade `NetworkPolicy` enforcement that matches real clusters (kindnet only gained basic policy support in kind v0.24). |
| **Secrets** | SOPS + `age` + KSOPS (per app/env `.sops.yaml`), mounted as a volume | Cluster-agnostic, Git-native, zero extra secret-sync controllers; rotations reach running pods without restarts; ready for AWS/GCP KMS. |
| **Traffic Routing** | Istio + Kubernetes Gateway API (`HTTPRoute`) | Standard successor to `Ingress` with platform-owned Gateway and team-owned routes. |
| **Multi-App / Multi-Env** | Shared Helm chart + matrix `ApplicationSet` (apps × envs) with per-env values files | One chart for every app, no env Git branches, no hand-written ArgoCD YAML per environment; per-env differences are a small values file. |
| **Bootstrap seed** | Terraform installs ArgoCD once, then plants `root-app` + a `bootstrap` AppProject via the official `argocd-apps` chart | GitOps can't create its own first Application; Terraform does only that, then hands over (same pattern as AWS's GitOps Bridge module). |
| **ArgoCD upgrades** | ArgoCD manages itself (`infra/argocd-apps/argocd.yaml`, values in `infra/argocd/values.yaml`); Terraform has `ignore_changes = all` | ArgoCD upgrades/config go through Git PRs like everything else. Prune off and no finalizer, so a bad change can't uninstall ArgoCD. |
| **Add-ons vs apps** | App-of-Apps for the 8 add-ons, ApplicationSet for apps × envs | App-of-Apps suits a curated, mixed stack and keeps sync-wave ordering; an ApplicationSet suits the same thing repeated N times. |

## Quick Start

**Prerequisites on host:** `git`, `curl`, `docker` (running), `kubectl`, `helm`, `terraform` (`scripts/bootstrap.sh` auto-installs `kind`, `sops`, `age`, and `kubectl-argo-rollouts` into `~/.local/bin` if missing).

```bash
# 1. Point ArgoCD manifests at your repo (only needed for forks)
make set-repo REPO_URL=https://github.com/<your-user>/ibss-platform.git

# 2. Provision kind, Calico, ArgoCD+KSOPS, Istio, Rollouts, Prometheus, tenants, and workloads
make bootstrap

# 3. Verify all 12/12 ArgoCD apps are Synced & Healthy
make status
make demo-dev
make demo-prod
```

*(Optional browser access: add `127.0.0.1 dev.demo.local prod.demo.local` to `/etc/hosts` and open `http://dev.demo.local` / `http://prod.demo.local`.)*

## `Makefile` Control Plane

Run `make` (or `make help`) for the full list:

| Category | Commands |
|---|---|
| **Setup & Lifecycle** | `make set-repo`, `make bootstrap`, `make build TAG=<version>`, `make images`, `make init`, `make plan`, `make apply`, `make destroy` |
| **Observe & Debug** | `make status`, `make sync [NAME=...]`, `make argocd-pass`, `make ui`, `make prom-ui`, `make rollouts-ui [ENV=...]`, `make rollout-watch [ENV=...]`, `make logs [ENV=...]`, `make events [ENV=...]` |
| **Release & Fault** | `make promote APP=py-app ENV=prod TAG=v2`, `make fault APP=py-app ENV=prod RATE=0.5` |
| **Secrets (SOPS)** | `make secret-edit [APP=...] [ENV=...]`, `make secret-set`, `make secret-rotate`, `make secret-view` |
| **Test & Validate** | `make fmt`, `make test`, `make validate` |
| **Live Demo** | `make demo-dev`, `make demo-prod`, `make demo-traffic`, `make demo-drift` |

## 15-Minute Live Demo Runbook

1. **Show healthy platform**: `make status`, `make demo-dev`, `make demo-prod`, `make ui` (`http://localhost:8080`).
2. **Progressive Canary Release** (prod already runs `v2`, so build and promote a new tag):
   ```bash
   make build TAG=v3
   make promote APP=py-app ENV=prod TAG=v3
   git add workloads/ && git commit -m "chore(prod): promote py-app to v3" && git push
   make rollout-watch
   ```
3. **Per-Env Secret Rotation**:
   ```bash
   make secret-set APP=py-app ENV=prod KEY=APP_SECRET VALUE=rotated-v2
   git add workloads/ && git commit -m "chore(prod): rotate APP_SECRET" && git push
   make demo-prod   # secret_checksum updates in ~1-2 min, no pod restart (Secret is a volume at /etc/secrets); dev stays unchanged
   # make secret-rotate does the same plus a secretRev bump to force a rolling restart
   ```
4. **Drift Detection & Self-Healing**:
   ```bash
   make demo-drift  # scales dev Rollout to 5; watch ArgoCD revert back to 1 (prod replicas are HPA-owned)
   ```
5. **Bonus: Metrics-Driven Auto-Rollback**:
   ```bash
   make promote APP=py-app ENV=prod TAG=v2-bad
   make fault APP=py-app ENV=prod RATE=0.5
   git add workloads/ && git commit -m "test(prod): trigger canary rollback" && git push
   make demo-traffic  # Prometheus detects >5% 5xx -> Argo Rollouts auto-aborts to stable
   ```

## Adding an App or Environment

1. **App**: add an entry (`name`, `image`, `port`, `hostPrefix`) to the app list in `infra/argocd-apps/workloads-appset.yaml`, then create `workloads/apps/<app>/values-<env>.yaml` and `workloads/apps/<app>/secrets/<env>/` for every env. Copy `.sops.yaml`, `kustomization.yaml` and `ksops-generator.yaml` from `py-app`, write a **plaintext** `secret.enc.yaml` named `<app>-secret`, and encrypt it from inside that folder: `(cd workloads/apps/<app>/secrets/<env> && sops -e -i secret.enc.yaml)`. sops finds `.sops.yaml` from the current directory, and refuses to re-encrypt an already-encrypted file.
2. **Env/region**: add an entry (`region`, `env`, `namespace`, `server`) to the env list, then add `values-<env>.yaml` and `secrets/<env>/` for every app.
3. Read new secret keys in the app with `read_secret("KEY")` (file in `/etc/secrets`, env fallback for local runs).

## Managing Secrets & Multiple Recipients (`age`)

Never share private keys (`~/.config/sops/age/keys.txt`). Each teammate generates their own `age` keypair (`age-keygen`) and sends only their **public key** (`age1...`). Add it as another recipient in that app/env's `.sops.yaml`:

```yaml
creation_rules:
  - path_regex: .*\.enc\.yaml$
    encrypted_regex: ^(data|stringData)$
    age: >-
      age1693nvualt4z7nlu8gyxrupg55deedel5vzz2a2mmq8s839d9dvjs8wq97t,
      age1teammatepublickeyexample000000000000000000000000000000000
```

Then re-wrap the data key for all recipients (run it inside the folder so sops finds that folder's `.sops.yaml`):

```bash
(cd workloads/apps/py-app/secrets/dev && sops updatekeys secret.enc.yaml)
```

New keys must be classic X25519 (`age-keygen -pq=false`): age ≥ 1.3 defaults to post-quantum `age1pq…` keys, which sops can't use yet.

To offboard someone, remove their public key from `.sops.yaml`, re-run `sops updatekeys`, and rotate secrets with `make secret-rotate`.

## Troubleshooting

| Symptom | Check |
|---|---|
| ArgoCD app `Unknown` / `ComparisonError` | `kubectl logs -n argocd deploy/argocd-repo-server --tail=50` |
| `Request has been terminated` in ArgoCD UI | Restart `make ui` after `argocd-server` pod restarts |
| `localhost:80` unreachable | `kubectl get gateway,svc -n istio-system` (confirm `main-gateway` is `Programmed`) |
| `kind` fails to bind ports `80`/`443` | Ensure no other local cluster (e.g. `k3s`/Traefik) is running on `80`/`443` |
| Inspect Prometheus metrics | `make prom-ui` -> `http://localhost:9090` |
| Secret change not visible in app | Wait ~1–2 min for kubelet sync; check `kubectl exec -n <env> <pod> -- ls /etc/secrets`. Manual `kubectl edit secret` is reverted by ArgoCD self-heal — change it in Git |
| Changing ArgoCD itself | Edit `infra/argocd/values.yaml` or `targetRevision` in `infra/argocd-apps/argocd.yaml` and push. `terraform apply` won't change ArgoCD after the first install (`ignore_changes`). Keep `argocd_chart_version` in tfvars equal to `targetRevision` so fresh bootstraps install the same version |
| Prod canary `Degraded` after auto-abort | Expected: Argo Rollouts doesn't self-heal an abort. Fix the tag/fault in Git (`make promote` / `make fault RATE=0`) and push |

## Production Scaling Roadmap

For 20+ microservices in cloud production (EKS/GKE/AKS):
- **Separate cryptographic keys per tenant/env**: Replace shared local `age` key with per-env AWS/GCP KMS keys inside each `.sops.yaml`.
- **Per-team ArgoCD SSO + `AppProject`s**: Split `workloads` project per team with OIDC group bindings.
- **Automated image promotion**: Replace local `kind`/`ctr` loading with GHCR/ECR + ArgoCD Image Updater.
- **Observability & HA**: Add Prometheus PVC storage, HA `argocd-repo-server`, and `LoadBalancer` Gateway service.
- **Multi-cluster**: label ArgoCD cluster Secrets and switch to cluster-generator `ApplicationSet`s (ArgoCD's recommended bootstrap pattern).

## Best-Practices Check (December 2026)

Reviewed against current Argo CD, AWS GitOps Bridge, SOPS and HashiCorp guidance.

| Practice | Status |
|---|---|
| Environments as folders/values files on one branch, not env branches | ✅ |
| Terraform installs ArgoCD once + one root App-of-Apps, then hands over to Git | ✅ (via the official `argocd-apps` chart) |
| ArgoCD manages its own install from Git | ✅ (`ignore_changes` in Terraform, prune off, no finalizer) |
| App-of-Apps for a curated stack, ApplicationSet for repetition | ✅ |
| One shared generic chart for services | ✅ (`workloads/charts/app`) |
| Manifests at most ~4 folders deep; one tool (Helm *or* Kustomize) per ArgoCD app | ✅ |
| Every platform component pinned (no `latest`) | ✅ (only the CI runner uses `ubuntu-latest`) |
| One root `.sops.yaml` with a `path_regex` rule per env | ⏳ planned (today: one `.sops.yaml` per env folder) |
| No unused code: 3 unused Terraform module outputs, image-build logic duplicated in `bootstrap.sh` and `Makefile` | ⏳ planned |
| Separate encryption keys per environment | ⏳ planned (dev and prod share one `age` key) |

Deliberately **not** done: collapsing the add-on Applications into one ApplicationSet (it would lose sync-wave ordering across mixed Helm/Git sources), switching single-file infra folders to plain-directory sources (it would drop the `kubectl kustomize` CI check), and flattening the Terraform modules (it would lose the kind → EKS module swap).
