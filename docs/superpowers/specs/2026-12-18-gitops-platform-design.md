# Declarative GitOps & Progressive Delivery Platform — Design Spec

## 1. Intent & Context
Design and build a production-grade, reproducible GitOps and Progressive Delivery framework for a platform engineering interview assignment, including a 15-minute live walkthrough demonstrating:
1. Automated single-command cluster & GitOps bootstrap (`bootstrap.sh`).
2. Declarative application version progression (Canary) across simulated environments (`dev`, `prod`).
3. Zero-trust secret management and live secret rotation without plaintext secrets in Git.
4. Continuous drift detection and automated self-healing.
5. **Bonus**: Metrics-driven automated canary rollback when error thresholds are breached.

Every architectural choice is documented with clear trade-off rationale for interview Q&A.

## 2. Goals, Non-Goals, Anti-Goals
- **Goals**:
  - Declarative Layer-0 IaC via **Terraform** (`tehcyx/kind`, `hashicorp/helm`, `hashicorp/kubernetes`) wrapped by `./bootstrap.sh` — provisions `kind` cluster, Calico CNI, `sops-age` secret, ArgoCD (with KSOPS), and root GitOps `Application`.
  - Clean separation of `infra/` (cluster-wide controllers) and `workloads/` (application base + `dev`/`prod` Kustomize overlays).
  - Zero plaintext Kubernetes `Secret` manifests in Git; all secrets encrypted via Mozilla SOPS + `age`.
  - Real `NetworkPolicy` enforcement, explicit container `requests`/`limits`, non-root `securityContext`.
  - Automated canary traffic splitting via Argo Rollouts + **Istio + Kubernetes Gateway API** (`Gateway` + `HTTPRoute`), gated by Prometheus `AnalysisTemplate`.
- **Non-Goals**:
  - Cloud provider provisioning (EKS/GKE/AKS) — manifests remain cloud-portable, but bootstrap targets local `kind`.
  - Full Grafana/Alertmanager/Loki observability suite — only lightweight Prometheus needed for metrics-driven rollback.
- **Anti-Goals**:
  - Long-lived environment Git branches (`dev`/`prod` branches) — use directory/overlay Kustomize pattern instead.
  - Manual `kubectl apply` or `kubectl argo rollouts promote` during normal operation.

## 3. Constraints
- Local Linux host with `docker`, `kubectl`, `helm`, `git` already installed; `kind`, `sops`, `age`, `kubectl-argo-rollouts` installed automatically by `bootstrap.sh` if missing.
- Must run comfortably within local Docker memory (~4–6 GB) for reliable live interview demo.
- Public/accessible GitHub repository so in-cluster ArgoCD can sync directly from Git.

## 4. Approaches Considered (Secrets & Cluster)
1. **Sealed Secrets (`kubeseal`)**: Lightweight single controller, but encrypted manifests are tied to a cluster-specific sealing key. Recreating the local cluster invalidates committed `SealedSecret`s unless keys are backed up/restored.
2. **External Secrets Operator (ESO) + in-cluster Vault**: Closest to enterprise production, but adds heavy memory footprint and fragile Vault init/unseal scripting in `bootstrap.sh`.
3. **Mozilla SOPS + `age` + ArgoCD KSOPS *(Selected)***:
   - **Why**: Cluster-agnostic encryption (same encrypted Git files work on `kind`, EKS, or GKE), zero extra secret-sync controller pods, modern X25519 `age` keys (no GPG keyring complexity).
   - **Trade-off**: Requires configuring `argocd-repo-server` with the KSOPS Kustomize plugin and seeding the `sops-age` secret in the `argocd` namespace during bootstrap.

## 5. Architecture & Components

### 5.1 Layer-0 IaC (`terraform/` + `bootstrap.sh`)
- `terraform/` declaratively provisions:
  1. `kind_cluster` (`tehcyx/kind`): 1 `control-plane` + 2 `worker` nodes, `disable_default_cni = true`, `pod_subnet = "192.168.0.0/16"`, `extra_port_mappings` for host `80`/`443` -> NodePorts `30080`/`30443`.
  2. `helm_release.calico`: **Calico CNI** (`tigera-operator`) so `NetworkPolicy` is genuinely enforced (default `kindnet` ignores `NetworkPolicy`).
  3. `kubernetes_namespace.argocd` + `kubernetes_secret.sops_age`: Seeds the local `age` private key into `argocd` namespace.
  4. `helm_release.argocd`: Installs ArgoCD with `argocd-repo-server` patched via Helm values for KSOPS (`viaduct-ai/kustomize-sops` CMP/init-container) and `kustomize.buildOptions: --enable-alpha-plugins --enable-exec`.
  5. `kubernetes_manifest.root_app` (or `helm_release` / `kubectl_manifest`): Binds `infra/argocd-apps/root-app.yaml` to `var.repo_url`.
- `bootstrap.sh` is a thin wrapper: installs missing local CLIs (`kind`, `sops`, `age`, `kubectl-argo-rollouts`), ensures `age` key exists, runs `terraform init && terraform apply`, and builds/loads `v1`, `v2`, `v2-bad` images into `kind`.

### 5.2 GitOps Engine (ArgoCD + KSOPS + App-of-Apps)
- Clean separation of responsibility: **Terraform owns Layer-0 bootstrap** (cluster + CNI + ArgoCD); **ArgoCD owns Layer-1+ continuous GitOps** (everything inside the cluster).
- Root `Application` (`infra/argocd-apps/root-app.yaml`) manages:
  - `infra/gateway-api` (Kubernetes Gateway API CRDs)
  - `infra/istio` (Istio `base` + `istiod` + `istio-gateway` / GatewayClass `istio`)
  - `infra/argo-rollouts` (Argo Rollouts controller + `rollouts-plugin-trafficrouter-gatewayapi` configured in `argo-rollouts-config`)
  - `infra/monitoring` (lightweight Prometheus scraping `demo-app` pods + Istio metrics)
  - `workloads/overlays/dev` (`dev` namespace, auto-sync, `selfHeal: true`, `prune: true`)
  - `workloads/overlays/prod` (`prod` namespace, auto-sync, `selfHeal: true`, `prune: true`)

### 5.3 Demo Application (`app/`)
- Lightweight **Python** HTTP server (stdlib `http.server`, zero external dependencies, `python:3.12-alpine` non-root container image).
- Endpoints:
  - `GET /`: Returns JSON `{ "version": "...", "env": "...", "secret_checksum": "...", "pod": "..." }` so version bumps and secret rotations are immediately visible without leaking raw secret values.
  - `GET /healthz`: Readiness/liveness probe (`200 OK`).
  - `GET /metrics`: Prometheus text format (`http_requests_total{status="200"}`, `http_requests_total{status="500"}`).
  - `GET /error` (or `SIMULATE_ERROR_RATE` env var): Triggers HTTP `500` responses to simulate a bad release during the bonus auto-rollback demo.
- Built via `Dockerfile` and loaded into `kind` (`kind load docker-image`) or pulled from GHCR (documented for both offline-safe `kind` demo and GitHub Actions CI).

### 5.4 Workloads & Progressive Delivery (`workloads/`)
- `workloads/base/`:
  - `rollout.yaml`: `argoproj.io/v1alpha1` `Rollout` using `trafficRouter.plugins["argoproj-labs/gatewayAPI"]` targeting `HTTPRoute` + `stableService` + `canaryService`, non-root `securityContext`, `readinessProbe`/`livenessProbe`, explicit `resources.requests` (`50m` CPU, `64Mi` memory) and `resources.limits` (`200m` CPU, `128Mi` memory).
  - `service.yaml`: `demo-app-stable` and `demo-app-canary` ClusterIP Services.
  - `gateway-route.yaml`: Kubernetes Gateway API `Gateway` (using `gatewayClassName: istio`, listener port `80`) and `HTTPRoute` routing `dev.demo.local` / `prod.demo.local` to `demo-app-stable` / `demo-app-canary`.
  - `networkpolicy.yaml`: Default-deny ingress in namespace + allow ingress only from `istio-system` / gateway pods and `monitoring` namespace (Prometheus scraping).
  - `analysis-template.yaml`: `AnalysisTemplate` querying Prometheus for 5xx error ratio (`> 0.05` fails).
  - `ksops-generator.yaml` + `secret.enc.yaml`: SOPS-encrypted secret decrypted by KSOPS into a Kustomize-managed `Secret` (hashed name suffix so rotating `secret.enc.yaml` automatically triggers a new Rollout revision!).
- `workloads/overlays/dev/`: Fast canary or single-step rollout, `1` replica, `env=dev`.
- `workloads/overlays/prod/`: Multi-step canary (`20%` -> `30s` pause + background `AnalysisTemplate` -> `50%` -> `30s` pause -> `100%`), `2` replicas, `env=prod`.

## 6. Verification & Demo Plan
1. **Bootstrap**: `./bootstrap.sh` -> all ArgoCD Applications `Synced` & `Healthy`.
2. **Version Update**: Update image tag in `workloads/overlays/prod/kustomization.yaml`, commit/push -> ArgoCD syncs -> Argo Rollouts shifts 20% -> 50% -> 100% automatically.
3. **Secret Rotation**: Update value in `secret.enc.yaml` via `sops`, commit/push -> KSOPS generates new hashed Secret -> Rollout updates pods -> `secret_checksum` changes on `GET /`.
4. **Drift Self-Heal**: Manually `kubectl scale` or `kubectl patch` a Service/NetworkPolicy -> ArgoCD detects `OutOfSync` and self-heals back to Git state.
5. **Bonus Auto-Rollback**: Deploy `v2-bad` (with `SIMULATE_ERROR_RATE=0.5`), generate traffic -> Prometheus `AnalysisRun` detects >5% 5xx -> Argo Rollouts aborts canary and routes 100% back to stable `v1`.

## 7. Left to the Builder
- Exact Helm chart / manifest versions pinned in `infra/`.
- Exact `bootstrap.sh` helper functions for idempotent CLI installation and readiness waits.
- `README.md` Mermaid architecture diagram, rationale Q&A table, and step-by-step 15-minute demo script.
