# Declarative GitOps & Progressive Delivery Platform

Production-grade local Kubernetes GitOps, Multi-Tenant Security, and Progressive Delivery framework built with **Terraform**, **kind + Calico**, **ArgoCD + KSOPS (SOPS/age)**, **Istio + Kubernetes Gateway API**, **Argo Rollouts**, and **Prometheus**.

## Key Features

- **Layered IaC + GitOps Separation**:
  - **Layer 0 (`terraform/`)**: Modular Terraform (`modules/{kubernetes,cni,argocd}`, `stacks/platform`, `envs/local/terraform.tfvars`, `charts/root-app`) provisions `kind`, Calico CNI, `sops-age` secret, ArgoCD + KSOPS, and root `Application`.
  - **Layer 1 (`infra/`)**: ArgoCD App-of-Apps manages Gateway API CRDs, Istio, shared Gateway, Argo Rollouts (+ Gateway API plugin & RBAC), Prometheus, and tenant namespace guardrails.
  - **Layer 2 (`workloads/`)**: Multi-app Kustomize layout (`workloads/<app>/overlays/<env>/`) auto-discovered by an ArgoCD `ApplicationSet` (Git directory generator).
- **Zero-Trust Multi-Tenancy**:
  - ArgoCD `AppProject` isolation (`platform` vs `workloads`) with `clusterResourceWhitelist: []` and `namespaceResourceBlacklist` protecting `ResourceQuota` / `LimitRange`.
  - Tenant namespaces (`dev`, `staging`, `prod`) enforce **Pod Security Standards `restricted`**, `ResourceQuota`, and `LimitRange`.
  - Calico CNI enforces `default-deny-ingress` `NetworkPolicy` allowing only `istio-system` and `monitoring` namespaces.
  - Hardened pods: non-root UID `10001`, `readOnlyRootFilesystem: true`, `allowPrivilegeEscalation: false`, `capabilities.drop: [ALL]`, `seccompProfile: RuntimeDefault`, explicit `requests`/`limits`, and prod `PodDisruptionBudget`.
- **Per-App, Per-Environment Secret Management**:
  - Zero plaintext Kubernetes `Secret`s in Git — every `workloads/<app>/overlays/<env>/` holds its own `.sops.yaml`, `ksops-generator.yaml`, and `secret.enc.yaml` (`AES256_GCM` + `age`).
  - ArgoCD `repo-server` decrypts secrets in memory using distroless KSOPS (`v4.5.1`).
- **Progressive Delivery & Metrics-Driven Rollback**:
  - Centralized Istio Gateway API (`Gateway` in `istio-system`, `HTTPRoute`s in `dev`/`prod`).
  - Automated canary traffic splitting via Argo Rollouts (`20% -> 30s -> Analysis -> 50% -> 30s -> 100%` in `prod`).
  - Prometheus `AnalysisTemplate` (`<app>-error-rate`, prod canary step) uses idle-safe PromQL (`or vector(0)`) and automatically aborts/reverts if 5xx error ratio exceeds 5%.
- **Fast Declarative Reconciliation & Unified Control Plane**:
  - ArgoCD `timeout.reconciliation: "15s"`, `selfHeal: true`, `prune: true`, `SkipDryRunOnMissingResource=true`, and retry backoff.
  - Single-command `bootstrap.sh` wrapper + categorized `Makefile` covering lifecycle, releases, fault injection, secrets, and debugging.

## High-Level Architecture

```mermaid
flowchart LR
  TF["Terraform (Layer 0)"] -->|"Provisions"| Kind["kind Cluster (1 CP + 2 Workers + Calico)"]
  TF -->|"Bootstraps"| Argo["ArgoCD v3.6 + KSOPS v4.5"]
  Git["GitHub Repo (main)"] -->|"Polls every 15s"| Argo

  Argo -->|"App-of-Apps (platform)"| Infra["Gateway API + Istio + Rollouts + Prometheus + Tenants"]
  Argo -->|"ApplicationSet (workloads)"| Apps["workloads/*/overlays/*"]

  Client["Client / curl localhost:80"] --> GW["Istio Gateway (NodePort 30080)"]
  GW -->|"HTTPRoute Weighted Split"| Stable["py-app-stable"]
  GW -->|"HTTPRoute Weighted Split"| Canary["py-app-canary"]

  Prom["Prometheus"] -->|"Scrapes /metrics"| Canary
  Rollouts["Argo Rollouts"] -->|"5xx > 5% -> Auto-Abort"| GW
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

  Dev->>Git: make secret-rotate / make promote + git push
  Argo->>Git: Poll (15s) & fetch manifests
  Argo->>Argo: KSOPS decrypts secret.enc.yaml in memory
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
├── app/                          # Python 3.12 stdlib demo server + tests + non-root Dockerfile
├── bootstrap.sh                  # Single-command bootstrap wrapper (CLIs, Terraform, images)
├── Makefile                      # Unified operator control plane (make help)
├── .github/workflows/ci.yml      # Tests, Terraform validate, Kustomize lint, secret scan
├── terraform/                    # Layer 0 IaC (mKart/mStudio style)
│   ├── charts/root-app/          # Central Helm chart for ArgoCD App-of-Apps
│   ├── envs/local/terraform.tfvars
│   ├── modules/{kubernetes,cni,argocd}/
│   └── stacks/platform/
├── infra/                        # Layer 1 platform add-ons (ArgoCD-managed)
│   ├── argocd-apps/              # AppProjects, infra Applications, workloads ApplicationSet
│   ├── argo-rollouts/            # Controller + Gateway API plugin + RBAC
│   ├── gateway-api/              # Kubernetes Gateway API CRDs
│   ├── istio/                    # Shared Gateway (NodePort 30080)
│   ├── monitoring/               # Lightweight Prometheus
│   └── tenants/                  # dev/staging/prod Namespaces (PSS restricted, Quota, LimitRange)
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

## Why We Built It This Way

| Decision | Choice | Rationale |
|---|---|---|
| **Layer-0 vs Layer-1+ Split** | Terraform (cluster + ArgoCD) + ArgoCD (add-ons + apps) | Keeps cluster state clean while ArgoCD continuously self-heals everything inside. |
| **CNI** | Calico (`disable_default_cni = true`) | Default `kindnet` ignores `NetworkPolicy`. Calico enforces zero-trust pod isolation. |
| **Secrets** | SOPS + `age` + KSOPS (per app/env `.sops.yaml`) | Cluster-agnostic, Git-native, zero extra secret-sync controllers; ready for AWS/GCP KMS. |
| **Traffic Routing** | Istio + Kubernetes Gateway API (`HTTPRoute`) | Standard successor to `Ingress` with platform-owned Gateway and team-owned routes. |
| **Multi-App / Multi-Env** | `ApplicationSet` on `workloads/*/overlays/*` | Scales without env Git branches or hand-written ArgoCD YAML per environment. |

## Quick Start

```bash
# 1. Point ArgoCD manifests at your repo (only needed for forks)
make set-repo REPO_URL=https://github.com/<your-user>/ibss-platform.git

# 2. Provision kind, Calico, ArgoCD+KSOPS, Istio, Rollouts, Prometheus, tenants, and workloads
make bootstrap

# 3. Verify all 9/9 ArgoCD apps are Synced & Healthy
make status
make demo-dev
make demo-prod
```

*(Optional browser access: add `127.0.0.1 dev.demo.local prod.demo.local` to `/etc/hosts` and open `http://dev.demo.local` / `http://prod.demo.local`.)*

## `Makefile` Control Plane

Run `make` (or `make help`) for the full list:

| Category | Commands |
|---|---|
| **Setup & Lifecycle** | `make set-repo`, `make bootstrap`, `make images`, `make init`, `make plan`, `make apply`, `make destroy` |
| **Observe & Debug** | `make status`, `make sync [NAME=...]`, `make argocd-pass`, `make ui`, `make prom-ui`, `make rollout-watch [ENV=...]`, `make logs [ENV=...]`, `make events [ENV=...]` |
| **Release & Fault** | `make promote APP=py-app ENV=prod TAG=v2`, `make fault APP=py-app ENV=prod RATE=0.5` |
| **Secrets (SOPS)** | `make secret-edit [APP=...] [ENV=...]`, `make secret-set`, `make secret-rotate`, `make secret-view` |
| **Test & Validate** | `make fmt`, `make test`, `make validate` |
| **Live Demo** | `make demo-dev`, `make demo-prod`, `make demo-traffic`, `make demo-drift` |

## 15-Minute Live Demo Runbook

1. **Show healthy platform**: `make status`, `make demo-dev`, `make demo-prod`, `make ui` (`http://localhost:8080`).
2. **Progressive Canary Release**:
   ```bash
   make promote APP=py-app ENV=prod TAG=v2
   git add workloads/ && git commit -m "chore(prod): promote py-app to v2" && git push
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

Then re-wrap the data key for all recipients:

```bash
sops updatekeys workloads/apps/py-app/secrets/dev/secret.enc.yaml
```

To offboard someone, remove their public key from `.sops.yaml`, re-run `sops updatekeys`, and rotate secrets with `make secret-rotate`.

## Troubleshooting

| Symptom | Check |
|---|---|
| ArgoCD app `Unknown` / `ComparisonError` | `kubectl logs -n argocd deploy/argocd-repo-server --tail=50` |
| `Request has been terminated` in ArgoCD UI | Restart `make ui` after `argocd-server` pod restarts |
| `localhost:80` unreachable | `kubectl get gateway,svc -n istio-system` (confirm `main-gateway` is `Programmed`) |
| `kind` fails to bind ports `80`/`443` | Ensure no other local cluster (e.g. `k3s`/Traefik) is running on `80`/`443` |
| Inspect Prometheus metrics | `make prom-ui` -> `http://localhost:9090` |

## Production Scaling Roadmap

For 20+ microservices in cloud production (EKS/GKE/AKS):
- **Separate cryptographic keys per tenant/env**: Replace shared local `age` key with per-env AWS/GCP KMS keys inside each `.sops.yaml`.
- **Per-team ArgoCD SSO + `AppProject`s**: Split `workloads` project per team with OIDC group bindings.
- **Automated image promotion**: Replace local `kind`/`ctr` loading with GHCR/ECR + ArgoCD Image Updater.
- **Observability & HA**: Add `metrics-server`, Prometheus PVC storage, HA `argocd-repo-server`, and `LoadBalancer` Gateway service.
