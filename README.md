# Declarative GitOps & Progressive Delivery Platform

Production-style local Kubernetes GitOps and Progressive Delivery framework built with **Terraform**, **kind + Calico**, **ArgoCD + KSOPS (SOPS/age)**, **Istio + Kubernetes Gateway API**, **Argo Rollouts**, and **Prometheus**.

## Architecture

```mermaid
flowchart LR
  Git["GitHub Repo (Kustomize + SOPS)"] -->|Pulls & Self-Heals| ArgoCD["ArgoCD + KSOPS"]
  TF["Terraform (Layer 0)"] -->|Provisions| Kind["kind Cluster (1 CP + 2 Workers + Calico)"]
  TF -->|Bootstraps| ArgoCD
  ArgoCD -->|Wave 0-1| Infra["Gateway API + Istio + Argo Rollouts + Prometheus"]
  ArgoCD -->|Wave 2| Workloads["dev & prod Overlays (Rollout, HTTPRoute, NetworkPolicy)"]
  Client["curl localhost:80"] --> GW["Istio Gateway (:30080)"]
  GW -->|HTTPRoute Weighted Split| Stable["demo-app-stable"]
  GW -->|HTTPRoute Weighted Split| Canary["demo-app-canary"]
  Prom["Prometheus"] -->|Scrapes /metrics| Canary
  Rollouts["Argo Rollouts"] -->|AnalysisTemplate >5% 5xx -> Abort| GW
```

## Why We Built It This Way

| Decision | Choice | Why Not Alternative? |
|---|---|---|
| **Layer-0 vs Layer-1+ Split** | Terraform (`kind` + Calico + ArgoCD) + ArgoCD (everything inside cluster) | Keeps cluster provisioning declarative without mixing Terraform state with fast-moving app manifests. |
| **CNI** | Calico (`disable_default_cni = true`) | Default `kindnet` CNI ignores `NetworkPolicy`. Calico proves zero-trust pod isolation works. |
| **Secrets** | Mozilla SOPS + `age` + ArgoCD KSOPS | Unlike Sealed Secrets (cluster-key bound) or Vault (heavy init/unseal), SOPS is cluster-agnostic with zero extra controllers. |
| **Traffic Routing** | Istio + Kubernetes Gateway API (`HTTPRoute`) | Standard successor to `Ingress`, enabling clean header/weight splitting via `argoproj-labs/gatewayAPI`. |
| **Environment Layout** | Kustomize `base` + `overlays/dev` & `overlays/prod` | Avoids drift-prone long-lived `dev`/`prod` Git branches. |

## Prerequisites & Bootstrap

`docker`, `kubectl`, `helm`, and `terraform` are used on the host. `./bootstrap.sh` automatically installs `kind`, `sops`, `age`, and `kubectl-argo-rollouts` into `~/.local/bin` if missing.

```bash
# 1. Point all child ArgoCD apps at your GitHub repository and push
make set-repo REPO_URL=https://github.com/<your-user>/ibss-platform.git
git add infra/argocd-apps/ && git commit -m "chore: set repo URL" && git push -u origin main

# 2. Provision kind, Calico, ArgoCD+KSOPS, Istio Gateway API, Rollouts, Prometheus, and workloads
make bootstrap
```

## Quick Commands (`Makefile`)

| Command | Purpose |
|---|---|
| `make help` | List all available targets |
| `make status` | Show ArgoCD apps, `dev`/`prod` Rollouts, and Istio Gateway |
| `make ui` | Print ArgoCD admin password and port-forward UI to `localhost:8080` |
| `make test` | Run Python unit tests |
| `make validate` | Validate Terraform, Kustomize, `bootstrap.sh`, and zero plaintext Secrets |
| `make demo-dev` / `make demo-prod` | Curl `dev.demo.local` / `prod.demo.local` via Istio Gateway |
| `make demo-traffic` | Send 60 requests to `prod` for canary / auto-rollback demo |
| `make demo-drift` | Scale `prod` Rollout to 5 and watch ArgoCD self-heal back to 2 |
| `make destroy` | Tear down `kind` cluster and Terraform Layer-0 stack |

## 15-Minute Live Demo Runbook

### 1. Verify GitOps Sync & Traffic
```bash
kubectl get applications -n argocd
curl -H "Host: dev.demo.local" http://localhost/
curl -H "Host: prod.demo.local" http://localhost/
```

### 2. Progressive Canary Version Update
Update `newTag: v1` to `newTag: v2` in `workloads/demo-app/overlays/prod/kustomization.yaml`, commit, and push:
```bash
kubectl argo rollouts get rollout demo-app -n prod --watch
```
ArgoCD syncs automatically; Argo Rollouts shifts traffic `20% -> 50% -> 100%` via Istio `HTTPRoute`.

### 3. Zero-Trust Secret Rotation
Run `make secret-rotate APP=demo-app ENV=prod KEY=APP_SECRET VALUE=rotated-v2` (updates `workloads/demo-app/overlays/prod/secret.enc.yaml` via SOPS and bumps `secret-rev` in `prod/kustomization.yaml`), commit, and push. Verify `secret_checksum` updates on `curl -H "Host: prod.demo.local" http://localhost/` without any plaintext secret ever touching Git.

### 4. Drift Detection & Self-Healing
```bash
kubectl scale rollout demo-app -n prod --replicas=5
# Wait ~10-30s; ArgoCD detects OutOfSync and reverts replicas back to 2
kubectl get rollout demo-app -n prod
```

### 5. Bonus: Metrics-Driven Automated Rollback
Set `newTag: v2-bad` and `SIMULATE_ERROR_RATE: "0.5"` in `workloads/demo-app/overlays/prod/kustomization.yaml`, commit, and push. Generate traffic:
```bash
for i in $(seq 1 60); do curl -s -o /dev/null -w "%{http_code}\n" -H "Host: prod.demo.local" http://localhost/; sleep 0.5; done
```
Prometheus scrapes 5xx responses, `AnalysisRun` (`error-rate`) breaches `> 0.05`, and Argo Rollouts automatically aborts and restores 100% traffic to stable `v1`/`v2`.

## Interview Talking Points (FAQ)

- **Why Terraform + ArgoCD instead of only one?** Terraform excels at stateful Layer-0 infra (`kind`/EKS, CNI, bootstrap secrets, ArgoCD itself). ArgoCD excels at continuous reconciliation, drift self-healing, and fast-moving K8s workloads.
- **Why Calico in `kind`?** Default `kindnet` CNI does not enforce `NetworkPolicy`. Calico makes `default-deny-ingress` and namespace allowlists actually enforced.
- **Why SOPS + `age` over Sealed Secrets or Vault?** Sealed Secrets ties ciphertext to one cluster's sealing key; Vault adds heavy RAM and init/unseal complexity for local bootstrap. SOPS + `age` is cluster-agnostic, Git-native, and runs with zero extra secret-sync controllers.
- **Why Istio + Gateway API over `ingress-nginx`?** Gateway API (`Gateway` + `HTTPRoute`) is the Kubernetes standard successor to `Ingress`, cleanly separating platform-owned gateways (`istio-system`) from team-owned routes (`dev`/`prod`).
- **Why Kustomize overlays over Git branches?** Long-lived `dev`/`prod` branches cause merge conflicts and drift. Directory overlays keep a single source of truth on `main`.
- **How do secrets stay safe in pods?** Encrypted in Git (`AES256_GCM` via `age`), decrypted only in memory by `argocd-repo-server` (KSOPS), and never exposed by the app (`GET /` returns only a 12-char SHA-256 `secret_checksum`).

## Troubleshooting

| Symptom | Check |
|---|---|
| ArgoCD app stuck `Unknown` / `ComparisonError` | `kubectl logs -n argocd deploy/argocd-repo-server --tail=50` (check KSOPS / `sops-age` secret / GitHub URL) |
| `localhost:80` not responding | `kubectl get svc -n istio-system` (confirm NodePort `30080` exists and `main-gateway` is `Programmed`) |
| `AnalysisRun` failing with no traffic | Confirm Prometheus is scraping pods: `kubectl port-forward -n monitoring svc/prometheus 9090:9090` |
| Canary stuck `Paused` or `Degraded` | `kubectl argo rollouts get rollout demo-app -n prod` |

## Production Scaling Roadmap

This repo isolates `platform` vs `workloads` via ArgoCD `AppProject` RBAC (`infra/argocd-apps/projects.yaml`) and scales environments automatically via `ApplicationSet` (`infra/argocd-apps/workloads-appset.yaml`). For 20+ microservices in cloud prod:

- **Multi-app layout**: Nest under `workloads/<app>/{base,overlays/*}` with a matrix/directory `ApplicationSet`.
- **KMS-backed per-env SOPS keys**: Separate `dev`/`prod` keys via AWS/GCP KMS so `dev` cannot decrypt `prod`.
- **Automated image promotion**: Replace local `kind`/`ctr` loading with GHCR/ECR + ArgoCD Image Updater.
- **Zero-touch secret reload**: Add Stakater Reloader (or Kustomize hash suffixes) to remove manual `secret-rev` bumps.
- **Observability & HA**: Add `metrics-server`, Prometheus persistent storage (PVC), and HA `argocd-repo-server`; switch Istio Gateway from `NodePort` to `LoadBalancer`.
